import CLoomHost
import Foundation
import LoomCore

struct Span: Hashable {
    var text: String
    var face: Face
    var flags: UInt32 = 0
    var ink = Ink(0, 0, 0)
    var background = Ink.clear
    var kern = 0.0
    var attachment: Double?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.face == rhs.face && lhs.flags == rhs.flags && lhs.ink == rhs.ink && lhs.background == rhs.background
            && lhs.kern == rhs.kern && lhs.attachment == rhs.attachment && lhs.text.utf8.elementsEqual(rhs.text.utf8)
    }
}

final class TextBlock {
    fileprivate(set) var id: UInt32 = 0
    let lines: Int
    let size: CGSize
    let truncated: Bool
    let baselines: [Double]
    let widths: [Double]
    let height: Double
    let ascent: Double
    let descent: Double
    private let indent: Double
    private let bounds: [Range<Int>]
    private let rightToLeft: [Bool]
    private let hidden: Range<Int>?
    var stamp = 0
    private var knownRuns: [Int: [LineRun]] = [:]
    private(set) lazy var hasRightToLeft = (0..<lines).contains { runs($0).contains(where: \.rightToLeft) }

    fileprivate init(_ key: Typesetter.Key, shaper: HostTextShaper) {
        let text = LoomClusterText(key.spans.map { span in
            .init(span.text, style: shaper.style(span.face, italic: span.flags & 1 != 0, kern: span.kern, attachment: span.attachment))
        }, shaper: shaper)
        let face = key.base ?? key.spans.first?.face ?? Face(family: "", size: 13, weight: 400)
        let metrics = shaper.metrics(face)
        ascent = metrics.ascent
        descent = metrics.descent
        let grid: LoomLineGrid
        if let height = key.lineHeight {
            grid = LoomLineGrid(ascent: CGFloat(ascent), descent: CGFloat(descent), fixedHeight: CGFloat(height))
        } else {
            let line = CGFloat((ascent + descent).rounded(.down))
            grid = LoomLineGrid(height: line, spacing: LoomTextBaseline.spacing(lineHeight: line))
        }
        height = Double(grid.advance)
        indent = min(key.indent, max(0, key.width - 1))
        let width = CGFloat(key.width), shortens = key.truncation == .middle || key.truncation == .start
        let limit = key.limit > 0 ? key.limit : shortens ? 1 : Int.max
        let breaker = text.breaker()
        var flow = LoomTextFlow<LoomClusterLine>(grid: grid, width: width)
        flow.wrap(breaker, breakWidth: key.truncation == .balance && limit == .max ? breaker.balancedWidth(width) : width,
                  indent: CGFloat(indent), limit: limit, clips: key.truncation == .clip) { start, count, room in
            breaker.lastLine(at: start, count: count, width: room, truncation: key.truncation.cut) {
                LoomClusterText([.init("\u{2026}", style: shaper.style(face))], shaper: shaper).breaker().rest(at: 0)
            }
        }
        truncated = flow.truncated
        let string = text.string, isHardEnd = string.utf8.last == 0x0A
        let units = string.utf16
        func byte(_ offset: Int) -> Int { string.utf8.distance(from: string.startIndex, to: units.index(string.startIndex, offsetBy: offset)) }
        func end(_ line: LoomClusterLine) -> Int {
            let end = byte(NSMaxRange(line.characterRange))
            return end > 0 && line.characterRange.length > 0 && string.utf8[string.utf8.index(string.startIndex, offsetBy: end - 1)] == 0x0A ? end - 1 : end
        }
        loom_text_begin()
        for span in key.spans {
            if let width = span.attachment {
                loom_text_attachment(HostTextShaper.plain(span.text), Float(span.face.size), Float(width))
            } else {
                loom_text_span(HostTextShaper.plain(span.text), span.face.family, Float(span.face.size), Float(span.face.weight), span.flags | (span.face.tabular ? 8 : 0),
                               span.ink.packed, span.background.packed, Float(span.kern))
            }
        }
        var ink = key.spans.first?.ink ?? Ink(0, 0, 0)
        if let last = flow.lines.last, last.cut != nil {
            var range = NSRange()
            let room = width - (flow.lines.count == 1 ? CGFloat(indent) : 0)
            let near = min(text.length - 1, breaker.clusterEnd(at: last.characterRange.location, width: room))
            var location = 0
            for span in key.spans {
                range = NSRange(location: location, length: span.text.utf16.count)
                if NSLocationInRange(near, range) { ink = span.ink; break }
                location = NSMaxRange(range)
            }
        }
        loom_text_base(face.family, Float(face.size), Float(face.weight), face.tabular ? 8 : 0, ink.packed)
        hidden = flow.lines.last?.cut.map { byte($0.lowerBound)..<byte($0.upperBound) }
        var bounds = flow.lines.map { byte($0.characterRange.location)..<end($0) }
        for (line, bytes) in zip(flow.lines, bounds) {
            loom_text_line(UInt32(bytes.lowerBound), UInt32(bytes.upperBound), line.cut != nil, UInt32(byte(line.cut?.lowerBound ?? 0)), UInt32(byte(line.cut?.upperBound ?? 0)))
        }
        var size = flow.size
        if key.editing, isHardEnd, !flow.truncated, bounds.count < limit {
            let last = UInt32(string.utf8.count)
            loom_text_line(last, last, false, 0, 0)
            bounds.append(Int(last)..<Int(last))
            size.height += grid.advance
        }
        id = loom_text_end()
        self.bounds = bounds
        rightToLeft = key.natural ? flow.lines.map(\.flowsRightToLeft) : []
        self.size = size
        lines = bounds.count
        baselines = bounds.indices.map { Double(grid.baseline($0)) }
        let id = id
        widths = bounds.indices.map { Double(loom_text_line_width(id, UInt32($0))) }
    }

