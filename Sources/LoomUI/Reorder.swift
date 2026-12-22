import AppKit
import LoomCore

final class LoomLift {
    let host: LoomRaisedView
    var plate: CALayer { host.content }
    let content = CALayer()
    let shape = CAShapeLayer()

    init(host: LoomRaisedView) {
        self.host = host
        let still: [String: CAAction] = ["bounds": NSNull(), "position": NSNull(), "sublayers": NSNull(), "backgroundColor": NSNull(), "path": NSNull(), "mask": NSNull()]
        plate.anchorPoint = .zero
        plate.actions = still
        content.anchorPoint = .zero
        content.actions = still
        shape.anchorPoint = .zero
        shape.actions = still
        plate.addSublayer(content)
        plate.mask = shape
    }

    func move(to target: CGPoint, animation: CABasicAnimation?, key: String) {
        let offset = CGPoint(x: plate.position.x - target.x, y: plate.position.y - target.y)
        guard offset != .zero else { return }
        plate.position = target
        if let animation {
            animation.fromValue = NSValue(point: offset)
            animation.toValue = NSValue(point: .zero)
            animation.isAdditive = true
            plate.add(animation, forKey: key)
        }
        for view in host.subviews {
            view.setFrameOrigin(CGPoint(x: view.frame.minX - offset.x, y: view.frame.minY - offset.y))
            if let animation {
                if view.layer == nil { view.wantsLayer = true }
                view.layer?.add(animation, forKey: key)
            }
        }
    }

    var plateFrame: CGRect {
        get { plate.frame }
        set {
            if plate.frame != newValue { plate.frame = newValue }
            let inner = CGRect(origin: .zero, size: newValue.size)
            if content.frame != inner { content.frame = inner }
            if shape.frame != inner { shape.frame = inner }
        }
    }

}

final class LoomReorder {
    weak var forEach: Element?
    weak var group: Element?
    weak var container: Element?
    let from: Int
    var hole: Int
    var order: [Int]?
    var range: ClosedRange<Int>
    var down: CGPoint
    let rowTop: CGFloat
    let rowBottom: CGFloat
    let horizontal: Bool
    let grid: Bool
    let lazy: Bool
    let hold: Bool
    var holding: DispatchWorkItem?
    var pointer: CGPoint = .zero
    var slots: [CGRect] = []
    var active = false
    var followed = false
    var landing = false
    var sliding = false
    var lift: LoomLift?
    var gap: CALayer?
    weak var cardHost: CALayer?
    weak var clip: Element?
    var liftColor: CGColor?
    var gapColor: CGColor?
    var shapeKey: (CGRect, CGFloat)?
    var startOrigin: CGPoint?

    init(forEach: Element, group: Element, container: Element, from: Int, down: CGPoint, rowTop: CGFloat, rowBottom: CGFloat, horizontal: Bool, hold: Bool, grid: Bool = false, lazy: Bool = false) {
        self.grid = grid
        self.lazy = lazy
        self.forEach = forEach
        self.group = group
        self.container = container
        self.from = from
        self.hole = from
        self.range = from...from
        self.down = down
        self.rowTop = rowTop
        self.rowBottom = rowBottom
        self.horizontal = horizontal
        self.hold = hold
    }

    func main(_ p: CGPoint) -> CGFloat { horizontal ? p.x : p.y }
    func main(_ r: CGRect) -> (CGFloat, CGFloat) { horizontal ? (r.minX, r.maxX) : (r.minY, r.maxY) }
    var slide: LoomCurve { hold ? LoomView.stripSlide : LoomView.reorderSlide }
}

extension LoomView {
    public var isReordering: Bool { reorder != nil }

    static let reorderSlide = LoomCurve(kind: .timing("default"), duration: 0.25, delay: 0)
    static let reorderDrop = 0.25
    static let reorderCorners = 0.18
    static let stripSlide = LoomCurve(kind: .timing("easeOut"), duration: 0.2, delay: 0)

