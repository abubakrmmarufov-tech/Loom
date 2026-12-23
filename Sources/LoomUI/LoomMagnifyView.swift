import AppKit

public final class LoomMagnifyView: NSView {
    public private(set) var magnify: CGFloat = 1
    public var maxMagnify: CGFloat = 8
    public var minMagnify: CGFloat = 1
    public private(set) var contentView: NSView
    public var onLayout: (() -> Void)?
    public var onRelease: ((NSEvent) -> Void)?
    public var onMagnify: ((CGFloat) -> Void)?
    public var onSmartSize: ((NSSize) -> Void)?

    private var moveStart: NSPoint = .zero
    private var moveContentStart: NSPoint = .zero
    private var pendingMagnify: DispatchWorkItem?
    private var pendingSmart: DispatchWorkItem?
    private var lastMagnify: CGFloat = 1
    private var lastSmart: NSSize?
    private var layoutSize: NSSize?

    public var contentSize: NSSize {
        didSet {
            if LoomMagnifyViewPlan.shouldRefocus(previous: oldValue, next: contentSize) {
                contentView.frame = focus(magnifiedSize)
            }
        }
    }

    public init(_ contentView: NSView, contentSize: NSSize) {
        self.contentView = contentView
        self.contentSize = contentSize
        contentView.setFrameSize(contentSize)
        contentView.wantsLayer = true
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = .clear
        contentView.layer?.backgroundColor = .clear
        addSubview(contentView)
        lastSmart = contentSize
    }

    required init?(coder: NSCoder) { fatalError() }

    public var contentFrame: NSRect {
        LoomMagnifyViewPlan.contentFrame(frame: contentView.frame, magnify: magnify)
    }

