import AppKit
import LoomCore

struct LoomLinearOptions: Equatable {
    enum Align { case bottom, center, top }

    var align: Align = .bottom
    var round = false
    var radius: CGFloat?
    var minimum = false
    var fetching: CGFloat = 0
    var fetchingColor: Value = .null
    var ranges: [Range<CGFloat>] = []
    var preview: CGFloat?
    var previewColor: Value = .null
    var scrubber = ""
    var live = true
    var scrubUsesControlWidth = false

    struct Playback: Equatable {
        var duration: Double
        var begin: Double?
        var offset: Double
        var speed: Float
        var seek: Int?
    }

    init(_ v: Value) {
        guard case let .record(r) = v else { return }
        for (k, value) in r {
            switch k {
            case "align":
                switch value.text {
                case "center": align = .center
                case "top": align = .top
                default: align = .bottom
                }
            case "round": round = value.isTruthy
            case "radius": radius = value.asDouble.map { CGFloat($0) }
            case "minimum": minimum = value.isTruthy
            case "fetching": fetching = value.asDouble.map { CGFloat($0) } ?? 0
            case "fetchingColor": fetchingColor = value
            case "preview": preview = value.asDouble.map { CGFloat($0) }
            case "previewColor": previewColor = value
            case "scrubber": scrubber = value.text
            case "live": live = value.isTruthy
            case "scrubUsesControlWidth": scrubUsesControlWidth = value.isTruthy
            case "ranges":
                ranges = (value.asList ?? []).compactMap { item in
                    guard let pair = item.asList, pair.count == 2, let a = pair[0].asDouble, let b = pair[1].asDouble, a <= b else { return nil }
                    return CGFloat(a)..<CGFloat(b)
                }
            default: break
            }
        }
    }

    private static let durationField = LoomFieldSite.make("duration")
    private static let beginField = LoomFieldSite.make("begin")
    private static let offsetField = LoomFieldSite.make("offset")
    private static let speedField = LoomFieldSite.make("speed")
    private static let seekField = LoomFieldSite.make("seek")

    static func playback(_ v: Value) -> Playback? {
        guard case let .record(p) = v, let duration = durationField.read(p).asDouble else { return nil }
        return Playback(duration: duration, begin: beginField.read(p).asDouble, offset: offsetField.read(p).asDouble ?? 0, speed: Float(speedField.read(p).asDouble ?? 1), seek: seekField.read(p).asDouble.flatMap { Int(exactly: $0.rounded(.towardZero)) })
    }

}

final class LoomLinearLayer: CALayer {
    var appliedFrame = CGRect(x: 0, y: 0, width: -1, height: -1)
    var appliedRadius: CGFloat = 0

    override func setNeedsLayout() {}
}

final class LoomLinearBar {
    static let widthKey = "trackWidth" as NSString as String
    static let positionKey = "position" as NSString as String

    let container = LoomLinearBar.plain()
    private let fetchingLayer = LoomLinearBar.track()
    private let previewLayer = LoomLinearBar.track()
    private let progressLayer = LoomLinearBar.track()
    private var rangeLayers: [LoomLinearLayer] = []
    private let scrubber = LoomLinearBar.plain()
    private var hasScrubber = false
    private var options = LoomLinearOptions(.null)
    private var optionsSource: Value = .null
    private var playback: LoomLinearOptions.Playback?
    private var progress: CGFloat = 0
    private var height: CGFloat = 4
    private var insets = Insets()
    private var containerWidth: CGFloat = -1
    var scrubbing: CGFloat?
    var now: () -> CFTimeInterval = { CACurrentMediaTime() }

    private struct Applied: Equatable {
        let seek: Int?
        let duration: Double
        let begin: Double
        let offset: Double
        let speed: Float
        let width: CGFloat
        let scrubber: CGRect

        func drift(from b: Applied) -> Double { (offset - b.offset) + (b.begin - begin) * Double(speed) }
        var end: Double { begin + (duration - offset) / Double(speed) }
    }
    private var applied: Applied?
    private var appliedSource: LoomLinearOptions.Playback?

    static func plain() -> LoomLinearLayer {
        let l = LoomLinearLayer()
        l.anchorPoint = .zero
        l.delegate = LoomActionlessDelegate.shared
        l.appliedFrame = CGRect(origin: l.position, size: l.bounds.size)
        return l
    }

