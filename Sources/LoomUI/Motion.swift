import AppKit
import LoomCore

public final class LoomAnimationCompletion: NSObject, CAAnimationDelegate {
    private var completion: ((Bool) -> Void)?

    public init(_ completion: @escaping (Bool) -> Void) { self.completion = completion }

    public func animationDidStop(_ anim: CAAnimation, finished flag: Bool) {
        let done = completion
        completion = nil
        done?(flag)
    }
}

struct LoomKeyframeTiming {
    private let main: CAMediaTimingFunction
    private let segments: [CAMediaTimingFunction]
    private let tracks: [String: LoomTiming]

    init(_ frames: LoomKeyframes) {
        main = LoomCurve.timingFunction(frames.timing)
        segments = frames.curves?.map(LoomCurve.timingFunction) ?? []
        tracks = frames.trackCurves
    }

    func functions(for track: String?, values: Int) -> [CAMediaTimingFunction] {
        let count = max(1, values - 1)
        if let track, let own = tracks[track] {
            return Array(repeating: LoomCurve.timingFunction(own), count: count)
        }
        if segments.isEmpty { return Array(repeating: main, count: count) }
        return (0..<count).map { segments[min($0, segments.count - 1)] }
    }
}

extension LoomCurve {
    static let standard = LoomCurve.spring(response: 0.5, bounce: 0)

    func timingFunction(_ name: String) -> CAMediaTimingFunction {
        switch name {
        case "linear": return CAMediaTimingFunction(name: .linear)
        case "easeIn": return CAMediaTimingFunction(name: .easeIn)
        case "easeOut": return CAMediaTimingFunction(name: .easeOut)
        case "easeInOut": return CAMediaTimingFunction(name: .easeInEaseOut)
        default: return CAMediaTimingFunction(name: .default)
        }
    }

    static func timingFunction(_ t: LoomTiming) -> CAMediaTimingFunction {
        switch t {
        case let .named(n): return LoomCurve.standard.timingFunction(n)
        case let .bezier(a, b, c, d): return CAMediaTimingFunction(controlPoints: Float(a), Float(b), Float(c), Float(d))
        }
    }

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

