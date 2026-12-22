import AppKit
import LoomCore
@_exported import enum LoomCore.ScrollDirection
@_exported import struct LoomCore.ScrollPosition
@_exported import enum LoomCore.TableSavingSide
@_exported import struct LoomCore.TableScrollFocus
@_exported import class LoomCore.TableScrollListener
@_exported import enum LoomCore.TableScrollState

final class LoomMediaScrollContainer: NSView {
    final class Document: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? {
            let view = super.hitTest(point)
            return view === self ? nil : view
        }
        override func isAccessibilityElement() -> Bool { false }

        weak var overlay: NSView?
        var raised: LoomRaisedView?
        private var placingMedia = false
        private var restacking = false

        func addMedia(_ view: NSView) {
            placingMedia = true
            defer { placingMedia = false }
            if let raised, raised.superview === self {
                autoreleasepool { addSubview(view, positioned: .below, relativeTo: raised) }
            } else if let overlay, overlay.superview === self {
                autoreleasepool { addSubview(view, positioned: .below, relativeTo: overlay) }
            } else {
                autoreleasepool { addSubview(view) }
            }
        }

        func raisedLayer(owner: LoomView, scroll: Element) -> CALayer {
            if let raised, raised.superview === self {
                raised.scroll = scroll
                return raised.content
            }
            let v = raised ?? LoomRaisedView(frame: bounds, plane: .overMedia)
            v.owner = owner
            v.scroll = scroll
            v.fit(bounds)
            raised = v
            if let ceiling = raisedCeiling {
                addSubview(v, positioned: .below, relativeTo: ceiling)
            } else {
                addSubview(v)
            }
            return v.content
        }

        private var raisedCeiling: NSView? {
            subviews.first { ($0 as? LoomRaisedView)?.plane == .above || ($0 === overlay && overlay != nil) }
        }

        func follow(_ content: CALayer) {
            let followed = CGRect(origin: content.position, size: content.bounds.size)
            guard frame != followed else { return }
            frame = followed
            raised?.fit(bounds)
        }

        func pruneRaised(live: Bool) {
            guard let v = raised, !live, (v.content.sublayers ?? []).isEmpty else { return }
            v.removeFromSuperview()
            raised = nil
        }

        override func didAddSubview(_ subview: NSView) {
            super.didAddSubview(subview)
            guard !placingMedia, !restacking, overlay != nil || raised != nil, subview !== raised, !(subview is LoomRaisedView) else { return }
            restacking = true
            defer { restacking = false }
            for plane in [LoomScrollPlane.overlay, .raised] {
                let planes = subviews.map(self.plane)
                guard let index = planes.firstIndex(of: plane), let move = LoomScrollPlane.move(plane, in: planes) else { continue }
                switch move {
                case let .below(ceiling): addSubview(subviews[index], positioned: .below, relativeTo: subviews[ceiling])
                case .top: addSubview(subviews[index], positioned: .above, relativeTo: nil)
                }
            }
        }

        private func plane(of view: NSView) -> LoomScrollPlane {
            if view === raised { return .raised }
            if view === overlay { return .overlay }
            return (view as? LoomRaisedView)?.plane == .above ? .above : .media
        }
    }

    let document = Document()
    var followedOpacity: Float?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        document.wantsLayer = true
        document.clipsToBounds = false
        document.layer?.masksToBounds = false
        addSubview(document)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let view = super.hitTest(point)
        return view === self ? nil : view
    }
    override func isAccessibilityElement() -> Bool { false }

    var raisedBounds: CGRect {
        var area = document.bounds
        area.size.height = max(area.height, bounds.height)
        return area
    }

    private var visibleMask: CALayer?

    func place(frame: CGRect, content: CALayer) {
        if self.frame != frame { self.frame = frame }
        document.follow(content)
        document.raised?.fit(document.bounds)
    }

    func clip(toVisible visible: CGRect?) {
        guard let layer else { return }
        guard let visible, !visible.contains(layer.bounds) else {
            if layer.mask != nil { layer.mask = nil }
            visibleMask = nil
            return
        }
        let mask = visibleMask ?? CALayer()
        visibleMask = mask
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.backgroundColor = CGColor(gray: 0, alpha: 1)
        mask.frame = visible.isNull ? .zero : visible
        if layer.mask !== mask { layer.mask = mask }
        CATransaction.commit()
    }
}

extension LoomView {
    public func mountedMediaDocument(for scroll: Element) -> NSView? {
        guard let container = mediaContainers[ObjectIdentifier(scroll)], container.superview === self else { return nil }
        return container.document
    }

    func mediaContainer(for e: Element, placed: inout Set<ObjectIdentifier>) -> (view: LoomMediaScrollContainer, content: CALayer)? {
        guard e.kind == .media || hostedViewsFollowScroll else { return nil }
        var p = e.parent
        while let x = p {
            if x.kind == .scroll {
                guard let s = x.renderObject as? ScrollLayer, !s.horizontal, s.superlayer != nil else { return nil }
                let id = ObjectIdentifier(x)
                if placed.contains(id), let c = mediaContainers[id] {
                    guard (mediaFollowsScroll && e.kind == .media) || hostedViewsFollowScroll else { return nil }
                    return (c, s.content)
                }
                guard (mediaFollowsScroll && e.kind == .media) || hostedViewsFollowScroll else { return nil }
                let container = mediaContainer(scroll: x, layer: s)
                if !placed.contains(id) {
                    placed.insert(id)
                    container.place(frame: mediaContainerFrame(x), content: s.content)
                    applyContainerScale(container, scroll: x)
                    clipMediaContainer(container, scroll: s)
                }
                return (container, s.content)
            }
            p = x.parent
        }
        return nil
    }
}

