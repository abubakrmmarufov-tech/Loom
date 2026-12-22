import AppKit
import LoomCore

public enum LoomScrollElasticity { case automatic, none }

public enum LoomLayerScrolling {
    static let unboundedEdge: CGFloat = 1e8
    static let lineScroll: CGFloat = 24
    static let stripLineScroll: CGFloat = 12
    static let liveEndDelay: Double = 0.05
    static let scrollSettle: Double = 9.23

    @_spi(LoomTools) public static func wheelDistance(_ event: NSEvent, strip: Element? = nil) -> CGFloat {
        var delta = event.scrollingDeltaY
        if let strip, strip.style.stripWheel || strip.style.pager || delta == 0 { delta = event.scrollingDeltaX }
        return -(event.hasPreciseScrollingDeltas ? delta : delta * (strip == nil ? lineScroll : stripLineScroll))
    }

    static func scrollAnimation(duration: Double) -> CASpringAnimation {
        let w = scrollSettle / max(0.05, duration)
        let a = CASpringAnimation(keyPath: "position")
        a.mass = 1
        a.stiffness = CGFloat(w * w)
        a.damping = CGFloat(2 * w)
        a.initialVelocity = 0
        a.duration = duration
        return a
    }

}

extension Element {
    var overscrollY: CGFloat {
        let y = scrollOffset.y
        if y < 0 { return y }
        let maxY = maxScrollOffset
        return y > maxY ? y - maxY : 0
    }

    var pageDistance: CGFloat {
        max(1, frame.height - contentInsetTop - contentInsetBottom - 24)
    }
}

final class LoomLayerScrollMotion {
    final class State {
        weak var element: Element?
        var live = false
        var liveEnd: DispatchWorkItem?
        init(_ e: Element) { element = e }
    }

    struct Pending {
        weak var element: Element?
        var dy: CGFloat
    }

    static let idleHold: CFTimeInterval = 0.1
    static let gestureHold: CFTimeInterval = 0.5
    static let rateHoldKey = "loom.gesture.rate"
    static let rateHoldSpan: CFTimeInterval = 1
    static var holdsGestureRate = ProcessInfo.processInfo.environment["LOOM_GESTURE_RATE"] != "0"