    static func afterCommit(_ a: CAAnimation, delay: Double, layer: CALayer? = nil) -> CAAnimation {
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

extension LoomLayer {
    static let animatableKeys: Set<String> = ["position", "bounds", "opacity", "transform", "backgroundColor", "cornerRadius", "borderWidth", "borderColor", "shadowOpacity", "shadowRadius", "shadowOffset"]

    static let colorKeys: Set<String> = ["backgroundColor", "borderColor", "shadowOpacity"]

    static var actionShift: CGFloat = 0

    private var displayed: CALayer {
        guard !animatesFromModel, let shown = presentation(), shown.minificationFilterBias == minificationFilterBias else { return self }
        return shown
    }

    func curvedAction(forKey event: String, curve: LoomCurve) -> CAAction? {
        guard LoomLayer.animatableKeys.contains(event) else { return NSNull() }
        var from = displayed.value(forKey: event)
        if event == "position", LoomLayer.actionShift != 0, let p = (from as? NSValue)?.pointValue {
            from = NSValue(point: CGPoint(x: p.x, y: p.y + LoomLayer.actionShift))
        }
        if event == "transform", let a = (from as? NSValue)?.caTransform3DValue {
            return LoomTransformAction(curve: curve, from: a)
        }
        let animation = curve.animation(keyPath: event, from: from)
        if event == "position" || event == "bounds",
           let recording = Renderer.glassMotionRecording, recording.layer == ObjectIdentifier(self) {
            LoomGlassPlacementMotion.recordInstallation(of: animation, at: recording.clock())
        }
        if event == "bounds", animatedImageMask != nil { return LoomBoundsAction(animation) }
        return animation
    }

    static func scaleAxis(_ a: CATransform3D, _ b: CATransform3D) -> (path: String, from: CGFloat)? {
        func plain(_ t: CATransform3D) -> Bool {
            t.m12 == 0 && t.m13 == 0 && t.m14 == 0 && t.m21 == 0 && t.m23 == 0 && t.m24 == 0 && t.m31 == 0 && t.m32 == 0 && t.m33 == 1 && t.m34 == 0 && t.m44 == 1
        }
        guard plain(a), plain(b), a.m41 == b.m41, a.m42 == b.m42, a.m43 == b.m43 else { return nil }
        if a.m22 == b.m22, a.m11 != b.m11 { return ("transform.scale.x", a.m11) }
        if a.m11 == b.m11, a.m22 != b.m22 { return ("transform.scale.y", a.m22) }
        return nil
    }
}

private final class LoomBoundsAction: NSObject, CAAction {
    let animation: CAAnimation

    init(_ animation: CAAnimation) { self.animation = animation }

    func run(forKey event: String, object: Any, arguments: [AnyHashable: Any]?) {
        (object as? LoomLayer)?.add(animation, forKey: event)
    }
}

final class LoomTransformAction: NSObject, CAAction {
    let curve: LoomCurve
    let from: CATransform3D

    init(curve: LoomCurve, from: CATransform3D) {
        self.curve = curve
        self.from = from
    }

    func run(forKey event: String, object anObject: Any, arguments dict: [AnyHashable: Any]?) {
        guard let layer = anObject as? CALayer else { return }
        if let axis = LoomLayer.scaleAxis(from, layer.transform) {
            layer.add(curve.animation(keyPath: axis.path, from: NSNumber(value: Double(axis.from))), forKey: event)
        } else {
            layer.add(curve.animation(keyPath: event, from: NSValue(caTransform3D: from)), forKey: event)
        }
    }
}

extension Renderer {
    var structuralCurve: LoomCurve { flushCurve ?? LoomCurve(kind: .timing("easeOut"), duration: animation, delay: 0) }

    static let keyframePaths: [String: String] = ["opacity": "opacity", "scale": "transform.scale", "rotation": "transform.rotation.z", "x": "transform.translation.x", "y": "transform.translation.y", "width": "bounds.size.width", "height": "bounds.size.height", "scaleX": "transform.scale.x", "scaleY": "transform.scale.y", "shadowOpacity": "shadowOpacity", "blur": LoomBlur.keyPath, "cornerRadius": "cornerRadius"]
    static let keyframeKeys: [String] = LoomKeyframes.tracks.map { "loom.kf." + $0 } + LoomKeyframes.colorTracks.map { "loom.kf." + $0 } + ["loom.kf.width.edge", "loom.kf.height.edge", "loom.kf.shadowPath", "loom.kf.cornerRadius", LoomKeyframeGeometry.matrixKey]
    static let keyframeKeySet = Set(keyframeKeys)
    static let keyframeMaskName = "loom.kf.mask"

    static func circleRadii(_ widths: [Double]?, _ heights: [Double]?, bounds: CGRect) -> [NSNumber]? {
        guard widths != nil || heights != nil else { return nil }
        if let widths, let heights, widths.count != heights.count { return nil }
        let count = widths?.count ?? heights?.count ?? 0
        return (0..<count).map { i in
            let width = widths?[i] ?? Double(bounds.width), height = heights?[i] ?? Double(bounds.height)
            return NSNumber(value: max(0, min(width, height)) / 2)
        }
    }

    func applyKeyframes(_ e: Element, _ l: LoomLayer) {
        let frames = e.style.keyframes
        let skipEntrance = (rescaling || LoomView.isReplacingAppearance) && frames?.repeatCount.isFinite == true && frames?.since == nil && e.style.scrub == nil
        guard l.keyframes != frames || skipEntrance else {
            if l.sampledTrack != nil { sampled.reapply(l) }
            return
        }
        if l.sampledTrack != nil { sampled.cancel(l) }
        if let old = l.keyframes {
            let shown = Renderer.shownValues(l, settling: old)
            for key in l.animationKeys() ?? [] where Renderer.keyframeKeySet.contains(key) { l.removeAnimation(forKey: key) }
            if old.values["width"] != nil || old.values["height"] != nil, let mask = l.slicedImageMask {
                mask.removeAnimation(forKey: "loom.kf.width.mask")
                mask.removeAnimation(forKey: "loom.kf.height.mask")
            }
            if !suppressesLayoutAnimations { Renderer.settle(l, from: shown, duration: min(old.settle, limits.duration)) }
            for sub in l.sublayers ?? [] where sub is LoomPathLayer { sub.removeAnimation(forKey: "loom.kf.foreground") }
            if l.keyframes?.values["reveal"] != nil, l.mask is LoomRevealMask { l.mask = nil }
            if let old = l.keyframes, old.values.keys.contains(where: LoomKeyframes.shapeTracks.contains) {
                for shape in Renderer.strokeShapes(l) {
                    for track in LoomKeyframes.shapeTracks { shape.removeAnimation(forKey: "loom.kf." + track) }
                }
            }
            if let old = l.keyframes, old.lists["text"] != nil { (l as? TextLayer)?.endTextTrack() }
            if let old = l.keyframes, !old.lists.isEmpty || old.values["startAngle"] != nil {
                for target in Renderer.listTargets(l) {
                    for key in Renderer.listKeys { target.removeAnimation(forKey: key) }
                }
            }
            if l.hasFilters, e.style.blur == 0, l.animation(forKey: LoomBlur.animationKey) == nil { LoomBlur.remove(l) }
            if l.mask?.name == Renderer.keyframeMaskName { l.mask = nil }
            if old.lists["maskRect"] != nil { LoomKeyframeGeometry.detachMask(from: l) }
        }
        let retimes = frames?.timeline != l.keyframes?.timeline && sampled.count > 0
        l.keyframes = frames
        if retimes { sampled.retime(e) }
        guard var k = frames, !skipEntrance else { return }
        if k.sampled, let rest = sampleKeyframes(e, l, k) { k = rest }
        let limits = self.limits
        let scrubbed = e.style.scrub != nil
        let begin = scrubbed ? 1e-6 : 0
        let delay = scrubbed ? 0 : min(k.delay, limits.duration)
        let duration = min(k.duration, limits.duration)
        let globalStart = CACurrentMediaTime() + delay
        let timing = LoomKeyframeTiming(k)
        let keyTimes = k.times?.map { NSNumber(value: $0) }
        func make(_ path: String, _ values: [Any], additive: Bool = false, track: String? = nil, sampled: [Double]? = nil) -> CAAnimation {
            let a = CAKeyframeAnimation(keyPath: path)
            a.values = values
            if let keyTimes, keyTimes.count == values.count { a.keyTimes = keyTimes }
            let n = max(1, values.count - 1)
            if let sampled, sampled.count == values.count {
                a.keyTimes = sampled.map { NSNumber(value: $0) }
                a.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .linear), count: n)
            } else {
                a.timingFunctions = timing.functions(for: track, values: values.count)
            }
            a.isAdditive = additive
            a.duration = duration
            a.repeatCount = scrubbed ? 0 : min(k.repeatCount, limits.repeats)
            a.autoreverses = k.autoreverse && !scrubbed
            if a.repeatCount == .infinity { a.isRemovedOnCompletion = false }
            if scrubbed {
                a.isRemovedOnCompletion = false
                a.fillMode = .both
            }
            if begin > 0 { a.beginTime = begin }
            if k.offset > 0, !scrubbed { a.timeOffset = k.offset }
            if let since = k.since, !scrubbed {
                a.beginTime = l.convertTime(since, from: nil) + delay
                a.fillMode = .backwards
                return a
            }
            if k.globalPhase, !scrubbed {
                let period = duration * (k.autoreverse ? 2 : 1)
                a.beginTime = l.convertTime(globalStart, from: nil)
                a.timeOffset = (period > 0 ? fmod(globalStart, period) : 0) + k.offset
                return a
            }
            return delay > 0 ? LoomCurve.afterCommit(a, delay: delay, layer: l) : a
        }
        let anchored = e.style.anchor != .null
        var shapes: [CAShapeLayer]?
        for (track, values) in k.values {
            if track == "reveal" {
                if let text = l as? TextLayer, let box = text.box, l.mask == nil || l.mask is LoomRevealMask {
                    let total = box.string.length
                    let from = Int(max(0, min(Double(total), (values.first ?? 0).rounded()))), to = Int(max(0, min(Double(total), (values.last ?? 0).rounded())))
                    let origin = TextLayer.origin(box, bounds: l.bounds, inset: text.inset, align: text.align)
                    let step = max(1, abs(to - from) / 256)
                    var counts = Array(stride(from: from, to: to, by: from <= to ? step : -step))
                    counts.append(to)
                    let paths = box.revealPaths(counts, origin: origin, bounds: l.bounds)
                    let mask = (l.mask as? LoomRevealMask) ?? LoomRevealMask()
                    mask.frame = l.bounds
                    mask.fillColor = LoomTheme.rgb(0)
                    mask.path = paths.last
                    if l.mask !== mask { l.mask = mask }
                    if paths.count > 1 { mask.add(LoomRevealMask.discrete(make("path", paths, track: track)), forKey: "loom.kf.reveal") }
                }
                continue
            }
            if LoomKeyframes.shapeTracks.contains(track) {
                if shapes == nil { shapes = Renderer.strokeShapes(l) }
                let numbers = values.map { NSNumber(value: track == "lineDashPhase" ? $0 : (track == "lineWidth" ? max(0, $0) : min(1, max(0, $0)))) }
                for shape in shapes ?? [] { shape.add(make(track, numbers, track: track), forKey: "loom.kf." + track) }
                continue
            }
            if track == "startAngle" {
                for gradient in Renderer.gradientLayers(l) where Renderer.isConic(gradient) {
                    let curves = timing.functions(for: track, values: values.count)
                    let (points, times) = Renderer.conicSamples(values, times: k.times, center: gradient.startPoint) { curves[$0] }
                    gradient.add(make("endPoint", points, track: track, sampled: times), forKey: "loom.kf.startAngle")
                }
                continue
            }
            if LoomKeyframes.maskTracks.contains(track) { continue }
            guard let path = Renderer.keyframePaths[track] else { continue }
            if LoomKeyframeGeometry.foldsOffset(k, track) { continue }
            if track == "blur" {
                if !l.hasFilters { LoomBlur.install(l, radius: 0) }
                LoomBlur.animate(l, make(path, values.map { NSNumber(value: min(Double(limits.blur), max(0, $0))) }, track: track), key: LoomBlur.keyframeKey)
                continue
            }
            let sign: Double = track == "x" && e.mirroredInParent ? -1 : 1
            l.add(make(path, values.map { NSNumber(value: track == "rotation" ? $0 * .pi / 180 : $0 * sign) }, track: track), forKey: "loom.kf." + track)
            if !anchored, track == "width" || track == "height" {
                let horizontal = track == "width"
                let size = horizontal ? l.bounds.width : l.bounds.height
                let anchor = horizontal ? l.anchorPoint.x : l.anchorPoint.y
                l.add(make(horizontal ? "position.x" : "position.y", values.map { NSNumber(value: ($0 - Double(size)) * Double(anchor)) }, additive: true, track: track), forKey: "loom.kf.\(track).edge")
                if let mask = l.slicedImageMask {
                    mask.add(make(path, values.map { NSNumber(value: max(0, $0)) }, track: track), forKey: "loom.kf.\(track).mask")
                }
            }
        }
        if e.kind == .circle, k.values["cornerRadius"] == nil, let radii = Renderer.circleRadii(k.values["width"], k.values["height"], bounds: l.bounds) {
            l.add(make("cornerRadius", radii, track: k.values["width"] != nil ? "width" : "height"), forKey: "loom.kf.cornerRadius")
        }
        if l.shadowPath != nil, let paths = Renderer.roundedRectFrames(k.values["width"], k.values["height"], k.values["cornerRadius"], bounds: l.bounds, radius: l.cornerRadius) {
            l.add(make("shadowPath", paths, track: k.values["width"] != nil ? "width" : (k.values["height"] != nil ? "height" : "cornerRadius")), forKey: "loom.kf.shadowPath")
        }
        if k.values.keys.contains(where: LoomKeyframes.maskTracks.contains) {
            Renderer.applyKeyframeMask(k, to: l, make: { make($0, $1, additive: $2, track: $3) })
        }
        for (track, values) in k.colors {
            let colors = values.map { ColorRef($0).map { theme.color($0, default: "text") } ?? CGColor.clear }
            if track == "foreground", let shape = l.sublayers?.first(where: { $0 is LoomPathLayer }) {
                shape.add(make("fillColor", colors, track: track), forKey: "loom.kf.foreground")
            } else if track == "background" || e.kind == .rect || e.kind == .circle || e.kind == .divider {
                l.add(make("backgroundColor", colors, track: track), forKey: "loom.kf." + track)
            }
        }
        for (track, values) in k.lists {
            switch track {
            case "gradientColors":
                let frames = values.compactMap { $0.asList }.map { list -> [CGColor] in
                    let c = list.map { theme.color(ColorRef($0), default: "clear") }
                    return c.count == 1 ? [c[0], c[0]] : c
                }
                guard let first = frames.first, frames.allSatisfy({ $0.count == first.count }) else { continue }
                for gradient in Renderer.gradientLayers(l) where gradient.colors?.count == first.count {
                    gradient.add(make("colors", frames, track: track), forKey: "loom.kf.gradientColors")
                }
            case "gradientStops":
                let frames = values.compactMap { $0.asList }.map { $0.map { NSNumber(value: $0.asDouble ?? 0) } }
                guard let first = frames.first, frames.allSatisfy({ $0.count == first.count }) else { continue }
                for gradient in Renderer.gradientLayers(l) where gradient.colors?.count == first.count {
                    gradient.add(make("locations", frames, track: track), forKey: "loom.kf.gradientStops")
                }
            case "text":
                guard let text = l as? TextLayer, !TextLayer.reducesMotion() else { continue }
                guard let images = textFrames(e, text, values) else { continue }
                let steps = Renderer.discreteSteps(make("contents", images, track: track), count: images.count, times: k.times)
                text.startTextTrack(steps, hide: make("opacity", [NSNumber(value: 0), NSNumber(value: 0)], track: track))
            case "matrix":
                guard let matrices = LoomKeyframeGeometry.matrices(k, model: l.transform) else { continue }
                let a = make("transform", matrices.map { NSValue(caTransform3D: $0) }, track: track)
                a.setValue(true, forKey: LoomKeyframeGeometry.marker)
                l.add(a, forKey: LoomKeyframeGeometry.matrixKey)
            case "maskRect":
                guard let paths = LoomKeyframeGeometry.maskPaths(k, layer: l) else { continue }
                LoomKeyframeGeometry.install(paths, on: l, animation: make("path", paths, track: track))
            case "path":
                var paths = values.compactMap { $0.asString.flatMap(LoomEffects.path) }
                guard paths.count == values.count else { continue }
                let target: CAShapeLayer
                if let mask = Renderer.pathMask(l) {
                    target = mask
                } else if let shape = Renderer.pathLayers(l).first, let own = LoomEffects.path(e.style.pathData) {
                    var t = LoomEffects.pathTransform(own, in: l.bounds, style: e.style)
                    paths = paths.compactMap { $0.copy(using: &t) }
                    target = shape
                } else {
                    continue
                }
                let count = LoomSurfaceValues.elementCount(paths[0])
                let a = make("path", paths, track: track)
                target.add(paths.allSatisfy({ LoomSurfaceValues.elementCount($0) == count }) ? a : LoomRevealMask.discrete(a), forKey: "loom.kf.path")
            default:
                continue
            }
        }
    }

