import Foundation
import LoomCoreAnimation
import QuartzCore

public enum LoomPlainLayer {
    public static func make() -> CALayer { CALayer() }
}

public enum LoomColorPickerPart {
    private static let noActions: [String: CAAction] = ["position": NSNull(), "bounds": NSNull(), "frame": NSNull(), "contents": NSNull(), "contentsScale": NSNull(), "opacity": NSNull(), "backgroundColor": NSNull(), "sublayers": NSNull(), "hidden": NSNull(), "onOrderIn": NSNull(), "onOrderOut": NSNull()]

    public static func make() -> CALayer {
        let layer = CALayer()
        layer.actions = noActions
        layer.anchorPoint = .zero
        return layer
    }
}

open class LoomActionlessLayer: CALayer {
    public override func action(forKey event: String) -> CAAction? { NSNull() }
}

private final class StoryRingImageLayer: LoomActionlessLayer {
    override init() {
        super.init()
        anchorPoint = .zero
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { fatalError() }
}

public final class LoomStoryRingLayers {
    public let ring: CALayer = StoryRingImageLayer()
    public var progress: CALayer?

    public init() {}

    public func reset() {
        ring.contents = nil
        ring.opacity = 1
        ring.removeAllAnimations()
        progress?.removeFromSuperlayer()
        progress = nil
    }
}

public struct LoomWallpaperPatternArgs {
    public var size: CGSize?
    public var tiled: Bool
    public var blend: Bool
    public var opacity: Float
    public var fromBottom: Bool

    public init(size: CGSize? = nil, tiled: Bool, blend: Bool, opacity: Float, fromBottom: Bool) {
        self.size = size
        self.tiled = tiled
        self.blend = blend
        self.opacity = opacity
        self.fromBottom = fromBottom
    }
}

public final class LoomWallpaperPart: CALayer {
    public override func action(forKey event: String) -> CAAction? { NSNull() }
}

public final class LoomWallpaperLinear: CAGradientLayer {
    public var key: [CGFloat] = []

    public override func action(forKey event: String) -> CAAction? { NSNull() }
}

public final class LoomWallpaperLayer: CALayer {
    public var colors: [[Float]] = []
    public var phase: Int?
    public var pixelSize: CGSize = .zero
    public private(set) var patternName = ""
    public private(set) var patternImage: CGImage?
    public var patternArgs: LoomWallpaperPatternArgs?
    private var cancelPatternRequest: (() -> Void)?
    private var patternGeneration = 0

    public override init() {
        super.init()
        contentsGravity = .resize
    }

    public override init(layer: Any) {
        super.init(layer: layer)
    }

    public required init?(coder: NSCoder) { fatalError() }

    deinit {
        cancelPatternRequest?()
    }

    public override func action(forKey event: String) -> CAAction? { NSNull() }

    public var linear: LoomWallpaperLinear? {
        sublayers?.first(where: { $0 is LoomWallpaperLinear }) as? LoomWallpaperLinear
    }

    public var tiles: [LoomWallpaperPart] {
        (sublayers ?? []).compactMap { $0 as? LoomWallpaperPart }
    }

    public func beginPattern(_ name: String) -> Int {
        dropPattern()
        patternName = name
        return patternGeneration
    }

    public func setPatternImage(_ image: CGImage?, generation: Int) -> Bool {
        guard patternGeneration == generation else { return false }
        patternImage = image
        return true
    }

    public func trackPatternRequest(generation: Int, cancel: @escaping () -> Void) {
        if patternGeneration == generation {
            cancelPatternRequest = cancel
        } else {
            cancel()
        }
    }

    public func dropPattern() {
        guard !patternName.isEmpty || cancelPatternRequest != nil else { return }
        cancelPatternRequest?()
        cancelPatternRequest = nil
        patternName = ""
        patternImage = nil
        patternArgs = nil
        patternGeneration += 1
    }

    public func animateContents(_ images: [CGImage], duration: Double) {
        guard let last = images.last else { return }
        contents = last
        let a = CAKeyframeAnimation(keyPath: "contents")
        a.values = images
        a.duration = duration
        a.calculationMode = .linear
        a.isRemovedOnCompletion = true
        removeAnimation(forKey: "contents")
        add(a, forKey: "contents")
    }
}

public enum LoomPlaneLayer {
    public static func make() -> CALayer {
        let layer = CALayer()
        layer.actions = ["bounds": NSNull(), "position": NSNull(), "sublayers": NSNull()]
        return layer
    }
}

public enum LoomBlur {
    public static let keyPath = LoomBlurFilter.keyPath
    public static let animationKey = "loom.blur"
    public static let keyframeKey = "loom.kf.blur"

