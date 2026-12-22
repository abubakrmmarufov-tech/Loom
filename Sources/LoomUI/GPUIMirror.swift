#if (DEBUG || LOOM_BENCH) && os(macOS)
import AppKit
import AVFoundation

struct GPUIMirrorFrame {
    let data: Data
    let natives: [CGRect]
    let animates: Bool
    var isUnchanged = false
}

final class GPUIMirror {
    struct Statistics: Equatable {
        var visited = 0
        var drawn = 0
        var skipped = 0
        var unsupported = 0
        var walkSeconds = 0.0
        var uploadSeconds = 0.0
    }

    static var makeHook: () -> GPUIMirrorHook? = {
        (NSClassFromString("LoomGPUIMirrorShapes") as? NSObject.Type)?.init() as? GPUIMirrorHook
    }
    static var nativeClasses: [AnyClass] = [
        CAMetalLayer.self, AVPlayerLayer.self, AVSampleBufferDisplayLayer.self, AVCaptureVideoPreviewLayer.self, CAEmitterLayer.self, NSText.self,
    ] + ["CAOpenGLLayer", "CALayerHost", "WKWebView", "NSTextInsertionIndicator"].compactMap { NSClassFromString($0) }
    static var materialClasses: [AnyClass] = [NSVisualEffectView.self, LoomGlassLayer.self]
        + ["NSGlassEffectView"].compactMap { NSClassFromString($0) }

    private static let backdropClass: AnyClass? = NSClassFromString("CABackdropLayer")

    let resources = GPUIMirrorResources()
    var hook: GPUIMirrorHook?
    private(set) var time = 0.0
    private(set) var scale: CGFloat = 1
    private(set) var statistics = Statistics()
    private(set) var items: [GPUIItem] = []
    private var lastItems: [GPUIItem] = []
    private var encodesInPlace = false
    private var natives: [CGRect] = []
    private var animates = false
    private var sequence: UInt64 = 0
    private(set) var delay = 0.0
    private var onlyChild: [ObjectIdentifier: CALayer?] = [:]
    private var kinds: [ObjectIdentifier: GPUIMirrorKind] = [:]
    private var glassContainers: [ObjectIdentifier: Bool] = [:]
    private var colors: [ObjectIdentifier: (CGColor, UInt32)] = [:]
    private let encoder = GPUIDisplayEncoder()

    init() { hook = Self.makeHook() }

    func reset() {
        resources.reset()
        encodeAgain()
    }

    func encodeAgain() { encodesInPlace = false }

    func frame(root: CALayer, size: CGSize, scale: CGFloat, time: Double) -> GPUIMirrorFrame {
        let result = frame(root: root, size: size, scale: scale, time: time, sink: encoder)
        return GPUIMirrorFrame(data: encoder.take(), natives: result.natives, animates: result.animates, isUnchanged: !encoder.changes)
    }

    func frame(root: CALayer, size: CGSize, scale: CGFloat, time: Double, sink: GPUIDisplaySink) -> (natives: [CGRect], animates: Bool) {
        let started = CACurrentMediaTime()
        self.time = time
        self.scale = max(1, scale)
        sequence += 1
        statistics = Statistics()
        swap(&items, &lastItems)
        items.removeAll(keepingCapacity: true)
        natives.removeAll(keepingCapacity: true)
        animates = false
        delay = 0
        onlyChild.removeAll(keepingCapacity: true)
        if colors.count > 4096 { colors.removeAll(keepingCapacity: true) }
        resources.beginFrame()
        walkRoot(root, size: size)
        let walked = CACurrentMediaTime()
        sink.begin(sequence: sequence, time: time)
        resources.register(in: sink)
        draw(in: sink)
        resources.release(in: sink)
        sink.end()
        statistics.walkSeconds = walked - started
        statistics.uploadSeconds = CACurrentMediaTime() - walked
        return (natives, animates || resources.hasPendingWork)
    }

    private func draw(in sink: GPUIDisplaySink) {
        let encodes = sink === encoder
        defer { encodesInPlace = encodes }
        guard encodes, encodesInPlace else {
            for item in items { sink.draw(item) }
            return
        }
        let shared = min(items.count, lastItems.count)
        var head = 0
        while head < shared, items[head] == lastItems[head] { head += 1 }
        var tail = 0
        while tail < shared - head, items[items.count - 1 - tail] == lastItems[lastItems.count - 1 - tail] { tail += 1 }
        encoder.keep(0 ..< head)
        for index in head ..< items.count - tail {
            if items.count == lastItems.count, items[index] == lastItems[index] {
                encoder.keep(index ..< index + 1)
            } else {
                encoder.draw(items[index])
            }
        }
        encoder.keep(lastItems.count - tail ..< lastItems.count)
    }

