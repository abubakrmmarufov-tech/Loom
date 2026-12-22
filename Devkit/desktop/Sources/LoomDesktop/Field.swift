import Foundation
import LoomCore

final class FieldTexts {
    private var kept: [String: String] = [:]

    static func key(_ e: Element) -> String? {
        let s = e.style
        if !s.secretField.isEmpty { return s.secretField }
        return s.binding == nil && s.onChange == nil && !s.id.isEmpty ? s.id : nil
    }

    subscript(key: String) -> String {
        get { kept[key] ?? "" }
        set { kept[key] = newValue }
    }

    func text(_ e: Element) -> String { Self.key(e).flatMap { kept[$0] } ?? e.style.text }
}

final class Field {
    weak var element: Element?
    private let texts: FieldTexts
    var editor: LoomFieldEditor {
        didSet {
            let old = oldValue.edit, new = editor.edit
            if old.anchor != new.anchor || old.caret != new.caret || old.text != new.text { spot = nil }
        }
    }
    private(set) var spot: FieldSpot?
    private var synced: String
    var shift = 0.0
    var scroll = 0.0
    var since: Double

    init(_ element: Element, texts: FieldTexts = FieldTexts(), session: UInt32, since: Double) {
        self.element = element
        self.texts = texts
        self.since = since
        synced = texts.text(element)
        editor = LoomFieldEditor(text: synced, multiline: Self.multiline(element), limit: Self.limit(element), sessionID: UInt64(session))
    }

    static let kinds: Set<NodeKind> = [.textField, .searchField, .tokenField, .codeField]
    static func takes(_ e: Element) -> Bool { kinds.contains(e.kind) }
    static func secret(_ e: Element) -> Bool { e.style.secure || !e.style.secretField.isEmpty }
    static func limit(_ e: Element) -> Int { e.kind == .codeField ? max(1, e.style.columns) : max(0, e.style.limit) }
    static func multiline(_ e: Element) -> Bool { e.kind == .textField && e.style.lineLimit > 1 }
    static let margin = 5.0
    static func bare(_ e: Element) -> Bool { e.kind == .textField && [nil, .token("clear"), .rgba(0)].contains(e.style.background) }
    static func inset(_ e: Element) -> CGFloat { e.kind == .searchField ? 30 : max(bare(e) ? 2 : 8, e.style.padding.leading) }

    static func block(_ e: Element, _ type: Typesetter, width: CGFloat, text: String? = nil) -> TextBlock {
        let s = e.style
        var shown = text ?? s.text
        if s.secure { shown = String(repeating: "•", count: shown.count) }
        let ink = shown.isEmpty ? type.palette.ink(s.tint, "secondary") : type.palette.ink(e.effectiveForeground, "text")
        let label = shown.isEmpty ? s.placeholder : shown
        return type.block(Typesetter.Key(spans: [Span(text: label.isEmpty ? "\u{200b}" : label, face: type.palette.face(e.effectiveFont), ink: ink)],
                                         width: multiline(e) ? Double(max(1, width)) : .infinity, limit: !multiline(e) ? 1 : shown.isEmpty ? s.lineLimit : 0, truncation: multiline(e) ? 0 : 3))
    }

    var edit: LoomTextEdit {
        get { editor.edit }
        set { editor.edit = newValue }
    }

    func place(_ spot: FieldSpot, extending: Bool = false) {
        edit.place(spot.offset, extending: extending)
        self.spot = edit.caret == spot.offset ? spot : nil
    }

    var session: UInt32 { UInt32(truncatingIfNeeded: editor.sessionID) }

    func sync() -> Bool {
        guard let element else { return false }
        edit.limit = Self.limit(element)
        edit.multiline = Self.multiline(element)
        guard element.style.binding != nil || FieldTexts.key(element) != nil else { return false }
        return sync(text: texts.text(element))
    }

    func sync(text: String) -> Bool {
        guard text != synced else { return false }
        synced = text
        return editor.reset(text: synced).anyChange
    }

    func unsaved() -> String? {
        guard edit.text != synced else { return nil }
        synced = edit.text
        return synced
    }
}

struct FieldSpot {
    var offset: Int
    var line: Int
    var column: Double?
    var side = CaretSide.previous
}