    static func track() -> LoomLinearLayer {
        let l = plain()
        l.edgeAntialiasingMask = []
        l.masksToBounds = true
        l.isOpaque = true
        l.loomContinuousCorners = true
        return l
    }

    init() {
        container.masksToBounds = true
        container.loomContinuousCorners = true
        container.addSublayer(fetchingLayer)
        previewLayer.isHidden = true
        container.addSublayer(previewLayer)
        container.addSublayer(progressLayer)
    }

    var current: CGFloat { scrubbing ?? progress }

    func attach(to host: CALayer) {
        guard container.superlayer !== host else { return }
        host.addSublayer(container)
        host.addSublayer(scrubber)
    }

    func detach() {
        container.removeFromSuperlayer()
        scrubber.removeFromSuperlayer()
        reset()
    }

    func reset() {
        for l in [progressLayer, fetchingLayer, scrubber] + rangeLayers { l.removeAllAnimations() }
        applied = nil
        appliedSource = nil
        scrubbing = nil
        containerWidth = -1
        optionsSource = .null
        playback = nil
        laidOut = false
        painted = Paint()
        paintedValid = false
        widthAnimated = false
        positionAnimated = false
        scrubberName = ""
    }

    func containerFrame(in bounds: CGRect, scale: CGFloat) -> CGRect {
        let w = bounds.width - insets.leading - insets.trailing
        switch options.align {
        case .bottom: return CGRect(x: insets.leading, y: bounds.height - height, width: w, height: height)
        case .top: return CGRect(x: insets.leading, y: 0, width: w, height: height)
        case .center: return CGRect(x: insets.leading, y: LoomLinearBar.floor((bounds.height - height) / 2, scale), width: w, height: height)
        }
    }

    func fraction(atX x: CGFloat, bounds: CGRect, scale: CGFloat) -> CGFloat {
        let c = containerFrame(in: bounds, scale: scale)
        guard c.width > 0 else { return 0 }
        return min(max(max(x - c.minX, 0) / c.width, 0), 1)
    }

    func scrubFraction(atX x: CGFloat, bounds: CGRect, scale: CGFloat) -> Double {
        guard options.scrubUsesControlWidth else { return Double(Float(fraction(atX: x, bounds: bounds, scale: scale))) }
        guard bounds.width > 0 else { return 0 }
        return Double(min(max((x - bounds.minX) / bounds.width, 0), 1))
    }

    static func floor(_ v: CGFloat, _ scale: CGFloat) -> CGFloat {
        let s = max(1, scale)
        return (v * s).rounded(.down) / s
    }

    private struct Paint: Equatable {
        var progress: CGColor?
        var container: CGColor?
        var fetching: CGColor?
        var preview: CGColor?
    }
    private var painted = Paint()
    private var paintedValid = false
    private var paintedTint: ColorRef?
    private var paintedBackground: ColorRef?
    private var paintedFetching: Value = .null
    private var paintedPreview: Value = .null
    private var widthAnimated = false
    private var positionAnimated = false
    private var scrubberName = ""
    private var laidOut = false
    private var laidBounds = CGRect.zero
    private var laidScale: CGFloat = 0
    private var laidValue: CGFloat = 0
    private var laidHeight: CGFloat = 0
    private var laidInsets = Insets()
    private var laidPlayback = false
    private var laidContainer = CGRect.zero
    private var playbackPending = false

    private static func set(_ l: LoomLinearLayer, _ frame: CGRect) {
        let old = l.appliedFrame
        if old == frame { return }
        l.appliedFrame = frame
        if old.origin != frame.origin { l.position = frame.origin }
        if old.size != frame.size { l.bounds = CGRect(origin: .zero, size: frame.size) }
    }

    private static func set(_ l: LoomLinearLayer, radius: CGFloat) {
        if l.appliedRadius != radius {
            l.appliedRadius = radius
            l.cornerRadius = radius
        }
    }

    func acceptsMotion(linear: Value) -> Bool { paintedValid && linear == optionsSource }

    func motion(playback v: Value, fraction: CGFloat, lineWidth: CGFloat, bounds: CGRect, scale: CGFloat, curve: LoomCurve?) {
        updatePlayback(v)
        height = lineWidth
        let previous = progress
        progress = fraction.isNaN ? 1 : fraction
        layout(bounds: bounds, scale: scale, animateFrom: curve != nil && playback == nil && scrubbing == nil ? previous : nil, curve: curve)
    }

