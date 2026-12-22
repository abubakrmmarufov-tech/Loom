import AppKit
import CoreText
import LoomCore

class HostTextIdentity: NSObject {
    let id: String
    let generation: UInt64
    let paletteIdentity: Int
    let filterID: AnyHashable?
    let smooth: Bool
    let font: FontSpec

    init(id: String, generation: UInt64, paletteIdentity: Int, filterID: AnyHashable?, smooth: Bool, font: FontSpec) {
        self.id = id
        self.generation = generation
        self.paletteIdentity = paletteIdentity
        self.filterID = filterID
        self.smooth = smooth
        self.font = font
    }

    override var hash: Int {
        var hasher = Hasher()
        hasher.combine(id)
        hasher.combine(generation)
        hasher.combine(paletteIdentity)
        hasher.combine(filterID)
        hasher.combine(smooth)
        hasher.combine(font)
        return hasher.finalize()
    }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? HostTextIdentity else { return false }
        return matchesRegistration(id: other.id, generation: other.generation, paletteIdentity: other.paletteIdentity, filterID: other.filterID)
            && smooth == other.smooth && font == other.font
    }

    func matchesRegistration(id: String, generation: UInt64, paletteIdentity: Int, filterID: AnyHashable?) -> Bool {
        self.id == id && self.generation == generation && self.paletteIdentity == paletteIdentity && self.filterID == filterID
    }
}

final class RegisteredHostTextIdentity: HostTextIdentity {
    var raster: (key: TextRasterizer.Key, image: CGImage)?
}

public struct TextKey: Hashable {
    struct ContentHash: Hashable {
        var value: Int?

        static func == (a: ContentHash, b: ContentHash) -> Bool { true }
        func hash(into h: inout Hasher) {}
    }

    var text: String { didSet { contentHash.value = nil } }
    var font: FontSpec
    var lineLimit: Int
    var align: Align
    var strike: Bool
    var underline: Bool
    var markdown: String = ""
    var ink: ColorRef? = nil
    var boldInk: ColorRef? = nil
    var spans: Value = .null { didSet { contentHash.value = nil } }
    var linkWeight: String = ""
    var truncation: UInt8 = 0
    var smooth: Bool = false
    var host: HostTextIdentity? = nil
    var legacyStrike = false
    var firstLineIndent: CGFloat = 0
    var hostFallback = false
    var naturalAlignment = false
    var secret = false
    var linkInk: ColorRef? = nil
    var kern: CGFloat = 0
    private(set) var contentHash = ContentHash()

    static let balance: UInt8 = 3
    static let clip: UInt8 = 4
    var truncates: Bool { truncation == 1 || truncation == 2 }

    private var freshContentHash: Int { spans.isNull ? text.hashValue : spans.hashValue }

    func hashingContentOnce() -> TextKey {
        guard contentHash.value == nil else { return self }
        var key = self
        key.contentHash.value = freshContentHash
        return key
    }

    public func hash(into h: inout Hasher) {
        h.combine(contentHash.value ?? freshContentHash)
        h.combine(font.size)
        h.combine(lineLimit)
        if firstLineIndent > 0 { h.combine(firstLineIndent) }
        if let host { h.combine(host) }
        if naturalAlignment { h.combine(naturalAlignment) }
        if kern != 0 { h.combine(kern) }
    }
}

final class LoomGlyphInk {
    private struct Slot {
        var glyph: UInt32 = .max
        var minX: Float = 0
        var minY: Float = 0
        var maxX: Float = 0
        var maxY: Float = 0
    }

    static let shared = LoomGlyphInk()
    private static let slots = 256
    private static let fontLimit = 64
    private final class Table {
        let font: CTFont
        var slots = [Slot](repeating: Slot(), count: LoomGlyphInk.slots)

        init(_ font: CTFont) { self.font = font }
    }

    private let lock = NSLock()
    private var tables: [ObjectIdentifier: Table] = [:]
    private var glyphs: [CGGlyph] = []
    private var positions: [CGPoint] = []

    func purge() {
        lock.lock()
        tables.removeAll()
        glyphs = []
        positions = []
        lock.unlock()
    }

    private func table(_ font: CTFont) -> Table {
        let id = ObjectIdentifier(font)
        if let t = tables[id] { return t }
        if tables.count >= LoomGlyphInk.fontLimit { tables.removeAll() }
        let t = Table(font)
        tables[id] = t
        return t
    }

    func bounds(_ line: CTLine, into b: inout (minX: CGFloat, minY: CGFloat, maxX: CGFloat, maxY: CGFloat)) -> Bool {
        let runs = CTLineGetGlyphRuns(line) as NSArray
        for r in 0..<runs.count {
            let run = runs[r] as! CTRun
            let n = CTRunGetGlyphCount(run)
            guard n > 0 else { continue }
            guard let font = loomRunFont(run), !CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs) else { return false }
            lock.lock()
            defer { lock.unlock() }
            if n > glyphs.count {
                glyphs = [CGGlyph](repeating: 0, count: n)
                positions = [CGPoint](repeating: .zero, count: n)
            }
            let range = CFRange(location: 0, length: n)
            CTRunGetGlyphs(run, range, &glyphs)
            CTRunGetPositions(run, range, &positions)
            let t = table(font)
            for k in 0..<n {
                var g = glyphs[k]
                let i = Int(g) & (LoomGlyphInk.slots - 1)
                if t.slots[i].glyph != UInt32(g) {
                    var rect = CGRect.zero
                    CTFontGetBoundingRectsForGlyphs(font, .default, &g, &rect, 1)
                    t.slots[i] = rect.isEmpty ? Slot(glyph: UInt32(g), minX: 1, minY: 1, maxX: 0, maxY: 0) : Slot(glyph: UInt32(g), minX: Float(rect.minX), minY: Float(rect.minY), maxX: Float(rect.maxX), maxY: Float(rect.maxY))
                }
                let s = t.slots[i]
                guard s.maxX >= s.minX else { continue }
                let x = positions[k].x, y = positions[k].y
                b.minX = min(b.minX, x + CGFloat(s.minX))
                b.maxX = max(b.maxX, x + CGFloat(s.maxX))
                b.minY = min(b.minY, y + CGFloat(s.minY))
                b.maxY = max(b.maxY, y + CGFloat(s.maxY))
            }
        }
        return true
    }
}

func loomRunFont(_ run: CTRun) -> CTFont? {
    guard let font = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName],
          CFGetTypeID(font as CFTypeRef) == CTFontGetTypeID() else { return nil }
    return (font as! CTFont)
}

struct TextInk: Equatable {
    let ref: ColorRef?
    let fallback: String
}

final class TextBox {
    private static let serialLock = NSLock()
    private static var nextSerial: UInt64 = 0
    let serial: UInt64 = {
        TextBox.serialLock.lock()
        defer { TextBox.serialLock.unlock() }
        TextBox.nextSerial &+= 1
        return TextBox.nextSerial
    }()
    let key: TextKey
    let checksHostRegistration: Bool
    let width: CGFloat
    let lines: [CTLine]
    let origins: [CGPoint]
    let size: CGSize
    var links: [(range: NSRange, target: String)] = []
    var actions: [LoomHostTextAction] = []
    var backgrounds: [(range: NSRange, color: CGColor, ascent: CGFloat, descent: CGFloat, badge: Bool, block: Bool, pad: CGFloat, pill: Bool)] = []
    var string: NSString = ""
    var lineHeight: CGFloat = 0
    var spoilers: [NSRange] = []
    var emojis: [(range: NSRange, id: String)] = []
    var images: [(range: NSRange, image: CGImage)] = []
    var imageScale: CGFloat = 2
    var inks: [TextInk] = []
    var backgroundInks: [ColorRef] = []
    var imageNames: [String] = []
    var paletteIdentity = 0
    private(set) var inkColors: [CGColor]?
    private(set) var inkVersion = 0
    var hasStrike = false
    var legacyStrikes: [LoomLegacyStrike] = []
    var hiddenBackground = false
    var hostSpans: LoomParsedSpans?
    var quotes: [TextQuote] = []
    var backgroundFills: [(rect: CGRect, color: CGColor)] = []
    var fills: [(rect: CGRect, color: CGColor)] = []
    var hostLineFills: [[(rect: CGRect, color: CGColor)]] = []
    var hostContentFilter: LoomHostTextContentFilter?
    var hostSpoilerRects: [CGRect]?
    var hostSpoilerReveal: (() -> Void)?
    var hostSpoilerColor: CGColor?
    var hostSpoilerMaskBounds: CGRect?
    var hostEmojiRects: [CGRect]?
    var hostInlineMediaTint: CGColor?
    var nativeParagraph: LoomTextKitParagraph?
    var hostDecoration: LoomHostTextDecoration?
    var hostSelectionGeometry: LoomHostTextDecoration.SelectionGeometry?
    var selectionGeometry: LoomHostTextDecoration.SelectionGeometry? { hostDecoration?.selectionGeometry ?? hostSelectionGeometry }
    var usesRectangularSelection = false
    var rastersOnMain: Bool { hostDecoration != nil }

    var themed: Bool { !inks.isEmpty || !backgroundInks.isEmpty || !imageNames.isEmpty || hiddenBackground || !quotes.isEmpty }

    var recolorable: Bool { ((!hasStrike && !usesNativeFont) || inks.isEmpty) && !hiddenBackground && quotes.isEmpty }

    private var usedInks: [Int] = []
    private var drawnColors: [CGColor?] = []
    private var truncationInk: ColorRef?

    var ownsEveryColor: Bool { !inks.isEmpty && emojis.isEmpty && images.isEmpty && quotes.isEmpty && legacyStrikes.isEmpty && key.host == nil }

    private func colors(_ theme: LoomTheme) -> [CGColor?] {
        usedInks.map { theme.color(inks[$0].ref, default: inks[$0].fallback) } + backgroundInks.map { theme.colorOrNil($0) }
    }

    func noteColors(_ text: LoomCoreTextBackend.Label, _ theme: LoomTheme) {
        guard !inks.isEmpty || !backgroundInks.isEmpty else { return }
        var used = Set<Int>()
        if !inks.isEmpty {
            text.collectInks(&used, limit: inks.count)
            if truncated { used.formUnion(inks.indices) }
        }
        usedInks = used.sorted()
        drawnColors = colors(theme)
        truncationInk = key.font.style.flatMap(theme.nativeRichTruncationInk)
    }

    func keepsColors(_ theme: LoomTheme) -> Bool {
        imageNames.isEmpty && quotes.isEmpty && !drawnColors.isEmpty && colors(theme) == drawnColors
            && (!truncated || key.font.style.flatMap(theme.nativeRichTruncationInk) == truncationInk)
    }

    func recolor(_ theme: LoomTheme) {
        guard paletteIdentity != theme.identity else { return }
        paletteIdentity = theme.identity
        guard themed else { return }
        if !inks.isEmpty { inkColors = inks.map { theme.color($0.ref, default: $0.fallback) } }
        if !backgroundInks.isEmpty {
            for i in 0..<min(backgrounds.count, backgroundInks.count) {
                backgrounds[i].color = theme.colorOrNil(backgroundInks[i]) ?? backgrounds[i].color
            }
        }
        if !imageNames.isEmpty {
            for i in 0..<min(images.count, imageNames.count) {
                if let image = theme.images?(imageNames[i]) { images[i].image = image }
            }
        }
        drawnColors = colors(theme)
        inkVersion &+= 1
        inkResolved = false
    }

    func runInk(_ attributes: NSDictionary) -> CGColor? {
        if let colors = inkColors, let i = attributes[LoomCoreTextBackend.inkKey.rawValue as NSString] as? Int, i < colors.count { return colors[i] }
        guard let value = LoomCoreTextBackend.foreground(attributes) else { return nil }
        if let value = value as? NSColor { return value.cgColor }
        if CFGetTypeID(value as CFTypeRef) == CGColor.typeID { return (value as! CGColor) }
        return nil
    }

    enum SpoilerMode {
        case hidden
        case shown
        case only
    }
    var wrapped = false
    var truncated = false
    var truncationSource: CTLine?
    var rasterized = false
    weak var liveLayer: TextLayer?
    #if (DEBUG || LOOM_BENCH) && os(macOS)
    var canReuseWrappedLines = false
    var gpuiText: GPUITextNote?
    var gpuiPlaced: GPUIText.Placed?
    #endif
    var piece: (from: Int, to: Int)?
    private(set) var pieceSource: UInt64 = 0

    private var glyphInk: CGColor?? = .none
    private var inkResolved = false

    static let inkPad = 3

