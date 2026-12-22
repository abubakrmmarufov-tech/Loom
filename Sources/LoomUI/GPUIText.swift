#if (DEBUG || LOOM_BENCH) && os(macOS)
import AppKit
import CoreText
import LoomCore

final class GPUIGlyph {
    let resource = GPUIMirrorResources.makeHandle()
    let width: Int
    let height: Int
    let left: Int
    let top: Int
    let pixels: [UInt8]
    let colored: Bool
    let reusable: Bool

    private init?(width wide: Int, height tall: Int, left: Int, top: Int, colored: Bool, reusable: Bool, draw: (CGContext) -> Void) {
        guard wide > 0, tall > 0, max(wide, tall) <= GPUIText.maximumMask,
              let context = CGContext(data: nil, width: wide, height: tall, bitsPerComponent: 8, bytesPerRow: wide * 4, space: LoomRasterSpace.sRGB, bitmapInfo: LoomBitmap.bgra) else { return nil }
        draw(context)
        guard let drawn = context.makeImage()?.dataProvider?.data as Data? else { return nil }
        let bytes = [UInt8](drawn)
        guard bytes.count >= wide * tall * 4 else { return nil }
        var minX = wide, maxX = -1, minY = tall, maxY = -1
        for y in 0 ..< tall {
            for x in 0 ..< wide where bytes[(y * wide + x) * 4 + 3] != 0 {
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = y
            }
        }
        guard maxX >= 0 else { return nil }
        (minX, minY, maxX, maxY) = (max(0, minX - 1), max(0, minY - 1), min(wide - 1, maxX + 1), min(tall - 1, maxY + 1))
        width = maxX - minX + 1
        height = maxY - minY + 1
        self.left = left + minX
        self.top = top + minY
        self.colored = colored
        self.reusable = reusable && width * height <= GPUIText.spareMask
        var pixels: [UInt8] = []
        pixels.reserveCapacity(colored ? width * height * 4 : (width * height + 3) & ~3)
        for y in minY ... maxY {
            if colored {
                pixels.append(contentsOf: bytes[(y * wide + minX) * 4 ..< (y * wide + maxX + 1) * 4])
            } else {
                for x in minX ... maxX { pixels.append(bytes[(y * wide + x) * 4 + 3]) }
            }
        }
        while pixels.count % 4 != 0 { pixels.append(0) }
        self.pixels = pixels
    }

    convenience init?(_ glyph: CGGlyph, box: CGRect, font: CTFont, scale: CGFloat, origin: CGPoint, ink: CGColor, smooth: Bool, colored: Bool) {
        guard !box.isEmpty, !box.isInfinite, max(box.width, box.height) * scale <= CGFloat(GPUIText.maximumGlyph) else { return nil }
        let pad = 3
        let left = Int((box.minX * scale + origin.x).rounded(.down)) - pad, bottom = Int((box.minY * scale + origin.y).rounded(.down)) - pad
        let wide = Int((box.maxX * scale + origin.x).rounded(.up)) + pad - left, tall = Int((box.maxY * scale + origin.y).rounded(.up)) + pad - bottom
        self.init(width: wide, height: tall, left: left, top: -tall - bottom, colored: colored, reusable: true) { context in
            context.translateBy(x: 0, y: CGFloat(tall))
            context.scaleBy(x: scale, y: -scale)
            TextBox.configureGlyphDrawing(in: context, smooth: smooth)
            context.textPosition = CGPoint(x: (CGFloat(-left) + origin.x) / scale, y: (CGFloat(tall + bottom) - origin.y) / scale)
            context.setFillColor(ink)
            var glyph = glyph
            var origin = CGPoint.zero
            CTFontDrawGlyphs(font, &glyph, &origin, 1, context)
        }
    }