    private func updatePlayback(_ v: Value) {
        let next = LoomLinearOptions.playback(v)
        guard next != playback else { return }
        if (next == nil) != (playback == nil) { laidOut = false } else { playbackPending = true }
        playback = next
    }

    func configure(_ s: Style, theme: LoomTheme, fraction: CGFloat, lineWidth: CGFloat, bounds: CGRect, scale: CGFloat, curve: LoomCurve?, images: ((String) -> CGImage?)?) {
        if s.linear != optionsSource {
            options = LoomLinearOptions(s.linear)
            optionsSource = s.linear
            laidOut = false
        }
        updatePlayback(s.playback)
        height = lineWidth
        if insets != s.padding { insets = s.padding }
        let previous = progress
        progress = fraction.isNaN ? 1 : fraction
        if paintedValid, paintedTint == s.tint, paintedBackground == s.background, paintedFetching == options.fetchingColor, paintedPreview == options.previewColor {
        } else {
            paintedValid = true
            paintedTint = s.tint
            paintedBackground = s.background
            paintedFetching = options.fetchingColor
            paintedPreview = options.previewColor
            let paint = Paint(progress: theme.color(s.tint, default: "accent"), container: theme.colorOrNil(s.background), fetching: theme.color(ColorRef(options.fetchingColor), default: "disabledTrack"), preview: theme.colorOrNil(ColorRef(options.previewColor)))
            painted = paint
            progressLayer.backgroundColor = paint.progress
            container.backgroundColor = paint.container
            fetchingLayer.backgroundColor = paint.fetching
            for l in rangeLayers { l.backgroundColor = paint.fetching }
            previewLayer.backgroundColor = paint.preview
        }
        if options.scrubber != scrubberName || (hasScrubber && scrubber.contentsScale != scale) {
            scrubberName = options.scrubber
            laidOut = false
            if !options.scrubber.isEmpty, let image = images?(options.scrubber) {
                hasScrubber = true
                scrubber.isHidden = false
                scrubber.contents = image
                scrubber.contentsScale = scale
                scrubber.bounds = CGRect(x: 0, y: 0, width: CGFloat(image.width) / max(1, scale), height: CGFloat(image.height) / max(1, scale))
                scrubber.appliedFrame.size = scrubber.bounds.size
            } else {
                hasScrubber = false
                scrubber.isHidden = true
                scrubber.contents = nil
            }
        }
        layout(bounds: bounds, scale: scale, animateFrom: curve != nil && playback == nil && scrubbing == nil ? previous : nil, curve: curve)
    }

