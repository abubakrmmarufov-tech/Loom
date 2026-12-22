import Foundation

public enum MetalGlassPathSDF {
    public static let normalSigmaPixels = 3.2
    public static let threshold: Float = 0.5

    public static let marginTable: [(t: Double, margin: Double)] = [
        (0, 8.890357668551713), (1.0 / 6, 8.890357668551713), (31.0 / 96, 13.50482282025848), (0.375, 15.20403615531149),
        (50.0 / 96, 20.28562952656624), (53.39189147949219 / 96, 21.53216791375664), (0.6875, 26.2473000454228),
        (86.0 / 96, 33.9567669781506), (1, 37.90279930729474),
    ]

    public static let darkMarginTable: [(m: Double, margin: Double)] = [
        (79.397, 8.890357668551713), (80, 9.108050347595269), (84, 10.55233872163963),
        (86, 11.28155120366447), (90, 12.75407376036804), (95, 14.62043122145985),
        (100, 16.51394288682274), (104, 18.04720109831908), (108, 19.5959636229923),
        (112, 21.15945097432702), (118, 23.53071199123908), (122, 25.12794171889977),
        (126, 26.73757728463126), (130, 28.35906798674353), (134, 29.99190449532945),
        (138, 31.6356164888688), (142, 33.28976861216415), (146, 34.8158951514297),
        (150, 36.24367288349053), (154, 37.67537878239997), (157, 38.75173620680967),
        (160, 39.83030308810147),
    ]

    public static func margin(m: Double, dark: Bool = false) -> Double {
        dark ? margin(at: m, darkMarginTable.map { ($0.m, $0.margin) }) : margin(at: min(max((m - 64) / 96, 0), 1), marginTable.map { ($0.t, $0.margin) })
    }

    private static func margin(at x: Double, _ table: [(x: Double, margin: Double)]) -> Double {
        if x <= table[0].x { return table[0].margin }
        for k in 1..<table.count where x <= table[k].x {
            let a = table[k - 1], b = table[k]
            return a.margin + (b.margin - a.margin) * (x - a.x) / (b.x - a.x)
        }
        return table[table.count - 1].margin
    }

    public static func imageRect(box: [Double], dark: Bool = false) -> [Double] {
        let M = margin(m: min(box[2], box[3]), dark: dark)
        let x0 = (box[0] - M).rounded(.down), y0 = (box[1] - M).rounded(.down)
        let x1 = (box[0] + box[2] + M).rounded(.up), y1 = (box[1] + box[3] + M).rounded(.up)
        return [x0, y0, x1 - x0, y1 - y0]
    }

    public static func groupClamp(m: Double, spacing s: Double, dark: Bool = false) -> Double { max(margin(m: m, dark: dark), s) + 4 }

    public static func groupImageRect(box: [Double], m: Double, spacing s: Double, dark: Bool = false) -> [Double] {
        let g = groupClamp(m: m, spacing: s, dark: dark) - 4
        let x0 = (box[0] - g).rounded(.down), y0 = (box[1] - g).rounded(.down)
        let x1 = (box[0] + box[2] + g).rounded(.up), y1 = (box[1] + box[3] + g).rounded(.up)
        return [x0, y0, x1 - x0, y1 - y0]
    }

    public enum Step: Equatable {
        case move([Double])
        case line([Double])
        case quad([Double], [Double])
        case cubic([Double], [Double], [Double])
        case close
    }

    public static let segmentLimit = 2048
    public static let coordinateLimit = 1e6
    public static let workLimit = 200_000_000
    public static let elementLimit = 1 << 15
    public static let analysisSegmentLimit = 1 << 14
    public static let intersectionLimit = 1000
    public static let pairLimit = 1_000_000
    public static let cachedFields = 16
    public static let cachedFieldPixels = 1 << 24

    public static func fillable(_ steps: [Step], scale: Double) -> Bool {
        guard let s = segments(steps, tolerance: 0.5 / scale, limit: analysisSegmentLimit) else { return false }
        return intersections(s, stoppingAt: intersectionLimit) != nil
    }

