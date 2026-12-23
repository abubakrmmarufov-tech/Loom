import LoomCore

struct LoomMinimalRevealAlignment {
    typealias Edge = LoomRevealEdge

    let row: Element
    let scroll: Element
    let edge: LoomRevealEdge
    let previous: Element?
    let presentedOffset: CGFloat?

    func animationStart() -> (offset: CGFloat, near: Bool)? {
        LoomMinimalRevealMath.animationStart(
            presentedOffset: presentedOffset,
            target: scroll.scrollOffset.y,
            viewportHeight: scroll.frame.height,
            maxScrollOffset: scroll.maxScrollOffset
        )
    }

    func target(in view: LoomView) -> (offset: CGFloat, canAnimate: Bool) {
        let frame = view.absoluteFrame(row)
        let viewport = view.absoluteFrame(scroll)
        return LoomMinimalRevealMath.targetOffset(
            rowMinY: frame.minY,
            rowHeight: frame.height,
            viewportMinY: viewport.minY,
            viewportHeight: viewport.height,
            scrollOffsetY: scroll.scrollOffset.y,
            contentSizeHeight: scroll.contentSize.height,
            insetTop: scroll.contentInsetTop,
            insetBottom: scroll.contentInsetBottom,
            maxScrollOffset: scroll.maxScrollOffset,
            edge: edge,
            previousHeight: previous?.frame.height ?? 0
        )
    }
}

extension LoomView {
    static var revealSerial = 0

    public func pulseFocus(id: String, since: TimeInterval) {
        if hasPendingUpdate { updateNow() }
        guard let layer = element(id: id)?.renderObject as? LoomLayer else { return }
        LoomRevealMotion.pulse(layer, since: since)
    }

    public func contentOffset(of id: String, in scroll: Element) -> CGFloat? {
        func find(_ e: Element) -> Element? {
            for c in e.children {
                if c.style.id == id { return c }
                if let d = find(c) { return d }
            }
            return nil
        }
        updateNow()
        if find(scroll) == nil, runtime.realizeRow(withId: id) != nil { updateNow() }
        guard let row = find(scroll), !row.style.hidden else { return nil }
        return LoomRevealRuntimePlan.revealContentOffset(rowMinY: absoluteFrame(row).minY, scrollMinY: absoluteFrame(scroll).minY, scrollOffsetY: scroll.scrollOffset.y)
    }

    @discardableResult
    public func reveal(id: String, animated: Bool = true, flash: Bool = true) -> Bool {
        cancelPendingMinimalReveal()
        updateNow()
        if element(id: id) == nil, runtime.realizeRow(withId: id) != nil { updateNow() }
        guard let row = element(id: id), !row.style.hidden else { return false }
        guard let scroll = LoomRevealFlashGeometry.scrollAncestor(row) else {
            if flash { flashRow(row, in: nil, delay: 0) }
            return true
        }
        let layer = scroll.renderObject as? ScrollLayer
        layer?.cancelReveal(keepMotion: true)
        let frame = LoomRevealFlashGeometry.revealRowFrame(row, absoluteFrame: absoluteFrame)
        let rowY = LoomRevealRuntimePlan.revealContentOffset(rowMinY: frame.minY, scrollMinY: absoluteFrame(scroll).minY, scrollOffsetY: scroll.scrollOffset.y)
        let geometry = LoomRevealGeometry(viewport: scroll.frame.height, insetTop: scroll.contentInsetTop, insetBottom: scroll.contentInsetBottom, contentHeight: scroll.contentSize.height, scale: window?.loomRasterScale ?? LoomRevealRuntimePlan.defaultRasterScale)
        guard let target = geometry.centeredOffset(rowY: rowY, rowHeight: frame.height), target != scroll.scrollOffset.y else {
            if flash { flashRow(row, in: scroll, delay: 0) }
            return true
        }
        guard animated, let layer else {
            self.scroll(scroll, toOffset: target, animated: false)
            if flash { flashRow(row, in: scroll, delay: 0) }
            return true
        }
        let current = scroll.scrollOffset.y + layer.residualOffsetY()
        guard let (from, near) = LoomMinimalRevealMath.animationStart(presentedOffset: current, target: target, viewportHeight: scroll.frame.height, maxScrollOffset: scroll.maxScrollOffset) else { return false }
        if !near { layer.dropResiduals() }
        let p0 = LoomRevealRuntimePlan.startPosition(near: near, currentPositionY: layer.content.position.y, fromOffset: from)
        layer.revealFrom = CGPoint(x: scroll.scrollOffset.x, y: from)
        layer.revealTarget = target
        releaseHeldPositionForNavigation(scroll)
        navigateScroll(scroll, by: target - scroll.scrollOffset.y)
        guard scroll.scrollOffset.y == target else {
            layer.cancelReveal(keepMotion: true)
            installScrollFlight(layer, bottom: false, target: scroll.scrollOffset.y, from: p0, to: -target,
                                duration: LoomRevealMotion.duration, timing: LoomView.scrollTiming)
            if flash { flashRow(row, in: scroll, delay: 0) }
            return true
        }
        animateReveal(row, in: scroll, layer: layer, target: target, fromPosition: p0, near: near, flash: flash)
        return true
    }

