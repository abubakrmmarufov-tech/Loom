import Foundation
import LoomCore

extension LoomLayer {
    func noteMatchedMove() {
        guard animation(forKey: LoomNativeFollow.matchedPositionKey) != nil else { return }
        followStamps[LoomNativeFollow.matchedPositionKey] = LoomNativeFollow.stamp()
        followHub?.note(self)
    }

    func noteFollowable(_ role: LoomNativeFollow.Role, forKey key: String) {
        switch role {
        case .still:
            break
        case let .move(follows):
            guard declaresMove, follows else {
                if followStamps.removeValue(forKey: key) != nil { followHub?.note(self, move: true) }
                return
            }
            stampFollowable(key, move: true)
        case .motion:
            guard key != LoomGlassTouch.key, key != LoomView.pressScaleKey, !key.hasPrefix("loom.reveal.") else { return }
            stampFollowable(key, move: false)
        }
    }

    private func stampFollowable(_ key: String, move: Bool) {
        if followStamps.count > 8 { followStamps = followStamps.filter { self.animation(forKey: $0.key) != nil } }
        followStamps[key] = LoomNativeFollow.stamp()
        followHub?.note(self, move: move)
    }

    func forgetFollowable(forKey key: String) -> Bool {
        guard !followStamps.isEmpty, followStamps.removeValue(forKey: key) != nil else { return false }
        return animation(forKey: key) != nil
    }

    func forgetAllFollowable() -> Bool {
        guard !followStamps.isEmpty else { return false }
        let attached = followStamps.keys.contains { animation(forKey: $0) != nil }
        if followStamps.keys.contains(where: LoomNativeFollow.moveKeys.contains) { followHub?.note(self, move: true) }
        followStamps.removeAll()
        return attached
    }
}

extension ScrollLayer {
    func noteContentMotion() {
        contentStamp = LoomNativeFollow.stamp()
        followHub?.note(self)
    }
}

extension LoomView {
    static func drawsAppear(_ e: Element) -> Bool {
        guard let layer = e.renderObject as? LoomLayer, layer.animationKeys() != nil else { return false }
        return layer.animation(forKey: "appear") != nil || layer.animation(forKey: "appearOpacity") != nil
    }

    func noteFollowCandidate(_ id: ObjectIdentifier, _ control: LoomNativeControl) {
        guard control.followsAncestorMotion || control.followsAncestorOpacity else { return }
        renderer.followHub.active = true
        renderer.followHub.pending.insert(id)
    }

    func suppressFollow(_ id: ObjectIdentifier, for duration: Double) {
        guard duration > 0 else { return }
        followSuppressed[id] = LoomNativeFollow.now() + duration + 0.05
        renderer.followHub.pending.insert(id)
    }

    func leavesVisibly(_ host: LoomHost) -> Bool {
        guard let view = host.appKitView else { return false }
        if view.superview === self { return true }
        if let raised = view.superview as? LoomRaisedView, raised.owner === self { return true }
        guard let document = view.superview as? LoomMediaScrollContainer.Document, let container = document.superview as? LoomMediaScrollContainer else { return false }
        return view.frame.offsetBy(dx: document.frame.minX, dy: document.frame.minY).intersects(container.bounds)
    }

    func dropFollowMirrors(_ host: LoomHost, live: Set<ObjectIdentifier>) {
        guard let layer = host.appKitView?.layer, followedTargets.contains(layer),
              !natives.contains(where: { live.contains($0.key) && $0.value.view === host }) else { return }
        followedTargets.apply(LoomFollowedAnimations(), to: layer, ownsFilters: layer is LoomLayer)
    }

    func followStaticOpacity(_ control: LoomNativeControl, _ e: Element, _ container: LoomMediaScrollContainer?) {
        let view = control.view
        if view.layer == nil { view.wantsLayer = true }
        guard runtime.hasOpacity else {
            followedOpacity.reset(view)
            return
        }
        var product: Float = 1
        var x: Element? = e
        while let y = x {
            if let container, y.kind == .scroll, mediaContainers[ObjectIdentifier(y)] === container { break }
            product *= Float(y.style.opacity)
            x = y.parent
        }
        followedOpacity.apply(product, to: view)
    }