    static func roundedRectFrames(_ widths: [Double]?, _ heights: [Double]?, _ radii: [Double]?, bounds: CGRect, radius: CGFloat) -> [CGPath]? {
        let lists = [widths, heights, radii].compactMap { $0 }
        guard let count = lists.first?.count, lists.allSatisfy({ $0.count == count }) else { return nil }
        return (0..<count).map { i in
            let width = max(0, CGFloat(widths?[i] ?? Double(bounds.width))), height = max(0, CGFloat(heights?[i] ?? Double(bounds.height)))
            let r = max(0, min(CGFloat(radii?[i] ?? Double(radius)), width / 2, height / 2))
            return CGPath(roundedRect: CGRect(x: bounds.minX, y: bounds.minY, width: width, height: height), cornerWidth: r, cornerHeight: r, transform: nil)
        }
    }

    static func applyKeyframeMask(_ k: LoomKeyframes, to l: CALayer, name: String = keyframeMaskName, ySign: Double = 1, make: (String, [Any], Bool, String) -> CAAnimation) {
        guard l.mask == nil || l.mask?.name == name else { return }
        let mask = l.mask ?? CALayer()
        mask.name = name
        mask.actions = FireTimerLayer.noActions
        if #available(macOS 10.15, *) { mask.cornerCurve = k.maskContinuous ? .continuous : (k.maskCircular ? .circular : l.cornerCurve) }
        let ring = k.maskInverted ? invertedMaskRing(k, bounds: l.bounds) : 0
        mask.backgroundColor = k.maskInverted ? nil : LoomTheme.rgb(0)
        mask.borderColor = k.maskInverted ? LoomTheme.rgb(0) : nil
        mask.borderWidth = CGFloat(ring)
        let width = k.values["maskWidth"]?.last ?? Double(l.bounds.width), height = k.values["maskHeight"]?.last ?? Double(l.bounds.height)
        mask.bounds = CGRect(x: 0, y: 0, width: max(0, width) + 2 * ring, height: max(0, height) + 2 * ring)
        mask.position = CGPoint(x: l.bounds.midX + CGFloat(k.values["maskX"]?.last ?? 0), y: l.bounds.midY + CGFloat((k.values["maskY"]?.last ?? 0) * ySign))
        mask.cornerRadius = CGFloat(max(0, k.values["maskRadius"]?.last ?? 0) + ring)
        if l.mask !== mask { l.mask = mask }
        let paths: [(String, String, Bool, Double)] = [("maskWidth", "bounds.size.width", false, 2 * ring), ("maskHeight", "bounds.size.height", false, 2 * ring), ("maskRadius", "cornerRadius", false, ring), ("maskX", "position.x", true, 0), ("maskY", "position.y", true, 0)]
        for (track, path, offset, grow) in paths {
            guard let values = k.values[track] else { continue }
            let last = values.last ?? 0
            let sign = track == "maskY" ? ySign : 1
            let numbers = values.map { NSNumber(value: offset ? ($0 - last) * sign : max(0, $0) + grow) }
            mask.add(make(path, numbers, offset, track), forKey: "loom.kf." + track)
        }
    }

