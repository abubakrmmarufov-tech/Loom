import Foundation

public struct LoomTextEdits {
    public var text: String { String(decoding: units, as: UTF16.self) }
    public let ranges: [NSRange?]
    fileprivate let units: [UInt16]

    static func scalarStart(_ index: Int, in source: [UInt16]) -> Int {
        guard index > 0, index < source.count, UTF16.isTrailSurrogate(source[index]),
              UTF16.isLeadSurrogate(source[index - 1]) else { return index }
        return index - 1
    }

    public init?(_ text: String, marks: [(range: NSRange, replacement: String?)]) {
        guard text.utf8.count <= VM.stringLimit, marks.count <= VM.collectionLimit else { return nil }
        let source = Array(text.utf16)
        var mapped = marks.map { mark -> NSRange? in
            let r = mark.range
            guard r.location >= 0, r.location <= source.count, r.length >= 0 else { return nil }
            let start = Self.scalarStart(r.location, in: source)
            let end = Self.scalarStart(r.location + min(r.length, source.count - r.location), in: source)
            guard start < end || (r.length == 0 && mark.replacement != nil) else { return nil }
            return NSRange(location: start, length: end - start)
        }
        let edits = marks.indices.compactMap { i -> (index: Int, range: NSRange, text: String)? in
            guard let value = marks[i].replacement, let range = mapped[i] else { return nil }
            return (i, range, value)
        }.sorted { ($0.range.location, min(1, $0.range.length), $0.index) < ($1.range.location, min(1, $1.range.length), $1.index) }
        guard !edits.isEmpty else {
            units = source
            ranges = mapped
            return
        }
        var output: [UInt16] = []
        var changes: [(from: NSRange, to: NSRange)] = []
        var cursor = 0
        for edit in edits {
            let start = edit.range.location
            guard start >= cursor else {
                mapped[edit.index] = nil
                continue
            }
            output.append(contentsOf: source[cursor..<start])
            guard edit.text.utf8.count <= VM.stringLimit - output.count else { return nil }
            let destination = NSRange(location: output.count, length: edit.text.utf16.count)
            output.append(contentsOf: edit.text.utf16)
            mapped[edit.index] = destination.length > 0 ? destination : nil
            changes.append((edit.range, destination))
            cursor = NSMaxRange(edit.range)
        }
        output.append(contentsOf: source[cursor...])
        guard String(decoding: output, as: UTF16.self).utf8.count <= VM.stringLimit else { return nil }
        func position(_ offset: Int, upper: Bool) -> Int {
            var lo = 0, hi = changes.count
            while lo < hi {
                let mid = (lo + hi) / 2
                let r = changes[mid].from
                if NSMaxRange(r) > offset || (upper && r.length == 0 && r.location == offset) {
                    hi = mid
                } else {
                    lo = mid + 1
                }
            }
            if lo < changes.count, offset > changes[lo].from.location {
                return upper ? NSMaxRange(changes[lo].to) : changes[lo].to.location
            }
            guard lo > 0 else { return offset }
            let prior = changes[lo - 1]
            return offset + NSMaxRange(prior.to) - NSMaxRange(prior.from)
        }
        for i in marks.indices where marks[i].replacement == nil {
            guard let r = mapped[i] else { continue }
            let start = position(r.location, upper: false)
            let end = position(NSMaxRange(r), upper: true)
            mapped[i] = start < end ? NSRange(location: start, length: end - start) : nil
        }
        ranges = mapped
        units = output
    }
}

extension VM {
    private static let markRangeKeys: Set<String> = ["offset", "length", "text", "replacement"]

    static func textRuns(_ text: String, marks: [Value], base: LoomRecord?) -> Value {
        var fields: [LoomRecord] = []
        var edits: [(range: NSRange, replacement: String?)] = []
        for mark in marks.prefix(collectionLimit) {
            guard case let .record(record) = mark, let offset = record["offset"]?.asInt, let count = record["length"]?.asInt else { continue }
            fields.append(record)
            edits.append((NSRange(location: offset, length: count), record["replacement"]?.asString))
        }
        guard let resolved = LoomTextEdits(text, marks: edits) else { return .null }
        let units = resolved.units
        guard !units.isEmpty else { return .list([]) }
        var ranges: [(start: Int, end: Int, fields: LoomRecord)] = []
        var cuts: Set<Int> = [0, units.count]
        for (range, record) in zip(resolved.ranges, fields) {
            guard let range else { continue }
            ranges.append((range.location, NSMaxRange(range), record))
            cuts.insert(range.location)
            cuts.insert(NSMaxRange(range))
        }
        var points = cuts.sorted()
        let mergedTail = points.count > LoomSpans.maxSpans + 1
        if mergedTail { points.removeSubrange(LoomSpans.maxSpans..<(points.count - 1)) }
        var spans: [Value] = []
        spans.reserveCapacity(points.count - 1)
        var initial = base?.dictionary ?? [:]
        if base != nil { for key in markRangeKeys { initial[key] = nil } }
        for (from, to) in zip(points, points.dropFirst()) {
            var span = initial
            for range in ranges where range.start <= from && to <= range.end {
                for (key, value) in range.fields where !markRangeKeys.contains(key) { span[key] = value }
            }
            if mergedTail, to == units.count, ranges.contains(where: { $0.end > from && $0.fields["spoiler"]?.isTruthy == true }) {
                span["spoiler"] = .bool(true)
            }
            span["text"] = .string(String(decoding: units[from..<to], as: UTF16.self))
            spans.append(.record(span))
        }
        return .list(spans)
    }
}
