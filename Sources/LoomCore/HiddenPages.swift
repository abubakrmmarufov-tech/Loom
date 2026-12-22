extension Element {
    func showsPage(_ page: Element) -> Bool {
        if pageAttached(page) { return true }
        let shown = pagerShown
        let pages = layoutChildren
        return shown < 0 || shown < pages.count && pages[shown] === page
    }

    public var hiddenPage: Element? {
        var page: Element?
        var node = self
        while let parent = node.layoutParent {
            if page == nil, parent.isPager, !parent.measuresPages, !parent.showsPage(node) { page = node }
            node = parent
        }
        return page
    }

    var topmostParent: Element {
        var node = self
        while let parent = node.parent { node = parent }
        return node
    }

    private var scrollsRows: Bool { kind.isScroll || kind == .list || kind == .hlist }

    func isScrolled(inside container: Element) -> Bool {
        var node: Element? = self
        while let e = node, e !== container {
            if e.scrollsRows { return true }
            node = e.parent
        }
        return false
    }

    var needsScrollLayout: Bool {
        if scrollsRows { return true }
        for child in children where child.needsLayout || child.subtreeNeedsLayout {
            if child.needsScrollLayout { return true }
        }
        return false
    }

    func releaseHeldLayout() {
        layoutHeld = false
        var ancestor = parent
        while let e = ancestor {
            e.measuredFor = nil
            e.subtreeNeedsLayout = true
            e.touched = true
            e.cullPlain = 0
            ancestor = e.parent
        }
    }
}

extension LayoutEngine {
    public func holdHiddenPages(_ root: Element) {
        if !root.heldLayouts.isEmpty {
            var held: [Element] = []
            swap(&held, &root.heldLayouts)
            held.removeAll { e in
                if holdsHiddenPages, e.hiddenPage != nil, e.topmostParent === root { return false }
                e.releaseHeldLayout()
                return true
            }
            swap(&held, &root.heldLayouts)
        }
        hiddenPagesWithScrollWork.removeAll(keepingCapacity: true)
        guard holdsHiddenPages, root.boundaryCount > 0 else { return }
        var added: [Element] = []
        var boundaries: [LayoutBoundary] = []
        root.takeBoundaries(&boundaries)
        boundaries.removeAll { boundary in
            let e = boundary.element
            guard e.measuredFor == nil, let page = e.hiddenPage, e.topmostParent === root else { return false }
            if e.needsScrollLayout {
                hiddenPagesWithScrollWork.append(page)
                return false
            }
            if !e.layoutHeld {
                e.layoutHeld = true
                added.append(e)
            }
            return true
        }
        if !boundaries.isEmpty { root.adoptBoundaries(&boundaries) }
        if !added.isEmpty { root.heldLayouts += added }
    }

    public func releaseHeldLayouts(in container: Element) {
        let root = container.topmostParent
        root.heldLayouts.removeAll { e in
            var ancestor: Element? = e
            while let x = ancestor, x !== container { ancestor = x.parent }
            guard ancestor != nil else { return false }
            e.releaseHeldLayout()
            return true
        }
    }

    public func holdsLayout(in container: Element) -> Bool {
        container.topmostParent.heldLayouts.contains { e in
            var ancestor: Element? = e
            while let x = ancestor, x !== container { ancestor = x.parent }
            return ancestor != nil
        }
    }

    public func pagesToShape(in pager: Element) -> [Element] {
        guard holdsHiddenPages else { return pager.layoutChildren }
        return pager.layoutChildren.filter { page in
            page.needsLayout || page.subtreeNeedsLayout || pager.showsPage(page) || hiddenPagesWithScrollWork.contains { $0 === page }
        }
    }
}