    deinit { loom_text_free(id) }

    func x(_ line: Int, _ byte: Int) -> Double { Double(loom_text_x(id, UInt32(line), UInt32(byte))) }
    func byte(_ line: Int, _ x: Double) -> Int { Int(loom_text_byte(id, UInt32(line), Float(x))) }
    func start(_ line: Int) -> Int { bounds.indices.contains(line) ? bounds[line].lowerBound : 0 }
    func end(_ line: Int) -> Int { bounds.indices.contains(line) ? bounds[line].upperBound : 0 }

    func runs(_ line: Int) -> [LineRun] {
        if let known = knownRuns[line] { return known }
        let runs = (0..<loom_text_runs(id, UInt32(line))).map { index in
            let run = loom_text_run(id, UInt32(line), index)
            return LineRun(bytes: Int(run.start)..<Int(run.end), left: Double(run.left), right: Double(run.right), rightToLeft: run.rtl)
        }
        knownRuns[line] = runs
        return runs
    }

    func x(_ line: Int, _ byte: Int, _ side: CaretSide) -> Double { runs(line).run(at: byte, side)?.edge(byte) ?? x(line, byte) }

    func precedes(_ line: Int, _ byte: Int, _ x: Double) -> Bool {
        if let hidden, !hidden.isEmpty, hidden.lowerBound == byte { return true }
        let runs = runs(line)
        guard runs.side(at: byte, near: x) == .previous else { return false }
        let edge = self.x(line, byte, .previous)
        return runs.run(at: byte, .previous)?.rightToLeft == true ? x >= edge : x < edge
    }

    func lead(_ line: Int, width: Double, align: Align) -> Double {
        guard widths.indices.contains(line) else { return 0 }
        let start = line == 0 ? indent : 0
        if rightToLeft.indices.contains(line), rightToLeft[line] { return max(start, Double(size.width) - widths[line]) }
        switch align {
        case .center: return start + max(0, ((width - start - widths[line]) / 2).rounded())
        case .end: return max(start, width - widths[line])
        default: return start
        }
    }

    func rects(_ from: Int, _ to: Int, origin: (Int) -> CGPoint = { _ in .zero }) -> [CGRect] {
        (0..<lines).flatMap { line -> [CGRect] in
            let last = end(line)
            let a = max(from, start(line)), b = min(to, last)
            guard a < b else { return [] }
            return rects(line, a..<b, lineEnd: last, at: origin(line))
        }
    }

    func forEachImageRect(_ marks: [Mark], origin: (Int) -> CGPoint, draw: (String, CGRect, Double) -> Void) {
        Mark.imageFragments(marks, lines: lines, bounds: { start($0)..<end($0) }) { name, line, bytes, last, shown in
            for rect in rects(line, bytes, lineEnd: last, at: origin(line)) { draw(name, rect, shown) }
        }
    }