    static func inkBounds(lines: [CTLine], origins: [CGPoint]) -> CGRect {
        var out = CGRect.null
        for (line, origin) in zip(lines, origins) {
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                let bounds = CTRunGetImageBounds(run, nil, CFRange(location: 0, length: 0))
                if !bounds.isEmpty {
                    out = out.union(CGRect(x: origin.x + bounds.minX, y: origin.y - bounds.maxY, width: bounds.width, height: bounds.height))
                }
            }
        }
        return out
    }

    var hostGlyphInk: CGRect?
    private static let inkLock = NSLock()
    private var cachedInk: CGRect?
    private var lineInk: [(top: CGFloat, bottom: CGFloat)]?
    private var servingLimit = CGFloat.nan
    private var pickerRun: PickerEmojiRaster.Run?

    func emojiRun() -> PickerEmojiRaster.Run? {
        if let cached = Self.inkLock.withLock({ pickerRun }) { return cached }
        guard let line = lines.first, let run = PickerEmojiRaster.Run(line) else { return nil }
        Self.inkLock.withLock { pickerRun = run }
        return run
    }

    func ink() -> CGRect? {
        guard key.host != nil || (backgrounds.isEmpty && images.isEmpty && spoilers.isEmpty && quotes.isEmpty) else { return nil }
        if let cached = Self.inkLock.withLock({ cachedInk }) { return cached }
        guard let ink = measureInk() else { return nil }
        Self.inkLock.withLock { cachedInk = ink }
        return ink
    }

    private func measureInk() -> CGRect? {
        if let piece { return pieceInk(piece) }
        if key.host != nil {
            var out = hostGlyphInk ?? TextBox.inkBounds(lines: lines, origins: origins)
            for fill in backgroundFills where !fill.rect.isEmpty { out = out.union(fill.rect) }
            for fill in fills where !fill.rect.isEmpty { out = out.union(fill.rect) }
            for line in hostLineFills {
                for fill in line where !fill.rect.isEmpty { out = out.union(fill.rect) }
            }
            if let bounds = hostDecoration?.bounds, !bounds.isEmpty { out = out.union(bounds) }
            return out.isNull ? .zero : out
        }
        let decorated = key.underline || key.strike || !key.spans.isNull || key.markdown == LoomRichMarkdown.mode
        var out = CGRect.null
        for (line, o) in zip(lines, origins) {
            var b = (minX: CGFloat.infinity, minY: CGFloat.infinity, maxX: -CGFloat.infinity, maxY: -CGFloat.infinity)
            guard LoomGlyphInk.shared.bounds(line, into: &b) else { return nil }
            if decorated {
                let t = CTLineGetBoundsWithOptions(line, [])
                b = (min(b.minX, t.minX), min(b.minY, t.minY), max(b.maxX, t.maxX), max(b.maxY, t.maxY))
            }
            guard b.maxX > b.minX, b.maxY > b.minY else { continue }
            out = out.union(CGRect(x: o.x + b.minX, y: o.y - b.maxY, width: b.maxX - b.minX, height: b.maxY - b.minY))
        }
        return out.isNull ? .zero : out
    }

    var singleInk: CGColor?? {
        if inkResolved { return glyphInk }
        inkResolved = true
        glyphInk = singleInk(lines)
        return glyphInk
    }

    private func singleInk(_ lines: [CTLine]) -> CGColor?? {
        let fontKey = kCTFontAttributeName as NSString
        var first: CGColor?
        var seen = false
        for line in lines {
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                let color = runInk(attributes)
                if let color, color.alpha == 0 { continue }
                if let font = attributes[fontKey], CFGetTypeID(font as CFTypeRef) == CTFontGetTypeID(), CTFontGetSymbolicTraits(font as! CTFont).contains(.traitColorGlyphs) { return .none }
                if !seen {
                    first = color
                    seen = true
                } else if first != color {
                    return .none
                }
            }
        }
        return .some(first)
    }

    private let usesNativeFont: Bool

    init(key: TextKey, width: CGFloat, lines: [CTLine], origins: [CGPoint], size: CGSize, usesNativeFont: Bool = false) {
        self.usesNativeFont = usesNativeFont
        self.key = key
        self.checksHostRegistration = key.host != nil || key.hostFallback
        self.width = width
        self.lines = lines
        self.origins = origins
        self.size = size
    }

    func serves(_ w: CGFloat) -> Bool {
        if key.host != nil { return w >= size.width - 0.5 }
        if width == w { return true }
        if size.width <= w && w <= width && (lines.count <= 1 || !truncated || keepsTruncationWhenNarrowed) { return true }
        if w > width, !truncated, quotes.isEmpty, key.firstLineIndent == 0, key.truncation != TextKey.balance, size.width <= w {
            return w < maxServingWidth()
        }
        return false
    }

    private var keepsTruncationWhenNarrowed: Bool {
        key.truncation == 0 && key.firstLineIndent == 0 && quotes.isEmpty
    }

    private func maxServingWidth() -> CGFloat {
        guard lines.count > 1 else { return .greatestFiniteMagnitude }
        let cached = Self.inkLock.withLock { servingLimit }
        if !cached.isNaN { return cached }
        let value = computeServingLimit()
        Self.inkLock.withLock { servingLimit = value }
        return value
    }

    private func computeServingLimit() -> CGFloat {
        var limit = CGFloat.greatestFiniteMagnitude
        let totalLength = string.length
        for i in 0 ..< lines.count - 1 {
            let r0 = CTLineGetStringRange(lines[i])
            let r1 = CTLineGetStringRange(lines[i + 1])
            let end0 = r0.location + r0.length
            guard end0 > r0.location, end0 <= totalLength, r1.location == end0, r1.length > 0, r1.location + r1.length <= totalLength else {
                return width
            }
            let tail = string.character(at: end0 - 1)
            if tail == 0x0A || tail == 0x0D || tail == 0x2028 || tail == 0x2029 {
                continue
            }
            guard tail == 0x20 else { return width }
            var p = r1.location
            let r1End = r1.location + r1.length
            while p < r1End {
                let c = string.character(at: p)
                if (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) {
                    p += 1
                } else {
                    break
                }
            }
            guard p > r1.location else { return width }
            let x0 = CTLineGetOffsetForStringIndex(lines[i + 1], r1.location, nil)
            let x1 = CTLineGetOffsetForStringIndex(lines[i + 1], p, nil)
            guard abs(x0) < 0.5, x1 > x0 else { return width }
            let lineFull = CGFloat(CTLineGetTypographicBounds(lines[i], nil, nil, nil))
            let needed = floor(lineFull + (x1 - x0) - 2)
            if needed < limit { limit = needed }
        }
        return limit
    }

    func smoothFonts(at scale: CGFloat) -> Bool { key.smooth || ((key.host != nil || usesNativeFont || key.font.designName == "app") && scale == 1) }

    var rasterOwner: AnyObject {
        if let host = key.host { return host }
        return self
    }

    func draw(in ctx: CGContext, color: CGColor, height: CGFloat, backingScale: CGFloat = 1, selection: (range: NSRange, color: CGColor)? = nil, spoiler: SpoilerMode = .hidden, isolated: Bool = false, onEmptyCanvas: Bool = false, within visible: ClosedRange<CGFloat>? = nil) {
        if key.host != nil {
            drawHost(in: ctx, color: color, backingScale: backingScale, selection: selection, spoiler: spoiler)
            return
        }
        drawSelection(selection, in: ctx)
        if !quotes.isEmpty || !backgrounds.isEmpty {
            let fills = LoomTextFills(onEmptyCanvas: onEmptyCanvas && selection == nil)
            drawQuotes(in: ctx, fills: fills)
            drawBackgrounds(in: ctx, fills: fills)
        }
        let restore = !isolated || !images.isEmpty
        if restore { ctx.saveGState() }
        if !spoilers.isEmpty, spoiler != .shown {
            let rects = spoilerRects()
            if spoiler == .only {
                ctx.clip(to: rects)
            } else {
                ctx.addRects(rects)
                ctx.addRect(ctx.boundingBoxOfClipPath)
                ctx.clip(using: .evenOdd)
            }
        }
        Self.configureGlyphDrawing(in: ctx, smooth: smoothFonts(at: backingScale))
        ctx.setFillColor(color)
        ctx.setStrokeColor(color)
        let recolored = inkColors != nil
        if let piece {
            drawPiece(piece, recolored: recolored, color: color, in: ctx)
            if underlined { drawUnderlines(height: height, color: color, in: ctx) }
            if restore { ctx.restoreGState() }
            return
        }
        let spans = visible != nil ? inkSpans() : []
        for (i, (line, o)) in zip(lines, origins).enumerated() {
            if let visible, i < spans.count, spans[i].bottom < visible.lowerBound || spans[i].top > visible.upperBound { continue }
            ctx.textPosition = o
            if recolored {
                drawRuns(line, at: o, color: color, in: ctx)
            } else if usesNativeFont && !inks.isEmpty || TextBox.drifts(line) {
                for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                    ctx.textPosition = o
                    CTRunDraw(run, ctx, CFRange(location: 0, length: 0))
                }
            } else {
                CTLineDraw(line, ctx)
            }
        }
        if !legacyStrikes.isEmpty { drawLegacyStrikes(color: color, in: ctx) }
        if underlined { drawUnderlines(height: height, color: color, in: ctx) }
        if restore { ctx.restoreGState() }
        if !images.isEmpty { drawImages(in: ctx, spoiler: spoiler) }
    }

    private var drawsLineByLine: Bool {
        key.host == nil && piece == nil && inkColors == nil && spoilers.isEmpty && images.isEmpty && quotes.isEmpty && legacyStrikes.isEmpty
            && !underlined && !backgrounds.contains { $0.badge }
    }

    var drawsInBands: Bool {
        drawsLineByLine && !backgrounds.contains { $0.pill || $0.block }
    }

    private func inkSpans(reusing known: ArraySlice<(top: CGFloat, bottom: CGFloat)> = []) -> [(top: CGFloat, bottom: CGFloat)] {
        if let cached = Self.inkLock.withLock({ lineInk }) { return cached }
        let spans = Array(known) + zip(lines, origins).dropFirst(known.count).map { inkSpan($0, at: $1) }
        Self.inkLock.withLock { lineInk = spans }
        return spans
    }

    private func inkSpan(_ line: CTLine, at origin: CGPoint) -> (top: CGFloat, bottom: CGFloat) {
        var ink = (minX: CGFloat.infinity, minY: CGFloat.infinity, maxX: -CGFloat.infinity, maxY: -CGFloat.infinity)
        guard LoomGlyphInk.shared.bounds(line, into: &ink) else {
            let bounds = TextBox.inkBounds(lines: [line], origins: [origin])
            return bounds.isNull ? (origin.y, origin.y) : (bounds.minY - CGFloat(TextBox.inkPad), bounds.maxY + CGFloat(TextBox.inkPad))
        }
        let typographic = CTLineGetBoundsWithOptions(line, [])
        return (origin.y - max(ink.maxY, typographic.maxY) - CGFloat(TextBox.inkPad), origin.y - min(ink.minY, typographic.minY) + CGFloat(TextBox.inkPad))
    }

    private typealias Background = (range: NSRange, color: CGColor, ascent: CGFloat, descent: CGFloat, badge: Bool, block: Bool, pad: CGFloat, pill: Bool)

    private func sameBackground(_ a: Background, _ b: Background) -> Bool {
        a.range == b.range && a.color == b.color && a.ascent == b.ascent && a.descent == b.descent && a.block == b.block && a.pad == b.pad && a.pill == b.pill
    }

    func continues(_ old: TextBox) -> Bool {
        lines.count > 2 && old.lines.count > 2 && lines[0] === old.lines[0]
    }

    func unchangedHeight(since old: TextBox) -> CGFloat? {
        guard drawsLineByLine, old.drawsLineByLine, usesNativeFont == old.usesNativeFont, key.smooth == old.key.smooth,
              key.font == old.key.font, lineHeight == old.lineHeight else { return nil }
        var kept = 0
        while kept < min(lines.count, old.lines.count), lines[kept] === old.lines[kept], origins[kept] == old.origins[kept] { kept += 1 }
        guard kept > 1, kept < lines.count else { return nil }
        let oldSpans = old.inkSpans(), spans = inkSpans(reusing: oldSpans[..<kept])
        var same = 0
        while same < min(backgrounds.count, old.backgrounds.count), sameBackground(backgrounds[same], old.backgrounds[same]) { same += 1 }
        let changed = backgrounds[same...] + old.backgrounds[same...]
        let earliest = changed.map(\.range.location).min() ?? .max
        func end(_ line: Int) -> Int {
            let range = CTLineGetStringRange(lines[line])
            return range.location + range.length
        }
        while kept > 0, end(kept - 1) > earliest { kept -= 1 }
        for background in backgrounds[..<same].reversed() {
            guard kept > 0, NSMaxRange(background.range) >= end(kept - 1) else { break }
            while kept > 0, end(kept - 1) > background.range.location { kept -= 1 }
        }
        guard kept > 1 else { return nil }
        let top = origins[kept - 1].y - lineHeight
        guard (spans[kept...] + oldSpans[kept...]).allSatisfy({ $0.top > top }), changed.allSatisfy({ $0.ascent + TextBox.blockPad * 2 < lineHeight * 2 }) else { return nil }
        return top
    }

    private func drawHost(in ctx: CGContext, color: CGColor, backingScale: CGFloat, selection: (range: NSRange, color: CGColor)?, spoiler: SpoilerMode) {
        ctx.saveGState()
        Self.configureGlyphDrawing(in: ctx, smooth: smoothFonts(at: backingScale))
        drawSelection(selection, in: ctx)
        if !quotes.isEmpty, spoiler != .only { drawQuotes(in: ctx) }
        if let decoration = hostDecoration {
            decoration.draw(ctx, spoiler == .only ? .glyphsOnly : .full) {
                if decoration.clipsGlyphsToSelection {
                    guard let selection else { return }
                    let clip = self.selectionRects(selection.range)
                    guard !clip.isEmpty else { return }
                    ctx.saveGState()
                    ctx.clip(to: clip)
                }
                self.drawHostGlyphs(in: ctx, color: color, spoiler: spoiler)
                if decoration.clipsGlyphsToSelection { ctx.restoreGState() }
            }
        } else {
            drawHostGlyphs(in: ctx, color: color, spoiler: spoiler)
        }
        ctx.restoreGState()
    }

    private func drawHostGlyphs(in ctx: CGContext, color: CGColor, spoiler: SpoilerMode) {
        ctx.saveGState()
        if !spoilers.isEmpty, spoiler != .shown {
            let rects = spoilerRects()
            if spoiler == .only {
                ctx.clip(to: rects)
            } else {
                ctx.addRects(rects)
                ctx.addRect(hostSpoilerMaskBounds ?? ctx.boundingBoxOfClipPath)
                ctx.clip(using: .evenOdd)
            }
        }
        drawFills(backgroundFills, in: ctx)
        ctx.setFillColor(color)
        ctx.setStrokeColor(color)
        for (index, (line, origin)) in zip(lines, origins).enumerated() {
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                drawHostRun(run, at: origin, range: CFRange(location: 0, length: CTRunGetGlyphCount(run)), in: ctx)
            }
            if hostLineFills.indices.contains(index), !hostLineFills[index].isEmpty {
                drawFills(hostLineFills[index], in: ctx)
                ctx.setFillColor(color)
            }
        }
        drawFills(fills, in: ctx)
        ctx.restoreGState()
    }

    static func drifts(_ line: CTLine) -> Bool {
        for run in CTLineGetGlyphRuns(line) as! [CTRun] where CTRunGetStatus(run).contains(.rightToLeft) {
            var advances = [CGSize](repeating: .zero, count: CTRunGetGlyphCount(run))
            guard !advances.isEmpty else { continue }
            CTRunGetAdvances(run, CFRange(location: 0, length: 0), &advances)
            if abs(advances.reduce(0) { $0 + $1.height }) > 0.001 { return true }
        }
        return false
    }

    static func configureGlyphDrawing(in ctx: CGContext, smooth: Bool) {
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSubpixelPositioning(true)
        ctx.setShouldSubpixelPositionFonts(true)
        ctx.setAllowsFontSmoothing(smooth)
        ctx.setShouldSmoothFonts(smooth)
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    }

    private func drawSelection(_ selection: (range: NSRange, color: CGColor)?, in ctx: CGContext) {
        guard let selection else { return }
        let rects = selectionRects(selection.range)
        guard let height = rects.map(\.height).min() else { return }
        ctx.setFillColor(selection.color)
        if usesRectangularSelection {
            ctx.addRects(rects.map(\.standardized))
        } else {
            ctx.addPath(LoomSelectionShape.path(rects, radius: LoomSelectionShape.radius(lineHeight: height)))
        }
        ctx.fillPath()
    }

    func drawHostRun(_ run: CTRun, at origin: CGPoint, range: CFRange, in ctx: CGContext) {
        ctx.textPosition = origin
        if let filter = hostContentFilter {
            filter.draw(run, in: ctx, range: range)
        } else {
            CTRunDraw(run, ctx, range)
        }
    }

    private func drawFills(_ fills: [(rect: CGRect, color: CGColor)], in ctx: CGContext) {
        for fill in fills {
            ctx.setFillColor(fill.color)
            ctx.fill(fill.rect)
        }
    }

    private func drawRuns(_ line: CTLine, at origin: CGPoint, color: CGColor, in ctx: CGContext) {
        let fontKey = kCTFontAttributeName as NSString
        var glyphs: [CGGlyph] = []
        var positions: [CGPoint] = []
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let font = attributes[fontKey], CFGetTypeID(font as CFTypeRef) == CTFontGetTypeID() else {
                CTRunDraw(run, ctx, CFRange(location: 0, length: 0))
                continue
            }
            let fill = runInk(attributes) ?? color
            if fill.alpha == 0 { continue }
            if glyphs.count < count {
                glyphs = [CGGlyph](repeating: 0, count: count)
                positions = [CGPoint](repeating: .zero, count: count)
            }
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            ctx.textPosition = origin
            ctx.setFillColor(fill)
            CTFontDrawGlyphs(font as! CTFont, glyphs, positions, count, ctx)
        }
        ctx.setFillColor(color)
    }

    var underlined: Bool {
        if key.underline { return true }
        return !key.spans.isNull && LoomSpans.hasUnderline(key.spans)
    }

    private func underlines(_ line: CTLine) -> [(minX: CGFloat, maxX: CGFloat, attributes: NSDictionary, slabs: [(minX: CGFloat, maxX: CGFloat)]?)] {
        (CTLineGetGlyphRuns(line) as! [CTRun]).compactMap { run in
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard attributes[LoomCoreTextBackend.underlineKey.rawValue as NSString] != nil else { return nil }
            let range = CTRunGetStringRange(run)
            let lower = floor(CTLineGetOffsetForStringIndex(line, range.location, nil))
            let upper = ceil(CTLineGetOffsetForStringIndex(line, range.location + range.length, nil))
            let slabs = piece.map { piece in
                if attributes[LoomCoreTextBackend.truncationTokenKey.rawValue as NSString] != nil {
                    return piece.from <= -1 && -1 < piece.to ? [(minX: -TextBox.pieceEdge, maxX: TextBox.pieceEdge)] : []
                }
                return pieceSlabs(run, piece, anyDirection: true) ?? []
            }
            return (min(lower, upper), max(lower, upper), attributes, slabs)
        }
    }

    private func drawUnderlines(height: CGFloat, color: CGColor, in ctx: CGContext) {
        ctx.translateBy(x: 0, y: height)
        ctx.scaleBy(x: 1, y: -1)
        for (line, o) in zip(lines, origins) {
            for underline in underlines(line) {
                ctx.setFillColor(runInk(underline.attributes) ?? color)
                let rect = CGRect(x: o.x + underline.minX, y: height - o.y - 2, width: underline.maxX - underline.minX, height: 1)
                guard let slabs = underline.slabs else {
                    ctx.fill(rect)
                    continue
                }
                for slab in slabs {
                    let minX = pieceDevice(o.x + slab.minX, x: slab.minX, in: ctx), maxX = pieceDevice(o.x + slab.maxX, x: slab.maxX, in: ctx)
                    guard maxX > minX else { continue }
                    ctx.saveGState()
                    ctx.clip(to: CGRect(x: minX, y: rect.minY, width: maxX - minX, height: rect.height))
                    ctx.fill(rect)
                    ctx.restoreGState()
                }
            }
        }
        ctx.setFillColor(color)
    }

    private func drawImages(in ctx: CGContext, spoiler: SpoilerMode) {
        let scale = max(1, abs(ctx.ctm.a))
        let rects = embeddedRects(images.map { $0.range })
        for (item, rect) in zip(images, rects) {
            guard let rect = rect else { continue }
            if spoiler != .shown, isSpoiler(item.range) != (spoiler == .only) { continue }
            let image = item.image
            let w = CGFloat(image.width) / imageScale, h = CGFloat(image.height) / imageScale
            let x = floor((rect.midX - w / 2) * scale) / scale
            let y = floor((rect.midY - h / 2 + 1) * scale) / scale
            ctx.saveGState()
            ctx.translateBy(x: x, y: y + h)
            ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            ctx.restoreGState()
        }
    }

    static let codePad: CGFloat = 4
    static let pillPad: CGFloat = 10
    static let badgeTrail: CGFloat = 3
    static let badgeGrow: CGFloat = 2

    func isSpoiler(_ range: NSRange) -> Bool {
        spoilers.contains { NSIntersectionRange($0, range).length > 0 }
    }

    func spoilerRects() -> [CGRect] {
        if let hostSpoilerRects { return hostSpoilerRects }
        return rects(for: spoilers)
    }

    func rects(for ranges: [NSRange]) -> [CGRect] {
        var out: [CGRect] = []
        for i in 0..<lines.count {
            let line = lines[i]
            let r = CTLineGetStringRange(line)
            let lineRange = NSRange(location: r.location, length: r.length)
            var descent: CGFloat = 0, leading: CGFloat = 0
            _ = CTLineGetTypographicBounds(line, nil, &descent, &leading)
            let y = origins[i].y - lineHeight + 2
            let h = lineHeight + ceil(descent - leading)
            for sourceRange in ranges {
                let range = NSIntersectionRange(sourceRange, lineRange)
                guard range.length > 0 else { continue }
                for span in visualSpans(range, in: line) {
                    out.append(CGRect(x: span.lowerBound + origins[i].x, y: y, width: span.upperBound - span.lowerBound, height: h))
                }
            }
        }
        return out
    }

    func emojiRects() -> [(rect: CGRect, id: String, spoiler: Bool)] {
        if let hostEmojiRects {
            return zip(hostEmojiRects, emojis).map { rect, emoji in
                let center = CGRect(x: rect.midX, y: rect.midY, width: 1, height: 1)
                return (rect, emoji.id, hostSpoilerRects?.contains { $0.intersects(center) } == true)
            }
        }
        let rects = embeddedRects(emojis.map { $0.range })
        return zip(rects, emojis).compactMap { rect, emoji in
            guard let rect else { return nil }
            return (rect, emoji.id, isSpoiler(emoji.range))
        }
    }

    func embeddedRects(_ ranges: [NSRange]) -> [CGRect?] {
        Self.embeddedRects(ranges, lines: lines, origins: origins, truncated: truncated)
    }

    static func embeddedRects(_ ranges: [NSRange], lines: [CTLine], origins: [CGPoint], truncated: Bool = true) -> [CGRect?] {
        var out = [CGRect?](repeating: nil, count: ranges.count)
        var indices: [CFIndex] = []
        var positions: [CGPoint] = []
        var advances: [CGSize] = []
        var loadedRun: CTRun?
        for i in 0..<lines.count {
            let line = lines[i]
            let r = CTLineGetStringRange(line)
            let lineRange = NSRange(location: r.location, length: r.length)
            var ascent: CGFloat = 0, descent: CGFloat = 0
            _ = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            var runs: [CTRun] = []
            for (n, range) in ranges.enumerated() where out[n] == nil {
                let start = range.location, end = NSMaxRange(range)
                guard NSIntersectionRange(lineRange, range) == range else { continue }
                if runs.isEmpty { runs = CTLineGetGlyphRuns(line) as! [CTRun] }
                var extent: (CGFloat, CGFloat)?
                for run in runs {
                    let runRange = CTRunGetStringRange(run)
                    guard runRange.location < end, runRange.location + runRange.length > start else { continue }
                    let count = CTRunGetGlyphCount(run)
                    guard count > 0 else { continue }
                    if loadedRun !== run {
                        if indices.count < count {
                            indices = [CFIndex](repeating: 0, count: count)
                            positions = [CGPoint](repeating: .zero, count: count)
                            advances = [CGSize](repeating: .zero, count: count)
                        }
                        let glyphs = CFRange(location: 0, length: count)
                        CTRunGetStringIndices(run, glyphs, &indices)
                        CTRunGetPositions(run, glyphs, &positions)
                        CTRunGetAdvances(run, glyphs, &advances)
                        loadedRun = run
                    }
                    for g in 0..<count where indices[g] >= start && indices[g] < end {
                        let lo = positions[g].x, hi = positions[g].x + advances[g].width
                        extent = extent.map { (min($0.0, lo), max($0.1, hi)) } ?? (lo, hi)
                    }
                }
                var secondary: CGFloat = 0
                if truncated || (extent?.0 ?? 0) <= 0 {
                    let rawLeft = CTLineGetOffsetForStringIndex(line, start, &secondary)
                    if lineRange.location != start, rawLeft == 0 { continue }
                }
                let left: CGFloat, right: CGFloat
                if let extent {
                    left = floor(extent.0)
                    right = ceil(extent.1)
                } else {
                    left = floor(secondary)
                    _ = CTLineGetOffsetForStringIndex(line, end, &secondary)
                    right = ceil(secondary)
                }
                guard abs(right - left) < 200 else { continue }
                var width = floor(abs(right - left))
                if Int(width) % 2 != 0 { width += 1 }
                let rect = CGRect(x: floor(min(left, right)) + 1, y: floor(descent - (ascent + descent)), width: width, height: ceil(ascent + descent)).insetBy(dx: -2, dy: -2)
                out[n] = rect.offsetBy(dx: floor(origins[i].x), dy: origins[i].y)
            }
        }
        return out
    }

    func spoiler(at p: CGPoint) -> Bool {
        spoilerRects().contains { $0.contains(p) }
    }

    private func backgroundLineEnds() -> [Int]? {
        guard lines.count > 1, backgrounds.count > 1 else { return nil }
        var ends: [Int] = []
        ends.reserveCapacity(lines.count)
        for line in lines {
            let range = CTLineGetStringRange(line)
            guard range.location >= (ends.last ?? 0), range.length >= 0, range.length <= Int.max - range.location else { return nil }
            ends.append(range.location + range.length)
        }
        return ends
    }

    private func backgroundLines(for range: NSRange, ends: [Int]?) -> Range<Int> {
        guard let ends else { return lines.indices }
        var low = 0, high = ends.count
        while low < high {
            let mid = low + (high - low) / 2
            if ends[mid] <= range.location { low = mid + 1 } else { high = mid }
        }
        var upper = low
        while upper < ends.count {
            upper += 1
            if ends[upper - 1] >= NSMaxRange(range) { break }
        }
        return low..<upper
    }

    enum BackgroundFigure {
        case rounded(CGRect, radius: CGFloat)
        case pill(CGRect)
        case block([CGRect])

        func fill(_ color: CGColor, fills: LoomTextFills, in ctx: CGContext) {
            switch self {
            case let .rounded(rect, radius):
                ctx.setFillColor(color)
                fills.roundedRect(rect, radius: radius, in: ctx)
            case let .pill(rect):
                fills.note(rect)
                TextBox.fillBlock([rect], color: color, in: ctx)
            case let .block(rects):
                TextBox.fillBlock(rects, color: color, in: ctx)
            }
        }
    }

    func drawBackgrounds(in ctx: CGContext, fills: LoomTextFills = LoomTextFills()) {
        for (figure, color) in backgroundFigures() { figure.fill(color, fills: fills, in: ctx) }
    }

    func backgroundFigures() -> [(figure: BackgroundFigure, color: CGColor)] {
        guard !backgrounds.isEmpty else { return [] }
        var figures: [(figure: BackgroundFigure, color: CGColor)] = []
        let ends = backgroundLineEnds()
        var blocks: [(range: NSRange, color: CGColor, ascent: CGFloat, descent: CGFloat)] = []
        for bg in backgrounds {
            if bg.pill {
                figures += pillRects(bg.range, pad: bg.pad, ends: ends).map { (.pill($0), bg.color) }
                continue
            }
            if bg.block {
                if let i = blocks.firstIndex(where: { $0.color == bg.color && NSMaxRange($0.range) == bg.range.location }) {
                    blocks[i].range.length += bg.range.length
                    blocks[i].ascent = max(blocks[i].ascent, bg.ascent)
                    blocks[i].descent = max(blocks[i].descent, bg.descent)
                } else {
                    blocks.append((bg.range, bg.color, bg.ascent, bg.descent))
                }
                continue
            }
            for i in backgroundLines(for: bg.range, ends: ends) {
                let line = lines[i]
                let r = CTLineGetStringRange(line)
                let lo = max(bg.range.location, r.location), hi = min(bg.range.location + bg.range.length, r.location + r.length)
                guard lo < hi else { continue }
                let o = origins[i]
                if bg.badge {
                    var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
                    CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
                    let spans = visualSpans(NSRange(location: lo, length: hi - lo), in: line)
                    let x0 = o.x + spans[0].lowerBound
                    let x1 = o.x + spans[spans.count - 1].upperBound + (hi == NSMaxRange(bg.range) ? TextBox.badgeTrail : 0)
                    let lineHeight = ascent + descent + leading + TextBox.badgeGrow
                    let glyphCenter = o.y - (bg.ascent - bg.descent) / 2
                    let rect = CGRect(x: x0, y: glyphCenter - lineHeight / 2, width: x1 - x0, height: lineHeight)
                    figures.append((.rounded(rect, radius: rect.height / 2), bg.color))
                    continue
                }
                let spans = visualSpans(NSRange(location: lo, length: hi - lo), in: line)
                let x0 = o.x + spans[0].lowerBound - (lo == bg.range.location ? bg.pad : 0)
                let x1 = o.x + spans[spans.count - 1].upperBound
                let rect = CGRect(x: max(0, x0), y: o.y - bg.ascent - 1, width: x1 - max(0, x0), height: bg.ascent + bg.descent + 2)
                figures.append((.rounded(rect, radius: min(4, rect.height / 2)), bg.color))
            }
        }
        for block in blocks {
            figures.append((.block(blockRects(block.range, ascent: block.ascent, descent: block.descent, ends: ends)), block.color))
        }
        return figures
    }

    static let blockPad: CGFloat = 5
    static let blockMerge: CGFloat = 40
    static let blockInnerRadius: CGFloat = 5

    func pillRects(_ range: NSRange, pad: CGFloat, ends: [Int]? = nil) -> [CGRect] {
        let glyphHeight = floor(lineHeight)
        let spacing = floor(glyphHeight * 0.12)
        var rects: [CGRect] = []
        for i in backgroundLines(for: range, ends: ends ?? backgroundLineEnds()) {
            let line = lines[i]
            let r = CTLineGetStringRange(line)
            let lo = max(range.location, r.location), hi = min(NSMaxRange(range), r.location + r.length)
            guard lo < hi else { continue }
            let o = origins[i]
            let (x0, x1) = horizontalSpan(of: line, at: o, from: lo, to: hi)
            let w = ceil(max(0, x1 - x0)) + pad * 2
            let top = o.y - (glyphHeight - spacing * 2) - 2
            rects.append(CGRect(x: (x0 + x1) / 2 - w / 2, y: top, width: w, height: glyphHeight + 5))
        }
        return rects
    }

    private func horizontalSpan(of line: CTLine, at origin: CGPoint, from lo: Int, to hi: Int) -> (CGFloat, CGFloat) {
        let spans = visualSpans(NSRange(location: lo, length: hi - lo), in: line)
        return (origin.x + max(0, spans[0].lowerBound), origin.x + min(LoomTypesetter.lineWidth(line), spans[spans.count - 1].upperBound))
    }

    private func blockRects(_ range: NSRange, ascent: CGFloat, descent: CGFloat, ends: [Int]?) -> [CGRect] {
        let height = floor(ascent + descent)
        let top = floor(ascent) - 2
        var rects: [CGRect] = []
        for i in backgroundLines(for: range, ends: ends) {
            let line = lines[i]
            let r = CTLineGetStringRange(line)
            let lo = max(range.location, r.location), hi = min(NSMaxRange(range), r.location + r.length)
            guard lo < hi else { continue }
            let o = origins[i]
            let (x0, x1) = horizontalSpan(of: line, at: o, from: lo, to: hi)
            rects.append(CGRect(x: x0, y: o.y - top, width: max(0, x1 - x0), height: height))
        }
        return TextBox.blockShape(rects)
    }

    static func blockShape(_ lines: [CGRect]) -> [CGRect] {
        var rects = lines
        guard !rects.isEmpty else { return [] }
        let order = rects.indices.sorted { rects[$0].width > rects[$1].width }
        for index in order {
            for j in [index - 1, index + 1] where j >= 0 && j < rects.count {
                if abs(rects[j].width - rects[index].width) < blockMerge {
                    rects[j].size.width = max(rects[j].width, rects[index].width)
                }
            }
        }
        return rects.map { rect in
            CGRect(x: rect.minX - blockPad, y: rect.minY + floor((rect.height - (rect.height + blockPad)) / 2), width: rect.width + blockPad * 2, height: rect.height + blockPad)
        }
    }

    static func fillBlock(_ rects: [CGRect], color: CGColor, in ctx: CGContext) {
        guard !rects.isEmpty else { return }
        let outer = rects.count == 1 ? rects[0].height / 2 : 10
        LoomSelectionShape.fillBlock(rects, color: color, outerRadius: outer, innerRadius: blockInnerRadius, in: ctx)
    }

    func link(at p: CGPoint) -> String? {
        linkHit(at: p)?.target
    }

    func linkHit(at p: CGPoint) -> (target: String, frame: CGRect, range: NSRange?, header: String?)? {
        for quote in quotes {
            if let target = quote.link, let frame = quote.headerFrame, frame.contains(p) { return (target, frame, nil, quote.headerText) }
        }
        guard !links.isEmpty else { return nil }
        for (line, o) in zip(lines, origins) {
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            let w = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            guard p.y >= o.y - ascent, p.y <= o.y + descent, p.x >= o.x, p.x <= o.x + w else { continue }
            let r = CTLineGetStringRange(line)
            for link in links where link.range.location >= 0 && link.range.length > 0 && link.range.length <= string.length - link.range.location {
                let lo = max(link.range.location, r.location), hi = min(link.range.location + link.range.length, r.location + r.length)
                guard lo < hi else { continue }
                for span in visualSpans(NSRange(location: lo, length: hi - lo), in: line) {
                    let frame = CGRect(x: o.x + span.lowerBound, y: o.y - ascent, width: span.upperBound - span.lowerBound, height: ascent + descent)
                    if frame.contains(p) { return (link.target, frame, link.range, nil) }
                }
            }
        }
        return nil
    }
}