    private func touches(_ e: Element, _ dirty: Set<ObjectIdentifier>) -> Bool {
        var x: Element? = e
        while let y = x {
            if let layer = y.renderObject as? LoomLayer, dirty.contains(ObjectIdentifier(layer)) { return true }
            x = y.parent
        }
        return false
    }

    private struct SharedMove {
        let space: ObjectIdentifier
        let position: UInt64?
        let bounds: UInt64?
        let key: String
        let animations: LoomFollowedAnimations
    }

    func syncNativeMotion() {
        let hub = renderer.followHub
        guard !natives.isEmpty else {
            hub.deactivate()
            return
        }
        if !renderer.raised.isEmpty { hub.active = true }
        guard hub.hasWork else { return }
        hub.walks += 1
        var dirty = Set<ObjectIdentifier>()
        var pending = Set<ObjectIdentifier>()
        swap(&dirty, &hub.dirty)
        swap(&pending, &hub.pending)
        let now = LoomNativeFollow.now()
        var processed: [ObjectIdentifier: Int] = [:]
        var shared: [ObjectIdentifier: SharedMove] = [:]
        for (id, control) in natives {
            guard let e = renderer.controls[id], e.kind == .media, let superview = control.view.superview else { continue }
            let document = superview as? LoomMediaScrollContainer.Document
            guard superview === self || document != nil else { continue }
            if !pending.contains(id) {
                let mirrored = control.view.layer.map { followedTargets.contains($0) } ?? false
                    || (document?.superview?.layer).map { followedTargets.contains($0) } ?? false
                guard mirrored || (!dirty.isEmpty && touches(e, dirty)) else { continue }
                hub.dirtyWalks += 1
            }
            let opacity = control.followsAncestorOpacity
            let motion = control.followsAncestorMotion
            let framed = control is LoomHostFramedControl
            guard motion || opacity || !framed else { continue }
            let pressed = !pressedGlass.isEmpty && pressedGlass(over: e) != nil
            var transforms = motion && !pressed
            var moves = !framed && !pressed
            var ownOnly = false
            if let until = followSuppressed[id] {
                if until > now {
                    ownOnly = transforms
                    transforms = false
                    moves = false
                } else {
                    followSuppressed[id] = nil
                }
            }
            let paths = transforms ? (opacity ? LoomNativeFollow.layerPaths : LoomNativeFollow.nativeMotionPaths) : (opacity ? LoomNativeFollow.opacityPaths : LoomNativeFollow.none)
            var appearing: Element?
            if runtime.hasTransitions, document == nil || (opacity && LoomView.drawsAppear(e)) {
                var x: Element? = e
                while let y = x, appearing == nil {
                    let transition = y.style.transition
                    if !transition.isEmpty && transition.contains("|") { appearing = y }
                    x = y.parent
                }
            }
            var stop: ObjectIdentifier?
            if let container = document?.superview as? LoomMediaScrollContainer {
                var x = e.parent
                while let y = x {
                    if y.kind == .scroll, mediaContainers[ObjectIdentifier(y)] === container {
                        stop = ObjectIdentifier(y)
                        break
                    }
                    x = y.parent
                }
                guard let stop, let scroll = x else { continue }
                let want = (transforms ? 1 : 0) | (opacity ? 2 : 0) | (moves ? 4 : 0)
                let seen = processed[stop] ?? 0
                if seen & want != want, let containerLayer = container.layer, let space = containerLayer.superlayer ?? container.superview?.layer {
                    let union = seen | want
                    processed[stop] = union
                    let unionTransforms = union & 1 != 0, unionOpacity = union & 2 != 0, unionMoves = union & 4 != 0
                    let unionPaths = unionTransforms ? (unionOpacity ? LoomNativeFollow.layerPaths : LoomNativeFollow.nativeMotionPaths) : (unionOpacity ? LoomNativeFollow.opacityPaths : LoomNativeFollow.none)
                    let outer = followedMotion(shared: &shared, from: scroll, until: nil, target: LoomFollowTarget(layer: containerLayer, space: space), own: nil, appearing: nil, ownContent: scroll, paths: unionPaths, transforms: unionTransforms, opacity: unionOpacity, moves: unionMoves)
                    followedTargets.apply(outer.animations, to: containerLayer, ownsFilters: containerLayer is LoomLayer)
                    if unionOpacity {
                        var previous = container.followedOpacity
                        LoomFollowedOpacity.apply(outer.opacity, to: containerLayer, previous: &previous)
                        container.followedOpacity = previous
                    }
                }
            }
            if control.view.layer == nil, motion || opacity { control.view.wantsLayer = true }
            guard let layer = control.view.layer, let space = layer.superlayer ?? superview.layer else { continue }
            let target = LoomFollowTarget(layer: layer, space: space)
            let followed = followedMotion(shared: &shared, from: e, until: stop, target: target, own: e, appearing: appearing, ownContent: nil, paths: pressed ? LoomNativeFollow.none : paths, transforms: transforms, opacity: opacity, moves: moves)
            var animations = followed.animations
            if ownOnly, let parent = e.parent {
                let own = followedMotion(shared: &shared, from: e, until: ObjectIdentifier(parent), target: target, own: e, appearing: appearing, ownContent: nil, paths: LoomNativeFollow.nativeMotionPaths, transforms: true, opacity: false, moves: false)
                animations.merge(own.animations)
            }
            followedTargets.apply(animations, to: layer, ownsFilters: layer is LoomLayer)
            if let owners = clipOwners[id], !owners.isEmpty {
                let motionPaths = pressed || !transforms ? LoomNativeFollow.none : LoomNativeFollow.transformPaths
                var inner = LoomFollowedAnimations()
                var mask = layer.mask
                for owner in owners {
                    guard let current = mask, current.name == LoomNativeFollow.clipMaskName else { break }
                    let below = followedMotion(shared: &shared, from: e, until: owner, target: target, own: e, appearing: appearing, ownContent: nil, paths: motionPaths, transforms: transforms, opacity: false, moves: moves).animations
                    followedTargets.apply(below.excluding(inner).countered(flipped: layer.isGeometryFlipped), to: current, ownsFilters: current is LoomLayer)
                    inner = below
                    mask = current.mask
                }
            }
            if opacity { followedOpacity.apply(followed.opacity, to: control.view) }
        }
        if !renderer.raised.isEmpty { syncRaisedMotion(dirty: dirty) }
    }

