import AppKit
import LoomCore
import LoomCoreAnimation

package struct LoomFollowStamp {
    package static let none = LoomFollowStamp(serial: 0, at: 0)

    package let serial: UInt64
    package let at: CFTimeInterval

    package var isLate: Bool { CACurrentMediaTime() - at > LoomNativeFollow.lateAge }
}

package struct LoomFollowTarget {
    package let layer: CALayer
    package let space: CALayer

    package init(layer: CALayer, space: CALayer) {
        self.layer = layer
        self.space = space
    }
}

package struct LoomFollowedAnimations {
    fileprivate var tracks: [String: CAAnimation] = [:]

    package init() {}

    fileprivate init(_ tracks: [String: CAAnimation]) { self.tracks = tracks }

    package var isEmpty: Bool { tracks.isEmpty }

    package mutating func merge(_ other: LoomFollowedAnimations) {
        guard !tracks.isEmpty else {
            tracks = other.tracks
            return
        }
        for (key, animation) in other.tracks { tracks[key] = animation }
    }

    package func prefixed(_ prefix: String) -> LoomFollowedAnimations {
        var named: [String: CAAnimation] = [:]
        for (suffix, animation) in tracks { named[prefix + suffix] = animation }
        return LoomFollowedAnimations(named)
    }

    package func excluding(_ other: LoomFollowedAnimations) -> LoomFollowedAnimations {
        LoomFollowedAnimations(tracks.filter { other.tracks[$0.key] == nil })
    }

    package func countered(flipped: Bool) -> LoomFollowedAnimations {
        LoomFollowedAnimations(LoomNativeFollow.counterTranslations(tracks, flipped: flipped))
    }
}

package final class LoomFollowTargets {
    private let tracked = NSHashTable<CALayer>.weakObjects()

    package init() {}

    package func contains(_ layer: CALayer) -> Bool { tracked.contains(layer) }

    package func apply(_ animations: LoomFollowedAnimations, to layer: CALayer, ownsFilters: Bool) {
        LoomNativeFollow.apply(animations.tracks, to: layer, tracked: tracked, ownsFilters: ownsFilters)
    }

    package func release(_ layer: CALayer, ownsFilters: Bool) {
        apply(LoomFollowedAnimations(), to: layer, ownsFilters: ownsFilters)
        tracked.remove(layer)
    }
}

package final class LoomFollowedOpacity {
    private let values = NSMapTable<NSView, NSNumber>(keyOptions: .weakMemory, valueOptions: .strongMemory)

    package init() {}

    package func apply(_ value: Float, to view: NSView) {
        guard let layer = view.layer else { return }
        var previous = values.object(forKey: view)?.floatValue
        Self.apply(value, to: layer, previous: &previous)
        if let previous { values.setObject(NSNumber(value: previous), forKey: view) } else { values.removeObject(forKey: view) }
    }

    package func reset(_ view: NSView) {
        guard values.object(forKey: view) != nil else { return }
        values.removeObject(forKey: view)
        guard let layer = view.layer, layer.opacity != 1 else { return }
        Self.set(1, on: layer)
    }

    package func forget(_ view: NSView) { values.removeObject(forKey: view) }

    package static func apply(_ value: Float, to layer: CALayer, previous: inout Float?) {
        guard value != 1 || previous != nil else { return }
        if layer.opacity != value { set(value, on: layer) }
        previous = value == 1 ? nil : value
    }

    private static func set(_ value: Float, on layer: CALayer) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = value
        CATransaction.commit()
    }
}

package struct LoomFollowScale {
    private var transform = CATransform3DIdentity

    package init() {}

    package mutating func add(x: CGFloat, y: CGFloat, geometry: LoomNativeFollow.Geometry) {
        transform = CATransform3DConcat(transform, geometry.relative(CATransform3DMakeScale(x, y, 1)))
    }

    package func apply(to layer: CALayer) {
        guard !CATransform3DEqualToTransform(layer.transform, transform) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = transform
        CATransaction.commit()
    }
}