    func reorderItem(at p: CGPoint) -> (forEach: Element, group: Element)? {
        guard let (e, _) = hit(runtime.root, p, { _ in true }) else { return nil }
        if let (control, _) = hit(runtime.root, p, isInteractive), [.toggle, .slider, .stepSlider, .textField].contains(control.kind) { return nil }
        return reorderItem(containing: e)
    }

    func reorderItem(containing e: Element) -> (forEach: Element, group: Element)? {
        var x: Element? = e
        while let g = x {
            if g.kind == .group, let fe = g.parent, fe.kind == .forEach, fe.style.onMove != nil { return (fe, g) }
            x = g.parent
        }
        return nil
    }

    func movable(_ group: Element) -> Bool {
        !group.style.moveDisabled && !group.children.contains {
            switch $0.kind {
            case .conditional, .group, .bind: !movable($0)
            default: $0.style.moveDisabled
            }
        }
    }

    func reorderIndex(_ fe: Element, _ group: Element) -> Int? {
        fe.isLazy ? group.locals.last?.asInt : fe.children.firstIndex(where: { $0 === group })
    }

    func moveRange(_ fe: Element, around index: Int) -> ClosedRange<Int>? {
        if fe.isLazy {
            guard index >= 0, index < fe.rowCount, let row = fe.lazyRows?[index], movable(row) else { return nil }
            let (start, header) = fe.gridSectionStart(index)
            guard !header else { return nil }
            var end = fe.rowCount - 1
            if let s = fe.sectionRows, let next = s.first(where: { $0 > index }) { end = next - 1 }
            var lo = start, hi = end
            if let rows = fe.lazyRows {
                var k = index
                while k > start, let r = rows[k - 1] { if !movable(r) { lo = k; break }; k -= 1 }
                k = index
                while k < end, let r = rows[k + 1] { if !movable(r) { hi = k; break }; k += 1 }
            }
            return lo...hi
        }
        let rows = fe.children
        guard rows.indices.contains(index), movable(rows[index]) else { return nil }
        var lo = index, hi = index
        while lo > 0, movable(rows[lo - 1]) { lo -= 1 }
        while hi < rows.count - 1, movable(rows[hi + 1]) { hi += 1 }
        return lo...hi
    }

    func slotRect(_ group: Element) -> CGRect? {
        var r: CGRect?
        for c in group.layoutChildren {
            let f = frameInRoot(c)
            r = r.map { $0.union(f) } ?? f
        }
        return r
    }

    private func localSlot(_ group: Element, in container: Element) -> CGRect? {
        var slot = CGRect.null
        for c in group.layoutChildren {
            var f = c.frame
            if c.mirroredInParent { f.origin.x = LayoutEngine.mirrorWidth(container) - f.maxX }
            slot = slot.union(f)
        }
        return slot.isNull ? nil : slot
    }

    static func lineIsHorizontal(_ container: Element) -> Bool {
        container.kind == .hstack || container.kind == .hscroll || container.kind == .hlist
    }

    func reorderMouseDown(_ p: CGPoint) {
        reorder?.holding?.cancel()
        reorder = nil
        guard let (fe, group) = reorderItem(at: p), let container = group.layoutChildren.first?.layoutParent, let rect = slotRect(group), let from = reorderIndex(fe, group), let range = moveRange(fe, around: from) else { return }
        let horizontal = LoomView.lineIsHorizontal(container)
        let hold = fe.style.hold
        let r = LoomReorder(forEach: fe, group: group, container: container, from: from, down: p, rowTop: horizontal ? rect.minX : rect.minY, rowBottom: horizontal ? rect.maxX : rect.maxY, horizontal: horizontal, hold: hold, grid: fe.isLazyGrid || container.kind == .grid && group.layoutChildren.count == 1, lazy: fe.isLazy)
        r.pointer = p
        r.range = range
        reorder = r
        guard hold else { return }
        let item = DispatchWorkItem { [weak self, weak r] in
            guard let self, let r, self.reorder === r, !r.active, !r.landing else { return }
            r.holding = nil
            let now = r.pointer
            guard abs(now.x - r.down.x) <= 2, abs(now.y - r.down.y) <= 2 else {
                self.reorder = nil
                return
            }
            r.down = now
            guard self.beginReorder(r) else {
                self.reorder = nil
                return
            }
            self.cancelPressForReorder()
        }
        r.holding = item
        LoomView.scheduleLongPressWork(LoomView.longPressDelay, item)
    }

