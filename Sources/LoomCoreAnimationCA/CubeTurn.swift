import LoomCoreAnimation
import LoomGeometry
import QuartzCore

package enum LoomCubeTurn {
    package static let key = "loom.cube"
    package static let fadeKey = "loom.cubeFade"
    package static let samples = 60
    package static let duration = 0.25

    package static func place(_ layer: CALayer, transform: LoomTransform3D, opacity: Float) {
        let transform = CATransform3D(transform)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if !CATransform3DEqualToTransform(layer.transform, transform) { layer.transform = transform }
        if layer.opacity != opacity { layer.opacity = opacity }
        CATransaction.commit()
    }

    package static func settle(_ layer: CALayer, from: CGFloat, to: CGFloat, fade: (from: Float, to: Float), pose: (CGFloat) -> LoomTransform3D) {
        layer.add(turn(from: from, to: to, pose: pose), forKey: key)
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = fade.from
        opacity.toValue = fade.to
        opacity.duration = duration
        opacity.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(opacity, forKey: fadeKey)
    }

    package static func cancel(_ layer: CALayer) {
        layer.removeAnimation(forKey: key)
        layer.removeAnimation(forKey: fadeKey)
    }

    package static func end(_ layer: CALayer) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cancel(layer)
        layer.transform = CATransform3DIdentity
        layer.opacity = 1
        CATransaction.commit()
    }

    private static func turn(from: CGFloat, to: CGFloat, pose: (CGFloat) -> LoomTransform3D) -> CAKeyframeAnimation {
        let turn = CAKeyframeAnimation(keyPath: "transform")
        turn.values = (0..<samples).map { step in
            let time = (Double(step) + 0.5) / Double(samples)
            return NSValue(caTransform3D: CATransform3D(pose(from + (to - from) * CGFloat(LoomResidualCurve.bezier(time, 0.42, 0, 0.58, 1)))))
        }
        turn.keyTimes = (0...samples).map { NSNumber(value: Double($0) / Double(samples)) }
        turn.calculationMode = .discrete
        turn.duration = duration
        return turn
    }
}