    private func syncRaisedMotion(dirty: Set<ObjectIdentifier>) {
        var shared: [ObjectIdentifier: SharedMove] = [:]
        for anchor in renderer.raised.values {
            guard let e = anchor.element, e.rendered, let parent = e.parent else { continue }
            let target: LoomFollowTarget
            var stop: ObjectIdentifier?
            if anchor.inScroll {
                guard let scrollSpace = anchor.space else { continue }
                target = LoomFollowTarget(layer: anchor.layer, space: scrollSpace)
                var x: Element? = parent
                while let y = x {
                    if let scroll = y.renderObject as? ScrollLayer, scroll.content === scrollSpace {
                        stop = ObjectIdentifier(y)
                        break
                    }
                    x = y.parent
                }
                guard stop != nil else { continue }
            } else {
                target = LoomFollowTarget(layer: anchor.layer, space: renderer.root)
            }
            guard followedTargets.contains(anchor.layer) || touches(parent, dirty) else { continue }
            let followed = followedMotion(shared: &shared, from: parent, until: stop, target: target, own: nil, appearing: nil, ownContent: nil,
                                          paths: LoomNativeFollow.transformPaths, transforms: true, opacity: false, moves: true)
            followedTargets.apply(followed.animations, to: anchor.layer, ownsFilters: anchor.layer is LoomLayer)
        }
    }

    private func skipsAppear(_ key: String, _ element: Element, _ own: Element?, _ appearing: Element?) -> Bool {
        (key == "appear" || key == "appearOpacity") && (element === own || element === appearing)
    }

