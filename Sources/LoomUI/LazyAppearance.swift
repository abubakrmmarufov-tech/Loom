import AppKit
import LoomCore

final class LoomLazyAppearances {
    struct Row {
        let instance: ObjectIdentifier
        let handlers: [Element]
    }

    struct Tracked {
        weak var list: Element?
        var rows: [Value: Row]
    }

    weak var runtime: LoomRuntime?
    let enabled: Bool
    var lists: [ObjectIdentifier: Tracked] = [:]
    var views: [ObjectIdentifier: Element] = [:]
    var nodesWithHandlers: [Int32: Bool] = [:]
    var flushing = false
    var generation = -1
    var alternativeSwitches = -1
    var scheduled = false

    init(runtime: LoomRuntime) {
        self.runtime = runtime
        enabled = runtime.document.hasAppearanceHandlers
    }

    func listHasHandlers(_ list: Element, nodes: [Node]) -> Bool {
        if let known = nodesWithHandlers[list.node] { return known }
        var visited = Set<Int32>()
        func visit(_ index: Int32) -> Bool {
            guard nodes.indices.contains(Int(index)), visited.insert(index).inserted else { return false }
            let node = nodes[Int(index)]
            if node.props.contains(where: { $0.key == .onAppear || $0.key == .onDisappear }) { return true }
            return node.children.contains(where: visit)
        }
        let found = nodes[Int(list.node)].children.contains(where: visit)
        nodesWithHandlers[list.node] = found
        return found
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
            let switches = layoutEngine.alternativeSwitchCount
            guard runtime.hierarchyGeneration != tracker.generation || switches != tracker.alternativeSwitches else { break }
            tracker.generation = runtime.hierarchyGeneration
            tracker.alternativeSwitches = switches
            guard runLazyAppearances(tracker) else { break }
            update(force: false)
        }
    }

    private func handlers(in element: Element) -> [Element] {
        var found: [Element] = []
        if element.style.onAppear != nil || element.style.onDisappear != nil { found.append(element) }
        for child in element.children where element.hostsChosenAlternative(child) { found += handlers(in: child) }
        return found
    }

    private func runLazyAppearances(_ tracker: LoomLazyAppearances) -> Bool {
        let nodes = runtime.document.nodes
        var appeared: [(Element, Int32)] = []
        var disappeared: [(Element, Int32)] = []
        var live = Set<ObjectIdentifier>()
        var seen: [ObjectIdentifier: Element] = [:]
        func visit(_ e: Element) {
            if e.isLazy, tracker.listHasHandlers(e, nodes: nodes) {
                track(list: e)
                return
            }
            if e.style.onAppear != nil || e.style.onDisappear != nil {
                let id = ObjectIdentifier(e)
                seen[id] = e
                if tracker.views.removeValue(forKey: id) == nil, let action = e.style.onAppear { appeared.append((e, action)) }
            }
            for child in e.children where e.hostsChosenAlternative(child) { visit(child) }
        }
        func track(list: Element) {
            let id = ObjectIdentifier(list)
            live.insert(id)
            var previous = tracker.lists[id]?.rows ?? [:]
            var current: [Value: LoomLazyAppearances.Row] = [:]
            for row in list.children {
                guard let key = runtime.rowKey(of: row), current[key] == nil else { continue }
                let instance = ObjectIdentifier(row)
                let found = handlers(in: row)
                let kept = previous.removeValue(forKey: key)
                current[key] = LoomLazyAppearances.Row(instance: instance, handlers: found)
                if let kept, kept.instance != instance { continue }
                let known = kept?.handlers ?? []
                for e in found where !known.contains(where: { $0 === e }) { if let action = e.style.onAppear { appeared.append((e, action)) } }
                for e in known where !found.contains(where: { $0 === e }) { if let action = e.style.onDisappear { disappeared.append((e, action)) } }
            }
            for row in previous.values {
                for e in row.handlers { if let action = e.style.onDisappear { disappeared.append((e, action)) } }
            }
            tracker.lists[id] = LoomLazyAppearances.Tracked(list: list, rows: current)
        }
        visit(runtime.root)
        for (id, tracked) in tracker.lists where !live.contains(id) {
            for row in tracked.rows.values {
                for e in row.handlers { if let action = e.style.onDisappear { disappeared.append((e, action)) } }
            }
            tracker.lists[id] = nil
        }
        for e in tracker.views.values { if let action = e.style.onDisappear { disappeared.append((e, action)) } }
        tracker.views = seen
        for (e, action) in disappeared { runtime.perform(action: action, on: e) }
        for (e, action) in appeared { runtime.perform(action: action, on: e) }
        return !appeared.isEmpty || !disappeared.isEmpty
    }
}
