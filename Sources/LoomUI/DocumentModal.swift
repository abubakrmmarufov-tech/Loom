import AppKit
import LoomCore
import LoomLayoutPlans

public protocol LoomDocumentModalMorphing: AnyObject {
    var isOpening: Bool { get }
    var presentedOpeningFrame: NSRect? { get }
    func retarget(to modal: NSRect, contentSize: CGSize)
    func cancel()
}

extension LoomModalMorph: LoomDocumentModalMorphing {}

public protocol LoomDocumentModalContent: AnyObject {
    var view: NSView { get }
    var modalFrame: NSRect { get set }
    var modalSize: NSSize { get }
    var modalTraits: LoomDocumentModal.Traits { get }
    var modalCornerRadius: CGFloat { get }
    var modalBackgroundColor: CGColor? { get }
    func modalChrome(bounds: NSSize) -> LoomDocumentModal.Chrome
    func modalAttach(_ modal: LoomDocumentModal?, window: LoomHostWindow)
    func modalLoad()
    func modalWhenReady(_ ready: @escaping () -> Void) -> () -> Void
    func modalWillAppear()
    func modalDidAppear(_ animated: Bool)
    func modalWillDisappear()
    func modalDidDisappear()
    func modalMeasure(_ size: NSSize)
    func modalLayout(_ frame: NSRect, duration: Double?, curve: String)
    func modalDidResize(_ size: NSSize, animated: Bool)
    func modalPerform(_ action: String, _ arguments: [Value], in modal: LoomDocumentModal) -> LoomDocumentModal.KeyResult?
    func modalFirstResponder() -> LoomFocusTarget?
}

public final class LoomDocumentModal: NSObject {
    public enum KeyResult {
        case invoked
        case rejected
        case invokeNext
    }

    public struct Traits {
        public var handlesEvents = true
        public var handlesAllEvents = true
        public var redirectsMouse = false
        public var closable = true
        public var fullScreen = false
        public var contentBelow = false
        public var dynamicSize = false
        public var placed = false
        public var visualEffect = false
        public var accepts = false
        public var cancels = false
        public var focus: Bool? = true

        public init() {}
    }

    public struct Chrome {
        public var document: Document
        public var state: [String: Value]
        public var context: LoomUIContext
        public var images: [String: CGImage]
        public var footerView: NSView?

        public init(document: Document, state: [String: Value], context: LoomUIContext, images: [String: CGImage] = [:], footerView: NSView? = nil) {
            self.document = document
            self.state = state
            self.context = context
            self.images = images
            self.footerView = footerView
        }
    }

    public struct Bindings {
        public var responder: (() -> NSResponder?)?
        public var any: (() -> KeyResult)?
        public var escape: (() -> KeyResult)?
        public var enter: (() -> KeyResult)?
        public var pointer: (() -> KeyResult)?
        public var closingPress: (() -> Void)?

        public init(responder: (() -> NSResponder?)? = nil, any: (() -> KeyResult)? = nil, escape: (() -> KeyResult)? = nil, enter: (() -> KeyResult)? = nil, pointer: (() -> KeyResult)? = nil, closingPress: (() -> Void)? = nil) {
            self.responder = responder
            self.any = any
            self.escape = escape
            self.enter = enter
            self.pointer = pointer
            self.closingPress = closingPress
        }
    }

    public struct Region {
        public let view: NSView
        public let rect: NSRect
        public let cornerRadius: CGFloat
        public let onHold: ((Bool) -> Void)?
        public let landingLayer: (() -> CALayer?)?

        public init(view: NSView, rect: NSRect, cornerRadius: CGFloat = 0, onHold: ((Bool) -> Void)? = nil, landingLayer: (() -> CALayer?)? = nil) {
            self.view = view
            self.rect = rect
            self.cornerRadius = cornerRadius
            self.onHold = onHold
            self.landingLayer = landingLayer
        }
    }

    public enum Dismissal: Equatable {
        case common
        case noMorph
        case noneDelayed(duration: CGFloat)
        case animateBackground
        case scaleToRect(NSRect, NSView)
        case scaleLayerToRect(NSRect, CALayer, NSView, NSRect)
    }

    public struct MorphRequest {
        public var opening: Bool
        public var host: NSView
        public var liveContent: NSView
        public var restore: (NSView) -> Void
        public var image: CGImage?
        public var background: CGColor?
        public var borderWidth: CGFloat
        public var borderColor: CGColor?
        public var cornerRadius: CGFloat
        public var controlCornerRadius: CGFloat
        public var controlCorners: CACornerMask
        public var control: NSRect
        public var modal: NSRect
        public var liveControl: (layer: CALayer, host: NSView)?
        public var startingFrame: NSRect?
        public var completion: () -> Void
    }