    public var mouseInContent: Bool {
        guard let window = window else { return false }
        return contentView.frame.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    private var scale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    private var magnifiedSize: NSSize {
        LoomMagnifyViewPlan.magnifiedSize(contentSize: contentSize, magnify: magnify, scale: scale)
    }

    private func focus(_ size: NSSize) -> NSRect {
        LoomMagnifyViewPlan.focusedRect(container: frame.size, content: size)
    }

    private func centered(_ size: NSSize) -> NSPoint {
        LoomMagnifyViewPlan.centeredOrigin(container: frame.size, content: size)
    }

    public func swapView(_ newView: NSView) {
        contentView.removeFromSuperview()
        newView.removeFromSuperview()
        contentView = newView
        addSubview(newView)
        resetMagnify()
    }

    public func resetMagnify() {
        magnify = 1
        lastMagnify = 1
        lastSmart = contentSize
        contentView.setFrameSize(magnifiedSize)
        contentView.setFrameOrigin(centered(contentView.frame.size))
    }

    public func zoomIn() {
        add(magnify: 0.5, for: NSPoint(x: frame.width / 2, y: frame.height / 2), animated: true)
        reportMagnify(after: 0.2)
    }

    public func zoomOut() {
        add(magnify: -0.5, for: NSPoint(x: frame.width / 2, y: frame.height / 2), animated: true)
        reportMagnify(after: 0.2)
    }

    public override func layout() {
        super.layout()
        updateLayout(size: frame.size, animated: false)
        onLayout?()
    }

    public func updateLayout(size: NSSize, animated: Bool) {
        guard layoutSize != size else { return }
        layoutSize = size
        let target = NSRect(origin: centered(contentView.frame.size), size: contentView.frame.size)
        if animated { contentView.animator().frame = target } else { contentView.frame = target }
    }

    public override func magnify(with event: NSEvent) {
        add(magnify: event.magnification, for: convert(event.locationInWindow, from: nil))
        if event.phase == .ended {
            reportSmart(magnifiedSize, after: 0.3)
            reportMagnify(after: 0.2)
        } else if event.phase == .began {
            pendingSmart?.cancel()
            pendingSmart = nil
        }
    }

    public override func smartMagnify(with event: NSEvent) {
        addSmart(for: convert(event.locationInWindow, from: nil))
        reportSmart(magnifiedSize, after: 0.2)
        reportMagnify(after: 0.2)
    }

    public func addSmart(for location: NSPoint) {
        let factor = LoomMagnifyViewPlan.smartMagnifyDelta(container: frame.size, magnified: magnifiedSize, currentMagnify: magnify)
        add(magnify: factor, for: location, animated: true)
    }

    public func add(magnify delta: CGFloat, for location: NSPoint, animated: Bool = false) {
        let nextMagnify = LoomMagnifyViewPlan.clampedMagnify(current: magnify, delta: delta, minMagnify: minMagnify, maxMagnify: maxMagnify)
        guard nextMagnify != magnify else { return }
        layoutSize = frame.size
        magnify = nextMagnify
        let point = origin(for: location, from: contentView.frame)
        let size = magnifiedSize
        let target = NSRect(x: point.x, y: point.y, width: size.width, height: size.height)
        if animated { contentView.animator().frame = target } else { contentView.frame = target }
    }

    private func origin(for location: NSPoint, from past: NSRect) -> NSPoint {
        LoomMagnifyViewPlan.zoomedOrigin(location: location, past: past, container: frame.size, nextSize: magnifiedSize, scale: scale)
    }

    private func clamp(_ point: NSPoint, x: Bool = true, y: Bool = true) -> NSPoint {
        LoomMagnifyViewPlan.clampedOrigin(point, container: frame.size, content: magnifiedSize, scale: scale, clampX: x, clampY: y)
    }

    public override func mouseDown(with event: NSEvent) {
        moveStart = convert(event.locationInWindow, from: nil)
        moveContentStart = contentView.frame.origin
    }

    public override func mouseUp(with event: NSEvent) {
        moveStart = .zero
        moveContentStart = .zero
        if let onRelease { onRelease(event) } else { super.mouseUp(with: event) }
    }

    public override func mouseDragged(with event: NSEvent) {
        super.mouseDragged(with: event)
        let size = magnifiedSize
        if moveStart.x == 0 || moveStart.y == 0 || (frame.width > size.width && frame.height > size.height) { return }
        let current = convert(event.locationInWindow, from: nil)
        let moved = clamp(NSPoint(x: moveContentStart.x + current.x - moveStart.x, y: moveContentStart.y + current.y - moveStart.y))
        var point = contentView.frame.origin
        if size.width > frame.width { point.x = moved.x }
        if size.height > frame.height { point.y = moved.y }
        contentView.setFrameOrigin(point)
    }

    private func zoom(with event: NSEvent) {
        guard event.momentumPhase.isEmpty else { return }
        let target = LoomMagnifyViewPlan.snappedWheelMagnify(
            current: magnify,
            deltaY: event.scrollingDeltaY,
            inverted: event.isDirectionInvertedFromDevice,
            precise: event.hasPreciseScrollingDeltas
        )
        add(magnify: target - magnify, for: convert(event.locationInWindow, from: nil))
        reportMagnify(after: 0.2)
    }

    public override func scrollWheel(with event: NSEvent) {
        if event.type == .scrollWheel, event.modifierFlags.contains(.command) { return zoom(with: event) }
        if magnify == minMagnify { super.scrollWheel(with: event) }
        if event.type == .smartMagnify || event.type == .magnify { return }
        let start = contentView.frame.origin
        let size = magnifiedSize
        let moved = clamp(NSPoint(x: start.x + event.scrollingDeltaX, y: start.y - event.scrollingDeltaY))
        var point = start
        if event.scrollingDeltaX != 0 && size.width > frame.width { point.x = moved.x }
        if event.scrollingDeltaY != 0 && size.height > frame.height { point.y = moved.y }
        if point == start { return }
        contentView.setFrameOrigin(point)
    }

    private func reportMagnify(after delay: Double) {
        pendingMagnify?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingMagnify = nil
            guard self.magnify != self.lastMagnify else { return }
            self.lastMagnify = self.magnify
            self.onMagnify?(self.magnify)
        }
        pendingMagnify = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func reportSmart(_ size: NSSize, after delay: Double) {
        pendingSmart?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingSmart = nil
            guard size != self.lastSmart else { return }
            self.lastSmart = size
            self.onSmartSize?(size)
        }
        pendingSmart = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            pendingMagnify?.cancel()
            pendingMagnify = nil
            pendingSmart?.cancel()
            pendingSmart = nil
        }
    }
}
