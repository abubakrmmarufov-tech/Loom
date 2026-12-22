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
            if spot != nil, old.anchor != new.anchor || old.caret != new.caret || !old.text.utf16.elementsEqual(new.text.utf16) { spot = nil }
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
    static func query(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    static func clear(_ e: Element) -> CGRect {
        let size = e.frame.size
        guard e.style.stripWheel else { return CGRect(x: size.width - 30, y: size.height / 2 - 12, width: 24, height: 24) }
        let trailing = e.style.logicalPadding.trailing
        return CGRect(x: size.width - trailing, y: 0, width: trailing, height: size.height)
    }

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

    private func matchesSyncedText(_ text: String) -> Bool {
        if let element, FieldTexts.key(element) != nil {
            return text.utf16.elementsEqual(synced.utf16)
        }
        return text == synced
    }

    func sync(text: String) -> Bool {
        guard !matchesSyncedText(text) else { return false }
        synced = text
        let caret = LoomFieldCaret.location(after: text, replacing: edit.text, caret: edit.selection)
        let changed = editor.reset(text: synced).anyChange
        if changed { edit.place(caret) }
        return changed
    }

    func unsaved() -> String? {
        let text = element?.kind == .searchField ? Self.query(edit.text) : edit.text
        guard !matchesSyncedText(text) else { return nil }
        synced = text
        return synced
    }
}

struct FieldSpot {
    var offset: Int
    var line: Int
    var column: Double?
}

struct FieldLayout {
    let block: TextBlock
    let area: CGRect
    let left: Double
    let top: Double
    let align: Align
    let overflow: Double
    let clear: CGRect?
    private let spot: FieldSpot?
    private let edit: LoomTextEdit
    private let secure: Bool
    private let wraps: Bool
    private let mirrored: Bool
    private(set) var cells: [CGRect] = []

    init(_ e: Element, _ type: Typesetter, field: Field?, texts: FieldTexts) {
        let inset = Field.inset(e), multiline = Field.multiline(e), width = e.frame.width
        let search = e.kind == .searchField, flips = search && e.rightToLeft
        func placed(_ rect: CGRect) -> CGRect { flips ? CGRect(x: width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height) : rect }
        edit = field?.edit ?? LoomTextEdit(texts.text(e))
        let button = search && (field != nil || !edit.text.isEmpty) ? Field.clear(e) : nil
        let end = button?.minX ?? width - (Field.bare(e) ? 2 : 8)
        clear = button.map(placed)
        area = placed(CGRect(x: inset, y: 0, width: max(0, end - inset), height: e.frame.height))
        mirrored = flips
        block = Field.block(e, type, width: area.width, text: edit.text)
        overflow = multiline ? max(0, Double(block.size.height - area.height) + Field.margin * 2) : 0
        top = multiline ? Field.margin - min(overflow, field?.scroll ?? 0) : Double(area.height - block.size.height) / 2
        spot = field?.spot
        left = Double(area.minX) + (flips ? max(0, Double(area.width - block.size.width) - 1) : 0) - (field?.shift ?? 0)
        align = multiline ? e.style.textAlign : .start
        secure = e.style.secure
        wraps = multiline
        guard e.kind == .codeField else { return }
        let count = max(1, e.style.columns), side: CGFloat = 40, gap: CGFloat = 8
        let x = ((e.frame.width - CGFloat(count) * (side + gap) - 12) / 2).rounded() + 10, y = ((e.frame.height - side) / 2).rounded()
        cells = (0..<count).map { CGRect(x: x + CGFloat($0) * (side + gap), y: y, width: side, height: side) }
    }

    private func byte(_ offset: Int) -> Int { secure ? edit.characters(before: offset) * 3 : edit.bytes(before: offset) }

    private func lead(_ line: Int) -> Double { left + block.lead(line, width: Double(area.width), align: align) }

    private func line(_ offset: Int, _ byte: Int) -> Int {
        if let spot, spot.offset == offset, spot.line < block.lines, block.start(spot.line) <= byte, byte <= block.end(spot.line) { return spot.line }
        return (0..<block.lines).last { block.start($0) <= byte } ?? 0
    }

    func caret(_ offset: Int) -> CGRect {
        if !cells.isEmpty { return cells[max(0, min(cells.count - 1, offset))] }
        let byte = edit.text.isEmpty ? 0 : byte(offset)
        let line = line(offset, byte)
        let baseline = block.baselines.indices.contains(line) ? block.baselines[line] : 0
        let x = lead(line) + (mirrored && edit.text.isEmpty ? Double(block.size.width) : block.x(line, byte))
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
        let byte = block.byte(line, x - lead(line))
        return FieldSpot(offset: secure ? edit.offset(character: byte / 3) : edit.character(at: edit.offset(byte: byte)), line: line)
    }

    func character(under p: CGPoint) -> Int {
        let found = spot(p), offset = found.offset, line = found.line
        guard offset > 0 else { return 0 }
        let before = edit.before(offset), start = byte(before), end = byte(offset)
        guard start >= block.start(line) else { return offset }
        if line + 1 < block.lines, end >= block.start(line + 1) { return before }
        let from = block.x(line, start), to = block.x(line, end), x = Double(p.x) - lead(line)
        return x >= min(from, to) && x < max(from, to) ? before : offset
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

    var page: Int { max(1, Int((Double(area.height) - Field.margin * 2) / max(1, block.height)) - 1) }
}
