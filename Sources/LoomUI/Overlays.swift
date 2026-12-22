import AppKit
import LoomCore

public final class LoomWindowOverlay {
    public let view: LoomView
    public private(set) weak var presenter: LoomView?
    public private(set) var isClosed = false

    init(view: LoomView, presenter: LoomView) {
        self.view = view
        self.presenter = presenter
        view.hostHitTest = { _, _ in nil }
        view.backgroundToken = "clear"
        view.acceptsFocus = false
    }

    func attach() -> Bool {
        guard let presenter, let content = presenter.window?.contentView else { return false }
        view.theme = presenter.theme
        view.frame = content.bounds
        view.autoresizingMask = [.width, .height]
        content.addSubview(view, positioned: .above, relativeTo: nil)
        view.updateNow()
        return true
    }

    public func rect(ofElement id: String, in source: LoomView) -> CGRect? {
        guard let element = source.element(id: id) else { return nil }
        return view.convert(source.rect(of: element), from: source)
    }

    @discardableResult
    public func handOff(elementId: String, to presenter: LoomView, elementId target: String) -> Bool {
        guard let control = view.releaseNativeControl(id: elementId) else { return false }
        return presenter.adoptNative(control, forElementId: target)
    }

    public func syncTheme() {
        if let presenter { view.theme = presenter.theme }
    }

    public func close() {
        guard !isClosed else { return }
        isClosed = true
        view.removeFromSuperview()
        presenter?.windowOverlays.removeAll { $0 === self }
    }
}

extension LoomView {
    @discardableResult
    public func presentWindowOverlay(_ document: Document, initialState: [String: Value] = [:], images: LoomImageSource? = nil,
                                     media: LoomNativeControlFactory? = nil, layers: LoomHostedLayerFactory? = nil,
                                     trust overlayTrust: LoomTrust? = nil) -> LoomWindowOverlay? {
        guard window != nil else { return nil }
        let view = LoomView(document: document, theme: theme, initialState: initialState, images: images, media: media, layers: layers,
                            trust: min(overlayTrust ?? trust, trust))
        let overlay = LoomWindowOverlay(view: view, presenter: self)
        guard overlay.attach() else { return nil }
        windowOverlays.append(overlay)
        return overlay
    }

    func closeWindowOverlays() {
        let overlays = windowOverlays
        windowOverlays.removeAll()
        for overlay in overlays { overlay.close() }
    }
}

private final class LoomOverlayHostWindow: NSWindow {
    var takesKey = false
    override var canBecomeKey: Bool { takesKey }
}

public final class LoomOverlayWindow {
    public let window: NSWindow
    public let view: LoomView
    private var borrowed: [Borrowed] = []

    struct Borrowed {
        let view: NSView
        weak var superview: NSView?
        weak var contentWindow: NSWindow?
        let frame: CGRect
        weak var above: NSView?
    }

    public static func spanning(_ rects: [CGRect]) -> CGRect {
        rects.reduce(CGRect.null) { $0.union($1) }.integral
    }

    public static var reducesMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    public static func commonScreen(_ rects: [CGRect], screens: [CGRect]? = nil) -> CGRect? {
        guard !rects.isEmpty else { return nil }
        let frames = screens ?? NSScreen.screens.map { $0.frame }
        return frames.first { screen in rects.allSatisfy { screen.contains(CGPoint(x: $0.midX, y: $0.midY)) } }
    }

