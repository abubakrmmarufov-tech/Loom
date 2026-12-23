import AppKit
import LoomCore

public enum LoomKeyframeGeometry {
    public static let matrixKey = "loom.kf.matrix"
    public static let maskKey = "loom.kf.maskRect"
    public static let maskName = "loom.kf.mask"
    public static let marker = "loom.kf.matrix"
    public static let serialKey = "loom.kf.serial"
    public static let startKey = "loom.kf.start"
    public static let vertices = 12
    public static var serial = 0

    public static func foldsOffset(_ k: LoomKeyframes, _ track: String) -> Bool {
        LoomKeyframeGeometryMath.foldsOffset(k, track)
    }

    public static func matrices(_ k: LoomKeyframes, model: CATransform3D) -> [CATransform3D]? {
        guard let frames = k.lists["matrix"], frames.count >= 2 else { return nil }
        let xs = foldsOffset(k, "x") ? k.values["x"] : nil
        let ys = foldsOffset(k, "y") ? k.values["y"] : nil
        return frames.enumerated().map { index, frame in
            var t = CATransform3DConcat(CATransform3D(loom: frame) ?? CATransform3DIdentity, model)
            let dx = CGFloat(xs?[index] ?? 0), dy = CGFloat(ys?[index] ?? 0)
            if dx != 0 || dy != 0 { t = CATransform3DConcat(t, CATransform3DMakeTranslation(dx, dy, 0)) }
            return t
        }
    }

    public static func rects(_ k: LoomKeyframes) -> [CGRect]? {
        LoomKeyframeGeometryMath.maskRects(k)
    }

    public static func maskPaths(_ k: LoomKeyframes, layer l: CALayer) -> [CGPath]? {
        guard let rects = rects(k) else { return nil }
        let poses = matrices(k, model: l.transform).flatMap { $0.count == rects.count ? $0 : nil }
        let bounds = l.bounds
        let anchor = CGPoint(x: bounds.minX + l.anchorPoint.x * bounds.width, y: bounds.minY + l.anchorPoint.y * bounds.height)
        return rects.enumerated().map { index, rect in
            path(polygon(rect, bounds: bounds, anchor: anchor, transform: poses?[index] ?? l.transform), origin: bounds.origin)
        }
    }

