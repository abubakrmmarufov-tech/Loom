import LoomGeometry

extension Element {
    public func leadingScrollOffset(_ x: CGFloat) -> CGFloat {
        guard kind == .hscroll, rightToLeft, !isPager else { return x }
        return max(0, contentSize.width - frame.width) - x
    }
}

public struct LoomLoadMore: Equatable {
    public var id: String
    public var threshold: CGFloat
    public var hasMore: Bool
    public var loading: Bool
    public var token: Value

    public static let defaultThreshold: CGFloat = 1500

    public init(id: String, threshold: CGFloat = LoomLoadMore.defaultThreshold, hasMore: Bool = true, loading: Bool = false, token: Value = .null) {
        self.id = id
        self.threshold = threshold
        self.hasMore = hasMore
        self.loading = loading
        self.token = token
    }

    public init?(_ value: Value, fallbackId: String) {
        guard case let .record(r) = value else { return nil }
        if let enabled = r["enabled"], !enabled.isTruthy { return nil }
        id = r["id"]?.asString ?? fallbackId
        threshold = r["threshold"]?.asDouble.map { CGFloat($0) } ?? LoomLoadMore.defaultThreshold
        hasMore = r["hasMore"]?.isTruthy ?? true
        loading = r["loading"]?.isTruthy ?? false
        token = r["token"] ?? .null
    }
}

public struct LoomLoadMoreGate {
    private var inFlight: Value?
    private var sawLoading = false

    public init() {}

    public var isInFlight: Bool { inFlight != nil }

    public mutating func fire(_ pager: LoomLoadMore, remaining: CGFloat) -> Bool {
        if pager.loading {
            sawLoading = true
            return false
        }
        if sawLoading {
            sawLoading = false
            inFlight = nil
        }
        if let token = inFlight {
            guard token != pager.token else { return false }
            inFlight = nil
        }
        guard pager.hasMore, remaining <= pager.threshold else { return false }
        inFlight = pager.token
        return true
    }
}

public final class LoomLoadMoreTracker {
    private final class Scroll {
        weak var element: Element?
        var gate: LoomLoadMoreGate

        init(_ element: Element, gate: LoomLoadMoreGate) {
            self.element = element
            self.gate = gate
        }
    }

    private struct Target {
        weak var element: Element?
        let scroll: Scroll
    }

    private var gates: [String: LoomLoadMoreGate] = [:]
    private var scrolls: [Scroll] = []
    private var targets: [Target] = []
    private var generation = -1

    public init() {}

    public func check(_ runtime: LoomRuntime, scrolled: Element? = nil, request: (String) -> Void) {
        guard runtime.hasLoadMore else { return }
        if generation != runtime.scrollTargetGeneration {
            find(below: runtime.root)
            generation = runtime.scrollTargetGeneration
        }
        for scroll in scrolls {
            guard let element = scroll.element else { continue }
            if let scrolled, element !== scrolled { continue }
            let remaining = element.kind == .hscroll
                ? element.contentSize.width - element.leadingScrollOffset(element.scrollOffset.x) - element.frame.width
                : element.contentSize.height - element.contentInsetBottom - element.scrollOffset.y - element.frame.height
            var shared: LoomLoadMore?
            var tokens: [Value] = []
            for target in targets where target.scroll === scroll {
                guard let e = target.element, var pager = LoomLoadMore(e.style.loadMore, fallbackId: "list") else { continue }
                if pager.hasMore, hidden(e) { pager.hasMore = false }
                if case let .record(r) = e.style.loadMore, r["id"]?.asString != nil {
                    var gate = gates[pager.id] ?? LoomLoadMoreGate()
                    let fire = gate.fire(pager, remaining: remaining)
                    gates[pager.id] = gate
                    if fire { request(pager.id) }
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
            if scroll.gate.fire(shared, remaining: remaining) { request(shared.id) }
        }
    }

    private func find(below root: Element) {
        let previous = scrolls
        var found: [(element: Element, scroll: Element)] = []
        var used: [Element] = []
        func visit(_ e: Element, vertical: Element?, nearest: Element?) {
            let vertical = e.kind == .scroll ? e : vertical
            let nearest = e.kind.isScroll && !e.isPager ? e : nearest
            let runsAlongX = e.kind == .hscroll || e.kind == .hlist || e.kind == .hstack
            if let scroll = runsAlongX ? nearest : vertical, e.style.loadMore != .null {
                found.append((e, scroll))
                if !used.contains(where: { $0 === scroll }) { used.append(scroll) }
            }
            for child in e.children { visit(child, vertical: vertical, nearest: nearest) }
        }
        visit(root, vertical: nil, nearest: nil)
        scrolls = used.enumerated().map { index, scroll in
            if let kept = previous.first(where: { $0.element === scroll }) { return kept }
            guard previous.indices.contains(index) else { return Scroll(scroll, gate: LoomLoadMoreGate()) }
            let replaced = previous[index]
            let isGone = replaced.element.map { old in !used.contains { $0 === old } } ?? true
            return Scroll(scroll, gate: isGone ? replaced.gate : LoomLoadMoreGate())
        }
        targets = found.compactMap { target in
            scrolls.first { $0.element === target.scroll }.map { Target(element: target.element, scroll: $0) }
        }
    }

    private func hidden(_ e: Element) -> Bool {
        var current: Element? = e
        while let element = current {
            if element.style.hidden { return true }
            current = element.parent
        }
        return false
    }
}