    public struct Host {
        public var bind: (NSWindow, NSObject, Bindings, LoomDocumentModalContent) -> Void
        public var unbind: (NSWindow, NSObject) -> Void
        public var inset: (NSWindow) -> CGFloat
        public var reduceMotion: () -> Bool
        public var morph: (MorphRequest) -> LoomDocumentModalMorphing?
        public var controlImage: (NSView, NSRect?) -> CGImage?
        public var displayedBounds: (NSView) -> NSRect
        public var controlShape: (NSView) -> (radius: CGFloat, corners: CACornerMask)
        public var hold: (NSView) -> () -> Void
        public var snapshot: () -> (image: CGImage, screenRect: CGRect)?
        public var overlayRoot: (NSView) -> Bool
        public var floatsAbove: (NSView) -> Bool
        public var arrowCursor: () -> Void
        public var prepare: ([NSView], () -> Void) -> () -> Void

        public init() {
            bind = LoomDocumentModal.monitorKeys
            unbind = LoomDocumentModal.removeMonitor
            inset = { _ in 0 }
            reduceMotion = { LoomModalMorph.reduceMotion() }
            morph = LoomDocumentModal.engineMorph
            controlImage = { view, rect in rect.map { LoomModalMorph.controlImage(view, rect: $0) } ?? LoomModalMorph.controlImage(view) }
            displayedBounds = LoomModalMorph.displayedBounds
            controlShape = LoomModalView.controlShape
            hold = LoomDocumentModal.hideSource
            snapshot = { LoomModalMorphContext.consumeSnapshot().map { ($0.image, $0.screenRect) } }
            overlayRoot = LoomModalView.isOverlayRoot
            floatsAbove = { LoomModalView.floatsAboveModals($0) }
            arrowCursor = { NSCursor.arrow.set() }
            prepare = LoomModalView.prepare
        }
    }

    public static var host = Host()
    public static let stackDidChange = Notification.Name("ModalStackDidChange")

    private struct Weak {
        weak var modal: LoomDocumentModal?
    }

    private static var registry: [Weak] = []

    public static var presented: [LoomDocumentModal] { registry.compactMap(\.modal) }

    private static let planLock = NSLock()
    private static var planner = LoomLayoutPlan(document: LoomPlans.modal)
    private static var style = planner.evaluate("metrics", [])

    public static func installLayoutTokens(_ tokens: [String: Int]) {
        let plan = LoomLayoutPlan(document: LoomPlans.modal, tokens: .record(tokens.mapValues(Value.int)))
        let metrics = plan.evaluate("metrics", [])
        planLock.lock()
        planner = plan
        style = metrics
        planLock.unlock()
    }

    public static var metrics: LoomRecord {
        planLock.lock()
        defer { planLock.unlock() }
        return style
    }

    static func evaluate(_ name: String, _ arguments: [Value]) -> LoomRecord {
        planLock.lock()
        defer { planLock.unlock() }
        return planner.evaluate(name, arguments)
    }

    static func styled(_ name: String, _ arguments: [Value]) -> LoomRecord {
        evaluate(name, arguments + [.record(metrics)])
    }

    public private(set) var content: LoomDocumentModalContent?
    public let rootView: LoomDocumentModalView
    public let presentingWindow: NSWindow
    public let parentView: NSView?
    public let animated: Bool
    public let isOverlay: Bool
    public let blocksContentInteraction: Bool
    public private(set) var isClosing = false
    public var presents: ((NSWindow) -> Bool)?
    public var attachment: AnyObject?
    public var hostState: AnyObject?

    private let appear: LoomModalView.Appear
    private let morphSource: (() -> NSView?)?
    private let morphSnapshot: (image: CGImage, screenRect: CGRect)?
    private let morphRegion: (() -> Region?)?
    private var morph: LoomDocumentModalMorphing?
    private weak var heldSource: NSView?
    private var releaseHold: (() -> Void)?
    private var heldRegionLands = false
    private var sourceImage: CGImage?
    private var closeMorphRect: NSRect?
    private var closeMorphCorner: CGFloat = 0
    private var closeMorphCorners: CACornerMask = LoomModalMorph.allCorners
    private var contentSize: NSSize
    private var layerMotion: Double?
    private var cancelReady: (() -> Void)?

