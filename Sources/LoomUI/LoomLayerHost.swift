import AppKit
import LoomCore

final class LoomLayerHostRootLayer: CALayer {
    weak var host: LoomLayerHost?

    override func layoutSublayers() {
        super.layoutSublayers()
        host?.rootLayerDidLayout()
    }
}

public final class LoomLayerHost: LoomRuntimeDelegate {
    public let layer: CALayer
    public private(set) var runtime: LoomRuntime
    public var textSystem: TextSystem { pipeline.textSystem }
    public var layoutEngine: LayoutEngine { pipeline.layoutEngine }
    public var onEmit: ((String, [Value]) -> Void)?
    public var onUpdate: (() -> Void)?
    public var onIntrinsicSizeChange: ((CGSize) -> Void)?
    public private(set) var intrinsicSize: CGSize = .zero
    public private(set) var renderPasses = 0
    public var structuralAnimation: Double = 0

    let pipeline: LoomPipeline
    let content = CALayer()
    private var foregroundLayer: CALayer?
    weak var foregroundSlot: LoomLayerHostSlot?
    var renderer: Renderer { pipeline.renderer }
    private var appliedTheme: LoomTheme
    private var requestedTheme: LoomTheme
    private var appliedTokenState: Value?
    private let tokensSlot: String?
    private var scheduled = false
    private var committed = false
    private var updating = false
    private var laidOutSize: CGSize?
    private var measuredProposal: CGFloat?

    public init(document: Document, theme: LoomTheme = .light, environment: LoomEnvironment? = nil, initialState: [String: Value] = [:],
                size: CGSize = .zero, libraries: LoomLibraries = .standard, images: LoomImageSource? = nil, layers: LoomHostedLayerFactory? = nil,
                trust: LoomTrust = .untrusted, scale: CGFloat? = nil, startsSources: Bool = true, rendersInitially: Bool = true,
                hostTextRegistry: LoomHostText? = nil) {
        let root = LoomLayerHostRootLayer()
        layer = root
        requestedTheme = theme
        let tokenSlot = document.meta["tokensState"]?.asString
        let tokenState = tokenSlot.flatMap { slot in initialState[slot] ?? document.state.first { $0.name == slot }?.initial }
        tokensSlot = tokenSlot
        appliedTokenState = tokenState
        let theme = theme.applyingDocumentTokens(document.meta, state: tokenState)
        appliedTheme = theme
        let pipeline = LoomPipeline(document: document, theme: theme, root: content, trust: trust, images: images, hostedLayers: layers,
                                    hostTextRegistry: hostTextRegistry, fractionalFrames: false, scale: scale ?? NSScreen.main?.backingScaleFactor ?? 2,
                                    pagers: false)
        self.pipeline = pipeline
        runtime = LoomRuntime(document: document, environment: environment, initialState: LoomAccessibilityDisplay.seeded(initialState, for: document), lazy: false, libraries: libraries, trust: trust,
                              imageSizes: { [weak textSystem = pipeline.textSystem] name in textSystem?.naturalImageSize(name) })
        pipeline.renderer.pagers = runtime.hasPagers
        LoomAccessibilityDisplay.adopt(runtime)
        if let environment = environment as? ContextEnvironment {
            environment.theme = theme
            environment.textSystem = pipeline.textSystem
        }
        _ = LoomView.installScrollLibrary
        root.host = self
        root.anchorPoint = .zero
        root.bounds = CGRect(origin: .zero, size: size)
        root.contentsScale = pipeline.scale
        LoomPipeline.prepareContentLayer(content)
        content.contentsScale = pipeline.scale
        root.addSublayer(content)
        renderer.onInlineMedia = { [weak self] in self?.syncPlayback() }
        renderer.onMediaPlaybackEvent = { [weak self] element, event in
            guard let self, let action = element.style.onChange else { return }
            self.runtime.perform(action: action, on: element, arguments: [event])
        }
        runtime.delegate = self
        if startsSources { runtime.activateSources() }
        if rendersInitially { update(force: true) }
    }

