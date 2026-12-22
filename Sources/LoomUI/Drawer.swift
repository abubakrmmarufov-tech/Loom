import AppKit
import LoomCore
import LoomLayoutPlans

public enum LoomEasing {
    public static var easeOutCirc: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0, 0.55, 0.45, 1) }
    public static var easeInCirc: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0.55, 0, 1, 0.45) }
}

public struct LoomDrawerMotion: Equatable {
    public var duration: TimeInterval
    public var enter: CAMediaTimingFunction
    public var exit: CAMediaTimingFunction
    public var scrimEnter: CAMediaTimingFunction
    public var scrimExit: CAMediaTimingFunction

    public init(duration: TimeInterval, enter: CAMediaTimingFunction, exit: CAMediaTimingFunction, scrimEnter: CAMediaTimingFunction? = nil, scrimExit: CAMediaTimingFunction? = nil) {
        self.duration = max(0, duration)
        self.enter = enter
        self.exit = exit
        self.scrimEnter = scrimEnter ?? enter
        self.scrimExit = scrimExit ?? exit
    }

    public static func named(_ curve: String?, milliseconds: Double? = nil) -> LoomDrawerMotion {
        let duration = (milliseconds ?? 230) / 1000
        switch curve {
        case "easeOutCirc":
            return LoomDrawerMotion(duration: duration, enter: LoomEasing.easeOutCirc, exit: LoomEasing.easeOutCirc, scrimEnter: LoomEasing.easeOutCirc, scrimExit: CAMediaTimingFunction(name: .linear))
        case "desktop":
            return LoomDrawerMotion(duration: duration, enter: CAMediaTimingFunction(controlPoints: 0.16, 0.72, 0.24, 1), exit: CAMediaTimingFunction(controlPoints: 0.4, 0, 0.8, 0.4))
        case "easeInOut":
            return LoomDrawerMotion(duration: duration, enter: CAMediaTimingFunction(name: .easeInEaseOut), exit: CAMediaTimingFunction(name: .easeInEaseOut))
        case "easeOut":
            return LoomDrawerMotion(duration: duration, enter: CAMediaTimingFunction(name: .easeOut), exit: CAMediaTimingFunction(name: .easeOut))
        default:
            return LoomDrawerMotion(duration: duration, enter: CAMediaTimingFunction(name: .easeOut), exit: CAMediaTimingFunction(name: .easeIn))
        }
    }
}

extension LoomView {
    static let liveDrawers = NSHashTable<LoomDrawer>.weakObjects()
}

private final class LoomDrawerSlot: LoomHostFramedControl {
    let view: NSView

    init(_ view: NSView) {
        self.view = view
    }

    func update(_ element: Element, theme: LoomTheme, animated: Bool) {}
}

private final class LoomDrawerSource {
    weak var drawer: LoomDrawer?
    var presented: LoomDrawer?
}

public final class LoomDrawer {
    public let view: LoomView
    public private(set) var content: LoomView
    public let motion: LoomDrawerMotion
    public var maximumPanelWidth: CGFloat = 304 { didSet { view.needsLayout = true } }
    public var minimumGap: CGFloat = 36 { didSet { view.needsLayout = true } }
    public var scrimOpacity: CGFloat = 0.32
    public var rightToLeft: Bool = LoomView.interfaceRightToLeft
    public var onDismiss: (() -> Void)?
    public static var reducesMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    public private(set) var isClosing = false
    private var keyMonitor: Any?
    private var slot = 0
    private let source = LoomDrawerSource()

    public init(content: LoomView, motion: LoomDrawerMotion = .named(nil)) {
        self.content = content
        self.motion = motion
        let source = self.source
        view = LoomView(document: LoomPlans.drawer, frame: .zero, media: { _, _ in source.drawer.map { LoomDrawerSlot($0.content) } }, trust: .app)
        source.drawer = self
        view.wantsLayer = true
        view.backgroundToken = "clear"
        view.autoresizingMask = [.width, .height]
        view.acceptsFocus = false
        view.onHostLayout = { [weak self] in self?.layout() }
        view.hostHitTest = { [weak self] _, fallback in self?.isClosing == true ? nil : fallback() }
        view.onHostPrimaryPointer = { [weak self] event, point in self?.pointer(event, at: point) ?? false }
        view.onWindowChange = { [weak self] change in
            guard case .attachment(nil) = change else { return }
            self?.removeKeyMonitor()
        }
        LoomView.liveDrawers.add(self)
        render()
    }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    public static func hosting(_ view: NSView) -> LoomDrawer? {
        LoomView.liveDrawers.allObjects.first { $0.view === view }
    }

