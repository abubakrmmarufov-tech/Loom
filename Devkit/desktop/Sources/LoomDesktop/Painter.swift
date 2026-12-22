import CLoomHost
import Foundation
import LoomCore

final class Painter {
    let type: Typesetter
    let images: Images
    var palette: Palette { type.palette }
    var time = 0.0 {
        didSet {
            active = loom_host_active()
            if active { dustTime = time }
        }
    }
    private var active = false
    private var dustTime = 0.0
    private var window = CGRect.zero
    var hovered: Element?
    var pressed: Element?
    var field: Field?
    var selection: TextSelection?
    let texts = FieldTexts()
    var chartPointer = CGPoint.zero
    var art: ((String, Canvas, CGRect) -> Bool)?
    var menu: EditMenu?
    var scrolled: (element: Element, at: Double)?
    var embed: ((String, Canvas, CGRect, Radii) -> Bool)?
    private var wake: Double?
    private var stands: [String: Stand] = [:]

    init(type: Typesetter, images: Images) {
        self.type = type
        self.images = images
    }

    func again(_ seconds: Double) { wake = min(wake ?? seconds, seconds) }

    func paint(_ root: Element, size: CGSize, background: Ink, on canvas: Canvas = Canvas()) -> Double? {
        wake = nil
        let bounds = CGRect(origin: .zero, size: size)
        window = canvas.t.bounds(bounds)
        canvas.fill(bounds, background)
        let look = look(root)
        if !look.hidden { draw(root, look, canvas, canvas.t.area(bounds)) }
        if let menu { paint(menu, on: canvas) }
        return wake
    }

    func look(_ e: Element) -> Look {
        let kept = e.renderObject
        if let known = kept as? Look, known.stamp == e.styleStamp, known.palette == type.generation { return known }
        let made = Look(e, palette, type.generation)
        if kept == nil || kept is Look { e.renderObject = made }
        return made
    }

    func forEachShown(_ e: Element, backwards: Bool = false, _ body: (Element, Look) -> Bool) {
        let children = e.children
        guard !children.contains(where: { look($0).raised }) else {
            let sorted = Self.children(e)
            for i in sorted.indices {
                let c = sorted[backwards ? sorted.count - 1 - i : i]
                if !body(c, look(c)) { return }
            }
            return
        }
        let chooses = e.kind == .fits || e.kind.isTransparent && e.layoutParentKind == .fits
        for i in children.indices {
            let c = children[backwards ? children.count - 1 - i : i], look = look(c)
            if look.skipped || chooses && !e.hostsChosenAlternative(c) { continue }
            if !body(c, look) { return }
        }
    }

    static func pose(_ e: Element) -> Affine {
        let s = e.style
        let frame = Affine.translation(Double(e.frame.minX), Double(e.frame.minY))
        let sx = Double(s.scale * s.scaleX) * (s.flipsForRightToLeft ? -1 : 1), sy = Double(s.scale * s.scaleY)
        guard sx != 1 || sy != 1 || s.rotation != 0 || s.offsetX != 0 || s.offsetY != 0 else { return frame }
        let w = Double(e.frame.width) / 2, h = Double(e.frame.height) / 2
        return Affine.translation(-w, -h).then(.rotation(Double(s.rotation) * .pi / 180)).then(.scale(sx, sy)).then(.translation(w + Double(s.offsetX), h + Double(s.offsetY))).then(frame)
    }

    static func children(_ e: Element) -> [Element] {
        func shown(_ c: Element) -> Bool { !c.style.hidden && !c.style.maskContent && e.hostsChosenAlternative(c) }
        var children = e.children
        if !children.allSatisfy(shown) { children = children.filter(shown) }
        guard children.contains(where: { $0.style.zIndex != 0 }) else { return children }
        return children.enumerated().sorted { ($0.element.style.zIndex, $0.offset) < ($1.element.style.zIndex, $1.offset) }.map(\.element)
    }

    func below(_ target: Element?, _ e: Element) -> Bool {
        var p: Element? = e
        while let x = p {
            if x === target { return target != nil }
            p = x.parent
        }
        return false
    }

    private func drawChildren(_ e: Element, _ canvas: Canvas, _ visible: Area) {
        forEachShown(e) { child, look in
            draw(child, look, canvas, visible)
            return true
        }
    }

    private func draw(_ e: Element, _ look: Look, _ canvas: Canvas, _ visible: Area) {
        if e.kind.isTransparent { return drawChildren(e, canvas, visible) }
        var c = canvas
        c.alpha *= look.opacity
        if pressed === e, e.style.pressOpacity < 1 { c.alpha *= Double(e.style.pressOpacity) }
        guard c.alpha > 0.001 else { return }
        let frame = e.frame
        c.t = look.moves(e) ? Self.pose(e).then(canvas.t) : canvas.t.moved(frame.origin.x.native, frame.origin.y.native)
        let bounds = CGRect(origin: .zero, size: frame.size)
        let area = c.t.area(bounds), leaf = e.children.isEmpty
        if (look.clips || leaf) && !area.touches(visible, within: 60) { return }
        let radii = look.radii(e, frame.size)
        switch look.surface {
        case .none: break
        case let .plain(ink, border, line): c.fill(bounds, radii, ink, border: border, borderInk: line)
        case .custom: box(e, c, bounds, radii)
        }
        if look.draws { content(e, look, c, bounds, radii) }
        guard !leaf else { return }
        guard look.clips else { return drawChildren(e, c, visible) }
        let scrolls = e.kind.isScroll
        c.clipping(bounds, radii) { clipped in
            var inner = clipped
            if scrolls { inner.t = clipped.t.moved(-e.scrollOffset.x.native, -e.scrollOffset.y.native) }
            drawChildren(e, inner, visible.shared(area))
        }
        if scrolls { scroller(e, c) }
    }

