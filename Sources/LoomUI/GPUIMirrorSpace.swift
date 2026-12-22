#if (DEBUG || LOOM_BENCH) && os(macOS)
import AppKit

struct GPUIMirrorSpace {
    var local = CGAffineTransform.identity
    var surface = CGAffineTransform.identity
    var clip: CGRect
    var flipped = true
    var projection: (matrix: CATransform3D, base: CGAffineTransform)?

    var upright: CGAffineTransform {
        flipped ? local : CGAffineTransform(a: local.a, b: local.b, c: -local.c, d: -local.d, tx: local.tx, ty: local.ty)
    }

    var scale: CGFloat { abs(local.a) }

    static func isAligned(_ upright: CGAffineTransform) -> Bool {
        let tolerance = 1e-7 * (abs(upright.a) + abs(upright.d))
        return upright.a > 0 && upright.d > 0 && abs(upright.b) <= tolerance && abs(upright.c) <= tolerance
    }

    func rect(_ value: CGRect) -> CGRect {
        guard local.b == 0, local.c == 0 else { return value.applying(local) }
        let width = value.size.width * local.a, height = value.size.height * local.d
        let x = value.origin.x * local.a + local.tx, y = value.origin.y * local.d + local.ty
        return CGRect(x: min(x, x + width), y: min(y, y + height), width: abs(width), height: abs(height))
    }

    func radii(_ radius: CGFloat, corners: CACornerMask, size: CGSize) -> GPUIRadii {
        guard radius > 0 else { return .zero }
        let value = Float(min(radius, size.width / 2, size.height / 2) * scale)
        let top: (CACornerMask, CACornerMask) = flipped ? (.layerMinXMinYCorner, .layerMaxXMinYCorner) : (.layerMinXMaxYCorner, .layerMaxXMaxYCorner)
        let bottom: (CACornerMask, CACornerMask) = flipped ? (.layerMinXMaxYCorner, .layerMaxXMaxYCorner) : (.layerMinXMinYCorner, .layerMaxXMinYCorner)
        return GPUIRadii(topLeft: corners.contains(top.0) ? value : 0, topRight: corners.contains(top.1) ? value : 0,
                         bottomRight: corners.contains(bottom.1) ? value : 0, bottomLeft: corners.contains(bottom.0) ? value : 0)
    }

    func pushed() -> (transform: CGAffineTransform, space: GPUIMirrorSpace)? {
        let transform = upright
        guard abs(transform.a * transform.d - transform.b * transform.c) > 1e-9 else { return nil }
        var next = self
        next.local = CGAffineTransform(a: 1, b: 0, c: 0, d: flipped ? 1 : -1, tx: 0, ty: 0)
        next.surface = transform.concatenating(surface)
        next.clip = clip.applying(transform.inverted())
        return (transform, next)
    }