    func textFrames(_ e: Element, _ text: TextLayer, _ values: [Value], color: CGColor? = nil) -> [Any]? {
        guard let system = textSystem else { return nil }
        guard text.box != nil, text.bounds.width > 0, text.bounds.height > 0 else {
            text.textTrackPending = true
            return nil
        }
        let signature = TextLayer.TrackFrames.Signature(style: TextSystem.key(text: "", like: e), color: text.color, size: text.bounds.size, scale: text.contentsScale,
                                                         inset: text.inset, align: text.align, space: text.rasterSpace)
        if color == nil, let kept = text.trackFrames, kept.texts == values, kept.signature == signature { return kept.images }
        let ink = color ?? text.color
        var drawn: [String: Any] = [:]
        let images: [Any] = values.map { value in
            let string = value.asString ?? ""
            if let known = drawn[string] { return known }
            let key = TextSystem.key(text: string, like: e)
            let image = system.box(for: key, width: text.bounds.width).flatMap { box in
                TextRasterizer.shared.frame(box, color: ink, size: text.bounds.size, scale: text.contentsScale, inset: text.inset, align: text.align, space: text.rasterSpace)
            }
            let frame: Any = image.map { $0 as Any } ?? NSNull()
            drawn[string] = frame
            return frame
        }
        if color != nil { return images }
        text.trackFrames = TextLayer.TrackFrames(texts: values, signature: signature, images: images)
        return images
    }

    static func invertedMaskRing(_ k: LoomKeyframes, bounds: CGRect) -> Double {
        let shifts = (k.values["maskX"] ?? []) + (k.values["maskY"] ?? [])
        return Double(bounds.width + bounds.height) + 2 * (shifts.map(abs).max() ?? 0)
    }

    static func discreteSteps(_ a: CAAnimation, count: Int, times: [Double]?) -> CAAnimation {
        if let group = a as? CAAnimationGroup {
            group.animations?.forEach { _ = discreteSteps($0, count: count, times: times) }
        } else if let k = a as? CAKeyframeAnimation {
            k.calculationMode = .discrete
            k.timingFunctions = nil
            if let times, times.count == count {
                k.keyTimes = (times + [1]).map { NSNumber(value: $0) }
            } else {
                k.keyTimes = (0 ... count).map { NSNumber(value: Double($0) / Double(max(1, count))) }
            }
            mergeRepeatedSteps(k)
        }
        return a
    }

    static func mergeRepeatedSteps(_ k: CAKeyframeAnimation) {
        guard let values = k.values, let times = k.keyTimes, values.count > 1, times.count == values.count + 1 else { return }
        var keptValues: [Any] = [values[0]]
        var keptTimes: [NSNumber] = [times[0]]
        for index in 1 ..< values.count where (values[index] as AnyObject) !== (values[index - 1] as AnyObject) {
            keptValues.append(values[index])
            keptTimes.append(times[index])
        }
        guard keptValues.count < values.count else { return }
        keptTimes.append(times[values.count])
        k.values = keptValues
        k.keyTimes = keptTimes
    }

