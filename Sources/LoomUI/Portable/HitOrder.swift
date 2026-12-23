import Foundation
import LoomCore

extension LoomHitPoseHost {
    static func lazyHitWindow(_ e: Element, _ p: CGPoint) -> Range<Int>? {
        let offsets = e.rowOffsets
        guard e.children.count > 8, offsets.count == e.rowCount, !offsets.isEmpty else { return nil }
        let horizontal = e.layoutParentKind == .hlist
        let pad = (horizontal ? e.layoutParent?.style.logicalPadding.leading : e.layoutParent?.style.padding.top) ?? 0
        let x = e.layoutParent.flatMap { horizontal && $0.rightToLeft ? $0.frame.width - p.x : nil } ?? p.x
        let y = (horizontal ? x : p.y) - pad
        var a = 0, b = offsets.count
        while a < b {
            let m = (a + b) / 2
            if offsets[m] <= y { a = m + 1 } else { b = m }
        }
        if e.isLazyGrid {
            let row = e.gridRowStart(max(0, a - 1))
            return (row > 0 ? e.gridRowStart(row - 1) : 0)..<min(offsets.count, a + 1)
        }
        return max(0, a - 2)..<min(offsets.count, a + 1)
    }
}

struct LoomHitDepthOrder {
    private var order: (depths: [Double], indices: [Int])?

    mutating func sorted(_ children: [Element]) -> [Element] {
        if let order, order.depths.count == children.count,
           zip(children, order.depths).allSatisfy({ $0.style.zIndex == $1 }) {
            return order.indices.map { children[$0] }
        }
        guard !zip(children, children.dropFirst()).allSatisfy({ $0.style.zIndex <= $1.style.zIndex }) else {
            order = nil
            return children
        }
        let depths = children.map { $0.style.zIndex }
        let indices = depths.indices.sorted { lhs, rhs in
            let left = depths[lhs]
            let right = depths[rhs]
            return left == right ? lhs < rhs : left < right
        }
        order = (depths, indices)
        return indices.map { children[$0] }
    }
}
