import LoomCore
import LoomGeometry
import QuartzCore

public final class LoomAnimationCompletion: NSObject, CAAnimationDelegate {
    private var completion: ((Bool) -> Void)?

    public init(_ completion: @escaping (Bool) -> Void) { self.completion = completion }

    public func animationDidStop(_ anim: CAAnimation, finished flag: Bool) {
        let done = completion
        completion = nil
        done?(flag)
    }
}

public extension LoomTiming {
    var function: CAMediaTimingFunction {
        switch self {
        case .named("linear"): return CAMediaTimingFunction(name: .linear)
        case .named("easeIn"): return CAMediaTimingFunction(name: .easeIn)
        case .named("easeOut"): return CAMediaTimingFunction(name: .easeOut)
        case .named("easeInOut"): return CAMediaTimingFunction(name: .easeInEaseOut)
        case .named: return CAMediaTimingFunction(name: .default)
        case let .bezier(a, b, c, d): return CAMediaTimingFunction(controlPoints: Float(a), Float(b), Float(c), Float(d))
        }
    }
}

public enum LoomWallpaperFrame {
    public static func set(_ layer: CALayer, _ frame: CGRect, curve: LoomCurve?) {
        guard layer.frame != frame else { return }
        guard let curve, layer.bounds.width > 0, layer.bounds.height > 0 else {
            layer.frame = frame
            return
        }
        let presented = layer.animation(forKey: "position") != nil || layer.animation(forKey: "bounds") != nil ? (layer.presentation() ?? layer) : layer
        let position = presented.position
        let bounds = presented.bounds
        layer.frame = frame
        if position != layer.position { layer.add(curve.animation(keyPath: "position", from: NSValue(point: position)), forKey: "position") }
        if bounds.size != layer.bounds.size { layer.add(curve.animation(keyPath: "bounds", from: NSValue(rect: bounds)), forKey: "bounds") }
    }
}

public struct LoomKeyframeTiming {
    private let plan: LoomSegmentCurves<CAMediaTimingFunction>

    public init(_ frames: LoomKeyframes) {
        plan = LoomSegmentCurves(frames) { $0.function }
    }

    public func functions(for track: String?, values: Int) -> [CAMediaTimingFunction] {
        plan.expanded(for: track, values: values)
    }
}

extension LoomCurve {
    public func timingFunction(_ name: String) -> CAMediaTimingFunction { LoomTiming.named(name).function }

    public static func timingFunction(_ t: LoomTiming) -> CAMediaTimingFunction { t.function }

    public func animation(keyPath: String, from: Any?, to: Any? = nil, additive: Bool = false) -> CAAnimation {
        let a: CABasicAnimation
        switch kind {
        case let .spring(mass, stiffness, damping, springDuration):
            let s = CASpringAnimation(keyPath: keyPath)
            s.mass = CGFloat(mass)
            s.stiffness = CGFloat(stiffness)
            s.damping = CGFloat(damping)
            if springDuration > 0 {
                s.duration = springDuration
                s.speed = Float(springDuration / duration)
                s.timingFunction = timingFunction("linear")
            } else {
                s.duration = s.settlingDuration
            }
            a = s
        case let .timing(name):
            a = CABasicAnimation(keyPath: keyPath)
            a.duration = duration
            a.timingFunction = timingFunction(name)
        case let .bezier(x1, y1, x2, y2):
            a = CABasicAnimation(keyPath: keyPath)
            a.duration = duration
            a.timingFunction = CAMediaTimingFunction(controlPoints: Float(x1), Float(y1), Float(x2), Float(y2))
        }
        a.fromValue = from
        if let to = to { a.toValue = to }
        if additive { a.isAdditive = true }
        return delay > 0 ? LoomCurve.afterCommit(a, delay: delay) : a
    }

    public static func afterCommit(_ a: CAAnimation, delay: Double, layer: CALayer? = nil) -> CAAnimation {
        let total = delay + a.duration * (a.autoreverses ? 2 : 1) * Double(max(1, a.repeatCount)) / Double(a.speed)
        guard total.isFinite, total < 86_400 else {
            a.beginTime = (layer?.convertTime(CACurrentMediaTime(), from: nil) ?? CACurrentMediaTime()) + delay
            a.fillMode = .backwards
            return a
        }
        a.beginTime = delay
        a.fillMode = .backwards
        let group = CAAnimationGroup()
        group.animations = [a]
        group.duration = total
        return group
    }
}