extension LoomView {
    func clipMediaContainer(_ container: LoomMediaScrollContainer, scroll: CALayer) {
        guard let containerLayer = container.layer else { return }
        let space = containerLayer.superlayer == nil ? scroll : containerLayer
        var visible: CGRect?
        var ancestor = scroll.superlayer
        while let layer = ancestor, layer !== renderer.root.superlayer {
            if layer.masksToBounds {
                let rect = layer.convert(layer.bounds, to: space)
                visible = visible.map { $0.intersection(rect) } ?? rect
            }
            ancestor = layer.superlayer
        }
        container.clip(toVisible: visible)
    }

    func mediaContainer(scroll x: Element, layer s: ScrollLayer) -> LoomMediaScrollContainer {
        let id = ObjectIdentifier(x)
        let container: LoomMediaScrollContainer
        if let c = mediaContainers[id] {
            container = c
        } else {
            container = LoomMediaScrollContainer(frame: .zero)
            mediaContainers[id] = container
            addSubview(container)
            installMediaScrollOverlay(in: container)
        }
        if s.mirrorDocument !== container.document { s.mirrorDocument = container.document }
        return container
    }

    func scrollRaisedLayerHost(_ x: Element) -> CALayer? {
        guard x.kind == .scroll, let s = x.renderObject as? ScrollLayer, !s.horizontal, s.superlayer != nil else { return nil }
        guard mediaFollowsScroll || hostedViewsFollowScroll else { return nil }
        let container = mediaContainer(scroll: x, layer: s)
        container.place(frame: mediaContainerFrame(x), content: s.content)
        applyContainerScale(container, scroll: x)
        return container.document.raisedLayer(owner: self, scroll: x)
    }

    func syncScrollRaised(animation: Double) {
        renderer.syncScrollRaised(animation: animation)
        for container in mediaContainers.values {
            guard let raised = container.document.raised else { continue }
            let scroll = raised.scroll
            let live = scroll.map { s in renderer.scrollRaised.values.contains { $0.scroll === s } } ?? false
            if live, let scroll, let layer = scroll.renderObject as? ScrollLayer, layer.superlayer != nil {
                container.place(frame: mediaContainerFrame(scroll), content: layer.content)
                applyContainerScale(container, scroll: scroll)
            }
            container.document.pruneRaised(live: live)
        }
    }

    func installMediaScrollOverlay(in container: LoomMediaScrollContainer? = nil) {
        guard let overlay = mediaScrollOverlay, let container = container ?? mediaContainers.values.first else { return }
        container.document.overlay = overlay
        if overlay.superview !== container.document {
            container.document.addSubview(overlay)
        }
    }
}

private final class ScrollClipView: NSClipView {
    override var wantsUpdateLayer: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var backgroundColor: NSColor {
        get { .clear }
        set { super.backgroundColor = .clear }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func isAccessibilityElement() -> Bool { false }

    override func accessibilityParent() -> Any? {
        LoomView.accessibilityTreeEnabled() ? super.accessibilityParent() : nil
    }
}

open class ScrollView: NSScrollView {
    public var applyExternalScroll: ((NSEvent) -> Bool)? = nil
    public var onScroll: (() -> Void)?
    public var offset: CGPoint {
        get { contentView.bounds.origin }
        set {
            contentView.scroll(to: newValue)
            reflectScrolledClipView(contentView)
        }
    }
    public var clips = true {
        didSet {
            layer?.masksToBounds = clips
            contentView.layer?.masksToBounds = clips
        }
    }
    public var hitTestRedirect: ((NSView, NSPoint) -> NSView?)?

    override public static var isCompatibleWithResponsiveScrolling: Bool { true }
    open override var mouseDownCanMoveWindow: Bool { false }
    open override func isAccessibilityElement() -> Bool { false }
    open override func accessibilityParent() -> Any? {
        LoomView.accessibilityTreeEnabled() ? super.accessibilityParent() : nil
    }

    override public init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let clipView = ScrollClipView(frame: contentView.frame)
        contentView = clipView
        automaticallyAdjustsContentInsets = false
        if responds(to: NSSelectorFromString("setAllowedPocketEdges:")) {
            setValue(0, forKey: "allowedPocketEdges")
        }
        drawsBackground = false
        layerContentsRedrawPolicy = .never
        autoresizingMask = []
        wantsLayer = true
        layer?.backgroundColor = LoomView.defaultBackgroundColor()
        scrollerStyle = .overlay
    }

    open override var wantsUpdateLayer: Bool { true }
    open override func updateLayer() {}

    open override func hitTest(_ point: NSPoint) -> NSView? {
        guard let target = super.hitTest(point) else { return nil }
        return hitTestRedirect?(target, point) ?? target
    }

    open override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        onScroll?()
    }

    open override func scrollWheel(with event: NSEvent) {
        if let window, applyExternalScroll?(event) == true || LoomView.isWindowLiveSwiping(window) { return }
        super.scrollWheel(with: event)
    }

    open override var scrollerStyle: NSScroller.Style {
        set { super.scrollerStyle = .overlay }
        get { .overlay }
    }

    required public convenience init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        assert(Thread.isMainThread)
    }
}
