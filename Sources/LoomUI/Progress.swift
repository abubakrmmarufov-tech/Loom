import AppKit
import LoomGeometry
import LoomCore

struct RadialPaint: Hashable {
    var diameter: CGFloat
    var scale: CGFloat
    var imageScale: CGFloat = 2
    var background: CGColor?
    var foreground: CGColor
    var lineWidth: CGFloat
    var twist: Bool
    var clockwise: Bool
    var cutout: Bool
    var cancelIcon: CGImage?
    var iconOffset: CGPoint
    var badge: CGRect?

    var blend: CGBlendMode { cutout ? .clear : .normal }

    func fading(_ alpha: CGFloat) -> CGBlendMode { alpha < 1 && cutout ? .destinationOut : blend }

    func focus(_ image: CGImage) -> CGRect {
        let factor = max(1, imageScale)
        return RadialProgressGlyphGeometry.iconFrame(diameter: diameter, size: CGSize(width: CGFloat(image.width) / factor, height: CGFloat(image.height) / factor), offset: iconOffset)
    }
}

enum RadialRaster {
    enum Part: Hashable { case body(RadialBodyKey, ObjectIdentifier?, ObjectIdentifier?), ring(RadialRingKey), cut(RadialRingKey) }
    struct Key: Hashable {
        let paint: RadialPaint
        let part: Part
    }

    static let cache = LoomImageCache<Key>(byteLimit: LoomProgressControlPlan.cacheByteLimit, countLimit: LoomProgressControlPlan.cacheCountLimit)

    static func make(_ p: RadialPaint, _ draw: (CGContext) -> Void) -> CGImage? {
        let d = p.diameter
        guard let (pw, ph) = LoomRuntimeLimits.bitmap(width: d, height: d, scale: p.scale), let ctx = LoomRasterSpace.context(width: pw, height: ph) else { return nil }
        ctx.scaleBy(x: p.scale, y: p.scale)
        ctx.translateBy(x: 0, y: d)
        ctx.scaleBy(x: 1, y: -1)
        draw(ctx)
        return ctx.makeImage()
    }

    static func isEmpty(_ p: RadialPaint, _ part: Part) -> Bool {
        if case let .ring(r) = part { return LoomProgressControlPlan.isEmptyRingPart(alpha: r.alpha, cutout: p.cutout, hasBadge: p.badge != nil) }
        return false
    }

    static func draw(_ ctx: CGContext, _ p: RadialPaint, _ part: Part, icon: (String) -> CGImage?) {
        switch part {
        case let .body(k, _, _):
            body(ctx, p, k, icon: icon)
        case let .ring(r):
            if LoomProgressControlPlan.shouldDrawRing(alpha: r.alpha, cutout: p.cutout) { ring(ctx, p, alpha: r.alpha, progress: r.progress) }
            clearBadge(ctx, p)
        case let .cut(r):
            ctx.setFillColor(LoomTheme.rgb(0))
            ctx.fill(CGRect(x: 0, y: 0, width: p.diameter, height: p.diameter))
            if r.alpha > 0 { ring(ctx, p, alpha: r.alpha, progress: r.progress) }
        }
    }

    static func image(_ p: RadialPaint, _ part: Part, cached: Bool, icon: (String) -> CGImage?) -> CGImage? {
        let key = Key(paint: p, part: part)
        if cached, let hit = cache.get(key) { return hit }
        let made = isEmpty(p, part) ? nil : make(p) { draw($0, p, part, icon: icon) }
        if cached { cache.set(key, made) }
        return made
    }

    static func clearBadge(_ ctx: CGContext, _ p: RadialPaint) {
        guard let badge = p.badge else { return }
        ctx.saveGState()
        ctx.addPath(CGPath(ellipseIn: badge, transform: nil))
        ctx.clip()
        ctx.clear(badge)
        ctx.restoreGState()
    }