private struct TextBoxIndex {
    private var first: [Int: Int32] = [:]
    private var next: [Int32: Int32] = [:]

    func find(_ hash: Int, matching: (Int) -> Bool) -> Int32? {
        var slot = first[hash]
        while let i = slot {
            if matching(Int(i)) { return i }
            slot = next[i]
        }
        return nil
    }

    mutating func insert(_ i: Int32, hash: Int) {
        if let previous = first.updateValue(i, forKey: hash) { next[i] = previous }
    }

    mutating func remove(_ i: Int32, hash: Int) {
        guard var slot = first[hash] else { return }
        if slot == i {
            first[hash] = next.isEmpty ? nil : next.removeValue(forKey: i)
            return
        }
        while let following = next[slot] {
            if following == i {
                let successor = next.removeValue(forKey: i)
                next[slot] = successor
                return
            }
            slot = following
        }
    }
}

public final class TextSystem: TextMeasurer {
    static func prepareGlyphDrawing(emphasized: Bool) {
        guard let context = LoomRasterSpace.context(width: 16, height: 16) else { return }
        context.setAllowsFontSmoothing(false)
        func draw(_ weight: LoomFontWeight) {
            let font = LoomFont.systemFont(ofSize: LoomFont.systemFontSize, weight: weight)
            context.textPosition = CGPoint(x: 0, y: 3)
            CTLineDraw(LoomCoreTextBackend.line("…", font: font), context)
        }
        draw(.regular)
        if emphasized { draw(.semibold) }
    }