    static let settleTracks = ["opacity", "scale", "scaleX", "scaleY", "rotation", "x", "y"]

    static func shownValues(_ l: CALayer, settling old: LoomKeyframes) -> [(String, Any)] {
        guard old.settle > 0, let shown = l.presentation() else { return [] }
        return settleTracks.compactMap { track in
            guard old.values[track] != nil, let path = keyframePaths[track], let value = shown.value(forKeyPath: path) else { return nil }
            return (path, value)
        }
    }

    static func settle(_ l: CALayer, from shown: [(String, Any)], duration: Double) {
        for (path, value) in shown {
            let a = CABasicAnimation(keyPath: path)
            a.fromValue = value
            a.duration = duration
            l.add(a, forKey: "loom.kf.settle." + path)
        }
    }

    static func isConic(_ g: CAGradientLayer) -> Bool {
        if #available(macOS 10.14, *) { return g.type == .conic }
        return false
    }

    static let listKeys = ["loom.kf.path", "loom.kf.gradientColors", "loom.kf.gradientStops", "loom.kf.startAngle"]

    static func pathMask(_ l: CALayer) -> LoomPathMask? {
        (l.mask as? LoomPathMask) ?? (l.mask?.mask as? LoomPathMask)
    }

    static func gradientLayers(_ l: LoomLayer) -> [LoomGradientLayer] {
        let hosts: [CALayer] = l.paintHost !== l ? [l, l.paintHost] : [l]
        return hosts.flatMap { ($0.sublayers ?? []).compactMap { $0 as? LoomGradientLayer } }
    }

    static func listTargets(_ l: LoomLayer) -> [CALayer] {
        var out: [CALayer] = gradientLayers(l) as [CALayer]
        if let mask = pathMask(l) { out.append(mask) }
        out += pathLayers(l) as [CALayer]
        return out
    }

    static func pathLayers(_ l: LoomLayer) -> [LoomPathLayer] {
        let hosts: [CALayer] = l.paintHost !== l ? [l, l.paintHost] : [l]
        return hosts.flatMap { ($0.sublayers ?? []).compactMap { $0 as? LoomPathLayer } }
    }

    static func conicSamples(_ angles: [Double], times: [Double]?, center: CGPoint, curve: (Int) -> CAMediaTimingFunction) -> ([NSValue], [Double]) {
        let count = angles.count
        let keys = times.flatMap { $0.count == count ? $0 : nil } ?? (0..<count).map { Double($0) / Double(max(1, count - 1)) }
        func point(_ a: Double) -> NSValue { NSValue(point: LoomEffects.conicEnd(center, angle: CGFloat(a))) }
        var points = [point(angles[0])]
        var out = [keys[0]]
        for i in 0..<(count - 1) {
            let f = curve(i)
            var c1: [Float] = [0, 0], c2: [Float] = [0, 0]
            f.getControlPoint(at: 1, values: &c1)
            f.getControlPoint(at: 2, values: &c2)
            let linear = c1 == [0, 0] && c2 == [1, 1]
            let delta = angles[i + 1] - angles[i]
            let n = min(48, max(linear ? 1 : 8, Int(min(48, (abs(delta) / (.pi / 12) - 1e-9).rounded(.up)))))
            for j in 1...n {
                let u = Double(j) / Double(n)
                let eased = linear ? u : LoomTransformComposer.bezier(Double(c1[0]), Double(c1[1]), Double(c2[0]), Double(c2[1]), u)
                points.append(point(angles[i] + delta * eased))
                out.append(keys[i] + (keys[i + 1] - keys[i]) * u)
            }
        }
        return (points, out)
    }

    static func strokeShapes(_ l: LoomLayer) -> [CAShapeLayer] {
        var out: [CAShapeLayer] = []
        var hosts: [CALayer] = [l]
        if l.paintHost !== l { hosts.append(l.paintHost) }
        for host in hosts {
            for sub in host.sublayers ?? [] {
                if let shape = sub as? LoomPathLayer, !out.contains(where: { $0 === shape }) {
                    out.append(shape)
                } else if let border = sub as? LoomBorderLayer, border.strokeColor != nil {
                    out.append(border)
                } else if let vector = sub as? LoomVectorLayer {
                    out.append(contentsOf: vector.strokeLayers)
                }
            }
        }
        if let mask = pathMask(l), mask.strokeColor != nil { out.append(mask) }
        return out
    }

    func collectMatched(_ removed: [Element], retiring: Bool, exitsRetire: Bool = false) {
        var found: [String: (CGRect, LoomLayer?)] = [:]
        swap(&found, &matched)
        found.removeAll(keepingCapacity: true)
        func visit(_ e: Element, _ retiring: Bool) {
            if !e.style.matchedGeometry.isEmpty, let l = e.renderObject as? LoomLayer, l.superlayer != nil {
                let p = l.presentation() ?? l
                let frame = (p.superlayer ?? l.superlayer!).convert(p.frame, to: root)
                found[e.style.matchedGeometry] = (frame, retiring ? l : nil)
            }
            for child in e.children { visit(child, retiring) }
        }
        for root in removed {
            visit(root, retiring || exitsRetire && (Renderer.hasExit(root) || Renderer.ownFade(root) != nil))
        }
        swap(&found, &matched)
    }

    func moveMatched(_ e: Element, _ l: LoomLayer, host: CALayer) -> Bool {
        let id = e.style.matchedGeometry
        guard !id.isEmpty, !matched.isEmpty else { return false }
        var all: [String: (CGRect, LoomLayer?)] = [:]
        swap(&all, &matched)
        let taken = all.removeValue(forKey: id)
        swap(&all, &matched)
        guard let (from, old) = taken else { return false }
        if let old = old {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            old.removeAllAnimations()
            old.isHidden = true
            CATransaction.commit()
        }
        let start = host.convert(from, from: root)
        let curve = e.style.animationCurve ?? (animation > 0 && e.style.animation == 0 ? LoomCurve(kind: .timing("default"), duration: animation, delay: 0) : LoomCurve.standard)
        let position = curve.animation(keyPath: "position", from: NSValue(point: CGPoint(x: start.minX + start.width * l.anchorPoint.x, y: start.minY + start.height * l.anchorPoint.y)))
        let size = curve.animation(keyPath: "bounds.size", from: NSValue(size: start.size))
        if blendingGlassGroupCount > 0 {
            let now = glassPlacementClock()
            LoomGlassPlacementMotion.recordInstallation(of: position, at: now)
            LoomGlassPlacementMotion.recordInstallation(of: size, at: now)
        }
        l.add(position, forKey: LoomNativeFollow.matchedPositionKey)
        l.add(size, forKey: LoomNativeFollow.matchedSizeKey)
        l.noteMatchedMove()
        if !revealShifts.isEmpty { followReveal(e, l) }
        return true
    }

