import AppKit
import LoomCore

public final class LoomChildDocument {
    public let document: Document
    public var trust: LoomTrust
    public var context: LoomUIContext?
    public var images: LoomImageSource?
    public var media: LoomNativeControlFactory?
    public var layers: LoomHostedLayerFactory?
    public var initialState: [String: Value]
    public var configure: ((LoomView) -> Void)?
    public var followsAncestorOpacity = false
    public var followsAncestorMotion = false
    public var followsAncestorTransforms = false
    public var drawsOutsideFrame = false
    public var hitPolicy: LoomNativeHitPolicy = .view

    public init(document: Document, trust: LoomTrust = .user, context: LoomUIContext? = nil, images: LoomImageSource? = nil,
                media: LoomNativeControlFactory? = nil, layers: LoomHostedLayerFactory? = nil, initialState: [String: Value] = [:],
                configure: ((LoomView) -> Void)? = nil) {
        self.document = document
        self.trust = trust
        self.context = context
        self.images = images
        self.media = media
        self.layers = layers
        self.initialState = initialState
        self.configure = configure
    }

    func makeView(parentTrust: LoomTrust, theme: LoomTheme, state: Value) -> LoomView {
        let trust = min(self.trust, parentTrust)
        var initial = initialState
        if case let .record(fields) = state {
            for (name, value) in fields { initial[name] = value }
        }
        let view: LoomView
        if var context {
            context.theme = theme
            view = LoomView(document: document, context: context, initialState: initial, images: images, media: media, layers: layers, trust: trust)
        } else {
            view = LoomView(document: document, theme: theme, initialState: initial, images: images, media: media, layers: layers, trust: trust)
        }
        configure?(view)
        return view
    }
}

struct LoomPendingChildView {
    weak var element: Element?
    let control: LoomChildDocumentControl
}

final class LoomChildDocumentControl: LoomNativeControl {
    let child: LoomView
    let view = NSView()
    let followsAncestorOpacity: Bool
    let followsAncestorMotion: Bool
    let followsAncestorTransforms: Bool
    let drawsOutsideFrame: Bool
    let hitPolicy: LoomNativeHitPolicy
    private var state: Value
    private var themeIdentity: Int?

    init(child: LoomView, state: Value, spec: LoomChildDocument) {
        self.child = child
        self.state = state
        followsAncestorOpacity = spec.followsAncestorOpacity
        followsAncestorMotion = spec.followsAncestorMotion
        followsAncestorTransforms = spec.followsAncestorTransforms
        drawsOutsideFrame = spec.drawsOutsideFrame
        hitPolicy = spec.hitPolicy
        child.frame = view.bounds
        child.autoresizingMask = [.width, .height]
        view.addSubview(child)
        if drawsOutsideFrame, #available(macOS 14.0, *) {
            view.clipsToBounds = false
            child.clipsToBounds = false
        }
    }

    func update(_ element: Element, theme: LoomTheme, animated: Bool) {
        if themeIdentity != theme.identity {
            if themeIdentity != nil { child.theme = theme }
            themeIdentity = theme.identity
        }
        write(element.style.embedState)
    }

    func write(_ next: Value) {
        guard next != state else { return }
        let previous = state
        state = next
        guard case let .record(fields) = next else { return }
        let old: LoomRecord? = { if case let .record(r) = previous { return r } else { return nil } }()
        var changed = false
        for (name, value) in fields where old?[name] != value {
            child.runtime.set(name, value)
            changed = true
        }
        if changed { child.updateNow() }
    }
}

extension LoomView {
    public func childView(id: String) -> LoomView? {
        guard let e = element(id: id) else { return nil }
        return (natives[ObjectIdentifier(e)] as? LoomChildDocumentControl)?.child
    }

    func childDocumentsChanged(from old: [String: LoomChildDocument]) {
        if !childDocuments.isEmpty { renderer.nativeKinds.insert(.media) } else if media == nil { renderer.nativeKinds.remove(.media) }
        textSystem.measureChildDocument = childDocuments.isEmpty ? nil : { [weak self] element, maxWidth in self?.measureChildDocument(element, maxWidth: maxWidth) }
        let replaced = old.keys.filter { name in childDocuments[name].map { $0 !== old[name] } == true }
        let names = Set(old.keys).symmetricDifference(childDocuments.keys).union(replaced)
        var affected = false
        runtime.root.forEachDescendant { e in
            guard e.kind == .media, names.contains(e.style.image) else { return }
            pendingChildViews[ObjectIdentifier(e)] = nil
            if replaced.contains(e.style.image), let control = releaseNativeControl(for: e) {
                control.view.removeFromSuperview()
                releasedNatives.remove(e)
            }
            e.invalidateLayout()
            affected = true
        }
        guard affected, committed else { return }
        renderer.detach(runtime.root)
        update(force: true)
    }

    func makeChildDocumentControl(_ e: Element) -> LoomNativeControl? {
        guard let spec = childDocuments[e.style.image] else { return nil }
        if let pending = pendingChildViews.removeValue(forKey: ObjectIdentifier(e)), pending.element === e { return pending.control }
        return LoomChildDocumentControl(child: spec.makeView(parentTrust: trust, theme: theme, state: e.style.embedState), state: e.style.embedState, spec: spec)
    }

    func overflowingChildHit(_ point: NSPoint) -> NSView? {
        guard !childDocuments.isEmpty else { return nil }
        for control in natives.values {
            guard let control = control as? LoomChildDocumentControl, control.drawsOutsideFrame, control.hitPolicy != .none else { continue }
            let child = control.child
            guard let host = child.superview, !child.isHiddenOrHasHiddenAncestor else { continue }
            let inHost = host.convert(point, from: superview)
            guard !child.frame.contains(inHost) else { continue }
            let local = child.convert(inHost, from: host)
            for sub in child.subviews.reversed() where !sub.isHidden {
                if let hit = sub.hitTest(local) { return hit }
            }
            if control.hitPolicy == .view, child.interactiveElement(at: local) != nil { return child }
        }
        return nil
    }

    func measureChildDocument(_ e: Element, maxWidth: CGFloat) -> CGSize? {
        guard let spec = childDocuments[e.style.image] else { return nil }
        let id = ObjectIdentifier(e)
        let control: LoomChildDocumentControl
        if let hosted = natives[id] as? LoomChildDocumentControl {
            control = hosted
        } else if let pending = pendingChildViews[id], pending.element === e {
            control = pending.control
        } else {
            pendingChildViews = pendingChildViews.filter { $0.value.element != nil }
            control = LoomChildDocumentControl(child: spec.makeView(parentTrust: trust, theme: theme, state: e.style.embedState), state: e.style.embedState, spec: spec)
            pendingChildViews[id] = LoomPendingChildView(element: e, control: control)
        }
        control.write(e.style.embedState)
        let child = control.child
        let width = maxWidth.isFinite ? maxWidth : 10_000
        return child.layoutEngine.size(child.runtime.root, CGSize(width: width, height: .infinity))
    }
}