struct FieldLayout {
    let block: TextBlock
    let area: CGRect
    let left: Double
    let top: Double
    let align: Align
    let overflow: Double
    private let spot: FieldSpot?
    private let edit: LoomTextEdit
    private let secure: Bool
    private let wraps: Bool
    private(set) var cells: [CGRect] = []

    init(_ e: Element, _ type: Typesetter, field: Field?, texts: FieldTexts) {
        let inset = Field.inset(e), multiline = Field.multiline(e)
        area = CGRect(x: inset, y: 0, width: max(0, e.frame.width - inset - (Field.bare(e) ? 2 : 8)), height: e.frame.height)
        edit = field?.edit ?? LoomTextEdit(texts.text(e))
        block = Field.block(e, type, width: area.width, text: edit.text)
        overflow = multiline ? max(0, Double(block.size.height - area.height) + Field.margin * 2) : 0
        top = multiline ? Field.margin - min(overflow, field?.scroll ?? 0) : Double(area.height - block.size.height) / 2
        spot = field?.spot
        left = Double(inset) - (field?.shift ?? 0)
        align = multiline ? e.style.textAlign : .start
        secure = e.style.secure
        wraps = multiline
        guard e.kind == .codeField else { return }
        let count = max(1, e.style.columns), side: CGFloat = 40, gap: CGFloat = 8
        let x = ((e.frame.width - CGFloat(count) * (side + gap) - 12) / 2).rounded() + 10, y = ((e.frame.height - side) / 2).rounded()
        cells = (0..<count).map { CGRect(x: x + CGFloat($0) * (side + gap), y: y, width: side, height: side) }
    }

    private func byte(_ offset: Int) -> Int { secure ? edit.characters(before: offset) * 3 : edit.bytes(before: offset) }

    private func offset(byte: Int) -> Int { secure ? edit.offset(character: byte / 3) : edit.character(at: edit.offset(byte: byte)) }

    private func lead(_ line: Int) -> Double { left + block.lead(line, width: Double(area.width), align: align) }

    private func line(_ offset: Int, _ byte: Int) -> Int {
        if let spot, spot.offset == offset, spot.line < block.lines, block.start(spot.line) <= byte, byte <= block.end(spot.line) { return spot.line }
        return line(at: byte)
    }

    private func line(at byte: Int) -> Int { (0..<block.lines).last { block.start($0) <= byte } ?? 0 }

    private func side(_ offset: Int, _ line: Int) -> CaretSide { spot.flatMap { $0.offset == offset && $0.line == line ? $0.side : nil } ?? .previous }

    func caret(_ offset: Int) -> CGRect {
        if !cells.isEmpty { return cells[max(0, min(cells.count - 1, offset))] }
        let byte = edit.text.isEmpty ? 0 : byte(offset)
        let line = line(offset, byte)
        let baseline = block.baselines.indices.contains(line) ? block.baselines[line] : 0
        let x = lead(line) + (edit.text.isEmpty ? 0 : block.x(line, byte, side(offset, line)))
        return CGRect(x: !wraps ? x : min(x, max(left, Double(area.maxX) - 1)), y: top + baseline - block.ascent, width: 1, height: block.ascent + block.descent)
    }

    func rects(_ range: Range<Int>) -> [CGRect] {
        guard cells.isEmpty, !range.isEmpty, !edit.text.isEmpty else { return [] }
        return block.rects(byte(range.lowerBound), byte(range.upperBound)) { CGPoint(x: lead($0), y: top) }
    }

    func spot(_ p: CGPoint) -> FieldSpot {
        guard cells.isEmpty else { return FieldSpot(offset: edit.length, line: 0) }
        return spot(max(0, min(block.lines - 1, Int((Double(p.y) - top) / max(1, block.height)))), x: Double(p.x))
    }

    private func spot(_ line: Int, x: Double) -> FieldSpot {
        guard !edit.text.isEmpty else { return FieldSpot(offset: 0, line: 0) }
        let x = x - lead(line), byte = block.byte(line, x)
        let offset = offset(byte: byte)
        return FieldSpot(offset: offset, line: line, side: block.side(line, self.byte(offset), near: x))
    }

    func character(under p: CGPoint) -> Int {
        let found = spot(p), offset = found.offset, line = found.line
        guard offset > 0 else { return 0 }
        let before = edit.before(offset), start = byte(before), end = byte(offset)
        guard start >= block.start(line) else { return offset }
        if line + 1 < block.lines, end >= block.start(line + 1) { return before }
        return block.precedes(line, end, Double(p.x) - lead(line)) ? before : offset
    }

