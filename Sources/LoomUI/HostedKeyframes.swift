import AppKit
import LoomCore

public enum LoomHostedKeyframes {
    public static let tracks: [String] = ["x", "y", "width", "height", "cornerRadius", "opacity", "strokeEnd"]
    public static let strokeMaskName = "loom.hostedStrokeMask"

    private static func keyPath(_ track: String) -> String {
        switch track {
        case "x", "y": return "position"
        case "width": return "bounds.size.width"
        case "height": return "bounds.size.height"
        default: return track
        }
    }

    private static func frame(_ value: Double, track: String) -> Any {
        switch track {
        case "x": return NSValue(point: NSPoint(x: value, y: 0))
        case "y": return NSValue(point: NSPoint(x: 0, y: value))
        case "strokeEnd": return NSNumber(value: min(1, max(0, value)))
        default: return NSNumber(value: value)
        }
    }

    @discardableResult
    public static func run(_ value: Value, on layer: CALayer, key: String, timing: CAMediaTimingFunction? = nil, color: ((Double) -> CGColor)? = nil, completion: (() -> Void)? = nil) -> Bool {
        guard case let .record(record) = value, let requested = record["duration"]?.asDouble, requested > 0,
              let frames = LoomKeyframes.parse(value) else { return false }
        var channels: [(track: String, path: String, values: [Any], additive: Bool)] = []
        let absolute = record["absolute"]?.isTruthy == true
        if absolute {
            if let x = frames.values["x"], let y = frames.values["y"], x.count == y.count {
                channels.append(("position", "position", zip(x, y).map { NSValue(point: CGPoint(x: $0, y: $1)) }, false))
            }
            if let w = frames.values["width"], let h = frames.values["height"], w.count == h.count {
                channels.append(("bounds", "bounds", zip(w, h).map { NSValue(rect: CGRect(x: 0, y: 0, width: max(0, $0), height: max(0, $1))) }, false))
            }
        }
        if let matrices = frames.lists["matrix"] {
            let values = matrices.compactMap { LoomSurfaceValues.matrix($0).map { NSValue(caTransform3D: $0) } }
            channels.append(("transform", "transform", values, false))
        } else if let scales = frames.values["scale"] {
            channels.append(("transform", "transform", scales.map { NSValue(caTransform3D: CATransform3DMakeScale($0, $0, 1)) }, false))
        }
        for track in tracks {
            if absolute && ["x", "y", "width", "height"].contains(track) { continue }
            guard let numbers = frames.values[track] else { continue }
            channels.append((track, keyPath(track), numbers.map { frame($0, track: track) }, track == "x" || track == "y"))
        }
        if let color, let progress = frames.params["color"] {
            let path = layer is CAShapeLayer ? "fillColor" : "backgroundColor"
            channels.append(("color", path, progress.map(color), false))
        }
        if let gradient = layer as? CAGradientLayer {
            if let x = frames.params["endX"], let y = frames.params["endY"], x.count == y.count {
                let points = zip(x, y).map { NSValue(point: CGPoint(x: $0, y: $1)) }
                channels.append(("endPoint", "endPoint", points, false))
                if let point = points.last { gradient.endPoint = point.pointValue }
            }
            if let stops = frames.lists["gradientStops"], let count = gradient.colors?.count {
                let values = stops.map { ($0.asList ?? []).compactMap { $0.asDouble }.map { NSNumber(value: min(1, max(0, $0))) } }
                if count > 0 && values.allSatisfy({ $0.count == count }) {
                    channels.append(("gradientStops", "locations", values, false))
                    gradient.locations = values.last
                }
            }
        }
        let present = channels.map(\.track)
        guard !present.isEmpty else { return false }
        var mask: CAShapeLayer?
        if present.contains("strokeEnd") {
            guard layer.mask == nil || layer.mask?.name == strokeMaskName, layer.bounds.width > 0, case let .record(spec)? = record["strokeMask"],
                  let data = spec["path"]?.asString, let path = LoomEffects.path(data) else { return false }
            let box = CGFloat(max(1, spec["box"]?.asDouble ?? Double(layer.bounds.width)))
            let scale = layer.bounds.width / box
            let scaled = CGMutablePath()
            scaled.addPath(path, transform: CGAffineTransform(scaleX: scale, y: scale))
            let shape = CAShapeLayer()
            shape.name = strokeMaskName
            shape.frame = layer.bounds
            shape.path = scaled
            shape.fillColor = nil
            shape.strokeColor = CGColor(gray: 0, alpha: 1)
            shape.lineWidth = CGFloat(spec["lineWidth"]?.asDouble ?? 1) * scale
            shape.lineCap = .round
            shape.lineJoin = .round
            mask = shape
        }
        let keep = record["keep"]?.isTruthy == true
        let timeline = timing ?? LoomTiming.parse(record["timelineCurve"]).map(LoomCurve.timingFunction)
        let curves = LoomKeyframeTiming(frames)
        let now = CACurrentMediaTime()
        let isolated = mask != nil || timeline != nil
        if isolated {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if let timeline { CATransaction.setAnimationTimingFunction(timeline) }
        }
        defer { if isolated { CATransaction.commit() } }
        for (track, path, values, additive) in channels {
            let host: CALayer = track == "strokeEnd" ? (mask ?? layer) : layer
            let animation = CAKeyframeAnimation(keyPath: path)
            animation.values = values
            if let times = frames.times, times.count == values.count { animation.keyTimes = times.map { NSNumber(value: $0) } }
            animation.calculationMode = .linear
            animation.timingFunction = timeline
            if timeline == nil { animation.timingFunctions = curves.functions(for: track, values: values.count) }
            animation.isAdditive = additive
            animation.duration = frames.duration
            if frames.delay > 0 || frames.since != nil {
                animation.beginTime = host.convertTime(frames.since ?? now, from: nil) + frames.delay
                animation.fillMode = .backwards
            }
            if keep {
                animation.fillMode = animation.fillMode == .backwards ? .both : .forwards
                animation.isRemovedOnCompletion = false
            }
            let name = !absolute && present.count == 1 ? key : key + "." + track
            if track == present.last, let completion { animation.delegate = LoomAnimationCompletion { _ in completion() } }
            host.add(animation, forKey: name)
        }
        if let mask {
            layer.mask = mask
            let release = frames.delay + frames.duration + 0.05
            DispatchQueue.main.asyncAfter(deadline: .now() + release) { [weak layer, weak mask] in
                guard let layer, let mask, layer.mask === mask else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.mask = nil
                CATransaction.commit()
            }
        }
        return true
    }
}

