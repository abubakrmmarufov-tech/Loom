@_exported import Foundation

public struct LoomPoint: Hashable, Sendable {
    public var x, y: CGFloat

    @inlinable public init(x: CGFloat = 0, y: CGFloat = 0) {
        self.x = x
        self.y = y
    }

    public static let zero = LoomPoint()

    @inlinable public func applying(_ t: LoomTransform) -> LoomPoint {
        LoomPoint(x: t.a * x + t.c * y + t.tx, y: t.b * x + t.d * y + t.ty)
    }
}

public struct LoomSize: Hashable, Sendable {
    public var width, height: CGFloat

    @inlinable public init(width: CGFloat = 0, height: CGFloat = 0) {
        self.width = width
        self.height = height
    }

    public static let zero = LoomSize()

    @inlinable public func applying(_ t: LoomTransform) -> LoomSize {
        LoomSize(width: t.a * width + t.c * height, height: t.b * width + t.d * height)
    }
}

public struct LoomRect: Hashable, Sendable {
    public var origin: LoomPoint
    public var size: LoomSize

    @inlinable public init(origin: LoomPoint = .zero, size: LoomSize = .zero) {
        self.origin = origin
        self.size = size
    }

    @inlinable public init(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
        self.init(origin: LoomPoint(x: x, y: y), size: LoomSize(width: width, height: height))
    }

    public static let zero = LoomRect()
    public static let null = LoomRect(origin: LoomPoint(x: .infinity, y: .infinity))

    @inlinable public var isNull: Bool { origin.x == .infinity || origin.y == .infinity }
    @inlinable public var isEmpty: Bool { isNull || size.width == 0 || size.height == 0 }
    @inlinable public var width: CGFloat { abs(size.width) }
    @inlinable public var height: CGFloat { abs(size.height) }
    @inlinable public var minX: CGFloat { origin.x + min(0, size.width) }
    @inlinable public var minY: CGFloat { origin.y + min(0, size.height) }
    @inlinable public var midX: CGFloat { origin.x + size.width / 2 }
    @inlinable public var midY: CGFloat { origin.y + size.height / 2 }
    @inlinable public var maxX: CGFloat { origin.x + max(0, size.width) }
    @inlinable public var maxY: CGFloat { origin.y + max(0, size.height) }

    @inlinable public func contains(_ point: LoomPoint) -> Bool {
        point.x >= minX && point.x < maxX && point.y >= minY && point.y < maxY
    }

    @inlinable public func insetBy(dx: CGFloat, dy: CGFloat) -> LoomRect {
        guard !isNull, width >= 2 * dx, height >= 2 * dy else { return .null }
        return LoomRect(x: minX + dx, y: minY + dy, width: width - 2 * dx, height: height - 2 * dy)
    }

    @inlinable public func offsetBy(dx: CGFloat, dy: CGFloat) -> LoomRect {
        LoomRect(x: origin.x + dx, y: origin.y + dy, width: size.width, height: size.height)
    }

    @inlinable public func applying(_ t: LoomTransform) -> LoomRect {
        if t.isIdentity || isNull { return self }
        let a = origin.applying(t)
        let b = LoomPoint(x: origin.x + size.width, y: origin.y).applying(t)
        let c = LoomPoint(x: origin.x, y: origin.y + size.height).applying(t)
        let d = LoomPoint(x: origin.x + size.width, y: origin.y + size.height).applying(t)
        let left = min(a.x, b.x, c.x, d.x)
        let top = min(a.y, b.y, c.y, d.y)
        return LoomRect(x: left, y: top, width: max(a.x, b.x, c.x, d.x) - left, height: max(a.y, b.y, c.y, d.y) - top)
    }
}

public struct LoomTransform: Hashable, Sendable {
    public var a: CGFloat
    public var b: CGFloat
    public var c: CGFloat
    public var d: CGFloat
    public var tx: CGFloat
    public var ty: CGFloat

    @inlinable public init(a: CGFloat, b: CGFloat, c: CGFloat, d: CGFloat, tx: CGFloat, ty: CGFloat) {
        self.a = a
        self.b = b
        self.c = c
        self.d = d
        self.tx = tx
        self.ty = ty
    }

    @inlinable public init() {
        self.init(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)
    }

    public static let identity = LoomTransform()

    @inlinable public init(translationX x: CGFloat, y: CGFloat) {
        self.init(a: 1, b: 0, c: 0, d: 1, tx: x, ty: y)
    }

    @inlinable public init(scaleX x: CGFloat, y: CGFloat) {
        self.init(a: x, b: 0, c: 0, d: y, tx: 0, ty: 0)
    }

    @inlinable public init(rotationAngle angle: CGFloat) {
        let sine = CGFloat(sin(Double(angle)))
        let cosine = CGFloat(cos(Double(angle)))
        self.init(a: cosine, b: sine, c: -sine, d: cosine, tx: 0, ty: 0)
    }

    @inlinable public var isIdentity: Bool { self == .identity }

    @inlinable public func concatenating(_ t: LoomTransform) -> LoomTransform {
        LoomTransform(
            a: a * t.a + b * t.c,
            b: a * t.b + b * t.d,
            c: c * t.a + d * t.c,
            d: c * t.b + d * t.d,
            tx: tx * t.a + ty * t.c + t.tx,
            ty: tx * t.b + ty * t.d + t.ty)
    }

    @inlinable public func translatedBy(x: CGFloat, y: CGFloat) -> LoomTransform {
        LoomTransform(translationX: x, y: y).concatenating(self)
    }

    @inlinable public func scaledBy(x: CGFloat, y: CGFloat) -> LoomTransform {
        LoomTransform(scaleX: x, y: y).concatenating(self)
    }

    @inlinable public func rotated(by angle: CGFloat) -> LoomTransform {
        LoomTransform(rotationAngle: angle).concatenating(self)
    }

    @inlinable public func inverted() -> LoomTransform {
        let determinant = a * d - b * c
        if !determinant.isNormal {
            let scale = max(abs(a), abs(b), abs(c), abs(d)).binade
            guard scale > 0, scale.isFinite else { return self }
            let aa = a / scale, bb = b / scale, cc = c / scale, dd = d / scale
            let det = aa * dd - bb * cc
            guard det != 0, det.isFinite else { return self }
            let ia = dd / det / scale, ib = -bb / det / scale
            let ic = -cc / det / scale, id = aa / det / scale
            return LoomTransform(a: ia, b: ib, c: ic, d: id,
                                 tx: -(ia * tx + ic * ty), ty: -(ib * tx + id * ty))
        }
        let ia = d / determinant, ib = -b / determinant
        let ic = -c / determinant, id = a / determinant
        func translation(_ numerator: CGFloat, _ first: CGFloat, _ second: CGFloat) -> CGFloat {
            if !numerator.isFinite && tx.isFinite && ty.isFinite {
                let result = -(first * tx + second * ty)
                if result.isFinite { return result }
            }
            return numerator / determinant
        }
        return LoomTransform(a: ia, b: ib, c: ic, d: id,
                             tx: translation(c * ty - d * tx, ia, ic), ty: translation(b * tx - a * ty, ib, id))
    }
}