    func edge(_ offset: Int, end: Bool) -> FieldSpot {
        guard block.lines > 1 else { return FieldSpot(offset: end ? edit.length : 0, line: 0) }
        let line = line(offset, byte(offset))
        return FieldSpot(offset: edit.offset(byte: end ? block.end(line) : block.start(line)), line: line)
    }

    func step(_ offset: Int, lines: Int) -> FieldSpot {
        let last = max(0, block.lines - 1), line = edit.text.isEmpty ? 0 : line(offset, byte(offset))
        let target = max(0, min(last, line + lines))
        guard target != line else { return FieldSpot(offset: lines < 0 ? 0 : edit.length, line: line) }
        let column = spot.flatMap { $0.offset == offset ? $0.column : nil } ?? Double(caret(offset).minX)
        var found = spot(target, x: column)
        found.column = column
        return found
    }

    func step(_ offset: Int, right: Bool) -> FieldSpot {
        guard cells.isEmpty, block.lines > 0, !edit.text.isEmpty else { return step(offset, forward: right, line: 0) }
        let line = line(offset, byte(offset)), from = FieldSpot(offset: offset, line: line, side: side(offset, line))
        guard let reached = beside(from, right: right) else {
            let next = entry(line + (right != readsRightToLeft(line) ? 1 : -1), right: right) ?? from
            return next.offset == offset ? beside(next, right: right) ?? next : next
        }
        guard beside(reached, right: right) == nil, right != readsRightToLeft(line),
              let next = entry(line + 1, right: right), next.offset == reached.offset else { return reached }
        return next
    }

    private func step(_ offset: Int, forward: Bool, line: Int) -> FieldSpot {
        FieldSpot(offset: forward ? edit.after(offset) : edit.before(offset), line: line, side: forward ? .previous : .next)
    }

    private func beside(_ spot: FieldSpot, right: Bool) -> FieldSpot? {
        let runs = block.runs(spot.line), byte = byte(spot.offset)
        guard let at = runs.index(at: byte, spot.side) else { return nil }
        let forward = right != runs[at].rightToLeft
        if byte != (forward ? runs[at].bytes.upperBound : runs[at].bytes.lowerBound) { return step(spot.offset, forward: forward, line: spot.line) }
        let next = at + (right ? 1 : -1)
        guard runs.indices.contains(next) else { return nil }
        let onward = right != runs[next].rightToLeft
        return step(offset(byte: onward ? runs[next].bytes.lowerBound : runs[next].bytes.upperBound), forward: onward, line: spot.line)
    }

    private func entry(_ line: Int, right: Bool) -> FieldSpot? {
        guard (0..<block.lines).contains(line) else { return nil }
        let runs = block.runs(line)
        guard let run = right ? runs.first : runs.last else { return nil }
        let opening = right != run.rightToLeft
        return FieldSpot(offset: offset(byte: opening ? run.bytes.lowerBound : run.bytes.upperBound), line: line, side: opening ? .next : .previous)
    }

    private func readsRightToLeft(_ line: Int) -> Bool {
        var first = line
        while first > 0, block.start(first) == block.end(first - 1) { first -= 1 }
        let text = edit.text, start = text.utf8.index(text.startIndex, offsetBy: block.start(first), limitedBy: text.endIndex) ?? text.endIndex
        guard let letter = text[start...].firstIndex(where: \.isLetter) ?? text.firstIndex(where: \.isLetter) else { return false }
        let byte = text.utf8.distance(from: text.startIndex, to: letter), runs = block.runs(self.line(at: byte))
        return runs.index(at: byte, .next).map { runs[$0].rightToLeft } ?? false
    }

    func collapse(_ range: Range<Int>, right: Bool) -> FieldSpot {
        let from = byte(range.lowerBound), to = byte(range.upperBound), first = line(at: from), last = line(at: to)
        let reversed = first == last ? block.x(first, from, .next) > block.x(last, to, .previous) : readsRightToLeft(first)
        return right != reversed ? FieldSpot(offset: range.upperBound, line: last) : FieldSpot(offset: range.lowerBound, line: first, side: .next)
    }

    var page: Int { max(1, Int((Double(area.height) - Field.margin * 2) / max(1, block.height)) - 1) }
}