public extension LoomHostedKeyframes {
    static func clip(_ layer: CALayer, size: CGSize, style: LoomRecord) {
        guard let value = style["corners"], let corners = LoomCornerRadii(value, fallback: 0) else { return }
        let mask = layer.mask as? LoomPathMask ?? LoomPathMask()
        let box = CGRect(origin: .zero, size: size)
        let path = corners.path(box)
        let (duration, curve) = LoomCurve.parse(style["animation"] ?? .null)
        if path == mask.path && duration > 0 { return }
        let from = mask.presentation()?.path ?? mask.path
        mask.removeAnimation(forKey: "path")
        mask.path = path
        if layer.mask !== mask { layer.mask = mask }
        if let from, from != path, duration > 0, let curve {
            mask.add(curve.animation(keyPath: "path", from: from, to: path), forKey: "path")
        }
    }

    static func transition(_ spec: LoomRecord, on layer: CALayer, key: String) {
        guard spec["transition"]?.asString == "fade", let duration = spec["duration"]?.asDouble, duration > 0 else { return }
        let transition = CATransition()
        transition.type = .fade
        transition.duration = min(duration, 60)
        transition.timingFunction = LoomTiming.parse(spec["curve"]).map(LoomCurve.timingFunction)
        layer.add(transition, forKey: key)
    }

    static func sequence(_ spec: LoomRecord, frames: [CGImage], on layer: CALayer, key: String) {
        layer.removeAnimation(forKey: key)
        guard !frames.isEmpty else { layer.contents = nil; return }
        let index = min(frames.count - 1, max(0, spec["frame"]?.asInt ?? 0))
        layer.contents = frames[index]
        guard frames.count > 1, let duration = spec["duration"]?.asDouble, duration.isFinite, duration > 0 else { return }
        let animation = CAKeyframeAnimation(keyPath: "contents")
        animation.values = frames
        animation.calculationMode = .discrete
        animation.duration = duration
        if spec["repeat"]?.isTruthy == true {
            animation.repeatCount = .infinity
            animation.isRemovedOnCompletion = false
        }
        if let since = spec["since"]?.asDouble, since.isFinite {
            animation.beginTime = layer.convertTime(since, from: nil)
        }
        if let offset = spec["offset"]?.asDouble, offset.isFinite { animation.timeOffset = offset }
        layer.add(animation, forKey: key)
    }
}
