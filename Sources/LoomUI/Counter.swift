import AppKit
import CoreText
import LoomCore

final class CounterBox {
    struct Key: Equatable {
        let text: String
        let font: FontSpec
        let count: String?
    }

    struct Segment: Equatable {
        let text: String
        let numeric: Bool
    }

    struct Match {
        var source: [Int] = []
        var same: [Bool] = []
        var removed: [Int] = []

        func kept(_ j: Int) -> Int? { source[j] >= 0 && same[j] ? source[j] : nil }
        func replaced(_ j: Int) -> Int? { source[j] >= 0 && !same[j] ? source[j] : nil }

        var kept: [Int: Int] { Dictionary(uniqueKeysWithValues: source.indices.compactMap { j in kept(j).map { (j, $0) } }) }
        var replaced: [Int: Int] { Dictionary(uniqueKeysWithValues: source.indices.compactMap { j in replaced(j).map { (j, $0) } }) }
    }

    let key: Key
    let segments: [Segment]
    let boxes: [TextBox]
    let offsets: [CGFloat]
    let advances: [CGFloat]
    let size: CGSize
    let baseline: CGFloat
    let mid: CGFloat
    let morphHeight: CGFloat

    init(key: Key, segments: [Segment], boxes: [TextBox], offsets: [CGFloat], advances: [CGFloat], size: CGSize, baseline: CGFloat, mid: CGFloat, morphHeight: CGFloat) {
        self.key = key
        self.segments = segments
        self.boxes = boxes
        self.offsets = offsets
        self.advances = advances
        self.size = size
        self.baseline = baseline
        self.mid = mid
        self.morphHeight = morphHeight
    }

    static func segments(_ text: String, count: String) -> [Segment] {
        var out: [Segment] = []
        if !count.isEmpty, count == text {
            out.reserveCapacity(text.utf8.count)
            for ch in text {
                let t = String(ch)
                out.append(Segment(text: t, numeric: ch.isASCII && ch.isNumber))
            }
            return out
        }
        if !count.isEmpty, let r = text.range(of: count) {
            out.append(Segment(text: String(text[..<r.lowerBound]), numeric: false))
            for ch in text[r] {
                let t = String(ch)
                out.append(Segment(text: t, numeric: Int(t) != nil))
            }
            out.append(Segment(text: String(text[r.upperBound...]), numeric: false))
        } else {
            out.append(Segment(text: text, numeric: false))
        }
        return out.filter { !$0.text.isEmpty }
    }

    static func digitSwap(_ previous: CounterBox, key: Key, segments: [Segment], box: (String) -> TextBox) -> CounterBox? {
        let old = previous.segments
        guard old.count == segments.count, previous.boxes.count == segments.count, previous.offsets.count == segments.count else { return nil }
        var boxes = previous.boxes
        var changed = false
        for j in 0..<segments.count {
            let a = old[j], b = segments[j]
            if a.text == b.text { continue }
            guard a.numeric, b.numeric, a.text.utf8.count == 1, b.text.utf8.count == 1 else { return nil }
            boxes[j] = box(b.text)
            changed = true
        }
        guard changed else { return nil }
        return CounterBox(key: key, segments: segments, boxes: boxes, offsets: previous.offsets, advances: previous.advances, size: previous.size, baseline: previous.baseline, mid: previous.mid, morphHeight: previous.morphHeight)
    }

    static func numericValue(_ segments: [Segment]) -> Int {
        var digits = ""
        for s in segments where s.numeric { digits += s.text }
        let value = Int(digits.prefix(18)) ?? 0
        let first = segments.firstIndex(where: \.numeric) ?? segments.endIndex
        let prefix = segments[..<first].map(\.text).joined()
        guard let sign = prefix.last, sign == "-" || sign == "\u{2212}" else { return value }
        if let before = prefix.dropLast().last, before.isLetter || before.isNumber { return value }
        return -value
    }