    func springReveal(_ s: ScrollLayer, from: CGFloat, to: CGFloat, pager: Element? = nil, shift: CGFloat = 0) {
        let scale = max(1, s.contentsScale)
        var start = (-from * scale).rounded() / scale
        if s.content.animation(forKey: LoomView.revealKey) != nil, let p = s.content.presentation() { start = p.position.x - shift }
        let from = -start
        s.cancelReveal()
        let a = LoomView.revealSpring("position.x")
        a.speed = Float(a.duration / (pager == nil ? LoomView.revealDuration : LoomPaging.settleDuration))
        a.fromValue = start
        a.toValue = s.content.position.x
        a.isRemovedOnCompletion = true
        a.delegate = LoomAnimationCompletion { [weak s, weak pager, weak self] finished in
            guard let s, s.revealFrom != nil, s.content.animation(forKey: LoomView.revealKey) == nil else { return }
            s.revealFrom = nil
            if finished, let pager { self?.onPagerSettled?(pager) }
        }
        s.content.add(a, forKey: LoomView.revealKey)
        s.noteContentMotion()
        s.revealFrom = CGPoint(x: from, y: 0)
        s.revealTarget = to
        revealShifts[ObjectIdentifier(s)] = from - to
    }

    private func followReveal(_ e: Element, _ l: LoomLayer) {
        var p = e.parent
        while let x = p {
            if x.kind == .hscroll, let s = x.renderObject as? ScrollLayer, let shift = revealShifts[ObjectIdentifier(s)] {
                let a = LoomView.revealSpring("position.x")
                a.speed = Float(a.duration / LoomView.revealDuration)
                a.fromValue = shift
                a.toValue = 0
                a.isAdditive = true
                l.add(a, forKey: "loom.matched.reveal")
                return
            }
            p = x.parent
        }
    }
}

extension LoomLayer {
    func pixelStepAction(forKey event: String, curve: LoomCurve) -> CAAction? {
        if case .spring = curve.kind { return nil }
        return LoomPixelStepAction(curve: curve, from: (presentation() ?? self).value(forKey: event))
    }
}

final class LoomPixelStepAction: NSObject, CAAction {
    let curve: LoomCurve
    let from: Any?

    init(curve: LoomCurve, from: Any?) {
        self.curve = curve
        self.from = from
    }

    static func controlPoints(_ curve: LoomCurve) -> (Double, Double, Double, Double) {
        let f: CAMediaTimingFunction
        switch curve.kind {
        case let .timing(name): f = LoomCurve.standard.timingFunction(name)
        case let .bezier(a, b, c, d): return (a, b, c, d)
        case .spring: f = CAMediaTimingFunction(name: .linear)
        }
        var p1: [Float] = [0, 0], p2: [Float] = [0, 0]
        f.getControlPoint(at: 1, values: &p1)
        f.getControlPoint(at: 2, values: &p2)
        return (Double(p1[0]), Double(p1[1]), Double(p2[0]), Double(p2[1]))
    }

    static func time(forProgress y: Double, _ c: (Double, Double, Double, Double)) -> Double {
        func bez(_ u: Double, _ a: Double, _ b: Double) -> Double { 3 * a * u * (1 - u) * (1 - u) + 3 * b * u * u * (1 - u) + u * u * u }
        var lo = 0.0, hi = 1.0
        for _ in 0..<40 {
            let u = (lo + hi) / 2
            if bez(u, c.1, c.3) < y { lo = u } else { hi = u }
        }
        return bez((lo + hi) / 2, c.0, c.2)
    }

    struct TrackKey: Hashable {
        let keyPath: String
        let from: Double
        let to: Double
        let scale: CGFloat
        let curve: LoomCurve
    }

    static var tracks: [TrackKey: CAAnimation] = [:]

    static func track(keyPath: String, from: Double, to: Double, scale: CGFloat, curve: LoomCurve) -> CAAnimation? {
        let key = TrackKey(keyPath: keyPath, from: from, to: to, scale: scale, curve: curve)
        if let cached = tracks[key] { return cached }
        let made = makeTrack(keyPath: keyPath, from: from, to: to, scale: scale, curve: curve)
        if let made = made {
            if tracks.count >= 64 { tracks.removeAll(keepingCapacity: true) }
            tracks[key] = made
        }
        return made
    }

    static func makeTrack(keyPath: String, from: Double, to: Double, scale: CGFloat, curve: LoomCurve) -> CAAnimation? {
        let s = Double(max(1, scale))
        let a0 = (from * s).rounded() / s, a1 = (to * s).rounded() / s
        guard a0 != a1, to != from else { return nil }
        let c = controlPoints(curve)
        let step = (a1 > a0 ? 1 : -1) / s
        let count = Int(((a1 - a0) / step).rounded())
        guard count > 0, count <= 4096 else { return nil }
        var values: [NSNumber] = [NSNumber(value: a0)]
        var times: [NSNumber] = [0]
        for k in 1...count {
            let mid = a0 + step * (Double(k) - 0.5)
            let y = min(1, max(0, (mid - from) / (to - from)))
            times.append(NSNumber(value: time(forProgress: y, c)))
            values.append(NSNumber(value: a0 + step * Double(k)))
        }
        times.append(1)
        let k = CAKeyframeAnimation(keyPath: keyPath)
        k.calculationMode = .discrete
        k.values = values
        k.keyTimes = times
        k.duration = curve.duration
        return curve.delay > 0 ? LoomCurve.afterCommit(k, delay: curve.delay) : k
    }