    func layout(bounds: CGRect, scale: CGFloat, animateFrom: CGFloat? = nil, curve: LoomCurve? = nil) {
        let value = current
        if animateFrom == nil, laidOut, laidBounds == bounds, laidScale == scale, laidHeight == height, laidInsets == insets {
            if laidValue == value, !playbackPending { return }
            if laidPlayback, let playback, scrubbing == nil, keepsPlaybackLayout(from: laidValue, to: value) {
                laidValue = value
                playbackPending = false
                applyPlayback(playback, container: laidContainer)
                return
            }
        }
        playbackPending = false
        laidPlayback = false
        laidOut = true
        laidBounds = bounds
        laidScale = scale
        laidValue = value
        laidHeight = height
        laidInsets = insets
        let c = containerFrame(in: bounds, scale: scale)
        if c.width != containerWidth {
            applied = nil
            appliedSource = nil
            for l in [progressLayer, fetchingLayer] + rangeLayers { l.removeAnimation(forKey: LoomLinearBar.widthKey) }
            scrubber.removeAnimation(forKey: LoomLinearBar.positionKey)
            containerWidth = c.width
        }
        LoomLinearBar.set(container, c)
        LoomLinearBar.set(container, radius: options.round ? c.height / 2 : 0)
        let width = LoomLinearBar.floor(max(c.width * value, options.minimum ? height : 0), scale)
        let fetchWidth = LoomLinearBar.floor(c.width * options.fetching, scale)
        LoomLinearBar.set(fetchingLayer, CGRect(x: 0, y: 0, width: max(0, fetchWidth), height: max(0, height)))
        LoomLinearBar.set(fetchingLayer, radius: options.round ? height / 2 : 0)
        if !options.ranges.isEmpty || !rangeLayers.isEmpty {
            var visibleCount = 0
            for r in options.ranges where r.contains(value) { visibleCount += 1 }
            let visible = visibleCount == options.ranges.count ? options.ranges : options.ranges.filter { $0.contains(value) }
            while rangeLayers.count > visible.count { rangeLayers.removeLast().removeFromSuperlayer() }
            while rangeLayers.count < visible.count {
                let l = LoomLinearBar.track()
                l.backgroundColor = painted.fetching
                container.insertSublayer(l, below: previewLayer)
                rangeLayers.append(l)
            }
            for (l, r) in zip(rangeLayers, visible) {
                LoomLinearBar.set(l, CGRect(x: r.lowerBound * c.width, y: LoomLinearBar.floor((c.height - height) / 2, scale), width: (r.upperBound - r.lowerBound) * c.width, height: height))
                LoomLinearBar.set(l, radius: options.round ? height / 2 : 0)
            }
        }
        if let preview = options.preview {
            let p = min(max(preview.isNaN ? 0 : preview, 0), 1)
            LoomLinearBar.set(previewLayer, CGRect(x: 0, y: 0, width: LoomLinearBar.floor(c.width * p, scale), height: height))
            let hidden = p <= min(max(value.isNaN ? 0 : value, 0), 1)
            if previewLayer.isHidden != hidden { previewLayer.isHidden = hidden }
        } else if !previewLayer.isHidden {
            previewLayer.isHidden = true
        }
        LoomLinearBar.set(progressLayer, radius: options.radius ?? (options.round ? height / 2 : 0))
        let scrubberX = max(0, min(c.minX + width - scrubber.bounds.width / 2, c.maxX - scrubber.bounds.width))
        let scrubberY = LoomLinearBar.floor((bounds.height - scrubber.bounds.height) / 2, scale)
        let scrubberFrame = CGRect(origin: CGPoint(x: scrubberX, y: scrubberY), size: scrubber.bounds.size)
        let progressFrame = CGRect(x: 0, y: 0, width: width, height: height)
        if let playback, scrubbing == nil {
            laidPlayback = true
            laidContainer = c
            LoomLinearBar.set(progressLayer, CGRect(x: 0, y: 0, width: c.width, height: height))
            if hasScrubber { LoomLinearBar.set(scrubber, CGRect(origin: CGPoint(x: c.maxX - scrubber.bounds.width / 2, y: scrubberY), size: scrubber.bounds.size)) }
            applyPlayback(playback, container: c)
            return
        }
        if applied != nil || appliedSource != nil {
            applied = nil
            appliedSource = nil
            progressLayer.removeAllAnimations()
            scrubber.removeAllAnimations()
        }
        let animating = widthAnimated && progressLayer.animation(forKey: LoomLinearBar.widthKey) != nil
        if !animating { widthAnimated = false }
        let fromWidth = animating ? (progressLayer.presentation()?.bounds.width ?? progressLayer.bounds.width) : progressLayer.bounds.width
        LoomLinearBar.set(progressLayer, progressFrame)
        if let curve, animateFrom != nil, abs(fromWidth - width) > CGFloat.ulpOfOne {
            progressLayer.add(curve.animation(keyPath: "bounds.size.width", from: NSNumber(value: Double(fromWidth)), to: NSNumber(value: Double(width))), forKey: LoomLinearBar.widthKey)
            widthAnimated = true
        } else if animateFrom == nil, animating {
            progressLayer.removeAnimation(forKey: LoomLinearBar.widthKey)
        }
        guard hasScrubber else { return }
        let moving = positionAnimated && scrubber.animation(forKey: LoomLinearBar.positionKey) != nil
        if !moving { positionAnimated = false }
        let fromOrigin = moving ? (scrubber.presentation()?.position ?? scrubber.position) : scrubber.position
        LoomLinearBar.set(scrubber, scrubberFrame)
        if let curve, animateFrom != nil, fromOrigin != scrubber.position {
            let a = CABasicAnimation(keyPath: "position")
            a.fromValue = NSValue(point: fromOrigin)
            a.toValue = NSValue(point: scrubber.position)
            a.duration = 0.2
            a.timingFunction = curve.timingFunctionOrLinear
            scrubber.add(a, forKey: LoomLinearBar.positionKey)
            positionAnimated = true
        } else if animateFrom == nil, moving {
            scrubber.removeAnimation(forKey: LoomLinearBar.positionKey)
        }
    }