    static func match(_ old: [String], _ new: [String]) -> Match {
        var m = Match()
        let o = old.count, n = new.count
        var prefix = 0
        while prefix < min(o, n), old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < min(o, n) - prefix, old[o - 1 - suffix] == new[n - 1 - suffix] { suffix += 1 }
        m.source = [Int](repeating: -1, count: n)
        m.same = [Bool](repeating: false, count: n)
        var hit = [Bool](repeating: false, count: o)
        var hits = 0
        for j in 0..<n {
            let i: Int
            if j < prefix { i = j } else if j >= n - suffix { i = j - n + o } else { i = j + o - n }
            guard i >= 0, i < o, j < prefix || j >= n - suffix || i >= prefix else { continue }
            if !hit[i] { hit[i] = true; hits += 1 }
            m.source[j] = i
            m.same[j] = old[i] == new[j]
        }
        if hits < o {
            m.removed.reserveCapacity(o - hits)
            for i in 0..<o where !hit[i] { m.removed.append(i) }
        }
        return m
    }
}

extension TextSystem {
    func counterBox(_ e: Element) -> CounterBox {
        let s = e.style
        var font = e.effectiveFont
        if font.monospaced != true { font.digits = true }
        let key = CounterBox.Key(text: s.text, font: font, count: s.counterCount)
        if let c = e.textLayout as? CounterBox, c.key == key { return c }
        func textKey(_ t: String) -> TextKey {
            TextKey(text: t, font: font, lineLimit: 1, align: .start, strike: false, underline: false)
        }
        let segments = CounterBox.segments(s.text, count: s.counterCount ?? s.text)
        if let previous = e.textLayout as? CounterBox, previous.key.font == font, let c = CounterBox.digitSwap(previous, key: key, segments: segments, box: { box(for: textKey($0)) }) {
            e.textLayout = c
            return c
        }
        let boxes = segments.map { box(for: textKey($0.text)) }
        let whole = box(for: textKey(s.text))
        var offsets: [CGFloat] = []
        var advances: [CGFloat] = []
        if let line = whole.lines.first {
            var u = 0
            for seg in segments {
                let a = CGFloat(CTLineGetOffsetForStringIndex(line, u, nil))
                u += seg.text.utf16.count
                offsets.append(a + whole.origins[0].x)
                advances.append(CGFloat(CTLineGetOffsetForStringIndex(line, u, nil)) - a)
            }
        } else {
            var x: CGFloat = 0
            for b in boxes { offsets.append(x); advances.append(b.size.width); x += b.size.width }
        }
        let height = boxes.reduce(whole.size.height) { max($0, $1.size.height) }
        let baseline = whole.origins.first?.y ?? boxes.first?.origins.first?.y ?? 0
        let nsFont = cachedFont(font)
        let c = CounterBox(key: key, segments: segments, boxes: boxes, offsets: offsets, advances: advances, size: CGSize(width: whole.size.width, height: height), baseline: baseline, mid: baseline - nsFont.capHeight / 2, morphHeight: nsFont.ascender - nsFont.descender)
        e.textLayout = c
        return c
    }
}

final class CounterSweeper {
    static let shared = CounterSweeper()
    private struct Entry { weak var layer: CounterLayer? }
    private var entries: [Entry] = []
    private var due = CFTimeInterval.infinity

    func add(_ layer: CounterLayer, at: CFTimeInterval) {
        entries.append(Entry(layer: layer))
        arm(at)
    }

    var schedule: (TimeInterval, @escaping () -> Void) -> Void = { delay, block in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: block)
    }

    var isIdle: Bool { entries.isEmpty && due == .infinity }

    private func arm(_ at: CFTimeInterval) {
        guard at < due else { return }
        due = at
        schedule(max(0, at - CounterLayer.clock())) { [weak self] in
            self?.fire()
        }
    }

    private func fire() {
        due = .infinity
        let list = entries
        entries = []
        let now = CounterLayer.clock()
        var next = CFTimeInterval.infinity
        var seen = Set<ObjectIdentifier>()
        for entry in list {
            guard let layer = entry.layer, seen.insert(ObjectIdentifier(layer)).inserted, let at = layer.sweepIfDue(now) else { continue }
            entries.append(entry)
            next = min(next, at)
        }
        if next < .infinity { arm(next) }
    }
}