    public var theme: LoomTheme {
        get {
            lock.lock()
            defer { lock.unlock() }
            return current
        }
        set {
            lock.lock()
            var theme = newValue
            swap(&theme, &current)
            paletteKey = nil
            imageSizes.removeAll(keepingCapacity: true)
            lock.unlock()
        }
    }
    private struct ImageSizeKey: Hashable {
        let name: String
        let scale: CGFloat
    }
    private struct MeasuredThemedImage {
        weak var element: Element?
        let size: CGSize
    }
    private var measuredThemedImages: [ObjectIdentifier: MeasuredThemedImage] = [:]
    private var themedImagePruneThreshold = 256
    private var current: LoomTheme
    private var paletteKey: Int?
    private var imageSizes: [ImageSizeKey: CGSize] = [:]
    weak var images: LoomImageSource? {
        didSet {
            if images !== oldValue { clearImageSizeCache() }
        }
    }
    var scale: CGFloat = 2 {
        didSet {
            if scale != oldValue { clearImageSizeCache() }
        }
    }

    func clearImageSizeCache() {
        lock.lock()
        imageSizes.removeAll(keepingCapacity: true)
        lock.unlock()
    }
    var sharedBoxes: LoomSharedTextBoxes? = .shared
    private let hostTextRegistry: LoomHostText?
    private var hostRegistry: LoomHostText { hostTextRegistry ?? LoomHostText.shared }
    private lazy var hostBoxes = HostTextBoxCache()
    var hostBoxKeyCount: Int {
        lock.lock()
        let cache = hostBoxes
        lock.unlock()
        return hostRegistry.boxKeyCount(in: cache)
    }
    var onHostLayoutInvalidated: ((Element) -> Void)?
    private var hostTrust: LoomTrust = .untrusted
    private var mainThreadHostText = false
    var hostTextTrust: LoomTrust {
        get {
            lock.lock()
            defer { lock.unlock() }
            return hostTrust
        }
        set {
            lock.lock()
            hostTrust = newValue
            lock.unlock()
        }
    }

    var requiresMainThreadHostText: Bool {
        lock.lock()
        defer { lock.unlock() }
        return mainThreadHostText
    }

    func setRequiresMainThreadHostText(_ required: Bool) {
        precondition(Thread.isMainThread)
        lock.lock()
        defer { lock.unlock() }
        guard mainThreadHostText != required else { return }
        mainThreadHostText = required
        generation += 1
    }

    private func canResolveHostLocked() -> Bool {
        hostTrust >= .app && (!mainThreadHostText || Thread.isMainThread)
    }
    private struct Entry {
        var boxes: [TextBox]
        var older: Int32
        var newer: Int32
        var units: Int = 0
    }
    private struct BoxCache {
        var index = TextBoxIndex()
        var entries: [Entry] = []
        var freeSlots: [Int32] = []
        var oldest: Int32 = -1
        var newest: Int32 = -1

        mutating func unlink(_ i: Int32) {
            let older = entries[Int(i)].older, newer = entries[Int(i)].newer
            if older >= 0 { entries[Int(older)].newer = newer } else { oldest = newer }
            if newer >= 0 { entries[Int(newer)].older = older } else { newest = older }
        }

        func find(_ key: TextKey) -> Int32? {
            index.find(key.hashValue) { entries[$0].boxes[0].key == key }
        }

        mutating func remove(_ i: Int32) {
            unlink(i)
            index.remove(i, hash: entries[Int(i)].boxes[0].key.hashValue)
            entries[Int(i)].boxes = []
            freeSlots.append(i)
        }

        mutating func linkNewest(_ i: Int32) {
            entries[Int(i)].older = newest
            entries[Int(i)].newer = -1
            if newest >= 0 { entries[Int(newest)].newer = i } else { oldest = i }
            newest = i
        }

        mutating func touch(_ i: Int32) {
            guard i != newest else { return }
            unlink(i)
            linkNewest(i)
        }
    }
    private struct WrappedText {
        let label: LoomCoreTextBackend.Label
        let width: CGFloat
        let palette: Int
        let lines: [CTLine]
    }

    private var previousWrap: WrappedText?
    private var alternateWrap: WrappedText?
    private var boxCache = BoxCache()
    private let lock = NSLock()
    private var warmedCount = 0
    private var fonts: [FontSpec: (LoomFont, LoomCoreTextBackend.Style, CGFloat, CGFloat)] = [:]
    private var plainEllipsis: (font: LoomFont, line: CTLine)?
    private var cacheCount = 0
    var cacheLimit = 4000
    private var cacheUnits = 0
    var cacheUnitLimit = 300_000
    private var evictionCount = 0
    private var generation = 0
    private var typesetters = TypesetterCache()
    private var liveResizing = false
    private var learned: [Int32: [CGFloat]] = [:]
    private(set) var learnedVersion = 0
    private var layoutCount = 0
    public private(set) var mainLayouts = 0
    var storedHits = 0
    public private(set) var hits: Int {
        get { storedHits }
        set { storedHits = newValue }
    }

    public var measureNativeControl: LoomNativeControlMeasure?
    public var measureMedia: LoomNativeControlMeasure?
    var measureChildDocument: LoomNativeControlMeasure?

    public var warmed: Int {
        lock.lock()
        defer { lock.unlock() }
        return warmedCount
    }

    var evictions: Int {
        lock.lock()
        defer { lock.unlock() }
        return evictionCount
    }

    public var layouts: Int {
        lock.lock()
        defer { lock.unlock() }
        return layoutCount
    }

    public init(theme: LoomTheme) {
        self.current = theme
        self.hostTextRegistry = nil
    }

    private func truncationToken(font: LoomFont, attributes: LoomCoreTextBackend.Style) -> CTLine {
        let plain = attributes.plain
        if plain {
            lock.lock()
            let cached = plainEllipsis
            lock.unlock()
            if let cached, cached.font === font { return cached.line }
        }
        let line = attributes.truncationToken
        if plain {
            lock.lock()
            plainEllipsis = (font, line)
            lock.unlock()
        }
        return line
    }

    init(theme: LoomTheme, hostTextRegistry: LoomHostText?) {
        self.current = theme
        self.hostTextRegistry = hostTextRegistry
    }

    public func measureControl(_ element: Element, maxWidth: CGFloat) -> CGSize? {
        if element.kind == .media { return measureChildDocument?(element, maxWidth) ?? measureMedia?(element, maxWidth) }
        if element.kind == .stepSlider {
            _ = stepSliderBox(element)
            return measureNativeControl?(element, maxWidth)
        }
        if element.kind == .segments, !element.style.glassSize.isEmpty, let size = MetalGlassSegmentSize(name: element.style.glassSize) {
            let titles = segmentsBox(element).key.titles
            let c = LoomGlassSegmentedText.layout(titles, size: size).controlSize
            return CGSize(width: ceil(c.width * 2) / 2, height: c.height)
        }
        if element.kind == .segments {
            let segments = segmentsBox(element)
            if element.style.overlapping {
                let height = element.style.compact ? LoomSegmentsGeometry.compactHeight : LoomSegmentsGeometry.height
                return CGSize(width: segments.overlappingFrames.last?.maxX ?? 0, height: height)
            }
            if let style = segments.key.compactStyle {
                return CGSize(width: min(maxWidth, style.slotWidths(segments.sizes).reduce(0, +)), height: style.height)
            }
        }
        if element.kind == .tokenField { return LoomTokenFieldControl.measure(element, maxWidth: maxWidth, theme: current) }
        if element.kind == .chartLegend { return ChartLegendLayer.measure(element, maxWidth: maxWidth) }
        if element.kind == .chart { return ChartLegendLayer.measureChart(element, maxWidth: maxWidth) }
        if let m = measureNativeControl?(element, maxWidth) { return m }
        if element.kind == .segments, !element.style.overlapping, element.style.width == nil, element.style.maxWidth != .infinity, element.style.widthPercent == nil {
            let segments = segmentsBox(element)
            let needed = segments.sizes.reduce(LoomSegmentsGeometry.lensInset * 2) { $0 + ceil($1.width) + LoomSegmentsGeometry.itemInset * 2 }
            let standard = CGFloat(max(1, segments.boxes.count)) * 68 + 6
            let fits = segments.hasIcons || element.style.fit
            if needed > standard || fits {
                let height = element.style.compact ? LoomSegmentsGeometry.compactHeight : LoomSegmentsGeometry.height
                return CGSize(width: maxWidth.isFinite ? min(needed, fits ? maxWidth : max(standard, maxWidth)) : needed, height: height)
            }
        }
        if element.kind == .textField, LoomMultilineField.applies(element) {
            return LoomMultilineField.size(element, font: cachedFont(element.effectiveFont), maxWidth: maxWidth)
        }
        return nil
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        fonts.removeAll()
        plainEllipsis = nil
        previousWrap = nil
        alternateWrap = nil
        typesetters = TypesetterCache()
        var fresh = BoxCache()
        swap(&fresh, &boxCache)
        cacheCount = 0
        cacheUnits = 0
        imageSizes.removeAll(keepingCapacity: true)
        generation += 1
        learned.removeAll()
        learnedVersion += 1
    }

    var currentGeneration: Int {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    func setLiveResizing(_ active: Bool) {
        lock.lock()
        liveResizing = active
        if active { generation += 1 }
        lock.unlock()
    }

    func learnedWidths(_ node: Int32) -> [CGFloat] {
        learned[node] ?? []
    }

    func forgetWidths() {
        learned.removeAll()
        learnedVersion += 1
    }

    func cachedWidths(_ k: TextKey) -> [CGFloat] {
        lock.lock()
        defer { lock.unlock() }
        let cache = boxCache
        guard let i = cache.find(k) else { return [] }
        return cache.entries[Int(i)].boxes.map { $0.width }
    }

    func dropSizedBoxes() {
        lock.lock()
        defer { lock.unlock() }
        var c = BoxCache()
        swap(&c, &boxCache)
        defer { swap(&c, &boxCache) }
        for i in c.entries.indices where !c.entries[i].boxes.isEmpty {
            let boxes = c.entries[i].boxes
            let kept = boxes.filter { $0.width == .greatestFiniteMagnitude }
            guard kept.count != boxes.count else { continue }
            cacheCount -= boxes.count - kept.count
            cacheUnits -= (boxes.count - kept.count) * c.entries[i].units
            if kept.isEmpty {
                c.remove(Int32(i))
            } else {
                c.entries[i].boxes = kept
            }
        }
    }

    func learnWrappedWidth(_ node: Int32, _ key: TextKey, _ width: CGFloat) {
        if cached(key, width: width)?.wrapped == true { learn(node, width) }
    }

    private func learn(_ node: Int32, _ width: CGFloat) {
        var widths = learned[node] ?? []
        guard !widths.contains(width) else { return }
        widths.append(width)
        if widths.count > 3 { widths.removeFirst() }
        learned[node] = widths
        learnedVersion += 1
    }

    private func key(_ e: Element) -> TextKey { key(e, e.style) }

    private var secretTexts: [String: String] = [:]

    func setSecretText(_ text: String?, for name: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard secretTexts[name] != text else { return false }
        secretTexts[name] = text
        return true
    }

    func secretText(for name: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return secretTexts[name]
    }

    func secretText(for name: String, format: String) -> String? {
        guard let secret = secretText(for: name) else { return nil }
        guard let placeholder = format.range(of: "%@") else { return secret }
        return format.replacingCharacters(in: placeholder, with: secret)
    }

    private func key(_ e: Element, _ s: ElementStyle) -> TextKey {
        let secretName = s.secretText
        if !secretName.isEmpty {
            var secretKey = TextKey(text: secretText(for: secretName, format: s.secretFormat) ?? "", font: e.effectiveFont, lineLimit: s.lineLimit, align: s.textAlign, strike: s.strikethrough, underline: s.underline, truncation: s.truncation, smooth: s.smoothFonts, legacyStrike: s.legacyStrike, firstLineIndent: s.firstLineIndent, naturalAlignment: s.naturalTextAlignment)
            secretKey.secret = true
            secretKey.kern = s.kerning
            return secretKey
        }
        let spans = s.spans
        let text = spans.isNull ? s.rawText : ""
        var k = TextKey(text: text, font: e.effectiveFont, lineLimit: s.lineLimit, align: s.textAlign, strike: s.strikethrough, underline: s.underline, markdown: s.markdown, ink: TextSystem.ink(text, e, s), boldInk: s.markdownInk, spans: spans, linkWeight: s.markdownLink, truncation: s.truncation, smooth: s.smoothFonts, legacyStrike: s.legacyStrike, firstLineIndent: s.firstLineIndent, naturalAlignment: s.naturalTextAlignment, linkInk: s.markdownLinkInk)
        k.kern = s.kerning
        return k
    }

    private typealias HostEntry = (layout: LoomHostTextLayout, generation: UInt64)

    private struct HostSnapshot {
        let resolves: Bool
        let paletteIdentity: Int
        let filter: LoomHostTextContentFilter?
    }

    private func hostSnapshot(generation g: Int? = nil) -> HostSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return HostSnapshot(resolves: (g == nil || g == generation) && canResolveHostLocked(),
                            paletteIdentity: current.identity, filter: current.hostTextContentFilter)
    }

