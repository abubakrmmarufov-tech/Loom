package final class LoomAppearanceTracker {
    private struct Row {
        let instance: ObjectIdentifier
        let handlers: [Element]
    }

    private struct Tracked {
        weak var list: Element?
        var rows: [Value: Row]
    }

    private var lists: [ObjectIdentifier: Tracked] = [:]
    private var views: [ObjectIdentifier: Element] = [:]
    private var nodesWithHandlers: [Int32: Bool] = [:]
    private var generation = -1

    package init() {}

    private func listHasHandlers(_ list: Element, nodes: [Node]) -> Bool {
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

    private func handlers(in row: Element) -> [Element] {
        var found: [Element] = []
        if row.style.onAppear != nil || row.style.onDisappear != nil { found.append(row) }
        row.forEachDescendant { e in
            if e.style.onAppear != nil || e.style.onDisappear != nil { found.append(e) }
        }
        return found
    }

    package func update(_ runtime: LoomRuntime) -> Bool {
        guard runtime.hierarchyGeneration != generation else { return false }
        generation = runtime.hierarchyGeneration
        let nodes = runtime.document.nodes
        var appeared: [(Element, Int32)] = []
        var disappeared: [(Element, Int32)] = []
        var live = Set<ObjectIdentifier>()
        var seen: [ObjectIdentifier: Element] = [:]
        func visit(_ e: Element) {
            if e.isLazy, listHasHandlers(e, nodes: nodes) {
                track(list: e)
                return
            }
            if e.style.onAppear != nil || e.style.onDisappear != nil {
                let id = ObjectIdentifier(e)
                seen[id] = e
                if views.removeValue(forKey: id) == nil, let action = e.style.onAppear { appeared.append((e, action)) }
            }
            for child in e.children { visit(child) }
        }
        func track(list: Element) {
            let id = ObjectIdentifier(list)
            live.insert(id)
            var previous = lists[id]?.rows ?? [:]
            var current: [Value: Row] = [:]
            for row in list.children {
                guard let key = runtime.rowKey(of: row) else { continue }
                let instance = ObjectIdentifier(row)
                let found = handlers(in: row)
                let kept = previous.removeValue(forKey: key)
                current[key] = Row(instance: instance, handlers: found)
                if let kept, kept.instance != instance { continue }
                let known = kept?.handlers ?? []
                for e in found where !known.contains(where: { $0 === e }) { if let action = e.style.onAppear { appeared.append((e, action)) } }
                for e in known where !found.contains(where: { $0 === e }) { if let action = e.style.onDisappear { disappeared.append((e, action)) } }
            }
            for row in previous.values {
                for e in row.handlers { if let action = e.style.onDisappear { disappeared.append((e, action)) } }
            }
            lists[id] = Tracked(list: list, rows: current)
        }
        visit(runtime.root)
        for (id, tracked) in lists where !live.contains(id) {
            for row in tracked.rows.values {
                for e in row.handlers { if let action = e.style.onDisappear { disappeared.append((e, action)) } }
            }
            lists[id] = nil
        }
        for e in views.values { if let action = e.style.onDisappear { disappeared.append((e, action)) } }
        views = seen
        for (e, action) in disappeared { runtime.perform(action: action, on: e) }
        for (e, action) in appeared { runtime.perform(action: action, on: e) }
        return !appeared.isEmpty || !disappeared.isEmpty
    }
}