    private func keepsPlaybackLayout(from a: CGFloat, to b: CGFloat) -> Bool {
        for r in options.ranges where r.contains(a) != r.contains(b) { return false }
        if let preview = options.preview {
            let p = min(max(preview.isNaN ? 0 : preview, 0), 1)
            if (p <= min(max(a.isNaN ? 0 : a, 0), 1)) != (p <= min(max(b.isNaN ? 0 : b, 0), 1)) { return false }
        }
        return true
    }

    private func runAttached(at t: Double) -> Bool {
        guard let a = applied, widthAnimated, !hasScrubber || positionAnimated, a.speed <= 0 || t < a.end else { return false }
        return progressLayer.animation(forKey: LoomLinearBar.widthKey) != nil && (!hasScrubber || scrubber.animation(forKey: LoomLinearBar.positionKey) != nil)
    }

    private func applyPlayback(_ p: LoomLinearOptions.Playback, container c: CGRect) {
        let t = now()
        let attached = runAttached(at: t)
        if appliedSource == p, attached { return }
        var run = p
        if p.begin == nil, appliedSource == p, let a = applied {
            run.begin = a.begin
            run.offset = a.offset
        }
        appliedSource = p
        let next = Applied(seek: p.seek, duration: p.duration, begin: run.begin ?? t, offset: run.offset, speed: p.speed, width: c.width, scrubber: scrubber.appliedFrame)
        if let a = applied, attached, a.seek == next.seek, a.speed == next.speed, a.duration == next.duration, a.width == next.width, a.scrubber == next.scrubber {
            if abs(a.drift(from: next)) < 0.2 { return }
        }
        if next.speed > 0, t >= next.end {
            if widthAnimated {
                progressLayer.removeAnimation(forKey: LoomLinearBar.widthKey)
                widthAnimated = false
            }
            if positionAnimated {
                scrubber.removeAnimation(forKey: LoomLinearBar.positionKey)
                positionAnimated = false
            }
            applied = nil
            return
        }
        progressLayer.add(LoomLinearBar.playback("bounds.size.width", from: NSNumber(value: 0), to: NSNumber(value: Double(c.width)), run), forKey: LoomLinearBar.widthKey)
        widthAnimated = true
        if hasScrubber {
            let y = scrubber.frame.minY
            positionAnimated = true
            scrubber.add(LoomLinearBar.playback("position", from: NSValue(point: CGPoint(x: c.minX - scrubber.bounds.width / 2, y: y)), to: NSValue(point: CGPoint(x: c.maxX - scrubber.bounds.width / 2, y: y)), run), forKey: LoomLinearBar.positionKey)
        }
        applied = next
    }

    func revive() {
        guard applied != nil, let appliedSource else { return }
        applyPlayback(appliedSource, container: laidContainer)
    }

    static func playback(_ keyPath: String, from: Any, to: Any, _ p: LoomLinearOptions.Playback) -> CABasicAnimation {
        let a = CABasicAnimation(keyPath: keyPath)
        a.fromValue = from
        a.toValue = to
        a.duration = p.duration
        a.fillMode = .both
        a.speed = p.speed
        a.timeOffset = p.offset
        a.isAdditive = false
        if let begin = p.begin { a.beginTime = begin }
        return a
    }

    var isPlaying: Bool { applied != nil }
    var live: Bool { options.live }

    func scrub(_ f: CGFloat?, bounds: CGRect, scale: CGFloat) {
        scrubbing = f
        laidOut = false
        progressLayer.removeAllAnimations()
        scrubber.removeAllAnimations()
        applied = nil
        appliedSource = nil
        layout(bounds: bounds, scale: scale)
    }
}

extension LoomCurve {
    var timingFunctionOrLinear: CAMediaTimingFunction {
        if case let .timing(name) = kind { return timingFunction(name) }
        if case let .bezier(x1, y1, x2, y2) = kind { return CAMediaTimingFunction(controlPoints: Float(x1), Float(y1), Float(x2), Float(y2)) }
        return CAMediaTimingFunction(name: .linear)
    }
}
