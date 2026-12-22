import AppKit
import LoomCore

final class LoomLazyAppearances {
    weak var runtime: LoomRuntime?
    let enabled: Bool
    lazy var appearances = LoomAppearanceTracker()
    var flushing = false
    var scheduled = false

    init(runtime: LoomRuntime) {
        self.runtime = runtime
        enabled = runtime.document.hasAppearanceHandlers
    }
}

extension LoomView {
    var activeLazyAppearances: LoomLazyAppearances? {
        if let existing = lazyAppearances, existing.runtime === runtime { return existing.enabled ? existing : nil }
        let created = LoomLazyAppearances(runtime: runtime)
        lazyAppearances = created
        return created.enabled ? created : nil
    }

    func scheduleLazyAppearances() {
        guard let tracker = activeLazyAppearances, !tracker.scheduled else { return }
        tracker.scheduled = true
        DispatchQueue.main.async { [weak self, weak tracker] in
            tracker?.scheduled = false
            self?.flushLazyAppearances()
        }
    }

    func flushLazyAppearances() {
        guard let tracker = activeLazyAppearances, !tracker.flushing, !updating else { return }
        tracker.flushing = true
        defer { tracker.flushing = false }
        for _ in 0..<4 {
            guard tracker.appearances.update(runtime, engine: layoutEngine) else { break }
            update(force: false)
        }
    }
}