    convenience init?(run glyphs: ArraySlice<CGGlyph>, positions: ArraySlice<CGPoint>, font: CTFont, at origin: CGPoint, covering spots: ArraySlice<GPUIText.Spot>, scale: CGFloat, ink: CGColor, smooth: Bool) {
        let left = spots.map(\.x).min() ?? 0, top = spots.map(\.y).min() ?? 0
        let right = spots.map { $0.x + $0.glyph.width }.max() ?? 0, bottom = spots.map { $0.y + $0.glyph.height }.max() ?? 0
        self.init(width: right - left, height: bottom - top, left: left, top: top, colored: false, reusable: false) { context in
            context.translateBy(x: CGFloat(-left), y: CGFloat(bottom))
            context.scaleBy(x: scale, y: -scale)
            TextBox.configureGlyphDrawing(in: context, smooth: smooth)
            context.textPosition = origin
            context.setFillColor(ink)
            CTFontDrawGlyphs(font, Array(glyphs), Array(positions), glyphs.count, context)
        }
    }

    func touches(_ other: GPUIGlyph, dx: Int, dy: Int) -> Bool {
        let minX = max(1, dx + 1), maxX = min(width, dx + other.width) - 1, minY = max(1, dy + 1), maxY = min(height, dy + other.height) - 1
        guard minX < maxX, minY < maxY else { return false }
        for y in minY ..< maxY {
            for x in minX ..< maxX where pixels[y * width + x] != 0 && other.pixels[(y - dy) * other.width + x - dx] != 0 { return true }
        }
        return false
    }

    convenience init?(_ figure: GPUIFigureKey) {
        let area = figure.rects.reduce(CGRect.null) { $0.union($1) }
        guard !area.isNull, !area.isEmpty, !area.isInfinite else { return nil }
        let left = Int((area.minX * figure.scale).rounded(.down)) - 1, top = Int((area.minY * figure.scale).rounded(.down)) - 1
        let wide = Int((area.maxX * figure.scale).rounded(.up)) + 1 - left, tall = Int((area.maxY * figure.scale).rounded(.up)) + 1 - top
        self.init(width: wide, height: tall, left: left, top: top, colored: false, reusable: true) { context in
            context.translateBy(x: CGFloat(-left), y: CGFloat(tall + top))
            if let visible = figure.visible { context.clip(to: CGRect(x: visible.minX, y: -visible.maxY, width: visible.width, height: visible.height)) }
            context.scaleBy(x: figure.scale, y: -figure.scale)
            let shape: TextBox.BackgroundFigure = figure.radius.map { .rounded(figure.rects[0], radius: $0) } ?? .block(figure.rects)
            shape.fill(CGColor.loomSRGB(red: 1, green: 1, blue: 1, alpha: 1), fills: LoomTextFills(onEmptyCanvas: true), in: context)
        }
    }
}

struct GPUIFigureKey: Hashable {
    let rects: [CGRect]
    let radius: CGFloat?
    let scale: CGFloat
    let visible: CGRect?
    private static var masks: [GPUIFigureKey: GPUIGlyph?] = [:]

    static func spot(_ figure: TextBox.BackgroundFigure, at offset: CGPoint, in canvas: CGSize, scale: CGFloat, color: UInt32) -> GPUIText.Spot? {
        let rects: [CGRect]
        var radius: CGFloat?
        switch figure {
        case let .rounded(rect, corner): (rects, radius) = ([rect], corner)
        case let .pill(rect): rects = [rect]
        case let .block(lines): rects = lines
        }
        guard let first = rects.first, first.minX.isFinite, first.minY.isFinite else { return nil }
        func whole(_ value: CGFloat) -> CGFloat { (value * scale).rounded(.down) / scale }
        let x = whole(first.minX + offset.x), y = whole(first.minY + offset.y)
        guard abs(x) < 1e6, abs(y) < 1e6 else { return nil }
        func snapped(_ value: CGFloat) -> CGFloat { (value * 4096).rounded() / 4096 }
        let placed = rects.map { CGRect(x: snapped($0.minX + offset.x - x), y: snapped($0.minY + offset.y - y), width: snapped($0.width), height: snapped($0.height)) }
        let column = (x * scale).rounded(), row = (y * scale).rounded()
        let area = placed.reduce(CGRect.null) { $0.union($1) }.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
        let window = CGRect(x: -column, y: -row, width: canvas.width, height: canvas.height)
        let key = GPUIFigureKey(rects: placed, radius: radius, scale: scale, visible: window.contains(area) ? nil : area.intersection(window))
        if masks[key] == nil {
            if masks.count >= 1024 { masks.removeAll() }
            masks[key] = .some(GPUIGlyph(key))
        }
        guard case let mask?? = masks[key] else { return nil }
        return GPUIText.Spot(glyph: mask, x: Int(column) + mask.left, y: Int(row) + mask.top, color: color)
    }
}

