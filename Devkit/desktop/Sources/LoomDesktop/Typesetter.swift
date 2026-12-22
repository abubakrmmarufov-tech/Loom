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

struct Mark {
    let start: Int
    let end: Int
    var link: String?
    var image: String?
    var spoiler = false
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
    var stamp = 0

    fileprivate init(_ key: Typesetter.Key) {
        loom_text_begin()
        for span in key.spans {
            if let width = span.attachment {
                loom_text_attachment(span.text, Float(span.face.size), Float(width))
            } else {
                loom_text_span(span.text, span.face.family, Float(span.face.size), Float(span.face.weight), span.flags | (span.face.tabular ? 8 : 0),
                               span.ink.packed, span.background.packed, Float(span.kern))
            }
        }
        id = loom_text_end(Float(key.width), UInt32(max(0, key.limit)), key.truncation, Float(key.indent))
        ascent = Double(loom_text_ascent(id))
        descent = Double(loom_text_descent(id))
        lines = Int(loom_text_lines(id))
        truncated = loom_text_truncated(id)
        let id = id, ascent = ascent, descent = descent
        widths = (0..<lines).map { Double(loom_text_line_width(id, UInt32($0))) }
        let widest = (widths.max() ?? 0).rounded(.up)
        if let line = key.lineHeight {
            height = line
            let first: Double = (line - ascent - descent) / 2 + ascent
            baselines = (0..<lines).map { (index: Int) -> Double in
                let y: Double = Double(index) * line + first
                return (y * 2).rounded() / 2
            }
            size = CGSize(width: widest, height: Double(lines) * line)
        } else {
            let line = (ascent + descent).rounded(.down), spacing = (line * 0.12).rounded(.down)
            height = line + spacing
            baselines = (0..<lines).map { k in
                let before = k == 0 ? 0 : Double(k) * line + Double(k - 1) * spacing
                return (before + line - spacing * 2).rounded(.down) + (k > 0 ? spacing : 0)
            }
            size = CGSize(width: widest, height: Double(lines) * (line + spacing))
        }
    }

    deinit { loom_text_free(id) }

    func x(_ line: Int, _ byte: Int) -> Double { Double(loom_text_x(id, UInt32(line), UInt32(byte))) }
    func byte(_ line: Int, _ x: Double) -> Int { Int(loom_text_byte(id, UInt32(line), Float(x))) }
    func start(_ line: Int) -> Int { Int(loom_text_line_start(id, UInt32(line))) }
    func end(_ line: Int) -> Int { Int(loom_text_line_end(id, UInt32(line))) }

    func lead(_ line: Int, width: Double, align: Align) -> Double {
        guard widths.indices.contains(line) else { return 0 }
        switch align {
        case .center: return max(0, ((width - widths[line]) / 2).rounded())
        case .end: return max(0, width - widths[line])
        default: return 0
        }
    }

    func rects(_ from: Int, _ to: Int, origin: (Int) -> CGPoint = { _ in .zero }) -> [CGRect] {
        (0..<lines).compactMap { line in
            let a = max(from, start(line)), b = min(to, end(line))
            guard a < b else { return nil }
            let left = x(line, a), right = b == end(line) ? widths[line] : x(line, b)
            let at = origin(line)
            return CGRect(x: Double(at.x) + min(left, right), y: Double(at.y) + baselines[line] - ascent, width: abs(right - left), height: ascent + descent)
        }
    }
}

final class Typesetter: TextMeasurer, LoomSpanTextLayout {
    struct Key: Hashable {
        var spans: [Span]
        var width: Double
        var limit = 0
        var truncation: UInt32 = 0
        var indent = 0.0
        var lineHeight: Double?
    }

    struct Content {
        var spans: [Span]
        var marks: [Mark]
        var tint: Ink?
        var lineHeight: Double?
    }

    var palette: Palette
    let images: Images
    private var blocks: [Key: TextBlock] = [:]
    private var frame = 0

    init(palette: Palette, images: Images) {
        self.palette = palette
        self.images = images
    }

    func sweep() {
        frame += 1
        guard frame % 64 == 0 else { return }
        blocks = blocks.filter { $0.value.stamp + 128 > frame }
    }

    func block(_ key: Key) -> TextBlock {
        if let known = blocks[key] {
            known.stamp = frame
            return known
        }
        let made = TextBlock(key)
        made.stamp = frame
        blocks[key] = made
        return made
    }

    func line(_ text: String, _ face: Face, _ ink: Ink, width: Double = .infinity) -> TextBlock {
        block(Key(spans: [Span(text: text.isEmpty ? "\u{200b}" : text, face: face, ink: ink)], width: width, limit: 1))
    }

    func content(_ e: Element) -> Content {
        let s = e.style
        let spec = e.effectiveFont
        let base = palette.ink(e.effectiveForeground, "text")
        var flags: UInt32 = 0
        if s.underline { flags |= 2 }
        if s.strikethrough { flags |= 4 }
        let face = palette.face(spec)
        let lineHeight = spec.lineHeight(pointSize: CGFloat(face.size)).map { Double($0) }
        let parsed = s.markdown.isEmpty && s.spans.isNull ? nil : e.textRuns
        if let parsed, !parsed.isPlain, !parsed.string.isEmpty {
            var rich = content(parsed.rich, spec, base, flags, kern: Double(s.kerning), link: s.markdownLinkInk)
            rich.lineHeight = lineHeight
            return rich
        }
        var text = parsed?.string ?? s.rawText
        if text.isEmpty, !s.counter.isEmpty { text = s.counter + (s.counterCount ?? "") }
        let span = Span(text: text.isEmpty ? "\u{200b}" : text, face: face, flags: flags, kern: Double(s.kerning))
        return Content(spans: [span], marks: [], tint: base, lineHeight: lineHeight)
    }