    public convenience init(document: Document, context: LoomUIContext, initialState: [String: Value] = [:], size: CGSize = .zero,
                            images: LoomImageSource? = nil, layers: LoomHostedLayerFactory? = nil, trust: LoomTrust = .untrusted, scale: CGFloat? = nil,
                            startsSources: Bool = true, rendersInitially: Bool = true, hostTextRegistry: LoomHostText? = nil) {
        self.init(document: document, theme: context.theme, environment: ContextEnvironment(context), initialState: initialState, size: size,
                  libraries: context.libraries, images: images, layers: layers, trust: trust, scale: scale, startsSources: startsSources,
                  rendersInitially: rendersInitially, hostTextRegistry: hostTextRegistry)
    }

    deinit {
        let runtime = runtime
        let content = content
        let teardown = {
            runtime.delegate = nil
            runtime.stopSources()
            runtime.cancelScheduledActions()
            content.removeFromSuperlayer()
        }
        if Thread.isMainThread { teardown() } else { DispatchQueue.main.async(execute: teardown) }
    }

    public var size: CGSize {
        get { layer.bounds.size }
        set {
            guard layer.bounds.size != newValue else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.bounds = CGRect(origin: .zero, size: newValue)
            CATransaction.commit()
            refresh()
        }
    }

    public var sizesToFit = false {
        didSet { if sizesToFit != oldValue { refresh() } }
    }

    public var fittingWidth: CGFloat? {
        didSet { if fittingWidth != oldValue { refresh() } }
    }

    public var scale: CGFloat {
        get { pipeline.scale }
        set {
            guard newValue > 0, pipeline.setScale(newValue, root: runtime.root) else { return }
            layer.contentsScale = newValue
            content.contentsScale = newValue
            refreshImageSizes()
            if committed { update(force: true) }
        }
    }

    public var theme: LoomTheme {
        get { requestedTheme }
        set { applyTheme(newValue) }
    }

    public var backgroundToken: String? {
        didSet { content.backgroundColor = backgroundToken.flatMap { appliedTheme.colorOrNil(.token($0)) } }
    }

    public var images: LoomImageSource? {
        get { renderer.images }
        set {
            guard newValue !== renderer.images else { return }
            renderer.images = newValue
            textSystem.images = newValue
            refreshImageSizes()
            rebuild()
        }
    }

    public var hostedLayers: LoomHostedLayerFactory? {
        get { renderer.hostedLayers }
        set {
            renderer.hostedLayers = newValue
            rebuild()
        }
    }

    public weak var mediaVisibilityView: NSView? {
        didSet {
            guard mediaVisibilityView !== oldValue else { return }
            renderer.mediaVisibilityView = mediaVisibilityView
            renderer.rehostMedia(under: content)
        }
    }

    public var playsMedia = false {
        didSet { if playsMedia != oldValue { syncPlayback() } }
    }

    public var foreground: CALayer {
        if let foregroundLayer { return foregroundLayer }
        let plane = CALayer()
        plane.anchorPoint = .zero
        plane.actions = ["bounds": NSNull(), "position": NSNull(), "sublayers": NSNull()]
        foregroundLayer = plane
        renderer.raisedClipsToRoot = false
        renderer.raisedHost = { [weak plane] in plane }
        rebuild()
        return plane
    }

    public var hasPendingUpdate: Bool { scheduled || runtime.hasPendingChanges }

    public func startSources() { runtime.activateSources() }

    public func publish(_ name: String, _ value: Value) { runtime.publish(name, value) }

    public func set(_ name: String, _ value: Value) { runtime.set(name, value) }

    public func value(of name: String) -> Value? { runtime.value(of: name) }

    @discardableResult
    public func handle(_ name: String, _ arguments: [Value] = []) -> Bool {
        runtime.handle(name, arguments)
    }

    public func updateNow() { update(force: !committed) }

    public func fittingSize(for proposal: CGSize = CGSize(width: CGFloat.infinity, height: .infinity)) -> CGSize {
        if runtime.hasPendingChanges { updateNow() }
        return measure(proposal)
    }

    public func element(id: String) -> Element? {
        if runtime.root.style.id == id { return runtime.root }
        var found: Element?
        runtime.root.forEachDescendant { e in
            if found == nil, e.style.id == id { found = e }
        }
        return found
    }