    public var containerView: NSView { rootView.containerHost }
    public var size: NSSize { contentSize }

    public init(content: LoomDocumentModalContent, window: NSWindow, animated: Bool = true, isOverlay: Bool = false, appear: LoomModalView.Appear = .bottomToCenter, parentView: NSView? = nil, morphSource: (() -> NSView?)? = nil, morphSnapshot: (image: CGImage, screenRect: CGRect)? = nil, morphRegion: (() -> Region?)? = nil, hostState: AnyObject? = nil) {
        self.parentView = parentView
        self.hostState = hostState
        self.appear = appear
        self.morphSource = morphSource
        self.morphSnapshot = morphSnapshot
        self.morphRegion = morphRegion
        self.content = content
        self.presentingWindow = window
        self.animated = animated
        self.isOverlay = isOverlay
        let traits = content.modalTraits
        let bindings = Self.evaluate("modalBindings", [.bool(traits.handlesEvents), .bool(traits.handlesAllEvents),
            .bool(traits.redirectsMouse), .bool(isOverlay), traits.focus.map(Value.bool) ?? .null, .bool(traits.contentBelow)])
        blocksContentInteraction = bindings["blocks"] == .bool(true)
        let parentBounds = (parentView ?? window.contentView)?.bounds ?? content.modalFrame
        let root = Self.root(parentBounds, window, content)
        content.modalFrame = root.frame("initial")
        let rootFrame = root.frame("rect")
        let chrome = content.modalChrome(bounds: rootFrame.size)
        rootView = LoomDocumentModalView(frame: rootFrame, chrome: chrome)
        rootView.isPassivePreview = bindings["preview"] == .bool(true)
        contentSize = content.modalSize
        super.init()
        content.modalAttach(self, window: window)
        rootView.isOverlay = isOverlay
        rootView.redirectsMouse = traits.redirectsMouse
        rootView.layer?.cornerRadius = root.dimension("corner")
        rootView.onEvent = { [weak self] event, args in
            _ = self?.route(event, args)
        }
        if !traits.contentBelow {
            rootView.contentView.addSubview(content.view)
            rootView.refreshContent()
        } else {
            content.modalLoad()
        }
        func handler(_ event: String, _ fallback: KeyResult = .invokeNext) -> (() -> KeyResult)? {
            guard bindings[event] == .bool(true) else { return nil }
            return { [weak self] in self?.route(event) ?? fallback }
        }
        var keys = Bindings(any: handler("any", .rejected), escape: handler("escape"), enter: handler("enter"), pointer: handler("pointer", .rejected))
        if bindings["responder"] == .bool(true) {
            keys.responder = { [weak content] in content?.modalFirstResponder() as? NSResponder }
        }
        Self.host.bind(window, self, keys, content)
        Self.registry.append(Weak(modal: self))
        NotificationCenter.default.post(name: Self.stackDidChange, object: window)
    }

    deinit {
        releaseSource()
        cancelReady?()
        if !isClosing { unregister(animated: false) }
    }

    public func isPresented(in window: NSWindow) -> Bool {
        presentingWindow === window || presents?(window) == true
    }

    public static func isOverlayRoot(_ view: NSView) -> Bool {
        ((view as? LoomNativeContainerView)?.surface as? LoomDocumentModalView)?.isOverlay == true
    }

    public static func accessibilityChildren(of view: NSView) -> [NSView]? {
        let subviews = view.subviews
        for modal in presented.reversed() where modal.parentView == nil && modal.presentingWindow.contentView === view {
            let root = modal.rootView
            guard !root.isPassivePreview, let index = subviews.firstIndex(of: root.view), !root.view.isHidden else { continue }
            var visible = Array(subviews[index...])
            if let contentView = modal.content?.view, let below = subviews.firstIndex(of: contentView), below < index {
                visible.insert(contentView, at: 0)
            }
            return visible
        }
        return nil
    }

    public func route(_ event: String, _ args: [Value] = []) -> KeyResult {
        guard let content else { return .invokeNext }
        let traits = content.modalTraits
        let input = Self.evaluate("modalInput", [.string(event), .bool(traits.handlesEvents), .bool(traits.redirectsMouse), .bool(isClosing),
            .bool(traits.closable), .bool(traits.accepts), .bool(traits.cancels), rootView.value("footer") ?? .null])
        let action = input.layoutName("action")
        let result = action == "ignore" ? nil : content.modalPerform(action, args, in: self)
        if let result { return result }
        return input["consume"] == .bool(true) ? .invoked : .rejected
    }