public extension CATransform3D {
    init(_ t: LoomTransform3D) {
        self.init(m11: t.m11, m12: t.m12, m13: t.m13, m14: t.m14, m21: t.m21, m22: t.m22, m23: t.m23, m24: t.m24,
                  m31: t.m31, m32: t.m32, m33: t.m33, m34: t.m34, m41: t.m41, m42: t.m42, m43: t.m43, m44: t.m44)
    }

    init?(loom v: Value) {
        guard let transform = LoomTransform3D(loom: v) else { return nil }
        self.init(transform)
    }
}

public enum LoomBlobLayers {
    private static let noActions: [String: CAAction] = ["position": NSNull(), "bounds": NSNull(), "path": NSNull(), "transform": NSNull(), "fillColor": NSNull(), "hidden": NSNull(), "onOrderIn": NSNull(), "onOrderOut": NSNull(), "sublayers": NSNull()]
    private static let easeOut = CAMediaTimingFunction(name: .easeOut)
    private static let linear = CAMediaTimingFunction(name: .linear)

    public static func prepareContainer(_ layer: CALayer) {
        layer.anchorPoint = .zero
        layer.actions = noActions
    }

    public static func makeShape() -> CAShapeLayer {
        let shape = CAShapeLayer()
        shape.actions = noActions
        shape.strokeColor = nil
        return shape
    }

    public static func setScale(_ scale: CGFloat, on shape: CAShapeLayer) {
        shape.transform = CATransform3DMakeScale(scale, scale, 1)
    }

    public static func morph(on shape: CAShapeLayer, paths: [CGPath], begin: Double?, duration: Double) -> CAKeyframeAnimation {
        let a = CAKeyframeAnimation(keyPath: "path")
        a.values = paths
        a.calculationMode = .linear
        a.timingFunction = easeOut
        a.duration = duration
        if let begin { a.beginTime = shape.convertTime(begin, from: nil) }
        a.fillMode = .both
        a.isRemovedOnCompletion = true
        return a
    }

    public static func animateLevel(
        on shape: CAShapeLayer,
        key: String,
        scales: [CGFloat],
        timings: [CAMediaTimingFunction],
        duration: Double,
        target: CGFloat
    ) {
        let anim = CAKeyframeAnimation(keyPath: "transform.scale")
        anim.values = scales.map { NSNumber(value: Double($0)) }
        anim.timingFunctions = timings
        anim.calculationMode = .linear
        anim.duration = duration
        anim.fillMode = .both
        anim.isRemovedOnCompletion = true
        setScale(target, on: shape)
        shape.add(anim, forKey: key)
    }

    public static func settlingDuration(mass: CGFloat, stiffness: CGFloat, damping: CGFloat) -> Double {
        let a = CASpringAnimation()
        a.mass = mass
        a.stiffness = stiffness
        a.damping = damping
        return a.settlingDuration
    }

    public static func animateSpring(
        on layer: CALayer,
        mass: CGFloat,
        stiffness: CGFloat,
        damping: CGFloat,
        duration: Double,
        playback: Double,
        from: LoomTransform3D,
        to: LoomTransform3D,
        removeOnCompletion: Bool
    ) {
        let a = CASpringAnimation(keyPath: "transform")
        a.mass = mass
        a.stiffness = stiffness
        a.damping = damping
        a.duration = duration
        a.initialVelocity = 0
        a.timingFunction = linear
        a.fromValue = NSValue(caTransform3D: CATransform3D(from))
        a.toValue = NSValue(caTransform3D: CATransform3D(to))
        a.isRemovedOnCompletion = removeOnCompletion
        a.fillMode = .forwards
        a.speed = Float(a.duration / playback)
        layer.add(a, forKey: "transform")
    }
}

public typealias LoomPluginLayer = CALayer
public typealias LoomPluginTransform = CATransform3D

public enum LoomPluginLayerPose {
    public static let identity: CATransform3D = CATransform3DIdentity

    public static func isIdentity(_ transform: CATransform3D) -> Bool {
        CATransform3DIsIdentity(transform)
    }

    public static func apply(_ transform: CATransform3D, to object: AnyObject?) {
        guard let layer = object as? CALayer else { return }
        if !CATransform3DEqualToTransform(layer.transform, transform) {
            layer.transform = transform
        }
    }
}

public extension LoomTransform3D {
    init(_ t: CATransform3D) {
        self.init(m11: t.m11, m12: t.m12, m13: t.m13, m14: t.m14, m21: t.m21, m22: t.m22, m23: t.m23, m24: t.m24,
                  m31: t.m31, m32: t.m32, m33: t.m33, m34: t.m34, m41: t.m41, m42: t.m42, m43: t.m43, m44: t.m44)
    }
}