    private func hostEntryLocked(_ id: String) -> HostEntry? {
        guard canResolveHostLocked(), let entry = hostRegistry.entry(id), entry.layout.supported,
              entry.layout.matchesPalette(current.identity) else { return nil }
        return entry
    }

    private func matchesHostLocked(_ host: HostTextIdentity, id: String, entry: HostEntry) -> Bool {
        host.matchesRegistration(id: id, generation: entry.generation, paletteIdentity: entry.layout.paletteIdentity, filterID: current.hostTextContentFilter?.id)
    }

    private func hostEntry(_ id: String, _ snapshot: HostSnapshot) -> HostEntry? {
        guard snapshot.resolves, let entry = hostRegistry.entry(id), entry.layout.supported,
              entry.layout.matchesPalette(snapshot.paletteIdentity) else { return nil }
        return entry
    }

    private func hostStatus(_ id: String?, existing: HostTextIdentity?, for e: Element) -> (matches: Bool, resolves: Bool) {
        guard let id else { return (existing == nil, false) }
        let snapshot = hostSnapshot()
        if let existing = existing as? RegisteredHostTextIdentity,
           existing.id == id, existing.paletteIdentity == snapshot.paletteIdentity, snapshot.resolves,
           hostRegistry.isNewestRegistration(existing.generation) {
            let matches = existing.filterID == snapshot.filter?.id
                && existing.smooth == e.style.smoothFonts && existing.font == e.effectiveFont
            return (matches, true)
        }
        guard let entry = hostEntry(id, snapshot) else { return (existing == nil, false) }
        guard let existing else { return (false, true) }
        let matches = existing.matchesRegistration(id: id, generation: entry.generation, paletteIdentity: entry.layout.paletteIdentity, filterID: snapshot.filter?.id)
            && existing.smooth == e.style.smoothFonts && existing.font == e.effectiveFont
        return (matches, true)
    }

    private func hostBox(_ k: TextKey, id: String, generation g: Int?, reusing old: TextBox?) -> TextBox? {
        let snapshot = hostSnapshot(generation: g)
        guard snapshot.resolves else { return nil }
        lock.lock()
        let cache = hostBoxes
        lock.unlock()
        let filter = snapshot.filter
        return hostRegistry.cachedBox(id, cache: cache) { layout, generation in
            guard layout.supported, layout.matchesPalette(snapshot.paletteIdentity) else { return nil }
            if let old, let host = old.key.host,
               host.matchesRegistration(id: id, generation: generation, paletteIdentity: layout.paletteIdentity, filterID: filter?.id),
               host.smooth == k.smooth, host.font == k.font { return old }
            let identity: HostTextIdentity
            if hostRegistry.keepsTextForRegistration {
                identity = RegisteredHostTextIdentity(id: id, generation: generation, paletteIdentity: layout.paletteIdentity, filterID: filter?.id, smooth: k.smooth, font: k.font)
            } else {
                identity = HostTextIdentity(id: id, generation: generation, paletteIdentity: layout.paletteIdentity, filterID: filter?.id, smooth: k.smooth, font: k.font)
            }
            return cache.box(for: identity) {
                var key = k
                key.host = identity
                let box = TextBox(key: key, width: layout.size.width, lines: layout.lines, origins: layout.origins, size: layout.size)
                box.paletteIdentity = layout.paletteIdentity
                box.links = layout.links.filter { link in
                    let range = link.range
                    return range.location >= 0 && range.location <= layout.string.length && range.length > 0 && range.length <= layout.string.length - range.location
                }
                box.actions = layout.actions.filter { action in
                    guard case let .range(range) = action.area else { return true }
                    return range.location >= 0 && range.location <= layout.string.length && range.length > 0 && range.length <= layout.string.length - range.location
                }
                box.quotes = layout.quotes
                box.imageScale = layout.quoteScale
                box.hostSpans = layout.sourceSpans
                box.backgroundFills = layout.backgroundFills
                box.fills = layout.fills
                box.hostLineFills = layout.lineFills
                if !layout.spoilers.isEmpty {
                    box.spoilers = layout.spoilers.map { $0.range }
                    box.hostSpoilerRects = layout.spoilers.map { $0.rect }
                    box.hostSpoilerColor = layout.spoilerColor
                    box.hostSpoilerMaskBounds = layout.spoilerMaskBounds
                    box.hostSpoilerReveal = layout.onSpoilerReveal
                }
                if !layout.emojis.isEmpty {
                    box.emojis = layout.emojis.map { (range: $0.range, id: $0.id) }
                    box.hostEmojiRects = layout.emojis.map { $0.rect }
                    box.hostInlineMediaTint = layout.inlineMediaTint
                }
                box.nativeParagraph = layout.nativeParagraph
                box.hostDecoration = layout.decoration
                box.hostSelectionGeometry = layout.selectionGeometry
                box.hostGlyphInk = layout.glyphInk?.bounds
                box.usesRectangularSelection = layout.usesRectangularSelection
                box.hostContentFilter = filter
                box.string = layout.string
                box.lineHeight = layout.lineHeight
                return box
            }
        }
    }

    private func resolveHost(_ k: TextKey, generation: Int? = nil, reusing old: TextBox? = nil) -> (key: TextKey, host: TextBox?) {
        guard let id = LoomHostText.id(k.spans) else { return (k, nil) }
        if let box = hostBox(k, id: id, generation: generation, reusing: old) { return (k, box) }
        return (hostFallbackKey(k), nil)
    }

    private func hostFallbackKey(_ k: TextKey) -> TextKey {
        var fallback = k
        if case let .list(items) = k.spans, case var .record(record) = items[0] {
            record["host"] = nil
            record["gen"] = nil
            fallback.spans = .list([.record(record)])
        }
        fallback.host = nil
        fallback.hostFallback = true
        return fallback.hashingContentOnce()
    }

    static let parallelMinimum = 16
    var deferring = false
    private var deferred: [(element: Element, key: TextKey, width: CGFloat)] = []

    func needsShaping(_ e: Element) -> TextKey? {
        let old = e.textLayout as? TextBox
        let stampMatches = e.textStamp == e.styleStamp
        let stale = old.map { $0.themed && $0.key.host == nil && $0.paletteIdentity != self.current.identity } ?? false
        if stampMatches, let old, !old.checksHostRegistration, !stale { return nil }
        let s = e.style
        guard s.counter.isEmpty else { return nil }
        if let id = LoomHostText.id(s.spans) {
            let host = hostStatus(id, existing: old?.key.host, for: e)
            if host.matches, host.resolves || (stampMatches && old?.checksHostRegistration == true) {
                e.textStamp = e.styleStamp
                return nil
            }
            let k = key(e, s)
            let resolvedKey = host.resolves ? k : hostFallbackKey(k)
            if host.matches, old?.key == resolvedKey {
                e.textStamp = e.styleStamp
                return nil
            }
            e.invalidateLayout()
            e.dirty.insert(.layout)
            return resolvedKey
        }
        let k = key(e, s)
        if old?.key == k, !stale {
            e.textStamp = e.styleStamp
            return nil
        }
        return k
    }

    func cachedFont(_ spec: FontSpec) -> LoomFont {
        lock.lock()
        let known = fonts[spec]?.0
        lock.unlock()
        return known ?? theme.font(spec)
    }

    func refreshPaintOnly(_ e: Element) {
        guard !e.dirty.contains(.layout), let old = e.textLayout as? TextBox else { return }
        let s = e.style
        guard s.counter.isEmpty else { return }
        let k: TextKey
        let id = LoomHostText.id(s.spans)
        if id != nil || old.key.host != nil {
            let host = hostStatus(id, existing: old.key.host, for: e)
            guard host.matches else {
                e.invalidateLayout()
                e.dirty.insert(.layout)
                onHostLayoutInvalidated?(e)
                return
            }
            if host.resolves {
                e.textStamp = e.styleStamp
                return
            }
            k = hostFallbackKey(key(e, s))
        } else {
            k = key(e, s)
        }
        if old.key == k {
            e.textStamp = e.styleStamp
            return
        }
        _ = box(e, key: k, width: old.width)
    }

    private static func width(_ maxWidth: CGFloat) -> CGFloat {
        maxWidth.isFinite ? max(0, maxWidth.rounded(.down)) : .greatestFiniteMagnitude
    }

    private func current(_ e: Element, width: CGFloat, maxWidth: CGFloat) -> TextBox? {
        guard e.textStamp == e.styleStamp, let b = e.textLayout as? TextBox,
              b.serves(b.key.host == nil ? width : maxWidth) else { return nil }
        if b.themed, b.key.host == nil, b.paletteIdentity != self.current.identity { return nil }
        if b.checksHostRegistration {
            guard let id = b.key.host?.id ?? LoomHostText.id(e.style.spans),
                  hostStatus(id, existing: b.key.host, for: e).matches else { return nil }
        }
        return b
    }

    private func attachHost(_ box: TextBox, to e: Element) {
        e.textLayout = box
        e.textStamp = e.styleStamp
    }

    func prepare(_ jobs: [(key: TextKey, widths: [CGFloat])], exact: Set<Int> = [], attach owners: [Element]? = nil) {
        var requests: [(key: TextKey, width: CGFloat)] = []
        var constrained: [(key: TextKey, widths: [CGFloat])] = []
        var first: [TextKey: Int] = [:]
        first.reserveCapacity(jobs.count)
        var ideal = [TextBox?](repeating: nil, count: owners == nil ? 0 : jobs.count)
        var idealRequest = [Int](repeating: -1, count: ideal.count)
        var duplicates: [(job: Int, of: Int)] = []
        for (j, job) in jobs.enumerated() {
            let key = job.key.hashingContentOnce()
            let probed = job.widths.isEmpty
            if probed, let b = cached(key, width: .greatestFiniteMagnitude) {
                if owners != nil { ideal[j] = b }
                continue
            }
            if let f = first[key] {
                if owners != nil { duplicates.append((j, f)) }
                continue
            }
            first[key] = j
            let firstWidth = exact.contains(j) ? job.widths[0] : .greatestFiniteMagnitude
            if !probed, let b = cached(key, width: firstWidth) {
                if owners != nil { ideal[j] = b }
            } else {
                if owners != nil { idealRequest[j] = requests.count }
                requests.append((key, firstWidth))
            }
            if !probed { constrained.append((key, job.widths)) }
        }
        if !requests.isEmpty {
            let boxes = LoomParallel.map(requests.count) { i in layout(requests[i].key, width: requests[i].width, generation: nil) }
            for case let b? in boxes { insert(b, generation: nil) }
            if owners != nil {
                for j in 0..<idealRequest.count where idealRequest[j] >= 0 { ideal[j] = boxes[idealRequest[j]] }
            }
        }
        var widths: [(TextKey, CGFloat)] = []
        for job in constrained {
            for w in job.widths where cached(job.key, width: w) == nil { widths.append((job.key, w)) }
        }
        if !widths.isEmpty {
            let boxes = LoomParallel.map(widths.count) { i in layout(widths[i].0, width: widths[i].1, generation: nil) }
            for case let b? in boxes { insert(b, generation: nil) }
        }
        guard let owners else { return }
        for d in duplicates { ideal[d.job] = ideal[d.of] }
        for j in 0..<owners.count {
            guard let b = ideal[j] else { continue }
            let e = owners[j]
            guard e.awaitsMeasure else { continue }
            e.textLayout = b
            e.textStamp = e.styleStamp
        }
    }

    func isCached(_ k: TextKey, width: CGFloat) -> Bool { cached(k, width: TextSystem.width(width)) != nil }

    func cachedBox(_ k: TextKey, width: CGFloat, generation: Int? = nil) -> TextBox? {
        cached(k, width: TextSystem.width(width), generation: generation)
    }

    func takeDeferred() -> [(element: Element, key: TextKey, width: CGFloat)] {
        defer { deferred = [] }
        return deferred
    }

    private func estimate(_ e: Element, key k: TextKey, width: CGFloat) -> CGSize? {
        if let b = e.textLayout as? TextBox, b.key == k, b.serves(width) { return nil }
        guard cached(k, width: width) == nil, let ideal = cached(k, width: .greatestFiniteMagnitude), ideal.lineHeight > 0 else { return nil }
        deferred.append((e, k.hashingContentOnce(), width))
        var lines = max(1, Int((ideal.size.width / max(1, width)).rounded(.up)))
        if k.lineLimit > 0 { lines = min(lines, k.lineLimit) } else if k.truncates { lines = 1 }
        let spacing = k.font.lineHeightBits != 0 ? 0 : floor(ideal.lineHeight * 0.12)
        return CGSize(width: min(ideal.size.width, width), height: CGFloat(lines) * (ideal.lineHeight + spacing))
    }

    func box(_ e: Element, maxWidth: CGFloat) -> TextBox {
        let width = TextSystem.width(maxWidth)
        if let b = current(e, width: width, maxWidth: maxWidth) { hits += 1; return b }
        let (k, hosted) = resolveHost(key(e), reusing: e.textLayout as? TextBox)
        if let hosted {
            attachHost(hosted, to: e)
            return hosted
        }
        return box(e, key: k, width: width)
    }

    private func box(_ e: Element, key k: TextKey, width: CGFloat) -> TextBox {
        if let b = e.textLayout as? TextBox, b.key == k, b.serves(width), adopt(b) {
            hits += 1
            e.textStamp = e.styleStamp
            return b
        }
        e.textStamp = e.styleStamp
        let k = k.hashingContentOnce()
        if let b = cached(k, width: width) {
            hits += 1
            e.textLayout = b
            return b
        }
        let b = layout(k, width: width, generation: nil) ?? TextBox(key: k, width: width, lines: [], origins: [], size: .zero)
        mainLayouts += 1
        if b.wrapped && width < .greatestFiniteMagnitude { learn(e.node, width) }
        insert(b, generation: nil)
        e.textLayout = b
        return b
    }