package final class LoomFollowHub {
    package init() {}

    package var active = false
    package var dirty = Set<ObjectIdentifier>()
    package var pending = Set<ObjectIdentifier>()
    package var walks = 0
    package var dirtyWalks = 0

    package var hasWork: Bool { !dirty.isEmpty || !pending.isEmpty }

    package func deactivate() {
        active = false
        dirty.removeAll()
        pending.removeAll()
    }

    package func note(_ layer: CALayer, move: Bool = false) {
        guard active || move else { return }
        dirty.insert(ObjectIdentifier(layer))
    }
}

package enum LoomNativeFollow {
    package enum Role {
        case still
        case motion
        case move(follows: Bool)
    }

    private static var serial: UInt64 = 0
    package static let keyPrefix = "loom.follow."
    package static let transformPaths: Set<String> = ["transform", "transform.translation.x", "transform.translation.y", "transform.scale", "transform.scale.x", "transform.scale.y"]
    static let rotationPaths: Set<String> = ["transform.rotation.z", "transform.rotation"]
    package static let nativeMotionPaths: Set<String> = transformPaths.union(rotationPaths).union([LoomBlur.keyPath])
    package static let layerPaths: Set<String> = nativeMotionPaths.union(["opacity"])
    package static let opacityPaths: Set<String> = ["opacity"]
    package static let contentPaths: Set<String> = ["position", "position.x", "position.y"]
    package static let none: Set<String> = []
    package static let matchedPositionKey = "loom.matched.position"
    package static let moveKeys: Set<String> = ["position", "bounds"]
    package static let matchedSizeKey = "loom.matched.size"
    static let lateAge: CFTimeInterval = 0.02

    package static func stamp() -> LoomFollowStamp {
        serial &+= 1
        return LoomFollowStamp(serial: serial, at: CACurrentMediaTime())
    }

    package static func now() -> CFTimeInterval { CACurrentMediaTime() }

    package static func role(of animation: CAAnimation, forKey key: String) -> Role {
        if moveKeys.contains(key) { return .move(follows: animation.isRemovedOnCompletion && moveStep(animation) != nil) }
        return isFollowable(animation, paths: layerPaths, repeating: true) ? .motion : .still
    }

    package static func isFollowable(_ animation: CAAnimation, paths: Set<String>, repeating: Bool = false) -> Bool {
        if let group = animation as? CAAnimationGroup { return group.animations?.contains { isFollowable($0, paths: paths, repeating: repeating) } ?? false }
        guard let property = animation as? CAPropertyAnimation, let path = property.keyPath, paths.contains(path) else { return false }
        return repeating || (animation.repeatCount <= 1 && animation.isRemovedOnCompletion)
    }

    package static let clipMaskName = "loom.clip"

    fileprivate static func counterTranslations(_ animations: [String: CAAnimation], flipped: Bool) -> [String: CAAnimation] {
        let ySign: Double = flipped ? 1 : -1
        var result: [String: CAAnimation] = [:]
        for (key, animation) in animations {
            guard let property = animation as? CAPropertyAnimation, property.isAdditive, let keyPath = property.keyPath,
                  let basic = property.copy() as? CABasicAnimation else { continue }
            let countered: Bool
            switch keyPath {
            case "position.x": countered = negatePosition(basic, sign: -1)
            case "position.y": countered = negatePosition(basic, sign: ySign)
            case "transform": countered = negateTranslation(basic, ySign: ySign)
            default: countered = false
            }
            if countered { result[key] = basic }
        }
        return result
    }

    private static func negatePosition(_ animation: CABasicAnimation, sign: Double) -> Bool {
        guard let from = animation.fromValue as? NSNumber, let to = animation.toValue as? NSNumber else { return false }
        animation.fromValue = NSNumber(value: sign * from.doubleValue)
        animation.toValue = NSNumber(value: sign * to.doubleValue)
        return true
    }

    private static func negateTranslation(_ animation: CABasicAnimation, ySign: Double) -> Bool {
        guard var from = (animation.fromValue as? NSValue)?.caTransform3DValue, var to = (animation.toValue as? NSValue)?.caTransform3DValue,
              isTranslation(from), isTranslation(to) else { return false }
        from.m41 = -from.m41
        to.m41 = -to.m41
        from.m42 *= CGFloat(ySign)
        to.m42 *= CGFloat(ySign)
        animation.fromValue = NSValue(caTransform3D: from)
        animation.toValue = NSValue(caTransform3D: to)
        return true
    }

    private static func isTranslation(_ t: CATransform3D) -> Bool {
        t.m11 == 1 && t.m22 == 1 && t.m33 == 1 && t.m44 == 1 && t.m43 == 0 && t.m12 == 0 && t.m13 == 0 && t.m14 == 0 && t.m21 == 0 && t.m23 == 0 && t.m24 == 0 && t.m31 == 0 && t.m32 == 0 && t.m34 == 0
    }

    private static func blurs(_ animation: CAAnimation) -> Bool {
        if let group = animation as? CAAnimationGroup { return group.animations?.contains(where: blurs) ?? false }
        return (animation as? CAPropertyAnimation)?.keyPath == LoomBlur.keyPath
    }

    private static let followedBlurName = "loom.follow.blur"

    private static func followBlur(_ desired: [String: CAAnimation], on target: CALayer) {
        let wants = desired.values.contains(where: blurs)
        let installed = target.filters?.contains { ($0 as? NSObject)?.value(forKey: "name") as? String == "gaussianBlur" } ?? false
        if wants, !installed {
            target.filters = (target.filters ?? []) + [LoomBlur.filter(0)]
            target.setValue(true, forKey: followedBlurName)
        } else if !wants, installed, target.value(forKey: followedBlurName) as? Bool == true {
            target.filters = target.filters?.filter { ($0 as? NSObject)?.value(forKey: "name") as? String != "gaussianBlur" }
            target.setValue(nil, forKey: followedBlurName)
        }
    }

    fileprivate static func apply(_ desired: [String: CAAnimation], to target: CALayer, tracked: NSHashTable<CALayer>, ownsFilters: Bool) {
        if !ownsFilters, desired.isEmpty ? target.value(forKey: followedBlurName) != nil : true { followBlur(desired, on: target) }
        if desired.isEmpty {
            guard tracked.contains(target) else { return }
            tracked.remove(target)
        } else {
            tracked.add(target)
        }
        for key in target.animationKeys() ?? [] where key.hasPrefix(keyPrefix) && desired[key] == nil {
            target.removeAnimation(forKey: key)
        }
        for (key, animation) in desired where target.animation(forKey: key) == nil {
            target.add(animation, forKey: key)
        }
    }

    package struct Geometry {
        let sx: CGFloat
        let sy: CGFloat
        let pivot: CGPoint

        package init?(source: CALayer, target: LoomFollowTarget) {
            self.init(source: source, target: target.layer, space: target.space)
        }

        init?(source: CALayer, target: CALayer, space: CALayer) {
            guard let from = source.superlayer else { return nil }
            let origin = space.convert(CGPoint.zero, from: from)
            let x = space.convert(CGPoint(x: 1, y: 0), from: from)
            let y = space.convert(CGPoint(x: 0, y: 1), from: from)
            let center = space.convert(source.position, from: from)
            sx = x.x - origin.x
            sy = y.y - origin.y
            pivot = CGPoint(x: center.x - target.position.x, y: center.y - target.position.y)
        }

        func relative(_ t: CATransform3D) -> CATransform3D {
            var m = t
            m.m41 *= sx
            m.m42 *= sy
            return CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-pivot.x, -pivot.y, 0), m), CATransform3DMakeTranslation(pivot.x, pivot.y, 0))
        }
    }

    package static func matchedMirrors(position: CAAnimation, size: CAAnimation?, source: CALayer, target: LoomFollowTarget, stamp: LoomFollowStamp) -> LoomFollowedAnimations {
        LoomFollowedAnimations(matchedTracks(position: position, size: size, source: source, target: target.layer, space: target.space, stamp: stamp))
    }

    private static func matchedTracks(position: CAAnimation, size: CAAnimation?, source: CALayer, target: CALayer, space: CALayer, stamp: LoomFollowStamp) -> [String: CAAnimation] {
        guard let basic = position as? CABasicAnimation, !basic.isAdditive, let from = (basic.fromValue as? NSValue)?.pointValue,
              let g = Geometry(source: source, target: target, space: space) else { return [:] }
        let endSize = source.bounds.size
        let startSize = ((size as? CABasicAnimation)?.fromValue as? NSValue)?.sizeValue ?? endSize
        let anchor = source.anchorPoint
        let dx = ((from.x - source.position.x) - (startSize.width - endSize.width) * anchor.x) * g.sx
        let dy = ((from.y - source.position.y) - (startSize.height - endSize.height) * anchor.y) * g.sy
        var result: [String: CAAnimation] = [:]
        for (suffix, path, delta) in [(".x", "position.x", dx), (".y", "position.y", dy)] where abs(delta) >= 0.01 {
            guard let axis = basic.copy() as? CABasicAnimation else { continue }
            axis.keyPath = path
            axis.fromValue = NSNumber(value: Double(delta))
            axis.toValue = NSNumber(value: 0)
            axis.byValue = nil
            axis.isAdditive = true
            result[suffix] = retimed(axis, original: basic, source: source, target: target, stamp: stamp)
        }
        return result
    }

    package static func moveStep(_ animation: CAAnimation?) -> CABasicAnimation? {
        if let group = animation as? CAAnimationGroup {
            guard let only = group.animations, only.count == 1 else { return nil }
            return moveStep(only[0])
        }
        guard let basic = animation as? CABasicAnimation, !basic.isAdditive, basic.fromValue != nil else { return nil }
        return basic
    }

    package static func moveMirrors(position: CAAnimation?, bounds: CAAnimation?, source: CALayer, target: LoomFollowTarget, stamp: LoomFollowStamp, aboutCenter: Bool) -> LoomFollowedAnimations {
        LoomFollowedAnimations(moveTracks(position: position, bounds: bounds, source: source, target: target.layer, space: target.space, stamp: stamp, aboutCenter: aboutCenter))
    }

    private static func moveTracks(position: CAAnimation?, bounds: CAAnimation?, source: CALayer, target: CALayer, space: CALayer, stamp: LoomFollowStamp, aboutCenter: Bool) -> [String: CAAnimation] {
        let moved = moveStep(position)
        let sized = moveStep(bounds)
        guard let original = moved != nil ? position : bounds, let step = moved ?? sized,
              let g = Geometry(source: source, target: target, space: space) else { return [:] }
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        if let moved {
            guard let from = (moved.fromValue as? NSValue)?.pointValue else { return [:] }
            let to = (moved.toValue as? NSValue)?.pointValue ?? source.position
            dx += from.x - to.x
            dy += from.y - to.y
        }
        if let sized, let from = (sized.fromValue as? NSValue)?.rectValue {
            let to = (sized.toValue as? NSValue)?.rectValue ?? source.bounds
            let pivot = aboutCenter ? CGPoint(x: source.anchorPoint.x - 0.5, y: source.anchorPoint.y - 0.5) : source.anchorPoint
            dx -= (from.width - to.width) * pivot.x + (from.minX - to.minX)
            dy -= (from.height - to.height) * pivot.y + (from.minY - to.minY)
        }
        var result: [String: CAAnimation] = [:]
        for (suffix, path, delta) in [(".x", "position.x", dx * g.sx), (".y", "position.y", dy * g.sy)] where abs(delta) >= 0.01 {
            guard let axis = step.copy() as? CABasicAnimation else { continue }
            axis.keyPath = path
            axis.fromValue = NSNumber(value: Double(delta))
            axis.toValue = NSNumber(value: 0)
            axis.byValue = nil
            axis.isAdditive = true
            axis.delegate = nil
            var mirror: CAAnimation = axis
            if let group = original as? CAAnimationGroup, let wrapper = group.copy() as? CAAnimationGroup {
                wrapper.animations = [axis]
                mirror = wrapper
            }
            result[suffix] = retimed(mirror, original: original, source: source, target: target, stamp: stamp)
        }
        return result
    }

    package static func followPress(_ key: String, from source: CALayer, on target: LoomFollowTarget, mirrorKey: String) {
        guard let animation = source.animation(forKey: key), let mirror = pressMirror(animation, source: source, target: target.layer, space: target.space) else { return }
        target.layer.add(mirror, forKey: mirrorKey)
    }

    private static func pressMirror(_ animation: CAAnimation, source: CALayer, target: CALayer, space: CALayer) -> CAAnimation? {
        guard let basic = animation as? CABasicAnimation, basic.keyPath == "transform.scale",
              let from = (basic.fromValue as? NSNumber).map({ CGFloat($0.doubleValue) }), let to = (basic.toValue as? NSNumber).map({ CGFloat($0.doubleValue) }),
              let geometry = Geometry(source: source, target: target, space: space), let copy = basic.copy() as? CABasicAnimation else { return nil }
        copy.keyPath = "transform"
        copy.fromValue = NSValue(caTransform3D: geometry.relative(CATransform3DMakeScale(from, from, 1)))
        copy.toValue = NSValue(caTransform3D: geometry.relative(CATransform3DMakeScale(to, to, 1)))
        copy.byValue = nil
        copy.isAdditive = true
        copy.delegate = nil
        return copy
    }

    package static func animatesOpacity(_ animation: CAAnimation) -> Bool {
        if let group = animation as? CAAnimationGroup { return group.animations?.contains(where: animatesOpacity) ?? false }
        return (animation as? CAPropertyAnimation)?.keyPath == "opacity"
    }

    package static func mirrors(of animation: CAAnimation, from source: CALayer, to target: LoomFollowTarget, stamp: LoomFollowStamp, paths: Set<String>, opacityFactor: Float, repeating: Bool = false) -> LoomFollowedAnimations {
        LoomFollowedAnimations(tracks(of: animation, from: source, to: target.layer, space: target.space, stamp: stamp, paths: paths, opacityFactor: opacityFactor, repeating: repeating))
    }

    private static func tracks(of animation: CAAnimation, from source: CALayer, to target: CALayer, space: CALayer, stamp: LoomFollowStamp, paths: Set<String>, opacityFactor: Float, repeating: Bool) -> [String: CAAnimation] {
        guard let geometry = Geometry(source: source, target: target, space: space) else { return [:] }
        var result: [String: CAAnimation] = [:]
        if let group = animation as? CAAnimationGroup {
            for child in group.animations ?? [] {
                for (suffix, converted) in single(child, source: source, target: target, geometry: geometry, paths: paths, factor: opacityFactor, repeating: repeating) {
                    guard let wrapper = group.copy() as? CAAnimationGroup else { continue }
                    wrapper.animations = [converted]
                    result[suffix] = retimed(wrapper, original: group, source: source, target: target, stamp: stamp)
                }
            }
            return result
        }
        for (suffix, converted) in single(animation, source: source, target: target, geometry: geometry, paths: paths, factor: opacityFactor, repeating: repeating) {
            result[suffix] = retimed(converted, original: animation, source: source, target: target, stamp: stamp)
        }
        return result
    }

    private static func retimed(_ converted: CAAnimation, original: CAAnimation, source: CALayer, target: CALayer, stamp: LoomFollowStamp) -> CAAnimation {
        converted.delegate = nil
        if original.beginTime != 0 {
            converted.beginTime = target.convertTime(source.convertTime(original.beginTime, to: nil), from: nil)
        } else if stamp.isLate {
            converted.beginTime = target.convertTime(stamp.at, from: nil)
        }
        return converted
    }

    private static func isPlain(_ t: CATransform3D) -> Bool {
        t.m12 == 0 && t.m13 == 0 && t.m14 == 0 && t.m21 == 0 && t.m23 == 0 && t.m24 == 0 && t.m31 == 0 && t.m32 == 0 && t.m33 == 1 && t.m34 == 0 && t.m44 == 1 && t.m43 == 0
    }

    private static func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }

    private static func single(_ animation: CAAnimation, source: CALayer, target: CALayer, geometry g: Geometry, paths: Set<String>, factor: Float, repeating: Bool) -> [(String, CAAnimation)] {
        guard isFollowable(animation, paths: paths, repeating: repeating), let property = animation as? CAPropertyAnimation, let path = property.keyPath,
              let copy = property.copy() as? CAPropertyAnimation else { return [] }
        switch path {
        case "opacity": return opacity(copy, source: source, factor: factor)
        case "transform": return transform(copy, source: source, geometry: g)
        case "transform.translation.x", "position.x": return translation(copy, path: path, source: source, scale: g.sx, target: "position.x", suffix: ".x")
        case "transform.translation.y", "position.y": return translation(copy, path: path, source: source, scale: g.sy, target: "position.y", suffix: ".y")
        case "position": return point(copy, source: source, geometry: g)
        case "transform.scale": return scale(copy, path: path, source: source, geometry: g, x: true, y: true)
        case "transform.scale.x": return scale(copy, path: path, source: source, geometry: g, x: true, y: false)
        case "transform.scale.y": return scale(copy, path: path, source: source, geometry: g, x: false, y: true)
        case "transform.rotation.z", "transform.rotation": return rotation(copy, path: path, source: source, geometry: g)
        case LoomBlur.keyPath: return [(".blur", copy)]
        default: return []
        }
    }

    private static func rotation(_ copy: CAPropertyAnimation, path: String, source: CALayer, geometry g: Geometry) -> [(String, CAAnimation)] {
        guard !(copy is CASpringAnimation) else { return [] }
        let model = number(source.value(forKeyPath: path)) ?? 0
        let rest = copy.isAdditive ? 0 : model
        var angles: [Double]
        var keys: [Double]?
        var functions: [CAMediaTimingFunction]?
        if let keyframes = copy as? CAKeyframeAnimation {
            angles = (keyframes.values ?? []).compactMap(number)
            guard angles.count == keyframes.values?.count, angles.count >= 2 else { return [] }
            keys = keyframes.keyTimes?.map { $0.doubleValue }
            functions = keyframes.timingFunctions
        } else if let basic = copy as? CABasicAnimation, let from = number(basic.fromValue) {
            angles = [from, number(basic.toValue) ?? (copy.isAdditive ? 0 : model)]
            functions = basic.timingFunction.map { [$0] }
        } else {
            return []
        }
        let mirrored = g.sx * g.sy < 0
        func matrix(_ angle: Double) -> NSValue {
            let relative = CGFloat(angle - rest) * (mirrored ? -1 : 1)
            return NSValue(caTransform3D: g.relative(CATransform3DMakeRotation(relative, 0, 0, 1)))
        }
        let count = angles.count
        let times = keys.flatMap { $0.count == count ? $0 : nil } ?? (0..<count).map { Double($0) / Double(count - 1) }
        var values = [matrix(angles[0])]
        var sampled = [times[0]]
        for i in 0..<(count - 1) {
            let f = functions.flatMap { $0.isEmpty ? nil : $0[min(i, $0.count - 1)] }
            var c1: [Float] = [0, 0], c2: [Float] = [1, 1]
            f?.getControlPoint(at: 1, values: &c1)
            f?.getControlPoint(at: 2, values: &c2)
            let linear = f == nil || (c1 == [0, 0] && c2 == [1, 1])
            let delta = angles[i + 1] - angles[i]
            let n = delta == 0 ? 1 : min(48, max(linear ? 2 : 8, Int((abs(delta) / (.pi / 48)).rounded(.up))))
            for j in 1...n {
                let u = Double(j) / Double(n)
                let eased = linear ? u : LoomCurve.bezier(Double(c1[0]), Double(c1[1]), Double(c2[0]), Double(c2[1]), u)
                values.append(matrix(angles[i] + delta * eased))
                sampled.append(times[i] + (times[i + 1] - times[i]) * u)
            }
        }
        let a = CAKeyframeAnimation(keyPath: "transform")
        a.values = values
        a.keyTimes = sampled.map { NSNumber(value: $0) }
        a.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .linear), count: values.count - 1)
        a.isAdditive = true
        a.duration = copy.duration
        a.beginTime = copy.beginTime
        a.repeatCount = copy.repeatCount
        a.autoreverses = copy.autoreverses
        a.fillMode = copy.fillMode
        a.speed = copy.speed
        a.timeOffset = copy.timeOffset
        a.isRemovedOnCompletion = copy.isRemovedOnCompletion
        return [(".rotation", a)]
    }

    private static func opacity(_ copy: CAPropertyAnimation, source: CALayer, factor: Float) -> [(String, CAAnimation)] {
        if let basic = copy as? CABasicAnimation {
            guard let from = number(basic.fromValue) else { return [] }
            basic.fromValue = NSNumber(value: Float(from) * factor)
            basic.toValue = NSNumber(value: Float(number(basic.toValue) ?? Double(source.opacity)) * factor)
            basic.byValue = nil
        } else if let keyframes = copy as? CAKeyframeAnimation {
            keyframes.values = keyframes.values?.map { NSNumber(value: Float(number($0) ?? 1) * factor) }
        } else {
            return []
        }
        return [("", copy)]
    }

    private static func translation(_ copy: CAPropertyAnimation, path: String, source: CALayer, scale: CGFloat, target: String, suffix: String) -> [(String, CAAnimation)] {
        let model = copy.isAdditive ? 0 : CGFloat(number(source.value(forKeyPath: path)) ?? 0)
        func delta(_ value: Any?) -> NSNumber? { number(value).map { NSNumber(value: Double((CGFloat($0) - model) * scale)) } }
        if let basic = copy as? CABasicAnimation {
            guard let from = delta(basic.fromValue) else { return [] }
            basic.fromValue = from
            basic.toValue = delta(basic.toValue) ?? NSNumber(value: 0)
            basic.byValue = nil
        } else if let keyframes = copy as? CAKeyframeAnimation {
            keyframes.values = keyframes.values?.map { delta($0) ?? NSNumber(value: 0) }
        } else {
            return []
        }
        copy.keyPath = target
        copy.isAdditive = true
        return [(suffix, copy)]
    }

    private static func point(_ copy: CAPropertyAnimation, source: CALayer, geometry g: Geometry) -> [(String, CAAnimation)] {
        guard let basic = copy as? CABasicAnimation, let from = (basic.fromValue as? NSValue)?.pointValue else { return [] }
        let model = basic.isAdditive ? CGPoint.zero : source.position
        let to = (basic.toValue as? NSValue)?.pointValue ?? model
        var result: [(String, CAAnimation)] = []
        for (suffix, target, scale, a, b, m) in [(".x", "position.x", g.sx, from.x, to.x, model.x), (".y", "position.y", g.sy, from.y, to.y, model.y)] {
            guard let axis = basic.copy() as? CABasicAnimation else { continue }
            axis.keyPath = target
            axis.fromValue = NSNumber(value: Double((a - m) * scale))
            axis.toValue = NSNumber(value: Double((b - m) * scale))
            axis.isAdditive = true
            result.append((suffix, axis))
        }
        return result
    }

    private static func transform(_ copy: CAPropertyAnimation, source: CALayer, geometry g: Geometry) -> [(String, CAAnimation)] {
        if let keyframes = copy as? CAKeyframeAnimation, keyframes.value(forKey: LoomKeyframeGeometry.marker) as? Bool == true {
            return LoomKeyframeGeometry.mirror(keyframes, source: source, scale: CGSize(width: g.sx, height: g.sy), pivot: g.pivot)
        }
        guard let basic = copy as? CABasicAnimation, let from = (basic.fromValue as? NSValue)?.caTransform3DValue else { return [] }
        let to = (basic.toValue as? NSValue)?.caTransform3DValue ?? source.transform
        guard LoomNativeFollow.isPlain(from), LoomNativeFollow.isPlain(to) else { return [] }
        let delta = g.relative(CATransform3DConcat(CATransform3DInvert(to), from))
        guard !CATransform3DIsIdentity(delta) else { return [] }
        basic.fromValue = NSValue(caTransform3D: delta)
        basic.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        basic.byValue = nil
        basic.isAdditive = true
        return [("", basic)]
    }

    private static func scale(_ copy: CAPropertyAnimation, path: String, source: CALayer, geometry g: Geometry, x: Bool, y: Bool) -> [(String, CAAnimation)] {
        let model = number(source.value(forKeyPath: path)).flatMap { $0 != 0 ? CGFloat($0) : nil } ?? 1
        func matrix(_ value: Any?) -> NSValue? {
            guard let v = number(value) else { return nil }
            let relative = CGFloat(v) / model
            let scaled = CATransform3DMakeScale(x ? relative : 1, y ? relative : 1, 1)
            return NSValue(caTransform3D: g.relative(scaled))
        }
        if let basic = copy as? CABasicAnimation {
            guard let from = matrix(basic.fromValue) else { return [] }
            basic.fromValue = from
            basic.toValue = matrix(basic.toValue) ?? NSValue(caTransform3D: CATransform3DIdentity)
            basic.byValue = nil
        } else if let keyframes = copy as? CAKeyframeAnimation {
            keyframes.values = keyframes.values?.map { matrix($0) ?? NSValue(caTransform3D: CATransform3DIdentity) }
        } else {
            return []
        }
        copy.keyPath = "transform"
        copy.isAdditive = true
        return [("", copy)]
    }
}
