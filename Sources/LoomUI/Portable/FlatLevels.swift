import Foundation

struct FlatLevels {
    private var lifted: [CGRect] = []
    private var raised: [(CGRect, Int)] = []

    static func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        let i = a.intersection(b)
        return !i.isNull && i.width > 0 && i.height > 0
    }

    mutating func lift(_ r: CGRect) {
        lifted.append(r)
    }

    mutating func level(of rect: @autoclosure () -> CGRect) -> Int {
        if lifted.isEmpty { return 0 }
        let r = rect()
        var level = 0
        for (i, l) in lifted.enumerated() where i + 1 > level && FlatLevels.overlaps(l, r) { level = i + 1 }
        for (q, l) in raised where l > level && FlatLevels.overlaps(q, r) { level = l }
        if level > 0 { raised.append((r, level)) }
        return level
    }
}