    private func rects(_ line: Int, _ bytes: Range<Int>, lineEnd: Int, at: CGPoint) -> [CGRect] {
        let runs = runs(line), place = x(line, bytes.lowerBound)
        let isPainted = !runs.isEmpty && hidden?.clamped(to: bytes) != bytes
        let spans = isPainted ? runs.spans(bytes, lineEnd: lineEnd, width: widths[line], x: { x(line, $0) }) : [place...place]
        return spans.map { span in
            CGRect(x: Double(at.x) + span.lowerBound, y: Double(at.y) + baselines[line] - ascent,
                   width: span.upperBound - span.lowerBound, height: ascent + descent)
        }
    }
}

final class Typesetter: TextMeasurer, LoomSpanTextLayout {
    enum Truncation: Int {
        case end, middle, start, balance, clip

        init(_ value: UInt8) { self = Self(rawValue: Int(value)) ?? .end }

        var cut: LoomTextTruncation {
            switch self {
            case .middle: return .middle
            case .start: return .start
            default: return .end
            }
        }
    }

    struct Key: Hashable {
        var spans: [Span]
        var width: Double
        var limit = 0
        var truncation = Truncation.end
        var indent = 0.0
        var lineHeight: Double?
        var base: Face?
        var editing = false
        var natural = false
    }

    struct Content {
        var spans: [Span]
        var marks: [Mark]
        var tint: Ink?
        var lineHeight: Double?
        var base: Face?
    }

    var palette: Palette { didSet { generation += 1 } }
    private(set) var generation = 0
    let images: Images
    let shaper = HostTextShaper()
    let spoilers = Spoilers()
    var rects: (TextBlock, Mark, (Int) -> CGPoint) -> [CGRect] = { $0.rects($1.start, $1.end, origin: $2) }
    var edges: (TextBlock, [Int]) -> [Double]? = { block, bytes in
        guard block.lines == 1, !block.truncated, !block.hasRightToLeft else { return nil }
        let end = block.end(0)
        return bytes.map { $0 == end ? block.widths[0] : block.x(0, $0) }
    }
    private var blocks: [Key: TextBlock] = [:]
    private var frame = 0
    private var waiting: [ObjectIdentifier: (element: Element, images: Set<String>)] = [:]

    init(palette: Palette, images: Images) {
        self.palette = palette
        self.images = images
    }

    func sweep() {
        for (key, (element, names)) in waiting where !names.allSatisfy(images.loading) {
            element.invalidateLayout()
            waiting[key] = nil
        }
        frame += 1
        guard frame % 64 == 0 else { return }
        blocks = blocks.filter { $0.value.stamp + 128 > frame }
    }

    func block(_ key: Key) -> TextBlock {
        if let known = blocks[key] {
            known.stamp = frame
            return known
        }
        let made = TextBlock(key, shaper: shaper)
        made.stamp = frame
        blocks[key] = made
        return made
    }

    func keep(_ block: TextBlock) { block.stamp = frame }

    func line(_ text: String, _ face: Face, _ ink: Ink, width: Double = .infinity) -> TextBlock {
        block(Key(spans: [Span(text: text.isEmpty ? "\u{200b}" : text, face: face, ink: ink)], width: width, limit: 1))
    }

    func content(_ e: Element, drawing: Bool = false) -> Content {
        let s = e.style
        var spec = e.effectiveFont
        if !s.counter.isEmpty, spec.monospaced != true { spec.digits = true }
        let base = palette.ink(e.effectiveForeground, "text")
        var flags: UInt32 = 0
        if s.underline { flags |= 2 }
        if s.strikethrough { flags |= 4 }
        let face = palette.face(spec)
        let lineHeight = spec.lineHeight(pointSize: CGFloat(face.size)).map { Double($0) }
        let parsed = s.markdown.isEmpty && s.spans.isNull ? nil : e.textRuns
        let shown = drawing || parsed?.hasSpoiler == true ? spoilers.shown(e, parsed, drawing: drawing) : 0
        if let parsed, !parsed.isPlain, !parsed.string.isEmpty {
            var rich = content(parsed.rich, spec, base, flags, kern: Double(s.kerning), link: s.markdownLinkInk, shown: shown, for: e)
            rich.lineHeight = lineHeight
            rich.base = face
            return rich
        }
        let text = parsed?.string ?? s.rawText
        let span = Span(text: text.isEmpty ? "\u{200b}" : text, face: face, flags: flags, kern: Double(s.kerning))
        return Content(spans: [span], marks: [], tint: base, lineHeight: lineHeight)
    }