    func reorderMouseDragged(_ p: CGPoint) -> Bool {
        guard let r = reorder, !r.landing else { return false }
        if !r.active {
            if r.hold {
                r.pointer = p
                return false
            }
            if r.grid {
                guard hypot(p.x - r.down.x, p.y - r.down.y) > 4 else { return false }
            } else {
                let m = r.main(p)
                guard m < r.rowTop || m >= r.rowBottom else { return false }
            }
            guard beginReorder(r) else {
                reorder = nil
                return false
            }
            return true
        }
        autoscrollReorder(r, p)
        followReorder(r, p)
        updateHole(r, p)
        return true
    }

    func reorderMouseUp() -> Bool {
        guard let r = reorder else { return false }
        guard r.active, !r.landing else {
            if !r.active {
                r.holding?.cancel()
                reorder = nil
            }
            return r.landing
        }
        dropReorder(r)
        return true
    }

    private func beginReorder(_ r: LoomReorder) -> Bool {
        guard let fe = r.forEach, let group = r.group, let container = r.container, let rect = slotRect(group) else { return false }
        if !r.lazy {
            var end: CGFloat = 0
            r.slots = fe.children.map { row in
                let slot = localSlot(row, in: container) ?? CGRect(x: r.horizontal ? end : 0, y: r.horizontal ? 0 : end, width: 0, height: 0)
                end = r.main(slot).1
                return slot
            }
        }
        let lift = LoomLift(host: raisedLayerHost(forLift: true))
        lift.plateFrame = rect
        r.startOrigin = lift.plate.position
        r.lift = lift
        r.order = fe.displayOrder
        addSubview(lift.host)
        r.active = true
        renderer.lifted = group
        renderer.liftHost = lift.content
        touch(group)
        updateForReorder(animation: 0, curve: nil)
        return true
    }

    private func touch(_ group: Element) {
        group.touched = true
        group.forEachDescendant { $0.touched = true }
        var p = group.parent
        while let x = p { x.touched = true; p = x.parent }
    }

    private func placeLiftedNatives(_ r: LoomReorder) {
        guard let lift = r.lift, let group = r.group else { return }
        group.forEachDescendant { d in
            guard let control = nativeControl(for: d), let l = d.renderObject as? CALayer, l.superlayer != nil else { return }
            let v = control.view
            if v.superview !== lift.host { lift.host.addSubview(v) }
            let frame = control.frame(for: l.convert(l.bounds, to: lift.host.layer))
            if v.frame != frame { v.frame = frame }
        }
    }

    private func scrollAncestor(_ e: Element, horizontal: Bool = false) -> Element? {
        var p: Element? = e
        while let x = p {
            if x.kind == (horizontal ? .hscroll : .scroll) { return x }
            p = x.parent
        }
        return nil
    }

    private func contentOrigin(_ container: Element) -> CGPoint {
        var o = frameInRoot(container).origin
        if container.kind.isScroll {
            o.x -= container.scrollOffset.x
            o.y -= container.scrollOffset.y
        }
        return o
    }