    static func ring(_ ctx: CGContext, _ p: RadialPaint, alpha: CGFloat, progress: CGFloat) {
        let alpha = LoomProgressControlPlan.clampedAlpha(alpha)
        let d = p.diameter
        ctx.saveGState()
        ctx.setBlendMode(p.fading(alpha))
        ctx.setAlpha(alpha)
        ctx.setStrokeColor(p.foreground)
        let pathDiameter = RadialProgressGlyphGeometry.ringPathDiameter(diameter: d, lineWidth: p.lineWidth, twist: p.twist)
        ctx.addArc(center: CGPoint(x: d / 2, y: LoomProgressControlPlan.ringCenterY(diameter: d, scale: p.scale)), radius: pathDiameter / 2, startAngle: 2 * .pi * progress - .pi / 2, endAngle: -.pi / 2, clockwise: p.clockwise)
        ctx.setLineWidth(p.lineWidth)
        ctx.setLineCap(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }

    static func body(_ ctx: CGContext, _ p: RadialPaint, _ k: RadialBodyKey, icon: (String) -> CGImage?) {
        let d = p.diameter
        if let back = p.background {
            ctx.setFillColor(back)
            ctx.fillEllipse(in: CGRect(x: 0, y: 0, width: d, height: d))
        }
        if let old = k.old {
            content(ctx, p, old, alpha: k.oldAlpha, scale: k.oldScale, icon: icon)
            content(ctx, p, k.content, alpha: k.alpha, scale: k.scale, icon: icon)
        } else if let flow = k.flow, case let .morph(v, _) = k.content {
            morph(ctx, p, value: v, includeStem: false)
            flowArrow(ctx, p, value: flow)
        } else {
            content(ctx, p, k.content, alpha: 1, scale: 1, icon: icon)
        }
        clearBadge(ctx, p)
    }

    static func content(_ ctx: CGContext, _ p: RadialPaint, _ c: RadialFrame.Content, alpha: CGFloat, scale: CGFloat, icon: (String) -> CGImage?) {
        switch c {
        case let .morph(v, stem): morph(ctx, p, value: v, alpha: alpha, scale: scale, includeStem: stem)
        case let .glyph(g): glyph(ctx, p, g, alpha: alpha, scale: scale, icon: icon)
        }
    }

    static func around(_ ctx: CGContext, _ d: CGFloat, scale: CGFloat) {
        guard LoomProgressControlPlan.shouldScaleAroundCenter(scale: scale) else { return }
        ctx.translateBy(x: d / 2, y: d / 2)
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -d / 2, y: -d / 2)
    }

