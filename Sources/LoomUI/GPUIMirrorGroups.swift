#if (DEBUG || LOOM_BENCH) && os(macOS)
import QuartzCore

struct LoomGroupReach {
    struct Member {
        weak var layer: LoomMotionLayer?
        let position: CGPoint
        let bounds: CGRect
        let transform: CATransform3D?
        let flipped: Bool
        let spill: CGRect?

        init(_ layer: LoomMotionLayer) {
            let transform = layer.transform
            self.layer = layer
            self.transform = CATransform3DIsIdentity(transform) ? nil : transform
            position = layer.position
            bounds = layer.bounds
            flipped = layer.isGeometryFlipped
            spill = Self.spill(of: layer, bounds: bounds)
        }

        var isUnchanged: Bool {
            guard let layer else { return true }
            guard layer.position == position, layer.bounds == bounds, layer.isGeometryFlipped == flipped else { return false }
            let current = layer.transform
            guard transform.map({ CATransform3DEqualToTransform($0, current) }) ?? CATransform3DIsIdentity(current) else { return false }
            return !GPUIMirror.contentsMaySpill(layer) && layer.modelShadowOpacity <= 0 || Self.spill(of: layer, bounds: bounds) == spill
        }

        private static func spill(of layer: LoomMotionLayer, bounds: CGRect) -> CGRect? {
            guard !layer.modelMasksToBounds else { return nil }
            let contents = GPUIMirror.overflow(of: layer, bounds: bounds)
            guard layer.modelShadowOpacity > 0 else { return contents }
            let radius = 3 * layer.shadowRadius, offset = layer.shadowOffset
            var area = contents.map(bounds.union) ?? bounds
            if let path = layer.shadowPath, !path.isEmpty { area = area.union(path.boundingBoxOfPath) }
            return area.union(area.offsetBy(dx: offset.width, dy: offset.height).insetBy(dx: -radius, dy: -radius))
        }
    }

    struct Loose {
        weak var layer: CALayer?
        let place: CGAffineTransform
        let moving: Bool
    }

    var area = CGRect.null
    var members: [Member] = []
    var loose: [Loose] = []

    var isUnchanged: Bool {
        for index in members.indices where !members[index].isUnchanged { return false }
        return true
    }
}

extension GPUIMirror {
    func groupStaysOutside(_ group: LoomMotionLayer, shown: CALayer, in space: GPUIMirrorSpace) -> Bool {
        guard delay == 0, space.projection == nil,
              shown === group && !group.modelHasSublayerTransform || CATransform3DIsIdentity(shown.sublayerTransform) else { return false }
        if let known = group.groupReach, !known.isUnchanged {
            group.groupChanged()
            return false
        }
        let reach = group.groupReach ?? measured(group)
        if !reach.area.isNull, space.rect(reach.area).insetBy(dx: -1, dy: -1).intersects(space.clip) { return false }
        for loose in reach.loose {
            guard let layer = loose.layer else { continue }
            var inner = space
            inner.local = loose.place.concatenating(space.local)
            guard staysOutside(layer, below: group, in: inner) else { return false }
            if loose.moving, (layer as? LoomMotionLayer)?.motionReach == .still { group.groupChanged() }
        }
        return true
    }

    private func staysOutside(_ layer: CALayer, below group: CALayer, in space: GPUIMirrorSpace) -> Bool {
        if layer.isHidden { return true }
        if layer.animationKeys() != nil {
            guard let own = layer as? LoomMotionLayer, Self.isShown(own, below: group), moves(own) else { return false }
            return staysOutside(own, of: own, in: space)
        }
        if layer.opacity <= 0.001 { return true }
        let kind = kind(of: layer)
        if kind == .backdrop { return true }
        guard kind == .plain || kind == .gradient || kind == .shape, layer.shadowOpacity <= 0 else { return false }
        let masks = layer.masksToBounds
        guard masks || layer.sublayers?.isEmpty ?? true else { return false }
        let bounds = layer.bounds
        let own = layer as? LoomMotionLayer
        let inner = space.child(layer, of: layer, bounds: bounds, anchor: own?.modelAnchorPoint, isTransform: false, sublayerTransformIsIdentity: true).space
        func misses(_ area: CGRect) -> Bool {
            let rect = inner.rect(area)
            return Self.isFinite(rect) && !rect.insetBy(dx: -1, dy: -1).intersects(space.clip)
        }
        var area = bounds
        if !masks {
            if own == nil, kind == .plain, let widest = Self.widestOverflow(of: layer, bounds: bounds), misses(widest) { return true }
            if let contents = Self.overflow(of: layer, shown: layer, bounds: bounds) { area = area.union(contents) }
            if let shape = layer as? CAShapeLayer, let path = shape.path, !path.isEmpty {
                let width = shape.lineWidth * max(1, shape.miterLimit)
                area = area.union(path.boundingBoxOfPath.insetBy(dx: -width, dy: -width))
            }
        }
        return misses(area)
    }

    static func widestOverflow(of layer: CALayer, bounds: CGRect) -> CGRect? {
        guard let contents = layer.contents else { return bounds }
        guard CFGetTypeID(contents as AnyObject) == CGImage.typeID else { return nil }
        let image = contents as! CGImage
        let part = layer.contentsRect, density = max(0.01, layer.contentsScale)
        let width = CGFloat(image.width) * part.width / density, height = CGFloat(image.height) * part.height / density
        guard width > 0, height > 0 else { return nil }
        let ratio = max(1, bounds.width / width, bounds.height / height)
        return bounds.insetBy(dx: -max(0, width * ratio - bounds.width), dy: -max(0, height * ratio - bounds.height))
    }

    private static func isShown(_ layer: CALayer, below group: CALayer) -> Bool {
        var current: CALayer? = layer
        while let layer = current, layer !== group {
            guard !layer.isHidden, layer.opacity > 0.001 else { return false }
            current = layer.superlayer
        }
        return current != nil
    }

    private static func isFinite(_ rect: CGRect) -> Bool {
        rect.origin.x.isFinite && rect.origin.y.isFinite && rect.size.width.isFinite && rect.size.height.isFinite
    }

    private func measured(_ group: LoomMotionLayer) -> LoomGroupReach {
        var reach = LoomGroupReach()
        measure(group, in: GPUIMirrorSpace(clip: .infinite), into: &reach)
        group.groupReach = reach
        return reach
    }

    private func measure(_ group: LoomMotionLayer, in space: GPUIMirrorSpace, into reach: inout LoomGroupReach) {
        for layer in group.sublayers ?? [] {
            let hidden = layer.isHidden || layer.opacity <= 0.001
            guard !hidden, let own = layer as? LoomMotionLayer, !moves(own), kind(of: own) == .plain,
                  CATransform3DIsAffine(own.transform), !own.modelHasSublayerTransform else {
                reach.loose.append(.init(layer: layer, place: space.local, moving: !hidden && layer.animationKeys() != nil))
                continue
            }
            let member = LoomGroupReach.Member(own)
            let area = member.spill.map(member.bounds.union) ?? member.bounds
            let place = space.child(own, of: group, bounds: member.bounds, anchor: own.modelAnchorPoint, isTransform: false, sublayerTransformIsIdentity: true).space
            let rect = place.rect(area)
            guard Self.isFinite(rect) else {
                reach.loose.append(.init(layer: layer, place: space.local, moving: false))
                continue
            }
            own.isWatched = true
            reach.members.append(member)
            reach.area = reach.area.union(rect)
            if !own.modelMasksToBounds { measure(own, in: place, into: &reach) }
        }
    }
}
#endif