final class GPUIGlyphFace {
    struct Key: Hashable {
        let font: NSFont
        let scale: CGFloat
        let ink: UInt32
    }

    let steps: CGFloat
    private let font: CTFont
    private let scale: CGFloat
    let ink: CGColor
    let smooth: Bool
    let colored: Bool
    private var glyphs: [UInt32: GPUIGlyph?] = [:]
    private static var faces: [Key: GPUIGlyphFace] = [:]
    private static var drawn = 0
    static let limit = 8192

    private init(_ font: CTFont, scale: CGFloat, ink: CGColor?) {
        self.font = font
        self.scale = scale
        self.ink = ink ?? CGColor.loomSRGB(red: 1, green: 1, blue: 1, alpha: 1)
        smooth = ink != nil
        colored = CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs)
        let size = CTFontGetSize(font) * scale
        steps = min(5, (100 / 3 / max(1, size)).rounded(.down) + 1)
    }

    static func face(_ font: CTFont, scale: CGFloat, color: UInt32, smooth: Bool) -> GPUIGlyphFace {
        let key = Key(font: font as NSFont, scale: scale, ink: smooth ? color | 0xFF : 0)
        if let face = faces[key] { return face }
        let face = GPUIGlyphFace(font, scale: scale, ink: smooth ? GPUIColor.unpacked(key.ink) : nil)
        if drawn > limit {
            faces.removeAll()
            drawn = 0
        }
        faces[key] = face
        return face
    }

    func spot(_ glyph: CGGlyph, x: CGFloat, y: CGFloat, height: Int, color: UInt32) -> GPUIText.Spot? {
        var glyph = glyph
        guard !colored else {
            let up = ((CGFloat(height) - y) * Self.rows).rounded() / Self.rows
            let row = up.rounded(.down)
            let key = UInt32(glyph) | UInt32((up - row) * Self.rows) << 16
            guard let known = glyphs[key] ?? make(glyph, key: key, rise: up - row) else { return nil }
            var box = CGRect.zero
            CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyph, &box, 1)
            let column = Int((x + box.minX * scale + 0.5).rounded(.down))
            return GPUIText.Spot(glyph: known, x: column + known.left, y: height - Int(row) + known.top, color: color)
        }
        let step = Int(((x + Self.bias) * steps).rounded(.down)), count = Int(steps)
        let phase = ((step % count) + count) % count
        let key = UInt32(glyph) << 3 | UInt32(phase)
        guard let known = glyphs[key] ?? make(glyph, key: key, fraction: (CGFloat(phase) + 0.5) / steps) else { return nil }
        let baseline = height - Int((CGFloat(height) - y + Self.bias).rounded(.down))
        return GPUIText.Spot(glyph: known, x: (step - phase) / count + known.left, y: baseline + known.top, color: color)
    }

    private static let bias: CGFloat = 1 / 1024
    private static let rows: CGFloat = 64

    private func make(_ glyph: CGGlyph, key: UInt32, fraction: CGFloat = 0, rise: CGFloat = 0) -> GPUIGlyph? {
        var glyph = glyph
        var box = CGRect.zero
        CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyph, &box, 1)
        let origin = CGPoint(x: colored ? -box.minX * scale : fraction, y: rise)
        let made = GPUIGlyph(glyph, box: box, font: font, scale: scale, origin: origin, ink: ink, smooth: smooth, colored: colored)
        glyphs[key] = .some(made)
        Self.drawn += 1
        return made
    }
}