    private func followedMotion(shared: inout [ObjectIdentifier: SharedMove], from start: Element, until stop: ObjectIdentifier?, target: LoomFollowTarget, own: Element?, appearing: Element?, ownContent: Element?, paths: Set<String>, transforms: Bool, opacity: Bool, moves: Bool = false) -> (animations: LoomFollowedAnimations, opacity: Float) {
        let readsOpacity = opacity && runtime.hasOpacity
        var staticOpacity: Float = 1
        var animatedOpacity: Float = 1
        var animatedLayer: ObjectIdentifier?
        var hasStamps = false
        var x: Element? = start
        while let element = x {
            if let stop, ObjectIdentifier(element) == stop { break }
            x = element.parent
            let level = readsOpacity ? Float(element.style.opacity) : 1
            guard let source = element.renderObject as? LoomLayer else {
                staticOpacity *= level
                continue
            }
            if !source.followStamps.isEmpty { hasStamps = true }
            if let scroll = source as? ScrollLayer, scroll.mirror == nil, scroll.contentStamp.serial != 0 { hasStamps = true }
            if opacity, animatedLayer == nil, !source.followStamps.isEmpty, animatesOpacity(source, element, own, appearing) {
                animatedLayer = ObjectIdentifier(source)
                animatedOpacity = level
            } else {
                staticOpacity *= level
            }
        }
        guard hasStamps, !paths.isEmpty || moves else { return (LoomFollowedAnimations(), staticOpacity * animatedOpacity) }
        var desired = LoomFollowedAnimations()
        x = start
        while let element = x {
            if let stop, ObjectIdentifier(element) == stop { break }
            x = element.parent
            guard let source = element.renderObject as? LoomLayer else { continue }
            var tag: String?
            for (key, stamp) in source.followStamps where !skipsAppear(key, element, own, appearing) {
                let moving = LoomNativeFollow.moveKeys.contains(key)
                if moving && !moves { continue }
                guard let animation = source.animation(forKey: key), moving || key == LoomNativeFollow.matchedPositionKey || LoomNativeFollow.isFollowable(animation, paths: LoomNativeFollow.layerPaths, repeating: element === own) else { continue }
                if LoomNativeFollow.animatesOpacity(animation), animatedLayer != ObjectIdentifier(source) { continue }
                let mirrors: LoomFollowedAnimations
                var share = false
                if moving {
                    let id = ObjectIdentifier(source)
                    let positionStamp = source.followStamps["position"]
                    let boundsStamp = source.followStamps["bounds"]
                    let timing = positionStamp ?? stamp
                    if element !== own, let cached = shared[id], cached.space == ObjectIdentifier(target.space),
                       cached.position == positionStamp?.serial, cached.bounds == boundsStamp?.serial,
                       !timing.isLate {
                        if cached.key == key { desired.merge(cached.animations) }
                        continue
                    }
                    let position = key == "position" ? animation : positionStamp.flatMap { _ in source.animation(forKey: "position") }
                    if key == "bounds", position != nil { continue }
                    let bounds = key == "bounds" ? animation : boundsStamp.flatMap { _ in source.animation(forKey: "bounds") }
                    mirrors = LoomNativeFollow.moveMirrors(position: position, bounds: bounds, source: source, target: target, stamp: timing, aboutCenter: element === own)
                    share = element !== own && (position?.beginTime ?? 0) == 0 && (bounds?.beginTime ?? 0) == 0 && !timing.isLate
                } else if key == LoomNativeFollow.matchedPositionKey {
                    guard transforms else { continue }
                    mirrors = LoomNativeFollow.matchedMirrors(position: animation, size: source.animation(forKey: LoomNativeFollow.matchedSizeKey), source: source, target: target, stamp: stamp)
                } else {
                    mirrors = LoomNativeFollow.mirrors(of: animation, from: source, to: target, stamp: stamp, paths: paths, opacityFactor: staticOpacity, repeating: element === own)
                }
                guard !mirrors.isEmpty else { continue }
                let name = tag ?? String(UInt(bitPattern: ObjectIdentifier(source).hashValue), radix: 36)
                tag = name
                let prefix = "\(LoomNativeFollow.keyPrefix)\(name).\(key).\(stamp.serial)"
                let named = mirrors.prefixed(prefix)
                if share {
                    shared[ObjectIdentifier(source)] = SharedMove(space: ObjectIdentifier(target.space), position: source.followStamps["position"]?.serial, bounds: source.followStamps["bounds"]?.serial, key: key, animations: named)
                }
                desired.merge(named)
            }
            guard transforms, let scroll = source as? ScrollLayer, scroll.mirror == nil, element !== ownContent else { continue }
            for key in scroll.content.animationKeys() ?? [] where key.hasPrefix(LoomRevealMotion.key) {
                guard let animation = scroll.content.animation(forKey: key) else { continue }
                let name = tag ?? String(UInt(bitPattern: ObjectIdentifier(source).hashValue), radix: 36)
                tag = name
                let prefix = "\(LoomNativeFollow.keyPrefix)\(name).content.\(key).\(scroll.contentStamp.serial)"
                desired.merge(LoomNativeFollow.mirrors(of: animation, from: scroll.content, to: target, stamp: scroll.contentStamp, paths: LoomNativeFollow.contentPaths, opacityFactor: staticOpacity).prefixed(prefix))
            }
        }
        return (desired, staticOpacity * animatedOpacity)
    }