    public var bounds: NSRect { view.bounds }

    public var panelWidth: CGFloat { min(maximumPanelWidth, max(0, bounds.width - minimumGap)) }

    public var panelFrame: CGRect {
        CGRect(x: rightToLeft ? bounds.width - panelWidth : 0, y: 0, width: panelWidth, height: bounds.height)
    }

    private func render() {
        view.runtime.set("view", .record(["panels": .list([.string("panel:\(slot)")])]))
        view.updateNow()
    }

    private func layout() {
        if content.frame != panelFrame { content.frame = panelFrame }
    }

    public func present(in parent: NSView) {
        LoomView.liveDrawers.allObjects.filter { $0 !== self && $0.view.superview === parent }.forEach { $0.removeImmediately() }
        source.presented = self
        isClosing = false
        view.frame = parent.bounds
        parent.addSubview(view)
        content.frame = panelFrame
        content.layoutSubtreeIfNeeded()
        installKeyMonitor()
        animate(entering: true)
    }

    public func replaceContent(_ next: LoomView) {
        guard next !== content else { return }
        let transform = content.layer?.transform
        content = next
        next.frame = panelFrame
        slot += 1
        render()
        if let transform { next.layer?.transform = transform }
    }

    public func dismiss() {
        guard !isClosing else { return }
        isClosing = true
        removeKeyMonitor()
        animate(entering: false)
    }

    public func removeImmediately() {
        isClosing = true
        removeKeyMonitor()
        finish()
    }

    private func pointer(_ event: NSEvent, at point: CGPoint) -> Bool {
        switch event.type {
        case .leftMouseDown:
            if !panelFrame.contains(point) { dismiss() }
        case .leftMouseDragged:
            view.nextResponder?.mouseDragged(with: event)
        case .leftMouseUp:
            view.nextResponder?.mouseUp(with: event)
        default:
            return false
        }
        return true
    }

    func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        guard !isClosing, let window = view.window, event.window === window else { return event }
        if event.keyCode == 53 {
            dismiss()
            return nil
        }
        if event.modifierFlags.contains(.command) { return event }
        return nil
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyDown(event)
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    private func finish() {
        view.removeFromSuperview()
        let callback = onDismiss
        onDismiss = nil
        source.presented = nil
        callback?()
    }

    static let slideKey = "loom.drawer.slide"
    static let scrimKey = "loom.drawer.scrim"

    private func animate(entering: Bool) {
        let duration = LoomDrawer.reducesMotion() ? 0 : motion.duration
        let slide = entering ? motion.enter : motion.exit
        let scrim = entering ? motion.scrimEnter : motion.scrimExit
        let offset = (rightToLeft ? 1 : -1) * panelWidth
        let closed = NSColor.black.withAlphaComponent(0).cgColor
        let open = NSColor.black.withAlphaComponent(scrimOpacity).cgColor
        content.wantsLayer = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if !entering {
            if duration > 0 {
                CATransaction.setCompletionBlock { [weak self] in if self?.isClosing == true { self?.finish() } }
            }
        }
        func change(_ layer: CALayer?, _ keyPath: String, key: String, from: Any, to: Any, timing: CAMediaTimingFunction) {
            guard let layer else { return }
            let start = entering ? from : (layer.presentation()?.value(forKeyPath: keyPath) ?? layer.value(forKeyPath: keyPath) ?? to)
            let end = entering ? to : from
            layer.setValue(end, forKeyPath: keyPath)
            guard duration > 0 else { return }
            let animation = CABasicAnimation(keyPath: keyPath)
            animation.duration = duration
            animation.fromValue = start
            animation.toValue = end
            animation.timingFunction = timing
            layer.add(animation, forKey: key)
        }
        change(content.layer, "transform.translation.x", key: LoomDrawer.slideKey, from: offset, to: CGFloat.zero, timing: slide)
        change(view.layer, "backgroundColor", key: LoomDrawer.scrimKey, from: closed, to: open, timing: scrim)
        CATransaction.commit()
        if !entering, duration == 0 { finish() }
    }
}
