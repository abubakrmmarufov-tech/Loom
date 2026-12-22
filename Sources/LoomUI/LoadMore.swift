import AppKit
import LoomCore

final class LoomLoadMoreScroll {
    weak var element: Element?
    var gate: LoomLoadMoreGate

    init(_ element: Element, gate: LoomLoadMoreGate) {
        self.element = element
        self.gate = gate
    }
}

struct LoomLoadMoreTarget {
    weak var element: Element?
    let scroll: LoomLoadMoreScroll
}

extension LoomView {
    func checkLoadMore(scrolled: Element? = nil) {
        guard runtime.hasLoadMore else { return }
        if loadMoreGeneration != runtime.scrollTargetGeneration {
            findLoadMoreTargets()
            loadMoreGeneration = runtime.scrollTargetGeneration
        }
        for scroll in loadMoreScrolls {
            guard let element = scroll.element else { continue }
            if let scrolled, element !== scrolled { continue }
            let remaining = element.kind == .hscroll
                ? element.contentSize.width - element.leadingScrollOffset(element.scrollOffset.x) - element.frame.width
                : element.contentSize.height - element.contentInsetBottom - element.scrollOffset.y - element.frame.height
            var shared: LoomLoadMore?
            var tokens: [Value] = []
            for target in loadMoreTargets where target.scroll === scroll {
                guard let e = target.element, var pager = LoomLoadMore(e.style.loadMore, fallbackId: "list") else { continue }
                if pager.hasMore, hiddenLoadMoreTarget(e) { pager.hasMore = false }
                if case let .record(r) = e.style.loadMore, r["id"]?.asString != nil {
                    var gate = loadMoreGates[pager.id] ?? LoomLoadMoreGate()
                    let fire = gate.fire(pager, remaining: remaining)
                    loadMoreGates[pager.id] = gate
                    if fire { _ = runtime.handle("loadMore", [.string(pager.id)]) }
                    continue
                }
                if !tokens.contains(pager.token) { tokens.append(pager.token) }
                if let first = shared {
                    pager.threshold = max(first.hasMore ? first.threshold : 0, pager.hasMore ? pager.threshold : 0)
                    pager.hasMore = pager.hasMore || first.hasMore
                    pager.loading = pager.loading || first.loading
                }
                shared = pager
            }
            guard var shared else { continue }
            shared.token = .list(tokens)
            if scroll.gate.fire(shared, remaining: remaining) { _ = runtime.handle("loadMore", [.string(shared.id)]) }
        }
    }

    private func findLoadMoreTargets() {
        let previous = loadMoreScrolls
        var targets: [(element: Element, scroll: Element)] = []
        var scrolls: [Element] = []
        func visit(_ e: Element, vertical: Element?, nearest: Element?) {
            let vertical = e.kind == .scroll ? e : vertical
            let nearest = e.kind.isScroll && !e.isPager ? e : nearest
            let runsAlongX = e.kind == .hscroll || e.kind == .hlist || e.kind == .hstack
            if let scroll = runsAlongX ? nearest : vertical, e.style.loadMore != .null {
                targets.append((e, scroll))
                if !scrolls.contains(where: { $0 === scroll }) { scrolls.append(scroll) }
            }
            for child in e.children { visit(child, vertical: vertical, nearest: nearest) }
        }
        visit(runtime.root, vertical: nil, nearest: nil)
        loadMoreScrolls = scrolls.enumerated().map { index, scroll in
            if let kept = previous.first(where: { $0.element === scroll }) { return kept }
            guard previous.indices.contains(index) else { return LoomLoadMoreScroll(scroll, gate: LoomLoadMoreGate()) }
            let replaced = previous[index]
            let isGone = replaced.element.map { old in !scrolls.contains { $0 === old } } ?? true
            return LoomLoadMoreScroll(scroll, gate: isGone ? replaced.gate : LoomLoadMoreGate())
        }
        loadMoreTargets = targets.compactMap { target in
            loadMoreScrolls.first { $0.element === target.scroll }.map { LoomLoadMoreTarget(element: target.element, scroll: $0) }
        }
    }

    private func hiddenLoadMoreTarget(_ e: Element) -> Bool {
        var current: Element? = e
        while let element = current {
            if element.style.hidden { return true }
            current = element.parent
        }
        return false
    }
}
