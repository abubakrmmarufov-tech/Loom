public struct LoomTextEdit: Equatable, Sendable {
    private struct Snapshot: Equatable {
        let text: String
        let anchor: Int
        let caret: Int
    }

    public static let undoLimit = 200

    public private(set) var text: String
    public private(set) var anchor: Int
    public private(set) var caret: Int
    public private(set) var marked: Range<Int>?
    public var limit: Int
    public var multiline: Bool
    private var origin: Snapshot?
    private var groupStart: Snapshot?
    private var undo: [Snapshot] = []
    private var future: [Snapshot] = []

    public init(_ text: String = "", limit: Int = 0, multiline: Bool = false) {
        self.text = text
        self.limit = limit
        self.multiline = multiline
        caret = text.utf16.count
        anchor = caret
    }

    public var length: Int { text.utf16.count }
    public var selection: Range<Int> { min(anchor, caret)..<max(anchor, caret) }
    public var selected: String { self[selection] }
    public var undoDepth: Int { min(Self.undoLimit, undo.count + (pendingUndo == nil ? 0 : 1)) }

    public subscript(range: Range<Int>) -> String {
        let range = snapped(range)
        return String(text[index(range.lowerBound)..<index(range.upperBound)])
    }

    private func index(_ offset: Int) -> String.Index {
        let at = text.utf16.index(text.startIndex, offsetBy: max(0, min(length, offset)))
        return at.samePosition(in: text.unicodeScalars) ?? text.unicodeScalars.index(before: text.unicodeScalars.index(after: at))
    }

    public func snapped(_ offset: Int) -> Int { index(offset).utf16Offset(in: text) }

    public func snapped(_ range: Range<Int>) -> Range<Int> {
        let start = snapped(range.lowerBound)
        return start..<max(start, snapped(range.upperBound))
    }

    public func bytes(before offset: Int) -> Int { text[..<index(offset)].utf8.count }

    public func offset(byte: Int) -> Int {
        var units = 0, seen = 0
        for scalar in text.unicodeScalars {
            seen += UTF8.width(scalar)
            if seen > byte { break }
            units += UTF16.width(scalar)
        }
        return units
    }

    public func characters(before offset: Int) -> Int {
        let offset = snapped(offset)
        var units = 0, count = 0
        for character in text {
            units += character.utf16.count
            if units > offset { break }
            count += 1
        }
        return count
    }

    public func offset(character: Int) -> Int { text.prefix(max(0, character)).utf16.count }
    public func character(at offset: Int) -> Int { self.offset(character: characters(before: offset)) }

    public func before(_ offset: Int) -> Int {
        let offset = snapped(offset), start = character(at: offset)
        return start < offset ? start : self.offset(character: characters(before: offset) - 1)
    }

    public func after(_ offset: Int) -> Int { self.offset(character: characters(before: offset) + 1) }

    public func word(from offset: Int, forward: Bool) -> Int {
        let characters = Array(text)
        var at = self.characters(before: offset)
        func skip(_ letters: Bool) {
            while forward ? at < characters.count : at > 0 {
                let c = characters[forward ? at : at - 1]
                guard (c.isLetter || c.isNumber) == letters else { return }
                at += forward ? 1 : -1
            }
        }
        skip(false)
        skip(true)
        return self.offset(character: at)
    }

    public func word(at offset: Int) -> Range<Int> {
        let characters = Array(text), empty = snapped(offset)..<snapped(offset)
        func kind(_ at: Int) -> Int {
            let c = characters[at]
            return c.isNewline ? 0 : c.isLetter || c.isNumber ? 1 : c.isWhitespace ? 2 : 3
        }
        var start = self.characters(before: offset)
        if start == characters.count || kind(start) == 0 { start -= 1 }
        guard start >= 0, kind(start) != 0 else { return empty }
        let found = kind(start)
        var end = start + 1
        while start > 0, kind(start - 1) == found { start -= 1 }
        while end < characters.count, kind(end) == found { end += 1 }
        return self.offset(character: start)..<self.offset(character: end)
    }

    public mutating func place(_ offset: Int, extending: Bool = false) {
        caret = snapped(offset)
        if !extending { anchor = caret }
    }

    public mutating func select(_ range: Range<Int>, reversed: Bool = false) {
        let range = snapped(range)
        anchor = reversed ? range.upperBound : range.lowerBound
        caret = reversed ? range.lowerBound : range.upperBound
    }

    public mutating func reset(_ value: String) {
        guard !value.utf16.elementsEqual(text.utf16) else { return }
        text = value
        marked = nil
        origin = nil
        undo = []
        future = []
        caret = snapped(caret)
        anchor = snapped(anchor)
        if groupStart != nil { groupStart = snapshot }
    }

    func clean(_ insert: String) -> String {
        var made = String.UnicodeScalarView()
        var returned = false
        for scalar in insert.unicodeScalars {
            let separator = scalar == "\r" || scalar.value == 0x85 || scalar.value == 0x2028 || scalar.value == 0x2029
            let line = separator || (scalar == "\n" && !returned)
            returned = scalar == "\r"
            if line {
                if multiline { made.append("\n") }
            } else if scalar == "\t" || (scalar.value >= 0x20 && scalar.value != 0x7f) {
                made.append(scalar)
            }
        }
        return String(made)
    }

    func normalizedInput(_ raw: String) -> String? {
        let insert = clean(raw)
        return raw.isEmpty || !insert.isEmpty ? insert : nil
    }

    func fitted(_ insert: String, _ range: Range<Int>) -> String {
        guard limit > 0 else { return insert }
        let head = text[..<index(range.lowerBound)], tail = text[index(range.upperBound)...]
        let kept = (String(head) + tail).count
        let available = max(0, limit - kept)
        let joinAllowance = (head.isEmpty ? 0 : 2) + (tail.isEmpty ? 0 : 2)
        var made = available >= insert.utf8.count ? insert : String(insert.prefix(available + joinAllowance))
        while !made.isEmpty, (head + made + tail).count > limit { made.removeLast() }
        return made
    }

    private mutating func splice(_ range: Range<Int>, _ insert: String) {
        text = String(text[..<index(range.lowerBound)]) + insert + text[index(range.upperBound)...]
    }

    private var snapshot: Snapshot { Snapshot(text: text, anchor: anchor, caret: caret) }

    private var pendingUndo: Snapshot? {
        guard let groupStart, !groupStart.text.utf16.elementsEqual((origin?.text ?? text).utf16) else { return nil }
        return groupStart
    }

    mutating func beginUndoGroup() {
        groupStart = origin ?? snapshot
    }

    mutating func endUndoGroup() {
        if let pendingUndo { recordCommit(pendingUndo) }
        groupStart = nil
    }

    private mutating func record(_ old: Snapshot) {
        guard groupStart == nil, !old.text.utf16.elementsEqual(text.utf16) else { return }
        recordCommit(old)
    }

    private mutating func recordCommit(_ old: Snapshot) {
        future.removeAll(keepingCapacity: true)
        appendUndo(old)
    }

    private mutating func appendUndo(_ old: Snapshot) {
        undo.append(old)
        if undo.count > Self.undoLimit { undo.removeFirst() }
    }

    private mutating func finish() {
        marked = nil
        if let old = origin { record(old) }
        origin = nil
    }

    public mutating func replace(_ range: Range<Int>? = nil, with raw: String) {
        guard let insert = normalizedInput(raw) else { return }
        let target = range.map(snapped) ?? marked ?? selection
        let old = snapshot
        if let range, let kept = marked, !range.isEmpty || !insert.isEmpty, target.upperBound <= kept.lowerBound || target.lowerBound >= kept.upperBound {
            let made = fitted(insert, target)
            splice(target, made)
            let shift = made.utf16.count - target.count
            func moved(_ offset: Int) -> Int { offset >= target.upperBound ? offset + shift : min(offset, target.lowerBound) }
            if target.upperBound <= kept.lowerBound { marked = kept.lowerBound + shift..<kept.upperBound + shift }
            anchor = snapped(moved(anchor))
            caret = snapped(moved(caret))
            return
        }
        let made = fitted(insert, target)
        guard marked != nil || !made.isEmpty || insert.isEmpty else { return }
        let far = made.isEmpty && range != nil && !target.contains(caret)
        let shift = caret >= target.upperBound ? target.count : 0
        splice(target, made)
        caret = snapped(far ? caret - shift : target.lowerBound + made.utf16.count)
        anchor = caret
        if marked != nil { finish() } else { record(old) }
    }

    public mutating func mark(_ range: Range<Int>? = nil, with raw: String, selected: Range<Int>? = nil) {
        guard let insert = normalizedInput(raw) else { return }
        guard marked != nil || !insert.isEmpty else { return }
        if origin == nil { origin = snapshot }
        let target = range.map(snapped) ?? marked ?? selection
        splice(target, insert)
        let start = target.lowerBound, end = start + insert.utf16.count
        marked = start..<end
        if let selected {
            let from = snapped(min(end, start + max(0, selected.lowerBound)))
            anchor = max(start, from)
            caret = max(anchor, snapped(min(end, start + max(0, selected.upperBound))))
        } else {
            anchor = end
            caret = end
        }
        if insert.isEmpty { finish() }
    }

    public mutating func compose(_ range: Range<Int>) {
        let range = snapped(range)
        guard !range.isEmpty else { return unmark() }
        if origin == nil { origin = snapshot }
        marked = range
    }

    public mutating func unmark() {
        guard let range = marked else { return }
        let end = range.lowerBound + fitted(self[range], range).utf16.count
        if end < range.upperBound { erase(end..<range.upperBound) }
        finish()
    }

    public mutating func cancel() {
        guard marked != nil else { return }
        mark(with: "")
    }

    public mutating func delete(_ ranges: [Range<Int>]) {
        let old = snapshot
        var merged: [Range<Int>] = []
        for range in ranges.map(snapped).sorted(by: { $0.lowerBound < $1.lowerBound }) where !range.isEmpty {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        for range in merged.reversed() { erase(range) }
        if origin == nil { record(old) } else if marked?.isEmpty != false { finish() }
    }

    private mutating func erase(_ range: Range<Int>) {
        func moved(_ offset: Int) -> Int { offset >= range.upperBound ? offset - range.count : min(offset, range.lowerBound) }
        splice(range, "")
        anchor = snapped(moved(anchor))
        caret = snapped(moved(caret))
        marked = marked.map { moved($0.lowerBound)..<moved($0.upperBound) }
    }

    public var revertible: Bool { origin != nil || !undo.isEmpty || pendingUndo != nil }

    public var canRedo: Bool { origin == nil && !future.isEmpty && pendingUndo == nil }

    public mutating func revert() {
        if let origin {
            restore(origin)
            return
        }
        let old: Snapshot
        if let pendingUndo {
            old = pendingUndo
            future.removeAll(keepingCapacity: true)
            if undo.count == Self.undoLimit { undo.removeFirst() }
        } else if let last = undo.popLast() {
            old = last
        } else {
            return
        }
        future.append(snapshot)
        restore(old)
        if groupStart != nil { groupStart = old }
    }

    public mutating func redo() {
        guard canRedo, let next = future.popLast() else { return }
        appendUndo(snapshot)
        restore(next)
        if groupStart != nil { groupStart = next }
    }

    private mutating func restore(_ old: Snapshot) {
        text = old.text
        anchor = old.anchor
        caret = old.caret
        marked = nil
        origin = nil
    }
}