    public func frame(of element: Element) -> CGRect {
        var r = element.frame
        var p = element.layoutParent
        while let x = p {
            r = r.offsetBy(dx: x.frame.minX, dy: x.frame.minY)
            if x.kind.isScroll { r = r.offsetBy(dx: -x.scrollOffset.x, dy: -x.scrollOffset.y) }
            p = x.layoutParent
        }
        return r
    }

    public func element(at point: CGPoint, where match: (Element) -> Bool = { _ in true }) -> Element? {
        LoomLayerHost.hit(runtime.root, point) { e, _ in match(e) }?.0
    }

    public func takesClick(at point: CGPoint) -> Bool {
        LoomLayerHost.hit(runtime.root, point) { e, _ in LoomLayerHost.isClickable(e) } != nil
    }

    @discardableResult
    public func click(at point: CGPoint) -> Bool {
        guard let (e, local) = LoomLayerHost.hit(runtime.root, point, { e, _ in LoomLayerHost.isClickable(e) }) else { return false }
        if e.kind == .toggle, e.style.binding != nil {
            runtime.writeBinding(e, .bool(e.style.value == 0))
            return true
        }
        guard let action = e.style.onTap else { return false }
        var arguments: [Value] = []
        if e.style.tapPoint {
            let frame = frame(of: e)
            arguments = [.double(Double(local.x)), .double(Double(local.y)), .double(Double(point.x)), .double(Double(point.y)), .list([])]
        }
        runtime.perform(action: action, on: e, arguments: arguments, directInput: true)
        return true
    }

    static func isClickable(_ e: Element) -> Bool {
        if e.style.disabled { return false }
        if e.kind == .toggle { return e.style.binding != nil || e.style.onTap != nil }
        return e.style.onTap != nil
    }

    static func hit(_ e: Element, _ p: CGPoint, _ match: (Element, CGPoint) -> Bool) -> (Element, CGPoint)? {
        if e.style.hidden { return nil }
        if e.kind.isTransparent {
            for c in e.children.reversed() { if let r = hit(c, p, match) { return r } }
            return nil
        }
        var p = p
        if e.hitFlags & LoomView.hitPosed != 0 {
            guard let q = LoomView.unpose(e, p) else { return nil }
            p = q
        }
        let inside = e.frame.contains(p)
        guard inside || LoomView.escapesFrame(e) else { return nil }
        let own = CGPoint(x: p.x - e.frame.minX, y: p.y - e.frame.minY)
        var local = own
        if e.kind.isScroll { local.x += e.scrollOffset.x; local.y += e.scrollOffset.y }
        let children = e.kind == .fits ? e.children.filter { e.hostsChosenAlternative($0) } : e.children
        for c in children.reversed() { if let r = hit(c, local, match) { return r } }
        return inside && LoomView.inHitShape(e, own) && match(e, own) ? (e, own) : nil
    }

    public func loomRuntime(_ runtime: LoomRuntime, emitted name: String, args: [Value]) {
        onEmit?(name, args)
    }

    public func loomRuntimeWillScheduleActions(_ runtime: LoomRuntime) {}