    func loomSpanTextSize(_ spans: Value, style s: Style, maxWidth: CGFloat, lineLimit: Int?) -> (size: CGSize, lines: Int)? {
        let rich = s.markdown.isEmpty ? LoomSpans.parse(spans) : LoomSpans.parse(spans, markdown: s.markdown, boldInk: s.markdownInk, linkWeight: s.markdownLink)
        guard !rich.string.isEmpty else { return (.zero, 0) }
        let spans = content(rich, s.font, Ink(0, 0, 0), 0, kern: Double(s.kerning), link: nil, shown: 1).spans
        let made = block(Key(spans: spans, width: maxWidth < .greatestFiniteMagnitude ? Double(maxWidth) : .infinity, limit: lineLimit ?? 0,
                             truncation: Truncation(s.truncation), base: palette.face(s.font)))
        return (made.size, made.lines)
    }

    func badge(_ value: Value) -> Placed? {
        let rich = LoomSpans.parse(value.asString == nil ? value : .list([.record(["text": value])]))
        guard !rich.string.isEmpty else { return nil }
        let content = content(rich, Style().font, palette.ink(nil, "text"), 0, kern: 0, link: nil, shown: 1)
        let block = block(Key(spans: content.spans, width: .infinity, limit: 1, base: palette.face(Style().font)))
        return Placed(content: content, block: block, align: .start, width: Double(block.size.width), origin: .zero)
    }

    private func content(_ rich: LoomRichText, _ spec: FontSpec, _ base: Ink, _ flags: UInt32, kern: Double, link: ColorRef?, shown: Double, for element: Element? = nil) -> Content {
        let source = Array(rich.string.utf16)
        var spans: [Span] = [], marks: [Mark] = []
        var offset = 0
        for run in rich.runs where run.location >= 0 && run.length >= 0 && run.location + run.length <= source.count {
            let piece = String(decoding: source[run.location..<(run.location + run.length)], as: UTF16.self)
            var font = spec
            if let style = run.style { font.style = style; font.size = nil; font.weight = nil }
            if let size = run.size { font.size = CGFloat(size) }
            if let weight = run.weight { font.weight = weight }
            if run.mono || run.code { font.monospaced = true }
            var face = palette.face(font)
            if run.rounded { face.family = Palette.rounded }
            var span = Span(text: piece, face: face, flags: flags, ink: base, kern: run.kern ?? kern)
            if run.italic { span.flags |= 1 }
            if run.underline { span.flags |= 2 }
            if run.strike { span.flags |= 4 }
            if let color = run.color { span.ink = palette.ink(color, "text") } else if run.link != nil { span.ink = palette.ink(link ?? .token("link"), "accent") }
            if let background = run.background { span.background = palette.ink(background, "surface") }
            var mark = Mark(start: offset, end: offset + piece.utf8.count, link: run.link, spoiler: run.spoiler, shown: run.spoiler ? shown * shown * (3 - 2 * shown) : 1)
            if let image = run.image ?? run.emoji {
                mark.image = image
                span.attachment = run.image.flatMap { size($0, for: element) }.map { Double($0.width) } ?? (face.size * 1.25).rounded(.up)
            }
            if run.spoiler {
                span.background = span.background.faded(mark.shown)
                span.ink = span.ink.faded(mark.shown)
            }
            if mark.link != nil || mark.image != nil || mark.spoiler { marks.append(mark) }
            offset += piece.utf8.count
            spans.append(span)
        }
        return Content(spans: spans, marks: marks)
    }

    func block(_ e: Element, content: Content, width: CGFloat) -> TextBlock {
        let s = e.style
        return block(Key(spans: content.spans, width: width.isFinite ? Double(width) : .infinity, limit: s.lineLimit, truncation: Truncation(s.truncation),
                         indent: Double(s.firstLineIndent), lineHeight: content.lineHeight, base: content.base, natural: s.naturalTextAlignment))
    }

    func marks(_ e: Element, at local: CGPoint, slop: CGFloat = 0) -> [Mark] {
        let content = content(e)
        guard !content.marks.isEmpty else { return [] }
        let s = e.style
        let width = e.frame.width - s.padding.horizontal, height = e.frame.height - s.padding.top - s.padding.bottom
        let block = block(e, content: content, width: width)
        let point = CGPoint(x: local.x - s.padding.leading, y: local.y - s.padding.top - max(0, ((height - block.size.height) / 2).rounded()))
        return content.marks.filter { mark in
            rects(block, mark) { CGPoint(x: block.lead($0, width: Double(width), align: s.textAlign), y: 0) }.contains { $0.insetBy(dx: 0, dy: -slop).contains(point) }
        }
    }

    func block(_ e: Element, width: CGFloat) -> TextBlock { block(e, content: content(e), width: width) }