    private(set) weak var view: LoomView?
    private var states: [ObjectIdentifier: State] = [:]
    private var stopFrames: (() -> Void)?
    private var framesPrimed = false
    private weak var rateHold: ScrollLayer?
    private var rateHoldEnd: CFTimeInterval = 0
    private var lastDirectStep: CFTimeInterval = 0
    weak var latched: Element?
    private var knobDrag: (element: Element, grabFraction: CGFloat)?
    private weak var hovered: ScrollLayer?
    var pending: Pending?
    private var tracking = false
    var gliding = false
    var lastInput: CFTimeInterval = 0
    let glide = LoomLayerGlide()
    var trackpad: ScrollTrackpadGestureModel?
    weak var trackpadElement: Element?
    weak var touchedScroll: Element?
    var trackpadGestureEnded = false
    var trackpadDirty = false
    var scheduleLiveEndWork: (Double, DispatchWorkItem) -> Void = {
        DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1)
    }

    init(view: LoomView) {
        self.view = view
    }

    deinit {
        stopFrames?()
        releaseGestureRate()
        for s in states.values { s.liveEnd?.cancel() }
    }

    var isMoving: Bool { stopFrames != nil }

    var holdsRate: Bool { rateHold?.animation(forKey: LoomLayerScrollMotion.rateHoldKey) != nil }

    private var framesTicking: Bool { stopFrames != nil && framesPrimed }

    func state(_ e: Element) -> State {
        let id = ObjectIdentifier(e)
        if let s = states[id], s.element === e { return s }
        let s = State(e)
        states[id] = s
        return s
    }

    private func bounces(_ e: Element) -> Bool {
        guard let view else { return false }
        return view.scrollElasticity != .none && e.style.elastic != .none
    }

    func bounces(_ e: Element, top: Bool) -> Bool {
        guard bounces(e) else { return false }
        return top ? e.style.elastic.top : e.style.elastic.bottom
    }

    func wheel(_ event: NSEvent, at p: CGPoint, scrolling target: Element?) -> Bool {
        if LoomGlideTrace.enabled { traceInput(event) }
        if event.phase.isEmpty, event.momentumPhase.isEmpty { touchedScroll = nil }
        if absorbSystemMomentum(event) { return true }
        let gesture = event.hasPreciseScrollingDeltas && !event.phase.isEmpty
        if !gesture, glide.owned { stopGlide(touching: false, reason: "wheel") }
        func step() -> Bool {
            gesture ? gestureStep(event, at: p, scrolling: target) : wheelStep(event, at: p, scrolling: target)
        }
        if deferredToFrames(event) { return step() }
        var handled = false
        let clock = view?.frameClock
        let started = clock?.paces == true ? CACurrentMediaTime() : 0
        LoomFrameCommit.frame(bracket: event.scrollingDeltaY != 0) { handled = step() }
        if started > 0 { clock?.noteWork(CACurrentMediaTime() - started) }
        return handled
    }

    private func deferredToFrames(_ event: NSEvent) -> Bool {
        guard let view else { return false }
        let steady = event.phase.isEmpty || event.phase == .changed || (event.phase == .began && event.hasPreciseScrollingDeltas && defersGestureStart)
        return steady && view.canDeferToFrames
    }

    private var defersGestureStart: Bool {
        LoomLayerScrollMotion.holdsGestureRate && framesTicking
    }

    private func wheelStep(_ event: NSEvent, at p: CGPoint, scrolling target: Element?) -> Bool {
        guard let view else { return false }
        latched = target ?? view.layerScrollTarget(at: p)
        guard let e = latched, e.rendered else { return false }
        view.catchNavigation(e)
        let dy = LoomLayerScrolling.wheelDistance(event)
        lastInput = CACurrentMediaTime()
        if view.canDeferToFrames {
            if let p = pending, p.element === e {
                var queued = p.dy
                if (queued < 0 && dy > 0) || (queued > 0 && dy < 0) {
                    let maximum = e.maxScrollOffset
                    let residual = (e.renderObject as? ScrollLayer)?.residualOffsetY() ?? 0
                    let offset = min(max(0, e.scrollOffset.y + residual), maximum)
                    queued = min(max(queued, -offset), maximum - offset)
                }
                pending?.dy = queued + dy
            } else {
                flush()
                pending = Pending(element: e, dy: dy)
            }
            startFrames()
            return true
        }
        flushBlended()
        if dy != 0 { scrollByWheel(dy, on: e) }
        return true
    }

    private func gestureStep(_ event: NSEvent, at p: CGPoint, scrolling target: Element?) -> Bool {
        guard let view else { return false }
        let phase = event.phase
        if phase.contains(.ended) || phase.contains(.cancelled) { touchedScroll = nil }
        let bouncing = view.scrollElasticity != .none
        if phase.contains(.began) || phase.contains(.mayBegin) {
            latched = target ?? view.layerScrollTarget(at: p, bouncing: bouncing)
        }
        guard let e = latched ?? target ?? view.layerScrollTarget(at: p, bouncing: bouncing), e.rendered, e.frame.height > 0 else { return false }
        let lifted = phase.contains(.ended) || phase.contains(.cancelled)
        let touchDown = phase.contains(.mayBegin) || phase.contains(.began)
        let deferredStart = phase == .began && view.canDeferToFrames && defersGestureStart
        if touchDown, !lifted {
            view.catchNavigation(e)
            touchedScroll = e
            holdGestureRate(e)
        }
        if glide.owned { stopGlide(touching: true, reason: "gesture phase=\(phase.rawValue)") }
        let s = state(e)
        lastInput = CACurrentMediaTime()
        let sample = event.loomTrackpadSample
        if phase.contains(.mayBegin) {
            beginTrackpad(e, sample)
            if LoomLayerScrollMotion.holdsGestureRate, view.canDeferToFrames {
                tracking = true
                startFrames()
            }
            return true
        }
        if phase.contains(.began) || trackpad == nil || trackpadElement !== e || trackpadGestureEnded {
            beginTrackpad(e, sample)
        } else {
            trackpad?.receive(sample)
        }
        if phase.contains(.began) {
            tracking = true
            beginLive(s, e)
        }
        if deferredStart || (phase == .changed && view.canDeferToFrames && !stepsDirectly) {
            trackpadDirty = true
            startFrames()
            return true
        }
        synchronizeTrackpad(e)
        if lifted {
            tracking = false
            releaseGestureRate()
            releaseTrackpad(e, s)
        }
        if tracking || gliding, view.canDeferToFrames { startFrames() }
        if tracking && !framesPrimed { lastDirectStep = CACurrentMediaTime() }
        return true
    }

    private var stepsDirectly: Bool {
        guard !framesPrimed, pending == nil, !trackpadDirty, let clock = view?.frameClock else { return false }
        let native = clock.framePeriod > 0 ? clock.framePeriod / Double(max(1, clock.rateDivisor)) : 1.0 / 120
        return CACurrentMediaTime() - lastDirectStep >= native * 0.75
    }

    private var pendingStep: (element: Element, offset: CGFloat, dy: CGFloat?)? {
        if let p = pending, let e = p.element { return (e, e.scrollOffset.y, p.dy) }
        if trackpadDirty, let e = trackpadElement { return (e, e.scrollOffset.y, nil) }
        return nil
    }

    private func flushBlended() {
        let paced = pendingStep
        flush()
        if let paced { blendPacedStep(paced.element, from: paced.offset, by: paced.dy) }
    }

    func flush() {
        synchronizeDeferredTrackpad()
        guard let p = pending else { return }
        pending = nil
        guard let e = p.element, e.rendered, p.dy != 0 else { return }
        scrollByWheel(p.dy, on: e)
    }

    private func scrollByWheel(_ dy: CGFloat, on e: Element) {
        guard let view else { return }
        if e.overscrollY != 0 { place(e, min(max(0, e.scrollOffset.y), e.maxScrollOffset), force: true) }
        view.scrollByUser(e, by: dy)
        (e.renderObject as? ScrollLayer)?.flashIndicator()
    }

    func place(_ e: Element, _ y: CGFloat, force: Bool = false) {
        guard let view else { return }
        let maxY = e.maxScrollOffset
        if (y < 0 || y > maxY), !e.elasticOffsets { e.elasticOffsets = true }
        guard y != e.scrollOffset.y || force else { return }
        view.releaseHeldPositionForNavigation(e)
        e.scrollOffset.y = y
        e.sticksToBottom = y >= maxY - 0.5
        view.scrollMotionStep = true
        view.applyScroll(e)
        view.scrollMotionStep = false
    }

    func startFrames() {
        guard stopFrames == nil, let view else { return }
        framesPrimed = false
        stopFrames = view.loomScrollFrames { [weak self] dt in self?.tick(dt) }
    }

    func tick(_ dt: Double) {
        framesPrimed = true
        let active = pending != nil || trackpadDirty || glide.wantsFrame
        LoomFrameCommit.tick(active: active) { tickStep(dt) }
    }

    private func tickStep(_ dt: Double) {
        let paced = pendingStep
        let traced = LoomGlideTrace.enabled
        let began = traced ? CACurrentMediaTime() : 0
        flush()
        let flushed = traced ? CACurrentMediaTime() : 0
        var active = false
        for (id, s) in states {
            if s.element == nil {
                s.liveEnd?.cancel()
                states[id] = nil
            }
        }
        let reaped = traced ? CACurrentMediaTime() : 0
        if tickGlide() { active = true }
        let glided = traced ? CACurrentMediaTime() : 0
        if let paced { blendPacedStep(paced.element, from: paced.offset, by: paced.dy) }
        if traced, CACurrentMediaTime() - began > 0.004 {
            LoomGlideTrace.log("scroll.tick total=\(String(format: "%.2f", (CACurrentMediaTime() - began) * 1000)) flush=\(String(format: "%.2f", (flushed - began) * 1000)) glide=\(String(format: "%.2f", (glided - reaped) * 1000)) blend=\(String(format: "%.2f", (CACurrentMediaTime() - glided) * 1000))")
        }
        let hold = tracking || gliding ? LoomLayerScrollMotion.gestureHold : LoomLayerScrollMotion.idleHold
        if !active, pending == nil, !trackpadDirty, CACurrentMediaTime() - lastInput > hold {
            tracking = false
            gliding = false
            releaseGestureRate()
            stopFrames?()
            stopFrames = nil
        } else if tracking, let e = trackpadElement, e.rendered {
            holdGestureRate(e)
        }
    }

    func holdGestureRate(_ e: Element) {
        guard LoomLayerScrollMotion.holdsGestureRate, #available(macOS 12.0, *), let view, let layer = e.renderObject as? ScrollLayer else { return }
        let now = CACurrentMediaTime()
        if rateHold === layer, now < rateHoldEnd - LoomLayerScrollMotion.rateHoldSpan / 2, layer.animation(forKey: LoomLayerScrollMotion.rateHoldKey) != nil { return }
        guard let range = LoomFrameClock.fastRange(screenRate: Float(view.window?.screen?.loomMaximumFramesPerSecond ?? 60), lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled) else {
            releaseGestureRate()
            return
        }
        if rateHold !== layer { releaseGestureRate() }
        let a = CABasicAnimation(keyPath: "position")
        a.fromValue = NSValue(point: .zero)
        a.toValue = NSValue(point: .zero)
        a.isAdditive = true
        a.duration = LoomLayerScrollMotion.rateHoldSpan
        a.preferredFrameRateRange = range
        layer.add(a, forKey: LoomLayerScrollMotion.rateHoldKey)
        rateHold = layer
        rateHoldEnd = now + LoomLayerScrollMotion.rateHoldSpan
    }

    func releaseGestureRate() {
        guard let layer = rateHold else { return }
        rateHold = nil
        rateHoldEnd = 0
        if layer.animation(forKey: LoomLayerScrollMotion.rateHoldKey) != nil { layer.removeAnimation(forKey: LoomLayerScrollMotion.rateHoldKey) }
    }

    private func beginLive(_ s: State, _ e: Element) {
        s.liveEnd?.cancel()
        s.liveEnd = nil
        guard !s.live else { return }
        s.live = true
        view?.notifyLiveScroll(e, started: true)
    }

    func endLive(_ s: State, _ e: Element) {
        s.liveEnd?.cancel()
        s.liveEnd = nil
        guard s.live else { return }
        s.live = false
        view?.notifyLiveScroll(e, started: false)
    }

    func scheduleLiveEnd(_ s: State, _ e: Element) {
        guard s.live else { return }
        s.liveEnd?.cancel()
        let work = DispatchWorkItem { [weak self, weak s, weak e] in
            guard let self, let s, let e else { return }
            self.endLive(s, e)
        }
        s.liveEnd = work
        scheduleLiveEndWork(LoomLayerScrolling.liveEndDelay, work)
    }

    func yieldTouch() {
        touchedScroll = nil
        trackpadGestureEnded = true
    }

    func reset(_ e: Element) {
        resetGlide(e)
        if pending?.element === e { pending = nil }
        if trackpadElement === e {
            trackpad = nil
            trackpadDirty = false
        }
    }

    private func scrollerTarget(at p: CGPoint) -> (Element, ScrollLayer, CGRect)? {
        guard let view, let e = view.layerScrollTarget(at: p), let l = e.renderObject as? ScrollLayer, l.indicatorScrollable else { return nil }
        let r = view.rect(of: e)
        guard p.x >= r.maxX - ScrollLayer.scrollerHitWidth, r.contains(p) else { return nil }
        return (e, l, r)
    }

    func hover(at p: CGPoint?) {
        guard knobDrag == nil else { return }
        let target = p.flatMap { scrollerTarget(at: $0)?.1 }
        guard hovered !== target else { return }
        hovered?.setIndicatorExpanded(false)
        target?.setIndicatorExpanded(true)
        hovered = target
    }

    func scrollerMouseDown(at p: CGPoint) -> Bool {
        guard let view, let (e, l, r) = scrollerTarget(at: p) else { return false }
        if hovered !== l {
            hovered?.setIndicatorExpanded(false)
            hovered = l
        }
        l.setIndicatorExpanded(true)
        let knob = l.knobRect(offset: e.scrollOffset.y, contentSize: e.contentSize).offsetBy(dx: r.minX, dy: r.minY)
        if knob.height > 0, p.y >= knob.minY && p.y <= knob.maxY {
            knobDrag = (e, (p.y - knob.minY) / knob.height)
            return true
        }
        if NSEvent.modifierFlags.contains(.option) {
            knobDrag = (e, 0.5)
            return scrollerMouseDragged(at: p)
        } else {
            let page = e.pageDistance
            view.scroll(e, toOffset: e.scrollOffset.y + (p.y < knob.minY ? -page : page), animated: true)
        }
        return true
    }

    func scrollerMouseDragged(at p: CGPoint) -> Bool {
        guard let view, let drag = knobDrag else { return false }
        let e = drag.element
        guard let l = e.renderObject as? ScrollLayer else { knobDrag = nil; return false }
        let r = view.rect(of: e)
        let insets = l.trackInsets
        let trackTop = r.minY + insets.top
        let trackHeight = r.height - insets.top - insets.bottom
        let knob = l.knobRect(offset: e.scrollOffset.y, contentSize: e.contentSize)
        let travel = max(1, trackHeight - knob.height)
        let fraction = (p.y - trackTop - knob.height * drag.grabFraction) / travel
        view.scroll(e, toOffset: fraction * e.maxScrollOffset, animated: false)
        l.showIndicator()
        return true
    }

    func scrollerMouseUp(at p: CGPoint) -> Bool {
        guard let drag = knobDrag else { return false }
        knobDrag = nil
        (drag.element.renderObject as? ScrollLayer)?.flashIndicator()
        hover(at: p)
        return true
    }

    func keyDown(_ event: NSEvent) -> Bool {
        guard let view, let e = view.layerScrollTarget(at: nil), e.maxScrollOffset > 0 else { return false }
        let page = e.pageDistance
        let y = e.scrollOffset.y
        let target: CGFloat
        switch event.keyCode {
        case 116: target = y - page
        case 121: target = y + page
        case 115: target = 0
        case 119: target = e.maxScrollOffset
        case 49: target = event.modifierFlags.contains(.shift) ? y - page : y + page
        default: return false
        }
        view.scroll(e, toOffset: target, animated: !event.isARepeat)
        (e.renderObject as? ScrollLayer)?.flashIndicator()
        return true
    }
}

