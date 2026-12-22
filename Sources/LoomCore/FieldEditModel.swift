import Foundation

public enum LoomUTF16Boundary: Equatable, Hashable, Sendable {
    case down
    case up
    case nearest
}

public struct LoomUTF16Range: Equatable, Hashable, Sendable {
    public var start: Int
    public var end: Int

    public init(start: Int, end: Int) {
        let a = max(0, start)
        let b = max(0, end)
        self.start = min(a, b)
        self.end = max(a, b)
    }

    public var location: Int { start }
    public var length: Int { end - start }
    public var isEmpty: Bool { start == end }
}

public struct LoomFieldSurrounding: Equatable, Hashable, Sendable {
    public let text: String
    public let selectionStart: Int
    public let selectionEnd: Int
    public let offset: Int

    public init(text: String, selectionStart: Int, selectionEnd: Int, offset: Int) {
        self.text = text
        self.selectionStart = selectionStart
        self.selectionEnd = selectionEnd
        self.offset = offset
    }
}

public struct LoomFieldEditResult: Equatable, Hashable, Sendable {
    public var textChanged: Bool
    public var selectionChanged: Bool
    public var markedChanged: Bool
    public var committed: Bool
    public var rejected: Bool

    public init(
        textChanged: Bool = false,
        selectionChanged: Bool = false,
        markedChanged: Bool = false,
        committed: Bool = false,
        rejected: Bool = false
    ) {
        self.textChanged = textChanged
        self.selectionChanged = selectionChanged
        self.markedChanged = markedChanged
        self.committed = committed
        self.rejected = rejected
    }

    public var anyChange: Bool { textChanged || selectionChanged || markedChanged || committed }
}

public struct LoomFieldEditor: Equatable, Sendable {
    public var edit: LoomTextEdit
    public private(set) var sessionID: UInt64
    public private(set) var commitCount = 0
    public private(set) var batchDepth = 0
    private var batchCommitted = false

    public init(text: String = "", multiline: Bool = false, limit: Int = 0, sessionID: UInt64 = 0) {
        edit = LoomTextEdit(text, limit: max(0, limit), multiline: multiline)
        self.sessionID = sessionID
    }

    public var text: String { edit.text }
    public var limit: Int { edit.limit }
    public var anchor: Int { edit.characters(before: edit.anchor) }
    public var caret: Int { edit.characters(before: edit.caret) }
    public var selection: Range<Int> { characters(edit.selection) }
    public var marked: Range<Int>? { edit.marked.map(characters) }
    public var selectedText: String { edit.selected }
    public var markedText: String? { edit.marked.map { edit[$0] } }
    public var utf16Count: Int { edit.length }
    public var utf16Selection: LoomUTF16Range { Self.units(edit.selection) }
    public var utf16Marked: LoomUTF16Range? { edit.marked.map(Self.units) }

    private static func units(_ range: Range<Int>) -> LoomUTF16Range { LoomUTF16Range(start: range.lowerBound, end: range.upperBound) }

    private func characters(_ range: Range<Int>) -> Range<Int> { edit.characters(before: range.lowerBound)..<edit.characters(before: range.upperBound) }

    public func utf16Offset(forCharacter index: Int) -> Int { edit.offset(character: index) }

    public func characterIndex(forUTF16 offset: Int, rounding: LoomUTF16Boundary = .down) -> Int {
        let offset = max(0, min(edit.length, offset)), index = edit.characters(before: offset)
        let past = offset - edit.offset(character: index)
        guard past > 0 else { return index }
        switch rounding {
        case .down: return index
        case .up: return index + 1
        case .nearest: return past <= edit.offset(character: index + 1) - offset ? index : index + 1
        }
    }

    private func unit(_ offset: Int, _ rounding: LoomUTF16Boundary) -> Int { edit.offset(character: characterIndex(forUTF16: offset, rounding: rounding)) }

    private func span(_ start: Int, _ end: Int) -> Range<Int> {
        let low = unit(min(start, end), .down)
        return low..<(start == end ? low : max(low, unit(max(start, end), .up)))
    }

    public mutating func beginSession(_ id: UInt64) {
        edit.unmark()
        edit.endUndoGroup()
        sessionID = id
        batchDepth = 0
        batchCommitted = false
    }