    public static func screenFrame(spanning rects: [CGRect], margin: CGFloat = 0, screens: [CGRect]? = nil) -> CGRect? {
        guard let screen = commonScreen(rects, screens: screens) else { return nil }
        let frame = rects.reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -margin, dy: -margin).intersection(screen)
        return frame.isEmpty ? nil : frame
    }

    public static func beforeNextWait(_ body: @escaping () -> Void) {
        var pending: (() -> Void)? = body
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue, false, 1_999_999) { _, _ in
            autoreleasepool {
                let run = pending
                pending = nil
                run?()
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    public init(document: Document, screenFrame: CGRect, level: NSWindow.Level = .normal, theme: LoomTheme = .light,
                initialState: [String: Value] = [:], images: LoomImageSource? = nil, media: LoomNativeControlFactory? = nil,
                layers: LoomHostedLayerFactory? = nil, trust: LoomTrust = .user) {
        window = LoomOverlayHostWindow(contentRect: screenFrame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = level
        window.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        view = LoomView(document: document, theme: theme, initialState: initialState, frame: CGRect(origin: .zero, size: screenFrame.size),
                        images: images, media: media, layers: layers, trust: trust)
        view.hostHitTest = { _, _ in nil }
        view.backgroundToken = "clear"
        view.acceptsFocus = false
        view.autoresizingMask = [.width, .height]
        window.contentView = view
    }

    public func show(above target: NSWindow?, takesKey: Bool = false) {
        window.disableScreenUpdatesUntilFlush()
        if let target {
            window.level = target.level
            window.order(.above, relativeTo: target.windowNumber)
        } else {
            window.orderFrontRegardless()
        }
        if takesKey {
            (window as? LoomOverlayHostWindow)?.takesKey = true
            window.makeKey()
        }
        view.updateNow()
    }

    public func rect(fromScreen rect: CGRect) -> CGRect {
        view.convert(window.convertFromScreen(rect), from: nil)
    }

    public func rect(ofElement id: String) -> CGRect? {
        view.element(id: id).map { view.rect(of: $0) }
    }

    public func borrow(_ hosted: NSView, at frame: CGRect) {
        if !borrowed.contains(where: { $0.view === hosted }) {
            let siblings = hosted.superview?.subviews ?? []
            let index = siblings.firstIndex { $0 === hosted }
            let below = index.flatMap { $0 > 0 ? siblings[$0 - 1] : nil }
            let contentWindow = hosted.window.flatMap { $0.contentView === hosted ? $0 : nil }
            borrowed.append(Borrowed(view: hosted, superview: hosted.superview, contentWindow: contentWindow, frame: hosted.frame, above: below))
            if let contentWindow {
                let placeholder = NSView(frame: hosted.frame)
                placeholder.autoresizingMask = hosted.autoresizingMask
                contentWindow.contentView = placeholder
            }
        }
        if hosted.superview !== view { view.addSubview(hosted, positioned: .above, relativeTo: nil) }
        hosted.frame = frame
    }

    public func borrow(_ hosted: NSView, into id: String, completion: (() -> Void)? = nil) {
        view.updateNow()
        borrow(hosted, at: rect(ofElement: id) ?? hosted.frame)
        view.mirrorKeyframes(of: id, onto: hosted, holdsLastFrame: true, completion: completion)
    }

    public func mirror(_ id: String, onto foreign: NSView, completion: (() -> Void)? = nil) {
        view.mirrorKeyframes(of: id, onto: foreign, completion: completion)
    }

    public func mirror(_ id: String, onto layer: CALayer, completion: (() -> Void)? = nil) {
        view.mirrorKeyframes(of: id, onto: layer, completion: completion)
    }

    public func giveBack(_ hosted: NSView, to target: NSWindow) {
        target.disableScreenUpdatesUntilFlush()
        release(hosted)
        target.contentView = hosted
    }

    public func release(_ hosted: NSView) {
        view.stopMirroringKeyframes(onto: hosted)
        guard let index = borrowed.firstIndex(where: { $0.view === hosted }) else { return }
        borrowed.remove(at: index)
        hosted.removeFromSuperview()
    }

    public func giveBack(_ hosted: NSView) {
        view.stopMirroringKeyframes(onto: hosted)
        guard let index = borrowed.firstIndex(where: { $0.view === hosted }) else { return }
        let record = borrowed.remove(at: index)
        if let contentWindow = record.contentWindow {
            contentWindow.disableScreenUpdatesUntilFlush()
            hosted.removeFromSuperview()
            contentWindow.contentView = hosted
            return
        }
        guard let home = record.superview else {
            hosted.removeFromSuperview()
            return
        }
        if let above = record.above, above.superview === home {
            home.addSubview(hosted, positioned: .above, relativeTo: above)
        } else {
            home.addSubview(hosted, positioned: .below, relativeTo: nil)
        }
        hosted.frame = record.frame
    }

    public func finish() {
        for record in borrowed.reversed() { giveBack(record.view) }
        view.forgetKeyframeMirrors()
        window.orderOut(nil)
        window.contentView = nil
    }

    public func close() {
        for record in borrowed.reversed() { giveBack(record.view) }
        for mirror in view.keyframeMirrors {
            if let target = mirror.target { view.stopMirroringKeyframes(onto: target) }
            if let layer = mirror.layer { view.stopMirroringKeyframes(onto: layer) }
        }
        window.orderOut(nil)
        window.contentView = nil
    }
}

public final class LoomSnapshotImages: LoomImageSource {
    private var images: [String: CGImage] = [:]
    public var fallback: LoomImageSource?

    public init(fallback: LoomImageSource? = nil) {
        self.fallback = fallback
    }

    public func set(_ image: CGImage?, for name: String) {
        images[name] = image
    }

    public func handles(_ name: String) -> Bool {
        images[name] != nil || fallback?.handles(name) == true
    }

    public func loadImage(_ name: String, size: CGSize, scale: CGFloat, update: @escaping (CGImage?, Bool) -> Void) -> LoomImageRequest? {
        if let image = images[name] {
            update(image, false)
            return nil
        }
        return fallback?.loadImage(name, size: size, scale: scale, update: update)
    }

    public static func capture(_ view: NSView, maximumPointSize: CGFloat? = nil, scale requestedScale: CGFloat? = nil) -> CGImage? {
        let size = view.bounds.size
        guard size.width >= 1, size.height >= 1 else { return nil }
        let fit = maximumPointSize.map { min(1, $0 / max(size.width, size.height)) } ?? 1
        let scale = max(1, requestedScale ?? view.window?.loomRasterScale ?? 2) * fit
        if let layer = view.layer {
            return LoomRaster.capture(layer, size: size, scale: scale, flipped: layer.contentsAreFlipped() || view.isFlipped)
        }
        guard let pixels = LoomRuntimeLimits.bitmap(width: size.width, height: size.height, scale: scale),
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let image = rep.cgImage else { return nil }
        let frame = CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height)
        return LoomRaster.image(in: frame, scale: 1, flipped: false, space: LoomRasterSpace.sRGB) { $0.draw(image, in: frame) }
    }
}

public enum LoomWindowPop {
    public static let scale: CGFloat = 1.04
    static let key = "loom.windowPop"
    private static let hides = NSMapTable<NSWindow, NSObject>.weakToStrongObjects()

    public static func show(_ window: NSWindow, content: NSView?, fade: Double = 0.2, scaleDuration: Double = 0.3) {
        hides.removeObject(forKey: window)
        window.alphaValue = 0
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        if let content, !LoomOverlayWindow.reducesMotion() { scaleCenter(content, from: scale, to: 1, duration: scaleDuration, holds: false) }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = fade
            window.animator().alphaValue = 1
        }, completionHandler: nil)
    }

    public static func hide(_ window: NSWindow, content: NSView?, duration: Double = 0.3, completion: (() -> Void)? = nil) {
        if let content, !LoomOverlayWindow.reducesMotion() { scaleCenter(content, from: 1, to: scale, duration: duration, holds: true) }
        let hiding = NSObject()
        hides.setObject(hiding, forKey: window)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            window.animator().alphaValue = 0
        }, completionHandler: {
            if hides.object(forKey: window) === hiding {
                hides.removeObject(forKey: window)
                window.orderOut(nil)
                window.alphaValue = 1
                content?.layer?.removeAnimation(forKey: key)
            }
            completion?()
        })
    }

    public static func fadeInTitlebar(of window: NSWindow, duration: Double = 0.2) {
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window.standardWindowButton($0) }
        var views: [NSView] = buttons
        if window.titleVisibility == .visible, !window.title.isEmpty, let titlebar = buttons.first?.superview {
            views += titlebar.subviews.filter { $0 is NSTextField }
        }
        let alphas = views.map { ($0, $0.alphaValue) }
        alphas.forEach { $0.0.alphaValue = 0 }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            alphas.forEach { $0.0.animator().alphaValue = $0.1 }
        }, completionHandler: nil)
    }

    static func scaleCenter(_ content: NSView, from: CGFloat, to: CGFloat, duration: Double, holds: Bool) {
        if content.layer == nil { content.wantsLayer = true }
        guard let layer = content.layer else { return }
        let backing = content.window?.loomRasterScale ?? 2
        let center = CGPoint(x: (content.frame.width / 2 * backing).rounded(.down) / backing, y: (content.frame.height / 2 * backing).rounded(.down) / backing)
        func scaled(_ s: CGFloat) -> NSValue {
            var t = CATransform3DMakeTranslation(center.x, center.y, 0)
            t = CATransform3DScale(t, s, s, 1)
            return NSValue(caTransform3D: CATransform3DTranslate(t, -center.x, -center.y, 0))
        }
        let animation = CABasicAnimation(keyPath: "transform")
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        animation.fromValue = scaled(from)
        animation.toValue = scaled(to)
        animation.duration = duration
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = !holds
        layer.add(animation, forKey: key)
    }
}