    func child(_ layer: CALayer, of parent: CALayer, bounds: CGRect? = nil, anchor: CGPoint? = nil, isTransform: Bool? = nil,
               sublayerTransform: CATransform3D? = nil, sublayerTransformIsIdentity: Bool? = nil) -> (space: GPUIMirrorSpace, facesAway: Bool) {
        var next = self
        next.projection = nil
        let bounds = bounds ?? layer.bounds
        let anchor = anchor ?? layer.anchorPoint
        let position = layer.position
        let flips = layer.isGeometryFlipped
        next.flipped = flipped != flips
        let transform = layer.transform
        let transformLayer = isTransform ?? (layer is CATransformLayer)
        let sublayersIdentity: Bool
        let sublayers: CATransform3D
        if let known = sublayerTransformIsIdentity, known {
            sublayersIdentity = true
            sublayers = CATransform3DIdentity
        } else {
            sublayers = sublayerTransform ?? parent.sublayerTransform
            sublayersIdentity = sublayerTransformIsIdentity ?? CATransform3DIsIdentity(sublayers)
        }
        let pivot = CGPoint(x: bounds.origin.x + anchor.x * bounds.size.width, y: bounds.origin.y + anchor.y * bounds.size.height)
        let plain = sublayersIdentity && projection == nil && !transformLayer
        if plain, CATransform3DIsIdentity(transform) {
            let dx = position.x - pivot.x, dy = position.y - pivot.y
            if flips {
                let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 2 * bounds.origin.y + bounds.size.height)
                next.local = flip.concatenating(CGAffineTransform(translationX: dx, y: dy)).concatenating(local)
            } else {
                next.local = local
                next.local.tx += dx * local.a + dy * local.c
                next.local.ty += dx * local.b + dy * local.d
            }
            return (next, false)
        }
        let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 2 * bounds.origin.y + bounds.size.height)
        if plain, CATransform3DIsAffine(transform) {
            var matrix = CGAffineTransform(a: transform.m11, b: transform.m12, c: transform.m21, d: transform.m22, tx: transform.m41, ty: transform.m42)
            matrix = CGAffineTransform(translationX: -pivot.x, y: -pivot.y).concatenating(matrix)
                .concatenating(CGAffineTransform(translationX: position.x, y: position.y))
            if flips { matrix = flip.concatenating(matrix) }
            next.local = matrix.concatenating(local)
            return (next, false)
        }
        var full = CATransform3DConcat(CATransform3DMakeTranslation(-pivot.x, -pivot.y, -layer.anchorPointZ), transform)
        full = CATransform3DConcat(full, CATransform3DMakeTranslation(position.x, position.y, layer.zPosition))
        if flips { full = CATransform3DConcat(CATransform3DMakeAffineTransform(flip), full) }
        if !sublayersIdentity {
            let area = parent.bounds
            let center = CGPoint(x: area.origin.x + parent.anchorPoint.x * area.size.width, y: area.origin.y + parent.anchorPoint.y * area.size.height)
            full = CATransform3DConcat(full, CATransform3DMakeTranslation(-center.x, -center.y, -parent.anchorPointZ))
            full = CATransform3DConcat(full, sublayers)
            full = CATransform3DConcat(full, CATransform3DMakeTranslation(center.x, center.y, parent.anchorPointZ))
        }
        if let projection { full = CATransform3DConcat(full, projection.matrix) }
        let base = projection?.base ?? local
        if transformLayer { next.projection = (full, base) }
        next.local = Self.flattened(full, around: CGPoint(x: bounds.midX, y: bounds.midY)).concatenating(base)
        let facesAway = !layer.isDoubleSided && Self.facesAway(full)
        return (next, facesAway)
    }

    static func flattened(_ m: CATransform3D, around point: CGPoint) -> CGAffineTransform {
        let w = m.m14 * point.x + m.m24 * point.y + m.m44
        guard m.m14 != 0 || m.m24 != 0 || m.m44 != 1, abs(w) > 1e-9 else {
            return CGAffineTransform(a: m.m11, b: m.m12, c: m.m21, d: m.m22, tx: m.m41, ty: m.m42)
        }
        let x = (m.m11 * point.x + m.m21 * point.y + m.m41) / w
        let y = (m.m12 * point.x + m.m22 * point.y + m.m42) / w
        let a = (m.m11 - x * m.m14) / w, b = (m.m12 - y * m.m14) / w
        let c = (m.m21 - x * m.m24) / w, d = (m.m22 - y * m.m24) / w
        return CGAffineTransform(a: a, b: b, c: c, d: d, tx: x - a * point.x - c * point.y, ty: y - b * point.x - d * point.y)
    }

    static func facesAway(_ m: CATransform3D) -> Bool {
        let normal = m.m11 * m.m22 - m.m12 * m.m21
        let determinant = m.m11 * (m.m22 * m.m33 - m.m23 * m.m32) - m.m12 * (m.m21 * m.m33 - m.m23 * m.m31) + m.m13 * (m.m21 * m.m32 - m.m22 * m.m31)
        return normal * (determinant < 0 ? -1 : 1) < 0
    }
}
#endif
