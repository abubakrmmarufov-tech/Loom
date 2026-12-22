import AppKit
import LoomCore

extension LoomView {
    func pager(at p: CGPoint) -> Element? {
        hit(runtime.root, p, { $0.isPager && $0.pageCount > 1 })?.0
    }

    public var pagerBlocksSwipeBack: Bool {
        guard runtime.hasPagers else { return false }
        var blocks = false
        func visit(_ e: Element) {
            guard !blocks, !e.style.hidden else { return }
            if e.isPager, e.rendered, !e.style.disabled, e.selectedPage > 0 {
                blocks = true
                return
            }
            for c in e.children { visit(c) }
        }
        visit(runtime.root)
        return blocks
    }

    func pageWidth(_ e: Element) -> CGFloat {
        max(0, e.frame.width - e.style.padding.horizontal)
    }

    public func ownsHorizontalSwipe(atWindowPoint windowPoint: NSPoint, edgeZone: (CGFloat) -> CGFloat) -> Bool {
        let p = convert(windowPoint, from: nil)
        if revealSession != nil { return true }
        if hit(runtime.root, p, { $0.kind == .hscroll && !$0.style.pager && $0.contentSize.width > $0.frame.width }) != nil { return true }
        if renderer.segmentsCount > 0, hit(runtime.root, p, { ($0.renderObject as? SegmentsLayer)?.maximumScrollOffset ?? 0 > 0 }) != nil { return true }
        guard let (row, local) = hit(runtime.root, p, { $0.style.reveal != .null }) else { return false }
        let zone = edgeZone(row.frame.width)
        return local.x <= zone || local.x >= row.frame.width - zone
    }

    public func pagerWheel(_ event: NSEvent) -> Bool {
        pagerScrollWheel(event, at: convert(event.locationInWindow, from: nil))
    }

    func pagerScrollWheel(_ event: NSEvent, at p: CGPoint) -> Bool {
        guard runtime.hasPagers else { return false }
        if event.phase.contains(.began) || event.phase.contains(.mayBegin) { pagerTarget = pager(at: p) }
        let target = pagerTarget
        let sign: CGFloat = target?.rightToLeft == true ? -1 : 1
        let (consumed, step) = paging.handle(event) { delta in
            guard let e = target else { return false }
            return canBeginPaging(e, towards: delta * sign, at: p)
        }
        guard let e = target else { return consumed }
        switch step {
        case .none: break
        case let .begin(delta):
            catchPagerSettle(e)
            trackPager(e, delta * sign)
        case let .track(delta): trackPager(e, delta * sign)
        case .cancel: settlePager(e, to: e.selectedPage)
        case let .release(velocity): settlePager(e, to: LoomPaging.target(selected: e.selectedPage, offset: e.pagerOffset, width: pageWidth(e), velocity: velocity * sign))
        }
        return consumed
    }

    func topmostHit(at p: CGPoint, hasGuard: (Element) -> Bool) -> Bool {
        guard var x = hit(runtime.root, p, { _ in true })?.0 else { return false }
        while true {
            if hasGuard(x) { return true }
            guard let parent = x.parent else { return false }
            x = parent
        }
    }

    private func canBeginPaging(_ e: Element, towards delta: CGFloat, at p: CGPoint) -> Bool {
        guard !e.style.disabled, e.rendered else { return false }
        let neighbor = delta > 0 ? e.selectedPage - 1 : e.selectedPage + 1
        guard neighbor >= 0, neighbor < e.pageCount, drawnContains(e, p) else { return false }
        if let row = revealSession?.element, case let .record(options) = row.style.reveal, options["edge"] != nil { return false }
        guard !runtime.hasBlocksPaging || !topmostHit(at: p, hasGuard: { $0.style.blocksPaging }) else { return false }
        let blocker = hit(runtime.root, p) { x in
            (x.kind == .hscroll && !x.style.pager && x.contentSize.width > x.frame.width) || (x.style.reveal != .null && !x.style.disabled && revealEdgeBlocksPaging(x, at: p)) || x.style.onSwipe != nil
        }?.0
        var x = blocker
        while let y = x {
            if y === e { return false }
            x = y.parent
        }
        return true
    }