    public func loomRuntimeNeedsFlush(_ runtime: LoomRuntime) {
        guard !scheduled else { return }
        scheduled = true
        guard committed, !updating else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.scheduled else { return }
            self.update(force: false)
        }
    }

    func rootLayerDidLayout() {
        guard !updating, !sizesToFit, committed, laidOutSize != layer.bounds.size else { return }
        update(force: false)
    }

    private func measure(_ proposal: CGSize) -> CGSize {
        let s = layoutEngine.size(runtime.root, proposal)
        return CGSize(width: s.width.isFinite ? ceil(s.width) : 0, height: s.height.isFinite ? ceil(s.height) : 0)
    }

    private func refresh() {
        if committed { update(force: false) }
    }

    private func refreshImageSizes() {
        if runtime.readsImageSizes { runtime.refreshEnvironment() }
    }

    private func rebuild() {
        guard committed else { return }
        renderer.detach(runtime.root)
        LoomPipeline.touchSubtree(runtime.root)
        runtime.invalidateAllLayout()
        update(force: true)
    }

    private func applyTheme(_ requested: LoomTheme) {
        requestedTheme = requested
        appliedTokenState = tokensSlot.flatMap { runtime.value(of: $0) }
        let next = requested.applyingDocumentTokens(runtime.document.meta, state: appliedTokenState)
        let old = appliedTheme
        if let environment = runtime.environment as? ContextEnvironment {
            environment.theme = next
            if !next.sameFonts(old) { runtime.refreshEnvironment() }
        }
        appliedTheme = next
        defer { refreshImageSizes() }
        content.backgroundColor = backgroundToken.flatMap { next.colorOrNil(.token($0)) }
        guard committed else {
            pipeline.retheme(next, runtime: runtime, keepsLayout: false)
            return
        }
        if next.sameFonts(old), next.imageScale == old.imageScale, next.compactSegmentStyle == old.compactSegmentStyle, next.colorFilter == old.colorFilter {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let result = pipeline.recolor(next, root: runtime.root)
            CATransaction.commit()
            if result.reshaped > 0 { update(force: true) }
            return
        }
        pipeline.retheme(next, runtime: runtime, keepsLayout: next.nativeFonts == old.nativeFonts && next.fontFamily == old.fontFamily && next.compactSegmentStyle == old.compactSegmentStyle)
        update(force: true)
    }

    private func syncPlayback() {
        renderer.layerHostShown = playsMedia
        renderer.updateHostedVisibility()
        guard renderer.hasPlayableMedia else { return }
        renderer.hostedStartDwell = 0
        renderer.updateInlinePlayback(visible: playsMedia ? content.bounds : nil)
    }

    func update(force requestedForce: Bool) {
        guard !updating else { return }
        if let slot = tokensSlot, runtime.value(of: slot) != appliedTokenState {
            applyTheme(requestedTheme)
        }
        updating = true
        defer { updating = false }
        scheduled = false
        let force = requestedForce || !committed
        let result = runtime.flush()
        let remeasures = force || result.needsLayout || measuredProposal != fittingWidth || !committed
        let measured = remeasures ? measure(CGSize(width: fittingWidth ?? .infinity, height: .infinity)) : intrinsicSize
        measuredProposal = fittingWidth
        let size: CGSize
        if sizesToFit {
            size = measured
            if layer.bounds.size != size {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.bounds = CGRect(origin: .zero, size: size)
                CATransaction.commit()
            }
        } else {
            size = layer.bounds.size
        }
        let frame = CGRect(origin: .zero, size: size)
        let resized = laidOutSize != size || content.frame != frame
        if force || resized || result.needsLayout {
            layoutEngine.layout(runtime.root, in: size)
            runtime.endInsertions()
            laidOutSize = size
        }
        let animation = force ? 0 : result.animation > 0 ? result.animation : (!result.removed.isEmpty ? structuralAnimation : 0)
        if force || resized || result.needsLayout || !result.removed.isEmpty || animation > 0
            || !renderer.renderMotion(result.changed, root: runtime.root, moved: nil) {
            renderer.render(runtime.root, removed: result.removed, animation: animation, explicit: !force && result.animation > 0,
                            flushCurve: force ? nil : result.animationCurve, rootFrame: resized ? frame : nil)
            renderPasses += 1
        }
        if !renderer.raised.isEmpty { renderer.syncRaised(animation: animation) }
        foregroundSlot?.align()
        if renderer.hasPlayableMedia { syncPlayback() }
        committed = true
        let changedIntrinsic = measured != intrinsicSize
        intrinsicSize = measured
        if scheduled {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.scheduled else { return }
                self.update(force: false)
            }
        }
        if changedIntrinsic { onIntrinsicSizeChange?(measured) }
        onUpdate?()
    }
}

open class LoomDocumentLayer: CALayer {
    public var host: LoomLayerHost? {
        didSet {
            if host === oldValue { return }
            oldValue?.layer.removeFromSuperlayer()
            if let host {
                host.scale = contentsScale
                addSublayer(host.layer)
            }
        }
    }

    open override var contentsScale: CGFloat {
        didSet { host?.scale = contentsScale }
    }

    public override func display() {}

    public override func draw(in context: CGContext) {
        guard let host else { return }
        LoomLayerSnapshot.render(host, in: context)
    }

    public override class func defaultAction(forKey event: String) -> CAAction? { NSNull() }
}