    private func animatesOpacity(_ source: LoomLayer, _ element: Element, _ own: Element?, _ appearing: Element?) -> Bool {
        for (key, _) in source.followStamps where !skipsAppear(key, element, own, appearing) {
            if let animation = source.animation(forKey: key), LoomNativeFollow.isFollowable(animation, paths: LoomNativeFollow.layerPaths, repeating: element === own), LoomNativeFollow.animatesOpacity(animation) { return true }
        }
        return false
    }
}

extension LoomView {
    static let pressFollowKey = "loom.pressFollow"

    func followPress(of pressed: Element, layer host: LoomHostLayer) {
        guard !natives.isEmpty, let source = host.appKitLayer, source.animation(forKey: LoomView.pressScaleKey) != nil else { return }
        for (id, control) in natives where control.followsAncestorMotion {
            guard let e = renderer.controls[id], e.kind == .media, LoomView.descends(e, from: pressed), let superview = control.view.superview,
                  superview === self || superview is LoomMediaScrollContainer.Document else { continue }
            if control.view.layer == nil { control.view.wantsLayer = true }
            guard let layer = control.view.layer, let space = layer.superlayer ?? superview.layer else { continue }
            LoomNativeFollow.followPress(LoomView.pressScaleKey, from: source, on: LoomFollowTarget(layer: layer, space: space), mirrorKey: LoomView.pressFollowKey)
        }
    }

    static func descends(_ e: Element, from ancestor: Element) -> Bool {
        var x: Element? = e.parent
        while let y = x {
            if y === ancestor { return true }
            x = y.parent
        }
        return false
    }

    func hasStaticScale(from start: Element) -> Bool {
        var x: Element? = start
        while let element = x {
            let style = element.style
            if style.scale != 1 || style.scaleX != 1 || style.scaleY != 1 { return true }
            x = element.parent
        }
        return false
    }

    func mediaContainerFrame(_ scroll: Element) -> CGRect {
        if nativesFollowAncestorScale, hasStaticScale(from: scroll) { return unposedFrameInRoot(scroll) }
        return renderer.layerFrame(scroll, in: renderer.root) ?? .zero
    }

    func applyContainerScale(_ container: LoomMediaScrollContainer, scroll: Element) {
        if nativesFollowAncestorScale { applyStaticScale(hasStaticScale(from: scroll) ? scroll : nil, to: container) }
    }

    func applyStaticScale(_ start: Element?, to host: LoomHost) {
        guard let layer = host.appKitView?.layer else { return }
        var scale = LoomFollowScale()
        if let space = layer.superlayer {
            let target = LoomFollowTarget(layer: layer, space: space)
            var x = start
            while let element = x {
                x = element.parent
                let style = element.style
                let sx = style.scale * style.scaleX, sy = style.scale * style.scaleY
                guard sx != 1 || sy != 1, let source = element.renderObject as? LoomLayer, let geometry = LoomNativeFollow.Geometry(source: source, target: target) else { continue }
                scale.add(x: sx, y: sy, geometry: geometry)
            }
        }
        scale.apply(to: layer)
    }
}