    func anchorDuringScale(_ row: Element, at center: CGFloat) {
        guard let scroll = LoomRevealFlashGeometry.scrollAncestor(row) else { return }
        let frame = absoluteFrame(row)
        let viewport = absoluteFrame(scroll)
        scroll.scrollOffset.y = LoomRevealRuntimePlan.anchoredScrollOffset(
            frameMidY: frame.midY,
            viewportMinY: viewport.minY,
            viewportMaxY: viewport.maxY,
            frameHeight: frame.height,
            insetTop: scroll.contentInsetTop,
            insetBottom: scroll.contentInsetBottom,
            currentOffset: scroll.scrollOffset.y,
            center: center,
            scale: renderer.scale,
            maxScrollOffset: scroll.maxScrollOffset
        )
    }

    private func revealMinimally(id: String, edge: LoomRevealEdge, previous: String?) {
        updateForMinimalReveal()
        guard let row = element(id: id), !row.style.hidden, let scroll = LoomRevealFlashGeometry.scrollAncestor(row) else { return }
        let frame = absoluteFrame(row)
        let viewport = absoluteFrame(scroll)
        let geometry = LoomRevealGeometry(viewport: viewport.height, insetTop: scroll.contentInsetTop, insetBottom: scroll.contentInsetBottom, contentHeight: scroll.contentSize.height, scale: 1)
        if geometry.shows(rowY: frame.minY - viewport.minY, rowHeight: frame.height, offset: scroll.scrollOffset.y) { return }

        if let previous, element(id: previous) == nil, runtime.realizeRow(withId: previous) != nil { updateNow() }
        let previousRow = previous.flatMap { element(id: $0) }
        let layer = scroll.renderObject as? ScrollLayer
        let startPosition = layer?.content.position.y ?? 0
        let presented = layer.map { scroll.scrollOffset.y + $0.residualOffsetY() }
        let alignment = LoomMinimalRevealAlignment(row: row, scroll: scroll, edge: edge, previous: previousRow, presentedOffset: presented)
        let target = alignment.target(in: self).offset
        guard target != scroll.scrollOffset.y else { return }

        layer?.cancelReveal(keepMotion: true)
        releaseHeldPositionForNavigation(scroll)
        navigateScroll(scroll, by: target - scroll.scrollOffset.y, aligning: alignment)
        guard let layer, layer.minimalRevealActive, let start = alignment.animationStart() else { return }
        let settledTarget = scroll.scrollOffset.y
        animateReveal(row, in: scroll, layer: layer, target: settledTarget, fromPosition: LoomRevealRuntimePlan.startPosition(near: start.near, currentPositionY: startPosition, fromOffset: start.offset), near: start.near, flash: false)
    }

