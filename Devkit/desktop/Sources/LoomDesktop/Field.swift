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
        synced = KeyEntry.holds(element) ? "" : texts.text(element)
        editor = LoomFieldEditor(text: synced, multiline: Self.multiline(element), limit: Self.limit(element), sessionID: UInt64(session))
        editor.edit.allow = element.style.allow
    }

    static let kinds: Set<NodeKind> = [.textField, .searchField, .tokenField, .codeField, .keyEntry]
    static func takes(_ e: Element) -> Bool { kinds.contains(e.kind) }
    static func opens(_ e: Element) -> Bool { !e.style.disabled || KeyEntry.holds(e) }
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
        guard let element, !KeyEntry.holds(element) else { return false }
        edit.limit = Self.limit(element)
        edit.multiline = Self.multiline(element)
        edit.allow = element.style.allow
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
    var side = CaretSide.previous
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
        let empty = mirrored ? Double(block.size.width) : 0
        let x = lead(line) + (edit.text.isEmpty ? empty : block.x(line, byte, side(offset, line)))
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
        return FieldSpot(offset: offset, line: line, side: block.runs(line).side(at: self.byte(offset), near: x))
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
        let boundary = end ? block.end(line) : block.start(line)
        let position = secure ? edit.offset(character: boundary / 3) : edit.offset(byte: boundary)
        return FieldSpot(offset: position, line: line)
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

extension FieldLayout {
    private struct Stop {
        let line: Int
        let run: LineRun
        let forward: Bool

        var opening: Int { forward ? run.bytes.lowerBound : run.bytes.upperBound }
        var ending: Int { forward ? run.bytes.upperBound : run.bytes.lowerBound }
    }

    private var hasRightToLeft: Bool { cells.isEmpty && !edit.text.isEmpty && block.hasRightToLeft }

    func step(_ offset: Int, right: Bool) -> FieldSpot {
        guard hasRightToLeft else { return plain(right ? edit.after(offset) : edit.before(offset)) }
        let path = path(from: offset, right: right)
        var at = path.startIndex, byte = self.byte(offset)
        if byte == path[at].ending, at + 1 < path.endIndex {
            at += 1
            let opening = path[at].opening
            if path[at].line != path[at - 1].line, opening != byte { return spot(opening, path[at]) }
            byte = opening
        }
        let stop = path[at]
        guard byte != stop.ending else { return spot(byte, stop) }
        let from = self.offset(byte: byte), reached = self.byte(stop.forward ? edit.after(from) : edit.before(from))
        if reached == stop.ending, at + 1 < path.endIndex, path[at + 1].line > stop.line, path[at + 1].opening == reached {
            return spot(reached, path[at + 1])
        }
        return spot(reached, stop)
    }

    func word(_ offset: Int, right: Bool) -> FieldSpot {
        guard hasRightToLeft else { return plain(edit.word(from: offset, forward: right)) }
        let path = path(from: offset, right: right), text = edit.text
        var last = path[path.startIndex], byte = self.byte(offset), inside = false
        for (index, stop) in zip(path.indices, path) {
            if index > path.startIndex {
                if inside, stop.line != last.line, stop.opening != byte { break }
                byte = stop.opening
                last = stop
            }
            let start = text.utf8.index(text.startIndex, offsetBy: min(byte, stop.ending))
            let part = text[start..<text.utf8.index(start, offsetBy: abs(stop.ending - byte))]
            for character in stop.forward ? Array(part) : part.reversed() {
                let letter = character.isLetter || character.isNumber
                if inside, !letter { return spot(byte, stop) }
                inside = letter
                byte += stop.forward ? character.utf8.count : -character.utf8.count
            }
        }
        return spot(byte, last)
    }

    func edge(_ offset: Int, right: Bool) -> FieldSpot {
        guard hasRightToLeft else { return plain(edge(offset, end: right).offset) }
        let line = line(offset, byte(offset))
        return edge(offset, end: right != isReversed(line, block.start(line)..<block.end(line)))
    }

    func collapse(_ range: Range<Int>, right: Bool) -> FieldSpot {
        guard hasRightToLeft else { return plain(right ? range.upperBound : range.lowerBound) }
        let from = byte(range.lowerBound), to = byte(range.upperBound), first = line(at: from), last = line(at: to)
        let end = first == last ? right != isReversed(first, from..<to) : path(from: range.lowerBound, right: right).contains { $0.line == last }
        return end ? FieldSpot(offset: range.upperBound, line: last) : FieldSpot(offset: range.lowerBound, line: first, side: .next)
    }

    private func plain(_ offset: Int) -> FieldSpot { FieldSpot(offset: offset, line: line(at: byte(offset))) }

    private func spot(_ byte: Int, _ stop: Stop) -> FieldSpot {
        FieldSpot(offset: offset(byte: byte), line: stop.line, side: stop.forward == (byte == stop.opening) ? .next : .previous)
    }

    private func isReversed(_ line: Int, _ bytes: Range<Int>) -> Bool {
        block.x(line, bytes.lowerBound, .next) > block.x(line, bytes.upperBound, .previous)
    }

    private func readsRightToLeft(_ lines: ClosedRange<Int>) -> Bool {
        let text = edit.text, bytes = text.utf8
        let start = bytes.index(text.startIndex, offsetBy: block.start(lines.lowerBound))
        let end = bytes.index(text.startIndex, offsetBy: block.end(lines.upperBound))
        guard let letter = text[start..<end].firstIndex(where: \.isLetter) else { return false }
        let byte = bytes.distance(from: text.startIndex, to: letter)
        let line = lines.last { block.start($0) <= byte } ?? lines.lowerBound
        return block.runs(line).run(at: byte, .next)?.rightToLeft == true
    }

    private func path(from offset: Int, right: Bool) -> ArraySlice<Stop> {
        let paragraphs = (0..<block.lines).reduce(into: [ClosedRange<Int>]()) { found, line in
            if let last = found.last, block.start(line) == block.end(line - 1) {
                found[found.count - 1] = last.lowerBound...line
            } else {
                found.append(line...line)
            }
        }
        let down = right != readsRightToLeft(0...block.lines - 1)
        let lines: [Int] = (down ? paragraphs : paragraphs.reversed()).flatMap { right != readsRightToLeft($0) ? Array($0) : $0.reversed() }
        let path = lines.flatMap { line -> [Stop] in
            let runs = block.runs(line)
            return (right ? runs : runs.reversed()).map { Stop(line: line, run: $0, forward: right != $0.rightToLeft) }
        }
        let byte = self.byte(offset), line = self.line(offset, byte)
        let run = block.runs(line).run(at: byte, side(offset, line))
        return path[(path.firstIndex { $0.line == line && (run == nil || $0.run == run) } ?? 0)...]
    }
}