struct GPUITextNote {
    let key: TextRasterizer.Key
    weak var text: GPUIText?
    let refused: Bool
}

final class GPUIText {
    enum Refusal: String, CaseIterable {
        case piece, spoiler, picture, quote, background, strike, underline, decoration, attribute, matrix, size
    }

    struct Spot {
        let glyph: GPUIGlyph
        let left: Int32
        let top: Int32
        let color: UInt32
        var x: Int { Int(left) }
        var y: Int { Int(top) }

        init(glyph: GPUIGlyph, x: Int, y: Int, color: UInt32) {
            self.glyph = glyph
            left = Int32(clamping: x)
            top = Int32(clamping: y)
            self.color = color
        }
    }

    static let maximumGlyph = 480
    static let maximumMask = 2048
    static let spareMask = 4096
    static var enabled = LoomGPUIHost.enabled && ProcessInfo.processInfo.environment["LOOM_GPUI_TEXT"] != "0"
    private(set) static var made = 0
    private(set) static var refused: [Refusal: Int] = [:]
    private static let plainAttributes = [NSAttributedString.Key.underlineStyle, .strokeWidth, .backgroundColor, .baselineOffset, .superscript].map { $0.rawValue as NSString }

    let width: Int
    let height: Int
    let spots: [Spot]
    let layered: Bool
    private let draw: () -> CGImage?
    private(set) lazy var picture: CGImage? = draw()

    private init(width: Int, height: Int, spots: [Spot], layered: Bool, draw: @escaping () -> CGImage?) {
        self.width = width
        self.height = height
        self.spots = spots
        self.layered = layered
        self.draw = draw
    }

    func natural(_ shown: CALayer) -> CGSize {
        let density = max(0.01, shown.contentsScale)
        return CGSize(width: CGFloat(width) / density, height: CGFloat(height) / density)
    }

    static func make(_ box: TextBox, color: CGColor, plan: TextRasterizer.Plan, scale: CGFloat) -> GPUIText? {
        if let known = box.gpuiText, known.key == plan.key, known.refused || known.text != nil { return known.text }
        var spots: [Spot] = []
        let text: GPUIText?
        if let pixels = pixels(plan, scale: scale) {
            if let refusal = refusal(box) ?? place(box, color: color, plan: plan, width: pixels.width, height: pixels.height, scale: scale, into: &spots) {
                refused[refusal, default: 0] += 1
                text = nil
            } else {
                made += 1
                text = GPUIText(width: pixels.width, height: pixels.height, spots: spots, layered: !box.backgrounds.isEmpty) { TextRasterizer.raster(plan, box: box, color: color, scale: scale) }
            }
        } else {
            refused[.size, default: 0] += 1
            text = nil
        }
        box.gpuiText = GPUITextNote(key: plan.key, text: text, refused: text == nil)
        return text
    }

    private static func pixels(_ plan: TextRasterizer.Plan, scale: CGFloat) -> (width: Int, height: Int)? {
        if plan.mode == 0 { return TextRasterizer.bitmapSize(plan.size, scale: scale).map { (width: $0.0, height: $0.1) } }
        guard plan.size.width > 0, plan.size.height > 0, let size = LoomRuntimeLimits.bitmap(width: plan.size.width, height: plan.size.height, scale: scale) else { return nil }
        let height = size.height + Int(TextLayer.outset.height * 2 * scale)
        return size.width <= LoomRuntimeLimits.bitmapSide && height <= LoomRuntimeLimits.bitmapSide ? (size.width, height) : nil
    }