    func run(forKey event: String, object anObject: Any, arguments dict: [AnyHashable: Any]?) {
        guard let layer = anObject as? CALayer else { return }
        let scale = layer.contentsScale
        if event == "transform", let a = (from as? NSValue)?.caTransform3DValue {
            let b = layer.transform
            var t = a
            t.m41 = b.m41
            t.m42 = b.m42
            guard CATransform3DEqualToTransform(t, b) else {
                layer.add(curve.animation(keyPath: event, from: NSValue(caTransform3D: a)), forKey: event)
                return
            }
            if let x = LoomPixelStepAction.track(keyPath: "transform.translation.x", from: Double(a.m41), to: Double(b.m41), scale: scale, curve: curve) { layer.add(x, forKey: "transform.x") }
            if let y = LoomPixelStepAction.track(keyPath: "transform.translation.y", from: Double(a.m42), to: Double(b.m42), scale: scale, curve: curve) { layer.add(y, forKey: "transform.y") }
        } else if event == "position", let a = (from as? NSValue)?.pointValue {
            let b = layer.position
            if let x = LoomPixelStepAction.track(keyPath: "position.x", from: Double(a.x), to: Double(b.x), scale: scale, curve: curve) { layer.add(x, forKey: "position.x") }
            if let y = LoomPixelStepAction.track(keyPath: "position.y", from: Double(a.y), to: Double(b.y), scale: scale, curve: curve) { layer.add(y, forKey: "position.y") }
        }
    }
}

private let loomDisabledLayerActions: NSDictionary = {
    let disabled = NSNull()
    return [
        "onOrderIn": disabled,
        "sublayers": disabled,
        "bounds": disabled,
        "frame": disabled,
        "background": disabled,
        "position": disabled,
        "contents": disabled,
        "backgroundColor": disabled,
        "border": disabled,
        "shadowOffset": disabled
    ] as NSDictionary
}()

public extension CAMediaTimingFunctionName {
    static let spring = Self(rawValue: "spring")
}

public extension CALayer {
    func disableActions() {
        setValue(loomDisabledLayerActions, forKey: "actions")
        removeAllAnimations()
    }

    func animateContents() {
        let animation = CABasicAnimation(keyPath: "contents")
        animation.duration = 0.2
        add(animation, forKey: animation.keyPath)
    }

    func apply(_ curve: LoomCurve, keyPath: String, from: Any, to: Any, key: String? = nil, removeOnCompletion: Bool = true, additive: Bool = false, completion: ((Bool) -> Void)? = nil) {
        let animation = curve.animation(keyPath: keyPath, from: from, to: to, additive: additive)
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = removeOnCompletion
        animation.delegate = completion.map(LoomAnimationCompletion.init)
        add(animation, forKey: key ?? keyPath)
    }

    internal func animate(from: Any, to: Any, keyPath: String, timingFunction: CAMediaTimingFunctionName, duration: Double, removeOnCompletion: Bool = true, additive: Bool = false, completion: ((Bool) -> Void)? = nil) {
        let kind: LoomCurve.Kind = timingFunction == .spring ? .spring(mass: 3, stiffness: 1000, damping: 500, springDuration: 0.5) : .timing(timingFunction.rawValue)
        apply(LoomCurve(kind: kind, duration: duration, delay: 0), keyPath: keyPath, from: from, to: to, removeOnCompletion: removeOnCompletion, additive: additive, completion: completion)
    }

    func animateAlpha(from: CGFloat, to: CGFloat, duration: Double, timingFunction: CAMediaTimingFunctionName = .easeOut, removeOnCompletion: Bool = true, completion: ((Bool) -> Void)? = nil) {
        animate(from: Float(from), to: Float(to), keyPath: "opacity", timingFunction: timingFunction, duration: duration, removeOnCompletion: removeOnCompletion, completion: completion)
    }

    func animatePosition(from: CGPoint, to: CGPoint, duration: Double = 0.2, timingFunction: CAMediaTimingFunctionName = .easeOut, removeOnCompletion: Bool = true, additive: Bool = false, completion: ((Bool) -> Void)? = nil) {
        guard from != to else { completion?(true); return }
        animate(from: NSValue(point: from), to: NSValue(point: to), keyPath: "position", timingFunction: timingFunction, duration: duration, removeOnCompletion: removeOnCompletion, additive: additive, completion: completion)
    }

    func animateBounds(from: CGRect, to: CGRect, duration: Double = 0.2, timingFunction: CAMediaTimingFunctionName = .easeOut, removeOnCompletion: Bool = true, completion: ((Bool) -> Void)? = nil) {
        guard from != to else { completion?(true); return }
        animate(from: NSValue(rect: from), to: NSValue(rect: to), keyPath: "bounds", timingFunction: timingFunction, duration: duration, removeOnCompletion: removeOnCompletion, completion: completion)
    }

    internal func shake(_ duration: Double, from: CGPoint, to: CGPoint) {
        let motion = CABasicAnimation(keyPath: "position")
        motion.duration = duration
        motion.repeatCount = 4
        motion.autoreverses = true
        motion.fromValue = NSValue(point: from)
        motion.toValue = NSValue(point: to)
        add(motion, forKey: motion.keyPath)
    }

    private func scaled(_ factor: CGFloat) -> NSValue {
        let scale = contentsScale > 0 ? contentsScale : 2
        let x = floor(frame.width / 2 * scale) / scale
        let y = floor(frame.height / 2 * scale) / scale
        let offset = CATransform3DMakeTranslation(x, y, 0)
        return NSValue(caTransform3D: CATransform3DTranslate(CATransform3DScale(offset, factor, factor, 1), -x, -y, 0))
    }

    internal func animateScaleCenter(from: CGFloat, to: CGFloat, duration: Double, removeOnCompletion: Bool, timingFunction: CAMediaTimingFunctionName) {
        animate(from: scaled(from), to: scaled(to), keyPath: "transform", timingFunction: timingFunction, duration: duration, removeOnCompletion: removeOnCompletion)
    }
}

public extension NSView {
    func _change(pos position: NSPoint, animated: Bool, removeOnCompletion: Bool = true, duration: Double = 0.2, timingFunction: CAMediaTimingFunctionName = CAMediaTimingFunctionName.easeOut, forceAnimateIfHasAnimation: Bool = false, completion: ((Bool) -> Void)? = nil) {
        guard position != frame.origin else {
            completion?(true)
            return
        }
        func animate(_ layer: CALayer) {
            let moving = layer.animation(forKey: "position") != nil
            guard animated || (forceAnimateIfHasAnimation && moving) else {
                layer.removeAnimation(forKey: "position")
                return
            }
            let origin = moving ? layer.presentation()?.frame.origin ?? frame.origin : frame.origin
            layer.animatePosition(from: origin, to: position, duration: duration, timingFunction: timingFunction, removeOnCompletion: removeOnCompletion, completion: completion)
        }
        if self is NSVisualEffectView { layer?.sublayers?.forEach(animate) }
        if let layer { animate(layer) }
        setFrameOrigin(position)
        if !animated { completion?(true) }
    }

