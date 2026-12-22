import AppKit
import LoomCore
import LoomNavigation
@_exported import struct LoomNavigation.LoomSwipeTracker

final class LoomNativeContainerView: NSView {
    let content: NSView?
    var resized: ((CGSize) -> Void)?
    var moved: ((Bool) -> Void)?
    weak var surface: LoomPresentationSlot?
    private var mounted: LoomPresentationSlot?

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        mounted = superview != nil && surface?.retainWhilePresented == true ? surface : nil
    }

    override func mouseMoved(with event: NSEvent) {
        if let surface { surface.moved?(event) } else { super.mouseMoved(with: event) }
    }

    override func mouseEntered(with event: NSEvent) {
        if let surface { surface.moved?(event) } else { super.mouseEntered(with: event) }
    }

    override func mouseExited(with event: NSEvent) {
        if let surface { surface.exited?(event) } else { super.mouseExited(with: event) }
    }

    override func cursorUpdate(with event: NSEvent) {
        if let cursor = surface?.cursor { cursor() } else { super.cursorUpdate(with: event) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { mounted = nil } else if surface?.retainWhilePresented == true { mounted = surface }
        moved?(true)
    }
    override func setFrameOrigin(_ point: NSPoint) {
        let changed = point != frame.origin
        super.setFrameOrigin(point)
        if changed { moved?(false) }
    }
    var passThroughBackground = false
    var ignoreHits = false
    let takesHits: Bool
    var usesFlippedCoordinates = true
    var accepts: ((CGPoint) -> Bool)?
    weak var search: LoomSearchField?
    var press: ((NSEvent) -> Void)?
    var zoom: ((NSEvent) -> Bool)?
    override func mouseDown(with event: NSEvent) {
        if let search { search.mouseDown(at: convert(event.locationInWindow, from: nil)) }
        else if let press { press(event) }
        else { super.mouseDown(with: event) }
    }
    override func mouseUp(with event: NSEvent) {
        if let search { search.mouseUp(at: convert(event.locationInWindow, from: nil)) }
        else if let release = surface?.release { release(event) }
        else { super.mouseUp(with: event) }
    }
    override func scrollWheel(with event: NSEvent) {
        guard surface?.blocksScroll != true else { return }
        if let scroll = search?.onScroll { scroll(event) } else { super.scrollWheel(with: event) }
    }
    override func accessibilityChildren() -> [Any]? {
        search?.accessibilityChildren(parent: self) ?? super.accessibilityChildren()
    }
    override func magnify(with event: NSEvent) {
        if zoom?(event) != true { super.magnify(with: event) }
    }
    private(set) var mirror = CGPoint(x: 1, y: 1)

    init(_ content: NSView?, takesHits: Bool) {
        self.content = content
        self.takesHits = takesHits
        super.init(frame: content?.frame ?? .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        if let content {
            content.frame = bounds
            addSubview(content)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { usesFlippedCoordinates }
    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        if ignoreHits || surface?.passive == true { return nil }
        if let accepts { return accepts(point) ? self : nil }
        guard takesHits, let target = super.hitTest(point) else { return nil }
        if let route = surface?.route { return route(target, point) }
        return passThroughBackground && target === self ? nil : target
    }

    override func setFrameSize(_ newSize: NSSize) {
        let previous = frame.size
        super.setFrameSize(newSize)
        if previous != newSize { surface?.resize(from: previous) }
        resized?(newSize)
        if let content, content.frame != bounds { content.frame = bounds }
        applyMirror()
    }

    override func updateLayer() {
        super.updateLayer()
        applyMirror()
    }

    func setMirror(_ value: CGPoint) {
        guard value != mirror else { return }
        mirror = value
        applyMirror()
    }

    private func applyMirror() {
        guard let layer else { return }
        let x = bounds.width * (0.5 - layer.anchorPoint.x), y = bounds.height * (0.5 - layer.anchorPoint.y)
        let transform = mirror == CGPoint(x: 1, y: 1) ? CATransform3DIdentity
            : CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(x, y, 0), mirror.x, mirror.y, 1), -x, -y, 0)
        guard !CATransform3DEqualToTransform(layer.sublayerTransform, transform) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.sublayerTransform = transform
        CATransaction.commit()
    }
}

public class LoomLayerSlot {
    fileprivate let container: LoomNativeContainerView
    public var view: NSView { container }
    var passThroughBackground: Bool {
        get { container.passThroughBackground }
        set { container.passThroughBackground = newValue }
    }
    var ignoreHits: Bool {
        get { container.ignoreHits }
        set { container.ignoreHits = newValue }
    }