    private static func root(_ bounds: NSRect, _ window: NSWindow, _ content: LoomDocumentModalContent) -> LoomRecord {
        evaluate("modalRoot", [rectValue(bounds), .double(host.inset(window)), .bool(content.modalTraits.fullScreen), rectValue(content.modalFrame)])
    }

    private var topView: NSView { parentView ?? presentingWindow.contentView! }

    private func detach() {
        Self.host.unbind(presentingWindow, self)
        content?.view.removeFromSuperview()
        content?.modalDidDisappear()
        content?.modalAttach(nil, window: presentingWindow)
        content = nil
        presents = nil
        attachment = nil
    }

    public func resize(to size: NSSize, animated: Bool = true, values extra: [String: Value] = [:]) {
        guard let content else { return }
        let layout = Self.evaluate("modalResize", [.double(size.width), .double(size.height), .bool(animated), .bool(morph?.isOpening == true)])
        contentSize = layout.frame("size").size
        let animate = layout["animate"] == .bool(true)
        let values = extra.merging(["requested": Self.requested(contentSize)]) { $1 }
        apply(values, animate: animate, resizing: true)
        content.modalDidResize(contentSize, animated: animate)
    }

    public func apply(_ values: [String: Value], animate: Bool = false, resizing: Bool = false) {
        guard let content else { return }
        let style = Self.metrics
        let duration = Double(style.dimension("resize"))
        let curveName = style.layoutName("resizeCurve")
        let curve = LoomCurve(kind: .timing(curveName), duration: duration, delay: 0)
        let before = rootView.pageFrame.size
        rootView.set(values, animation: animate ? (duration, curve) : nil)
        let page = rootView.pageFrame.size
        if before != page || (resizing && content.view.frame.size != page) {
            if morph?.isOpening == true { morph?.retarget(to: rootView.containerFrame, contentSize: rootView.clipFrame.size) }
            content.modalLayout(CGRect(origin: .zero, size: page), duration: animate ? duration : nil, curve: curveName)
            rootView.refreshContent()
        }
    }

    public static func requested(_ size: NSSize) -> Value {
        .list([.double(size.width), .double(size.height)])
    }

    public func show() {
        guard let content else { return }
        cancelReady = content.modalWhenReady { [weak self] in
            guard let self, let content = self.content else { return }
            if !self.rootView.isPassivePreview { Self.host.arrowCursor() }
            self.present(content)
        }
    }

