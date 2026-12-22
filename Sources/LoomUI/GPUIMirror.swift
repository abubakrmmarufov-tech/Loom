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
        var reused = 0
        var walkSeconds = 0.0
        var uploadSeconds = 0.0
    }

    private static let forgottenPerFrame = 24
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
    private var natives: [CGRect] = []
    private var lastItems: [GPUIItem] = []
    private var lastNatives: [CGRect] = []
    private var shownNatives: [CGRect] = []
    private var reuses: [(start: Int, range: Range<Int>)] = []
    private var emitted: [GPUILayerState] = []
    private var states: [ObjectIdentifier: GPUILayerState] = [:]
    private var roster: [GPUILayerState] = []
    private var checked = 0
    private var dropped: [GPUILayerState] = []
    private(set) var missedChanges = 0
    private var rootState: GPUILayerState?
    private var volatile = 0
    private var extent = CGRect.null
    private var isSnapped = false
    private var pushes = 0
    private(set) var now = 0.0
    private(set) var timing = 0
    private var adoptions = 0
    private var isStill = false
    private var encodesInPlace = false
    private var lastSize = CGSize.zero
    private var lastScale: CGFloat = 0
    private var animates = false
    private var sequence: UInt64 = 0
    private var delay = 0.0
    private var onlyChild: [ObjectIdentifier: CALayer?] = [:]
    private var kinds: [ObjectIdentifier: GPUIMirrorKind] = [:]
    private var glassContainers: [ObjectIdentifier: Bool] = [:]
    private let colors = GPUIColors()
    private let encoder = GPUIDisplayEncoder()

    init() {
        hook = Self.makeHook()
        GPUIMirrorChanges.shared.add(self)
    }

    deinit {
        GPUIMirrorChanges.shared.remove(ObjectIdentifier(self))
        forgetTree()
    }

    func reset() {
        resources.reset()
        encodeAgain()
        forgetTree()
    }

    private func forgetTree() {
        for state in roster { state.detach() }
        states.removeAll()
        roster.removeAll()
        rootState = nil
        dropped.removeAll()
        emitted.removeAll()
        isStill = false
    }

    func encodeAgain() {
        isStill = false
        encodesInPlace = false
    }

    func frame(root: CALayer, size: CGSize, scale: CGFloat, time: Double) -> GPUIMirrorFrame {
        guard needsWalk(root, size: size, scale: scale) else {
            statistics = Statistics()
            return GPUIMirrorFrame(data: Data(), natives: shownNatives, animates: false, isUnchanged: true)
        }
        let result = frame(root: root, size: size, scale: scale, time: time, sink: encoder)
        return GPUIMirrorFrame(data: encoder.take(), natives: result.natives, animates: result.animates, isUnchanged: !encoder.changes)
    }

    private func needsWalk(_ root: CALayer, size: CGSize, scale: CGFloat) -> Bool {
        applyChanges()
        guard isStill, encodesInPlace, let rootState, rootState.layer === root, !rootState.isDirty,
              size == lastSize, max(1, scale) == lastScale else { return true }
        return checkRoster()
    }

    private func applyChanges() {
        guard let changes = GPUIMirrorChanges.shared.take(self) else { return forgetTree() }
        for change in changes { states[change.id]?.expire(change.parts) }
    }

    func frame(root: CALayer, size: CGSize, scale: CGFloat, time: Double, sink: GPUIDisplaySink) -> (natives: [CGRect], animates: Bool) {
        let started = CACurrentMediaTime()
        applyChanges()
        self.time = time
        now = CACurrentMediaTime()
        timing = GPUIMirrorChanges.shared.timing + adoptions
        self.scale = max(1, scale)
        lastSize = size
        lastScale = self.scale
        sequence += 1
        statistics = Statistics()
        swap(&items, &lastItems)
        swap(&natives, &lastNatives)
        items.removeAll(keepingCapacity: true)
        natives.removeAll(keepingCapacity: true)
        reuses.removeAll(keepingCapacity: true)
        emitted.removeAll(keepingCapacity: true)
        animates = false
        volatile = 0
        extent = .null
        isSnapped = false
        delay = 0
        onlyChild.removeAll(keepingCapacity: true)
        colors.trim()
        resources.beginFrame()
        walkRoot(root, size: size)
        checkRoster()
        let walked = CACurrentMediaTime()
        sink.begin(sequence: sequence, time: time)
        resources.register(in: sink)
        draw(in: sink)
        resources.release(in: sink)
        sink.end()
        statistics.walkSeconds = walked - started
        statistics.uploadSeconds = CACurrentMediaTime() - walked
        let continues = animates || resources.hasPendingWork
        isStill = !continues && volatile == 0
        forgetDropped(all: !continues)
        return (shownNatives, continues)
    }

    private func draw(in sink: GPUIDisplaySink) {
        let encodes = sink === encoder
        defer { encodesInPlace = encodes }
        guard encodes, encodesInPlace else {
            for item in items { sink.draw(item) }
            return
        }
        var next = 0, last = 0
        for reuse in reuses {
            draw(next ..< reuse.start, over: last ..< max(last, reuse.range.lowerBound))
            encoder.keep(reuse.range)
            next = reuse.start + reuse.range.count
            last = reuse.range.upperBound
        }
        draw(next ..< items.count, over: last ..< max(last, lastItems.count))
    }

    private func draw(_ range: Range<Int>, over last: Range<Int>) {
        let shared = min(range.count, last.count)
        var head = 0
        while head < shared, items[range.lowerBound + head] == lastItems[last.lowerBound + head] { head += 1 }
        var tail = 0
        while tail < shared - head, items[range.upperBound - 1 - tail] == lastItems[last.upperBound - 1 - tail] { tail += 1 }
        encoder.keep(last.lowerBound ..< last.lowerBound + head)
        for offset in head ..< range.count - tail {
            let index = range.lowerBound + offset, known = last.lowerBound + offset
            if range.count == last.count, items[index] == lastItems[known] {
                encoder.keep(known ..< known + 1)
            } else {
                encoder.draw(items[index])
            }
        }
        encoder.keep(last.upperBound - tail ..< last.upperBound)
    }

    @discardableResult
    private func checkRoster() -> Bool {
        var missed = false
        for _ in 0 ..< min(roster.count, max(2, roster.count / 960)) {
            checked = checked + 1 < roster.count ? checked + 1 : 0
            let state = roster[checked]
            guard !state.isStale, !state.isAnimated else { continue }
            let fresh = GPUILayerState(state.layer, colors: colors)
            fresh.isRoot = state.isRoot
            fresh.read(in: self)
            if !fresh.matches(state) || !state.hasCurrentTree {
                missedChanges += 1
                state.expire()
                animates = true
                missed = true
            }
        }
        return missed
    }

    private func state(for layer: CALayer, parent: GPUILayerState?) -> GPUILayerState {
        let id = ObjectIdentifier(layer)
        if let known = states[id] {
            if known.parent !== parent {
                adoptions += 1
                timing += 1
                known.parent = parent
            }
            return known
        }
        let state = GPUILayerState(layer, colors: colors)
        state.parent = parent
        state.index = roster.count
        states[id] = state
        roster.append(state)
        return state
    }

    private func drop(_ state: GPUILayerState, from parent: GPUILayerState) {
        guard state.parent === parent, states[ObjectIdentifier(state.layer)] === state else { return }
        states[ObjectIdentifier(state.layer)] = nil
        let last = roster.removeLast()
        if last !== state {
            roster[state.index] = last
            last.index = state.index
        }
        state.parent = nil
        state.emitted = nil
        for child in state.children { drop(child, from: state) }
        if let mask = state.mask { drop(mask, from: state) }
        state.detach()
        dropped.append(state)
    }

    private func forgetDropped(all: Bool) {
        dropped.removeLast(all ? dropped.count : min(dropped.count, max(Self.forgottenPerFrame, dropped.count / 16)))
    }

    private func children(of state: GPUILayerState) -> [GPUILayerState] {
        guard state.needsChildren else { return state.children }
        state.needsChildren = false
        let sublayers = state.layer.sublayers ?? []
        let old = state.children
        func isKept(_ child: GPUILayerState, _ layer: CALayer) -> Bool { child.layer === layer && child.parent === state }
        var first = 0
        while first < old.count, first < sublayers.count, isKept(old[first], sublayers[first]) { first += 1 }
        guard first < old.count || first < sublayers.count else { return old }
        var tail = 0
        while tail < min(old.count, sublayers.count) - first, isKept(old[old.count - 1 - tail], sublayers[sublayers.count - 1 - tail]) { tail += 1 }
        let new = sublayers[first ..< sublayers.count - tail], gone = first ..< old.count - tail
        let added = new.map { self.state(for: $0, parent: state) }
        state.children.replaceSubrange(gone, with: added)
        state.checksBlend = true
        state.checksOrder = true
        if !gone.isEmpty {
            let kept = Set(new.map(ObjectIdentifier.init))
            for child in old[gone] where !kept.contains(ObjectIdentifier(child.layer)) { drop(child, from: state) }
        }
        return state.children
    }

    private func mask(of state: GPUILayerState) -> GPUILayerState? {
        guard state.needsMask else { return state.mask }
        state.needsMask = false
        let layer = state.layer.mask
        guard state.mask?.layer !== layer else { return state.mask }
        if let old = state.mask { drop(old, from: state) }
        state.mask = layer.map { self.state(for: $0, parent: state) }
        return state.mask
    }

    func isLeaf(_ state: GPUILayerState) -> Bool { mask(of: state) == nil && children(of: state).isEmpty }

    private func refresh(_ state: GPUILayerState) {
        if state.isStale || state.isAnimated || state.isHostedGlass { state.read(in: self, delay: delay) }
        state.isDirty = false
        if state.isAnimated { volatile += 1 }
    }

    private func forgetReuse(from first: Int) {
        while let last = reuses.last, last.start >= first { reuses.removeLast() }
        var end = emitted.count
        while end > 0, (emitted[end - 1].emitted?.items.lowerBound ?? first) >= first { end -= 1 }
        for index in end ..< emitted.count {
            let state = emitted[index]
            if state.emitted?.isEmpty == true {
                emitted[end] = state
                end += 1
            } else {
                state.emitted = nil
            }
        }
        emitted.removeLast(emitted.count - end)
    }

    private func walkRoot(_ root: CALayer, size: CGSize) {
        if rootState?.layer !== root {
            forgetTree()
            rootState = state(for: root, parent: nil)
            rootState?.isRoot = true
        }
        guard let rootState else { return }
        refresh(rootState)
        let bounds = rootState.geometry.bounds
        let flipped = root.contentsAreFlipped()
        let local = flipped
            ? CGAffineTransform(translationX: -bounds.origin.x, y: -bounds.origin.y)
            : CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -bounds.origin.x, ty: bounds.origin.y + bounds.size.height)
        let space = GPUIMirrorSpace(local: local, clip: CGRect(origin: .zero, size: size), flipped: flipped)
        paint(GPUIMirrorNode(state: rootState, space: space), sublayers: children(of: rootState))
        let inverse = local.inverted()
        shownNatives = natives.map { $0.applying(inverse) }
    }

    func classify(_ layer: CALayer) -> (kind: GPUIMirrorKind, isGlassContainer: Bool) {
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
        return (layer.backgroundFilters?.isEmpty ?? true ? .plain : .material, isContainer)
    }

    func isSystemMaterial(_ layer: CALayer) -> Bool {
        guard layer.delegate == nil, let first = layer.sublayers?.first else { return false }
        return classified(type(of: first)) == .backdrop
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

    func keepAnimating() { animates = true }

    func presented(_ layer: CALayer, delay: Double) -> CALayer {
        animates = true
        if delay != 0 || layer is CAShapeLayer, let delayed = hook?.shown(layer, delay: delay, in: self) { return delayed }
        return layer.presentation() ?? layer
    }

    func color(_ color: CGColor?) -> UInt32 { colors.color(color) }

    func emit(_ item: GPUIItem) { items.append(item) }

    func recolor(from index: Int, _ convert: (UInt32) -> UInt32) {
        forgetReuse(from: index)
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
            case var .beginShadow(shadow):
                shadow.color = convert(shadow.color)
                items[position] = .beginShadow(shadow)
            case var .backdrop(backdrop):
                backdrop.tint = convert(backdrop.tint)
                backdrop.fallback = convert(backdrop.fallback)
                items[position] = .backdrop(backdrop)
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
        if case .pushTransform = push {
            pushes += 1
            draw()
            pushes -= 1
        } else {
            draw()
        }
        if items.count == mark + 1 { items.removeLast() } else { items.append(pop) }
    }

    func children(of node: GPUIMirrorNode, transform: CATransform3D = CATransform3DIdentity, opacity: Float = 1, delay: Double = 0) {
        children(of: node, transform: transform, opacity: opacity, delay: delay, sublayers: children(of: node.state))
    }

    private func children(of node: GPUIMirrorNode, transform: CATransform3D = CATransform3DIdentity, opacity: Float = 1, delay: Double = 0, sublayers: [GPUILayerState], flattened: GPUILayerState? = nil) {
        guard !sublayers.isEmpty, opacity > 0 else { return }
        let saved = self.delay
        self.delay += delay
        defer { self.delay = saved }
        let state = node.state
        var space = node.space
        if !CATransform3DIsIdentity(transform) {
            let anchor = state.geometry.anchor
            let x = node.bounds.origin.x + anchor.x * node.bounds.size.width, y = node.bounds.origin.y + anchor.y * node.bounds.size.height
            let around = CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-x, -y, 0), transform), CATransform3DMakeTranslation(x, y, 0))
            space.local = GPUIMirrorSpace.flattened(around, around: CGPoint(x: node.bounds.midX, y: node.bounds.midY)).concatenating(space.local)
        }
        grouped(opacity) {
            var ordered = sublayers
            if !onlyChild.isEmpty, let child = onlyChild[ObjectIdentifier(node.layer)] {
                volatile += 1
                ordered = sublayers.filter { $0.layer === child }
            } else if sublayers.count > 1, state.checksOrder {
                for sublayer in sublayers where sublayer.isStale { sublayer.read(in: self, delay: self.delay) }
                if sublayers.contains(where: { $0.geometry.zPosition != 0 }) {
                    ordered = sublayers.enumerated().sorted {
                        ($0.element.geometry.zPosition, $0.offset) < ($1.element.geometry.zPosition, $1.offset)
                    }.map(\.element)
                } else {
                    state.checksOrder = false
                }
            }
            for sublayer in ordered {
                visit(sublayer, parent: state, space: space)
                if sublayer === flattened { items.append(.popLayer) }
            }
        }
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
            forgetReuse(from: mark)
        } else if let resource = Self.sliced(items[(mark + 1)...]) {
            items.remove(at: mark)
            forgetReuse(from: mark)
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

    func include(_ rect: CGRect) { extent = extent.union(rect) }

    private func reuse(_ state: GPUILayerState, in space: GPUIMirrorSpace) -> Bool {
        guard delay == 0, space.projection == nil, let known = state.emitted, known.frame + 1 == sequence, known.flipped == space.flipped,
              known.natives.isEmpty || known.surface == space.surface else { return false }
        let start = items.count, native = natives.count
        var moved = known.extent, shifts = false
        if known.local != space.local || known.clip != space.clip {
            guard known.natives.isEmpty, let shift = shift(from: known, to: space) else { return false }
            moved = known.extent.offsetBy(dx: shift.x, dy: shift.y)
            if !space.clip.intersects(moved), known.unsupported == 0 { return leave(state, known, to: moved, in: space) }
            guard Self.isSettled(known, moved, in: space.clip) else { return false }
            shifts = shift != .zero
            if shifts, !copy(known.items, by: shift) { return false }
        }
        if !shifts, !known.items.isEmpty {
            reuses.append((start, known.items))
            for item in lastItems[known.items] { resources.keep(item) }
            items.append(contentsOf: lastItems[known.items])
        }
        if !known.natives.isEmpty { natives.append(contentsOf: lastNatives[known.natives]) }
        statistics.reused += 1
        statistics.unsupported += known.unsupported
        statistics.drawn += known.drawn
        var next = known
        next.reuse(in: sequence, depth: pushes, items: start, natives: native, local: space.local, surface: space.surface, clip: space.clip, extent: moved)
        state.emitted = next
        extent = extent.union(moved)
        isSnapped = isSnapped || known.isSnapped
        emitted.append(state)
        return true
    }

    private func rewrap(_ state: GPUILayerState, in space: GPUIMirrorSpace) -> Bool {
        guard state.isAnimated, delay == 0, space.projection == nil, let known = state.emitted, known.frame + 1 == sequence, known.flipped == space.flipped,
              known.natives.isEmpty, known.items.count > 2 else { return false }
        var inner = known.items, opening: [GPUIItem] = [], closing: [GPUIItem] = []
        var moved = known.extent, move = CGPoint.zero
        if state.pushesTransform {
            guard case let .pushTransform(old) = lastItems[inner.lowerBound], case .popTransform = lastItems[inner.upperBound - 1],
                  let new = space.pushed()?.transform else { return false }
            moved = known.extent.isNull ? .null : known.extent.applying(old.inverted()).applying(new)
            opening.append(.pushTransform(new))
            closing.append(.popTransform)
            inner = inner.lowerBound + 1 ..< inner.upperBound - 1
        } else {
            guard let shift = shift(from: known, to: space) else { return false }
            moved = known.extent.offsetBy(dx: shift.x, dy: shift.y)
            move = shift
        }
        guard Self.isSettled(known, moved, in: space.clip) else { return false }
        if state.opacity != state.emittedOpacity {
            guard state.opacity < 1, state.emittedOpacity < 1, inner.count > 2, case .pushOpacity = lastItems[inner.lowerBound],
                  case .popOpacity = lastItems[inner.upperBound - 1] else { return false }
            opening.append(.pushOpacity(state.opacity))
            closing.insert(.popOpacity, at: 0)
            inner = inner.lowerBound + 1 ..< inner.upperBound - 1
        }
        guard !opening.isEmpty else { return false }
        let start = items.count
        items.append(contentsOf: opening)
        if move == .zero {
            reuses.append((items.count, inner))
            for item in lastItems[inner] { resources.keep(item) }
            items.append(contentsOf: lastItems[inner])
        } else if !copy(inner, by: move) {
            items.removeSubrange(start...)
            return false
        }
        items.append(contentsOf: closing)
        statistics.reused += 1
        statistics.unsupported += known.unsupported
        statistics.drawn += known.drawn
        var next = known
        next.reuse(in: sequence, depth: pushes, items: start, natives: natives.count, local: space.local, surface: space.surface, clip: space.clip, extent: moved)
        state.emitted = next
        state.emittedOpacity = state.opacity
        extent = extent.union(moved)
        isSnapped = isSnapped || known.isSnapped
        emitted.append(state)
        return true
    }

    private func leave(_ state: GPUILayerState, _ known: GPUILayerState.Emitted, to moved: CGRect, in space: GPUIMirrorSpace) -> Bool {
        statistics.reused += 1
        let start = items.count, native = natives.count
        var next = known
        if known.isEmpty {
            next.reuse(in: sequence, depth: pushes, items: start, natives: native, local: space.local, surface: space.surface, clip: space.clip, extent: moved)
        } else {
            next = .init(frame: sequence, opened: sequence, depth: pushes, items: start ..< start, natives: native ..< native, extent: moved, isSnapped: known.isSnapped,
                         local: space.local, surface: space.surface, clip: space.clip, flipped: known.flipped, unsupported: 0, drawn: 0)
        }
        state.emitted = next
        extent = extent.union(moved)
        isSnapped = isSnapped || known.isSnapped
        emitted.append(state)
        return true
    }

    private func shift(from known: GPUILayerState.Emitted, to space: GPUIMirrorSpace) -> CGPoint? {
        let old = known.local, new = space.local
        guard old.a == new.a, old.b == new.b, old.c == new.c, old.d == new.d else { return nil }
        let shift = CGPoint(x: new.tx - old.tx, y: new.ty - old.ty)
        guard known.isSnapped else { return shift }
        let x = shift.x * scale, y = shift.y * scale
        return abs(x - x.rounded()) < 1e-6 && abs(y - y.rounded()) < 1e-6 ? shift : nil
    }

    private static func isSettled(_ known: GPUILayerState.Emitted, _ moved: CGRect, in clip: CGRect) -> Bool {
        if known.extent.isNull || known.clip.contains(known.extent) && clip.contains(moved) { return true }
        return !known.clip.intersects(known.extent) && !clip.intersects(moved)
    }

    private func copy(_ range: Range<Int>, by shift: CGPoint) -> Bool {
        guard !range.isEmpty else { return true }
        let start = items.count
        var depth = 0
        for item in lastItems[range] {
            resources.keep(item)
            switch item {
            case var .pushTransform(transform):
                if depth == 0 {
                    transform.tx += shift.x
                    transform.ty += shift.y
                }
                depth += 1
                items.append(.pushTransform(transform))
            case .popTransform:
                depth -= 1
                items.append(item)
            case var .quad(quad) where depth == 0:
                quad.rect = quad.rect.offsetBy(dx: shift.x, dy: shift.y)
                items.append(.quad(quad))
            case var .image(image) where depth == 0:
                image.rect = image.rect.offsetBy(dx: shift.x, dy: shift.y)
                items.append(.image(image))
            case var .text(run) where depth == 0:
                run.rect = run.rect.offsetBy(dx: shift.x, dy: shift.y)
                items.append(.text(run))
            case var .gradient(gradient) where depth == 0:
                gradient.rect = gradient.rect.offsetBy(dx: shift.x, dy: shift.y)
                items.append(.gradient(gradient))
            case let .pushClip(rect, radii) where depth == 0:
                items.append(.pushClip(rect.offsetBy(dx: shift.x, dy: shift.y), radii))
            case .path where depth == 0, .backdrop where depth == 0:
                items.removeSubrange(start...)
                return false
            default:
                items.append(item)
            }
        }
        return true
    }

    private func visit(_ state: GPUILayerState, parent: GPUILayerState, space: GPUIMirrorSpace) {
        let clean = !state.isDirty
        let before = volatile
        let waits = state.isAnimated && !state.isStale && !state.isHostedGlass
        if !waits { refresh(state) }
        guard !state.isHidden else { return }
        statistics.visited += 1
        if state.isAnimated, staysOutside(state, of: parent, in: space) {
            statistics.skipped += 1
            animates = true
            state.isDirty = false
            state.emitted = nil
            volatile = before
            return
        }
        if waits { refresh(state) }
        guard state.opacity > 0.001, state.kind != .backdrop else { return }
        let placed = space.child(state.geometry, of: parent.geometry)
        guard !placed.facesAway else { return }
        let redrawn = state.takeRedraw()
        if clean, !redrawn, state.opacity == state.emittedOpacity ? reuse(state, in: placed.space) || rewrap(state, in: placed.space) : rewrap(state, in: placed.space) { return }
        let start = items.count, native = natives.count
        let unsupported = statistics.unsupported, drawn = statistics.drawn
        let outer = extent, wasSnapped = isSnapped
        extent = .null
        isSnapped = false
        defer {
            extent = outer.union(extent)
            isSnapped = isSnapped || wasSnapped
        }
        if let known = state.emitted, known.frame + 1 == sequence, known.opened != known.frame {
            for child in state.children { child.emitted?.follow(known) }
            state.mask?.emitted?.follow(known)
        }
        state.emitted = nil
        emit(state, space: placed.space)
        guard volatile == before + (state.isAnimated ? 1 : 0), delay == 0, placed.space.projection == nil else { return }
        state.emittedOpacity = state.opacity
        state.emitted = .init(frame: sequence, opened: sequence, depth: pushes, items: start ..< items.count, natives: native ..< natives.count, extent: extent, isSnapped: isSnapped,
                              local: placed.space.local, surface: placed.space.surface, clip: placed.space.clip, flipped: placed.space.flipped,
                              unsupported: statistics.unsupported - unsupported, drawn: statistics.drawn - drawn)
        emitted.append(state)
    }

    private func staysOutside(_ state: GPUILayerState, of parent: GPUILayerState, in space: GPUIMirrorSpace) -> Bool {
        guard delay == 0, space.projection == nil, parent.geometry.sublayerTransformIsIdentity, let reached = reach(of: state) else { return false }
        let area = space.rect(reached)
        guard !area.intersects(space.clip) else { return false }
        include(area)
        return true
    }

    private func reach(of state: GPUILayerState) -> CGRect? {
        if let known = state.knownArea { return known }
        let area = measuredReach(of: state)
        state.knownArea = .some(area)
        return area
    }

    private func measuredReach(of state: GPUILayerState) -> CGRect? {
        let rest = state.rest
        guard state.kind == .plain, state.shadowOpacity <= 0, !rest.isFlipped, case let .bounded(scale, positions) = state.reach,
              state.masksToBounds || children(of: state).isEmpty else { return nil }
        let bounds = rest.bounds
        var extent = bounds
        if !state.masksToBounds, let contents = overflow(of: state, in: bounds) { extent = extent.union(contents) }
        guard rest.transformIsIdentity else {
            guard scale == nil, positions == nil else { return nil }
            return GPUIMirrorSpace(clip: .infinite).child(rest, of: GPUILayerGeometry()).space.rect(extent)
        }
        extent = extent.offsetBy(dx: -bounds.origin.x - rest.anchor.x * bounds.size.width, dy: -bounds.origin.y - rest.anchor.y * bounds.size.height)
        if let scale {
            let radius = scale * hypot(max(abs(extent.minX), abs(extent.maxX)), max(abs(extent.minY), abs(extent.maxY)))
            extent = CGRect(x: -radius, y: -radius, width: 2 * radius, height: 2 * radius)
        }
        var places = CGRect(origin: rest.position, size: .zero)
        if let positions { places = places.union(positions) }
        return CGRect(x: places.minX + extent.minX, y: places.minY + extent.minY, width: places.width + extent.width, height: places.height + extent.height)
    }

    private func emit(_ state: GPUILayerState, space: GPUIMirrorSpace) {
        let node = GPUIMirrorNode(state: state, space: space)
        let rect = node.rect
        guard rect.origin.x.isFinite, rect.origin.y.isFinite, rect.size.width.isFinite, rect.size.height.isFinite else { return }
        include(rect)
        if !rect.intersects(space.clip) {
            if state.masksToBounds || node.kind == .native {
                prepare(state)
                statistics.skipped += 1
                return
            }
            if state.shadowOpacity <= 0, !node.kind.isSpecial, !contentsOverflow(node), children(of: state).isEmpty {
                prepare(state)
                statistics.skipped += 1
                return
            }
        }
        let sublayers = node.kind == .native ? [] : children(of: state)
        guard let blend = blend(of: state) else { return placed(node, opacity: state.opacity, sublayers: sublayers) }
        guard case let .some(mode) = blend else { return }
        scoped(.pushBlend(mode, state.opacity), .popBlend) { placed(node, opacity: 1, sublayers: sublayers) }
    }

    private func prepare(_ state: GPUILayerState) {
        guard let contents = state.contents, !contents.isPrepared, let image = contents.image else { return }
        contents.isPrepared = true
        resources.prepare(image)
    }

    private func placed(_ target: GPUIMirrorNode, opacity: Float, sublayers: [GPUILayerState]) {
        var node = target
        node.state.pushesTransform = false
        if node.kind == .transform {
            grouped(opacity) { children(of: node, sublayers: sublayers) }
            return
        }
        guard needsPush(node) || node.state.animatesTransform && !sublayers.isEmpty else {
            return masked(node, opacity: opacity, sublayers: sublayers)
        }
        node.state.pushesTransform = true
        guard let pushed = node.space.pushed() else { return }
        node.space = pushed.space
        let outer = extent
        extent = .null
        scoped(.pushTransform(pushed.transform), .popTransform) { masked(node, opacity: opacity, sublayers: sublayers) }
        extent = extent.isNull ? outer : outer.union(extent.applying(pushed.transform))
    }

    private func blend(of state: GPUILayerState) -> GPUIBlend?? {
        guard let name = state.filter else { return .none }
        if let blend = state.blend { return .some(blend) }
        guard name.lowercased().contains("out") else { return .none }
        statistics.unsupported += 1
        return .some(.none)
    }

    private func covers(_ state: GPUILayerState, _ bounds: CGRect) -> Bool {
        guard !state.isHidden, state.opacity == 1, state.filter == nil, state.cornerRadius == 0, state.geometry.transformIsIdentity,
              Self.frame(of: state).insetBy(dx: -0.01, dy: -0.01).contains(bounds), state.layer.mask == nil else { return false }
        if state.background & 0xFF == 0xFF { return true }
        if state.kind == .gradient, let colors = (state.shown as? CAGradientLayer)?.colors as? [CGColor], colors.count > 1 {
            return colors.allSatisfy { color($0) & 0xFF == 0xFF }
        }
        return isOpaque(state)
    }

    private func isOpaque(_ state: GPUILayerState) -> Bool {
        guard state.kind == .plain, let contents = state.contents, contents.fills, !contents.isSurface else { return false }
        return resources.contents(contents, of: state)?.opaque == true
    }

    private func flattens(_ node: GPUIMirrorNode, sublayers: [GPUILayerState]) -> GPUILayerState? {
        guard node.state.checksBlend, (1 ... 32).contains(sublayers.count), node.kind == .plain, onlyChild.isEmpty, delay == 0 else { return nil }
        for sublayer in sublayers where sublayer.isStale { sublayer.read(in: self, delay: delay) }
        guard let last = sublayers.lastIndex(where: { $0.blend != nil && !$0.isHidden }) else {
            node.state.checksBlend = false
            return nil
        }
        let blended = sublayers[...last]
        guard blended.allSatisfy({ $0.geometry.zPosition == 0 && children(of: $0).isEmpty && $0.kind != .native }),
              node.state.background & 0xFF == 0xFF || isOpaque(node.state) || blended.contains(where: { covers($0, node.bounds) }) else { return nil }
        return sublayers[last]
    }

    private static func frame(of state: GPUILayerState) -> CGRect {
        let geometry = state.geometry
        let size = geometry.bounds.size
        return CGRect(x: geometry.position.x - geometry.anchor.x * size.width, y: geometry.position.y - geometry.anchor.y * size.height,
                      width: size.width, height: size.height)
    }

    private func needsPush(_ node: GPUIMirrorNode) -> Bool {
        let upright = node.space.upright
        guard GPUIMirrorSpace.isAligned(upright) else { return true }
        guard abs(upright.a - upright.d) > 1e-6 * upright.a else { return false }
        return node.state.shadowOpacity > 0 || node.state.cornerRadius > 0 || node.state.borderWidth > 0
    }

    private func masked(_ node: GPUIMirrorNode, opacity: Float, sublayers: [GPUILayerState]) {
        guard node.kind != .native, let mask = mask(of: node.state) else {
            grouped(opacity) { paint(node, sublayers: sublayers) }
            return
        }
        if mask.isDirty { mask.emitted = nil }
        refresh(mask)
        guard mask.kind != .native else {
            grouped(opacity) { paint(node, sublayers: sublayers) }
            return
        }
        guard !mask.isHidden else { return }
        if let clip = hook?.clip(mask, of: node, in: self) ?? plainClip(mask, of: node) {
            var inner = node
            inner.space.clip = node.space.clip.intersection(clip.rect)
            include(clip.rect)
            guard !inner.space.clip.isEmpty else { return }
            let outer = extent
            grouped(opacity) { scoped(.pushClip(clip.rect, clip.radii), .popClip) { paint(inner, sublayers: sublayers) } }
            extent = outer
            return
        }
        let mark = items.count
        items.append(.beginMask)
        let unsupported = statistics.unsupported
        visit(mask, parent: node.state, space: node.space)
        if items.count == mark + 1 {
            items.removeLast()
            if statistics.unsupported > unsupported { grouped(opacity) { paint(node, sublayers: sublayers) } }
            return
        }
        let content = items.count
        items.append(.maskContent)
        grouped(opacity) { paint(node, sublayers: sublayers) }
        if items.count == content + 1 {
            items.removeSubrange(mark...)
            forgetReuse(from: mark)
        } else {
            items.append(.endMask)
        }
    }

    private func plainClip(_ mask: GPUILayerState, of node: GPUIMirrorNode) -> (rect: CGRect, radii: GPUIRadii)? {
        guard mask.kind == .plain, mask.contents == nil, mask.drawing == nil, mask.opacity == 1, mask.shadowOpacity == 0, mask.background & 0xFF == 0xFF,
              isLeaf(mask) else { return nil }
        let clip = GPUIMirrorNode(state: mask, space: node.space.child(mask.geometry, of: node.state.geometry).space)
        guard GPUIMirrorSpace.isAligned(clip.space.upright), !needsPush(clip) else { return nil }
        return (clip.rect, clip.radii)
    }

    private static let glassContainer: AnyClass? = NSClassFromString("NSGlassEffectContainerView")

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

    private func paint(_ node: GPUIMirrorNode, sublayers: [GPUILayerState]) {
        guard let cast = castShadow(of: node, sublayers: sublayers) else { return paintContent(node, sublayers: sublayers) }
        let rect = node.rect
        let reach = CGFloat(3 * cast.blur)
        let cover = outline(of: node.state, in: node.space)
        let shaded = cover.offsetBy(dx: CGFloat(cast.x), dy: CGFloat(cast.y)).insetBy(dx: -reach, dy: -reach)
        include(cover.union(shaded))
        guard cover.union(shaded).intersects(node.space.clip) else {
            statistics.skipped += 1
            return
        }
        var inner = node
        let shift = CGAffineTransform(translationX: rect.minX, y: rect.minY)
        inner.space.local = node.space.local.concatenating(shift.inverted())
        inner.space.surface = shift.concatenating(node.space.surface)
        let clip = node.space.clip
        if cover.width * cover.height <= 4 * clip.width * clip.height {
            inner.space.clip = Self.everywhere
        } else {
            include(.infinite)
            inner.space.clip = clip.applying(shift.inverted()).insetBy(dx: -reach - abs(CGFloat(cast.x)), dy: -reach - abs(CGFloat(cast.y)))
        }
        let native = natives.count, first = items.count, outer = extent
        scoped(.pushTransform(shift), .popTransform) {
            scoped(.beginShadow(cast), .endShadow) {
                if cast.hidesContent, let path = node.state.shadow?.path { shadowPath(path, in: inner) }
                else { paintContent(inner, sublayers: sublayers) }
            }
        }
        extent = outer
        if cast.hidesContent { return paintContent(node, sublayers: sublayers) }
        guard natives.count > native else { return }
        volatile += 1
        forgetReuse(from: first)
        let visible = clip.applying(node.space.surface)
        for index in native ..< natives.count {
            let area = natives[index].intersection(visible)
            natives[index] = area.isNull ? .zero : area
        }
    }

    private static let everywhere = CGRect(x: -1e6, y: -1e6, width: 2e6, height: 2e6)

    private func shadowPath(_ path: CGPath, in node: GPUIMirrorNode) {
        let item = GPUIItem.path(GPUIPath(resource: resources.path(path), color: 0x000000FF))
        withLocalSpace(node) { _ in items.append(item) }
    }

    private func paintContent(_ node: GPUIMirrorNode, sublayers: [GPUILayerState]) {
        let state = node.state
        let isGlass = node.kind == .material || state.isGlassContainer
        if isGlass || state.isHostedGlass { volatile += 1 }
        let glassTint = isGlass ? glass(node) : 0
        let rect = node.rect
        if node.kind == .native {
            let area = rect.intersection(node.space.clip)
            if !area.isNull, !area.isEmpty { natives.append(area.applying(node.space.surface)) }
            return
        }
        let first = items.count
        let masks = state.masksToBounds
        let visible = rect.intersects(node.space.clip)
        let radii = visible || masks || state.shadowOpacity > 0 ? node.radii : .zero
        var quad = GPUIQuad(rect: rect, radii: radii)
        if visible, node.kind != .material || hook == nil { quad.fill = state.background }
        if !masks, state.shadowOpacity > 0 { shadow(node, into: &quad) }
        let hasBase = quad.fill != 0 || quad.shadow.color != 0
        if hasBase { items.append(.quad(quad)) }
        let base = items.count
        var walks = true
        let clips = masks && (!radii.isZero || !rect.contains(node.space.clip))
        var inner = node
        if masks {
            if !clips, rect.width > 0 { include(.infinite) }
            inner.space.clip = node.space.clip.intersection(rect)
        }
        let outer = extent
        let contents = visible || (!masks && contentsOverflow(node)) ? contents(of: node) : nil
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
        let flattened = hasChildren && visible ? flattens(node, sublayers: sublayers) : nil
        let draw = {
            if flattened != nil {
                self.items.append(.pushLayer)
                if state.background & 0xFF == 0xFF { self.items.append(.quad(GPUIQuad(rect: rect, fill: state.background))) }
            }
            if let contents { self.image(contents, in: inner, rounded: false) }
            if let drawing = state.drawing { self.draw(drawing, in: inner) }
            if hasChildren { self.children(of: inner, sublayers: sublayers, flattened: flattened) }
        }
        if clips, !inner.space.clip.isEmpty {
            if !hasChildren, state.drawing == nil, let contents, image(contents, in: inner, rounded: true) {} else {
                scoped(.pushClip(rect, radii), .popClip, draw)
            }
        } else if !masks || !inner.space.clip.isEmpty {
            draw()
        }
        if masks { extent = outer }
        if visible, state.borderWidth > 0, state.border != 0 {
            let width = Float(state.borderWidth * node.space.scale)
            if hasBase, items.count == base, quad.rect == rect {
                quad.borderWidth = width
                quad.border = state.border
                items[base - 1] = .quad(quad)
            } else {
                items.append(.quad(GPUIQuad(rect: rect, radii: radii, borderWidth: width, border: state.border)))
            }
        }
        if items.count > first { statistics.drawn += 1 }
    }

    private func shadow(_ node: GPUIMirrorNode, into quad: inout GPUIQuad) {
        guard let (box, radii) = shadowBox(of: node), let drawn = drawnShadow(of: node) else { return }
        let reach = box.offsetBy(dx: CGFloat(drawn.x), dy: CGFloat(drawn.y)).insetBy(dx: -3 * CGFloat(drawn.blur), dy: -3 * CGFloat(drawn.blur))
        include(reach)
        guard reach.intersects(node.space.clip) else { return }
        if box == quad.rect, radii == quad.radii {
            quad.shadow = drawn
        } else {
            items.append(.quad(GPUIQuad(rect: box, radii: radii, shadow: drawn)))
        }
    }

    private func drawnShadow(of node: GPUIMirrorNode) -> GPUIShadow? {
        guard let shadow = node.state.shadow else { return nil }
        let tint = GPUIColor.faded(shadow.color, node.state.shadowOpacity)
        guard tint & 0xFF != 0 else { return nil }
        let scale = node.space.scale
        return GPUIShadow(x: Float(shadow.offset.width * scale), y: Float(shadow.offset.height * scale * (node.space.flipped ? 1 : -1)),
                          blur: Float(shadow.radius * scale), color: tint)
    }

    private func shadowBox(of node: GPUIMirrorNode) -> (CGRect, GPUIRadii)? {
        let state = node.state
        if let shadow = state.shadow, shadow.path != nil {
            guard let (rect, radius) = shadow.outline else { return nil }
            return (node.space.rect(rect), node.space.radii(radius, corners: CACornerMask(rawValue: 15), size: rect.size))
        }
        guard state.kind == .plain, !overflows(state), state.background & 0xFF == 0xFF || isOpaque(state) else { return nil }
        return (node.rect, node.radii)
    }

    private func castShadow(of node: GPUIMirrorNode, sublayers: [GPUILayerState]) -> GPUICastShadow? {
        let state = node.state
        guard state.shadowOpacity > 0, !state.masksToBounds, node.kind != .native, let shadow = drawnShadow(of: node), shadowBox(of: node) == nil else { return nil }
        if let path = state.shadow?.path, path.isEmpty { return nil }
        return GPUICastShadow(x: shadow.x, y: shadow.y, blur: min(512, shadow.blur), color: shadow.color, hidesContent: state.shadow?.path != nil)
    }

    private func overflows(_ state: GPUILayerState) -> Bool {
        if state.drawing != nil { return true }
        if let contents = state.contents, !contents.fills { return true }
        let area = state.geometry.bounds.insetBy(dx: -0.01, dy: -0.01)
        for child in children(of: state) {
            if child.isStale { child.read(in: self, delay: delay) }
            guard !child.isHidden, child.opacity > 0.001 else { continue }
            guard child.geometry.transformIsIdentity, area.contains(Self.frame(of: child)) || child.geometry.bounds.isEmpty,
                  child.shadow == nil || child.masksToBounds else { return true }
            if !child.masksToBounds, overflows(child) { return true }
        }
        return false
    }

    private func outline(of state: GPUILayerState, in space: GPUIMirrorSpace) -> CGRect {
        var area = space.rect(state.geometry.bounds)
        guard !state.masksToBounds else { return area }
        if let contents = state.contents, !contents.fills, let image = contents.image {
            let density = max(0.01, contents.scale)
            let natural = CGSize(width: CGFloat(image.width) / density, height: CGFloat(image.height) / density)
            if natural.width > 0, natural.height > 0 { area = area.union(space.rect(Self.placed(natural, contents.gravity, in: state.geometry.bounds))) }
        }
        if let drawing = state.drawing { area = area.union(space.rect(Self.placed(drawing.size, drawing.gravity, in: state.geometry.bounds))) }
        for child in children(of: state) {
            if child.isStale { child.read(in: self, delay: delay) }
            guard !child.isHidden, child.opacity > 0.001 else { continue }
            area = area.union(outline(of: child, in: space.child(child.geometry, of: state.geometry).space))
        }
        return area
    }

    private func contentsOverflow(_ node: GPUIMirrorNode) -> Bool {
        guard let area = overflow(of: node.state, in: node.bounds) else { return false }
        let target = node.space.rect(area)
        include(target)
        return target.intersects(node.space.clip)
    }

    private func overflow(of state: GPUILayerState, in bounds: CGRect) -> CGRect? {
        if let drawing = state.drawing { return Self.placed(drawing.size, drawing.gravity, in: bounds) }
        guard let contents = state.contents, !contents.fills, let image = contents.image else { return nil }
        let density = max(0.01, contents.scale)
        let natural = CGSize(width: CGFloat(image.width) * contents.rect.width / density, height: CGFloat(image.height) * contents.rect.height / density)
        guard natural.width > 0, natural.height > 0 else { return nil }
        return Self.placed(natural, contents.gravity, in: bounds)
    }

    private func draw(_ drawing: GPUILayerDrawing, in node: GPUIMirrorNode) {
        let target = node.space.rect(Self.placed(drawing.size, drawing.gravity, in: node.bounds))
        if let text = drawing.value as? GPUIText {
            emit(text, in: target, node.space.clip)
        } else if let scene = drawing.value as? GPUIFlatScene {
            let clip = node.space.clip.intersection(target)
            guard !clip.isEmpty else { return include(target) }
            var inner = node
            inner.space.clip = clip
            let draw = { for part in scene.parts { self.emit(part, of: inner, at: target.origin) } }
            let scale = node.space.scale
            guard scene.needsClip || target.width < scene.size.width * scale || target.height < scene.size.height * scale else { return draw() }
            include(target)
            if clip == node.space.clip { draw() } else { scoped(.pushClip(target, .zero), .popClip, draw) }
        }
    }

    private func emit(_ text: GPUIText, in target: CGRect, _ clip: CGRect) {
        guard !text.spots.isEmpty, target.width > 0, target.height > 0 else { return }
        include(target)
        guard target.intersects(clip) else { return }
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
            include(quad.rect)
            guard quad.rect.intersects(clip) else { return }
            quad.radii = quad.radii.scaled(by: Float(ratio))
            quad.borderWidth *= Float(ratio)
            items.append(.quad(quad))
        case let .image(image, rect, source, radius, opacity):
            let target = placed(rect)
            include(target)
            guard target.intersects(clip) else { return }
            guard let shown = resources.picture(image, in: node.layer) else {
                volatile += 1
                return
            }
            items.append(.image(GPUIImage(resource: shown.resource, rect: target, radii: GPUIRadii(all: radius * Float(ratio)), source: source, opacity: opacity)))
        case let .text(text, rect):
            emit(text, in: placed(rect), clip)
        case let .group(opacity, parts):
            grouped(opacity) { for part in parts { emit(part, of: node, at: origin) } }
        }
    }

    private func contents(of node: GPUIMirrorNode) -> GPUIMirrorResources.Shown? {
        guard let contents = node.state.contents else { return nil }
        let shown = resources.contents(contents, of: node.state)
        if shown == nil || node.state.pendingImage != nil || contents.isSurface { volatile += 1 }
        return shown
    }

    @discardableResult
    private func image(_ contents: GPUIMirrorResources.Shown, in node: GPUIMirrorNode, rounded: Bool) -> Bool {
        let bounds = node.bounds
        guard let placement = node.state.contents, bounds.size.width > 0, bounds.size.height > 0 else { return true }
        let flipped = node.space.flipped
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        func upright(_ value: CGRect) -> CGRect {
            flipped ? value : CGRect(x: value.origin.x, y: 1 - value.origin.y - value.size.height, width: value.size.width, height: value.size.height)
        }
        let part = placement.rect
        let source = part == unit ? unit : upright(part)
        let density = max(0.01, placement.scale)
        let natural = CGSize(width: contents.size.width * source.width / density, height: contents.size.height * source.height / density)
        guard natural.width > 0, natural.height > 0 else { return true }
        let center = placement.center
        let gravity = placement.gravity
        if center != unit, placement.fills {
            guard !rounded else { return false }
            slices(contents, source: source, natural: natural, center: upright(center), in: node)
            return true
        }
        let target = node.space.rect(placement.fills ? bounds : Self.placed(natural, gravity, in: bounds))
        return emit(contents, source: source, target: target, in: node, rounded: rounded)
    }

    static func placed(_ size: CGSize, _ gravity: LoomGravity, in bounds: CGRect) -> CGRect {
        var size = size
        if gravity == .aspect || gravity == .fill {
            let x = bounds.width / size.width, y = bounds.height / size.height
            let ratio = gravity == .aspect ? min(x, y) : max(x, y)
            size = CGSize(width: size.width * ratio, height: size.height * ratio)
        }
        var origin = CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2)
        switch gravity {
        case .left, .topLeft, .bottomLeft: origin.x = bounds.minX
        case .right, .topRight, .bottomRight: origin.x = bounds.maxX - size.width
        default: break
        }
        switch gravity {
        case .top, .topLeft, .topRight: origin.y = bounds.maxY - size.height
        case .bottom, .bottomLeft, .bottomRight: origin.y = bounds.minY
        default: break
        }
        return CGRect(origin: origin, size: size)
    }

    private func emit(_ contents: GPUIMirrorResources.Shown, source: CGRect, target: CGRect, in node: GPUIMirrorNode, rounded: Bool) -> Bool {
        var limits = CGRect(x: target.minX - source.minX / source.width * target.width, y: target.minY - source.minY / source.height * target.height,
                            width: target.width / source.width, height: target.height / source.height)
        limits = limits.intersection(target)
        let rect = node.rect
        if rounded { limits = limits.intersection(rect) }
        guard !limits.isNull, limits.width > 0, limits.height > 0 else { return true }
        include(limits)
        guard limits.intersects(node.space.clip) else { return true }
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
        isSnapped = true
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