    public static func filter(_ radius: CGFloat) -> NSObject { LoomBlurFilter.make(radius) }

    public static func radius(_ layer: CALayer) -> CGFloat {
        guard layer.filters?.isEmpty == false, let n = layer.value(forKeyPath: keyPath) as? NSNumber else { return 0 }
        return CGFloat(n.doubleValue)
    }

    public static func shownRadius(_ layer: CALayer) -> CGFloat {
        guard layer.animation(forKey: animationKey) != nil || layer.animation(forKey: keyframeKey) != nil, let p = layer.presentation() else { return radius(layer) }
        return radius(p)
    }

    public static func basic(from: CGFloat, to: CGFloat, duration: Double, timing: CAMediaTimingFunction) -> CABasicAnimation {
        let a = CABasicAnimation(keyPath: keyPath)
        a.fromValue = NSNumber(value: Double(from))
        a.toValue = NSNumber(value: Double(to))
        a.duration = duration
        a.timingFunction = timing
        return a
    }
}

public final class LoomVariableBlur {
    public static let layerName = "loom.variableBlur"
    public static let maskSourceName = "mask_source"
    public static let backdropClass: CALayer.Type? = NSClassFromString("CABackdropLayer") as? CALayer.Type

    public static func filter(_ name: String) -> NSObject? {
        guard let cls = NSClassFromString("CAFilter"), let object = cls as AnyObject as? NSObjectProtocol else { return nil }
        for selector in [Selector(("filterWithType:")), NSSelectorFromString("filterWithName:")] where object.responds(to: selector) {
            if let result = object.perform(selector, with: name)?.takeUnretainedValue() as? NSObject {
                return result
            }
        }
        return nil
    }

    public let layer: CALayer
    public let radius: CGFloat
    public let maskSource: CALayer?
    private var maskKey: (any Equatable)?
    private var mask: CGImage?

    public init?(radius: CGFloat, delegate: CALayerDelegate) {
        guard let cls = LoomVariableBlur.backdropClass else { return nil }
        layer = cls.init()
        layer.name = LoomVariableBlur.layerName
        layer.anchorPoint = .zero
        layer.delegate = delegate
        self.radius = radius
        if #available(macOS 26.0, *) {
            let source = CALayer()
            source.name = LoomVariableBlur.maskSourceName
            source.anchorPoint = .zero
            source.delegate = delegate
            layer.addSublayer(source)
            maskSource = source
        } else {
            maskSource = nil
        }
        applyFilter()
    }

    private func applyFilter() {
        guard let blur = LoomVariableBlur.filter("variableBlur") else { return }
        blur.setValue(radius, forKey: "inputRadius")
        blur.setValue(true, forKey: "inputNormalizeEdges")
        if maskSource != nil {
            blur.setValue(LoomVariableBlur.maskSourceName, forKey: "inputSourceSublayerName")
        } else {
            guard let mask else { return }
            blur.setValue(mask, forKey: "inputMaskImage")
        }
        LoomLayerTransaction.still {
            layer.filters = [blur]
        }
    }

    public func updateMask<Key: Equatable>(_ key: Key, makeImage: () -> CGImage?) {
        guard key != (maskKey as? Key) else { return }
        maskKey = key
        mask = makeImage()
        if let maskSource {
            maskSource.contents = mask
        } else {
            applyFilter()
        }
    }
}

private final class Stroke: CAShapeLayer {
    override func action(forKey event: String) -> CAAction? { NSNull() }
}

private final class Replicas: CAReplicatorLayer {
    override func action(forKey event: String) -> CAAction? { NSNull() }
}

public final class LoomCAGradient: CAGradientLayer {
    private var model: LoomStrokeLayer?
    private lazy var stroke = Stroke()

    public override func action(forKey event: String) -> CAAction? { NSNull() }

    public func apply(_ paint: LoomLinearGradient<[CGColor]>) {
        startPoint = paint.start.cgPoint
        endPoint = paint.end.cgPoint
        colors = paint.colors
    }