    private func fillInk(_ e: Element) -> Ink? {
        let s = e.style
        if pressed === e, let press = s.pressColor { return palette.ink(press, "highlight") }
        if let hovered, let hover = s.hoverColor, !s.disabled, below(e, hovered), let ink = palette.ink(hover) { return ink }
        switch e.kind {
        case .circle, .rect: return palette.ink(s.background ?? s.foreground)
        case .textField: return palette.ink(s.background, "surface")
        case .searchField: return palette.ink(s.background, "searchField")
        case .divider, .slider, .progress, .toggle, .segments, .stepSlider: return nil
        default: return palette.ink(s.background)
        }
    }

    private func box(_ e: Element, _ c: Canvas, _ bounds: CGRect, _ radii: Radii) {
        let s = e.style
        var radii = radii
        if e.kind == .textField, radii.isZero { radii = Radii(6).clamped(bounds.size) }
        if e.kind == .searchField, radii.isZero { radii = Radii(Double(bounds.height) / 2) }
        if case let .record(r) = s.shadowStyle {
            let radius = r["radius"]?.asDouble ?? 6
            let ink = palette.ink(r["color"].flatMap { ColorRef($0) }, "black").faded(r["opacity"]?.asDouble ?? 0.18)
            c.shadow(bounds, radius: radii.tl, dx: r["x"]?.asDouble ?? 0, dy: r["y"]?.asDouble ?? radius / 3, blur: radius, ink)
        } else if s.shadow > 0 {
            c.shadow(bounds, radius: radii.tl, dx: 0, dy: Double(s.shadow) / 3, blur: Double(s.shadow), Ink(0, 0, 0, 0.18))
        }
        if !s.pathData.isEmpty {
            path(e, c, bounds)
            return
        }
        let gradient = Self.gradient(s.gradient, bounds, palette)
        #if os(Android)
        if let gradient, let tint = gradient.stops.first?.ink, gradient.stops.allSatisfy({ $0.ink == tint }),
           let parent = e.parent, parent.style.mask.asString == "content", parent.children.count == 2,
           let mask = parent.children.first(where: { $0.style.maskContent }) {
            var names = Set<String>()
            mask.forEachDescendant { child in
                if !child.style.hidden, !child.style.image.isEmpty { names.insert(child.style.image) }
            }
            if names.count == 1, let name = names.first, case let .vector(vector, _)? = images.art(name) {
                c.vector(vector, bounds, current: tint, tint: tint)
                return
            }
        }
        #endif
        let ink = gradient == nil ? fillInk(e) : nil
        if s.backdrop != .null { surface(s.backdrop, c, bounds, radii) }
        if let ink, let mask = s.mask.fields, let name = mask["image"]?.asString, let id = images.picture(name) {
            let scale = max(1, mask["assetScale"]?.asDouble ?? 1)
            slices(id, CGSize(width: Double(loom_image_width(id)) / scale, height: Double(loom_image_height(id)) / scale), mask["slice"]?.asString ?? "", c, bounds, ink)
            return
        }
        let sides = s.borderSides.fields
        let border = sides == nil && e.kind != .segments ? Double(s.borderWidth) : 0
        c.fill(bounds, radii, ink, gradient: gradient, border: border, borderInk: border > 0 ? palette.ink(s.borderColor, "separator") : .clear)
        guard let sides else { return }
        let line = palette.ink(s.borderColor, "separator")
        func side(_ name: String) -> CGFloat { CGFloat(max(0, sides[name]?.asDouble ?? 0)) }
        c.fill(CGRect(x: 0, y: 0, width: bounds.width, height: side("top")), line)
        c.fill(CGRect(x: 0, y: bounds.height - side("bottom"), width: bounds.width, height: side("bottom")), line)
        c.fill(CGRect(x: 0, y: 0, width: side("leading"), height: bounds.height), line)
        c.fill(CGRect(x: bounds.width - side("trailing"), y: 0, width: side("trailing"), height: bounds.height), line)
    }

    private func surface(_ value: Value, _ c: Canvas, _ bounds: CGRect, _ own: Radii) {
        let fields = value.fields ?? [:]
        var radii = own
        if radii.isZero, let radius = (fields["radius"] ?? fields["cornerRadius"])?.asDouble { radii = Radii(radius).clamped(bounds.size) }
        guard value.asString == "glass" || fields["material"]?.text == "glass" || fields["tint"] != nil else {
            c.fill(bounds, radii, palette.ink(.token("elevatedBackground"), "card").faded(0.9))
            return
        }
        let look = fields["appearance"]?.text
        let dark = look == "dark" || (look != "light" && palette.isDark)
        let alpha = fields["tintAlpha"]?.asDouble
        let tint: Ink
        if let parts = fields["tint"]?.asList?.compactMap(\.asDouble), parts.count >= 3 {
            tint = Ink(parts[0], parts[1], parts[2], parts.count > 3 ? parts[3] : 1)
        } else if let named = fields["tint"], named != .null {
            tint = palette.ink(ColorRef(named), "card")
        } else {
            tint = palette.ink(.token("card"), "card").opaque(0.3)
        }
        let coat = alpha.map(tint.opaque) ?? tint
        let base = dark ? Ink(0.17, 0.17, 0.18) : Ink(1, 1, 1)
        let border = fields["border"]?.isTruthy ?? true
        if fields["shadow"]?.isTruthy ?? true { c.shadow(bounds, radius: radii.tl, dx: 0, dy: 1, blur: 6, Ink(0, 0, 0, 0.12)) }
        c.fill(bounds, radii, base.mixed(coat.opaque(1), coat.a).opaque(dark ? 0.94 : 0.97), border: border ? 0.5 : 0, borderInk: dark ? Ink(1, 1, 1, 0.12) : Ink(0, 0, 0, 0.06))
    }

