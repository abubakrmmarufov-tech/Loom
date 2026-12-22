import AppKit
import LoomCore

extension LoomView {
    var isInactiveForPause: Bool {
        guard pausesWhenInactive, let window else { return false }
        return !window.isKeyWindow
    }

    func syncInactivePause() {
        let pause = isInactiveForPause
        guard pause else {
            if inactivePaused { resetInactivePause() }
            return
        }
        if let id = inactivePauseRootId {
            inactivePaused = true
            if let root = element(id: id) { pauseRepeating(in: root) }
        } else if inactivePaused {
            pauseCreatedLayers()
        } else {
            inactivePaused = true
            renderer.collectsCreated = true
            pauseRepeatingLayers()
        }
        for layer in inactivePausedLayers.allObjects { LoomView.removeStalledAnimations(in: layer) }
    }

    private static func removeStalledAnimations(in layer: CALayer) {
        for key in layer.animationKeys() ?? [] {
            guard let a = layer.animation(forKey: key), !repeatsForever(a), a.isRemovedOnCompletion || key.hasPrefix("appear") || key.hasPrefix("retire") else { continue }
            layer.removeAnimation(forKey: key)
        }
        for sub in layer.sublayers ?? [] { removeStalledAnimations(in: sub) }
        if let mask = layer.mask { removeStalledAnimations(in: mask) }
    }

    func resetInactivePause() {
        inactivePaused = false
        renderer.collectsCreated = false
        renderer.createdSincePause.removeAll()
        for layer in inactivePausedLayers.allObjects { LoomView.resume(layer) }
        inactivePausedLayers.removeAllObjects()
    }

    private func pauseCreatedLayers() {
        guard !renderer.createdSincePause.isEmpty else { return }
        let created = renderer.createdSincePause
        renderer.createdSincePause.removeAll(keepingCapacity: true)
        renderer.inactivePauseMark &+= 1
        if renderer.inactivePauseMark == 0 { renderer.inactivePauseMark = 1 }
        let mark = renderer.inactivePauseMark
        for layer in created where layer.owner != nil && layer.superlayer != nil { pauseRepeating(in: layer, mark: mark) }
    }

    private func pauseRepeatingLayers() {
        var roots: [CALayer] = [content]
        if let raised = raisedView?.content { roots.append(raised) }
        if let below = belowView?.content { roots.append(below) }
        for container in mediaContainers.values {
            if let raised = container.document.raised?.content { roots.append(raised) }
        }
        for root in roots { pauseRepeating(in: root) }
    }

    private func pauseRepeating(in element: Element) {
        if let layer = element.renderObject as? CALayer {
            pauseRepeating(in: layer)
        } else {
            for child in element.children { pauseRepeating(in: child) }
        }
    }

    private func pauseRepeating(in layer: CALayer, mark: UInt32 = 0) {
        if mark != 0, let own = layer as? LoomLayer {
            if own.inactivePauseMark == mark { return }
            own.inactivePauseMark = mark
        }
        if let keys = layer.animationKeys(), !keys.isEmpty {
            if layer.speed == 0 {
                if inactivePausedLayers.contains(layer) { return }
            } else if LoomView.repeatsForever(layer, keys: keys) {
                LoomView.pause(layer)
                inactivePausedLayers.add(layer)
                return
            }
        }
        if let sublayers = layer.sublayers {
            for sub in sublayers { pauseRepeating(in: sub, mark: mark) }
        }
        if let mask = layer.mask { pauseRepeating(in: mask, mark: mark) }
    }

    static func repeatsForever(_ layer: CALayer) -> Bool {
        guard let keys = layer.animationKeys(), !keys.isEmpty else { return false }
        return repeatsForever(layer, keys: keys)
    }

    static func repeatsForever(_ layer: CALayer, keys: [String]) -> Bool {
        keys.contains { key in layer.animation(forKey: key).map { repeatsForever($0) } ?? false }
    }

    private static func repeatsForever(_ a: CAAnimation) -> Bool {
        a.repeatCount == .infinity || a.repeatDuration == .infinity || a.repeatCount >= 1_000
    }

    private static let pausedSpeedKey = "loomPausedSpeed"

    static func pause(_ layer: CALayer) {
        let now = layer.convertTime(CACurrentMediaTime(), from: nil)
        layer.setValue(NSNumber(value: layer.speed), forKey: pausedSpeedKey)
        layer.speed = 0
        layer.timeOffset = now
    }

    static func resume(_ layer: CALayer) {
        guard layer.speed == 0 else { return }
        let paused = layer.timeOffset
        let speed = restoredSpeed(layer)
        layer.speed = 1
        layer.timeOffset = 0
        layer.beginTime = 0
        let now = layer.convertTime(CACurrentMediaTime(), from: nil)
        layer.speed = speed
        layer.beginTime = now - paused / Double(speed)
    }

    static func reset(_ layer: CALayer) {
        guard layer.speed == 0 else { return }
        layer.speed = restoredSpeed(layer)
        layer.timeOffset = 0
        layer.beginTime = 0
    }

    private static func restoredSpeed(_ layer: CALayer) -> Float {
        let speed = (layer.value(forKey: pausedSpeedKey) as? NSNumber)?.floatValue ?? 1
        layer.setValue(nil, forKey: pausedSpeedKey)
        return speed == 0 ? 1 : speed
    }
}