    func shake(beep: Bool = true) {
        if let layer {
            let p = layer.position
            layer.shake(0.04, from: CGPoint(x: p.x - 3, y: p.y), to: CGPoint(x: p.x + 3, y: p.y))
        }
        if beep { LoomModalMorph.beep() }
    }

    func _change(size: NSSize, animated: Bool, duration: Double = 0.2, timingFunction: CAMediaTimingFunctionName = .easeOut, completion: ((Bool) -> Void)? = nil) {
        guard size != frame.size else {
            completion?(true)
            return
        }
        if let layer, animated {
            let resizing = layer.animation(forKey: "bounds") != nil || layer.animation(forKey: "bounds.size.height") != nil
            var start = layer.bounds
            if resizing, let presentation = layer.presentation() { start.size = presentation.bounds.size }
            if start.width == size.width {
                layer.removeAnimation(forKey: "bounds")
                layer.animate(from: NSNumber(value: Double(start.height)), to: NSNumber(value: Double(size.height)), keyPath: "bounds.size.height", timingFunction: timingFunction, duration: duration, removeOnCompletion: true, completion: completion)
            } else {
                layer.removeAnimation(forKey: "bounds.size.height")
                layer.animateBounds(from: start, to: CGRect(origin: .zero, size: size), duration: duration, timingFunction: timingFunction, removeOnCompletion: true, completion: completion)
            }
        } else {
            layer?.removeAnimation(forKey: "bounds")
            layer?.removeAnimation(forKey: "bounds.size.height")
        }
        frame.size = size
    }

    func _change(opacity to: CGFloat, animated: Bool = true, removeOnCompletion: Bool = true, duration: Double = 0.2, timingFunction: CAMediaTimingFunctionName = CAMediaTimingFunctionName.easeOut, completion: ((Bool) -> Void)? = nil) {
        guard let layer, layer.opacity != Float(to) else {
            completion?(true)
            return
        }
        if animated {
            let start = layer.animation(forKey: "opacity") == nil ? layer.opacity : layer.presentation()?.opacity ?? layer.opacity
            layer.animateAlpha(from: CGFloat(start), to: to, duration: duration, timingFunction: timingFunction, removeOnCompletion: removeOnCompletion, completion: completion)
        } else {
            layer.removeAnimation(forKey: "opacity")
        }
        layer.opacity = Float(to)
        if !animated { completion?(true) }
    }
}

public func performSubviewRemoval(_ view: NSView, animated: Bool, duration: Double = 0.2, timingFunction: CAMediaTimingFunctionName = .easeOut, scale: Bool = false, completed: ((Bool) -> Void)? = nil) {
    if animated {
        let from = view.layer?.presentation()?.opacity ?? view.layer?.opacity ?? 1
        view.layer?.animateAlpha(from: CGFloat(from), to: 0, duration: duration, timingFunction: timingFunction, removeOnCompletion: false, completion: { [weak view] finish in
            completed?(finish)
            view?.removeFromSuperview()
        })
        if scale {
            view.layer?.animateScaleCenter(from: 1, to: 0.01, duration: duration, removeOnCompletion: false, timingFunction: timingFunction)
        }
    } else {
        view.removeFromSuperview()
    }
}

public func performSublayerRemoval(_ view: CALayer, animated: Bool, duration: Double = 0.2) {
    if animated {
        view.animateAlpha(from: CGFloat(view.opacity), to: 0, duration: duration, timingFunction: .easeOut, removeOnCompletion: false) { [weak view] _ in
            view?.removeFromSuperlayer()
        }
    } else {
        view.removeFromSuperlayer()
    }
}

public enum ContainedViewLayoutTransition {
    case immediate
    case animated(duration: Double, curve: CAMediaTimingFunctionName)

    public var isAnimated: Bool {
        if case .animated = self { return true }
        return false
    }

    public var duration: Double {
        if case let .animated(duration, _) = self { return duration }
        return 0
    }

    public var timingFunction: CAMediaTimingFunctionName {
        if case let .animated(_, curve) = self { return curve }
        return .linear
    }

    public static func named(_ curve: String, duration: Double?) -> ContainedViewLayoutTransition {
        guard let duration else { return .immediate }
        switch curve {
        case "easeInOut": return .animated(duration: duration, curve: .easeInEaseOut)
        case "linear": return .animated(duration: duration, curve: .linear)
        case "spring": return .animated(duration: duration, curve: .spring)
        default: return .animated(duration: duration, curve: .easeOut)
        }
    }
}

public extension ContainedViewLayoutTransition {
    func updateFrame(view: NSView, frame: CGRect, completion: ((Bool) -> Void)? = nil) {
        guard view.frame != frame else { completion?(true); return }
        guard case let .animated(duration, _) = self else {
            view.frame = frame
            completion?(true)
            return
        }
        if view is NSVisualEffectView {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = duration
                context.timingFunction = timingFunction == .spring
                    ? CAMediaTimingFunction(controlPoints: 0.5, 1.0 + 0.4 / 3.0, 1.0, 1.0)
                    : CAMediaTimingFunction(name: timingFunction)
                context.allowsImplicitAnimation = view is NSVisualEffectView
                view.animator().frame = frame
            }, completionHandler: { completion?(true) })
            return
        }
        let resizing = view.frame.size != frame.size
        view._change(size: frame.size, animated: true, duration: duration, timingFunction: timingFunction, completion: resizing ? completion : nil)
        view._change(pos: frame.origin, animated: true, duration: duration, timingFunction: timingFunction, completion: resizing ? nil : completion)
    }

    func updateFrame(layer: CALayer, frame: CGRect) {
        let kind: LoomCurve.Kind = timingFunction == .spring ? .spring(mass: 3, stiffness: 1000, damping: 500, springDuration: 0.5) : .timing(timingFunction.rawValue)
        LoomCurve.place(layer, in: frame, curve: isAnimated ? LoomCurve(kind: kind, duration: duration, delay: 0) : nil)
    }

    func updateAlpha(layer: CALayer, alpha: CGFloat, completion: ((Bool) -> Void)? = nil) {
        let previous = layer.presentation()?.opacity ?? layer.opacity
        layer.opacity = Float(alpha)
        guard isAnimated else { completion?(true); return }
        layer.animateAlpha(from: CGFloat(previous), to: alpha, duration: duration, timingFunction: timingFunction, completion: completion)
    }
}