    func bindSearch(_ field: LoomSearchField) {
        container.search = field
        container.setAccessibilityElement(false)
    }

    public func interaction(accepts: @escaping (CGPoint) -> Bool, press: @escaping (NSEvent) -> Void, zoom: @escaping (NSEvent) -> Bool) {
        container.accepts = accepts
        container.press = press
        container.zoom = zoom
    }

    public var onResize: ((CGSize) -> Void)? {
        get { container.resized }
        set { container.resized = newValue }
    }
    public var onMove: ((Bool) -> Void)? {
        get { container.moved }
        set { container.moved = newValue }
    }

    public init(_ control: LoomNativeControl? = nil, flipped: Bool = true, interactive: Bool = false) {
        container = LoomNativeContainerView(control?.view, takesHits: control.map { $0.hitPolicy != .none } ?? interactive)
        container.usesFlippedCoordinates = flipped
    }
}

public class LoomPresentationSlot: LoomLayerSlot {
    var retainWhilePresented: Bool { false }
    var passive: Bool { false }
    var blocksScroll: Bool { false }
    var moved: ((NSEvent) -> Void)?
    var exited: ((NSEvent) -> Void)?
    var cursor: (() -> Void)?
    var release: ((NSEvent) -> Void)?
    var press: ((NSEvent) -> Void)? {
        get { container.press }
        set { container.press = newValue }
    }
    public var frame: CGRect {
        get { view.frame }
        set { view.frame = newValue }
    }
    public var bounds: CGRect { view.bounds }
    public var layer: CALayer? { view.layer }
    public var window: NSWindow? { view.window }

    init(frame: CGRect) {
        super.init(interactive: true)
        view.frame = frame
        view.setAccessibilityElement(false)
        container.surface = self
    }

    func resize(from previous: CGSize) {}
    var route: ((NSView, CGPoint) -> NSView?)?
}

public class LoomNativeContainer: LoomNativeMotionControl {
    public let control: LoomNativeControl
    private let slot: LoomLayerSlot
    private var container: LoomNativeContainerView { slot.container }

    public static func wrapping(_ control: LoomNativeControl) -> LoomNativeContainer {
        control is LoomNativePlaybackControl ? LoomNativePlaybackContainer(control) : LoomNativeContainer(control)
    }

    fileprivate init(_ control: LoomNativeControl) {
        self.control = control
        slot = LoomLayerSlot(control)
    }

    public var view: NSView { container }
    public var hitPolicy: LoomNativeHitPolicy { control.hitPolicy }
    public var followsAncestorOpacity: Bool { control.followsAncestorOpacity }
    public var followsAncestorMotion: Bool { control.followsAncestorMotion }
    public var clipsToScrollViewport: Bool { control.clipsToScrollViewport }
    public func frame(for rect: CGRect) -> CGRect { control.frame(for: rect) }

    public func update(_ element: Element, theme: LoomTheme, animated: Bool) {
        control.update(element, theme: theme, animated: animated)
        let style = element.style
        container.setMirror(CGPoint(x: style.scaleX < 0 ? -1 : 1, y: style.scaleY < 0 ? -1 : 1))
        round(style, animated: animated)
    }

    public func move(to frame: CGRect, curve: LoomCurve?) {
        guard let layer = container.layer else {
            container.frame = frame
            return
        }
        var targets: [(CALayer, [LoomLayerProperty])] = [(layer, [.position, .bounds, .sublayerTransform])]
        if let inner = control.view.layer { targets.append((inner, [.position, .bounds])) }
        LoomCurve.update(targets, curve: curve) { container.frame = frame }
    }

    private func round(_ style: ElementStyle, animated: Bool) {
        guard let layer = container.layer else { return }
        let corners = LoomCornerRadii(style.corners, fallback: style.cornerRadius)
        let radius = corners.map { max($0.topLeading, $0.topTrailing, $0.bottomLeading, $0.bottomTrailing) } ?? style.cornerRadius
        let mask = corners?.maskedCorners ?? LoomCornerRadii.all
        if layer.maskedCorners != mask { layer.maskedCorners = mask }
        layer.loomContinuousCorners = corners?.continuous ?? false
        guard layer.cornerRadius != radius else { return }
        let from = (layer.presentation() ?? layer).cornerRadius
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.cornerRadius = radius
        CATransaction.commit()
        guard animated, style.animation > 0 else { return }
        let curve = style.animationCurve ?? LoomCurve(kind: .timing("default"), duration: style.animation, delay: 0)
        layer.add(curve.animation(keyPath: "cornerRadius", from: from, to: radius), forKey: "cornerRadius")
    }
}

