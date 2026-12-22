import LoomCore

extension LoomView {
    func checkLoadMore(scrolled: Element? = nil) {
        loadMore.check(runtime, scrolled: scrolled) { _ = runtime.handle("loadMore", [.string($0)]) }
    }
}