    func loomSpanTextSize(_ spans: Value, style s: Style, maxWidth: CGFloat, lineLimit: Int?) -> (size: CGSize, lines: Int)? {
        let rich = s.markdown.isEmpty ? LoomSpans.parse(spans) : LoomSpans.parse(spans, markdown: s.markdown, boldInk: s.markdownInk, linkWeight: s.markdownLink)
        guard !rich.string.isEmpty else { return (.zero, 0) }
        let spans = content(rich, s.font, Ink(0, 0, 0), 0, kern: Double(s.kerning), link: nil).spans
        let made = block(Key(spans: spans, width: maxWidth < .greatestFiniteMagnitude ? Double(maxWidth) : .infinity, limit: lineLimit ?? 0,
                             truncation: UInt32(min(3, s.truncation)), indent: 0, lineHeight: nil))
        return (made.size, made.lines)
    }

    private func content(_ rich: LoomRichText, _ spec: FontSpec, _ base: Ink, _ flags: UInt32, kern: Double, link: ColorRef?) -> Content {
        let source = rich.string as NSString
        var spans: [Span] = [], marks: [Mark] = []
        var offset = 0
        for run in rich.runs where run.location >= 0 && run.location + run.length <= source.length {
            let piece = source.substring(with: NSRange(location: run.location, length: run.length))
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
            if let color = run.color { span.ink = palette.ink(color, "text") } else if run.link != nil { span.ink = palette.ink(link, "accent") }
            if let background = run.background { span.background = palette.ink(background, "surface") }
            var mark = Mark(start: offset, end: offset + piece.utf8.count, link: run.link, spoiler: run.spoiler)
            if let image = run.image ?? run.emoji {
                mark.image = image
                span.attachment = run.image.flatMap { images.size($0) }.map { Double($0.width) } ?? (face.size * 1.25).rounded(.up)
            }
            if run.spoiler { span.background = span.ink.faded(0.25); span.ink = .clear }
            if mark.link != nil || mark.image != nil || mark.spoiler { marks.append(mark) }
            offset += piece.utf8.count
            spans.append(span)
        }
        return Content(spans: spans, marks: marks)
    }

    func block(_ e: Element, content: Content, width: CGFloat) -> TextBlock {
        let s = e.style
        let truncation = UInt32(min(3, s.truncation))
        return block(Key(spans: content.spans, width: width.isFinite ? Double(width) : .infinity, limit: s.lineLimit, truncation: truncation,
                         indent: Double(s.firstLineIndent), lineHeight: content.lineHeight))
    }

    func block(_ e: Element, width: CGFloat) -> TextBlock { block(e, content: content(e), width: width) }

    func links(_ e: Element) -> [(text: String, target: String, frame: CGRect)] {
        let content = content(e)
        guard content.marks.contains(where: { $0.link != nil }) else { return [] }
        let padding = e.style.padding, bytes = Array(content.spans.map(\.text).joined().utf8)
        let block = block(e, content: content, width: e.frame.width - padding.horizontal)
        let top = padding.top + max(0, ((e.frame.height - padding.top - padding.bottom - block.size.height) / 2).rounded())
        return content.marks.compactMap { mark in
            guard let target = mark.link, mark.end <= bytes.count, let first = block.rects(mark.start, mark.end).first else { return nil }
            let frame = block.rects(mark.start, mark.end).reduce(first) { $0.union($1) }.offsetBy(dx: padding.leading, dy: top)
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

    func imageSize(_ element: Element) -> CGSize {
        let s = element.style
        if s.width == nil, s.height == nil, !s.image.isEmpty, let size = images.size(s.image) { return size }
        let side = CGFloat(palette.face(element.effectiveFont).size)
        let w = s.width.flatMap { $0.isFinite ? $0 : nil }, h = s.height.flatMap { $0.isFinite ? $0 : nil }
        return CGSize(width: w ?? h ?? side + 4, height: h ?? w ?? side + 4)
    }

    func measureControl(_ element: Element, maxWidth: CGFloat) -> CGSize? {
        let s = element.style
        switch element.kind {
        case .segments:
            let titles = SegmentOption.read(s.steps)
            let height: CGFloat = s.compact ? 30 : 40
            let face = palette.face(element.effectiveFont)
            let needed = titles.reduce(6.0) { $0 + Double(line($1.title, face, Ink(0, 0, 0)).size.width) + 32 }
            let standard = Double(max(1, titles.count)) * 68 + 6
            guard needed > standard || s.fit else { return nil }
            return CGSize(width: maxWidth.isFinite ? min(CGFloat(needed), maxWidth) : CGFloat(needed), height: height)
        case .textField where s.lineLimit != 1 && s.lineLimit != 0:
            let field = Field.block(element, self, width: (maxWidth.isFinite ? maxWidth : 200) - Field.inset(element) - 8)
            let height = Double(min(field.lines, max(1, s.lineLimit))) * field.height
            return CGSize(width: maxWidth.isFinite ? maxWidth : 200, height: max(28, height + Field.margin * 2))
        default:
            return nil
        }
    }
}

struct SegmentOption {
    let id: String
    let title: String
    let icon: String

    static func read(_ value: Value) -> [SegmentOption] {
        (value.asList ?? []).enumerated().map { index, option in
            guard let fields = option.fields else { return SegmentOption(id: String(index), title: option.text, icon: "") }
            return SegmentOption(id: fields["id"]?.text ?? String(index), title: fields["title"]?.text ?? "", icon: fields["icon"]?.text ?? "")
        }
    }
}