final class CounterLayer: LoomLayer {
    final class Glyph: CALayer {
        var segment: CounterBox.Segment
        var rendered: (UInt64, CGColor, CGFloat)?
        var rollEnd: CFTimeInterval = 0
        var leaveEnd: CFTimeInterval = 0
        var morphFrom: (CATransform3D, Float)?
        var morphTo: (CATransform3D, Float) = (CATransform3DIdentity, 1)

        init(segment: CounterBox.Segment) {
            self.segment = segment
            super.init()
            contentsGravity = .center
        }

        override init(layer: Any) {
            segment = (layer as? Glyph)?.segment ?? CounterBox.Segment(text: "", numeric: false)
            super.init(layer: layer)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func action(forKey event: String) -> CAAction? { NSNull() }
    }

    static let duration: Double = 0.42
    static let curve = CAMediaTimingFunction(controlPoints: 0.3, 0.0, 0.2, 1.0)
    static let pad: CGFloat = 4
    static let sweepSlack: CFTimeInterval = 1.0 / 30
    #if DEBUG
    static var clock: () -> CFTimeInterval = CACurrentMediaTime
    #else
    @inline(__always) static func clock() -> CFTimeInterval { CACurrentMediaTime() }
    #endif

    let clip: CALayer = {
        let l = CALayer()
        l.anchorPoint = .zero
        l.actions = ["position": NSNull(), "bounds": NSNull(), "sublayers": NSNull(), "contents": NSNull()]
        return l
    }()
    private var current: [Glyph] = []
    private var outgoing: [Glyph] = []
    private var box: CounterBox?
    private var color: CGColor?
    private var origin: CGPoint = .zero
    private var inset = Insets()
    private var align: Align = .start
    private var placed: CGPoint?
    private weak var placedHost: CALayer?
    private var slides = 0
    private var sweepAt: CFTimeInterval = 0

    var glyphCount: Int { current.count }
    var outgoingCount: Int { outgoing.filter { $0.superlayer != nil }.count }

    override func commonInit() {
        super.commonInit()
        addSublayer(clip)
    }

    func reset() {
        for g in current { g.removeFromSuperlayer() }
        for g in outgoing { g.removeFromSuperlayer() }
        clip.removeAllAnimations()
        current = []
        outgoing = []
        box = nil
        color = nil
        placed = nil
        sweepAt = 0
    }

    func rerasterize() {
        guard let box = box, current.count == box.segments.count else { return }
        for (i, g) in current.enumerated() {
            g.rendered = nil
            render(g, box, i)
        }
    }

    private static func left(_ g: Glyph, _ now: CFTimeInterval) -> Bool {
        guard now >= g.leaveEnd else { return false }
        guard let fade = g.animation(forKey: "opacity") else { return true }
        return fade.beginTime > 0 && g.convertTime(now, from: nil) >= fade.beginTime + fade.duration
    }

    private func scheduleSweep(_ at: CFTimeInterval) {
        guard sweepAt == 0 else { return }
        sweepAt = at
        CounterSweeper.shared.add(self, at: at)
    }

    func sweepIfDue(_ now: CFTimeInterval) -> CFTimeInterval? {
        guard sweepAt != 0 else { return nil }
        guard sweepAt <= now + 0.001 else { return sweepAt }
        sweepAt = 0
        var last: CFTimeInterval = 0
        outgoing.removeAll { g in
            if CounterLayer.left(g, now) {
                g.removeAllAnimations()
                g.removeFromSuperlayer()
                return true
            }
            last = max(last, CounterLayer.fadeEnd(g, now))
            return false
        }
        guard !outgoing.isEmpty else { return nil }
        sweepAt = max(last, now + CounterLayer.sweepSlack)
        return sweepAt
    }