extension LoomView {
    var layerScrollMotion: LoomLayerScrollMotion {
        if let m = layerScroll { return m }
        let m = LoomLayerScrollMotion(view: self)
        layerScroll = m
        return m
    }

    func layerScrollTarget(at p: CGPoint?, bouncing: Bool = false) -> Element? {
        if let p {
            if let e = hit(runtime.root, p, { $0.kind == .scroll && $0.contentSize.height > $0.frame.height })?.0 { return e }
            guard bouncing else { return nil }
            return hit(runtime.root, p, { $0.kind == .scroll && $0.style.elastic != .none })?.0
        }
        var shown = firstScroll()
        if runtime.hasPagers {
            func visit(_ element: Element) -> Element? {
                if element.kind == .scroll { return element }
                let children = element.isPager ? element.layoutChildren.enumerated().filter { $0.offset == element.selectedPage }.map(\.element) : element.children
                for child in children {
                    if let scroll = visit(child) { return scroll }
                }
                return nil
            }
            shown = visit(runtime.root)
        }
        guard let e = shown, e.rendered, !e.style.hidden else { return nil }
        return e
    }

    @discardableResult
    public func addLiveScrollObserver(_ observer: @escaping (Element, Bool) -> Void) -> Int {
        nextScrollObserver += 1
        liveScrollObservers.append((nextScrollObserver, observer))
        return nextScrollObserver
    }

    public func removeLiveScrollObserver(_ id: Int) {
        liveScrollObservers.removeAll { $0.id == id }
    }

    public func isScrollTouched(_ e: Element) -> Bool {
        guard let touched = layerScroll?.touchedScroll else { return false }
        return touched === e
    }

    public func autoscroll(_ e: Element, with event: NSEvent) {
        guard e.rendered, e.maxScrollOffset > 0 else { return }
        let p = convert(event.locationInWindow, from: nil)
        let r = rect(of: e)
        let dy = p.y < r.minY ? p.y - r.minY : p.y > r.maxY ? p.y - r.maxY : 0
        guard dy != 0 else { return }
        let before = e.scrollOffset.y
        scrollByUser(e, by: dy)
        if e.scrollOffset.y != before { (e.renderObject as? ScrollLayer)?.flashIndicator() }
    }

    func notifyLiveScroll(_ e: Element, started: Bool) {
        for (_, observer) in liveScrollObservers { observer(e, started) }
        reportLiveScroll(e, started: started)
    }

    public func overscroll(of e: Element) -> CGFloat {
        e.overscrollY
    }
}