    private func catchPagerSettle(_ e: Element) {
        guard let s = e.renderObject as? ScrollLayer, s.content.animation(forKey: LoomView.revealKey) != nil, let presented = s.content.presentation() else { return }
        let x = -presented.position.x
        s.cancelReveal()
        e.pagerOffset = e.rightToLeft ? x - LayoutEngine.pagerRest(e, page: e.selectedPage, width: pageWidth(e)) : CGFloat(e.selectedPage) * pageWidth(e) - x
        e.scrollOffset.x = x
        applyScroll(e)
    }

    private func touchPages(_ e: Element) {
        func touch(_ x: Element) {
            for c in x.children where c.kind.isTransparent {
                c.touched = true
                touch(c)
            }
        }
        touch(e)
    }

    private func trackPager(_ e: Element, _ delta: CGFloat) {
        let width = pageWidth(e)
        guard width > 0 else { return }
        let selected = e.selectedPage
        let pages = e.layoutChildren
        let offset = LoomPaging.offset(e.pagerOffset, adding: delta, selected: selected, count: pages.count, width: width)
        if let neighbor = LoomPaging.neighbor(of: selected, offset: offset) {
            if e.pagerKeep != neighbor {
                e.pagerKeep = neighbor
                touchPages(e)
                let resized = pages[neighbor].resizeDeferred
                if resized { pages[neighbor].invalidateLayout() }
                if layoutEngine.holdsLayout(in: pages[neighbor]) {
                    layOutHeldChanges()
                    if e.selectedPage == selected, e.pageCount == pages.count { e.pagerOffset = offset }
                    if !pages[neighbor].rendered { applyScroll(e) }
                    return
                }
                e.pagerOffset = offset
                if resized { layoutEngine.layout(runtime.root, in: bounds.size) }
            }
            e.pagerOffset = offset
            if !pages[neighbor].rendered {
                applyScroll(e)
                return
            }
        }
        e.pagerOffset = offset
        e.scrollOffset.x = LayoutEngine.pagerScroll(e, page: selected, offset: e.pagerOffset, width: width)
        applyScroll(e)
        firePage(e, position: CGFloat(selected) - e.pagerOffset / width, animated: false)
    }

    func layOutHeldChanges() {
        revealsHeldLayouts = true
        updateNow()
        guard revealsHeldLayouts else { return }
        revealsHeldLayouts = false
        layoutEngine.layout(runtime.root, in: bounds.size)
    }

    private func settlePager(_ e: Element, to target: Int) {
        let width = pageWidth(e)
        let selected = e.selectedPage
        let from = e.scrollOffset.x
        e.pagerOffset = 0
        e.revealAnimationFrom = from
        if target != selected {
            if e.style.binding != nil {
                runtime.writeBinding(e, .int(target))
            } else if let a = e.style.onChange {
                runtime.perform(action: a, on: e, arguments: [.int(target)])
            }
            firePage(e, position: CGFloat(target), animated: true, flush: false)
            updateNow()
            if e.selectedPage == target { return }
            firePage(e, position: CGFloat(e.selectedPage), animated: true)
        } else {
            firePage(e, position: CGFloat(selected), animated: true)
        }
        let rest = LayoutEngine.pagerRest(e, page: e.selectedPage, width: width)
        if rest == from {
            e.revealAnimationFrom = .nan
            pagerSettled(e)
            return
        }
        e.scrollOffset.x = rest
        applyScroll(e)
    }

    func pagerSettled(_ e: Element) {
        if paging.isPaging, pagerTarget === e { return }
        guard e.pagerKeep >= 0 else { return }
        e.pagerKeep = -1
        touchPages(e)
        applyScroll(e)
    }

    func endPaging() {
        paging.reset()
        guard let e = pagerTarget, e.pagerOffset != 0 || e.pagerKeep >= 0 else { return }
        pagerTarget = nil
        (e.renderObject as? ScrollLayer)?.cancelReveal()
        e.revealAnimationFrom = .nan
        e.pagerOffset = 0
        e.pagerKeep = -1
        e.scrollOffset.x = LayoutEngine.pagerRest(e, page: e.selectedPage, width: pageWidth(e))
        touchPages(e)
        applyScroll(e)
        firePage(e, position: CGFloat(e.selectedPage), animated: false)
    }

    private func firePage(_ e: Element, position: CGFloat, animated: Bool, flush: Bool = true) {
        guard let a = e.style.onPage else { return }
        runtime.perform(action: a, on: e, arguments: [.double(Double(position)), .bool(animated)])
        if flush, runtime.hasPendingChanges { updateNow() }
    }
}