    private static func fadeEnd(_ g: Glyph, _ now: CFTimeInterval) -> CFTimeInterval {
        guard let fade = g.animation(forKey: "opacity"), fade.beginTime > 0 else { return g.leaveEnd }
        return now + fade.beginTime + fade.duration - g.convertTime(now, from: nil)
    }

    override func configure(_ e: Element, theme: LoomTheme) {
        guard let next = e.textLayout as? CounterBox else {
            reset()
            return
        }
        let style = e.style
        show(next, color: theme.color(e.effectiveForeground, default: "text"), inset: style.padding, align: style.textAlign, reversed: style.counterReversed)
    }

    func show(_ next: CounterBox, color c: CGColor, inset nextInset: Insets, align nextAlign: Align, reversed: Bool) {
        let recolor = color.map { $0 != c } ?? false
        color = c
        let previous = box
        let changed = previous.map { $0.segments != next.segments } ?? false
        let animated = changed && !recolor && previous?.key.font == next.key.font
        inset = nextInset
        align = nextAlign
        origin = place(next, in: inset, align: align)
        let absolute = CGPoint(x: frame.minX + origin.x, y: frame.minY + origin.y)
        if animated, curve == nil, let p = placed, placedHost === superlayer {
            let dx = p.x - absolute.x
            if dx != 0, abs(dx) <= max(previous?.size.width ?? 0, next.size.width) {
                clip.add(CounterLayer.slide(CGPoint(x: dx, y: 0)), forKey: nextSlideKey())
            }
        }
        placed = absolute
        placedHost = superlayer
        clip.frame = CGRect(origin: origin, size: next.size)
        let now = animated ? CounterLayer.clock() : 0
        outgoing.removeAll { g in
            guard !animated || CounterLayer.left(g, now) else { return false }
            g.removeAllAnimations()
            g.removeFromSuperlayer()
            return true
        }
        if !animated {
            clip.removeAllAnimations()
            for g in current where !(g.animationKeys() ?? []).isEmpty {
                g.rollEnd = 0
                g.removeAllAnimations()
                g.transform = CATransform3DIdentity
                g.opacity = 1
            }
        }
        update(next, from: previous, animated: animated, reversed: reversed, now: now)
        box = next
    }

    override func layoutContent() {
        guard let box = box else { return }
        let o = place(box, in: inset, align: align)
        placed = CGPoint(x: frame.minX + o.x, y: frame.minY + o.y)
        placedHost = superlayer
        guard o != origin else { return }
        origin = o
        clip.frame = CGRect(origin: o, size: box.size)
    }

    private func place(_ box: CounterBox, in inset: Insets, align: Align) -> CGPoint {
        let content = bounds.inset(by: inset)
        let dx: CGFloat
        switch align {
        case .center: dx = ((content.width - box.size.width) / 2).rounded()
        case .end: dx = content.width - box.size.width
        default: dx = 0
        }
        let dy = max(0, ((content.height - box.size.height) / 2).rounded())
        return CGPoint(x: content.minX + max(0, dx), y: content.minY + dy)
    }

    private func nextSlideKey() -> String {
        slides &+= 1
        return "slide\(slides)"
    }

    private func render(_ g: Glyph, _ box: CounterBox, _ i: Int) {
        guard let color = color else { return }
        let b = box.boxes[i]
        let p = CounterLayer.pad
        let cs = contentsScale
        let scale = max(1, cs)
        let x = box.offsets[i]
        let frac = x - floor(x * scale) / scale
        let size = CGSize(width: b.size.width + p * 2 + 1, height: b.size.height + p * 2)
        let anchor = CGPoint(x: (p + frac + box.advances[i] / 2) / size.width, y: (p + box.mid) / size.height)
        if g.bounds.size != size {
            g.bounds = CGRect(origin: .zero, size: size)
        }
        if g.anchorPoint != anchor { g.anchorPoint = anchor }
        if g.contentsScale != cs { g.contentsScale = cs; g.rendered = nil }
        if let r = g.rendered, r.0 == b.serial, r.1 == color, r.2 == frac { return }
        g.rendered = (b.serial, color, frac)
        let inset = Insets(top: p, leading: p + frac, bottom: p, trailing: p + 1 - frac)
        if let image = TextRasterizer.shared.cached(b, color: color, size: size, scale: cs, inset: inset, align: .start, space: rasterSpace) {
            g.contents = image
            return
        }
        TextRasterizer.shared.render(b, color: color, size: size, scale: cs, inset: inset, align: .start, space: rasterSpace, async: false) { image in
            g.contents = image
        }
    }