    private func followReorder(_ r: LoomReorder, _ p: CGPoint) {
        guard let lift = r.lift, let container = r.container else { return }
        var target = lift.plate.position
        if r.grid {
            guard let start = r.startOrigin else { return }
            target = CGPoint(x: (start.x + p.x - r.down.x).rounded(), y: (start.y + p.y - r.down.y).rounded())
        } else if r.horizontal {
            var left: CGFloat = -.infinity
            if let s = scrollAncestor(container, horizontal: true) { left = frameInRoot(s).minX - s.scrollOffset.x }
            target.x = max(left, (r.rowTop + p.x - r.down.x).rounded())
        } else {
            var top: CGFloat = 0
            if let s = scrollAncestor(container) { top = frameInRoot(s).minY - s.scrollOffset.y }
            target.y = max(top, (r.rowTop + p.y - r.down.y).rounded())
        }
        guard target != lift.plate.position else { return }
        var spring: CASpringAnimation?
        if !r.followed && !r.grid && !(r.horizontal && r.hold) {
            let a = CASpringAnimation(keyPath: "position")
            a.mass = 3
            a.stiffness = 1000
            a.damping = 500
            a.duration = 0.5
            a.speed = Float(0.5 / 0.2)
            a.timingFunction = CAMediaTimingFunction(name: .linear)
            spring = a
        }
        lift.move(to: target, animation: spring, key: "loom.reorder.follow")
        r.followed = true
    }

    private func autoscrollReorder(_ r: LoomReorder, _ p: CGPoint) {
        guard let container = r.container, let s = scrollAncestor(container, horizontal: r.horizontal) else { return }
        let f = frameInRoot(s)
        if r.horizontal {
            let dx = p.x < f.minX ? p.x - f.minX : (p.x > f.maxX ? p.x - f.maxX : 0)
            if dx != 0 { scroll(s, byX: dx) }
            return
        }
        let dy = p.y < f.minY ? p.y - f.minY : (p.y > f.maxY ? p.y - f.maxY : 0)
        if dy != 0 { scroll(s, by: dy) }
    }

    private func updateHole(_ r: LoomReorder, _ p: CGPoint) {
        guard let fe = r.forEach, let container = r.container else { return }
        let origin = contentOrigin(container)
        var index = r.hole
        let mirrored = r.group?.layoutChildren.first?.mirroredInParent == true
        let x = mirrored ? LayoutEngine.mirrorWidth(container) - (p.x - origin.x) : p.x - origin.x
        let y = r.horizontal ? x : p.y - origin.y
        if r.lazy {
            let local = CGPoint(x: x - container.style.logicalPadding.leading, y: p.y - origin.y - container.style.padding.top)
            guard let i = r.grid ? fe.gridIndex(at: local) : fe.lazyIndex(atMain: r.horizontal ? local.x : local.y) else { return }
            index = i
        } else if r.slots.isEmpty {
            return
        } else if r.grid {
            guard let i = r.slots.firstIndex(where: { $0.contains(CGPoint(x: x, y: y)) }) else { return }
            index = i
        } else if y < r.main(r.slots[0]).0 {
            index = 0
        } else if y >= r.main(r.slots[r.slots.count - 1]).1 {
            index = r.slots.count - 1
        } else {
            var a = 0, b = r.slots.count
            while a < b {
                let m = (a + b) / 2
                if r.main(r.slots[m]).1 <= y { a = m + 1 } else { b = m }
            }
            if a < r.slots.count, y >= r.main(r.slots[a]).0 { index = a }
        }
        index = min(max(index, r.range.lowerBound), r.range.upperBound)
        if r.lazy {
            let step = index < r.hole ? -1 : 1
            var reached = r.hole
            while reached != index, let row = runtime.realize(fe, row: reached + step), movable(row) { reached += step }
            index = reached
        }
        guard index != r.hole, runtime.moveRow(fe, from: r.hole, to: index) else { return }
        r.hole = index
        r.order = fe.displayOrder
        r.sliding = true
        updateForReorder(animation: r.slide.duration, curve: r.slide)
        r.sliding = false
        guard let slot = r.group.flatMap({ slotRect($0) }) else { return }
        styleLift(r, slot: slot, animated: true)
        placeGap(r, slot: slot, animated: true)
    }