    public func apply(_ next: LoomStrokeLayer, in transaction: LoomAnimationTransaction, transition: Double? = nil) {
        let previous = model
        guard previous != next else { return }
        model = next
        if previous == nil {
            stroke.fillColor = nil
            stroke.strokeColor = CGColor(gray: 1, alpha: 1)
            stroke.lineCap = .round
            stroke.lineJoin = .round
        }
        if previous == nil || previous?.replicas != next.replicas {
            if previous != nil {
                stroke.removeAllAnimations()
                stroke.removeFromSuperlayer()
                mask = nil
            }
            if let copies = next.replicas {
                let group = Replicas()
                group.instanceCount = copies.count
                group.instanceDelay = copies.delay
                group.instanceTransform = CATransform3DMakeRotation(copies.step, 0, 0, 1)
                group.transform = CATransform3DMakeRotation(copies.rotation, 0, 0, 1)
                group.addSublayer(stroke)
                mask = group
            } else {
                mask = stroke
            }
        }
        if previous?.bounds != next.bounds { frame = next.bounds.cgRect }
        if previous?.bounds != next.bounds || previous?.replicas != next.replicas {
            stroke.frame = next.bounds.cgRect
            if let group = mask as? Replicas {
                group.bounds = next.bounds.cgRect
                group.position = CGPoint(x: next.bounds.midX, y: next.bounds.midY)
            }
        }
        if previous?.stroke.rect != next.stroke.rect {
            stroke.path = CGPath(ellipseIn: next.stroke.rect.cgRect, transform: nil)
        }
        if previous?.stroke.width != next.stroke.width { stroke.lineWidth = next.stroke.width }
        if previous?.end != next.end {
            if let previous, previous.replicas == next.replicas {
                if let transition, transition > 0 {
                    let from = Double(stroke.presentation()?.strokeEnd ?? CGFloat(previous.end))
                    let track = LoomScalarTrack(.strokeEnd, .tween(from, next.end), duration: transition, curve: .easeInOut)
                    transaction.animate(track, on: stroke, key: "strokeEnd")
                } else {
                    stroke.removeAnimation(forKey: "strokeEnd")
                }
            }
            stroke.strokeEnd = next.end
        }
    }

    public func animateMask(_ rotation: LoomScalarTrack, trim: LoomScalarTrack?, in transaction: LoomAnimationTransaction) {
        guard let mask else { return }
        if mask.animation(forKey: "rotation") == nil {
            transaction.animate(rotation, on: mask, key: "rotation")
        }
        if let trim, stroke.animation(forKey: "dash") == nil {
            transaction.animate(trim, on: stroke, key: "dash")
        }
    }
}

extension LoomAnimationTransaction {
    public func commit(_ changes: () -> Void) {
        CATransaction.begin()
        changes()
        CATransaction.commit()
    }

    public func animate(_ track: LoomScalarTrack, on layer: CALayer, key: String, completion: (() -> Void)? = nil) {
        guard track.isValid else {
            completion?()
            return
        }
        let path: String
        switch track.property {
        case .rotation: path = "transform.rotation.z"
        case .opacity: path = "opacity"
        case .strokeStart: path = "strokeStart"
        case .strokeEnd: path = "strokeEnd"
        }
        let animation: CAPropertyAnimation
        switch track.values {
        case let .tween(from, to):
            let basic = CABasicAnimation(keyPath: path)
            basic.fromValue = from
            basic.toValue = to
            animation = basic
        case let .keyframes(keys):
            let frames = CAKeyframeAnimation(keyPath: path)
            frames.keyTimes = keys.map { NSNumber(value: $0.at) }
            frames.values = keys.map { $0.value }
            animation = frames
        }
        let timing: CAMediaTimingFunctionName
        switch track.curve {
        case .linear: timing = .linear
        case .easeOut: timing = .easeOut
        case .easeInOut: timing = .easeInEaseOut
        }
        animation.timingFunction = CAMediaTimingFunction(name: timing)
        animation.duration = track.duration
        if track.repeats { animation.repeatCount = .infinity }
        if let targetTime {
            animation.beginTime = layer.convertTime(targetTime, from: nil)
            animation.fillMode = .backwards
        }
        if let completion {
            commit {
                CATransaction.setCompletionBlock(completion)
                layer.add(animation, forKey: key)
            }
        } else {
            layer.add(animation, forKey: key)
        }
    }
}

public struct LoomSnapshotLayer {
    public let frame: CGRect
    private let layer: CALayer

    public init(_ layer: CALayer, frame: CGRect, presented: Bool = false) {
        self.frame = frame
        self.layer = presented ? layer.presentation() ?? layer : layer
    }

    public func draw(in ctx: CGContext, height: Int, union: CGRect, scale: CGFloat) {
        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.translateBy(x: frame.minX - union.minX, y: frame.minY - union.minY)
        ctx.scaleBy(x: frame.width / max(1, layer.bounds.width), y: frame.height / max(1, layer.bounds.height))
        ctx.translateBy(x: -layer.bounds.minX, y: -layer.bounds.minY)
        layer.render(in: ctx)
        ctx.restoreGState()
    }
}