    private static func position(_ box: CounterBox, _ i: Int) -> CGPoint {
        CGPoint(x: box.offsets[i] + box.advances[i] / 2, y: box.mid)
    }

    @inline(__always)
    static func morph(_ distance: CGFloat, height: CGFloat) -> (CATransform3D, Float) {
        TextRoll.morph(distance, height: height)
    }

    private func update(_ next: CounterBox, from previous: CounterBox?, animated: Bool, reversed: Bool, now: CFTimeInterval) {
        let old = current
        guard let previous = previous, !old.isEmpty else {
            for g in old { g.removeFromSuperlayer() }
            current = next.segments.indices.map { make(next, $0) }
            return
        }
        let m = CounterBox.match(old.map { $0.segment.text }, next.segments.map { $0.text })
        let up = CounterBox.numericValue(next.segments) >= CounterBox.numericValue(previous.segments)
        let direction: CGFloat = up != reversed ? 1 : -1
        let height = next.morphHeight
        for i in m.removed { leave(old[i], direction: direction, height: height, animated: animated, to: nil, now: now) }
        var result: [Glyph] = []
        result.reserveCapacity(next.segments.count)
        for (j, seg) in next.segments.enumerated() {
            let pos = CounterLayer.position(next, j)
            if let i = m.kept(j) {
                let g = old[i]
                g.segment = seg
                render(g, next, j)
                move(g, to: pos, animated: animated)
                result.append(g)
                continue
            }
            let revive = animated ? outgoing.firstIndex(where: { $0.segment == seg && $0.position == pos && $0.animation(forKey: "opacity") != nil }) : nil
            if let i = m.replaced(j) {
                let g = old[i]
                if revive == nil, animated, g.rollEnd > now {
                    g.segment = seg
                    render(g, next, j)
                    move(g, to: pos, animated: true)
                    result.append(g)
                    continue
                }
                leave(g, direction: direction, height: height, animated: animated, to: pos, now: now)
            }
            guard animated else {
                result.append(make(next, j))
                continue
            }
            if let k = revive {
                let g = outgoing.remove(at: k)
                render(g, next, j)
                animate(g, to: CATransform3DIdentity, opacity: 1, now: now)
                g.rollEnd = now + CounterLayer.duration
                result.append(g)
                continue
            }
            let g = make(next, j)
            let (t, o) = CounterLayer.morph(direction, height: height)
            g.transform = t
            g.opacity = o
            animate(g, to: CATransform3DIdentity, opacity: 1, now: now)
            g.rollEnd = now + CounterLayer.duration
            result.append(g)
        }
        current = result
    }

    private func make(_ box: CounterBox, _ i: Int) -> Glyph {
        let g = Glyph(segment: box.segments[i])
        g.contentsScale = contentsScale
        render(g, box, i)
        g.position = CounterLayer.position(box, i)
        clip.addSublayer(g)
        return g
    }

    private func move(_ g: Glyph, to pos: CGPoint, animated: Bool) {
        let from = g.position
        guard from != pos else { return }
        g.position = pos
        if animated {
            g.add(CounterLayer.slide(CGPoint(x: from.x - pos.x, y: from.y - pos.y)), forKey: nextSlideKey())
        }
    }

    private func leave(_ g: Glyph, direction: CGFloat, height: CGFloat, animated: Bool, to pos: CGPoint?, now: CFTimeInterval) {
        guard animated else {
            g.removeFromSuperlayer()
            return
        }
        if let pos = pos { move(g, to: pos, animated: true) }
        g.rollEnd = 0
        g.leaveEnd = now + CounterLayer.duration
        let (t, _) = CounterLayer.morph(-direction, height: height)
        animate(g, to: t, opacity: 0, now: now)
        outgoing.append(g)
        scheduleSweep(g.leaveEnd + CounterLayer.sweepSlack)
    }

