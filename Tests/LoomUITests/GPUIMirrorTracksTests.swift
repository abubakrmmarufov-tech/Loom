#if DEBUG && os(macOS)
import AppKit
import XCTest
@testable import LoomUI

final class GPUIMirrorTracksTests: XCTestCase {
    private let host = CALayer()
    private var renderer: CARenderer?

    override func setUpWithError() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 8, height: 8, mipmapped: false)
        descriptor.usage = [.renderTarget]
        renderer = CARenderer(mtlTexture: try XCTUnwrap(device.makeTexture(descriptor: descriptor)))
        host.speed = 0
        host.timeOffset = 100
        renderer?.layer = host
    }

    override func tearDown() { renderer?.layer = nil }

    private func basic(_ path: String, _ from: Any?, _ to: Any?, _ timing: CAMediaTimingFunctionName? = nil) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: path)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = 1
        animation.timingFunction = timing.map(CAMediaTimingFunction.init(name:))
        return animation
    }

    private func spring(_ path: String, _ from: Any?, _ to: Any?, damping: CGFloat, velocity: CGFloat = 0) -> CASpringAnimation {
        let animation = CASpringAnimation(keyPath: path)
        animation.fromValue = from
        animation.toValue = to
        animation.mass = 1
        animation.stiffness = 180
        animation.damping = damping
        animation.initialVelocity = velocity
        animation.duration = animation.settlingDuration
        return animation
    }

    private func frames(_ path: String, _ values: [Any], times: [NSNumber]? = nil) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: path)
        animation.values = values
        animation.keyTimes = times
        animation.duration = 1
        return animation
    }

    private func check(_ name: String, isSupported: Bool = true, transform: CATransform3D = CATransform3DIdentity, _ animations: [CAAnimation], line: UInt = #line) throws {
        let layer = CALayer()
        layer.delegate = LoomActionlessDelegate.shared
        layer.frame = CGRect(x: 10, y: 20, width: 60, height: 40)
        layer.cornerRadius = 4
        layer.opacity = 0.8
        layer.transform = transform
        host.timeOffset = 100
        host.addSublayer(layer)
        for (index, animation) in animations.enumerated() {
            if animation.beginTime == 0 { animation.beginTime = 100 }
            layer.add(animation, forKey: "\(index)")
        }
        CATransaction.flush()
        let own = GPUILayerGeometry(layer, isTransformLayer: false)
        let made = GPUILayerTracks(layer, model: own)
        XCTAssertEqual(made != nil, isSupported, name, line: line)
        guard let tracks = made else { return }
        for step in 0 ..< 24 {
            let time = 100 + Double(step) * 0.0913
            host.timeOffset = time
            CATransaction.flush()
            var sample = GPUIAnimated(own, opacity: layer.opacity, cornerRadius: layer.cornerRadius)
            guard !(layer.animationKeys() ?? []).isEmpty, tracks.apply(at: layer.convertTime(CACurrentMediaTime(), from: nil), to: &sample) else { break }
            let shown = try XCTUnwrap(layer.presentation())
            let transform = sample.transform
            let pairs: [(String, CGFloat, CGFloat)] = [
                ("x", sample.position.x, shown.position.x), ("y", sample.position.y, shown.position.y),
                ("left", sample.bounds.minX, shown.bounds.minX), ("top", sample.bounds.minY, shown.bounds.minY),
                ("width", sample.bounds.width, shown.bounds.width), ("height", sample.bounds.height, shown.bounds.height),
                ("opacity", CGFloat(sample.opacity), CGFloat(shown.opacity)), ("radius", CGFloat(sample.cornerRadius), shown.cornerRadius),
                ("m11", transform.m11, shown.transform.m11), ("m12", transform.m12, shown.transform.m12),
                ("m21", transform.m21, shown.transform.m21), ("m22", transform.m22, shown.transform.m22),
                ("m41", transform.m41, shown.transform.m41), ("m42", transform.m42, shown.transform.m42),
            ]
            for (part, value, expected) in pairs {
                XCTAssertEqual(value, expected, accuracy: 0.002, "\(name) \(part) at \(time - 100)", line: line)
            }
        }
        layer.removeFromSuperlayer()
    }

    func testTracksMatchCoreAnimation() throws {
        let from = NSValue(point: CGPoint(x: 5, y: 90)), to = NSValue(point: CGPoint(x: 70, y: 10))
        let small = NSValue(caTransform3D: CATransform3DMakeScale(0.4, 0.6, 1)), whole = NSValue(caTransform3D: CATransform3DIdentity)
        for timing in [nil, CAMediaTimingFunctionName.easeIn, .easeOut, .easeInEaseOut, .default] {
            try check("opacity", [basic("opacity", 0, 1, timing)])
            try check("position", [basic("position", from, to, timing)])
        }
        try check("model ends", [basic("position", from, nil, .easeOut)])
        try check("model starts", [basic("transform.rotation.z", nil, 6.28)])
        try check("sides", [basic("position.x", 5, 50), basic("bounds.size.width", 5, 90), basic("cornerRadius", 0, 12)])
        try check("bounds", [basic("bounds", NSValue(rect: CGRect(x: 1, y: 2, width: 3, height: 4)), NSValue(rect: CGRect(x: 9, y: 8, width: 70, height: 60)))])
        try check("scale", [basic("transform.scale", 0.3, 1), basic("transform.translation.y", 12, 0), basic("transform.translation.x", -7, 3)])
        try check("matrix", [basic("transform", small, whole, .easeInEaseOut)])
        let placed = CATransform3DTranslate(CATransform3DMakeScale(0.5, 0.7, 1), 6, 9, 0)
        try check("matrix on a scaled layer", transform: placed, [basic("transform", small, whole), basic("opacity", 0, 1)])
        try check("matrix to the model", transform: placed, [basic("transform", small, nil)])
        try check("faded scaled layer", transform: placed, [basic("opacity", 0, 1)])
        try check("blur", [basic("filters.gaussianBlur.inputRadius", 0, 8), basic("opacity", 0, 1)])
        try check("bouncy", [spring("position", from, to, damping: 10), spring("transform", small, whole, damping: 14)])
        try check("critical", [spring("transform.scale", 0.2, 1, damping: 2 * CGFloat(180).squareRoot())])
        try check("fast", [spring("position.y", 4, 40, damping: 18, velocity: 6)])
        try check("keys", [frames("opacity", [0, 1, 0.3, 0.8]), frames("transform.scale", [1, 0.5, 1.4], times: [0, 0.2, 1])])
        try check("pop", [frames("transform.scale", [1, 1.5, 0.9, 1]), frames("transform.rotation", [0, -0.24, 0.17, 0])])
        try check("pop turned first", [frames("transform.rotation.z", [0, 2.9, -2.8]), frames("transform.scale", [0.2, 1.5, 1])])
        let steps = frames("position", [from, to, from])
        steps.calculationMode = .discrete
        try check("steps", [steps])
        let eased = frames("position.x", [0, 50, 20])
        eased.timingFunctions = [CAMediaTimingFunction(name: .easeIn), CAMediaTimingFunction(name: .easeOut)]
        try check("eased keys", [eased])
        let added = basic("position", from, NSValue(point: .zero), .easeOut)
        added.isAdditive = true
        let also = basic("position.y", 30, 0)
        also.isAdditive = true
        try check("additive", [added, also])
        let late = basic("opacity", 0, 1)
        late.beginTime = 100.4
        try check("late", [late])
        let held = basic("opacity", 0, 1)
        held.beginTime = 100.4
        held.fillMode = .both
        held.isRemovedOnCompletion = false
        try check("held", [held])
        let turned = basic("position.x", 0, 40)
        turned.autoreverses = true
        turned.repeatCount = 3
        turned.duration = 0.3
        turned.speed = 1.3
        turned.timeOffset = 0.1
        try check("repeats", [turned])
        let group = CAAnimationGroup()
        let second = basic("transform.scale", 0.5, 1, .easeOut)
        second.beginTime = 0.3
        second.duration = 0.4
        second.fillMode = .both
        group.animations = [basic("opacity", 0, 1), second]
        group.duration = 1
        try check("group", [group])
    }

    func testUnusualAnimationsAreLeftToCoreAnimation() throws {
        let small = NSValue(caTransform3D: CATransform3DMakeScale(0.4, 0.6, 1))
        try check("color", isSupported: false, [basic("backgroundColor", CGColor(gray: 0, alpha: 1), CGColor(gray: 1, alpha: 1))])
        try check("turned matrix", isSupported: false, [basic("transform", NSValue(caTransform3D: CATransform3DMakeRotation(1, 0, 0, 1)), NSValue(caTransform3D: CATransform3DIdentity))])
        let path = CAKeyframeAnimation(keyPath: "position")
        path.path = CGPath(rect: CGRect(x: 0, y: 0, width: 30, height: 30), transform: nil)
        path.duration = 1
        try check("path", isSupported: false, [path])
        try check("stretched turn", isSupported: false, [basic("transform.scale.x", 0.5, 1), basic("transform.rotation", 0, 1)])
        try check("scale on a scaled layer", isSupported: false, transform: small.caTransform3DValue, [basic("transform.scale", 0.5, 1)])
        try check("transition", isSupported: false, [CATransition()])
        try check("overdamped", isSupported: false, [spring("opacity", 0, 1, damping: 90)])
    }
}
#endif