final class LoomNativePlaybackContainer: LoomNativeContainer, LoomNativePlaybackControl {
    var playsInBackgroundWindow: Bool { (control as? LoomNativePlaybackControl)?.playsInBackgroundWindow ?? false }
    func setPlayable(_ playable: Bool) { (control as? LoomNativePlaybackControl)?.setPlayable(playable) }
}

public protocol LoomEventTransparentView: AnyObject {
    var isEventLess: Bool { get }
}

public struct LoomWindowBridge {
    public var inLiveSwiping: (NSWindow) -> Bool = { _ in false }
    public var navigationSwipeBlocked: (NSWindow) -> Bool = { _ in false }
    public var blocksNavigationSwipe: (NSWindow) -> Bool = { _ in false }
    public var abortSwiping: (NSWindow) -> Void = { _ in }
    public var ensureSwipeBlocker: (NSWindow, @escaping (NSWindow) -> Bool) -> Void = { _, _ in }
    public var setScrollWheelHandler: (NSWindow, AnyObject, @escaping (NSEvent) -> Bool) -> Void = { _, _, _ in }
    public var trackSwipe: (NSWindow, NSView, @escaping (NSEvent?) -> Void) -> Void = { _, _, _ in }
    public var acceptsFirstMouse: (NSWindow) -> Bool = { _ in true }
    public var removeAllHandlers: (NSWindow, AnyObject) -> Void = { _, _ in }
    public var removeObserver: (NSWindow, AnyObject) -> Void = { _, _ in }
    public var removeKeyHandler: (NSWindow, AnyObject, UInt16) -> Void = { _, _, _ in }
    public var setKeyHandler: (NSWindow, AnyObject, UInt16, HandlerPriority, NSEvent.ModifierFlags?, @escaping (NSEvent) -> KeyHandlerResult) -> Void = { _, _, _, _, _, _ in }
    public var setResponder: (NSWindow, AnyObject, HandlerPriority, @escaping () -> NSResponder?) -> Void = { _, _, _, _ in }
    public var applyResponderIfNeeded: (NSWindow) -> Void = { _ in }

    public init() {}
}

public extension LoomView {
    static var accessibilityTreeEnabled: () -> Bool = { true }
    static var readingOrder: ([Any], (items: [Any], frame: CGRect)?) -> [Any] = { items, header in (header?.items ?? []) + items }
    static var defaultBackgroundColor: () -> CGColor = { NSColor.clear.cgColor }
    static var defaultListBackgroundColor: () -> CGColor = { NSColor.clear.cgColor }
    static var windowBridge = LoomWindowBridge()
    static var isWindowLiveSwiping: (NSWindow) -> Bool { { windowBridge.inLiveSwiping($0) } }
}

public extension NSView {
    func _mouseInside() -> Bool {
        guard let window else { return false }
        let point = window.mouseLocationOutsideOfEventStream
        guard let hit = window.contentView?.hitTest(point) else { return false }
        let transparent = (hit as? LoomEventTransparentView)?.isEventLess == true
        return (transparent || hit === self || hit.isDescendant(of: self)) && NSPointInRect(convert(point, from: nil), bounds)
    }

    func onHorizontalSwipe(in window: NSWindow?, _ handler: @escaping (inout LoomSwipeTracker, Bool) -> Bool) {
        guard let window else { return }
        let bridge = LoomView.windowBridge
        bridge.ensureSwipeBlocker(window) { !$0.sheets.isEmpty || LoomMenuPresenter.isShown }
        bridge.setScrollWheelHandler(window, self) { [weak self, weak window] event in
            guard event.phase == .began, let self, let window, !bridge.inLiveSwiping(window),
                  !(self is LoomNavigationStage && bridge.navigationSwipeBlocked(window)),
                  var tracker = LoomSwipeTracker(event, inverted: System.isScrollInverted), self._mouseInside(),
                  handler(&tracker, true) else { return false }
            bridge.trackSwipe(window, self) { [weak self] event in
                guard let self else { return }
                if let event, event.type == .scrollWheel, event.phase == .changed, !self._mouseInside() { return }
                let flings = (self as? LoomNavigationStage)?.swipeBackUsesDistanceThreshold == false
                guard var next = tracker.advanced(by: event, inverted: System.isScrollInverted, width: self.bounds.width, flings: flings) else { return }
                _ = handler(&next, event != nil)
                tracker = next
            }
            return false
        }
    }
}