    @discardableResult
    public mutating func endSession() -> LoomFieldEditResult {
        let ended = LoomFieldEditResult(markedChanged: edit.marked != nil, committed: edit.marked != nil || batchCommitted)
        beginSession(0)
        if ended.committed { commitCount += 1 }
        return ended
    }

    @discardableResult
    public mutating func reset(text: String) -> LoomFieldEditResult { apply(commits: false) { $0.edit.reset(text) } }

    @discardableResult
    public mutating func beginBatchEdit(session: UInt64? = nil) -> Bool {
        guard accept(session) else { return false }
        if batchDepth == 0 { edit.beginUndoGroup() }
        batchDepth += 1
        return true
    }

    @discardableResult
    public mutating func endBatchEdit(session: UInt64? = nil) -> LoomFieldEditResult {
        guard accept(session) else { return LoomFieldEditResult(rejected: true) }
        guard batchDepth > 0 else { return LoomFieldEditResult() }
        batchDepth -= 1
        guard batchDepth == 0 else { return LoomFieldEditResult() }
        edit.endUndoGroup()
        guard batchCommitted else { return LoomFieldEditResult() }
        batchCommitted = false
        return LoomFieldEditResult(committed: recordCommit())
    }

    @discardableResult
    public mutating func setSelection(utf16Start: Int, utf16End: Int, session: UInt64? = nil) -> LoomFieldEditResult {
        apply(session, commits: false) { $0.edit.select($0.span(utf16Start, utf16End), reversed: utf16End < utf16Start) }
    }

    @discardableResult
    public mutating func setComposingRegion(utf16Start: Int, utf16End: Int, session: UInt64? = nil) -> LoomFieldEditResult {
        apply(session, commits: false) { $0.edit.compose($0.span(utf16Start, utf16End)) }
    }

    @discardableResult
    public mutating func setComposingText(_ raw: String, newCursorPosition: Int, session: UInt64? = nil) -> LoomFieldEditResult {
        applyInput(raw, session: session, commits: false) { editor, insert in
            editor.insert(insert, over: editor.edit.marked ?? editor.edit.selection, cursor: newCursorPosition, fitting: false) { edit, made, _ in
                if edit.marked == nil, made.isEmpty { edit.replace(with: "") } else { edit.mark(with: made) }
            }
        }
    }

    @discardableResult
    public mutating func commitText(_ raw: String, newCursorPosition: Int, session: UInt64? = nil) -> LoomFieldEditResult {
        applyInput(raw, session: session, commits: true) { editor, insert in
            editor.insert(insert, over: editor.edit.marked ?? editor.edit.selection, cursor: newCursorPosition) { edit, made, _ in edit.replace(with: made) }
        }
    }

    @discardableResult
    public mutating func finishComposingText(session: UInt64? = nil) -> LoomFieldEditResult {
        apply(session, commits: edit.marked != nil) { $0.edit.unmark() }
    }

    @discardableResult
    public mutating func replaceText(utf16Start: Int, utf16End: Int, text raw: String, newCursorPosition: Int, session: UInt64? = nil) -> LoomFieldEditResult {
        applyInput(raw, session: session, commits: true) { editor, insert in
            editor.edit.unmark()
            editor.insert(insert, over: editor.span(utf16Start, utf16End), cursor: newCursorPosition) { edit, made, range in edit.replace(range, with: made) }
        }
    }

    @discardableResult
    public mutating func deleteSurroundingText(beforeUTF16: Int, afterUTF16: Int, session: UInt64? = nil) -> LoomFieldEditResult {
        let selection = edit.selection
        return delete(beforeUTF16, afterUTF16, session, from: unit(selection.lowerBound - max(0, beforeUTF16), .down), to: unit(selection.upperBound + max(0, min(edit.length, afterUTF16)), .up))
    }

