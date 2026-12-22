import AppKit
import LoomCore

struct LoomScrollRequest {
    enum Target {
        case anchor(String, offset: CGFloat)
        case reveal(gap: CGFloat)
        case offset(CGFloat)
        case by(CGFloat)
    }

    let id: String
    let target: Target
    let animated: Bool
}

extension LoomView {
    static let installScrollLibrary: Void = {
        LoomStandardLibrary.pluginActions["scroll.to"] = { args, call in
            guard let view = call.origin as? LoomView, let id = args.first?.asString else { return }
            let anchor = args.count > 1 ? args[1].asString ?? "" : ""
            let animated = args.count > 2 ? args[2].isTruthy : true
            let offset = args.count > 3 ? args[3].asDouble ?? 0 : 0
            view.requestScroll(LoomScrollRequest(id: id, target: .anchor(anchor, offset: offset.isFinite ? CGFloat(offset) : 0), animated: animated))
        }
        LoomStandardLibrary.pluginActions["scroll.by"] = { args, call in
            guard let view = call.origin as? LoomView, let id = args.first?.asString else { return }
            guard args.count > 1, let delta = args[1].asDouble, delta.isFinite else { return }
            let animated = args.count > 2 ? args[2].isTruthy : true
            view.requestScroll(LoomScrollRequest(id: id, target: .by(CGFloat(delta)), animated: animated))
        }
        LoomStandardLibrary.pluginActions["scroll.toOffset"] = { args, call in
            guard let view = call.origin as? LoomView, let id = args.first?.asString else { return }
            guard args.count > 1, let offset = args[1].asDouble, offset.isFinite else { return }
            let animated = args.count > 2 ? args[2].isTruthy : true
            view.requestScroll(LoomScrollRequest(id: id, target: .offset(CGFloat(offset)), animated: animated))
        }
        LoomStandardLibrary.pluginActions["scroll.reveal"] = { args, call in
            guard let view = call.origin as? LoomView, let id = args.first?.asString else { return }
            let gap = args.count > 1 ? args[1].asDouble ?? 0 : 0
            let animated = args.count > 2 ? args[2].isTruthy : true
            view.requestScroll(LoomScrollRequest(id: id, target: .reveal(gap: gap.isFinite ? CGFloat(gap) : 0), animated: animated))
        }
    }()

    func requestScroll(_ request: LoomScrollRequest) {
        scrollRequests.append(request)
        loomRuntimeNeedsFlush(runtime)
    }

    func performScrollRequests() {
        let requests = scrollRequests
        scrollRequests.removeAll()
        guard !requests.isEmpty else { return }
        updateNow()
        for request in requests { performScroll(request) }
    }

    private func performScroll(_ request: LoomScrollRequest) {
        var found = element(id: request.id)
        if found == nil, runtime.realizeRow(withId: request.id) != nil {
            updateNow()
            found = element(id: request.id)
        }
        guard let target = found, !target.style.hidden else { return }
        if runtime.hasPagers, let page = target.hiddenPage, layoutEngine.holdsLayout(in: page) {
            layoutEngine.releaseHeldLayouts(in: page)
            layOutHeldChanges()
        }
        switch request.target {
        case let .offset(offset):
            guard target.kind.isScroll else { return }
            scrollAxis(target, to: target.leadingScrollOffset(offset), animated: request.animated)
        case let .by(delta):
            guard target.kind.isScroll else { return }
            let current = target.kind == .hscroll ? target.leadingScrollOffset(target.scrollOffset.x) : target.scrollOffset.y
            scrollAxis(target, to: target.leadingScrollOffset(current + delta), animated: request.animated)
        case let .reveal(gap): revealRow(target, gap: gap, animated: request.animated)
        case let .anchor(anchor, offset):
            if target.kind.isScroll {
                scrollToEdge(target, anchor: anchor, animated: request.animated)
            } else {
                scrollToElement(target, anchor: anchor, offset: offset, animated: request.animated)
            }
        }
    }

    private func revealRow(_ row: Element, gap: CGFloat, animated: Bool) {
        var ancestor = row.layoutParent
        while let parent = ancestor, parent.kind != .scroll { ancestor = parent.layoutParent }
        guard let scroll = ancestor else { return }
        let frame = absoluteFrame(row), viewport = absoluteFrame(scroll)
        if frame.minY >= viewport.minY + scroll.contentInsetTop, frame.maxY <= viewport.maxY - scroll.contentInsetBottom { return }
        scrollAxis(scroll, to: frame.minY - viewport.minY + scroll.scrollOffset.y - scroll.contentInsetTop - gap, animated: animated)
    }

    func scrollAxis(_ scroll: Element, to offset: CGFloat, animated: Bool) {
        if scroll.kind == .hscroll {
            let current = scroll.scrollOffset.x
            let target = min(max(0, offset), max(0, scroll.contentSize.width - scroll.frame.width))
            if !scroll.isPager {
                if !animated {
                    (scroll.renderObject as? ScrollLayer)?.cancelReveal()
                } else if target != current {
                    scroll.revealAnimationFrom = visualScrollOffset(of: scroll).x
                }
            }
            self.scroll(scroll, byX: target - current)
        } else {
            self.scroll(scroll, toOffset: offset, animated: animated)
        }
    }

    private func scrollToEdge(_ scroll: Element, anchor: String, animated: Bool) {
        let end: Bool
        switch anchor {
        case "bottom", "trailing", "end": end = true
        default: end = false
        }
        if scroll.kind == .hscroll {
            scrollAxis(scroll, to: scroll.leadingScrollOffset(end ? max(0, scroll.contentSize.width - scroll.frame.width) : 0), animated: animated)
        } else {
            scrollAxis(scroll, to: end ? scroll.maxScrollOffset : 0, animated: animated)
            if end { scroll.sticksToBottom = true }
        }
    }

    private func scrollToElement(_ e: Element, anchor: String, offset: CGFloat, animated: Bool) {
        var p = e.layoutParent
        while let x = p, !x.kind.isScroll { p = x.layoutParent }
        guard let scroll = p else { return }
        let frame = absoluteFrame(e)
        let viewport = absoluteFrame(scroll)
        let horizontal = scroll.kind == .hscroll
        let start = horizontal ? frame.minX - viewport.minX + scroll.scrollOffset.x : frame.minY - viewport.minY + scroll.scrollOffset.y - scroll.contentInsetTop
        let length = horizontal ? frame.width : frame.height
        let visible = horizontal ? scroll.frame.width : scroll.frame.height - scroll.contentInsetTop - scroll.contentInsetBottom
        let current = horizontal ? scroll.scrollOffset.x : scroll.scrollOffset.y
        let mirrored = horizontal && scroll.rightToLeft && !scroll.isPager
        let target: CGFloat
        switch anchor {
        case "top", "leading", "start": target = mirrored ? start + length - visible : start
        case "center": target = start - (visible - length) / 2
        case "bottom", "trailing", "end": target = mirrored ? start : start + length - visible
        default:
            if start < current { target = start }
            else if start + length > current + visible { target = min(start, start + length - visible) }
            else { return }
        }
        scrollAxis(scroll, to: target + (mirrored ? -offset : offset), animated: animated)
    }
}