    public static func path(_ points: [CGPoint], origin: CGPoint) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: LoomKeyframeGeometryMath.paddedVertices(points, origin: origin, limit: vertices))
        path.closeSubpath()
        return path
    }

    public static func polygon(_ rect: CGRect, bounds: CGRect, anchor a: CGPoint, transform t: CATransform3D) -> [CGPoint] {
        let matrix = LoomPlanarMatrix(
            m11: Double(t.m11), m12: Double(t.m12), m14: Double(t.m14),
            m21: Double(t.m21), m22: Double(t.m22), m24: Double(t.m24),
            m41: Double(t.m41), m42: Double(t.m42), m44: Double(t.m44)
        )
        return LoomKeyframeGeometryMath.polygon(rect, bounds: bounds, anchor: a, matrix: matrix)
    }

    public static func clip(_ polygon: [CGPoint], to r: CGRect) -> [CGPoint] {
        LoomKeyframeGeometryMath.clip(polygon, to: r)
    }

    public static func mask(of layer: CALayer?) -> CAShapeLayer? {
        var link = layer?.mask
        while let current = link {
            if current.name == maskName { return current as? CAShapeLayer }
            link = current.mask
        }
        return nil
    }

    public static func attach(_ mask: CAShapeLayer, to layer: CALayer) {
        guard Self.mask(of: layer) !== mask else { return }
        var host = layer
        while let next = host.mask { host = next }
        host.mask = mask
    }

    @discardableResult
    public static func detachMask(from layer: CALayer?) -> CAShapeLayer? {
        var host = layer
        while let current = host, let next = current.mask {
            if next.name == maskName {
                current.mask = next.mask
                next.mask = nil
                return next as? CAShapeLayer
            }
            host = next
        }
        return nil
    }

    public static func install(_ paths: [CGPath], on l: CALayer, animation: CAAnimation) {
        let mask = mask(of: l) ?? CAShapeLayer()
        mask.name = maskName
        mask.fillColor = CGColor(gray: 0, alpha: 1)
        mask.frame = l.bounds
        mask.path = paths.last
        serial += 1
        mask.setValue(serial, forKey: serialKey)
        mask.setValue(CACurrentMediaTime(), forKey: startKey)
        attach(mask, to: l)
        mask.add(animation, forKey: maskKey)
    }

    public static func conjugated(_ m: CATransform3D, scale: CGSize, pivot: CGPoint) -> CATransform3D {
        let planar = LoomPlanarMatrix(
            m11: Double(m.m11), m12: Double(m.m12), m14: Double(m.m14),
            m21: Double(m.m21), m22: Double(m.m22), m24: Double(m.m24),
            m41: Double(m.m41), m42: Double(m.m42), m44: Double(m.m44)
        )
        let sx = scale.width == 0 ? 1 : scale.width, sy = scale.height == 0 ? 1 : scale.height
        let r = LoomKeyframeGeometryMath.conjugated(planar, pivot: pivot, scaleX: scale.width, scaleY: scale.height)
        return CATransform3D(
            m11: CGFloat(r.m11), m12: CGFloat(r.m12), m13: 0, m14: CGFloat(r.m14),
            m21: CGFloat(r.m21), m22: CGFloat(r.m22), m23: 0, m24: CGFloat(r.m24),
            m31: m.m31 * sx + m.m34 * pivot.x, m32: m.m32 * sy + m.m34 * pivot.y, m33: 1, m34: m.m34,
            m41: CGFloat(r.m41), m42: CGFloat(r.m42), m43: 0, m44: CGFloat(r.m44)
        )
    }

    public static func mirror(_ keyframes: CAKeyframeAnimation, source: CALayer, scale: CGSize, pivot: CGPoint) -> [(String, CAAnimation)] {
        guard let raw = keyframes.values else { return [] }
        let values = raw.compactMap { ($0 as? NSValue)?.caTransform3DValue }
        guard values.count == raw.count, !values.isEmpty else { return [] }
        let inverse = CATransform3DInvert(source.transform)
        keyframes.values = values.map { NSValue(caTransform3D: conjugated(CATransform3DConcat(inverse, $0), scale: scale, pivot: pivot)) }
        keyframes.isAdditive = true
        return [("", keyframes)]
    }

    package static func syncMask(from element: Element, to view: NSView, rootFlipped: Bool, detached: CAShapeLayer?) {
        guard let mask = mask(of: element.appKitLayer), let layer = view.layer else { return }
        syncMask(from: mask, to: layer, flips: view.isFlipped != rootFlipped, detached: detached)
    }

    public static func syncMask(from sourceMask: CAShapeLayer, to layer: CALayer, flips: Bool, detached: CAShapeLayer?) {
        let serial = sourceMask.value(forKey: serialKey) as? Int
        if let detached, detached.value(forKey: serialKey) as? Int == serial, detached.bounds.size == layer.bounds.size {
            attach(detached, to: layer)
            return
        }
        let mask = detached ?? CAShapeLayer()
        mask.removeAllAnimations()
        mask.name = maskName
        mask.fillColor = CGColor(gray: 0, alpha: 1)
        mask.frame = layer.bounds
        mask.setValue(serial, forKey: serialKey)
        var flip = CGAffineTransform.identity
        if flips { flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: layer.bounds.height) }
        func placed(_ path: CGPath?) -> CGPath? { path.flatMap { $0.copy(using: &flip) } }
        mask.path = placed(sourceMask.path)
        if let animation = sourceMask.animation(forKey: maskKey)?.copy() as? CAKeyframeAnimation {
            animation.values = animation.values?.compactMap { value in CFGetTypeID(value as CFTypeRef) == CGPath.typeID ? placed(value as! CGPath) : nil }
            animation.delegate = nil
            if animation.beginTime != 0 {
                animation.beginTime = mask.convertTime(sourceMask.convertTime(animation.beginTime, to: nil), from: nil)
            } else if let start = sourceMask.value(forKey: startKey) as? CFTimeInterval {
                animation.beginTime = mask.convertTime(start, from: nil)
                animation.fillMode = .backwards
            }
            mask.add(animation, forKey: maskKey)
        }
        attach(mask, to: layer)
    }
}