    static func gradient(_ value: Value, _ bounds: CGRect, _ palette: Palette) -> Gradient? {
        guard case let .record(g) = value, case let .list(items)? = g["colors"], !items.isEmpty else { return nil }
        var inks = items.map { palette.ink(ColorRef($0), "clear") }
        if inks.count == 1 { inks.append(inks[0]) }
        for i in inks.indices where inks[i].a == 0 {
            let near = inks.indices.contains(i - 1) && inks[i - 1].a > 0 ? inks[i - 1] : inks.indices.contains(i + 1) ? inks[i + 1] : inks[i]
            inks[i] = near.opaque(0)
        }
        var places = (g["stops"] ?? g["locations"])?.asList?.compactMap(\.asDouble) ?? []
        if places.count != inks.count { places = inks.indices.map { Double($0) / Double(inks.count - 1) } }
        func point(_ name: String) -> CGPoint? {
            guard let xy = g[name]?.asList, xy.count == 2, let x = xy[0].asDouble, let y = xy[1].asDouble else { return nil }
            return CGPoint(x: x * Double(bounds.width), y: y * Double(bounds.height))
        }
        let w = Double(bounds.width), h = Double(bounds.height)
        if g["type"]?.asString == "radial" {
            let center = point("start") ?? CGPoint(x: w / 2, y: h / 2), end = point("end") ?? CGPoint(x: w, y: h)
            return Gradient(stops: zip(places, inks).map { ($0, $1) }, angle: 0, radial: (center, CGSize(width: abs(end.x - center.x), height: abs(end.y - center.y))))
        }
        var from = point("start"), to = point("end")
        if from == nil || to == nil {
            let angle = (g["angle"]?.asDouble ?? 90) * .pi / 180
            from = CGPoint(x: (0.5 - cos(angle) / 2) * w, y: (0.5 - sin(angle) / 2) * h)
            to = CGPoint(x: (0.5 + cos(angle) / 2) * w, y: (0.5 + sin(angle) / 2) * h)
        }
        guard let from, let to else { return nil }
        let dx = Double(to.x - from.x), dy = Double(to.y - from.y), length = hypot(dx, dy)
        guard length > 0 else { return Gradient(stops: [(0, inks[inks.count - 1]), (1, inks[inks.count - 1])], angle: 180) }
        let ux = dx / length, uy = dy / length, span = max(0.001, abs(ux) * w + abs(uy) * h)
        let offset = Double(from.x) * ux + Double(from.y) * uy - (w / 2 * ux + h / 2 * uy - span / 2)
        return Gradient(stops: zip(places, inks).map { ((offset + $0 * length) / span, $1) }, angle: atan2(dy, dx) * 180 / .pi + 90)
    }

    private func path(_ e: Element, _ c: Canvas, _ bounds: CGRect) {
        let s = e.style
        guard let vector = images.path(s.pathData), let node = vector.content.nodes.first(where: { !$0.group && $0.verbCount > 0 }), let box = vector.content.box(node) else { return }
        var inner = c
        if s.contentMode != "original", box.width > 0 || box.height > 0 {
            let k = min(box.width > 0 ? Double(bounds.width / box.width) : .infinity, box.height > 0 ? Double(bounds.height / box.height) : .infinity)
            let dx = (Double(bounds.width) - Double(box.width) * k) / 2, dy = (Double(bounds.height) - Double(box.height) * k) / 2
            inner.t = Affine.translation(-Double(box.minX), -Double(box.minY)).then(.scale(k, k)).then(.translation(dx, dy)).then(c.t)
        }
        if let ink = palette.ink(s.background ?? s.foreground) {
            loom_path_begin()
            inner.trace(vector.content, node)
            loom_path_fill(ink.faded(c.alpha).packed, s.fillRule == "evenOdd")
        }
        guard s.borderWidth > 0 else { return }
        loom_path_begin()
        inner.trace(vector.content, node)
        let dash = s.dash.asList ?? s.dash.fields?["pattern"]?.asList ?? []
        for length in dash.compactMap(\.asDouble) { loom_path_dash(Float(length * c.t.magnitude)) }
        let caps = ["butt": 0, "round": 1, "square": 2], joins = ["miter": 0, "round": 1, "bevel": 2]
        loom_path_stroke(palette.ink(s.borderColor, "separator").faded(c.alpha).packed, Float(Double(s.borderWidth) * c.t.magnitude), UInt32(caps[s.lineCap] ?? 0), UInt32(joins[s.lineJoin] ?? 0))
    }