    private static func refusal(_ box: TextBox) -> Refusal? {
        if box.piece != nil { return .piece }
        if !box.spoilers.isEmpty { return .spoiler }
        if !box.images.isEmpty { return .picture }
        if !box.quotes.isEmpty { return .quote }
        if !box.backgroundFills.isEmpty { return .background }
        if !box.legacyStrikes.isEmpty || !box.fills.isEmpty || box.hostLineFills.contains(where: { !$0.isEmpty }) { return .strike }
        if box.key.host == nil, box.underlined { return .underline }
        return box.hostDecoration != nil || box.hostContentFilter != nil ? .decoration : nil
    }

    private static func joins(_ spots: ArraySlice<Spot>) -> Bool {
        zip(spots, spots.dropFirst()).contains { $0.glyph.touches($1.glyph, dx: $1.x - $0.x, dy: $1.y - $0.y) }
    }

    private static func place(_ box: TextBox, color: CGColor, plan: TextRasterizer.Plan, width: Int, height: Int, scale: CGFloat, into spots: inout [Spot]) -> Refusal? {
        let at = TextLayer.origin(box, bounds: CGRect(origin: .zero, size: plan.size), inset: plan.inset, align: plan.align)
        let left = at.x + (plan.mode == 0 ? TextLayer.outset.width : 0), top = at.y + TextLayer.outset.height
        let smooth = box.smoothFonts(at: scale)
        let base = GPUIColor.packed(color)
        let fontKey = kCTFontAttributeName as NSString, delegateKey = kCTRunDelegateAttributeName as NSString
        let contextKey = kCTForegroundColorFromContextAttributeName as NSString
        for (figure, tint) in box.backgroundFigures() {
            guard let spot = GPUIFigureKey.spot(figure, at: CGPoint(x: left, y: top), in: CGSize(width: width, height: height), scale: scale, color: GPUIColor.packed(tint)) else { return .background }
            spots.append(spot)
        }
        var glyphs: [CGGlyph] = []
        var positions: [CGPoint] = []
        for (line, origin) in zip(box.lines, box.origins) {
            for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
                let count = CTRunGetGlyphCount(run)
                guard count > 0 else { continue }
                let attributes = CTRunGetAttributes(run) as NSDictionary
                if attributes[delegateKey] != nil { continue }
                if plainAttributes.contains(where: { attributes[$0] != nil }) { return .attribute }
                guard let value = attributes[fontKey], CFGetTypeID(value as CFTypeRef) == CTFontGetTypeID() else { return .attribute }
                let font = value as! CTFont
                guard CTRunGetTextMatrix(run).isIdentity else { return .matrix }
                let ink: UInt32
                if box.inkColors == nil, (attributes[contextKey] as? Bool) == true {
                    ink = base
                } else if let own = box.runInk(attributes) {
                    ink = GPUIColor.packed(own)
                } else {
                    ink = box.inkColors == nil ? 0xFF : base
                }
                if ink & 0xFF == 0 { continue }
                if glyphs.count < count {
                    glyphs = [CGGlyph](repeating: 0, count: count)
                    positions = [CGPoint](repeating: .zero, count: count)
                }
                CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
                CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
                let face = GPUIGlyphFace.face(font, scale: scale, color: ink, smooth: smooth)
                if CTFontGetSize(font) * scale > CGFloat(maximumGlyph) / 2 { return .size }
                let first = spots.count
                for index in 0 ..< count {
                    let x = (left + origin.x + positions[index].x) * scale, y = (top + origin.y - positions[index].y) * scale
                    guard x.isFinite, y.isFinite, abs(x) < 1e6, abs(y) < 1e6 else { return .size }
                    if let spot = face.spot(glyphs[index], x: x, y: y, height: height, color: ink) { spots.append(spot) }
                }
                if !face.colored, joins(spots[first...]) {
                    guard let mask = GPUIGlyph(run: glyphs[..<count], positions: positions[..<count], font: font, at: CGPoint(x: left + origin.x, y: top + origin.y),
                                               covering: spots[first...], scale: scale, ink: face.ink, smooth: smooth) else { return .size }
                    spots.removeSubrange(first...)
                    spots.append(Spot(glyph: mask, x: mask.left, y: mask.top, color: ink))
                }
            }
        }
        return nil
    }
}
#endif
