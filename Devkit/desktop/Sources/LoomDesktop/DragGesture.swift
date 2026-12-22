import Foundation
import LoomCore

struct DragGesture {
    private(set) weak var element: Element?
    private let start: CGPoint
    private let grab: CGPoint
    var active = false
    private var reported = false
    private var samples: [(time: Double, point: CGPoint)] = []

    private static let window = 0.08

    init(_ element: Element?, at start: CGPoint, grab: CGPoint, time: Double) {
        self.element = element
        self.start = start
        self.grab = grab
        sample(start, at: time)
    }

    var last: CGPoint? { samples.last?.point }

    mutating func sample(_ p: CGPoint, at time: Double) {
        samples.append((time, p))
        if let first = samples.firstIndex(where: { time - $0.time <= Self.window }), first > 0 { samples.removeFirst(first - 1) }
        if samples.count > 32 { samples.removeFirst(samples.count - 32) }
    }

    func moved(to p: CGPoint, by threshold: CGFloat) -> Bool { p != start && hypot(p.x - start.x, p.y - start.y) >= threshold }

    func velocity(at time: Double) -> CGPoint {
        guard let last = samples.last, time - last.time <= Self.window,
              let first = samples.first(where: { last.time - $0.time <= Self.window * 1.5 && $0.time < last.time }) else { return .zero }
        let elapsed = last.time - first.time
        return CGPoint(x: (last.point.x - first.point.x) / elapsed, y: (last.point.y - first.point.y) / elapsed)
    }

    mutating func arguments(_ e: Element, to p: CGPoint, ended: Bool, time: Double, modifiers: Value) -> [Value] {
        let v = velocity(at: time), side: CGFloat = e.rightToLeft ? -1 : 1, began = !reported
        reported = true
        return [.double(Double(side * (p.x - start.x))), .double(Double(p.y - start.y)), .bool(ended),
                .double(Double(e.rightToLeft ? e.frame.width - grab.x : grab.x)), .double(Double(grab.y)),
                .double(Double(side * v.x)), .double(Double(v.y)), .bool(began), modifiers]
    }
}