    private func animateReveal(_ row: Element, in scroll: Element, layer: ScrollLayer, target: CGFloat, fromPosition p0: CGFloat, near: Bool, flash: Bool) {
        LoomView.revealSerial &+= 1
        layer.installReveal(from: p0, to: target, near: near, offset: scroll.scrollOffset.y, serial: LoomView.revealSerial) { [weak self, weak scroll] in
            guard let self, let scroll else { return }
            self.applyScroll(scroll)
        }
        if flash {
            let pending = flashRow(row, in: scroll, delay: near ? 0 : LoomRevealMotion.duration)
            if !near { layer.pendingRevealFlash = pending }
        }
    }

    public func revealWhenReady(id: String, flash: Bool = true) {
        pendingReveal = LoomPendingReveal(id: id, mode: .centered(flash: flash))
        schedulePendingReveal()
    }

    public func revealMinimalWhenReady(id: String, edge: String, previous: String? = nil) {
        revealMinimalWhenReady(id: id, edge: edge, previous: previous, placementCompletion: nil)
    }

    public func revealMinimalWhenReady(id: String, edge: String, previous: String? = nil, placementCompletion: (() -> Void)?) {
        cancelPendingMinimalReveal()
        guard let edge = LoomRevealEdge(rawValue: edge) else {
            placementCompletion?()
            return
        }
        pendingReveal = LoomPendingReveal(id: id, mode: .minimal(edge: edge, previous: previous), placementCompletion: placementCompletion)
        schedulePendingReveal()
    }

    func cancelPendingMinimalReveal() {
        if pendingReveal?.isMinimal == true { pendingReveal = nil }
    }

    func recheckPendingMinimalReveal() {
        guard let pending = pendingReveal else { return }
        if !pending.recheck(canPlace: element(id: pending.id) != nil || runtime.realizeRow(withId: pending.id) != nil) { pendingReveal = nil }
    }

    func schedulePendingReveal() {
        guard !pendingRevealScheduled, let pending = pendingReveal, pending.isDue(isPresent: element(id: pending.id) != nil) else { return }
        pendingRevealScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let wasPlacing = self.isPlacingMinimalReveal
            defer { self.isPlacingMinimalReveal = wasPlacing }
            if self.pendingReveal === pending, pending.isMinimal {
                self.isPlacingMinimalReveal = true
                self.updateForMinimalReveal()
            }
            self.pendingRevealScheduled = false
            let current = self.pendingReveal
            switch pending.step(replacedBy: current, isPresent: self.element(id: pending.id) != nil, realizes: self.runtime.realizeRow(withId: pending.id) != nil) {
            case .reschedule:
                self.schedulePendingReveal()
            case .wait:
                break
            case let .center(flash):
                self.pendingReveal = nil
                if !self.reveal(id: pending.id, flash: flash), self.pendingReveal == nil { self.pendingReveal = current }
            case let .place(edge, previous):
                let placementCompletion = pending.takePlacementCompletion()
                self.pendingReveal = nil
                self.revealMinimally(id: pending.id, edge: edge, previous: previous)
                placementCompletion?()
            }
        }
    }

    @discardableResult
    private func flashRow(_ row: Element, in scroll: Element?, delay: Double) -> LoomHostLayer {
        let (host, frame) = LoomRevealFlashGeometry.placement(
            row: row, scroll: scroll, boundsWidth: bounds.width, content: content, absoluteFrame: absoluteFrame,
            cardHost: { element in (element.renderObject as? LoomLayer).flatMap { $0 is FlatLayer ? nil : $0 } },
            scrollHost: { ($0.renderObject as? ScrollLayer)?.content }
        )
        let flash = LoomRevealMotion.flash(frame: frame, color: theme.colorOrNil(.token("focus")) ?? theme.color(nil, default: "accent").copy(alpha: LoomRevealRuntimePlan.fallbackFocusAlpha), delay: delay, in: host)
        (host as? LoomLayer)?.revealFlash = flash
        return flash
    }
}