    static func morph(_ ctx: CGContext, _ p: RadialPaint, value: CGFloat, alpha: CGFloat = 1, scale: CGFloat = 1, includeStem: Bool = true) {
        guard LoomProgressControlPlan.shouldDrawMorph(alpha: alpha) else { return }
        let d = p.diameter
        let g = RadialProgressGlyphGeometry.morph(diameter: d, ringInnerRadius: RadialProgressGlyphGeometry.ringInnerRadius(diameter: d, lineWidth: p.lineWidth, twist: p.twist), value: value)
        ctx.saveGState()
        if alpha < 1 { ctx.setAlpha(alpha) }
        around(ctx, d, scale: scale)
        ctx.setBlendMode(p.fading(alpha))
        ctx.setStrokeColor(p.foreground)
        ctx.setLineWidth(g.lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        if LoomProgressControlPlan.shouldDrawStem(includeStem: includeStem, length: g.stem.length) {
            ctx.move(to: g.stem.from.cgPoint)
            ctx.addLine(to: g.stem.to.cgPoint)
            ctx.strokePath()
        }
        ctx.move(to: g.first.from.cgPoint)
        ctx.addLine(to: g.first.to.cgPoint)
        ctx.move(to: g.second.to.cgPoint)
        ctx.addLine(to: g.second.from.cgPoint)
        ctx.strokePath()
        ctx.restoreGState()
    }

    static func flowPath(_ p: RadialPaint) -> RadialProgressFlowPath {
        RadialProgressFlowCache.path(diameter: p.diameter, center: LoomPoint(x: p.diameter / 2, y: LoomProgressControlPlan.ringCenterY(diameter: p.diameter, scale: p.scale)), radius: RadialProgressGlyphGeometry.ringPathDiameter(diameter: p.diameter, lineWidth: p.lineWidth, twist: p.twist) / 2)
    }

    static func flowArrow(_ ctx: CGContext, _ p: RadialPaint, value: CGFloat) {
        let path = flowPath(p)
        let back = path.travel(value)
        ctx.saveGState()
        ctx.setBlendMode(p.fading(1))
        ctx.setStrokeColor(p.foreground)
        ctx.setLineWidth(path.arrowLineWidth + (p.lineWidth - path.arrowLineWidth) * value)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let points = path.segment(from: back, to: back + path.stemLength)
        if let start = points.first { ctx.move(to: start.cgPoint) }
        for point in points.dropFirst() { ctx.addLine(to: point.cgPoint) }
        ctx.strokePath()
        ctx.restoreGState()
    }

    static func iconImage(_ ctx: CGContext, _ image: CGImage, in f: CGRect, blend: CGBlendMode) {
        if blend == .clear {
            ctx.clip(to: f, mask: image)
            ctx.clear(f)
        } else if blend == .destinationOut {
            ctx.clip(to: f, mask: image)
            ctx.setBlendMode(blend)
            ctx.setFillColor(LoomTheme.rgb(0))
            ctx.fill(f)
        } else {
            ctx.setBlendMode(blend)
            ctx.draw(image, in: f)
        }
    }

    static func glyph(_ ctx: CGContext, _ p: RadialPaint, _ g: RadialGlyph, alpha: CGFloat, scale: CGFloat, icon: (String) -> CGImage?) {
        guard alpha > 0.001 else { return }
        let d = p.diameter
        let blend = p.fading(alpha)
        ctx.saveGState()
        if alpha < 1 { ctx.setAlpha(alpha) }
        around(ctx, d, scale: scale)
        switch g {
        case .none, .impossible:
            break
        case .success:
            let check = RadialProgressCheckmark(diameter: d)
            ctx.setBlendMode(blend)
            ctx.setStrokeColor(p.foreground)
            ctx.setLineWidth(check.lineWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.setMiterLimit(10)
            ctx.move(to: check.tip.cgPoint)
            ctx.addLine(to: check.corner.cgPoint)
            ctx.addLine(to: check.start.cgPoint)
            ctx.strokePath()
        case .fetching:
            if let image = p.cancelIcon {
                iconImage(ctx, image, in: p.focus(image), blend: blend)
            } else {
                ctx.setBlendMode(blend)
                let cross = RadialProgressGlyphGeometry.cross(diameter: d, ringInnerRadius: RadialProgressGlyphGeometry.ringInnerRadius(diameter: d, lineWidth: p.lineWidth, twist: p.twist))
                ctx.setStrokeColor(p.foreground)
                ctx.setLineWidth(cross.lineWidth)
                ctx.setLineCap(.round)
                ctx.move(to: cross.first.from.cgPoint)
                ctx.addLine(to: cross.first.to.cgPoint)
                ctx.strokePath()
                ctx.move(to: cross.second.from.cgPoint)
                ctx.addLine(to: cross.second.to.cgPoint)
                ctx.strokePath()
            }
        case .remote:
            let arrow = RadialProgressGlyphGeometry.arrow(diameter: d)
            ctx.saveGState()
            ctx.setBlendMode(blend)
            ctx.setStrokeColor(p.foreground)
            ctx.setLineWidth(arrow.lineWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.move(to: arrow.stem.from.cgPoint)
            ctx.addLine(to: arrow.stem.to.cgPoint)
            ctx.strokePath()
            ctx.move(to: arrow.first.from.cgPoint)
            ctx.addLine(to: arrow.first.to.cgPoint)
            ctx.addLine(to: arrow.second.from.cgPoint)
            ctx.strokePath()
            ctx.restoreGState()
        case .play:
            ctx.setFillColor(p.foreground)
            ctx.setBlendMode(blend)
            let size = RadialProgressPlayShape.size, scale = RadialProgressPlayShape.scale(diameter: d)
            let origin = RadialProgressPlayShape.origin(diameter: d)
            ctx.translateBy(x: origin.x, y: origin.y)
            if scale != 1 {
                ctx.translateBy(x: size.width / 2, y: size.height / 2)
                ctx.scaleBy(x: scale, y: scale)
                ctx.translateBy(x: -size.width / 2, y: -size.height / 2)
            }
            ctx.move(to: RadialProgressPlayShape.start.cgPoint)
            for step in RadialProgressPlayShape.steps {
                switch step {
                case let .line(to: point): ctx.addLine(to: point.cgPoint)
                case let .curve(to: point, control1: a, control2: b): ctx.addCurve(to: point.cgPoint, control1: a.cgPoint, control2: b.cgPoint)
                }
            }
            ctx.fillPath()
        case let .icon(name):
            if let image = icon(name) { iconImage(ctx, image, in: p.focus(image), blend: blend) }
        }
        ctx.restoreGState()
    }
}

final class RadialPartLayer: CALayer {
    weak var owner: RadialProgressLayer?
    var part: RadialRaster.Part?
    var drawn = false

    override func draw(in ctx: CGContext) {
        guard let owner = owner, let p = owner.paint, let part = part else { return }
        RadialRaster.draw(ctx, p, part, icon: { [weak owner] in owner?.images?($0) })
    }
}

final class RadialTicker {
    private static var key = 0
    static let viewportMargin: CGFloat = 64
    private let layers = NSHashTable<RadialProgressLayer>.weakObjects()
    private var cancel: (() -> Void)?
    private(set) var clock: LoomFrameClock?
    private weak var view: NSView?

    static func ticker(for view: NSView) -> RadialTicker? { objc_getAssociatedObject(view, &key) as? RadialTicker }

    static func add(_ layer: RadialProgressLayer, view: NSView) -> RadialTicker {
        let ticker: RadialTicker
        if let t = RadialTicker.ticker(for: view) {
            ticker = t
        } else {
            ticker = RadialTicker()
            ticker.view = view
            objc_setAssociatedObject(view, &key, ticker, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        ticker.layers.add(layer)
        if ticker.cancel == nil {
            if let loom = view as? LoomView {
                ticker.cancel = loom.loomFrames(maxFps: 0) { [weak ticker] _ in ticker?.tick() }
            } else {
                let clock = ticker.clock ?? LoomFrameClock(view: view)
                ticker.clock = clock
                ticker.cancel = clock.add(maxFps: 0) { [weak ticker] _ in ticker?.tick() }
            }
        }
        return ticker
    }

    func remove(_ layer: RadialProgressLayer) {
        layers.remove(layer)
        if layers.count == 0 {
            cancel?()
            cancel = nil
        }
    }

    private func tick() {
        let viewport = (view as? LoomView)?.visibleRect.insetBy(dx: -RadialTicker.viewportMargin, dy: -RadialTicker.viewportMargin)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in layers.allObjects where !l.waits(outside: viewport, of: view?.layer) { l.tick() }
        CATransaction.commit()
    }

    deinit { cancel?() }
}

final class RadialProgressLayer: LoomLayer {
    static let noActions: [String: CAAction] = ["position": NSNull(), "bounds": NSNull(), "opacity": NSNull(), "transform": NSNull(), "contents": NSNull(), "hidden": NSNull(), "frame": NSNull(), "anchorPoint": NSNull(), "sublayers": NSNull(), "mask": NSNull(), "contentsScale": NSNull(), "onOrderIn": NSNull(), "onOrderOut": NSNull()]
    static var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    let body = RadialPartLayer()
    let arc = RadialPartLayer()
    let cut = RadialPartLayer()
    var model = RadialProgressModel()
    var paint: RadialPaint?
    var configured = false
    var images: ((String) -> CGImage?)?
    var appliedRotation: RadialSpin?
    var lastKey: [AnyHashable] = []
    var horizon: CFTimeInterval = 0
    var box = CGRect.zero
    private weak var ticker: RadialTicker?
    private weak var hostView: LoomView?
    weak var clockView: NSView?
    private var retryPending = false
    private(set) var ticks = 0

    override func commonInit() {
        super.commonInit()
        for l in [body, arc, cut] {
            l.actions = RadialProgressLayer.noActions
            l.owner = self
        }
        addSublayer(body)
        addSublayer(arc)
    }

    deinit {
        ticker?.remove(self)
    }

    var isTicking: Bool { ticker != nil }

    func reset() {
        stopTicking()
        configured = false
        model = RadialProgressModel()
        paint = nil
        appliedRotation = nil
        lastKey = []
        horizon = 0
        box = .zero
        for l in [body, arc, cut] {
            l.removeAllAnimations()
            l.contents = nil
            l.part = nil
        }
        arc.opacity = 1
        body.mask = nil
        images = nil
    }

    override func configure(_ e: Element, theme: LoomTheme) {
        let s = e.style
        images = theme.images
        model.finishRingFadeOnUpdate = s.finishRingFadeOnUpdate
        let state = RadialState(glyph: RadialGlyph(s.text, icon: s.image), progress: CGFloat(max(0, min(1, s.progress ?? s.value))), force: s.force)
        apply(state, glyphKey: [s.text, s.image], paint: makePaint(s, theme: theme, diameter: bounds.width), animated: s.animated, updateID: s.progressUpdateID)
    }

    func apply(_ state: RadialState, glyphKey: [AnyHashable], paint next: RadialPaint, animated: Bool, updateID: Int? = nil) {
        var key: [AnyHashable] = glyphKey + [AnyHashable(Double(state.progress)), AnyHashable(state.force)]
        if let updateID { key.append(updateID) }
        let paintChanged = next != paint
        if configured && key == lastKey && !paintChanged { return }
        model.lineWidth = next.lineWidth
        model.twist = next.twist
        model.clockwise = next.clockwise
        model.hasCancelIcon = next.cancelIcon != nil
        paint = next
        if configured && key == lastKey {
            update(model.state, animated: false, relayout: true)
            return
        }
        lastKey = key
        update(state, animated: configured && animated)
        configured = true
    }

    func makePaint(_ s: ElementStyle, theme: LoomTheme, diameter: CGFloat) -> RadialPaint {
        let scale = max(1, contentsScale)
        return RadialPaint(diameter: diameter, scale: scale, imageScale: theme.resolvedImageScale(fallback: scale), background: theme.colorOrNil(s.background), foreground: theme.color(s.foreground ?? s.tint, default: "white"), lineWidth: s.lineWidth ?? 2, twist: s.twist, clockwise: s.clockwise, cutout: s.cutout, cancelIcon: s.cancelIcon.isEmpty ? nil : theme.images?(s.cancelIcon), iconOffset: s.iconOffset, badge: s.badge)
    }

    override func layoutContent() {
        guard configured, var p = paint, p.diameter != bounds.width || p.scale != max(1, contentsScale) else { return }
        p.diameter = bounds.width
        p.scale = max(1, contentsScale)
        paint = p
        update(model.state, animated: false, relayout: true)
    }

    func now() -> CFTimeInterval { convertTime(CACurrentMediaTime(), from: nil) }

    func update(_ state: RadialState, animated: Bool, relayout: Bool = false) {
        guard let p = paint else { return }
        model.diameter = p.diameter
        model.scale = p.scale
        let time = now()
        if relayout {
            model.advance(to: time)
        } else {
            model.set(state, animated: animated, at: time, reduceMotion: animated && RadialProgressLayer.reduceMotion())
        }
        horizon = model.horizon
        let wraps = clockView == nil
        if wraps {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
        }
        let frame = CGRect(x: 0, y: 0, width: p.diameter, height: p.diameter)
        if frame != box || relayout {
            box = frame
            for l in [body, arc, cut] {
                l.contentsScale = p.scale
                l.frame = frame
                l.part = nil
            }
        }
        let frames = model.frames(from: time)
        if p.cutout {
            arc.contents = nil
            arc.part = nil
            if body.mask == nil, frames.contains(where: { $0.ring.alpha > 0 }) {
                let part = RadialRaster.Part.cut(frames[0].ring)
                cut.part = part
                cut.drawn = false
                cut.contents = RadialRaster.image(p, part, cached: true, icon: { _ in nil })
                body.mask = cut
            }
        } else if body.mask != nil {
            body.mask = nil
            cut.contents = nil
            cut.part = nil
        }
        applyRotation(frames, to: p.cutout ? cut : arc)
        let animating = horizon > time && !relayout
        if animating && animated && body.part != nil {
            if wraps { CATransaction.commit() }
            startTicking()
            return
        }
        displayFrame(at: time)
        if wraps { CATransaction.commit() }
        if horizon > time { startTicking() } else { stopTicking() }
    }

    func iconID(_ c: RadialFrame.Content?) -> ObjectIdentifier? {
        guard case let .glyph(.icon(name)) = c, let image = images?(name) else { return nil }
        return ObjectIdentifier(image)
    }

    func draw(at time: CFTimeInterval) {
        guard let p = paint else { return }
        let f = model.frame(at: time)
        let resting = time >= horizon
        func show(_ layer: RadialPartLayer, _ part: RadialRaster.Part) {
            guard layer.part != part else { return }
            let first = layer.part == nil
            layer.part = part
            if resting || first || !layer.drawn {
                layer.drawn = !(resting || first)
                layer.contents = RadialRaster.image(p, part, cached: resting || first, icon: { [images] in images?($0) })
            } else {
                layer.setNeedsDisplay()
            }
        }
        show(body, .body(f.body, iconID(f.content), iconID(f.old)))
        switch RadialRingPicture(f.ring, cutout: p.cutout, masked: body.mask != nil, resting: resting) {
        case let .arc(ring, opacity):
            show(arc, .ring(ring))
            arc.opacity = Float(opacity)
        case let .cut(ring):
            show(cut, .cut(ring))
            body.mask = cut
        case .uncut:
            body.mask = nil
            cut.part = nil
            cut.contents = nil
        case .unchanged: break
        }
    }

    private func displayFrame(at time: CFTimeInterval) {
        draw(at: time)
        body.displayIfNeeded()
        arc.displayIfNeeded()
        cut.displayIfNeeded()
    }

    func tick(at time: CFTimeInterval? = nil) {
        ticks += 1
        let t = time ?? now()
        displayFrame(at: min(t, horizon))
        if t >= horizon {
            stopTicking()
            if appliedRotation?.duration.isFinite == true {
                arc.removeAnimation(forKey: "rotation")
                cut.removeAnimation(forKey: "rotation")
                appliedRotation = nil
            }
        }
    }

    func waits(outside viewport: CGRect?, of root: CALayer?) -> Bool {
        guard let viewport, let root, now() < horizon, isInside(root) else { return false }
        return !convert(bounds, to: root).intersects(viewport)
    }

    func startTicking() {
        guard ticker == nil else { return }
        if let view = clockView {
            ticker = RadialTicker.add(self, view: view.window?.contentView ?? view)
            return
        }
        if let view = hostView, view.layer.map({ isInside($0) }) == true {
            ticker = RadialTicker.add(self, view: view)
            return
        }
        var host: CALayer? = superlayer
        while let l = host, !((l.delegate as AnyObject?) is LoomView) { host = l.superlayer }
        guard let view = (host?.delegate as AnyObject?) as? LoomView else {
            guard !retryPending else { return }
            retryPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.retryPending = false
                if self.horizon > self.now() { self.startTicking() } else { self.tick() }
            }
            return
        }
        hostView = view
        ticker = RadialTicker.add(self, view: view)
    }

    private func isInside(_ root: CALayer) -> Bool {
        var l: CALayer? = superlayer
        while let c = l {
            if c === root { return true }
            l = c.superlayer
        }
        return false
    }

    func reviveRotation() {
        guard configured, let p = paint, appliedRotation != nil else { return }
        applyRotation(model.frames(from: now()), to: p.cutout ? cut : arc)
    }

    func reattachClock() {
        guard ticker != nil else { return }
        stopTicking()
        if horizon > now() { startTicking() } else { tick() }
    }

    func stopTicking() {
        guard let t = ticker else { return }
        ticker = nil
        t.remove(self)
    }

    private func applyRotation(_ frames: [RadialFrame], to target: CALayer) {
        let spin = RadialSpin(frames)
        (target === arc ? cut : arc).removeAnimation(forKey: "rotation")
        if spin == appliedRotation, spin == nil || target.animation(forKey: "rotation") != nil { return }
        target.removeAnimation(forKey: "rotation")
        appliedRotation = spin
        guard let spin else { return }
        let a = CABasicAnimation(keyPath: "transform.rotation.z")
        a.fromValue = spin.from
        a.toValue = spin.from + 2 * .pi
        a.duration = RadialSpin.turn
        a.beginTime = spin.begin
        if spin.duration.isFinite { a.repeatDuration = spin.duration } else { a.repeatCount = .infinity }
        a.timingFunction = CAMediaTimingFunction(name: .linear)
        a.isRemovedOnCompletion = true
        target.add(a, forKey: "rotation")
    }
}

final class InfiniteProgressLayer: LoomLayer {
    static let noActions: [String: CAAction] = ["position": NSNull(), "bounds": NSNull(), "path": NSNull(), "opacity": NSNull(), "transform": NSNull(), "strokeEnd": NSNull(), "strokeStart": NSNull(), "lineWidth": NSNull(), "strokeColor": NSNull(), "fillColor": NSNull(), "contentsScale": NSNull(), "hidden": NSNull(), "frame": NSNull(), "onOrderIn": NSNull(), "onOrderOut": NSNull()]
    static let ease = CAMediaTimingFunction(name: .easeInEaseOut)
    let shape = CAShapeLayer()
    private var motion = InfiniteProgressMotion()
    private var laidOut: (size: CGSize, ring: InfiniteProgressRing, scale: CGFloat)?

    override func commonInit() {
        super.commonInit()
        shape.fillColor = nil
        shape.lineCap = .round
        shape.strokeStart = 0
        shape.strokeEnd = 0
        shape.actions = InfiniteProgressLayer.noActions
        addSublayer(shape)
    }

    func revive() {
        guard motion.isStarted, shape.animation(forKey: "progressRotation") == nil else { return }
        startRotation()
        if motion.style.progress == nil { updateProgress() }
    }

    func reset() {
        shape.removeAllAnimations()
        laidOut = nil
        motion = InfiniteProgressMotion()
    }

    override func configure(_ e: Element, theme: LoomTheme) {
        let s = e.style
        let color = theme.color(s.foreground ?? s.tint, default: "accent")
        if shape.strokeColor != color { shape.strokeColor = color }
        let change = motion.apply(InfiniteProgressMotion.Style(progress: s.progress, lineWidth: s.lineWidth, inset: s.inset))
        guard change != .none else { return }
        layoutContent()
        if change == .started { startRotation() }
        updateProgress()
    }

    override func layoutContent() {
        let ring = InfiniteProgressRing(size: bounds.size, style: motion.style)
        if let l = laidOut, l == (bounds.size, ring, contentsScale) { return }
        laidOut = (bounds.size, ring, contentsScale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.contentsScale = max(1, contentsScale)
        shape.frame = bounds
        let path = CGMutablePath()
        path.addArc(center: ring.center, radius: ring.radius, startAngle: -.pi / 2, endAngle: -.pi / 2 + 2 * .pi, clockwise: false)
        shape.lineWidth = ring.lineWidth
        shape.path = path
        CATransaction.commit()
    }

    private func startRotation() {
        let a = CABasicAnimation(keyPath: "transform.rotation.z")
        a.duration = 1.5
        a.fromValue = Float.pi + 0.58
        a.toValue = Float.pi + 0.58 + Float.pi * 2
        a.repeatCount = .infinity
        a.timingFunction = CAMediaTimingFunction(name: .linear)
        a.beginTime = convertTime(CACurrentMediaTime(), from: nil)
        shape.add(a, forKey: "progressRotation")
    }

    private func updateProgress() {
        let now = convertTime(CACurrentMediaTime(), from: nil)
        if let sweep = motion.sweep(at: now, moving: shape.animation(forKey: "progressDeterminate") != nil) {
            shape.removeAnimation(forKey: "progressIndefinite")
            shape.strokeStart = 0
            shape.strokeEnd = sweep.to
            let a = CABasicAnimation(keyPath: "strokeEnd")
            a.fromValue = sweep.from
            a.toValue = sweep.to
            a.duration = sweep.duration
            a.timingFunction = InfiniteProgressLayer.ease
            shape.add(a, forKey: "progressDeterminate")
        } else {
            shape.removeAnimation(forKey: "progressDeterminate")
            guard shape.animation(forKey: "progressIndefinite") == nil else { return }
            shape.strokeStart = 0
            shape.strokeEnd = 0
            let grow = CABasicAnimation(keyPath: "strokeEnd")
            grow.fromValue = 0
            grow.toValue = 1
            grow.beginTime = 0
            grow.duration = 1.25
            grow.fillMode = .forwards
            let shrink = CABasicAnimation(keyPath: "strokeStart")
            shrink.fromValue = 0
            shrink.toValue = 1
            shrink.beginTime = 1.25
            shrink.duration = 1.25
            shrink.fillMode = .backwards
            let group = CAAnimationGroup()
            group.animations = [grow, shrink]
            group.duration = 2.5
            group.repeatCount = .infinity
            group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            group.beginTime = now
            shape.add(group, forKey: "progressIndefinite")
        }
    }
}

public final class LoomRadialProgressLayer: CALayer {
    let ring = RadialProgressLayer()

    public var images: ((String) -> CGImage?)? {
        get { ring.images }
        set { ring.images = newValue }
    }

    public weak var frameView: NSView? {
        get { ring.clockView }
        set { ring.clockView = newValue }
    }

    public override init() {
        super.init()
        actions = RadialProgressLayer.noActions
        ring.actions = RadialProgressLayer.noActions
        masksToBounds = false
        addSublayer(ring)
    }

    public override init(layer: Any) {
        super.init(layer: layer)
    }

    public required init?(coder: NSCoder) { fatalError() }

    public func update(_ props: LoomRadialProgressProps, animated: Bool) {
        let diameter = bounds.width
        let scale = max(1, contentsScale)
        if ring.frame != bounds { ring.frame = bounds }
        if ring.contentsScale != scale { ring.contentsScale = scale }
        let paint = RadialPaint(diameter: diameter, scale: scale, imageScale: props.imageScale, background: props.background, foreground: props.foreground, lineWidth: props.lineWidth, twist: props.twist, clockwise: props.clockwise, cutout: props.cutout, cancelIcon: props.cancelIcon, iconOffset: props.iconOffset, badge: props.badge)
        ring.apply(RadialState(glyph: RadialGlyph(props.kind, icon: props.icon), progress: CGFloat(max(0, min(1, props.progress))), force: props.force), glyphKey: [props.kind, props.icon], paint: paint, animated: animated)
    }

    public func frameViewMovedToWindow() {
        ring.reattachClock()
        if frameView?.window != nil { ring.reviveRotation() }
    }

    public var isAnimating: Bool { ring.isTicking }
}