    private func animate(_ g: Glyph, to transform: CATransform3D, opacity: Float, now: CFTimeInterval) {
        let (fromTransform, fromOpacity) = CounterLayer.current(g, now: now)
        g.transform = transform
        g.opacity = opacity
        g.morphFrom = (fromTransform, fromOpacity)
        g.morphTo = (transform, opacity)
        g.add(CounterLayer.basic(CounterLayer.transformTemplate, from: NSValue(caTransform3D: fromTransform), to: NSValue(caTransform3D: transform)), forKey: "transform")
        g.add(CounterLayer.basic(CounterLayer.opacityTemplate, from: fromOpacity, to: opacity), forKey: "opacity")
    }

    static func current(_ g: Glyph, now: CFTimeInterval = clock()) -> (CATransform3D, Float) {
        guard let from = g.morphFrom else { return (g.transform, g.opacity) }
        guard let begin = g.animation(forKey: "opacity")?.beginTime else {
            g.morphFrom = nil
            return (g.transform, g.opacity)
        }
        let to = g.morphTo
        guard begin > 0 else { return from }
        let t = (g.convertTime(now, from: nil) - begin) / duration
        guard t < 1 else { return to }
        let p = t <= 0 ? 0 : CGFloat(progress(t))
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * p }
        var m = from.0
        m.m11 = mix(from.0.m11, to.0.m11)
        m.m22 = mix(from.0.m22, to.0.m22)
        m.m41 = mix(from.0.m41, to.0.m41)
        m.m42 = mix(from.0.m42, to.0.m42)
        return (m, from.1 + (to.1 - from.1) * Float(p))
    }

    static func progress(_ x: Double) -> Double {
        let x1 = 0.3, y1 = 0.0, x2 = 0.2, y2 = 1.0
        func bx(_ t: Double) -> Double { ((1 - 3 * x2 + 3 * x1) * t + (3 * x2 - 6 * x1)) * t * t + 3 * x1 * t }
        func by(_ t: Double) -> Double { ((1 - 3 * y2 + 3 * y1) * t + (3 * y2 - 6 * y1)) * t * t + 3 * y1 * t }
        func dx(_ t: Double) -> Double { (3 * (1 - 3 * x2 + 3 * x1) * t + 2 * (3 * x2 - 6 * x1)) * t + 3 * x1 }
        var t = x
        for _ in 0..<8 {
            let e = bx(t) - x
            if abs(e) < 1e-7 { return by(t) }
            let d = dx(t)
            if abs(d) < 1e-6 { break }
            t -= e / d
        }
        var lo = 0.0, hi = 1.0
        t = x
        for _ in 0..<40 {
            let v = bx(t)
            if abs(v - x) < 1e-7 { break }
            if v < x { lo = t } else { hi = t }
            t = (lo + hi) / 2
        }
        return by(t)
    }

    private static let transformTemplate = template("transform")
    private static let opacityTemplate = template("opacity")

    private static func template(_ keyPath: String) -> CABasicAnimation {
        let a = CABasicAnimation(keyPath: keyPath)
        a.duration = duration
        a.timingFunction = curve
        return a
    }

    static func basic(_ template: CABasicAnimation, from: Any, to: Any) -> CABasicAnimation {
        template.fromValue = from
        template.toValue = to
        return template
    }

    static func basic(_ keyPath: String, from: Any, to: Any) -> CABasicAnimation {
        let a = CABasicAnimation(keyPath: keyPath)
        a.fromValue = from
        a.toValue = to
        a.duration = duration
        a.timingFunction = curve
        return a
    }

    static func slide(_ offset: CGPoint) -> CABasicAnimation {
        let a = basic("position", from: NSValue(point: offset), to: NSValue(point: .zero))
        a.isAdditive = true
        return a
    }
}