    @discardableResult
    public mutating func deleteSurroundingTextInCodePoints(beforeCodePoints: Int, afterCodePoints: Int, session: UInt64? = nil) -> LoomFieldEditResult {
        let selection = edit.selection
        func reach(_ characters: some Sequence<Character>, _ points: Int) -> Int {
            var left = points, units = 0
            for character in characters where left > 0 {
                left -= character.unicodeScalars.count
                units += character.utf16.count
            }
            return units
        }
        return delete(beforeCodePoints, afterCodePoints, session, from: selection.lowerBound - reach(edit[0..<selection.lowerBound].reversed(), beforeCodePoints),
                      to: selection.upperBound + reach(edit[selection.upperBound..<edit.length], afterCodePoints))
    }

    private mutating func delete(_ before: Int, _ after: Int, _ session: UInt64?, from: Int, to: Int) -> LoomFieldEditResult {
        guard before >= 0, after >= 0 else { return LoomFieldEditResult(rejected: true) }
        let selection = edit.selection
        let ranges = [(before > 0 ? min(from, selection.lowerBound) : selection.lowerBound)..<selection.lowerBound,
                      selection.upperBound..<(after > 0 ? max(to, selection.upperBound) : selection.upperBound)]
        guard accept(session), ranges.contains(where: { !$0.isEmpty }) else { return LoomFieldEditResult(rejected: !accept(session)) }
        var changed = self
        changed.edit.delete(ranges)
        return apply(session, commits: changed.edit.marked == nil) { $0.edit = changed.edit }
    }

    @discardableResult
    public mutating func revert() -> LoomFieldEditResult { apply(commits: edit.revertible) { $0.edit.revert() } }

    @discardableResult
    public mutating func redo() -> LoomFieldEditResult { apply(commits: edit.canRedo) { $0.edit.redo() } }

    public func textBeforeCursor(maxUTF16: Int) -> String {
        let end = edit.selection.lowerBound
        return maxUTF16 > 0 ? edit[min(end, unit(end - maxUTF16, .up))..<end] : ""
    }

    public func textAfterCursor(maxUTF16: Int) -> String {
        let start = edit.selection.upperBound
        return maxUTF16 > 0 ? edit[start..<max(start, unit(start + min(edit.length, maxUTF16), .down))] : ""
    }

    public func surroundingText(beforeUTF16: Int, afterUTF16: Int) -> LoomFieldSurrounding {
        let selection = edit.selection, before = textBeforeCursor(maxUTF16: beforeUTF16)
        let offset = selection.lowerBound - before.utf16.count
        return LoomFieldSurrounding(text: before + edit.selected + textAfterCursor(maxUTF16: afterUTF16),
                                    selectionStart: selection.lowerBound - offset, selectionEnd: selection.upperBound - offset, offset: offset)
    }

    private func accept(_ session: UInt64?) -> Bool { session.map { $0 != 0 && $0 == sessionID } ?? true }

    private mutating func recordCommit() -> Bool {
        if batchDepth > 0 {
            batchCommitted = true
            return false
        }
        commitCount += 1
        return true
    }

    private mutating func apply(_ session: UInt64? = nil, commits: Bool, _ change: (inout Self) -> Void) -> LoomFieldEditResult {
        guard accept(session) else { return LoomFieldEditResult(rejected: true) }
        let old = edit
        change(&self)
        return LoomFieldEditResult(textChanged: !edit.text.utf16.elementsEqual(old.text.utf16), selectionChanged: (edit.anchor, edit.caret) != (old.anchor, old.caret),
                                   markedChanged: edit.marked != old.marked, committed: commits && recordCommit())
    }

    private mutating func applyInput(_ raw: String, session: UInt64?, commits: Bool, _ change: (inout Self, String) -> Void) -> LoomFieldEditResult {
        guard accept(session) else { return LoomFieldEditResult(rejected: true) }
        guard let insert = edit.normalizedInput(raw) else { return LoomFieldEditResult() }
        return apply(commits: commits) { change(&$0, insert) }
    }

    private mutating func insert(_ insert: String, over range: Range<Int>, cursor: Int, fitting: Bool = true, _ change: (inout LoomTextEdit, String, Range<Int>) -> Void) {
        let made = fitting ? edit.fitted(insert, range) : insert
        change(&edit, made, range)
        let start = range.lowerBound, end = start + made.utf16.count
        guard cursor != 1 else { return edit.place(end) }
        edit.place(cursor > 0 ? unit(end + min(edit.length, cursor - 1), .up) : unit(start + max(-edit.length, cursor), .down))
    }
}