    private func cached(_ k: TextKey, width: CGFloat, generation g: Int? = nil) -> TextBox? {
        let (k, hosted) = resolveHost(k, generation: g)
        if let hosted { return hosted.serves(width) ? hosted : nil }
        lock.lock()
        defer { lock.unlock() }
        var c = BoxCache()
        swap(&c, &boxCache)
        defer { swap(&c, &boxCache) }
        guard g == nil || g == generation, let i = c.find(k), let j = c.entries[Int(i)].boxes.firstIndex(where: { $0.serves(width) }) else { return nil }
        let b = c.entries[Int(i)].boxes[j]
        guard adoptLocked(b) else {
            if c.entries[Int(i)].boxes.count == 1 {
                c.remove(i)
            } else {
                c.entries[Int(i)].boxes.remove(at: j)
            }
            cacheCount -= 1
            cacheUnits -= c.entries[Int(i)].units
            return nil
        }
        c.touch(i)
        return b
    }

    @inline(__always) private func adoptLocked(_ b: TextBox) -> Bool {
        if let host = b.key.host {
            guard let entry = hostEntryLocked(host.id) else { return false }
            return matchesHostLocked(host, id: host.id, entry: entry)
        }
        guard b.paletteIdentity != current.identity else { return true }
        guard b.themed, !b.keepsColors(current) else {
            b.paletteIdentity = current.identity
            return true
        }
        guard b.recolorable, !b.backgroundInks.contains(where: { (current.colorOrNil($0)?.alpha ?? 0) == 0 }) else { return false }
        b.recolor(current)
        return true
    }

