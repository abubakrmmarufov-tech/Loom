import AppKit
import LoomCore

final class LoomPipeline {
    let textSystem: TextSystem
    let layoutEngine: LayoutEngine
    let renderer: Renderer

    static let shapingQueue = DispatchQueue(label: "loom.text.shape", qos: .userInitiated)
    private static var startedTextPreparation = false

    init(document: Document, theme: LoomTheme, root: CALayer, trust: LoomTrust, images: LoomImageSource?, hostedLayers: LoomHostedLayerFactory?,
         hostTextRegistry: LoomHostText?, fractionalFrames: Bool, scale: CGFloat?, pagers: Bool) {
        LoomPipeline.prepareText(for: document)
        textSystem = TextSystem(theme: theme, hostTextRegistry: hostTextRegistry)
        textSystem.hostTextTrust = trust
        textSystem.images = images
        layoutEngine = LayoutEngine(measurer: textSystem)
        renderer = Renderer(theme: theme, root: root)
        if fractionalFrames || document.meta["pixelSnap"] != nil {
            layoutEngine.fractionalFrames = true
            renderer.fractionalFrames = true
        }
        if let scale {
            renderer.scale = scale
            layoutEngine.scale = scale
        }
        textSystem.scale = renderer.scale
        renderer.textSystem = textSystem
        renderer.pagers = pagers
        renderer.trust = trust
        renderer.images = images
        renderer.hostedLayers = hostedLayers
        mediaDataObserver = NotificationCenter.default.addObserver(forName: LoomMediaData.didChange, object: nil, queue: nil) { [weak renderer] notification in
            guard let renderer, renderer.hostedLayers != nil, let id = notification.userInfo?[LoomMediaData.changedIDKey] as? String else { return }
            renderer.reloadHostedMedia(dataID: id)
        }
    }

    private var mediaDataObserver: NSObjectProtocol?

    deinit {
        if let mediaDataObserver { NotificationCenter.default.removeObserver(mediaDataObserver) }
    }

    static func prepareText(for document: Document) {
        guard !startedTextPreparation, document.nodes.contains(where: { $0.kind == .text }) else { return }
        startedTextPreparation = true
        let emphasized = document.nodes.contains { node in
            node.kind == .text && node.props.contains { $0.key == .fontWeight || $0.key == .font }
        }
        shapingQueue.async { TextSystem.prepareGlyphDrawing(emphasized: emphasized) }
    }

    static func prepareContentLayer(_ content: CALayer) {
        content.anchorPoint = .zero
        content.actions = ["bounds": NSNull(), "position": NSNull(), "sublayers": NSNull()]
    }

    var scale: CGFloat { renderer.scale }

    @discardableResult
    func setScale(_ scale: CGFloat, root: Element) -> Bool {
        guard renderer.scale != scale else { return false }
        renderer.scale = scale
        layoutEngine.scale = scale
        textSystem.scale = scale
        root.invalidateSubtreeLayout()
        renderer.rescale(root)
        return true
    }

    func recolor(_ theme: LoomTheme, root: Element) -> LoomRecolorResult {
        textSystem.theme = theme
        renderer.theme = theme
        var result = renderer.recolor()
        result.reshaped += adoptUndrawnText(root, identity: theme.identity)
        return result
    }

    private func adoptUndrawnText(_ root: Element, identity: Int) -> Int {
        var reshaped = 0
        root.forEachDescendant { e in
            guard let b = e.textLayout as? TextBox, b.themed, b.key.host == nil, b.paletteIdentity != identity, !textSystem.adopt(b) else { return }
            e.invalidateLayout()
            e.dirty.insert(.layout)
            reshaped += 1
        }
        return reshaped
    }

    func retheme(_ next: LoomTheme, runtime: LoomRuntime, keepsLayout: Bool, beforeRenderer: () -> Void = {}) {
        textSystem.theme = next
        textSystem.reset()
        beforeRenderer()
        let densityChanged = renderer.theme.imageScale != next.imageScale
        renderer.theme = next
        if densityChanged {
            renderer.rescale(runtime.root)
        } else {
            renderer.detach(runtime.root)
            if keepsLayout { LoomPipeline.touchSubtree(runtime.root) }
        }
        if !keepsLayout { runtime.invalidateAllLayout() }
        LoomPipeline.invalidateThemedText(runtime.root, identity: next.identity)
    }

    static func touchSubtree(_ e: Element) {
        e.forEachDescendant { $0.touched = true }
        e.touched = true
    }

    static func invalidateThemedText(_ root: Element, identity: Int) {
        root.forEachDescendant { e in
            guard let b = e.textLayout as? TextBox, b.themed, b.key.host == nil, b.paletteIdentity != identity else { return }
            e.invalidateLayout()
            e.dirty.insert(.layout)
        }
    }
}
