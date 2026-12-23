import LoomCore

typealias CaretSide = LoomCaretSide

struct LineRun: Equatable {
    let bytes: Range<Int>
    let left: Double
    let right: Double
    let rightToLeft: Bool

    func edge(_ byte: Int) -> Double? {
        if byte == bytes.lowerBound { return rightToLeft ? right : left }
        return byte == bytes.upperBound ? (rightToLeft ? left : right) : nil
    }
}

extension [LineRun] {
    func run(at byte: Int, _ side: CaretSide) -> LineRun? {
        let previous = first(where: { $0.bytes.lowerBound < byte && byte <= $0.bytes.upperBound })
        let next = first(where: { $0.bytes.contains(byte) })
        return side == .previous ? previous ?? next : next ?? previous
    }

    func side(at byte: Int, near x: Double) -> CaretSide {
        guard let previous = run(at: byte, .previous)?.edge(byte), let next = run(at: byte, .next)?.edge(byte) else { return .previous }
        return abs(next - x) < abs(previous - x) ? .next : .previous
    }

    func spans(_ bytes: Range<Int>, lineEnd: Int, width: Double, x: (Int) -> Double) -> [ClosedRange<Double>] {
        reduce(into: []) { spans, run in
            let part = bytes.clamped(to: run.bytes)
            guard !part.isEmpty else { return }
            let from = run.edge(part.lowerBound) ?? x(part.lowerBound)
            let end = run.edge(part.upperBound) ?? x(part.upperBound)
            let to = part.upperBound != lineEnd ? end : run.rightToLeft ? Swift.max(end, 0) : Swift.min(end, width)
            let span = Swift.min(from, to)...Swift.max(from, to)
            if let last = spans.last, span.lowerBound - last.upperBound < 0.01 {
                spans[spans.count - 1] = last.lowerBound...Swift.max(last.upperBound, span.upperBound)
            } else {
                spans.append(span)
            }
        }
    }
}
