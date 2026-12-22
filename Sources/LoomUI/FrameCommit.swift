import AppKit
import LoomCoreAnimation
import LoomCoreAnimationCA

enum LoomFrameCommit {
    static var transaction = LoomAnimationTransaction()
    private static var deliveries: [() -> Void] = []
    private static var hostWork: [() -> Void] = []
    private static var refreshesShaders = false
    private static var frameWork: [() -> Void] = []
    private static var timedWork: [(due: CFTimeInterval, work: () -> Void)] = []
    private static var retiredLayers: [CALayer] = []
    private static var frames = 0
    private static var drainScheduled = false
    private static var steppedSinceTick = false
    private static var depth = 0

    static var defers: Bool { frames > 0 }
    static var hasPending: Bool { !deliveries.isEmpty || !frameWork.isEmpty || !hostWork.isEmpty }
    static var queuesHostWork: Bool { Thread.isMainThread && ((frames > 0 && depth == 0) || !hostWork.isEmpty) }

    static func beginFrames() {
        frames += 1
    }

    static func endFrames() {
        frames -= 1
        if frames == 0 {
            LoomRetiredContents.releaseLater()
            scheduleTimedWork()
        }
        guard frames == 0, hasPending, !drainScheduled else { return }
        drainScheduled = true
        DispatchQueue.main.async {
            drainScheduled = false
            guard frames == 0 else { return }
            drainOwnTransaction()
        }
    }

    static func deliver(refreshingShaders: Bool = false, _ action: @escaping () -> Void) {
        if frames > 0 || !deliveries.isEmpty {
            deliveries.append(action)
            if refreshingShaders { refreshesShaders = true }
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        action()
        CATransaction.commit()
        if refreshingShaders, LoomShaders.live > 0 { LoomShaders.contentsChanged() }
        if refreshingShaders { LoomPanelContents.contentsChanged() }
    }

    static func perform(_ action: @escaping () -> Void) {
        guard queuesHostWork else {
            action()
            return
        }
        hostWork.append(action)
    }

    static func retire(_ layer: CALayer) {
        guard frames > 0 else { return }
        if retiredLayers.isEmpty {
            frameWork.append {
                var releasing: [CALayer] = []
                swap(&releasing, &retiredLayers)
            }
        }
        retiredLayers.append(layer)
    }

    static func deferWork(_ work: @escaping () -> Void) -> Bool {
        guard frames > 0 else { return false }
        frameWork.append(work)
        return true
    }

    static func afterAnimations(on layer: CALayer, keys: [String], _ work: @escaping () -> Void) -> Bool {
        guard frames > 0 else { return false }
        let now = CACurrentMediaTime()
        var due = now
        for key in keys {
            guard let animation = layer.animation(forKey: key) else { continue }
            guard animation.repeatCount == 0, animation.repeatDuration == 0, !animation.autoreverses, animation.speed > 0 else { return false }
            let start = animation.beginTime == 0 ? now : layer.convertTime(animation.beginTime, to: nil)
            due = max(due, start + animation.duration / Double(animation.speed))
        }
        timedWork.append((due, work))
        return true
    }

    static func inNextFrame(_ work: @escaping () -> Void) -> Bool {
        guard frames > 0 else { return false }
        let now = CACurrentMediaTime()
        var index = timedWork.endIndex
        while index > timedWork.startIndex, timedWork[index - 1].due > now { index -= 1 }
        timedWork.insert((now, work), at: index)
        return true
    }

    static func runDueWork() {
        guard !timedWork.isEmpty else { return }
        let now = CACurrentMediaTime()
        var due: [() -> Void] = []
        timedWork.removeAll { item in
            guard item.due <= now else { return false }
            due.append(item.work)
            return true
        }
        for work in due { work() }
    }

    private static func scheduleTimedWork() {
        let pending = timedWork
        timedWork = []
        for item in pending {
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, item.due - CACurrentMediaTime()), execute: item.work)
        }
    }

    static func frame(bracket: Bool = false, drains: Bool = true, _ step: () -> Void) {
        guard depth == 0, drains else {
            depth += 1
            step()
            depth -= 1
            return
        }
        LoomRetiredContents.release()
        steppedSinceTick = true
        depth += 1
        defer { depth -= 1 }
        joinRunLoopCommit()
        guard bracket || hasPending else {
            step()
            return
        }
        transaction.commit {
            drain()
            step()
        }
    }

    static func joinRunLoopCommit() {
        CATransaction.setValue(true, forKey: "loom.frame")
    }

    static func tick(active: Bool, _ step: () -> Void) {
        defer { steppedSinceTick = false }
        if active || (!steppedSinceTick && hasPending) {
            frame(bracket: true, step)
        } else {
            step()
        }
    }

    private static func drainOwnTransaction() {
        guard hasPending else { return }
        transaction.commit(drain)
    }

    private static func drain() {
        runDueWork()
        if !frameWork.isEmpty {
            var work: [() -> Void] = []
            swap(&work, &frameWork)
            for w in work { w() }
        }
        if !hostWork.isEmpty {
            var work: [() -> Void] = []
            swap(&work, &hostWork)
            for w in work { w() }
        }
        guard !deliveries.isEmpty else { return }
        var taken: [() -> Void] = []
        swap(&taken, &deliveries)
        let shaders = refreshesShaders
        refreshesShaders = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for a in taken { a() }
        CATransaction.commit()
        if shaders, LoomShaders.live > 0 { LoomShaders.contentsChanged() }
        if shaders { LoomPanelContents.contentsChanged() }
    }
}

enum LoomRetiredContents {
    private static var retired: [Any] = []
    private static var hopScheduled = false
    private static let queue = DispatchQueue(label: "loom.retired-contents", qos: .userInteractive)

    static func retire(_ layer: CALayer) {
        guard LoomFrameCommit.defers, let old = layer.contents else { return }
        retired.append(old)
    }

    static func releaseLater() {
        guard !retired.isEmpty, !hopScheduled else { return }
        hopScheduled = true
        DispatchQueue.main.async {
            hopScheduled = false
            release()
        }
    }

    static func release() {
        guard !retired.isEmpty else { return }
        var taken: [Any] = []
        swap(&taken, &retired)
        queue.async { withExtendedLifetime(taken) {} }
    }
}

extension LoomView {
    private static var appearanceCompletions: [() -> Void]?
    public static var isReplacingAppearance: Bool { appearanceCompletions != nil }

    public static func afterAppearanceChange(_ action: @escaping () -> Void) {
        if isReplacingAppearance { appearanceCompletions?.append(action) } else { action() }
    }

    public static func replaceAppearance(_ changes: () -> Void) {
        precondition(Thread.isMainThread)
        guard !isReplacingAppearance else { return changes() }
        LoomFrameCommit.frame(bracket: true) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            appearanceCompletions = []
            changes()
            while let completions = appearanceCompletions, !completions.isEmpty {
                appearanceCompletions = []
                completions.forEach { $0() }
            }
            appearanceCompletions = nil
            CATransaction.commit()
        }
    }

    public static func beginFrameBatching() { LoomFrameCommit.beginFrames() }

    public static func endFrameBatching() { LoomFrameCommit.endFrames() }

    public static func performOnScrollFrame(_ action: @escaping () -> Void) { LoomFrameCommit.perform(action) }
}
