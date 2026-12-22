import AppKit
import LoomCore

final class LoomLoadMoreTarget {
    weak var element: Element?
    weak var scroll: Element?

    init(element: Element, scroll: Element) {
        self.element = element
        self.scroll = scroll
    }
}

extension LoomView {
    func checkLoadMore(scrolled: Element? = nil) {
        guard runtime.hasLoadMore else { return }
        if loadMoreGeneration != runtime.scrollTargetGeneration {
            var found: [LoomLoadMoreTarget] = []
            func visit(_ e: Element, vertical: Element?, nearest: Element?) {
                let vertical = e.kind == .scroll ? e : vertical
                let nearest = e.kind.isScroll && !e.isPager ? e : nearest
                let runsAlongX = e.kind == .hscroll || e.kind == .hlist || e.kind == .hstack
                if let scroll = runsAlongX ? nearest : vertical, e.style.loadMore != .null {
                    found.append(LoomLoadMoreTarget(element: e, scroll: scroll))
                }
                for child in e.children { visit(child, vertical: vertical, nearest: nearest) }
            }
            visit(runtime.root, vertical: nil, nearest: nil)
            loadMoreTargets = found
            loadMoreGeneration = runtime.scrollTargetGeneration
        }
        for target in loadMoreTargets {
            guard let e = target.element, let scroll = target.scroll else { continue }
            if let scrolled, scroll !== scrolled { continue }
            guard var pager = LoomLoadMore(e.style.loadMore, fallbackId: "list") else { continue }
            if pager.hasMore, hiddenLoadMoreTarget(e) { pager.hasMore = false }
            var key = pager.id
            if case let .record(r) = e.style.loadMore, r["id"]?.asString == nil { key = "\u{0}\(ObjectIdentifier(e).hashValue)" }
            var gate = loadMoreGates[key] ?? LoomLoadMoreGate()
            let remaining = scroll.kind == .hscroll
                ? scroll.contentSize.width - scroll.leadingScrollOffset(scroll.scrollOffset.x) - scroll.frame.width
                : scroll.contentSize.height - scroll.contentInsetBottom - scroll.scrollOffset.y - scroll.frame.height
            let fire = gate.fire(pager, remaining: remaining)
            loadMoreGates[key] = gate
            if fire { _ = runtime.handle("loadMore", [.string(pager.id)]) }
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