    func links(_ e: Element) -> [(text: String, target: String, frame: CGRect)] {
        let content = content(e)
        guard content.marks.contains(where: { $0.link != nil }) else { return [] }
        let layout = placed(e, content: content)
        let bytes = Array(layout.text.utf8)
        return content.marks.compactMap { mark in
            guard let target = mark.link, mark.end <= bytes.count else { return nil }
            let frame = layout.rects(mark.start..<mark.end).reduce(CGRect.null) { $0.union($1) }
            guard !frame.isNull else { return nil }
            return (String(decoding: bytes[mark.start..<mark.end], as: UTF8.self), target, frame)
        }
    }

    func measureText(_ element: Element, maxWidth: CGFloat) -> CGSize {
        let made = block(element, width: maxWidth)
        element.textLayout = made
        return made.size
    }

    func textBrokeLines(_ element: Element) -> Bool? { (element.textLayout as? TextBlock).map { $0.truncated || $0.lines > 1 } }

    func firstBaseline(_ element: Element) -> CGFloat? { (element.textLayout as? TextBlock)?.baselines.first.map { CGFloat($0) } }

    func fieldBaseline(_ element: Element, height: CGFloat) -> CGFloat? {
        let sample = line("Hg", palette.face(element.effectiveFont), Ink(0, 0, 0))
        return (height - sample.size.height) / 2 + CGFloat(sample.baselines.first ?? 0)
    }

    private func size(_ image: String, for element: Element?) -> CGSize? {
        if let size = images.size(image) { return size }
        if let element, images.loading(image) { waiting[ObjectIdentifier(element), default: (element, [])].images.insert(image) }
        return nil
    }

    func imageSize(_ element: Element) -> CGSize {
        let s = element.style
        if s.width == nil, s.height == nil, !s.image.isEmpty, let box = size(s.image, for: element) {
            guard !s.checkmark.isEmpty, let mark = size(s.checkmark, for: element) else { return box }
            return CGSize(width: max(box.width, mark.width), height: max(box.height, mark.height))
        }
        let side = CGFloat(palette.face(element.effectiveFont).size)
        let w = s.width.flatMap { $0.isFinite ? $0 : nil }, h = s.height.flatMap { $0.isFinite ? $0 : nil }
        return CGSize(width: w ?? h ?? side + 4, height: h ?? w ?? side + 4)
    }

    func segmentWidths(_ options: [LoomSegmentOption], _ element: Element) -> [CGFloat] {
        let face = palette.face(element.effectiveFont)
        return options.map { line($0.title, face, Ink(0, 0, 0)).size.width + $0.iconsWidth + 32 }
    }

    func measureControl(_ element: Element, maxWidth: CGFloat) -> CGSize? {
        let s = element.style
        switch element.kind {
        case .segments:
            let titles = LoomSegmentOption.read(s.steps)
            if GlassSetting.active == .gpui, !s.disabled, !titles.isEmpty, let size = MetalGlassSegmentSize(name: s.glassSize) {
                let face = Face(family: Palette.system, size: MetalGlassSegmentedLayout.fontSize, weight: 400)
                let layout = MetalGlassSegmentedLayout(labels: titles.map(\.title), advances: titles.map { Double(line($0.title, face, Ink(0, 0, 0)).size.width) }, size: size)
                return maxWidth.isFinite ? CGSize(width: min(layout.controlSize.width, maxWidth), height: layout.controlSize.height) : layout.controlSize
            }
            let height: CGFloat = s.compact ? 30 : 40
            let needed = segmentWidths(titles, element).reduce(6, +)
            let standard = CGFloat(max(1, titles.count)) * 68 + 6
            guard needed > standard || s.fit || titles.contains(where: { !$0.icons.isEmpty }) else { return nil }
            return CGSize(width: maxWidth.isFinite ? min(needed, maxWidth) : needed, height: height)
        case .textField where s.lineLimit != 1 && s.lineLimit != 0:
            let field = Field.block(element, self, width: (maxWidth.isFinite ? maxWidth : 200) - Field.inset(element) - 8)
            let height = Double(min(field.lines, max(1, s.lineLimit))) * field.height
            return CGSize(width: maxWidth.isFinite ? maxWidth : 200, height: max(28, height + Field.margin * 2))
        case .chart, .chartLegend: return measureChart(element, width: maxWidth)
        default:
            return nil
        }
    }
}

extension LoomSegmentOption {
    var iconsWidth: CGFloat { icons.isEmpty ? 0 : CGFloat(icons.count) * 19 + 1 }
}