    private func content(_ e: Element, _ look: Look, _ c: Canvas, _ bounds: CGRect, _ radii: Radii) {
        let s = e.style, padding = look.padding
        let inner = CGRect(x: padding.leading, y: padding.top, width: max(0, bounds.width - padding.horizontal), height: max(0, bounds.height - padding.top - padding.bottom))
        switch e.kind {
        case .text: text(e, look, c, inner)
        case .image: image(e, s.image, c, inner, s.clip ? radii : Radii())
        case .svg:
            if let vector = s.vector { c.vector(vector, inner, current: palette.ink(e.effectiveForeground, "text"), tint: palette.ink(s.tint)) }
        case .media: media(e, c, inner, radii)
        case .divider: divider(e, c, inner)
        case .toggle: toggle(e, c, bounds)
        case .segments: segments(e, c, bounds)
        case .slider, .stepSlider: slider(e, c, inner)
        case .progress: progress(e, c, inner)
        case .spinner, .infiniteProgress: spinner(e, c, inner)
        case .radialProgress, .pieChart, .fireTimer: ring(e, c, inner)
        case .waveform: waveform(e, c, inner)
        case .storyRing: stories(e, c, bounds)
        case .textField, .searchField, .tokenField: input(e, c, bounds)
        case .codeField: code(e, c)
        case .colorPicker: ColorPicker.of(e).paint(c, bounds, clip: s.clip ? radii : nil)
        case .chart: chart(e, c, bounds)
        case .chartPreview: chartPreview(e, c, bounds)
        case .chartLegend: chartLegend(e, c, bounds)
        case .timePicker, .keyEntry, .voiceBlob, .glassWave, .scene3D, .particles:
            Log.note("no drawing for \(e.kind)")
        default: break
        }
    }

    private func text(_ e: Element, _ look: Look, _ c: Canvas, _ inner: CGRect) {
        let s = e.style, text = look.text(e, type, width: inner.width), content = text.content, block = text.block
        let dy = max(0, Double((inner.height - block.size.height) / 2).rounded())
        let y = Double(inner.minY) + dy, x = Double(inner.minX)
        if let selection, selection.element === e {
            for rect in type.placed(e).rects(selection.range) { c.fill(rect, palette.ink(.token("accent"), "accent").faded(0.3)) }
        }
        c.text(block, x: x, y: y, width: Double(inner.width), align: s.textAlign, tint: content.tint)
        dust(e, c, content, block, CGPoint(x: x, y: y), Double(inner.width))
        block.forEachImageRect(content.marks, origin: { line in
            CGPoint(x: block.lead(line, width: Double(inner.width), align: s.textAlign), y: 0)
        }) { name, rect, shown in
            var c = c
            c.alpha *= shown
            let side = min(rect.width, rect.height * 1.25)
            image(e, name, c, CGRect(x: CGFloat(x) + rect.minX, y: CGFloat(y) + rect.midY - side / 2, width: rect.width, height: side), Radii())
        }
    }

    private func dust(_ e: Element, _ c: Canvas, _ content: Typesetter.Content, _ block: TextBlock, _ origin: CGPoint, _ width: Double) {
        let hidden = content.marks.filter { $0.spoiler && $0.shown < 1 }
        guard let shown = hidden.first?.shown else { return }
        let rects = hidden.flatMap { mark in
            block.rects(mark.start, mark.end) { CGPoint(x: Double(origin.x) + block.lead($0, width: width, align: e.style.textAlign), y: Double(origin.y)) }
        }
        Dust(rects, on: c, in: window).paint(c, palette.ink(e.effectiveForeground, "text").faded(1 - shown), time: dustTime)
        if shown > 0 { again(1.0 / 60) } else if active { again(Dust.frame) }
    }

    private func image(_ e: Element, _ name: String, _ c: Canvas, _ rect: CGRect, _ radii: Radii) {
        let s = e.style
        var name = name, tint = palette.ink(s.tint)
        if s.hasStateContent {
            if pressed != nil, below(pressed, e) {
                if !s.pressImage.isEmpty { name = s.pressImage }
                tint = palette.ink(s.pressTint) ?? tint
            } else if let target = target(e), let hovered, below(target, hovered) {
                if !s.hoverImage.isEmpty { name = s.hoverImage }
                tint = palette.ink(s.hoverTint) ?? tint
            }
        }
        guard !name.isEmpty, rect.width > 0, rect.height > 0 else { return }
        if art?(name, c, rect) == true { return }
        switch images.art(name) {
        case let .vector(vector, icon)?:
            var c = c
            var placed = Self.placed(images.size(name) ?? vector.size, in: rect, mode: s.contentMode)
            if let base = icon.base {
                let k = placed.width / CGFloat(base.side), plate = placed.insetBy(dx: k * CGFloat(base.inset), dy: k * CGFloat(base.inset))
                let radius = base.shape == "circle" ? Double(plate.width) / 2 : base.shape == "round" ? Double(k) * 5 : 0
                c.fill(plate, Radii(radius), palette.ink(base.color))
                placed = CGRect(x: placed.midX - vector.size.width * k / 2, y: placed.midY - vector.size.height * k / 2, width: vector.size.width * k, height: vector.size.height * k)
            }
            if icon.flip == true || icon.mirror == true {
                let x = Double(placed.midX), y = Double(placed.midY)
                c.t = Affine.translation(-x, -y).then(.scale(icon.mirror == true ? -1 : 1, icon.flip == true ? -1 : 1)).then(.translation(x, y)).then(c.t)
            }
            c.vector(vector, placed, current: palette.ink(e.effectiveForeground, "text"), tint: tint ?? icon.tint.flatMap { ColorRef(string: $0) }.map { palette.ink($0, "text") })
        case let .bitmap(id, scale)?:
            let size = CGSize(width: Double(loom_image_width(id)) / scale, height: Double(loom_image_height(id)) / scale)
            if s.contentMode.hasPrefix("slice") || s.contentMode.hasPrefix("nine"), size.width > 0 {
                slices(id, size, s.contentMode, c, rect, tint)
            } else if !c.image(id, rect, picture: Self.placed(size, in: rect, mode: s.contentMode), radii, time: time, tint: tint) {
                placeholder(name, c, rect, radii)
            }
            if loom_image_duration(id) > 0 { again(1.0 / 60) }
        case nil: placeholder(name, c, rect, radii)
        }
    }