    public func dismiss(_ dismissal: Dismissal = .common, before: (() -> Void)? = nil) {
        if isClosing { return }
        isClosing = true
        cancelReady?()
        cancelReady = nil
        Self.host.unbind(presentingWindow, self)
        if let content, !rootView.isPassivePreview {
            Self.host.bind(presentingWindow, self, Bindings(closingPress: { [weak self] in self?.finishClosing() }), content)
        }
        content?.modalWillDisappear()
        if case .noneDelayed = dismissal {
            unregister(animated: false)
        } else {
            unregister(animated: true)
        }
        before?()
        let background = rootView
        var closeMorphSourceRect: NSRect? = nil
        var closeMorphControlCorner: CGFloat = 0
        var closeMorphControlCorners: CACornerMask = LoomModalMorph.allCorners
        var liveControl: (layer: CALayer, host: NSView)?
        let traits = content?.modalTraits
        let landing = Self.evaluate("modalLanding", [.bool(dismissal == .common), .bool(animated),
            .bool(Self.host.reduceMotion()), .bool(traits?.fullScreen == true), .bool(traits?.contentBelow == true),
            layerMotion.map(Value.double) ?? .null, .bool(morphSource != nil), .bool(morphRegion != nil)])
        if landing["stored"] == .bool(true) {
            if landing["source"] == .bool(true), let morphSourceView = morphCandidate() {
                if let liveSource = morphSourceView as? LoomMorphLiveLandingSource,
                   morphSourceView === heldSource,
                   rootView.containerHost.frame.width >= 1, rootView.containerHost.frame.height >= 1,
                   let layer = liveSource.morphLandingLayer, let host = morphSourceView.superview {
                    liveControl = (layer, host)
                }
                if !(morphSourceView is LoomMorphLiveLandingSource) || liveControl != nil {
                    closeMorphSourceRect = rootView.loomView.convert(morphSourceView.bounds, from: morphSourceView)
                    let shape = Self.host.controlShape(morphSourceView)
                    closeMorphControlCorner = shape.radius
                    closeMorphControlCorners = shape.corners
                }
            } else if landing["region"] == .bool(true), let region = morphRegionCandidate() {
                if let landing = region.landingLayer, heldRegionLands,
                   rootView.containerHost.frame.width >= 1, rootView.containerHost.frame.height >= 1,
                   let layer = landing() {
                    liveControl = (layer, region.view)
                }
                if region.landingLayer == nil || liveControl != nil {
                    closeMorphSourceRect = rootView.loomView.convert(region.rect, from: region.view)
                    closeMorphControlCorner = region.cornerRadius
                }
            } else if let stored = closeMorphRect, sourceImage != nil {
                closeMorphSourceRect = stored
                closeMorphControlCorner = closeMorphCorner
                closeMorphControlCorners = closeMorphCorners
            }
        }
        if let sourceRect = closeMorphSourceRect {
            if liveControl == nil {
                rootView.play("dismiss", [.string("morph"), .null])
            }
            let border = morphBorder
            let closeControlImage = liveControl == nil ? sourceImage : nil
            let startingFrame = liveControl != nil ? morph?.presentedOpeningFrame : nil
            morph?.cancel()
            rootView.isMorphing = true
            rootView.set(["morphing": .bool(true)])
            let request = MorphRequest(opening: false, host: rootView.loomView, liveContent: rootView.containerHost, restore: { [weak self] view in self?.restoreContainer(view) },
                image: closeControlImage, background: content?.modalBackgroundColor, borderWidth: border.width, borderColor: border.color,
                cornerRadius: content?.modalCornerRadius ?? Self.metrics.dimension("morphCorner"), controlCornerRadius: closeMorphControlCorner, controlCorners: closeMorphControlCorners,
                control: sourceRect, modal: rootView.containerFrame, liveControl: liveControl, startingFrame: startingFrame, completion: { [weak self, weak background] in
                    guard let self else {
                        background?.view.removeFromSuperview()
                        return
                    }
                    self.morph = nil
                    if liveControl != nil {
                        self.finishClosing()
                        return
                    }
                    self.releaseSource()
                    background?.play("dismiss", [.string("morphEnd"), .null], moving: [.chrome], holdsLastFrame: true) { [weak background] in
                        background?.view.removeFromSuperview()
                    }
                    self.detach()
                })
            morph = Self.host.morph(request)
            if morph == nil {
                rootView.isMorphing = false
            }
            return
        }
        if heldSource is LoomMorphLiveLandingSource || heldRegionLands {
            morph?.cancel()
            morph = nil
        }
        releaseSource()
        if case let .noneDelayed(duration) = dismissal {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(duration)) { [weak self, weak background] in
                background?.view.removeFromSuperview()
                self?.detach()
            }
        } else {
            background.play("dismiss", [.string("common"), layerMotion.map(Value.double) ?? .null], moving: [.chrome, .box], holdsLastFrame: true) { [weak self, weak background] in
                background?.view.removeFromSuperview()
                self?.detach()
            }
        }
        switch dismissal {
        case .common, .noMorph, .noneDelayed, .animateBackground:
            break
        case let .scaleToRect(newRect, contentView):
            let oldRect = contentView.convert(contentView.bounds, to: background.view)
            background.view.addSubview(contentView)
            contentView.frame = oldRect
            background.play("fly", Self.flight(background.view.convertToLayer(oldRect), background.view.convertToLayer(newRect)), moving: [.flight], flight: contentView.layer, holdsLastFrame: true)
        case let .scaleLayerToRect(destination, layer, source, sourceRect):
            guard let backgroundLayer = background.layer else { break }
            let oldRect = background.view.convertToLayer(source.convert(sourceRect, to: background.view))
            let newRect = background.view.convertToLayer(destination)
            guard !oldRect.isEmpty else { break }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.removeFromSuperlayer()
            layer.anchorPoint = .zero
            layer.frame = oldRect
            backgroundLayer.addSublayer(layer)
            background.play("fly", Self.flight(oldRect, newRect), moving: [.flight], flight: layer, holdsLastFrame: true)
            CATransaction.commit()
        }
    }

    private var morphBorder: (width: CGFloat, color: CGColor?) {
        guard let style = rootView.loomView.element(id: "modal.container")?.style, let ref = style.borderColor else { return (0, nil) }
        let color = rootView.loomView.theme.color(ref, default: "clear")
        return color.alpha > 0 && style.borderWidth > 0 ? (style.borderWidth, color) : (0, nil)
    }

    private func restoreContainer(_ view: NSView) {
        rootView.isMorphing = false
        rootView.reattachContainer(view)
        rootView.set(["morphing": .bool(false)])
    }

    private func finishClosing() {
        morph?.cancel()
        morph = nil
        releaseSource()
        rootView.view.removeFromSuperview()
        detach()
    }

    private func holdSource(_ view: NSView) {
        heldSource = view
        releaseHold = Self.host.hold(view)
    }

    private func releaseSource() {
        let release = releaseHold
        releaseHold = nil
        heldRegionLands = false
        heldSource = nil
        release?()
    }

    private func unregister(animated: Bool) {
        Self.syncBackdrops(in: presentingWindow, changing: self, closing: true, animated: animated)
        Self.registry.removeAll { $0.modal == nil || $0.modal === self }
        NotificationCenter.default.post(name: Self.stackDidChange, object: presentingWindow)
    }

    private func morphCandidate() -> NSView? {
        guard let source = morphSource?(), source.window === presentingWindow, (source === heldSource || !source.isHiddenOrHasHiddenAncestor), source.bounds.width >= 1, source.bounds.height >= 1 else {
            return nil
        }
        return source
    }

    private func morphRegionCandidate() -> Region? {
        guard let region = morphRegion?(), region.view.window === presentingWindow,
              !region.view.isHiddenOrHasHiddenAncestor, region.rect.width >= 1, region.rect.height >= 1 else { return nil }
        return region
    }

    private static func rectValue(_ rect: NSRect) -> Value {
        .list([.double(Double(rect.minX)), .double(Double(rect.minY)), .double(Double(rect.width)), .double(Double(rect.height))])
    }

    private static func flight(_ from: CGRect, _ to: CGRect) -> [Value] {
        [styled("exitSheet", [rectValue(from), rectValue(to)])["body"]!]
    }

    private static func kindName(_ appear: LoomModalView.Appear) -> String {
        switch appear {
        case .bottomToCenter: return "bottom"
        case .scaleCenter: return "scale"
        case .scaleFrom: return "rect"
        case .alpha: return "alpha"
        case .none: return "none"
        case .animateBackground: return "background"
        }
    }

    private func startMorph(from rect: NSRect, image: CGImage?, cornerRadius: CGFloat, corners: CACornerMask) {
        guard let content else { return }
        let border = morphBorder
        rootView.isMorphing = true
        rootView.set(["morphing": .bool(true)])
        let request = MorphRequest(opening: true, host: rootView.loomView, liveContent: rootView.containerHost, restore: { [weak self] view in self?.restoreContainer(view) },
            image: image, background: content.modalBackgroundColor, borderWidth: border.width, borderColor: border.color,
            cornerRadius: content.modalCornerRadius, controlCornerRadius: cornerRadius, controlCorners: corners,
            control: rect, modal: rootView.containerFrame, liveControl: nil, startingFrame: nil, completion: { [weak self] in
                self?.morph = nil
            })
        morph = Self.host.morph(request)
        if morph == nil {
            restoreContainer(rootView.containerHost)
        }
    }

    private func applySize(_ mode: String, _ size: NSSize) {
        switch mode {
        case "measure": content?.modalMeasure(size)
        case "window": resize(to: size, animated: false)
        case "clip": resize(to: rootView.clipFrame.size, animated: false)
        default: break
        }
    }

    public static var layerDuration: Double?

    private func present(_ content: LoomDocumentModalContent) {
        let view = topView
        let window = presentingWindow
        let traits = content.modalTraits
        let kind = Self.kindName(appear)
        let plan = Self.evaluate("modalPresentation", [.string(kind), .bool(animated), .bool(Self.host.reduceMotion()),
            .bool(traits.fullScreen), .bool(traits.contentBelow), .bool(isOverlay), Self.layerDuration.map(Value.double) ?? .null,
            .bool(morphSource != nil), .bool(morphRegion != nil), .bool(traits.dynamicSize), .bool(traits.placed)])
        let contentView = content.view
        func revealStandaloneContent() {
            let revealContent = Self.host.prepare([contentView]) {
                view.addSubview(contentView)
                let placement = Self.evaluate("modalStandalone", [Self.rectValue(view.frame), Self.rectValue(contentView.frame)])
                contentView.setFrameOrigin(placement.frame("rect").origin)
            }
            revealContent()
            if animated {
                rootView.play("reveal", [], moving: [.content], content: contentView)
            }
        }
        if plan["standalone"] == .string("below") {
            revealStandaloneContent()
        }
        let root = Self.root(view.bounds, window, content)
        content.modalWillAppear()
        rootView.frame = root.frame("rect")
        rootView.layer?.cornerRadius = root.dimension("corner")
        if plan["measure"] == .bool(true) {
            content.modalMeasure(rootView.bounds.size)
        }
        if rootView.loomView.hasPendingUpdate {
            LoomDocumentModalView.joinRunLoopCommit()
            rootView.loomView.updateNow()
        }
        rootView.containerHost.frame = rootView.containerFrame
        applySize(plan.layoutName("initial"), rootView.bounds.size)
        layerMotion = plan["layer"]?.asDouble
        let morphSourceView = plan["source"] == .bool(true) ? morphCandidate() : nil
        let sourceRegion = morphSourceView == nil && plan["region"] == .bool(true) ? morphRegionCandidate() : nil
        let morphStaticSource = plan["snapshot"] == .bool(true) ? morphSnapshot ?? Self.host.snapshot() : nil
        rootView.onParentResize = { [weak self] size in self?.applySize(plan.layoutName("resize"), size) }

        var belowView: NSView?
        if !isOverlay {
            belowView = view.subviews.first { Self.isOverlayRoot($0) || Self.host.overlayRoot($0) }
            if belowView == nil {
                belowView = view.subviews.first(where: Self.host.floatsAbove)
            }
        }

        let background = rootView
        let presentedContainer = containerView
        let revealBackground = Self.host.prepare([background.view]) {
            if let belowView {
                view.addSubview(background.view, positioned: .below, relativeTo: belowView)
            } else {
                view.addSubview(background.view)
            }
            Self.syncBackdrops(in: window, changing: self, closing: false, animated: animated)
        }
        if let morphSourceView {
            let sourceRect = rootView.loomView.convert(morphSourceView.bounds, from: morphSourceView)
            let displayedRect = rootView.loomView.convert(Self.host.displayedBounds(morphSourceView), from: morphSourceView)
            sourceImage = Self.host.controlImage(morphSourceView, nil)
            let shape = Self.host.controlShape(morphSourceView)
            if !(morphSourceView is LoomMorphLiveLandingSource) {
                closeMorphRect = sourceRect
            }
            closeMorphCorner = shape.radius
            closeMorphCorners = shape.corners
            startMorph(from: displayedRect, image: sourceImage, cornerRadius: shape.radius, corners: shape.corners)
        } else if let sourceRegion {
            let sourceRect = rootView.loomView.convert(sourceRegion.rect, from: sourceRegion.view)
            sourceImage = Self.host.controlImage(sourceRegion.view, sourceRegion.rect)
            if sourceRegion.landingLayer == nil {
                closeMorphRect = sourceRect
            }
            closeMorphCorner = sourceRegion.cornerRadius
            startMorph(from: sourceRect, image: sourceImage, cornerRadius: sourceRegion.cornerRadius, corners: LoomModalMorph.allCorners)
        } else if let morphStaticSource {
            let windowRect = window.convertFromScreen(morphStaticSource.screenRect)
            let sourceRect = rootView.loomView.convert(windowRect, from: nil)
            sourceImage = morphStaticSource.image
            startMorph(from: sourceRect, image: sourceImage, cornerRadius: 0, corners: LoomModalMorph.allCorners)
        }
        if plan["standalone"] == .string("above") {
            revealStandaloneContent()
        }
        let focus = Self.evaluate("modalFocus", [rootView.isPassivePreview ? .null : traits.focus.map(Value.bool) ?? .null])
        switch focus.layoutName("focus") {
        case "controller": _ = window.makeFirstResponder(content.modalFirstResponder())
        case "clear": _ = window.makeFirstResponder(nil)
        default: break
        }
        if !animated {
            content.modalDidAppear(false)
        }
        revealBackground()
        if animated {
            let morphs = morphSourceView != nil || morphStaticSource != nil || sourceRegion != nil
            var from: Value = .null
            if case let .scaleFrom(rect) = appear { from = Self.rectValue(rect) }
            let motion = Self.styled("enterSheet", [.string(kind), .bool(traits.fullScreen),
                .bool(!morphs && plan["ordinary"] == .bool(true)), .bool(traits.visualEffect), from, Self.rectValue(presentedContainer.frame)])
            background.play("present", [motion["body"]!, layerMotion.map(Value.double) ?? .null], moving: [.chrome, .box]) { [weak self] in
                guard let self, !self.isClosing else { return }
                self.content?.modalDidAppear(true)
            }
        }
        if morph != nil {
            if let morphSourceView {
                holdSource(morphSourceView)
            } else if let onHold = sourceRegion?.onHold {
                releaseHold = { onHold(false) }
                heldRegionLands = sourceRegion?.landingLayer != nil
                onHold(true)
            }
        }
    }

    private static func syncBackdrops(in window: NSWindow, changing: LoomDocumentModal, closing: Bool, animated: Bool) {
        let stack = presented.filter { $0.presentingWindow === window }
        let items = stack.map { modal -> Value in
            .record(["attached": .bool(modal.rootView.view.superview != nil), "full": modal.rootView.value("full") ?? .null,
                     "blur": modal.rootView.value("blur") ?? .null, "alpha": modal.rootView.value("dimAlpha") ?? .null])
        }
        let plan = styled("modalStack", [.list(items), stack.firstIndex(where: { $0 === changing }).map(Value.int) ?? .null,
            .bool(closing), .bool(animated)])
        for item in plan["blur"]?.asList ?? [] {
            guard case let .record(entry) = item, let index = entry["index"]?.asInt, stack.indices.contains(index) else { continue }
            stack[index].rootView.set(["blurShown": entry["visible"]!])
        }
        if let index = plan["target"]?.asInt, stack.indices.contains(index), let args = plan["handover"]?.asList {
            stack[index].rootView.play("handOver", args)
        }
    }

    private static func engineMorph(_ request: MorphRequest) -> LoomDocumentModalMorphing? {
        if request.opening {
            return LoomModalMorph.open(host: request.host, realView: nil, liveContent: request.liveContent, restoreLiveContent: request.restore, controlImage: request.image, modalImage: nil, backgroundColor: request.background, borderWidth: request.borderWidth, borderColor: request.borderColor, cornerRadius: request.cornerRadius, controlCornerRadius: request.controlCornerRadius, controlCorners: request.controlCorners, from: request.control, to: request.modal, completion: request.completion)
        }
        return LoomModalMorph.close(host: request.host, realView: nil, liveContent: request.liveContent, restoreLiveContent: request.restore, controlImage: request.image, modalImage: nil, backgroundColor: request.background, borderWidth: request.borderWidth, borderColor: request.borderColor, cornerRadius: request.cornerRadius, controlCornerRadius: request.controlCornerRadius, controlCorners: request.controlCorners, to: request.control, from: request.modal, liveControl: request.liveControl, startingFrame: request.startingFrame, completion: request.completion)
    }

    private static func hideSource(_ view: NSView) -> () -> Void {
        let hidden = view.isHidden
        let opacity = view.layer?.opacity
        let hide = hostsVisualEffect(view)
        if hide { view.isHidden = true } else { view.layer?.opacity = 0 }
        (view as? LoomMorphHoldObserving)?.morphHoldDidChange(true)
        return { [weak view] in
            if hide { view?.isHidden = hidden } else if let opacity { view?.layer?.opacity = opacity }
            (view as? LoomMorphHoldObserving)?.morphHoldDidChange(false)
        }
    }

    private static func hostsVisualEffect(_ view: NSView) -> Bool {
        view is NSVisualEffectView || view.subviews.contains(where: hostsVisualEffect)
    }

    private static var monitors: [ObjectIdentifier: Any] = [:]

    private static func monitorKeys(_ window: NSWindow, _ owner: NSObject, _ bindings: Bindings, _ content: LoomDocumentModalContent) {
        removeMonitor(window, owner)
        let key = ObjectIdentifier(owner)
        monitors[key] = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak window, weak owner] event in
            guard let window, let owner = owner as? LoomDocumentModal, event.window === window else { return event }
            let escape = event.type == .keyDown && event.keyCode == 53
            guard owner.isClosing || presented.last(where: { $0.presentingWindow === window && (escape || !$0.rootView.isPassivePreview) }) === owner else { return event }
            if event.type != .keyDown {
                bindings.closingPress?()
                return bindings.pointer?() == .invoked ? nil : event
            }
            if window.isComposingText { return event }
            let handler = escape ? bindings.escape : event.keyCode == 36 || event.keyCode == 76 ? bindings.enter : bindings.any
            return handler?() == .invoked ? nil : event
        }
    }

    private static func removeMonitor(_ window: NSWindow, _ owner: NSObject) {
        if let monitor = monitors.removeValue(forKey: ObjectIdentifier(owner)) {
            NSEvent.removeMonitor(monitor)
        }
    }
}