    private func walkRoot(_ root: CALayer, size: CGSize) {
        let shown = displayed(root)
        let bounds = shown.bounds
        let flipped = root.contentsAreFlipped()
        let local = flipped
            ? CGAffineTransform(translationX: -bounds.origin.x, y: -bounds.origin.y)
            : CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -bounds.origin.x, ty: bounds.origin.y + bounds.size.height)
        let space = GPUIMirrorSpace(local: local, clip: CGRect(origin: .zero, size: size), flipped: flipped)
        let node = GPUIMirrorNode(layer: root, shown: shown, kind: kind(of: root), space: space, bounds: bounds)
        let first = natives.count
        paint(node, sublayers: root.sublayers ?? [])
        guard natives.count > first else { return }
        let inverse = local.inverted()
        natives = natives.map { $0.applying(inverse) }
    }

    func kind(of layer: CALayer) -> GPUIMirrorKind {
        classify(layer).kind
    }

    private func classify(_ layer: CALayer) -> (kind: GPUIMirrorKind, isGlassContainer: Bool) {
        let known = classified(type(of: layer))
        guard known == .plain else { return (known, false) }
        if layer is LoomGlassHostLayer {
            return ((layer.superlayer as? LoomLayer)?.surface?.hostedGlass?.layer === layer ? .material : .plain, false)
        }
        var isContainer = false
        if let delegate = layer.delegate {
            let delegateType = type(of: delegate)
            let owner = classified(delegateType)
            if owner != .plain { return (owner, false) }
            if let glassContainer = Self.glassContainer {
                let key = ObjectIdentifier(delegateType)
                if let cached = glassContainers[key] {
                    isContainer = cached
                } else {
                    isContainer = (delegate as? NSView)?.isKind(of: glassContainer) == true
                    glassContainers[key] = isContainer
                }
            }
        }
        let filtered = (layer as? LoomMotionLayer)?.modelHasBackgroundFilters ?? (layer.backgroundFilters?.isEmpty == false)
        return (filtered ? .material : .plain, isContainer)
    }

    private func classified(_ type: AnyClass) -> GPUIMirrorKind {
        let key = ObjectIdentifier(type)
        if let kind = kinds[key] { return kind }
        let kind: GPUIMirrorKind
        if let backdrop = Self.backdropClass, type.isSubclass(of: backdrop) { kind = .backdrop }
        else if Self.nativeClasses.contains(where: { type.isSubclass(of: $0) }) { kind = .native }
        else if Self.materialClasses.contains(where: { type.isSubclass(of: $0) }) { kind = .material }
        else if type.isSubclass(of: CAShapeLayer.self) { kind = .shape }
        else if type.isSubclass(of: CAGradientLayer.self) { kind = .gradient }
        else if type.isSubclass(of: CAReplicatorLayer.self) { kind = .replicator }
        else if type.isSubclass(of: CAEmitterLayer.self) { kind = .emitter }
        else if type.isSubclass(of: CATransformLayer.self) { kind = .transform }
        else { kind = .plain }
        kinds[key] = kind
        return kind
    }

    func displayed(_ layer: CALayer) -> CALayer {
        guard moves(layer) else { return layer }
        return presented(layer)
    }

    func moves(_ layer: CALayer) -> Bool {
        let own = layer as? LoomMotionLayer
        if let own, own.motionReach != .unknown {
            if own.motionReach == .still { return false }
            if own.animation(forKey: own.motionKey) != nil {
                animates = true
                return true
            }
        }
        guard let keys = layer.animationKeys(), let first = keys.first else {
            own?.motionReach = .still
            return false
        }
        animates = true
        if let own {
            own.motionReach = LoomMotionReach(own, keys: keys)
            own.motionKey = first
        }
        return true
    }

    private func presented(_ layer: CALayer) -> CALayer {
        if delay != 0 || layer is CAShapeLayer, let delayed = hook?.shown(layer, delay: delay, in: self) { return delayed }
        return layer.presentation() ?? layer
    }

    func color(_ color: CGColor?) -> UInt32 {
        guard let color else { return 0 }
        let key = ObjectIdentifier(color)
        if let known = colors[key] { return known.1 }
        let packed = GPUIColor.packed(color)
        colors[key] = (color, packed)
        return packed
    }

    func emit(_ item: GPUIItem) { items.append(item) }

    func recolor(from index: Int, _ convert: (UInt32) -> UInt32) {
        for position in items.indices.dropFirst(index) {
            switch items[position] {
            case var .quad(quad):
                quad.fill = convert(quad.fill)
                quad.border = convert(quad.border)
                quad.shadow.color = convert(quad.shadow.color)
                items[position] = .quad(quad)
            case var .gradient(gradient):
                for stop in gradient.stops.indices { gradient.stops[stop].color = convert(gradient.stops[stop].color) }
                items[position] = .gradient(gradient)
            case var .path(path):
                path.color = convert(path.color)
                items[position] = .path(path)
            default:
                break
            }
        }
    }

    func withLocalSpace(_ node: GPUIMirrorNode, _ draw: (GPUIMirrorNode) -> Void) {
        let transform = node.space.local
        guard abs(transform.a * transform.d - transform.b * transform.c) > 1e-9 else { return }
        var inner = node
        inner.space.local = .identity
        inner.space.flipped = true
        inner.space.projection = nil
        inner.space.surface = transform.concatenating(node.space.surface)
        inner.space.clip = node.space.clip.applying(transform.inverted())
        scoped(.pushTransform(transform), .popTransform) { draw(inner) }
    }

    func scoped(_ push: GPUIItem, _ pop: GPUIItem, _ draw: () -> Void) {
        let mark = items.count
        items.append(push)
        draw()
        if items.count == mark + 1 { items.removeLast() } else { items.append(pop) }
    }

    func children(of node: GPUIMirrorNode, transform: CATransform3D = CATransform3DIdentity, opacity: Float = 1, delay: Double = 0, sublayers: [CALayer]? = nil) {
        guard let sublayers = sublayers ?? node.layer.sublayers, !sublayers.isEmpty, opacity > 0 else { return }
        let saved = self.delay
        self.delay += delay
        defer { self.delay = saved }
        var space = node.space
        if !CATransform3DIsIdentity(transform) {
            let anchor = node.shown.anchorPoint
            let x = node.bounds.origin.x + anchor.x * node.bounds.size.width, y = node.bounds.origin.y + anchor.y * node.bounds.size.height
            let around = CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-x, -y, 0), transform), CATransform3DMakeTranslation(x, y, 0))
            space.local = GPUIMirrorSpace.flattened(around, around: CGPoint(x: node.bounds.midX, y: node.bounds.midY)).concatenating(space.local)
        }
        let sublayerTransform = node.still?.modelHasSublayerTransform == false ? CATransform3DIdentity : node.shown.sublayerTransform
        let sublayerTransformIsIdentity = CATransform3DIsIdentity(sublayerTransform)
        grouped(opacity) {
            var ordered = sublayers
            if !onlyChild.isEmpty, let child = onlyChild[ObjectIdentifier(node.layer)] {
                ordered = sublayers.filter { $0 === child }
            } else if sublayers.count > 1 {
                ordered = Self.ordered(sublayers)
            }
            for sublayer in ordered {
                visit(sublayer, parent: node.shown, space: space, sublayerTransform: sublayerTransform, sublayerTransformIsIdentity: sublayerTransformIsIdentity)
            }
        }
    }

    static func ordered(_ sublayers: [CALayer]) -> [CALayer] {
        var moved: [(depth: CGFloat, offset: Int)] = []
        for (offset, layer) in sublayers.enumerated() {
            let depth = (layer as? LoomMotionLayer)?.modelZPosition ?? layer.zPosition
            if depth != 0 { moved.append((depth, offset)) }
        }
        guard !moved.isEmpty else { return sublayers }
        moved.sort { ($0.depth, $0.offset) < ($1.depth, $1.offset) }
        var result: [CALayer] = []
        result.reserveCapacity(sublayers.count)
        for entry in moved where entry.depth < 0 { result.append(sublayers[entry.offset]) }
        let offsets = moved.map(\.offset).sorted()
        var next = 0
        for (offset, layer) in sublayers.enumerated() {
            if next < offsets.count, offsets[next] == offset { next += 1 } else { result.append(layer) }
        }
        for entry in moved where entry.depth > 0 { result.append(sublayers[entry.offset]) }
        return result
    }

    private func grouped(_ opacity: Float, _ draw: () -> Void) {
        guard opacity < 1 else { return draw() }
        let mark = items.count
        items.append(.pushOpacity(opacity))
        draw()
        if items.count == mark + 1 {
            items.removeLast()
        } else if items.count == mark + 2, let faded = Self.faded(items[mark + 1], opacity) {
            items.removeLast()
            items[mark] = faded
        } else if let resource = Self.sliced(items[(mark + 1)...]) {
            items.remove(at: mark)
            for index in mark ..< items.count {
                if case var .image(image) = items[index], image.resource == resource {
                    image.opacity *= opacity
                    items[index] = .image(image)
                }
            }
        } else {
            items.append(.popOpacity)
        }
    }

    private static func sliced(_ items: ArraySlice<GPUIItem>) -> GPUIResource? {
        guard items.count <= 9, case let .image(first)? = items.first, first.source.width < 1 || first.source.height < 1 else { return nil }
        for (index, item) in items.enumerated() {
            guard case let .image(image) = item, image.resource == first.resource else { return nil }
            for case let .image(other) in items.dropFirst(index + 1) where image.rect.insetBy(dx: 0.01, dy: 0.01).intersects(other.rect) { return nil }
        }
        return first.resource
    }

    static func faded(_ item: GPUIItem, _ opacity: Float) -> GPUIItem? {
        switch item {
        case var .quad(quad):
            let parts = [quad.fill, quad.borderWidth > 0 ? quad.border : 0, quad.shadow.color].filter { $0 & 0xFF != 0 }
            guard parts.count < 2 else { return nil }
            quad.fill = GPUIColor.faded(quad.fill, opacity)
            quad.border = GPUIColor.faded(quad.border, opacity)
            quad.shadow.color = GPUIColor.faded(quad.shadow.color, opacity)
            return .quad(quad)
        case var .image(image):
            image.opacity *= opacity
            return .image(image)
        case var .text(run):
            guard !run.layered else { return nil }
            run.opacity *= opacity
            return .text(run)
        case var .path(path):
            path.color = GPUIColor.faded(path.color, opacity)
            return .path(path)
        case var .gradient(gradient):
            for index in gradient.stops.indices { gradient.stops[index].color = GPUIColor.faded(gradient.stops[index].color, opacity) }
            return .gradient(gradient)
        default:
            return nil
        }
    }

    func visit(_ layer: CALayer, parent: CALayer, space: GPUIMirrorSpace,
               sublayerTransform: CATransform3D? = nil, sublayerTransformIsIdentity: Bool? = nil) {
        guard !layer.isHidden else { return }
        statistics.visited += 1
        let shown: CALayer
        let known = layer as? LoomLayer
        var still: LoomLayer?
        if moves(layer) {
            if delay == 0, sublayerTransformIsIdentity == true, let own = layer as? LoomMotionLayer, staysOutside(own, of: parent, in: space) {
                statistics.skipped += 1
                return
            }
            shown = presented(layer)
        } else {
            shown = layer
            still = known
        }
        let baseOpacity = still?.modelOpacity ?? shown.opacity
        guard baseOpacity > 0.001 else { return }
        let classifiedLayer = classify(layer)
        let kind = classifiedLayer.kind
        guard kind != .backdrop else { return }
        let bounds = shown.bounds
        let placed = space.child(shown, of: parent, bounds: bounds, anchor: still?.modelAnchorPoint, isTransform: kind == .transform,
                                 sublayerTransform: sublayerTransform, sublayerTransformIsIdentity: sublayerTransformIsIdentity)
        guard !placed.facesAway else { return }
        var node = GPUIMirrorNode(layer: layer, shown: shown, kind: kind, space: placed.space, bounds: bounds, still: still)
        let rect = node.rect
        guard rect.origin.x.isFinite, rect.origin.y.isFinite, rect.size.width.isFinite, rect.size.height.isFinite else { return }
        let visible = rect.intersects(space.clip)
        let masks = still?.modelMasksToBounds ?? shown.masksToBounds
        let shadowOpacity = still?.modelShadowOpacity ?? shown.shadowOpacity
        let sublayers: [CALayer]?
        if !visible {
            if masks || node.kind == .native {
                statistics.skipped += 1
                return
            }
            if shadowOpacity <= 0 && !node.kind.isSpecial && !contentsOverflow(node) {
                if kind == .plain, let group = layer as? LoomMotionLayer, groupStaysOutside(group, shown: shown, in: placed.space) {
                    statistics.skipped += 1
                    return
                }
                let children = layer.sublayers
                if children?.isEmpty ?? true {
                    statistics.skipped += 1
                    return
                }
                sublayers = children
            } else {
                sublayers = layer.sublayers
            }
        } else {
            sublayers = node.kind == .native ? nil : layer.sublayers
        }
        let opacity = baseOpacity * blendOpacity(layer)
        guard opacity > 0.001 else { return }
        if node.kind == .transform {
            grouped(opacity) { children(of: node, sublayers: sublayers) }
            return
        }
        let hasShadow = shadowOpacity > 0
        guard needsPush(node, hasShadow: hasShadow) else {
            masked(node, opacity: opacity, sublayers: sublayers, masks: masks, shadowOpacity: shadowOpacity, isGlassContainer: classifiedLayer.isGlassContainer)
            return
        }
        guard let pushed = node.space.pushed() else { return }
        node.space = pushed.space
        scoped(.pushTransform(pushed.transform), .popTransform) {
            masked(node, opacity: opacity, sublayers: sublayers, masks: masks, shadowOpacity: shadowOpacity, isGlassContainer: classifiedLayer.isGlassContainer)
        }
    }

    func staysOutside(_ layer: LoomMotionLayer, of parent: CALayer, in space: GPUIMirrorSpace) -> Bool {
        guard case let .bounded(scale, positions) = layer.motionReach, space.projection == nil, layer.shadowOpacity <= 0,
              !layer.isGeometryFlipped, kind(of: layer) == .plain else { return false }
        let masks = layer.masksToBounds
        guard masks || layer.sublayers?.isEmpty ?? true else { return false }
        let bounds = layer.bounds
        var extent = bounds
        if !masks, let contents = Self.overflow(of: layer, shown: layer, bounds: bounds) { extent = extent.union(contents) }
        guard CATransform3DIsIdentity(layer.transform) else {
            guard scale == nil, positions == nil else { return false }
            return !space.child(layer, of: parent, bounds: bounds, isTransform: false, sublayerTransformIsIdentity: true).space.rect(extent).intersects(space.clip)
        }
        let anchor = layer.anchorPoint, position = layer.position
        extent = extent.offsetBy(dx: -bounds.origin.x - anchor.x * bounds.size.width, dy: -bounds.origin.y - anchor.y * bounds.size.height)
        if let scale {
            let radius = scale * hypot(max(abs(extent.minX), abs(extent.maxX)), max(abs(extent.minY), abs(extent.maxY)))
            extent = CGRect(x: -radius, y: -radius, width: 2 * radius, height: 2 * radius)
        }
        var places = CGRect(origin: position, size: .zero)
        if let positions { places = places.union(positions) }
        let area = CGRect(x: places.minX + extent.minX, y: places.minY + extent.minY, width: places.width + extent.width, height: places.height + extent.height)
        return !space.rect(area).intersects(space.clip)
    }

    private func blendOpacity(_ layer: CALayer) -> Float {
        if let own = layer as? LoomLayer, !own.modelHasCompositingFilter { return 1 }
        guard let filter = layer.compositingFilter else { return 1 }
        let name = (filter as? String) ?? (filter as? CIFilter)?.name ?? ""
        if name == "softLightBlendMode" || name == "CISoftLightBlendMode" { return 1 - backdropLevel(layer) }
        if name.lowercased().contains("out") {
            statistics.unsupported += 1
            return 0
        }
        return 1
    }

    private func backdropLevel(_ layer: CALayer) -> Float {
        guard let parent = layer.superlayer else { return 0.65 }
        if let contents = parent.contents, CFGetTypeID(contents as AnyObject) == CGImage.typeID {
            return resources.level(contents as! CGImage)
        }
        let gradient = parent.sublayers?.lazy.compactMap { $0 as? CAGradientLayer }.first
        let fills = (gradient?.colors ?? []).map { color(($0 as! CGColor)) } + [color(parent.backgroundColor)].filter { $0 != 0 }
        guard !fills.isEmpty else { return 0.65 }
        let total = fills.reduce(Float(0)) { sum, fill in
            let channels: UInt32 = (fill >> 24) + (fill >> 16 & 0xFF) + (fill >> 8 & 0xFF)
            return sum + Float(channels) / 765
        }
        return total / Float(fills.count)
    }

    private func needsPush(_ node: GPUIMirrorNode, hasShadow: Bool? = nil) -> Bool {
        let upright = node.space.upright
        guard GPUIMirrorSpace.isAligned(upright) else { return true }
        guard abs(upright.a - upright.d) > 1e-6 * upright.a else { return false }
        return node.shown.cornerRadius > 0 || node.shown.borderWidth > 0 || (hasShadow ?? (node.shown.shadowOpacity > 0))
    }

    private func masked(_ node: GPUIMirrorNode, opacity: Float, sublayers: [CALayer]?, masks: Bool? = nil, shadowOpacity: Float? = nil, isGlassContainer: Bool? = nil) {
        guard node.kind != .native, node.still?.modelHasMask ?? true, let mask = node.layer.mask, kind(of: mask) != .native else {
            grouped(opacity) { paint(node, sublayers: sublayers ?? [], masks: masks, shadowOpacity: shadowOpacity, isGlassContainer: isGlassContainer) }
            return
        }
        guard !mask.isHidden else { return }
        if let clip = hook?.clip(mask, of: node, in: self) ?? plainClip(mask, of: node) {
            var inner = node
            inner.space.clip = node.space.clip.intersection(clip.rect)
            guard !inner.space.clip.isEmpty else { return }
            grouped(opacity) { scoped(.pushClip(clip.rect, clip.radii), .popClip) { paint(inner, sublayers: sublayers ?? [], masks: masks, shadowOpacity: shadowOpacity, isGlassContainer: isGlassContainer) } }
            return
        }
        let mark = items.count
        items.append(.beginMask)
        let unsupported = statistics.unsupported
        visit(mask, parent: node.shown, space: node.space)
        if items.count == mark + 1 {
            items.removeLast()
            if statistics.unsupported > unsupported { grouped(opacity) { paint(node, sublayers: sublayers ?? [], masks: masks, shadowOpacity: shadowOpacity, isGlassContainer: isGlassContainer) } }
            return
        }
        let content = items.count
        items.append(.maskContent)
        grouped(opacity) { paint(node, sublayers: sublayers ?? [], masks: masks, shadowOpacity: shadowOpacity, isGlassContainer: isGlassContainer) }
        if items.count == content + 1 { items.removeSubrange(mark...) } else { items.append(.endMask) }
    }

    private func plainClip(_ mask: CALayer, of node: GPUIMirrorNode) -> (rect: CGRect, radii: GPUIRadii)? {
        guard kind(of: mask) == .plain else { return nil }
        let shown = displayed(mask)
        guard shown.contents == nil, mask.sublayers?.isEmpty ?? true, shown.opacity == 1, shown.shadowOpacity == 0, mask.mask == nil,
              color(shown.backgroundColor) & 0xFF == 0xFF else { return nil }
        let space = node.space.child(shown, of: node.shown).space
        let clip = GPUIMirrorNode(layer: mask, shown: shown, kind: .plain, space: space, bounds: shown.bounds)
        guard GPUIMirrorSpace.isAligned(space.upright), !needsPush(clip) else { return nil }
        return (clip.rect, clip.radii)
    }

    private static let glassContainer: AnyClass? = NSClassFromString("NSGlassEffectContainerView")

    private static func isGlassContainer(_ layer: CALayer) -> Bool {
        guard let glassContainer, let delegate = layer.delegate else { return false }
        return (delegate as? NSView)?.isKind(of: glassContainer) == true
    }

    private func glass(_ node: GPUIMirrorNode) -> UInt32 {
        guard #available(macOS 26.0, *), let view = node.layer.delegate as? NSView else { return 0 }
        let content: NSView?
        var tint: CGColor?
        if let effect = view as? NSGlassEffectView {
            content = effect.contentView
            tint = effect.tintColor?.cgColor
        } else if let container = view as? NSGlassEffectContainerView {
            content = container.contentView
        } else {
            return 0
        }
        var path: [(CALayer, CALayer)] = []
        var child = content?.layer
        while let current = child, current !== node.layer, let parent = current.superlayer {
            path.append((parent, current))
            child = parent
        }
        if child === node.layer {
            for (parent, only) in path { onlyChild[ObjectIdentifier(parent)] = .some(only) }
        } else {
            onlyChild[ObjectIdentifier(node.layer)] = .some(nil)
        }
        return color(tint)
    }

    private func paint(_ node: GPUIMirrorNode, sublayers: [CALayer], masks: Bool? = nil, shadowOpacity: Float? = nil, isGlassContainer: Bool? = nil) {
        let layer = node.layer, shown = node.shown
        let glassTint = node.kind == .material || (isGlassContainer ?? Self.isGlassContainer(layer)) ? glass(node) : 0
        let rect = node.rect
        if node.kind == .native {
            let area = rect.intersection(node.space.clip)
            if !area.isNull, !area.isEmpty { natives.append(area.applying(node.space.surface)) }
            return
        }
        let first = items.count
        let radii = node.radii
        let masks = masks ?? shown.masksToBounds
        let visible = rect.intersects(node.space.clip)
        var quad = GPUIQuad(rect: rect, radii: radii)
        if visible { quad.fill = color(shown.backgroundColor) }
        if !masks, (shadowOpacity ?? shown.shadowOpacity) > 0 { shadow(node, into: &quad, opacity: shadowOpacity) }
        let hasBase = quad.fill != 0 || quad.shadow.color != 0
        if hasBase { items.append(.quad(quad)) }
        let base = items.count
        var walks = true
        let clips = masks && (!radii.isZero || !rect.contains(node.space.clip))
        var inner = node
        if masks { inner.space.clip = node.space.clip.intersection(rect) }
        let contents = visible || (!masks && contentsOverflow(node)) ? contents(of: node) : nil
        let drawing = Self.drawing(of: node.layer)
        if node.kind.isSpecial {
            let draw = {
                switch self.hook?.paint(inner, in: self) ?? .unsupported {
                case .unsupported: self.statistics.unsupported += 1
                case .paint: break
                case .subtree: walks = false
                }
            }
            if clips { scoped(.pushClip(rect, radii), .popClip, draw) } else { draw() }
            if visible, glassTint != 0 { items.append(.quad(GPUIQuad(rect: rect, radii: radii, fill: glassTint))) }
        }
        let hasChildren = walks && !sublayers.isEmpty
        let draw = {
            if let contents { self.image(contents, in: inner, rounded: false) }
            if let drawing { self.draw(drawing, in: inner) }
            if hasChildren { self.children(of: inner, sublayers: sublayers) }
        }
        if clips, !inner.space.clip.isEmpty {
            if !hasChildren, let contents, image(contents, in: inner, rounded: true) {} else {
                scoped(.pushClip(rect, radii), .popClip, draw)
            }
        } else if !masks || !inner.space.clip.isEmpty {
            draw()
        }
        let borderWidth = shown.borderWidth
        if visible, borderWidth > 0 {
            let border = color(shown.borderColor)
            if border != 0 {
                let width = Float(borderWidth * node.space.scale)
                if hasBase, items.count == base, quad.rect == rect {
                    quad.borderWidth = width
                    quad.border = border
                    items[base - 1] = .quad(quad)
                } else {
                    items.append(.quad(GPUIQuad(rect: rect, radii: radii, borderWidth: width, border: border)))
                }
            }
        }
        if items.count > first { statistics.drawn += 1 }
    }

    private func shadow(_ node: GPUIMirrorNode, into quad: inout GPUIQuad, opacity: Float? = nil) {
        let shown = node.shown
        let tint = GPUIColor.faded(color(shown.shadowColor), opacity ?? shown.shadowOpacity)
        guard tint & 0xFF != 0 else { return }
        var box = quad.rect
        if let path = shown.shadowPath {
            guard !path.isEmpty else { return }
            box = node.space.rect(path.boundingBoxOfPath)
        } else if color(shown.backgroundColor) & 0xFF == 0 {
            guard let image = shown.contents.flatMap({ _ in contents(of: node) }), image.opaque else {
                if !silhouette(node, color: tint) { statistics.unsupported += 1 }
                return
            }
        }
        let scale = node.space.scale
        let offset = shown.shadowOffset
        let x = offset.width * scale, y = offset.height * scale * (node.space.flipped ? 1 : -1)
        let blur = shown.shadowRadius * scale
        let reach = box.offsetBy(dx: x, dy: y).insetBy(dx: -3 * blur, dy: -3 * blur)
        guard reach.intersects(node.space.clip) else { return }
        let shadow = GPUIShadow(x: Float(x), y: Float(y), blur: Float(blur), color: tint)
        if box == quad.rect {
            quad.shadow = shadow
        } else {
            items.append(.quad(GPUIQuad(rect: box, radii: quad.radii, shadow: shadow)))
        }
    }

    private func silhouette(_ node: GPUIMirrorNode, color: UInt32) -> Bool {
        let shown = node.shown
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard let contents = node.layer.contents ?? Self.drawing(of: node.layer)?.picture, CFGetTypeID(contents as AnyObject) == CGImage.typeID,
              shown.contentsRect == unit, shown.contentsCenter == unit else { return false }
        let image = contents as! CGImage
        let density = max(0.01, shown.contentsScale)
        let natural = CGSize(width: CGFloat(image.width) / density, height: CGFloat(image.height) / density)
        let gravity = Self.gravity(of: node.layer, shown: shown)
        let placed = gravity == .resize ? node.bounds : Self.placed(natural, gravity, in: node.bounds)
        guard placed.width > 0, placed.height > 0 else { return true }
        let padding = Int((3 * shown.shadowRadius * density).rounded(.up)) + 1
        guard let shadow = resources.shadow(of: image, width: Int((placed.width * density).rounded(.up)), height: Int((placed.height * density).rounded(.up)),
                                            blur: shown.shadowRadius * density, padding: padding, color: color | 0xFF) else { return false }
        let offset = shown.shadowOffset
        let target = node.space.rect(placed.insetBy(dx: -CGFloat(padding) / density, dy: -CGFloat(padding) / density).offsetBy(dx: offset.width, dy: offset.height))
        guard target.intersects(node.space.clip) else { return true }
        items.append(.image(GPUIImage(resource: shadow.resource, rect: target, opacity: Float(color & 0xFF) / 255)))
        return true
    }

    private func contentsOverflow(_ node: GPUIMirrorNode) -> Bool {
        let own = node.shown === node.layer ? node.layer as? LoomMotionLayer : nil
        let area = own.map { Self.overflow(of: $0, bounds: node.bounds) } ?? Self.overflow(of: node.layer, shown: node.shown, bounds: node.bounds)
        guard let area else { return false }
        return node.space.rect(area).intersects(node.space.clip)
    }

    private static func gravity(of layer: CALayer, shown: CALayer) -> LoomGravity {
        (layer as? LoomMotionLayer)?.gravity ?? LoomGravity(shown.contentsGravity)
    }

    static func contentsMaySpill(_ layer: LoomMotionLayer) -> Bool {
        layer.contentsMaySpill || drawing(of: layer) != nil
    }

    static func overflow(of layer: LoomMotionLayer, bounds: CGRect) -> CGRect? {
        contentsMaySpill(layer) ? overflow(of: layer, shown: layer, bounds: bounds) : nil
    }

    static func overflow(of layer: CALayer, shown: CALayer, bounds: CGRect) -> CGRect? {
        guard let contents = layer.contents else { return drawing(of: layer).map { placed($0.natural(shown), Self.gravity(of: layer, shown: shown), in: bounds) } }
        let gravity = gravity(of: layer, shown: shown)
        guard gravity != .resize, CFGetTypeID(contents as AnyObject) == CGImage.typeID else { return nil }
        let image = contents as! CGImage
        let part = shown.contentsRect, density = max(0.01, shown.contentsScale)
        let natural = CGSize(width: CGFloat(image.width) * part.width / density, height: CGFloat(image.height) * part.height / density)
        guard natural.width > 0, natural.height > 0 else { return nil }
        return placed(natural, gravity, in: bounds)
    }

    private static func drawing(of layer: CALayer) -> GPUIDrawing? {
        let kind = type(of: layer)
        return kind == TextLayer.self || kind == FlatLayer.self ? (layer as? LoomLayer)?.gpuiDrawing : nil
    }

    private func draw(_ drawing: GPUIDrawing, in node: GPUIMirrorNode) {
        let target = node.space.rect(Self.placed(drawing.natural(node.shown), Self.gravity(of: node.layer, shown: node.shown), in: node.bounds))
        if let text = drawing as? GPUIText {
            emit(text, in: target, node.space.clip)
        } else if let scene = drawing as? GPUIFlatScene {
            let clip = node.space.clip.intersection(target)
            guard !clip.isEmpty else { return }
            var inner = node
            inner.space.clip = clip
            let draw = { for part in scene.parts { self.emit(part, of: inner, at: target.origin) } }
            let scale = node.space.scale
            let fits = !scene.needsClip && target.width >= scene.size.width * scale && target.height >= scene.size.height * scale
            if fits || clip == node.space.clip { draw() } else { scoped(.pushClip(target, .zero), .popClip, draw) }
        }
    }

    private func emit(_ text: GPUIText, in target: CGRect, _ clip: CGRect) {
        guard !text.spots.isEmpty, target.width > 0, target.height > 0, target.intersects(clip) else { return }
        items.append(.text(GPUITextRun(resource: resources.text(text), rect: target, size: CGSize(width: text.width, height: text.height), layered: text.layered)))
    }

    private func emit(_ part: GPUIFlatScene.Part, of node: GPUIMirrorNode, at origin: CGPoint) {
        let ratio = node.space.scale, clip = node.space.clip
        func placed(_ rect: CGRect) -> CGRect {
            CGRect(x: origin.x + rect.minX * ratio, y: origin.y + rect.minY * ratio, width: rect.width * ratio, height: rect.height * ratio)
        }
        switch part {
        case var .quad(quad):
            quad.rect = placed(quad.rect)
            guard quad.rect.intersects(clip) else { return }
            quad.radii = quad.radii.scaled(by: Float(ratio))
            quad.borderWidth *= Float(ratio)
            items.append(.quad(quad))
        case let .image(image, rect, source, radius, opacity):
            let target = placed(rect)
            guard target.intersects(clip), let shown = resources.picture(image, in: node.layer) else { return }
            items.append(.image(GPUIImage(resource: shown.resource, rect: target, radii: GPUIRadii(all: radius * Float(ratio)), source: source, opacity: opacity)))
        case let .text(text, rect):
            emit(text, in: placed(rect), clip)
        case let .group(opacity, parts):
            grouped(opacity) { for part in parts { emit(part, of: node, at: origin) } }
        }
    }

    private func contents(of node: GPUIMirrorNode) -> GPUIMirrorResources.Shown? {
        guard var contents = node.shown.contents else { return nil }
        if node.shown !== node.layer, CFGetTypeID(contents as AnyObject) != CGImage.typeID, let model = node.layer.contents { contents = model }
        return resources.contents(contents, of: node.layer)
    }

    @discardableResult
    private func image(_ contents: GPUIMirrorResources.Shown, in node: GPUIMirrorNode, rounded: Bool) -> Bool {
        let shown = node.shown
        let bounds = node.bounds
        guard bounds.size.width > 0, bounds.size.height > 0 else { return true }
        let flipped = node.space.flipped
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        func upright(_ value: CGRect) -> CGRect {
            flipped ? value : CGRect(x: value.origin.x, y: 1 - value.origin.y - value.size.height, width: value.size.width, height: value.size.height)
        }
        let part = shown.contentsRect
        let source = part == unit ? unit : upright(part)
        let density = max(0.01, shown.contentsScale)
        let natural = CGSize(width: contents.size.width * source.width / density, height: contents.size.height * source.height / density)
        guard natural.width > 0, natural.height > 0 else { return true }
        let center = shown.contentsCenter
        let gravity = Self.gravity(of: node.layer, shown: shown)
        if center != unit, gravity == .resize {
            guard !rounded else { return false }
            slices(contents, source: source, natural: natural, center: upright(center), in: node)
            return true
        }
        let target = node.space.rect(gravity == .resize ? bounds : Self.placed(natural, gravity, in: bounds))
        return emit(contents, source: source, target: target, in: node, rounded: rounded)
    }

    static func placed(_ size: CGSize, _ gravity: LoomGravity, in bounds: CGRect) -> CGRect {
        let fit = gravity == .aspect
        if fit || gravity == .fill {
            let x = bounds.width / size.width, y = bounds.height / size.height
            let ratio = fit ? min(x, y) : max(x, y)
            let width = size.width * ratio, height = size.height * ratio
            return CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
        }
        let x = bounds.midX - size.width / 2, y = bounds.midY - size.height / 2
        let origin: CGPoint
        switch gravity {
        case .bottomLeft: origin = CGPoint(x: bounds.minX, y: bounds.minY)
        case .left: origin = CGPoint(x: bounds.minX, y: y)
        case .right: origin = CGPoint(x: bounds.maxX - size.width, y: y)
        case .top: origin = CGPoint(x: x, y: bounds.maxY - size.height)
        case .bottom: origin = CGPoint(x: x, y: bounds.minY)
        case .topLeft: origin = CGPoint(x: bounds.minX, y: bounds.maxY - size.height)
        case .topRight: origin = CGPoint(x: bounds.maxX - size.width, y: bounds.maxY - size.height)
        case .bottomRight: origin = CGPoint(x: bounds.maxX - size.width, y: bounds.minY)
        default: origin = CGPoint(x: x, y: y)
        }
        return CGRect(origin: origin, size: size)
    }

    private func emit(_ contents: GPUIMirrorResources.Shown, source: CGRect, target: CGRect, in node: GPUIMirrorNode, rounded: Bool) -> Bool {
        var limits = CGRect(x: target.minX - source.minX / source.width * target.width, y: target.minY - source.minY / source.height * target.height,
                            width: target.width / source.width, height: target.height / source.height)
        limits = limits.intersection(target)
        let rect = node.rect
        if rounded { limits = limits.intersection(rect) }
        guard !limits.isNull, limits.width > 0, limits.height > 0, limits.intersects(node.space.clip) else { return true }
        let radii = rounded ? node.radii : .zero
        if !radii.isZero, abs(limits.minX - rect.minX) > 0.01 || abs(limits.maxX - rect.maxX) > 0.01
            || abs(limits.minY - rect.minY) > 0.01 || abs(limits.maxY - rect.maxY) > 0.01 { return false }
        var crop = source
        if limits != target {
            let x = source.width / target.width, y = source.height / target.height
            crop = CGRect(x: source.minX + (limits.minX - target.minX) * x, y: source.minY + (limits.minY - target.minY) * y,
                          width: limits.width * x, height: limits.height * y)
        }
        items.append(.image(GPUIImage(resource: contents.resource, rect: limits, radii: radii, source: crop)))
        return true
    }

    private func slices(_ contents: GPUIMirrorResources.Shown, source: CGRect, natural: CGSize, center: CGRect, in node: GPUIMirrorNode) {
        let rect = node.rect
        let device = CGFloat(scale)
        func edges(_ start: CGFloat, _ length: CGFloat, _ size: CGFloat, _ low: CGFloat, _ high: CGFloat) -> [CGFloat] {
            var head = low * size, tail = (1 - high) * size
            if head + tail > length, head + tail > 0 {
                let ratio = length / (head + tail)
                head *= ratio
                tail *= ratio
            }
            let near = ((start + head) * device).rounded() / device, far = ((start + length - tail) * device).rounded() / device
            return [start, near, max(near, far), start + length]
        }
        let ratio = node.space.scale
        let vertical = abs(node.space.local.d)
        let x = edges(rect.minX, rect.width, natural.width * ratio, center.minX, center.maxX)
        let y = edges(rect.minY, rect.height, natural.height * vertical, center.minY, center.maxY)
        let u = [0, center.minX, center.maxX, 1], v = [0, center.minY, center.maxY, 1]
        for row in 0 ..< 3 where y[row + 1] > y[row] && v[row + 1] >= v[row] {
            for column in 0 ..< 3 where x[column + 1] > x[column] && u[column + 1] >= u[column] {
                let target = CGRect(x: x[column], y: y[row], width: x[column + 1] - x[column], height: y[row + 1] - y[row])
                guard target.intersects(node.space.clip) else { continue }
                let texel = CGSize(width: 1 / contents.size.width, height: 1 / contents.size.height)
                let width = max(texel.width, (u[column + 1] - u[column]) * source.width), height = max(texel.height, (v[row + 1] - v[row]) * source.height)
                let part = CGRect(x: min(source.minX + u[column] * source.width, source.maxX - width),
                                  y: min(source.minY + v[row] * source.height, source.maxY - height), width: width, height: height)
                items.append(.image(GPUIImage(resource: contents.resource, rect: target, source: part)))
            }
        }
    }
}
#endif