    private func target(_ e: Element) -> Element? {
        var p: Element? = e
        while let x = p {
            if x.kind == .button || x.style.onTap != nil { return x }
            p = x.parent
        }
        return nil
    }

    private static func placed(_ size: CGSize, in rect: CGRect, mode: String) -> CGRect {
        guard size.width > 0, size.height > 0, mode != "stretch" else { return rect }
        let fit = min(rect.width / size.width, rect.height / size.height), fill = max(rect.width / size.width, rect.height / size.height)
        let k = mode == "fill" ? fill : mode == "center" || mode == "original" ? 1 : fit
        return CGRect(x: rect.midX - size.width * k / 2, y: rect.midY - size.height * k / 2, width: size.width * k, height: size.height * k)
    }

    private func slices(_ id: UInt32, _ size: CGSize, _ mode: String, _ c: Canvas, _ rect: CGRect, _ tint: Ink?) {
        let v = mode.drop { !$0.isNumber }.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }.map { CGFloat($0) }
        let insets = v.count == 4 ? v : v.count == 2 ? [v[0], v[1], v[0], v[1]] : Array(repeating: v.first ?? 0, count: 4)
        let left = min(insets[1], size.width), right = min(insets[3], size.width - left), top = min(insets[0], size.height), bottom = min(insets[2], size.height - top)
        let sx = [0, left, size.width - right, size.width], sy = [0, top, size.height - bottom, size.height]
        let dx = [rect.minX, rect.minX + left, rect.maxX - right, rect.maxX], dy = [rect.minY, rect.minY + top, rect.maxY - bottom, rect.maxY]
        for row in 0..<3 {
            for column in 0..<3 {
                let w = sx[column + 1] - sx[column], h = sy[row + 1] - sy[row]
                let part = CGRect(x: dx[column], y: dy[row], width: dx[column + 1] - dx[column], height: dy[row + 1] - dy[row])
                guard w > 0, h > 0, part.width > 0, part.height > 0 else { continue }
                let kx = part.width / w, ky = part.height / h
                let picture = CGRect(x: part.minX - sx[column] * kx, y: part.minY - sy[row] * ky, width: size.width * kx, height: size.height * ky)
                _ = c.image(id, part, picture: picture, Radii(), time: time, tint: tint)
            }
        }
    }

    private static let pairs: [(UInt32, UInt32)] = [(0xff885e, 0xff516a), (0xffcd6a, 0xffa85c), (0x82b1ff, 0x665fff), (0xa0de7e, 0x54cb68), (0x53edd6, 0x28c9b7), (0x72d5fd, 0x2a9ef1), (0xe0a2f3, 0xd669ed)]

    private enum Stand {
        case empty
        case track
        case person(Gradient, initials: String)

        init(_ name: String) {
            guard name.contains("avatar") || name.contains("photo") || name.contains("peer") else {
                self = name.hasPrefix("icon.") ? .empty : .track
                return
            }
            let hash = name.unicodeScalars.reduce(UInt32(7)) { ($0 &* 31) &+ $1.value }
            let pair = Painter.pairs[Int(hash % UInt32(Painter.pairs.count))]
            let gradient = Gradient(stops: [(0, Ink(rgb: pair.0)), (1, Ink(rgb: pair.1))], angle: 180)
            guard let mark = name.firstIndex(of: ":"), name.hasPrefix("avatar") else {
                self = .person(gradient, initials: "")
                return
            }
            self = .person(gradient, initials: name[name.index(after: mark)...].split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased())
        }
    }

    private func stand(_ name: String) -> Stand {
        if let known = stands[name] { return known }
        if stands.count >= 1024 { stands.removeAll() }
        let made = Stand(name)
        stands[name] = made
        return made
    }

    private func placeholder(_ name: String, _ c: Canvas, _ rect: CGRect, _ radii: Radii) {
        switch stand(name) {
        case .empty: break
        case .track: c.fill(rect, radii, palette.ink(.token("track"), "track").faded(0.6))
        case let .person(gradient, initials):
            let round = abs(rect.width - rect.height) < 1 && radii.isZero ? Radii(Double(rect.width) / 2) : radii
            c.fill(rect, round, nil, gradient: gradient)
            guard !initials.isEmpty else { return }
            let block = type.line(initials, Face(family: Palette.rounded, size: (Double(rect.height) * 0.42).rounded(), weight: 600), Ink(1, 1, 1))
            c.text(block, x: Double(rect.minX), y: Double(rect.midY) - Double(block.size.height) / 2, width: Double(rect.width), align: .center)
        }
    }

    static func source(_ e: Element) -> String { e.style.image.isEmpty ? e.style.text : e.style.image }

    private func media(_ e: Element, _ c: Canvas, _ rect: CGRect, _ radii: Radii) {
        let name = Self.source(e)
        if embed?(name, c, rect, radii) == true || art?(name, c, rect) == true { return }
        guard let id = images.picture(name) else {
            if name.hasPrefix("chat-reaction-emoji:") {
                let block = type.line(String(name.dropFirst(20)), Face(family: Palette.system, size: Double(rect.height) * 0.86, weight: 400), Ink(0, 0, 0))
                c.text(block, x: Double(rect.midX) - Double(block.size.width) / 2, y: Double(rect.midY) - Double(block.size.height) / 2, width: Double(block.size.width), align: .start)
                return
            }
            Log.missing("media", name)
            placeholder(name, c, rect, radii)
            return
        }
        let size = CGSize(width: Double(loom_image_width(id)), height: Double(loom_image_height(id)))
        if !c.image(id, rect, picture: Self.placed(size, in: rect, mode: e.style.contentMode.isEmpty ? "fill" : e.style.contentMode), radii, time: time, tint: palette.ink(e.style.tint)) {
            placeholder(name, c, rect, radii)
        }
        if loom_image_duration(id) > 0 { again(1.0 / 60) }
    }

    private func divider(_ e: Element, _ c: Canvas, _ slot: CGRect) {
        let ink = palette.ink(e.style.foreground ?? e.style.background, "separator")
        let hair: CGFloat = 0.5
        if e.layoutParentKind == .hstack {
            c.fill(CGRect(x: slot.minX, y: slot.minY, width: min(slot.width, max(hair, slot.width >= 1 && e.style.width != nil ? slot.width : hair)), height: slot.height), ink)
        } else {
            let height = e.style.height ?? hair
            c.fill(CGRect(x: slot.minX, y: slot.maxY - min(slot.height, height), width: slot.width, height: min(slot.height, height)), ink)
        }
    }

    private func toggle(_ e: Element, _ c: Canvas, _ bounds: CGRect) {
        let on = e.style.value != 0
        let k = max(0, min(bounds.width / 44, bounds.height / 24))
        var c = c
        if e.style.disabled { c.alpha *= 0.5 }
        let track = CGRect(x: bounds.midX - 22 * k, y: bounds.midY - 10 * k, width: 44 * k, height: 20 * k)
        c.fill(track, Radii(Double(track.height) / 2), on ? palette.ink(e.style.tint, "accent") : palette.ink(e.style.offTint, "toggleOff"))
        let knob = CGRect(x: track.minX + (on ? 16 : 2) * k, y: track.minY + 2 * k, width: 26 * k, height: 16 * k)
        c.shadow(knob, radius: Double(knob.height) / 2, dx: 0, dy: 0.5, blur: 1, Ink(0, 0, 0, 0.2))
        c.fill(knob, Radii(Double(knob.height) / 2), Ink(1, 1, 1))
    }

    static func segmentFrames(_ e: Element, _ type: Typesetter) -> [CGRect] {
        let options = SegmentOption.read(e.style.steps)
        guard !options.isEmpty else { return [] }
        let face = type.palette.face(e.effectiveFont)
        let widths = options.map { type.line($0.title, face, Ink(0, 0, 0)).size.width + 32 }
        let room = e.frame.width - 6, total = widths.reduce(0, +)
        let equal = widths.allSatisfy { $0 <= room / CGFloat(options.count) }
        var x: CGFloat = 3
        return widths.map { width in
            let w = equal ? room / CGFloat(options.count) : width * room / max(1, total)
            defer { x += w }
            return CGRect(x: e.rightToLeft ? e.frame.width - x - w : x, y: 3, width: w, height: e.frame.height - 6)
        }
    }

    private func segments(_ e: Element, _ c: Canvas, _ bounds: CGRect) {
        let s = e.style
        let face = palette.face(e.effectiveFont)
        let clear = s.background == nil && s.backdrop == .null
        c.fill(bounds, Radii(Double(bounds.height) / 2), palette.ink(s.background, clear ? "surface" : "card"))
        let options = SegmentOption.read(s.steps)
        for (i, frame) in Self.segmentFrames(e, type).enumerated() {
            let selected = i == Int(s.value)
            if selected {
                c.shadow(frame, radius: Double(frame.height) / 2, dx: 0, dy: 1, blur: 3, Ink(0, 0, 0, 0.12))
                c.fill(frame, Radii(Double(frame.height) / 2), palette.ink(.token("card"), "card"))
            }
            let label = type.line(options[i].title, face, selected ? palette.ink(s.tint, "accent") : palette.ink(e.effectiveForeground, "text"), width: Double(frame.width))
            c.text(label, x: Double(frame.minX), y: Double(frame.midY - label.size.height / 2), width: Double(frame.width), align: .center)
        }
    }

    private static func fraction(_ e: Element) -> CGFloat {
        let s = e.style
        if e.kind == .stepSlider { return s.stepCount > 1 ? CGFloat(s.value) / CGFloat(s.stepCount - 1) : 0 }
        let low = s.minValue, high = s.maxValue
        guard high > low else { return CGFloat(max(0, min(1, s.progress ?? s.value))) }
        return CGFloat(max(0, min(1, ((s.progress ?? s.value) - low) / (high - low))))
    }

    private func slider(_ e: Element, _ c: Canvas, _ rect: CGRect) {
        let f = Self.fraction(e)
        let tint = palette.ink(e.style.tint, "accent"), off = palette.ink(e.style.offTint, "track")
        if e.style.vertical {
            let x = rect.midX
            c.fill(CGRect(x: x - 2, y: rect.minY, width: 4, height: rect.height), Radii(2), off)
            c.fill(CGRect(x: x - 2, y: rect.maxY - rect.height * f, width: 4, height: rect.height * f), Radii(2), tint)
            c.fill(CGRect(x: x - 8, y: rect.maxY - 8 - (rect.height - 16) * f - 8, width: 16, height: 16), Radii(8), Ink(1, 1, 1))
            return
        }
        let y = rect.midY, knob = CGRect(x: rect.minX + (rect.width - 16) * f, y: y - 8, width: 16, height: 16)
        c.fill(CGRect(x: rect.minX, y: y - 2, width: rect.width, height: 4), Radii(2), off)
        c.fill(CGRect(x: rect.minX, y: y - 2, width: knob.midX - rect.minX, height: 4), Radii(2), tint)
        c.shadow(knob, radius: 8, dx: 0, dy: 1, blur: 2, Ink(0, 0, 0, 0.25))
        c.fill(knob, Radii(8), Ink(1, 1, 1))
    }

    private func progress(_ e: Element, _ c: Canvas, _ rect: CGRect) {
        let radii = Radii(Double(rect.height) / 2)
        c.fill(rect, radii, palette.ink(e.style.background, "track"))
        c.fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width * Self.fraction(e), height: rect.height), radii, palette.ink(e.style.tint ?? e.style.foreground, "accent"))
    }

    private func spinner(_ e: Element, _ c: Canvas, _ rect: CGRect) {
        let side = min(rect.width, rect.height), width = Double(e.style.lineWidth ?? 2)
        let from = time.truncatingRemainder(dividingBy: 1) * 2 * .pi
        c.arc(CGPoint(x: rect.midX, y: rect.midY), Double(side) / 2 - width / 2, from, from + 1.6 * .pi, width: width, palette.ink(e.style.tint ?? e.effectiveForeground, "accent"))
        again(1.0 / 60)
    }

    private func ring(_ e: Element, _ c: Canvas, _ rect: CGRect) {
        let side = Double(min(rect.width, rect.height)), width = Double(e.style.lineWidth ?? 2)
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let f = Double(Self.fraction(e))
        let ink = palette.ink(e.style.tint ?? e.effectiveForeground, "accent")
        c.arc(center, side / 2 - width / 2, 0, 2 * .pi, width: width, ink.faded(0.2))
        c.arc(center, side / 2 - width / 2, -.pi / 2, -.pi / 2 + 2 * .pi * max(0.02, f), width: width, ink)
    }

    private func waveform(_ e: Element, _ c: Canvas, _ rect: CGRect) {
        let peaks = (e.style.peaks.asList ?? []).map { max(0, min(1, $0.asDouble ?? 0)) }
        guard !peaks.isEmpty else { return }
        let count = max(1, min(peaks.count, Int(rect.width / 4)))
        let played = Double(Self.fraction(e)) * Double(count)
        let on = palette.ink(e.style.tint, "accent"), off = palette.ink(e.style.offTint, "track")
        for i in 0..<count {
            let height = max(2, CGFloat(peaks[i * peaks.count / count]) * rect.height)
            c.fill(CGRect(x: rect.minX + CGFloat(i) * 4, y: rect.maxY - height, width: 2, height: height), Radii(1), Double(i) < played ? on : off)
        }
    }

    private func stories(_ e: Element, _ c: Canvas, _ bounds: CGRect) {
        guard case let .record(r) = e.style.storyRing else { return }
        let count = min(64, r["count"]?.asInt ?? 0), unseen = r["unseen"]?.asInt ?? 0
        guard count > 0 else { return }
        let wide = r["lineWidth"]?.asDouble ?? 2, thin = r["seenWidth"]?.asDouble ?? 1
        let fresh = r["colors"]?.asList?.compactMap { palette.ink(ColorRef($0)) } ?? []
        let from = fresh.first ?? palette.ink(.token("storyUnreadStart"), "accent"), to = fresh.last ?? palette.ink(.token("storyUnreadEnd"), "accent")
        let seen = palette.ink(.token("storyRead"), "secondary")
        let radius = Double(min(bounds.width, bounds.height)) / 2 - wide / 2
        let gap = count > 1 ? min(0.2, .pi / Double(count) / 2) + wide / radius : 0
        for i in 0..<count {
            let isNew = i >= count - unseen
            let start = -.pi / 2 + Double(i) / Double(count) * 2 * .pi + gap / 2, end = -.pi / 2 + Double(i + 1) / Double(count) * 2 * .pi - gap / 2
            guard isNew else {
                c.arc(CGPoint(x: bounds.midX, y: bounds.midY), radius, start, end, width: thin, seen)
                continue
            }
            let parts = max(1, 16 / count)
            for k in 0..<parts {
                let a = start + (end - start) * Double(k) / Double(parts), b = start + (end - start) * Double(k + 1) / Double(parts)
                c.arc(CGPoint(x: bounds.midX, y: bounds.midY), radius, a, b, width: wide, from.mixed(to, (sin((a + b) / 2) + 1) / 2), round: true)
            }
        }
    }

    private func input(_ e: Element, _ c: Canvas, _ bounds: CGRect) {
        let active = field?.element === e ? field : nil
        let layout = FieldLayout(e, type, field: active, texts: texts)
        if e.kind == .searchField {
            let ink = palette.ink(.token("secondary"), "secondary"), x = e.rightToLeft ? Double(bounds.width) - 32 : 0
            c.arc(CGPoint(x: x + 15, y: bounds.midY - 1), 4.5, 0, 2 * .pi, width: 1.5, ink)
            loom_path_begin()
            c.move(x + 18.3, Double(bounds.midY) + 2.3)
            c.line(x + 21.3, Double(bounds.midY) + 5.3)
            loom_path_stroke(ink.faded(c.alpha).packed, Float(1.5 * c.t.magnitude), 1, 1)
            if let clear = layout.clear, !e.style.stripWheel { cross(c, clear, ink) }
        }
        c.clipping(layout.area, Radii()) { inner in
            if let edit = active?.edit {
                for rect in layout.rects(edit.selection) { inner.fill(rect, palette.ink(.token("accent"), "accent").faded(0.3)) }
            }
            inner.text(layout.block, x: layout.left, y: layout.top, width: Double(layout.area.width), align: layout.align)
            guard let active else { return }
            let edit = active.edit, phase = max(0, time - active.since)
            for rect in layout.rects(edit.marked ?? 0..<0) {
                inner.fill(CGRect(x: rect.minX, y: rect.maxY - 1, width: rect.width, height: 1), palette.ink(e.effectiveForeground, "text"))
            }
            guard edit.selection.isEmpty else { return }
            if phase.truncatingRemainder(dividingBy: 1) < 0.5 { inner.fill(layout.caret(edit.caret), palette.ink(e.style.caretColor, "accent")) }
            again(0.5 - phase.truncatingRemainder(dividingBy: 0.5) + 0.01)
        }
    }

    private func cross(_ c: Canvas, _ rect: CGRect, _ ink: Ink) {
        var c = c
        c.t = Affine.rotation(.pi / 4).then(.translation(Double(rect.midX), Double(rect.midY))).then(c.t)
        let radius = 7.0, k = radius * 0.5522847498, arm = 4.3, half = 0.75
        loom_path_begin()
        c.move(radius, 0)
        c.cubic(radius, k, k, radius, 0, radius)
        c.cubic(-k, radius, -radius, k, -radius, 0)
        c.cubic(-radius, -k, -k, -radius, 0, -radius)
        c.cubic(k, -radius, radius, -k, radius, 0)
        loom_path_close()
        c.move(half, half)
        for (x, y) in [(half, arm), (-half, arm), (-half, half), (-arm, half), (-arm, -half), (-half, -half), (-half, -arm), (half, -arm), (half, -half), (arm, -half), (arm, half)] { c.line(x, y) }
        loom_path_close()
        loom_path_fill(ink.faded(c.alpha).packed, true)
    }

    private func code(_ e: Element, _ c: Canvas) {
        let active = field?.element === e ? field : nil
        let digits = Array(active?.edit.text ?? texts.text(e))
        let face = Face(family: Palette.monospaced, size: 24, weight: Palette.weight("medium"))
        let ink = palette.ink(.token(e.style.disabled ? "secondary" : "text"), "text")
        for (index, cell) in FieldLayout(e, type, field: active, texts: texts).cells.enumerated() {
            let current = active != nil && !e.style.disabled && index == min(digits.count, max(1, e.style.columns) - 1)
            c.fill(cell, Radii(10), palette.ink(.token("surface"), "surface"), border: current ? 1 : 0, borderInk: palette.ink(.token("accent"), "accent"))
            guard digits.indices.contains(index) else { continue }
            let block = type.line(String(digits[index]), face, ink)
            c.text(block, x: Double(cell.minX), y: Double(cell.midY - block.size.height / 2), width: Double(cell.width), align: .center)
        }
    }

    static func scrollIndicator(_ e: Element) -> CGRect? {
        guard e.kind == .scroll, e.style.scrollIndicators, e.maxScrollOffset > 0 else { return nil }
        let insets = e.styleScrollerInsets
        let top = max(0, insets?.top ?? 0)
        let track = e.frame.height - top - max(0, insets?.bottom ?? 0)
        guard track > 4 else { return nil }
        let height = min(track - 4, max(24, track * e.frame.height / e.contentSize.height))
        let progress = min(1, max(0, e.scrollOffset.y / e.maxScrollOffset))
        let y = top + 2 + (track - 4 - height) * progress
        return CGRect(x: e.frame.width - 8, y: y, width: 6, height: height)
    }

    private func scroller(_ e: Element, _ c: Canvas) {
        guard let scrolled, scrolled.element === e else { return }
        let age = time - scrolled.at
        guard age < 1.2, let rect = Self.scrollIndicator(e) else { return }
        c.fill(rect, Radii(3), palette.ink(.token("text"), "text").faded(0.35 * min(1, (1.2 - age) / 0.3)))
        again(age < 0.9 ? 0.9 - age : 1.0 / 60)
    }
}