    public static func intersections(_ s: [Float], stoppingAt limit: Int) -> Int? {
        let n = s.count / 4
        func range(_ axis: Int) -> (low: [Float], high: [Float], overlap: Float) {
            let low = (0..<n).map { min(s[$0 * 4 + axis], s[$0 * 4 + axis + 2]) }, high = (0..<n).map { max(s[$0 * 4 + axis], s[$0 * 4 + axis + 2]) }
            let extent = (high.max() ?? 0) - (low.min() ?? 0)
            return (low, high, extent > 0 ? zip(low, high).reduce(0) { $0 + $1.1 - $1.0 } / extent : .infinity)
        }
        let across = range(0), down = range(1)
        let (sweep, other) = across.overlap < down.overlap ? (across, down) : (down, across)
        let low = sweep.low, high = sweep.high, left = other.low, right = other.high
        let order = (0..<n).sorted { low[$0] < low[$1] }
        var found = 0, pairs = 0
        for k in 0..<n {
            let i = order[k]
            var m = k + 1
            while m < n, low[order[m]] <= high[i] {
                let j = order[m]
                m += 1
                pairs += 1
                if pairs > pairLimit { return nil }
                if left[j] > right[i] || right[j] < left[i] { continue }
                let rx = s[i * 4 + 2] - s[i * 4], ry = s[i * 4 + 3] - s[i * 4 + 1]
                let sx = s[j * 4 + 2] - s[j * 4], sy = s[j * 4 + 3] - s[j * 4 + 1]
                let d = rx * sy - ry * sx
                if d == 0 { continue }
                let qx = s[j * 4] - s[i * 4], qy = s[j * 4 + 1] - s[i * 4 + 1]
                let t = (qx * sy - qy * sx) / d, u = (qx * ry - qy * rx) / d
                if t > 1e-4, t < 1 - 1e-4, u > 1e-4, u < 1 - 1e-4 {
                    found += 1
                    if found > limit { return nil }
                }
            }
        }
        return found
    }

    public static func usable(_ values: [Double]) -> Bool { values.allSatisfy { abs($0) <= coordinateLimit } }

    public static func pixelSize(width: Double, height: Double, scale: Double) -> (width: Int, height: Int)? {
        let w = (width * scale).rounded(), h = (height * scale).rounded()
        guard w > 2, h > 2, w <= 4096, h <= 4096 else { return nil }
        return (Int(w), Int(h))
    }

    public static func affordable(width: Int, height: Int, segments: Int) -> Bool { width * height * segments <= workLimit }

    public static func segments(_ steps: [Step], tolerance: Double = 0.02, limit: Int = segmentLimit) -> [Float]? {
        var out: [Float] = []
        var start = [0.0, 0.0], at: [Double]?
        func line(to p: [Double]) -> Bool {
            guard usable(p), out.count < limit * 4 else { return false }
            if let from = at, p != from { out += [Float(from[0]), Float(from[1]), Float(p[0]), Float(p[1])] }
            at = p
            return true
        }
        func bend(_ a: [Double], _ b: [Double], _ c: [Double]) -> Double { hypot(a[0] - 2 * b[0] + c[0], a[1] - 2 * b[1] + c[1]) }
        func curve(_ deviation: Double, _ point: (Double) -> [Double]) -> Bool {
            let count = (deviation / tolerance).squareRoot().rounded(.up)
            guard count <= Double(limit) else { return false }
            let n = max(1, Int(count))
            return (1...n).allSatisfy { line(to: point(Double($0) / Double(n))) }
        }
        for step in steps {
            var drawn = true
            switch step {
            case let .move(p):
                if at != nil { drawn = line(to: start) }
                drawn = drawn && usable(p)
                start = p
                at = p
            case let .line(p):
                if at != nil { drawn = line(to: p) }
            case let .quad(b, c):
                guard let a = at else { continue }
                drawn = usable(b + c) && curve(bend(a, b, c) / 4) { t in
                    let u = 1 - t, p = u * u, q = 2 * u * t, r = t * t
                    return [0, 1].map { p * a[$0] + q * b[$0] + r * c[$0] }
                }
            case let .cubic(b, c, d):
                guard let a = at else { continue }
                drawn = usable(b + c + d) && curve(max(bend(a, b, c), bend(b, c, d)) * 0.75) { t in
                    let u = 1 - t, p = u * u * u, q = 3 * u * u * t, r = 3 * u * t * t, s = t * t * t
                    return [0, 1].map { p * a[$0] + q * b[$0] + r * c[$0] + s * d[$0] }
                }
            case .close:
                if at != nil { drawn = line(to: start) }
            }
            if !drawn { return nil }
        }
        if at != nil, !line(to: start) { return nil }
        return out.isEmpty ? nil : out
    }

    public static func jumps(width: Int, height: Int) -> [Int] {
        var jump = 1
        while jump * 2 < max(width, height) { jump *= 2 }
        var out: [Int] = []
        while jump >= 1 {
            out.append(jump)
            jump /= 2
        }
        return out
    }

    public static func halves(_ v: [Float]) -> [UInt8] {
        v.flatMap { x -> [UInt8] in
            let b = MetalGlassPathSDF.halfBits(x)
            return [UInt8(b & 0xff), UInt8(b >> 8)]
        }
    }

    public static func halfBits(_ x: Float) -> UInt16 {
        let r = MetalGlassHalf.round(x)
        if r == 0 { return r.sign == .minus ? 0x8000 : 0 }
        if r.isInfinite { return r < 0 ? 0xfc00 : 0x7c00 }
        let sign: UInt16 = r < 0 ? 0x8000 : 0
        let a = abs(r)
        if a < 6.103515625e-05 { return sign | UInt16((a / 5.960464477539063e-08).rounded()) }
        let e = UInt16(a.exponent + 15)
        let m = UInt16(((a.significand - 1) * 1024).rounded())
        return sign | (e << 10) | m
    }
}