    func adopt(_ b: TextBox) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return adoptLocked(b)
    }

    private func insert(_ b: TextBox, generation g: Int?) {
        guard b.key.host == nil else { return }
        lock.lock()
        defer { lock.unlock() }
        if let g = g, g != generation { return }
        var c = BoxCache()
        swap(&c, &boxCache)
        defer { swap(&c, &boxCache) }
        if let i = c.find(b.key) {
            if b.width == .greatestFiniteMagnitude {
                if c.entries[Int(i)].boxes.contains(where: { $0.width == .greatestFiniteMagnitude }) {
                    c.touch(i)
                    return
                }
            } else {
                let finiteLimit = liveResizing ? 1 : 2
                var finiteCount = 0
                var oldestFinite = -1
                for (j, existing) in c.entries[Int(i)].boxes.enumerated() where existing.width < .greatestFiniteMagnitude {
                    if existing.width == b.width {
                        c.touch(i)
                        return
                    }
                    if oldestFinite < 0 { oldestFinite = j }
                    finiteCount += 1
                }
                while finiteCount >= finiteLimit, oldestFinite >= 0 {
                    c.entries[Int(i)].boxes.remove(at: oldestFinite)
                    cacheCount -= 1
                    cacheUnits -= c.entries[Int(i)].units
                    finiteCount -= 1
                    oldestFinite = c.entries[Int(i)].boxes.firstIndex(where: { $0.width < .greatestFiniteMagnitude }) ?? -1
                }
            }
            c.entries[Int(i)].boxes.append(b)
            c.touch(i)
            cacheUnits += c.entries[Int(i)].units
        } else {
            let i: Int32
            let units = TextSystem.cacheUnits(b.key)
            if let slot = c.freeSlots.popLast() {
                i = slot
                c.entries[Int(i)].boxes = [b]
                c.entries[Int(i)].units = units
            } else {
                i = Int32(c.entries.count)
                c.entries.append(Entry(boxes: [b], older: -1, newer: -1, units: units))
            }
            c.index.insert(i, hash: b.key.hashValue)
            c.linkNewest(i)
            cacheUnits += units
        }
        cacheCount += 1
        while c.oldest >= 0 && (cacheCount > cacheLimit || (cacheUnits > cacheUnitLimit && c.oldest != c.newest)) {
            let i = c.oldest
            cacheCount -= c.entries[Int(i)].boxes.count
            cacheUnits -= c.entries[Int(i)].boxes.count * c.entries[Int(i)].units
            c.remove(i)
            evictionCount += 1
        }
    }

    static func ink(_ text: String, _ e: Element) -> ColorRef? { ink(text, e, e.style) }

    static func cacheUnits(_ key: TextKey) -> Int {
        max(1, key.text.utf16.count + key.markdown.utf16.count)
    }

    static func ink(_ text: String, _ e: Element, _ s: ElementStyle) -> ColorRef? {
        if case let .spans(parsed) = s.spans, parsed.isPlain, s.markdown.isEmpty { return nil }
        if !s.spans.isNull || s.markdown == LoomRichMarkdown.mode { return e.effectiveForeground ?? .token("text") }
        guard !s.markdown.isEmpty, text.contains("[") || (s.markdownInk != nil && text.contains("**")) else { return nil }
        return e.effectiveForeground ?? .token("text")
    }

    static func hasMarkup(_ e: Element) -> Bool { e.style.hasMarkup }

    static func markup(_ e: Element) -> (string: String, links: [(range: NSRange, target: String)]) {
        if !e.style.spans.isNull { let r = spanText(e.style.spans, markdown: e.style.markdown, boldInk: e.style.markdownInk, linkWeight: e.style.markdownLink); return (r.string, r.links) }
        if e.style.markdown == LoomRichMarkdown.mode { let r = LoomRichMarkdown.parse(e.style.text); return (r.string, r.links) }
        let md = LoomMarkdown.parse(e.style.text, bold: e.style.markdown != LoomMarkdown.linksOnly)
        return (md.string, md.links)
    }

    static func spanText(_ spans: Value, markdown: String, boldInk: ColorRef?, linkWeight: String = "") -> LoomRichText {
        LoomSpans.parse(spans, markdown: markdown, boldInk: boldInk, linkWeight: linkWeight)
    }

    public static func key(text: String, like e: Element) -> TextKey {
        let s = e.style
        let text = s.spans.isNull ? text : ""
        var k = TextKey(text: text, font: e.effectiveFont, lineLimit: s.lineLimit, align: s.textAlign, strike: s.strikethrough, underline: s.underline, markdown: s.markdown, ink: TextSystem.ink(text, e, s), boldInk: s.markdownInk, spans: s.spans, linkWeight: s.markdownLink, truncation: s.truncation, smooth: s.smoothFonts, legacyStrike: s.legacyStrike, firstLineIndent: s.firstLineIndent, naturalAlignment: s.naturalTextAlignment, linkInk: s.markdownLinkInk)
        k.kern = s.kerning
        return k
    }

    public func warm(_ keys: [TextKey]) {
        warm(keys.map { ($0, []) }, generation: currentGeneration)
    }

    func warm(_ jobs: [(key: TextKey, widths: [CGFloat])], generation g: Int) {
        for (key, widths) in jobs {
            let job = (key: key.hashingContentOnce(), widths: widths)
            var ideal = cached(job.key, width: .greatestFiniteMagnitude, generation: g)
            if ideal == nil {
                guard let b = layout(job.key, width: .greatestFiniteMagnitude, generation: g) else { return }
                insert(b, generation: g)
                lock.lock(); warmedCount += 1; lock.unlock()
                ideal = b
            }
            for w in job.widths where (ideal?.size.width ?? 0) > w && cached(job.key, width: w, generation: g) == nil {
                guard let b = layout(job.key, width: w, generation: g) else { return }
                insert(b, generation: g)
                lock.lock(); warmedCount += 1; lock.unlock()
            }
        }
    }

    func layout(_ k: TextKey, width: CGFloat, generation g: Int?) -> TextBox? {
        let (k, hosted) = resolveHost(k, generation: g)
        if let hosted { return hosted }
        lock.lock()
        if let g = g, g != generation {
            lock.unlock()
            return nil
        }
        let resizing = liveResizing
        let identity = current.identity
        let palette = paletteKey ?? {
            let key = LoomSharedTextBoxes.palette(current)
            paletteKey = key
            return key
        }()
        lock.unlock()
        guard !k.secret, let pool = sharedBoxes else { return shape(k, width: width, generation: g) }
        let shared = LoomSharedTextBoxes.Key(palette: palette, text: k, width: width)
        if let b = pool.get(shared), !b.themed || b.paletteIdentity == identity { return b }
        var natural: TextBox?
        if width < .greatestFiniteMagnitude, let ideal = pool.get(LoomSharedTextBoxes.Key(palette: palette, text: k, width: .greatestFiniteMagnitude)), !ideal.themed || ideal.paletteIdentity == identity {
            if ideal.serves(width) { return ideal }
            natural = ideal
        }
        guard let b = shape(k, width: width, generation: g, natural: natural) else { return nil }
        if b.images.isEmpty, !resizing || b.width == .greatestFiniteMagnitude {
            pool.set(b.width == .greatestFiniteMagnitude ? LoomSharedTextBoxes.Key(palette: palette, text: k, width: .greatestFiniteMagnitude) : shared, b)
        }
        return b
    }

    private func localNaturalBox(_ key: TextKey, palette: Int) -> TextBox? {
        lock.lock()
        defer { lock.unlock() }
        guard let i = boxCache.find(key) else { return nil }
        return boxCache.entries[Int(i)].boxes.first { $0.width == .greatestFiniteMagnitude && $0.paletteIdentity == palette }
    }

    private struct TypesetterCache {
        struct Entry {
            let label: LoomCoreTextBackend.Label
            let typesetter: CTTypesetter
        }

        private var recent: [TextKey: Entry] = [:]
        private var older: [TextKey: Entry] = [:]
        private var recentUnits = 0

        mutating func take(_ key: TextKey) -> Entry? {
            if let entry = recent.removeValue(forKey: key) {
                recentUnits -= entry.label.length
                return entry
            }
            return older.removeValue(forKey: key)
        }

        mutating func put(_ entry: Entry, for key: TextKey) {
            let units = entry.label.length
            if recent.count >= 256 || recentUnits + units > 32_768 {
                older = recent
                recent = [:]
                recentUnits = 0
            }
            if let previous = recent.updateValue(entry, forKey: key) { recentUnits -= previous.label.length }
            recentUnits += units
        }
    }

    private func shape(_ k: TextKey, width: CGFloat, generation g: Int?, natural: TextBox? = nil) -> TextBox? {
        lock.lock()
        if let g = g, g != generation {
            lock.unlock()
            return nil
        }
        layoutCount += 1
        let theme = current
        let known = fonts[k.font]
        let previous = k.spans.isNull ? nil : (previousWrap?.width == width ? previousWrap : alternateWrap)
        let revision = generation
        lock.unlock()
        let usesNativeFont = theme.nativeFont(k.font) != nil
        let nativeTruncationInk = usesNativeFont && !k.spans.isNull ? k.font.style.flatMap(theme.nativeRichTruncationInk) : nil
        let base: (LoomFont, LoomCoreTextBackend.Style, CGFloat, CGFloat)
        if let f = known {
            base = f
        } else {
            let font = theme.font(k.font)
            let attrs = LoomCoreTextBackend.Style(font: font)
            let lh = floor(CTFontGetAscent(font) + CTFontGetDescent(font))
            base = (font, attrs, lh, floor(lh * 0.12))
            lock.lock()
            if g == nil || g == generation { fonts[k.font] = base }
            lock.unlock()
        }
        var attrs = base.1
        attrs.apply(k, font: base.0)
        if usesNativeFont, k.lineLimit == 1, k.align == .start, k.truncation != TextKey.clip, !k.text.isEmpty,
           k.font.lineHeightBits == 0, k.spans.isNull, k.markdown.isEmpty, k.firstLineIndent == 0, !k.strike, !k.underline, !k.text.contains(where: \.isNewline) {
            let original: CTLine
            let source = natural ?? (width < .greatestFiniteMagnitude && !k.secret ? localNaturalBox(k, palette: theme.identity) : nil)
            if let source, let line = source.lines.first, source.key.text.utf8.elementsEqual(k.text.utf8) {
                original = line
            } else {
                let attributed = attrs.label(k.text)
                original = LoomTypesetter.Breaker(attributed.typesetter, length: attributed.length).rest(at: 0)
            }
            let truncation: CTLineTruncationType = k.truncation == 1 ? .middle : (k.truncation == 2 ? .start : .end)
            let (line, truncated, truncationSource) = TextSystem.truncate(original, maxWidth: width, truncation: truncation) {
                truncationToken(font: base.0, attributes: attrs)
            }
            let size = CGSize(width: ceil(TextSystem.attributedLineWidth(line)), height: base.2 + base.3)
            let x = TextSystem.attributedLineContainsRightToLeftRuns(line) ? CGFloat(CTLineGetPenOffsetForFlush(line, 1, Double(size.width))) : 0
            let baseline = CGPoint(x: x, y: base.2 - base.3 * 2 + LoomTextBaseline.lift(base.0, lineHeight: base.2, spacing: base.3))
            let box = TextBox(key: k, width: truncated ? width : .greatestFiniteMagnitude, lines: [line],
                              origins: [baseline], size: size, usesNativeFont: true)
            box.lineHeight = base.2
            box.string = k.text as NSString
            box.paletteIdentity = theme.identity
            box.truncated = truncated
            box.truncationSource = truncationSource
            return box
        }
        var parsedLinks: [(range: NSRange, target: String)] = []
        var parsedSpoilers: [NSRange] = []
        var parsedEmojis: [(range: NSRange, id: String)] = []
        var parsedImages: [(range: NSRange, image: CGImage)] = []
        var backgrounds: [(range: NSRange, color: CGColor, ascent: CGFloat, descent: CGFloat, badge: Bool, block: Bool, pad: CGFloat, pill: Bool)] = []
        var inks: [TextInk] = []
        var backgroundInks: [ColorRef] = []
        var imageNames: [String] = []
        var hiddenBackground = false
        var quoteRanges: [(range: NSRange, quote: LoomQuote)] = []
        var string: LoomCoreTextBackend.Label
        if case let .spans(parsed) = k.spans, parsed.isPlain, k.markdown.isEmpty {
            string = attrs.label(parsed.string)
        } else if !k.spans.isNull || k.markdown == LoomRichMarkdown.mode {
            let rich = !k.spans.isNull ? TextSystem.spanText(k.spans, markdown: k.markdown, boldInk: k.boldInk, linkWeight: k.linkWeight) : LoomRichMarkdown.parse(k.text)
            let built = LoomCoreTextBackend.richLabel(rich, k, attrs, base.0, theme: theme, scale: scale)
            string = built.label
            parsedLinks = rich.links
            parsedSpoilers = rich.spoilers
            parsedEmojis = rich.emojis
            for item in rich.images {
                if let image = theme.images?(item.name) {
                    parsedImages.append((item.range, image))
                    imageNames.append(item.name)
                }
            }
            backgrounds = built.backgrounds
            backgroundInks = built.backgroundInks
            inks = built.inks
            hiddenBackground = built.hiddenBackground
            quoteRanges = rich.quotes
        } else if !k.markdown.isEmpty, LoomMarkdown.needsParsing(k.text, bold: k.markdown != LoomMarkdown.linksOnly) {
            let md = LoomMarkdown.parse(k.text, bold: k.markdown != LoomMarkdown.linksOnly)
            string = LoomCoreTextBackend.markdown(md, key: k, style: attrs, theme: theme, inks: &inks)
            parsedLinks = md.links
        } else {
            string = attrs.label(k.text)
        }
        let strikes = !inks.isEmpty && (k.strike || string.length > 0 && string.hasStrike)
        var legacyStrikes: [LoomLegacyStrike] = []
        if k.legacyStrike, string.length > 0 { (string, legacyStrikes) = string.extractingStrikes(base: base.0) }
        let css = k.font.lineHeightBits != 0 ? k.font.lineHeight(pointSize: base.0.pointSize) : nil
        let lineHeight = css ?? base.2
        let spacing = css == nil ? base.3 : 0
        let cssBaseline: CGFloat = css.map { l in
            let a = CTFontGetAscent(base.0), d = CTFontGetDescent(base.0)
            return (l - (a + d)) / 2 + a
        } ?? 0
        let lift = css == nil ? LoomTextBaseline.lift(base.0, lineHeight: lineHeight, spacing: spacing) : 0
        func baseline(_ k: Int) -> CGFloat {
            if css != nil { return ((CGFloat(k) * lineHeight + cssBaseline) * 2).rounded() / 2 }
            let before = k == 0 ? 0 : CGFloat(k) * lineHeight + CGFloat(k - 1) * spacing
            return floor(before + lineHeight - spacing * 2) + (k > 0 ? spacing : 0) + lift
        }
        let firstLineIndent = min(k.firstLineIndent, max(0, width - 1))
        let exceedsWidth = natural.map { !$0.wrapped && k.firstLineIndent == 0 && k.spans.isNull && k.markdown.isEmpty && $0.size.width > ceil(width) } ?? false
        let limit = k.lineLimit > 0 ? k.lineLimit : (k.truncates ? 1 : Int.max)
        var borrowed: TypesetterCache.Entry?
        let cacheable = !k.secret && string.length <= 1_024
        func sharedTypesetter() -> CTTypesetter {
            if let borrowed { return borrowed.typesetter }
            if cacheable {
                lock.lock()
                let entry = typesetters.take(k)
                lock.unlock()
                if let entry, entry.label == string {
                    borrowed = entry
                    return entry.typesetter
                }
            }
            let entry = TypesetterCache.Entry(label: string, typesetter: string.typesetter)
            borrowed = entry
            return entry.typesetter
        }
        defer {
            if cacheable, let borrowed {
                lock.lock()
                typesetters.put(borrowed, for: k)
                lock.unlock()
            }
        }
        var measuredLine: CTLine?
        if !exceedsWidth, quoteRanges.isEmpty, CGFloat(string.length) * base.0.pointSize * 0.12 <= width - firstLineIndent, !string.string.contains(where: \.isNewline) {
            let line: CTLine
            if CGFloat(string.length) * base.0.pointSize * 0.5 > width - firstLineIndent || (cacheable && width == .greatestFiniteMagnitude && !k.spans.isNull) {
                line = LoomTypesetter.Breaker(sharedTypesetter(), length: string.length).rest(at: 0)
                if limit == 1 { measuredLine = line }
            } else {
                line = string.line
            }
            let w = LoomTypesetter.lineWidth(line)
            let occupied = w + firstLineIndent
            if occupied <= width {
                let free = ceil(occupied) - occupied
                let trailing = k.align == .end || (k.naturalAlignment && TextSystem.attributedLineContainsRightToLeftRuns(line))
                let x = firstLineIndent + (k.align == .center ? free / 2 : (trailing ? free : 0))
                let cacheWidth = firstLineIndent == k.firstLineIndent ? CGFloat.greatestFiniteMagnitude : width
                let box = TextBox(key: k, width: cacheWidth, lines: [line], origins: [CGPoint(x: x, y: baseline(0))], size: CGSize(width: ceil(occupied), height: lineHeight + spacing), usesNativeFont: usesNativeFont)
                box.links = parsedLinks
                box.spoilers = parsedSpoilers
                box.emojis = parsedEmojis
                box.images = parsedImages
                box.imageScale = theme.resolvedImageScale(fallback: scale)
                box.backgrounds = backgrounds
                box.inks = inks
                box.backgroundInks = backgroundInks
                box.imageNames = imageNames
                box.hasStrike = strikes
                box.legacyStrikes = legacyStrikes
                box.hiddenBackground = hiddenBackground
                box.paletteIdentity = theme.identity
                box.string = string.string as NSString
                box.lineHeight = lineHeight
                box.noteColors(string, theme)
                return box
            }
        }
        let length = string.length
        var lines: [CTLine] = []
        var origins: [CGPoint] = []
        var truncated = false
        var truncationSource: CTLine?
        var start = 0
        var maxW: CGFloat = 0
        var y: CGFloat = 0
        let reusable = length > 1_024 && length <= 32_768 && !k.spans.isNull && !k.secret && k.host == nil
            && limit == Int.max && k.truncation != TextKey.balance && firstLineIndent == 0
            && quoteRanges.isEmpty && parsedImages.isEmpty && parsedEmojis.isEmpty
            && string.string.first?.isLetter == true
            && string.isSingleParagraph
        if reusable, let previous, previous.width == width, previous.palette == theme.identity,
           previous.lines.count >= 5 {
            let count = previous.lines.count - 3
            let end = CTLineGetStringRange(previous.lines[count + 1]).location
            if string.matchesPrefix(of: previous.label, through: end) {
                for line in previous.lines.prefix(count) {
                    origins.append(CGPoint(x: 0, y: baseline(lines.count)))
                    lines.append(line)
                    maxW = max(maxW, min(width, LoomTypesetter.lineWidth(line)))
                    y += lineHeight + spacing
                }
                start = CTLineGetStringRange(previous.lines[count]).location
            }
        }
        let tail = start > 0 ? string.tailTypesetter(at: start) : nil
        let breaker = LoomTypesetter.Breaker(tail ?? sharedTypesetter(), length: length)
        let breakWidth = k.truncation == TextKey.balance && limit == Int.max ? TextSystem.balancedWidth(breaker, width: width) : width
        var quoteBoxes: [TextQuote] = []
        if !quoteRanges.isEmpty {
            let q = TextSystem.quotedLines(breaker, text: string.bridged, width: width, limit: limit, quotes: quoteRanges, lineHeight: lineHeight, spacing: spacing, truncation: Int(k.truncation), attrs: attrs, font: k.font, theme: theme)
            lines = q.lines
            origins = q.origins
            maxW = q.width
            y = q.height
            truncated = q.truncated
            truncationSource = q.source
            quoteBoxes = q.boxes
        } else {
            while start < length {
                let indent = lines.isEmpty ? firstLineIndent : 0
                let lineWidth = breakWidth - indent
                let count = breaker.count(at: start, width: lineWidth)
                let line: CTLine
                let isLast = lines.count + 1 == limit && start + count < length
                if isLast && k.truncation == TextKey.clip {
                    line = breaker.line(at: start, count: count)
                    truncated = true
                } else if isLast {
                    let rest: CTLine
                    if start == 0, let measuredLine {
                        rest = measuredLine
                    } else if start == 0, exceedsWidth, let natural, let line = natural.lines.first, natural.key.text.utf8.elementsEqual(k.text.utf8) {
                        rest = line
                    } else {
                        rest = breaker.rest(at: start)
                    }
                    truncationSource = rest
                    let mode: CTLineTruncationType = k.truncation == 1 ? .middle : (k.truncation == 2 ? .start : .end)
                    func token() -> CTLine {
                        var tokenAttributes = attrs
                        if usesNativeFont && (!inks.isEmpty || nativeTruncationInk != nil) {
                            let ink: Int
                            if let nativeTruncationInk {
                                ink = TextSystem.ink(nativeTruncationInk, "text", &inks)
                            } else {
                                let index = min(length - 1, breaker.clusterEnd(at: start, width: lineWidth))
                                ink = string.truncationInk(near: index)
                            }
                            tokenAttributes.setInk(ink, color: theme.color(inks[ink].ref, default: inks[ink].fallback))
                        }
                        return truncationToken(font: base.0, attributes: tokenAttributes)
                    }
                    line = LoomTypesetter.paragraphEndLine(string.bridged, from: start, maxWidth: lineWidth, truncation: mode, token: token)
                        ?? LoomTypesetter.truncate(rest, maxWidth: lineWidth, truncation: mode, token: token, unfitted: { _ in breaker.line(at: start, count: count) }).line
                    truncated = true
                } else {
                    line = breaker.line(at: start, count: count)
                }
                let w = min(width, LoomTypesetter.lineWidth(line))
                maxW = max(maxW, min(width, w + indent))
                lines.append(line)
                origins.append(CGPoint(x: indent, y: baseline(lines.count - 1)))
                y += lineHeight + spacing
                start += count
                if isLast || lines.count >= limit { break }
            }
        }
        if lines.isEmpty { y = lineHeight + spacing }
        let size = CGSize(width: ceil(maxW), height: y)
        if (k.align != .start || k.naturalAlignment), quoteBoxes.isEmpty {
            for i in 0..<lines.count {
                if k.naturalAlignment && !TextSystem.attributedLineContainsRightToLeftRuns(lines[i]) { continue }
                let w = LoomTypesetter.lineWidth(lines[i])
                let free = size.width - w - origins[i].x
                origins[i].x += k.align == .center ? free / 2 : free
            }
        }
        let box = TextBox(key: k, width: width, lines: lines, origins: origins, size: size, usesNativeFont: usesNativeFont)
        box.links = parsedLinks
        box.spoilers = parsedSpoilers
        box.emojis = parsedEmojis
        box.images = parsedImages
        box.imageScale = theme.resolvedImageScale(fallback: scale)
        box.backgrounds = backgrounds
        box.inks = inks
        box.backgroundInks = backgroundInks
        box.imageNames = imageNames
        box.hasStrike = strikes
        box.legacyStrikes = legacyStrikes
        box.hiddenBackground = hiddenBackground
        box.paletteIdentity = theme.identity
        box.string = string.string as NSString
        box.lineHeight = lineHeight
        box.wrapped = true
        box.truncated = truncated
        box.noteColors(string, theme)
        box.truncationSource = truncationSource
        box.quotes = quoteBoxes
        if reusable {
            #if (DEBUG || LOOM_BENCH) && os(macOS)
            box.canReuseWrappedLines = true
            #endif
            lock.lock()
            if revision == generation {
                if previousWrap?.width != width { alternateWrap = previousWrap }
                previousWrap = WrappedText(label: string, width: width, palette: theme.identity, lines: lines)
            }
            lock.unlock()
        }
        return box
    }

    static func balancedWidth(_ breaker: LoomTypesetter.Breaker, width: CGFloat) -> CGFloat {
        func lines(_ w: CGFloat, stopAfter limit: Int) -> Int {
            var start = 0, n = 0
            while start < breaker.length && n <= limit {
                start += breaker.count(at: start, width: w)
                n += 1
            }
            return n
        }
        let target = lines(width, stopAfter: .max)
        guard target > 1, width < .greatestFiniteMagnitude else { return width }
        var low: CGFloat = 1
        var high = width
        while high - low > 1 {
            let middle = floor((low + high) / 2)
            if lines(middle, stopAfter: target) > target { low = middle } else { high = middle }
        }
        return high
    }

    static func hasEmoji(_ s: ElementStyle) -> Bool {
        let spans = s.spans
        return !spans.isNull && LoomSpans.hasEmoji(spans)
    }

    static func hasSpoilers(_ s: ElementStyle) -> Bool {
        if !s.spans.isNull { return LoomSpans.hasSpoiler(s.spans) || (s.markdown == LoomRichMarkdown.mode && s.text.contains("||")) }
        return s.markdown == LoomRichMarkdown.mode && s.text.contains("||")
    }

    public func fieldBaseline(_ element: Element, height: CGFloat) -> CGFloat? {
        guard element.kind == .textField, !LoomMultilineField.applies(element),
              let metrics = Self.fieldMetrics(cachedFont(element.effectiveFont)) else { return nil }
        return (height - metrics.height) / 2 + metrics.baseline
    }

    private static let fieldMetricsLock = NSLock()
    private static var fieldMetricsCache: [String: (height: CGFloat, baseline: CGFloat)] = [:]

    static func fieldMetrics(_ font: LoomFont) -> (height: CGFloat, baseline: CGFloat)? {
        let key = font.fontName + "|" + String(Double(font.pointSize))
        fieldMetricsLock.lock()
        let cached = fieldMetricsCache[key]
        fieldMetricsLock.unlock()
        if let cached { return cached }
        guard Thread.isMainThread else { return nil }
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.font = font
        field.stringValue = "Hg"
        let height = ceil(field.intrinsicContentSize.height)
        field.frame = NSRect(x: 0, y: 0, width: 200, height: height)
        let metrics = (height: height, baseline: field.firstBaselineOffsetFromTop)
        fieldMetricsLock.lock()
        if fieldMetricsCache.count > 64 { fieldMetricsCache.removeAll() }
        fieldMetricsCache[key] = metrics
        fieldMetricsLock.unlock()
        return metrics
    }

    public func firstBaseline(_ element: Element) -> CGFloat? {
        if let c = element.textLayout as? CounterBox { return c.baseline }
        return (element.textLayout as? TextBox)?.origins.first?.y
    }

    static func ink(_ ref: ColorRef?, _ fallback: String, _ inks: inout [TextInk]) -> Int {
        let ink = TextInk(ref: ref, fallback: fallback)
        if let i = inks.firstIndex(of: ink) { return i }
        inks.append(ink)
        return inks.count - 1
    }

    public func textBrokeLines(_ element: Element) -> Bool? {
        guard !deferring, element.textStamp == element.styleStamp, let box = element.textLayout as? TextBox,
              !box.checksHostRegistration, box.quotes.isEmpty, box.key.firstLineIndent == 0,
              box.key.truncation != TextKey.balance, box.size.width.rounded(.down) == box.size.width else { return nil }
        return box.truncated || box.lines.count > 1
    }

    public func measureText(_ element: Element, maxWidth: CGFloat) -> CGSize {
        let width = TextSystem.width(maxWidth)
        if let b = current(element, width: width, maxWidth: maxWidth) { hits += 1; return b.size }
        if !element.style.counter.isEmpty { return counterBox(element).size }
        let (k, hosted) = resolveHost(key(element), reusing: element.textLayout as? TextBox)
        if let hosted {
            attachHost(hosted, to: element)
            return hosted.size
        }
        if deferring, let size = estimate(element, key: k, width: width) { return size }
        return box(element, key: k, width: width).size
    }

    static func key(spans: Value, style s: Style, lineLimit: Int?) -> TextKey {
        var k = TextKey(text: "", font: s.font, lineLimit: lineLimit ?? 0, align: .start, strike: false, underline: false, markdown: s.markdown, spans: spans, truncation: s.truncation)
        k.kern = s.kerning
        return k
    }

    func spanSize(_ spans: Value, style: Style, maxWidth: CGFloat, lineLimit: Int?) -> (size: CGSize, lines: Int)? {
        box(for: TextSystem.key(spans: spans, style: style, lineLimit: lineLimit), width: maxWidth).map { ($0.size, $0.lines.count) }
    }

    func box(for k: TextKey, width: CGFloat) -> TextBox? {
        let w = TextSystem.width(width)
        if let b = cached(k, width: w) { hits += 1; return b }
        guard let b = layout(k, width: w, generation: nil) else { return nil }
        insert(b, generation: nil)
        return b
    }

    func box(for k: TextKey) -> TextBox {
        if let b = cached(k, width: .greatestFiniteMagnitude) { hits += 1; return b }
        let b = layout(k, width: .greatestFiniteMagnitude, generation: nil) ?? TextBox(key: k, width: .greatestFiniteMagnitude, lines: [], origins: [], size: .zero)
        insert(b, generation: nil)
        return b
    }

    public func imageSize(_ element: Element) -> CGSize {
        let s = element.style
        let f = element.effectiveFont
        let side = f.size ?? theme.fontSizes[f.style ?? "body"]?.0 ?? 16
        if s.width == nil, s.height == nil, !s.image.isEmpty {
            let imageScale = theme.resolvedImageScale(fallback: scale)
            if let images, images.handles(s.image) {
                let key = ImageSizeKey(name: s.image, scale: imageScale)
                lock.lock()
                let cached = imageSizes[key]
                lock.unlock()
                if let cached { return cached }
                if let resolved = images.imageSize(s.image, scale: imageScale) {
                    lock.lock()
                    if imageSizes.count >= 512 { imageSizes.removeAll(keepingCapacity: true) }
                    imageSizes[key] = resolved
                    lock.unlock()
                    return resolved
                }
            } else if let size = TextSystem.themedImageSize(image: s.image, checkmark: s.checkmark, theme: theme, scale: scale) {
                noteThemedImage(element, size: size)
                return size
            } else if let size = LoomSymbolStyle.naturalSize(element) {
                return size
            }
        }
        let w = s.width.flatMap { $0.isFinite ? $0 : nil }
        let h = s.height.flatMap { $0.isFinite ? $0 : nil }
        return CGSize(width: w ?? h ?? side + 4, height: h ?? w ?? side + 4)
    }

    public func naturalImageSize(_ name: String) -> CGSize? {
        guard !name.isEmpty else { return nil }
        if let images, images.handles(name) { return images.imageSize(name, scale: theme.resolvedImageScale(fallback: scale)) }
        return TextSystem.themedImageSize(image: name, checkmark: "", theme: theme, scale: scale)
    }

    static func themedImageSize(image: String, checkmark: String, theme: LoomTheme, scale: CGFloat) -> CGSize? {
        guard let img = theme.images?(image) else { return nil }
        let imageScale = theme.resolvedImageScale(fallback: scale)
        if !checkmark.isEmpty, let mark = theme.images?(checkmark) {
            return CGSize(width: CGFloat(max(img.width, mark.width)) / imageScale, height: CGFloat(max(img.height, mark.height)) / imageScale)
        }
        return CGSize(width: CGFloat(img.width) / imageScale, height: CGFloat(img.height) / imageScale)
    }

    private func noteThemedImage(_ element: Element, size: CGSize) {
        lock.lock()
        defer { lock.unlock() }
        measuredThemedImages[ObjectIdentifier(element)] = MeasuredThemedImage(element: element, size: size)
        guard measuredThemedImages.count >= themedImagePruneThreshold else { return }
        measuredThemedImages = measuredThemedImages.filter { $0.value.element != nil }
        themedImagePruneThreshold = max(256, measuredThemedImages.count * 2)
    }

    func themedImagesResized(under next: LoomTheme) -> [Element] {
        lock.lock()
        let measured = measuredThemedImages
        lock.unlock()
        guard !measured.isEmpty else { return [] }
        var sizes: [String: CGSize?] = [:]
        var resized: [Element] = []
        for entry in measured.values {
            guard let element = entry.element else { continue }
            let s = element.style
            guard s.width == nil, s.height == nil, !s.image.isEmpty, images?.handles(s.image) != true else { continue }
            let key = s.checkmark.isEmpty ? s.image : s.image + "\n" + s.checkmark
            let size: CGSize?
            if let known = sizes[key] {
                size = known
            } else {
                size = TextSystem.themedImageSize(image: s.image, checkmark: s.checkmark, theme: next, scale: scale)
                sizes[key] = size
            }
            if size != entry.size { resized.append(element) }
        }
        return resized
    }
}


