import Foundation

struct Affine {
    var a = 1.0, b = 0.0, c = 0.0, d = 1.0, tx = 0.0, ty = 0.0

    static func translation(_ x: Double, _ y: Double) -> Affine { Affine(tx: x, ty: y) }
    static func scale(_ x: Double, _ y: Double) -> Affine { Affine(a: x, d: y) }
    static func rotation(_ angle: Double) -> Affine { Affine(a: cos(angle), b: sin(angle), c: -sin(angle), d: cos(angle)) }

    func then(_ t: Affine) -> Affine {
        Affine(a: a * t.a + b * t.c, b: a * t.b + b * t.d, c: c * t.a + d * t.c, d: c * t.b + d * t.d,
               tx: tx * t.a + ty * t.c + t.tx, ty: tx * t.b + ty * t.d + t.ty)
    }

    func apply(_ x: Double, _ y: Double) -> (x: Double, y: Double) { (a * x + c * y + tx, b * x + d * y + ty) }

    func apply(_ p: CGPoint) -> CGPoint {
        let q = apply(Double(p.x), Double(p.y))
        return CGPoint(x: q.x, y: q.y)
    }

    var isStraight: Bool { abs(b) < 1e-9 && abs(c) < 1e-9 && a > 0 && d > 0 }
    var magnitude: Double { abs(a * d - b * c).squareRoot() }

    var inverse: Affine? {
        let k = a * d - b * c
        guard abs(k) > 1e-12 else { return nil }
        return Affine(a: d / k, b: -b / k, c: -c / k, d: a / k, tx: (c * ty - d * tx) / k, ty: (b * tx - a * ty) / k)
    }

    func bounds(_ r: CGRect) -> CGRect {
        if b == 0, c == 0, a >= 0, d >= 0, r.size.width >= 0, r.size.height >= 0 {
            let first = apply(r.origin), last = apply(CGPoint(x: r.maxX, y: r.maxY))
            if first.x.isFinite, first.y.isFinite, last.x.isFinite, last.y.isFinite {
                return CGRect(x: first.x, y: first.y, width: last.x - first.x, height: last.y - first.y)
            }
        }
        let p = apply(r.origin), q = apply(CGPoint(x: r.maxX, y: r.minY)), u = apply(CGPoint(x: r.minX, y: r.maxY)), v = apply(CGPoint(x: r.maxX, y: r.maxY))
        let left = min(p.x, q.x, u.x, v.x), top = min(p.y, q.y, u.y, v.y)
        return CGRect(x: left, y: top, width: max(p.x, q.x, u.x, v.x) - left, height: max(p.y, q.y, u.y, v.y) - top)
    }
}