    private func dropReorder(_ r: LoomReorder) {
        guard let lift = r.lift, let group = r.group, let dest = slotRect(group) else {
            cancelReorder(revert: false)
            return
        }
        r.landing = true
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self, weak r] in
            guard let self = self, let r = r, self.reorder === r else { return }
            self.landReorder(r, emit: true)
        }
        let a = CABasicAnimation(keyPath: "position")
        a.duration = r.hold ? LoomView.stripSlide.duration : LoomView.reorderDrop
        a.timingFunction = CAMediaTimingFunction(name: r.hold ? .easeOut : .default)
        lift.move(to: dest.origin, animation: a, key: "loom.reorder.drop")
        CATransaction.commit()
    }

    func landReorder(_ r: LoomReorder, emit: Bool) {
        reorder = nil
        renderer.lifted = nil
        renderer.liftHost = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        r.gap?.removeFromSuperlayer()
        r.gap = nil
        if let lift = r.lift {
            for v in lift.host.subviews {
                v.layer?.removeAnimation(forKey: "loom.reorder.follow")
                v.layer?.removeAnimation(forKey: "loom.reorder.drop")
                let f = convert(v.frame, from: lift.host)
                addSubview(v, positioned: .below, relativeTo: lift.host)
                v.frame = f
            }
        }
        if let group = r.group { touch(group) }
        CATransaction.commit()
        updateForReorder(animation: 0, curve: nil)
        r.lift?.host.removeFromSuperview()
        r.lift = nil
        guard emit, let fe = r.forEach, r.hole != r.from else { return }
        runtime.performMove(fe, from: r.from, to: r.hole)
    }

    func cancelReorder(revert: Bool) {
        guard let r = reorder else { return }
        guard r.active else {
            r.holding?.cancel()
            reorder = nil
            return
        }
        r.lift?.plate.removeAllAnimations()
        if revert, let fe = r.forEach, r.hole != r.from, runtime.moveRow(fe, from: r.hole, to: r.from) { r.hole = r.from }
        landReorder(r, emit: false)
    }

    func syncReorder() {
        guard let r = reorder else { return }
        if !r.landing, let group = r.group, isBusy(group) {
            cancelReorder(revert: true)
            return
        }
        guard r.active else { return }
        guard let fe = r.forEach, let group = r.group, group.parent === fe, reorderIndex(fe, group) == r.hole, fe.displayOrder == r.order else {
            cancelReorder(revert: false)
            return
        }
        if let lift = r.lift, lift.host.frame != bounds { lift.host.frame = bounds }
        placeLiftedNatives(r)
        guard !r.sliding, let slot = slotRect(group) else { return }
        refreshLiftStyle(r)
        styleLift(r, slot: slot, animated: false)
        placeGap(r, slot: slot, animated: false)
    }

    private func background(of e: Element?) -> (Element, CGColor)? {
        var p = e
        while let x = p {
            if let c = theme.colorOrNil(x.style.background) { return (x, c) }
            p = x.parent
        }
        return nil
    }

    private func clipAncestor(_ e: Element?) -> Element? {
        var p = e
        while let x = p {
            if x.style.clip && x.style.cornerRadius > 0 { return x }
            p = x.parent
        }
        return nil
    }

    private func refreshLiftStyle(_ r: LoomReorder) {
        if r.hold || r.horizontal {
            r.liftColor = nil
            r.cardHost = nil
            r.gapColor = nil
            r.clip = nil
            r.shapeKey = nil
            return
        }
        r.liftColor = background(of: r.container)?.1 ?? theme.color(nil, default: "background")
        if let (card, _) = background(of: r.container), let host = card.renderObject as? CALayer {
            r.cardHost = host
            r.gapColor = background(of: card.parent)?.1 ?? theme.color(nil, default: "background")
        } else {
            r.cardHost = nil
            r.gapColor = nil
        }
        r.clip = clipAncestor(r.container)
        r.shapeKey = nil
    }

    private func styleLift(_ r: LoomReorder, slot: CGRect, animated: Bool) {
        guard let lift = r.lift else { return }
        let plate = lift.plate
        if plate.backgroundColor != r.liftColor { plate.backgroundColor = r.liftColor }
        var key = CGRect.zero
        var radius: CGFloat = 0
        if let k = r.clip {
            let card = frameInRoot(k).offsetBy(dx: -slot.minX, dy: -slot.minY)
            radius = min(k.style.cornerRadius, card.width / 2, card.height / 2)
            let plain = card.minX <= 0 && card.maxX >= slot.width && card.minY <= -radius && card.maxY >= slot.height + radius
            key = plain ? .zero : card
        }
        let shape = (key, radius)
        if let old = r.shapeKey, old.0 == shape.0, old.1 == shape.1, lift.shape.path != nil { return }
        r.shapeKey = shape
        let path = key == .zero ? CGPath(rect: plate.bounds, transform: nil) : CGPath(roundedRect: key, cornerWidth: radius, cornerHeight: radius, transform: nil)
        if animated, let old = lift.shape.presentation()?.path ?? lift.shape.path, old != path {
            let a = CABasicAnimation(keyPath: "path")
            a.fromValue = old
            a.toValue = path
            a.duration = LoomView.reorderCorners
            a.timingFunction = CAMediaTimingFunction(name: .easeOut)
            lift.shape.add(a, forKey: "loom.reorder.corners")
        }
        lift.shape.path = path
    }

    private func placeGap(_ r: LoomReorder, slot: CGRect, animated: Bool) {
        guard let host = r.cardHost, let color = r.gapColor else {
            r.gap?.removeFromSuperlayer()
            r.gap = nil
            return
        }
        let gap: CALayer
        if let g = r.gap, g.superlayer === host {
            gap = g
        } else {
            r.gap?.removeFromSuperlayer()
            gap = CALayer()
            gap.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
            gap.anchorPoint = .zero
            host.insertSublayer(gap, at: 0)
            r.gap = gap
            renderer.reorderGap = gap
        }
        if gap.backgroundColor != color { gap.backgroundColor = color }
        let frame = host.convert(slot, from: content)
        let old = gap.frame
        guard old != frame else { return }
        gap.frame = frame
        if animated, old.size == frame.size {
            renderer.slideAdditively(gap, from: old.origin, to: frame.origin, curve: LoomView.reorderSlide)
        }
    }

    func moveActions(for e: Element) -> [NSAccessibilityCustomAction] {
        guard reorder == nil, let (fe, group) = reorderItem(containing: e), let index = reorderIndex(fe, group), let range = moveRange(fe, around: index) else { return [] }
        let horizontal = group.layoutChildren.first?.layoutParent.map(LoomView.lineIsHorizontal) ?? false
        var result: [NSAccessibilityCustomAction] = []
        if index > range.lowerBound {
            result.append(NSAccessibilityCustomAction(name: horizontal ? localizedMove("VoiceOver.Common.MoveEarlier", "Move Earlier") : localizedMove("VoiceOver.Common.MoveUp", "Move Up"), handler: { [weak self, weak group] in
                guard let self = self, let group = group else { return false }
                return self.accessibilityMove(group, by: -1)
            }))
        }
        if index < range.upperBound {
            result.append(NSAccessibilityCustomAction(name: horizontal ? localizedMove("VoiceOver.Common.MoveLater", "Move Later") : localizedMove("VoiceOver.Common.MoveDown", "Move Down"), handler: { [weak self, weak group] in
                guard let self = self, let group = group else { return false }
                return self.accessibilityMove(group, by: 1)
            }))
        }
        return result
    }

    private func localizedMove(_ key: String, _ fallback: String) -> String {
        let s = runtime.environment?.localized(key) ?? key
        return s == key ? fallback : s
    }

    func accessibilityMove(_ group: Element, by offset: Int) -> Bool {
        guard reorder == nil, let fe = group.parent, fe.kind == .forEach, fe.style.onMove != nil, let from = reorderIndex(fe, group) else { return false }
        let to = from + offset
        guard let range = moveRange(fe, around: from), range.contains(to), runtime.moveRow(fe, from: from, to: to) else { return false }
        updateForReorder(animation: 0, curve: nil)
        runtime.performMove(fe, from: from, to: to)
        NSAccessibility.post(element: self, notification: .layoutChanged)
        return true
    }
}
