import Foundation

package protocol LoomTextSpan {
    var text: String { get set }
}

package struct LoomSpanBuffer<Span: LoomTextSpan> {
    package private(set) var spans: [Span]
    package private(set) var length: Int
    package var string: String { spans.map(\.text).joined() }

    package init(_ spans: [Span] = []) {
        self.spans = spans.filter { !$0.text.isEmpty }
        length = self.spans.reduce(0) { $0 + $1.text.utf16.count }
    }

    package mutating func append(_ other: Self) {
        spans.append(contentsOf: other.spans)
        length += other.length
    }

    package mutating func update(_ range: NSRange, _ change: (inout Span) -> Void) {
        guard range.location != NSNotFound, range.location < length, range.length > 0 else { return }
        let lower = max(0, range.location)
        let (end, overflow) = range.location.addingReportingOverflow(range.length)
        let upper = overflow ? length : min(length, end)
        guard lower < upper else { return }

        var result: [Span] = []
        result.reserveCapacity(spans.count + 2)
        var offset = 0
        for span in spans {
            let start = offset
            offset += span.text.utf16.count
            guard start < upper, offset > lower else {
                result.append(span)
                continue
            }
            let units = Array(span.text.utf16)
            let from = LoomTextEdits.scalarStart(max(lower, start) - start, in: units)
            let to = LoomTextEdits.scalarStart(min(upper, offset) - start, in: units)
            guard from < to else {
                result.append(span)
                continue
            }
            func piece(_ a: Int, _ b: Int) -> Span {
                var part = span
                part.text = String(decoding: units[a ..< b], as: UTF16.self)
                return part
            }
            if from > 0 { result.append(piece(0, from)) }
            var changed = piece(from, to)
            change(&changed)
            length += changed.text.utf16.count - (to - from)
            result.append(changed)
            if to < units.count { result.append(piece(to, units.count)) }
        }
        spans = result
    }

    package mutating func updateAll(_ change: (inout Span) -> Void) {
        length = 0
        for index in spans.indices {
            change(&spans[index])
            length += spans[index].text.utf16.count
        }
    }
}