final class LoomSharedTextBoxes {
    struct Key: Hashable {
        let palette: Int
        let text: TextKey
        let width: CGFloat
    }

    static let shared = LoomSharedTextBoxes(limit: 1024)

    private let limit: Int
    private struct Entry {
        let hash: Int
        let palette: Int
        let width: CGFloat
        weak var box: TextBox?
    }
    private var index = TextBoxIndex()
    private var entries: [Entry] = []
    private var head = 0
    private let lock = NSLock()

    init(limit: Int) { self.limit = limit }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    private func match(_ key: Key, hash: Int) -> Int32? {
        index.find(hash) { i in
            guard entries[i].palette == key.palette, entries[i].width == key.width, let box = entries[i].box else { return false }
            return box.key == key.text
        }
    }

    func get(_ key: Key) -> TextBox? {
        let hash = key.hashValue
        lock.lock()
        defer { lock.unlock() }
        guard let i = match(key, hash: hash) else { return nil }
        return entries[Int(i)].box
    }

    func set(_ key: Key, _ box: TextBox) {
        let hash = key.hashValue
        lock.lock()
        defer { lock.unlock() }
        guard limit > 0 else { return }
        let entry = Entry(hash: hash, palette: key.palette, width: key.width, box: box)
        var vacant: Int?
        if let i = index.find(hash, matching: { i in
            guard let current = entries[i].box else {
                vacant = i
                return false
            }
            return entries[i].palette == key.palette && entries[i].width == key.width && current.key == key.text
        }) {
            entries[Int(i)].box = box
            return
        }
        if let vacant {
            entries[vacant] = entry
            return
        }
        let i: Int
        if entries.count < limit {
            i = entries.count
            entries.append(entry)
        } else {
            i = head
            index.remove(Int32(i), hash: entries[i].hash)
            entries[i] = entry
            head = (head + 1) % limit
        }
        index.insert(Int32(i), hash: hash)
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        index = TextBoxIndex()
        entries.removeAll()
        head = 0
    }

    private static let paletteLock = NSLock()
    private static var lastPalette: (colors: [String: CGColor], fonts: [String: (CGFloat, String)], nativeFonts: [String: LoomFont], family: LoomFontFamily?, dark: Bool, key: Int)?

    static func palette(_ theme: LoomTheme) -> Int {
        paletteLock.lock()
        defer { paletteLock.unlock() }
        if let last = lastPalette, last.dark == theme.isDark, last.colors == theme.colors, last.nativeFonts == theme.nativeFonts, last.family == theme.fontFamily, last.fonts.count == theme.fontSizes.count,
           last.fonts.allSatisfy({ k, v in theme.fontSizes[k].map { $0.0 == v.0 && $0.1 == v.1 } ?? false }) {
            return last.key
        }
        let key = hash(theme)
        lastPalette = (theme.colors, theme.fontSizes, theme.nativeFonts, theme.fontFamily, theme.isDark, key)
        return key
    }

    private static func hash(_ theme: LoomTheme) -> Int {
        var colorHash = 0
        for (k, c) in theme.colors {
            var h = Hasher()
            h.combine(k)
            if let comps = c.components { for v in comps { h.combine(v) } }
            colorHash = colorHash &+ h.finalize()
        }
        var fontHash = 0
        for (k, f) in theme.fontSizes {
            var h = Hasher()
            h.combine(k)
            h.combine(f.0)
            h.combine(f.1)
            fontHash = fontHash &+ h.finalize()
        }
        var h = Hasher()
        h.combine(colorHash)
        h.combine(fontHash)
        h.combine(theme.nativeFonts)
        h.combine(theme.fontFamily)
        h.combine(theme.isDark)
        return h.finalize()
    }
}

extension TextBox {
    static let pieceRange = 1 << 20

    static func pieceRange(_ value: Value) -> (from: Int, to: Int)? {
        guard case let .list(bounds) = value, bounds.count == 2, let from = bounds[0].asInt, let to = bounds[1].asInt,
              abs(from) <= pieceRange, abs(to) <= pieceRange else { return nil }
        return (from, to)
    }

    var supportsPieces: Bool { key.host == nil && spoilers.isEmpty && emojis.isEmpty && images.isEmpty && backgrounds.isEmpty && quotes.isEmpty }

    func piece(_ range: (from: Int, to: Int)) -> TextBox {
        let copy = TextBox(key: key, width: width, lines: lines, origins: origins, size: size, usesNativeFont: usesNativeFont)
        copy.piece = range
        copy.pieceSource = serial
        copy.links = links
        copy.string = string
        copy.lineHeight = lineHeight
        copy.imageScale = imageScale
        copy.inks = inks
        copy.inkColors = inkColors
        copy.inkVersion = inkVersion
        copy.usedInks = usedInks
        copy.drawnColors = drawnColors
        copy.truncationInk = truncationInk
        copy.paletteIdentity = paletteIdentity
        copy.hasStrike = hasStrike
        copy.wrapped = wrapped
        copy.truncated = truncated
        copy.truncationSource = truncationSource
        return copy
    }

    func isPiece(of source: TextBox, _ range: (from: Int, to: Int)) -> Bool {
        pieceSource == source.serial && piece.map { $0.from == range.from && $0.to == range.to } == true && inkVersion == source.inkVersion
    }

    func pieceGlyphs(_ run: CTRun, _ range: (from: Int, to: Int)) -> [CFRange] {
        let n = CTRunGetGlyphCount(run)
        guard n > 0 else { return [] }
        let token = (CTRunGetAttributes(run) as NSDictionary)[LoomCoreTextBackend.truncationTokenKey.rawValue as NSString] != nil
        if token { return range.from <= -1 && -1 < range.to ? [CFRange(location: 0, length: n)] : [] }
        var indices = [CFIndex](repeating: 0, count: n)
        CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
        var out: [CFRange] = []
        var start = -1
        for g in 0 ... n {
            let inside = g < n && indices[g] >= range.from && indices[g] < range.to
            if inside, start < 0 { start = g }
            if !inside, start >= 0 {
                out.append(CFRange(location: start, length: g - start))
                start = -1
            }
        }
        return out
    }

    static let pieceEdge: CGFloat = 100_000

    private func pieceDevice(_ position: CGFloat, x: CGFloat, in ctx: CGContext) -> CGFloat {
        guard abs(x) < TextBox.pieceEdge else { return position }
        let d = ctx.convertToDeviceSpace(CGPoint(x: position, y: 0))
        return ctx.convertToUserSpace(CGPoint(x: d.x.rounded(), y: d.y)).x
    }

    func pieceSlabs(_ run: CTRun, _ range: (from: Int, to: Int), anyDirection: Bool = false) -> [(minX: CGFloat, maxX: CGFloat)]? {
        guard anyDirection || CTRunGetStatus(run).contains(.rightToLeft) else { return nil }
        let n = CTRunGetGlyphCount(run)
        guard n > 0 else { return [] }
        var indices = [CFIndex](repeating: 0, count: n)
        var positions = [CGPoint](repeating: .zero, count: n)
        var advances = [CGSize](repeating: .zero, count: n)
        CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
        CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
        CTRunGetAdvances(run, CFRange(location: 0, length: 0), &advances)
        let owners = (0 ..< n).filter { advances[$0].width > 0 }.sorted { positions[$0].x < positions[$1].x }
        var slabs: [(minX: CGFloat, maxX: CGFloat)] = []
        for (k, g) in owners.enumerated() where indices[g] >= range.from && indices[g] < range.to {
            let minX = k == 0 ? -TextBox.pieceEdge : positions[g].x
            let maxX = k + 1 == owners.count ? TextBox.pieceEdge : positions[owners[k + 1]].x
            if let last = slabs.last, last.maxX == minX {
                slabs[slabs.count - 1].maxX = maxX
            } else {
                slabs.append((minX, maxX))
            }
        }
        return slabs
    }

    func drawPiece(_ range: (from: Int, to: Int), recolored: Bool, color: CGColor, in ctx: CGContext) {
        func device(_ x: CGFloat) -> CGFloat {
            guard abs(x) < TextBox.pieceEdge else { return x }
            let d = ctx.convertToDeviceSpace(CGPoint(x: x, y: 0))
            return ctx.convertToUserSpace(CGPoint(x: d.x.rounded(), y: d.y)).x
        }
        for (line, o) in zip(lines, origins) {
            for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
                let slabs = pieceSlabs(run, range)
                let parts = slabs == nil ? pieceGlyphs(run, range) : []
                guard !(slabs?.isEmpty ?? parts.isEmpty) else { continue }
                if recolored {
                    let fill = runInk(CTRunGetAttributes(run) as NSDictionary) ?? color
                    if fill.alpha == 0 { continue }
                    ctx.setFillColor(fill)
                }
                if let slabs {
                    for slab in slabs {
                        let minX = device(o.x + slab.minX), maxX = device(o.x + slab.maxX)
                        guard maxX > minX else { continue }
                        ctx.saveGState()
                        ctx.clip(to: CGRect(x: minX, y: -TextBox.pieceEdge, width: maxX - minX, height: 2 * TextBox.pieceEdge))
                        ctx.textPosition = o
                        CTRunDraw(run, ctx, CFRange(location: 0, length: 0))
                        ctx.restoreGState()
                    }
                    continue
                }
                for part in parts {
                    ctx.textPosition = o
                    CTRunDraw(run, ctx, part)
                }
            }
        }
        if recolored { ctx.setFillColor(color) }
    }

    func pieceInk(_ range: (from: Int, to: Int)) -> CGRect {
        var out = CGRect.null
        for (line, o) in zip(lines, origins) {
            for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
                let slabs = pieceSlabs(run, range)
                let parts = slabs == nil ? pieceGlyphs(run, range) : [CFRange(location: 0, length: CTRunGetGlyphCount(run))]
                guard !(slabs?.isEmpty ?? parts.isEmpty) else { continue }
                let n = CTRunGetGlyphCount(run)
                var glyphs = [CGGlyph](repeating: 0, count: n)
                var positions = [CGPoint](repeating: .zero, count: n)
                CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
                CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
                let font = loomRunFont(run)
                var ink = CGRect.null
                for part in parts {
                    for g in part.location ..< part.location + part.length {
                        var bounds = CGRect.zero
                        if let font {
                            var glyph = glyphs[g]
                            CTFontGetBoundingRectsForGlyphs(font, .default, &glyph, &bounds, 1)
                            bounds = bounds.offsetBy(dx: positions[g].x, dy: positions[g].y)
                        } else {
                            bounds = CTRunGetImageBounds(run, nil, CFRange(location: g, length: 1))
                        }
                        guard !bounds.isEmpty, !bounds.isNull else { continue }
                        ink = ink.union(bounds)
                    }
                }
                guard !ink.isNull else { continue }
                if let slabs {
                    for slab in slabs {
                        let minX = max(ink.minX, slab.minX) - 1, maxX = min(ink.maxX, slab.maxX) + 1
                        guard maxX > minX else { continue }
                        out = out.union(CGRect(x: o.x + minX, y: o.y - ink.maxY, width: maxX - minX, height: ink.height))
                    }
                } else {
                    out = out.union(CGRect(x: o.x + ink.minX, y: o.y - ink.maxY, width: ink.width, height: ink.height))
                }
            }
        }
        if underlined {
            for (line, o) in zip(lines, origins) {
                for underline in underlines(line) {
                    for slab in underline.slabs ?? [] {
                        let minX = max(underline.minX, slab.minX), maxX = min(underline.maxX, slab.maxX)
                        guard maxX > minX else { continue }
                        out = out.union(CGRect(x: o.x + minX, y: o.y + 1, width: maxX - minX, height: 1))
                    }
                }
            }
        }
        return out.isNull ? .zero : out
    }
}
