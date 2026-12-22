import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class LayerScrollTests: XCTestCase {
    private var ignoredOcclusion = false
    private var clock = 1000.0

    override func setUp() {
        super.setUp()
        ignoredOcclusion = LoomView.framesIgnoreOcclusion
        LoomView.framesIgnoreOcclusion = true
    }

    override func tearDown() {
        LoomView.framesIgnoreOcclusion = ignoredOcclusion
        super.tearDown()
    }

    private func source(_ modifier: String = "", rows: Int = 60) -> String {
        """
        state name = "x"
        ScrollView {
            VStack(spacing: 0) {
                for i in range(4) { Text("Row \\(i)").frame(height: 40).fillWidth() }
                TextField("Name", text: $name).frame(height: 30).fillWidth()
                for i in range(\(rows)) { Text("Tail \\(i)").frame(height: 40).fillWidth() }
            }
        }\(modifier)
        """
    }

    private func make(_ source: String) throws -> (LoomView, NSWindow) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = LoomView(document: try LoomCompiler.compile(source), frame: NSRect(x: 0, y: 0, width: 300, height: 400))
        view.hostedViewsFollowScroll = true
        window.contentView = view
        view.updateNow()
        view.layerScrollMotion.glide.now = { [unowned self] in self.clock }
        return (view, window)
    }

    private func appKitStretch(_ pulled: CGFloat, clip: CGFloat) -> CGFloat {
        -floor(clip * (1 - 1 / (1 + 0.075 * pulled / clip)))
    }

    private func gesture(_ dy: Int32, phase: Int64 = 2, momentum: Int64 = 0) throws -> NSEvent {
        let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: dy, wheel2: 0, wheel3: 0))
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        return try XCTUnwrap(NSEvent(cgEvent: cg))
    }

    private func wheel(_ view: LoomView, _ event: NSEvent, at p: CGPoint) {
        view.scrollWheel(with: event, at: p)
        view.layerScrollMotion.flush()
    }

    private func settle(_ view: LoomView) {
        for _ in 0..<120 {
            clock += 1.0 / 120
            view.layerScrollMotion.tick(1.0 / 120)
        }
    }

    func testScrollsOnLayersWithoutAnNSScrollView() throws {
        let (view, _) = try make(source())
        let scroll = try XCTUnwrap(view.firstScroll())
        view.scroll(scroll, toOffset: 120, animated: false)
        XCTAssertEqual(scroll.scrollOffset.y, 120)
        func views(_ v: NSView) -> [NSView] { v.subviews + v.subviews.flatMap(views) }
        XCTAssertTrue(views(view).allSatisfy { !($0 is NSScrollView) && !($0 is NSClipView) })
    }

    func testPullingPastTheTopIsARealNegativeOffsetThatSpringsBack() throws {
        let (view, _) = try make(source())
        let scroll = try XCTUnwrap(view.firstScroll())
        var seen: [CGFloat] = []
        view.addScrollObserver { seen.append($0.scrollOffset.y) }
        let p = CGPoint(x: 100, y: 100)
        wheel(view, try gesture(0, phase: 1), at: p)
        for _ in 0..<5 { wheel(view, try gesture(40), at: p) }
        let x: CGFloat = 200
        let expected = appKitStretch(x, clip: scroll.frame.height)
        XCTAssertEqual(scroll.scrollOffset.y, expected, "the rubber band is AppKit's whole-point hyperbolic curve of the drag past the edge")
        XCTAssertLessThan(scroll.scrollOffset.y, -10, "the chat list's archive reveal sees y < -10")
        XCTAssertEqual(seen.last ?? 0, scroll.scrollOffset.y, "scroll observers see the stretched offset")
        let layer = try XCTUnwrap(scroll.renderObject as? ScrollLayer)
        XCTAssertEqual(layer.content.position.y, -scroll.scrollOffset.y, accuracy: 0.5, "the content moves down with the stretch")
        XCTAssertEqual(layer.content.sublayerTransform.m42, 0, "no visual-only transform")
        wheel(view, try gesture(0, phase: 4), at: p)
        clock += 1.0 / 60
        view.layerScrollMotion.tick(1.0 / 60)
        XCTAssertLessThan(scroll.scrollOffset.y, 0)
        XCTAssertGreaterThan(scroll.scrollOffset.y, expected, "the spring moves towards the edge")
        settle(view)
        XCTAssertEqual(scroll.scrollOffset.y, 0, "release springs back to the edge")
    }

    func testPushingBackFromAStretchUnwindsItBeforeScrolling() throws {
        let (view, _) = try make(source())
        let scroll = try XCTUnwrap(view.firstScroll())
        let p = CGPoint(x: 100, y: 100)
        wheel(view, try gesture(0, phase: 1), at: p)
        wheel(view, try gesture(60), at: p)
        XCTAssertLessThan(scroll.scrollOffset.y, 0)
        wheel(view, try gesture(-60), at: p)
        XCTAssertEqual(scroll.scrollOffset.y, 0, accuracy: 0.5)
        wheel(view, try gesture(-30), at: p)
        XCTAssertEqual(scroll.scrollOffset.y, 30, accuracy: 0.5)
    }

    func testElasticPicksTheEdgesThatStretch() throws {
        let (view, _) = try make(source(".elastic(\"bottom\")"))
        let scroll = try XCTUnwrap(view.firstScroll())
        XCTAssertEqual(scroll.style.elastic, .bottom)
        let p = CGPoint(x: 100, y: 100)
        wheel(view, try gesture(0, phase: 1), at: p)
        wheel(view, try gesture(80), at: p)
        XCTAssertEqual(scroll.scrollOffset.y, 0, "the top edge is stiff")
        view.scroll(scroll, toOffset: scroll.maxScrollOffset, animated: false)
        wheel(view, try gesture(-80), at: p)
        XCTAssertGreaterThan(scroll.scrollOffset.y, scroll.maxScrollOffset + 2, "the bottom edge stretches")

        let (none, _) = try make(source(".elastic(\"none\")"))
        let stiff = try XCTUnwrap(none.firstScroll())
        wheel(none, try gesture(0, phase: 1), at: p)
        wheel(none, try gesture(80), at: p)
        XCTAssertEqual(stiff.scrollOffset.y, 0)
    }

    func testAShortListStillBouncesUnderATrackpadButNotUnderAMouseWheel() throws {
        let (view, _) = try make(source(rows: 2))
        let scroll = try XCTUnwrap(view.firstScroll())
        XCTAssertLessThanOrEqual(scroll.contentSize.height, scroll.frame.height)
        let p = CGPoint(x: 100, y: 100)
        wheel(view, try gesture(0, phase: 1), at: p)
        wheel(view, try gesture(80), at: p)
        XCTAssertLessThan(scroll.scrollOffset.y, -2)
        wheel(view, try gesture(0, phase: 4), at: p)
        settle(view)
        XCTAssertEqual(scroll.scrollOffset.y, 0)
        let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0))
        wheel(view, try XCTUnwrap(NSEvent(cgEvent: cg)), at: p)
        XCTAssertEqual(scroll.scrollOffset.y, 0)
    }

    func testLiveScrollStartsWithTheGestureAndEndsShortlyAfterALiftWithoutAFling() throws {
        let (view, _) = try make(source())
        var scheduled: [(Double, DispatchWorkItem)] = []
        view.layerScrollMotion.scheduleLiveEndWork = { scheduled.append(($0, $1)) }
        var events: [Bool] = []
        view.addLiveScrollObserver { _, started in events.append(started) }
        let p = CGPoint(x: 100, y: 100)
        wheel(view, try gesture(0, phase: 1), at: p)
        wheel(view, try gesture(-20), at: p)
        XCTAssertEqual(events, [true])
        wheel(view, try gesture(0, phase: 4), at: p)
        XCTAssertEqual(scheduled.count, 1)
        XCTAssertEqual(scheduled[0].0, LoomLayerScrolling.liveEndDelay)
        wheel(view, try gesture(-30, phase: 0, momentum: 1), at: p)
        XCTAssertFalse(scheduled[0].1.isCancelled, "system momentum does not extend the live scroll")
        scheduled[0].1.perform()
        XCTAssertEqual(events, [true, false])
        wheel(view, try gesture(0, phase: 1), at: p)
        wheel(view, try gesture(-20), at: p)
        wheel(view, try gesture(0, phase: 4), at: p)
        XCTAssertEqual(scheduled.count, 2)
        XCTAssertEqual(scheduled[1].0, LoomLayerScrolling.liveEndDelay)
        XCTAssertFalse(scheduled[1].1.isCancelled)
        scheduled[1].1.perform()
        XCTAssertEqual(events, [true, false, true, false], "a gesture without momentum ends shortly after the fingers lift")
    }

    func testNativeViewsRideTheContentThroughScrollAndStretch() throws {
        let (view, _) = try make(source())
        let scroll = try XCTUnwrap(view.firstScroll())
        let layer = try XCTUnwrap(scroll.renderObject as? ScrollLayer)
        var found: NSTextField?
        func walk(_ v: NSView) { for s in v.subviews { if let f = s as? NSTextField { found = f } else { walk(s) } } }
        walk(view)
        let field = try XCTUnwrap(found)
        let document = try XCTUnwrap(field.superview as? LoomMediaScrollContainer.Document, "the field lives in the scroll's container")
        let p = CGPoint(x: 100, y: 100)
        func top() -> CGFloat { document.frame.minY + field.frame.minY }
        let rest = top()
        wheel(view, try gesture(0, phase: 1), at: p)
        wheel(view, try gesture(-50), at: p)
        XCTAssertEqual(top(), rest - 50, accuracy: 0.5)
        XCTAssertEqual(document.frame.minY, layer.content.position.y, accuracy: 0.01)
        view.scroll(scroll, toOffset: 0, animated: false)
        wheel(view, try gesture(60), at: p)
        XCTAssertLessThan(scroll.scrollOffset.y, 0)
        XCTAssertEqual(top(), rest - scroll.scrollOffset.y, accuracy: 0.5, "the field bounces with the rows")
    }

    func testTouchDownCatchesProgrammaticFlightBeforeFirstDelta() throws {
        let (view, window) = try make(source())
        defer { window.close() }
        let scroll = try XCTUnwrap(view.firstScroll())
        let layer = try XCTUnwrap(scroll.renderObject as? ScrollLayer)
        view.scroll(scroll, toOffset: 1600, animated: true, duration: 10, timingFunction: CAMediaTimingFunction(name: .linear))
        let shown = scroll.scrollOffset.y + layer.residualOffsetY()
        wheel(view, try gesture(0, phase: 1), at: CGPoint(x: 100, y: 100))
        XCTAssertNil(layer.activeNavigation)
        XCTAssertEqual(scroll.scrollOffset.y, shown, accuracy: 2)
        wheel(view, try gesture(-25), at: CGPoint(x: 100, y: 100))
        XCTAssertEqual(scroll.scrollOffset.y, shown + 25, accuracy: 2)
    }

    func testProgrammaticAnimatedScrollIsCriticallyDamped() throws {
        let (view, _) = try make(source())
        let scroll = try XCTUnwrap(view.firstScroll())
        let layer = try XCTUnwrap(scroll.renderObject as? ScrollLayer)
        view.scroll(scroll, toOffset: 600, animated: true)
        let residual = (layer.content.animationKeys() ?? []).compactMap { layer.content.animation(forKey: $0) as? CASpringAnimation }.first
        let spring = try XCTUnwrap(residual)
        XCTAssertEqual(spring.damping, 2 * (spring.stiffness * spring.mass).squareRoot(), accuracy: 0.01)
        XCTAssertEqual(LoomResidualCurve.progress(spring, elapsed: spring.duration * 0.999), 1, accuracy: 0.002)
        XCTAssertEqual(scroll.scrollOffset.y, 600)
        let beforeKeys = Set(layer.content.animationKeys() ?? [])
        view.scroll(scroll, toOffset: 0, animated: true, timingFunction: CAMediaTimingFunction(name: .linear))
        let added = Set(layer.content.animationKeys() ?? []).subtracting(beforeKeys).compactMap { layer.content.animation(forKey: $0) }
        XCTAssertEqual(added.count, 1)
        XCTAssertFalse(added[0] is CASpringAnimation, "an explicit timing function is kept")
    }

    func testAPageStaysWithinTheContentInsets() throws {
        let (view, window) = try make(source(".contentInsets(top: 136, bottom: 20)"))
        defer { window.close() }
        let scroll = try XCTUnwrap(view.firstScroll())
        let pageDown = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: true, keyCode: 121))
        XCTAssertTrue(view.layerScrollMotion.keyDown(pageDown))
        XCTAssertEqual(scroll.scrollOffset.y, 220)
        XCTAssertTrue(view.layerScrollMotion.scrollerMouseDown(at: CGPoint(x: 295, y: 390)))
        XCTAssertEqual(scroll.scrollOffset.y, 440)
    }

    func testTheKnobWidensUnderThePointer() throws {
        let (view, _) = try make(source())
        let scroll = try XCTUnwrap(view.firstScroll())
        let layer = try XCTUnwrap(scroll.renderObject as? ScrollLayer)
        let thin = layer.knobRect(offset: 0, contentSize: scroll.contentSize)
        XCTAssertEqual(thin.width, ScrollLayer.knobWidth)
        view.layerScrollMotion.hover(at: CGPoint(x: 295, y: 50))
        XCTAssertTrue(layer.indicatorExpanded)
        XCTAssertEqual(layer.indicator.frame.width, ScrollLayer.expandedKnobWidth)
        XCTAssertEqual(layer.indicator.frame.maxX, thin.maxX, "it grows inwards from the same edge")
        XCTAssertEqual(layer.indicator.opacity, 1)
        view.layerScrollMotion.hover(at: CGPoint(x: 100, y: 50))
        XCTAssertFalse(layer.indicatorExpanded)
        XCTAssertEqual(layer.indicator.frame.width, ScrollLayer.knobWidth)
    }

    func testScrollStepsHoldOneKnobFlashThatFadesAfterTheLastStep() throws {
        let (view, _) = try make(source())
        let scroll = try XCTUnwrap(view.firstScroll())
        let layer = try XCTUnwrap(scroll.renderObject as? ScrollLayer)
        let savedClock = ScrollLayer.indicatorClock, savedSchedule = ScrollLayer.scheduleIndicatorWork
        defer {
            ScrollLayer.indicatorClock = savedClock
            ScrollLayer.scheduleIndicatorWork = savedSchedule
        }
        var now: CFTimeInterval = 100
        var scheduled: [(at: CFTimeInterval, work: () -> Void)] = []
        ScrollLayer.indicatorClock = { now }
        ScrollLayer.scheduleIndicatorWork = { delay, work in scheduled.append((now + delay, work)) }
        func advance(to t: CFTimeInterval) {
            now = t
            while let i = scheduled.firstIndex(where: { $0.at <= t }) { scheduled.remove(at: i).work() }
        }
        for _ in 0..<20 { layer.flashIndicator() }
        XCTAssertEqual(layer.indicator.opacity, 1)
        XCTAssertNil(layer.indicator.animation(forKey: "flash"), "steps extend the hold instead of adding an animation each")
        XCTAssertEqual(scheduled.count, 1)
        advance(to: 100.7)
        layer.flashIndicator()
        XCTAssertEqual(scheduled.count, 1)
        advance(to: 101.2)
        XCTAssertEqual(layer.indicator.opacity, 1, "the hold restarts at the last step")
        XCTAssertEqual(scheduled.count, 1)
        advance(to: 100.7 + ScrollLayer.indicatorHold)
        XCTAssertEqual(layer.indicator.opacity, 0)
        XCTAssertNotNil(layer.indicator.animation(forKey: "flash"), "it fades out")
        XCTAssertTrue(scheduled.isEmpty)
        layer.flashIndicator()
        XCTAssertEqual(layer.indicator.opacity, 1)
        XCTAssertNil(layer.indicator.animation(forKey: "flash"), "a step during the fade shows it again")
        layer.showIndicator()
        advance(to: 105)
        XCTAssertEqual(layer.indicator.opacity, 1, "a shown knob stays until the next step")
    }

    func testTheKnobShrinksWhileStretched() throws {
        let (view, _) = try make(source())
        let scroll = try XCTUnwrap(view.firstScroll())
        let layer = try XCTUnwrap(scroll.renderObject as? ScrollLayer)
        let rest = layer.knobRect(offset: 0, contentSize: scroll.contentSize)
        let stretched = layer.knobRect(offset: -20, contentSize: scroll.contentSize)
        XCTAssertEqual(stretched.height, max(ScrollLayer.squeezedKnob, rest.height - 20), accuracy: 0.5)
        XCTAssertEqual(stretched.minY, 0)
    }

    func testVisualOffsetReadsThePresentedContent() throws {
        let (view, _) = try make(source())
        let scroll = try XCTUnwrap(view.firstScroll())
        view.scroll(scroll, toOffset: 120, animated: false)
        XCTAssertEqual(view.visualScrollOffset(of: scroll).y, 120, accuracy: 0.5)
    }

    func testTheKnobStaysWithinTheScrollerInsets() throws {
        let (view, _) = try make(source())
        let scroll = try XCTUnwrap(view.firstScroll())
        let layer = try XCTUnwrap(scroll.renderObject as? ScrollLayer)
        view.scrollerInsets = NSEdgeInsets(top: 50, left: 0, bottom: 30, right: 0)
        let top = layer.knobRect(offset: 0, contentSize: scroll.contentSize)
        let bottom = layer.knobRect(offset: scroll.maxScrollOffset, contentSize: scroll.contentSize)
        XCTAssertEqual(top.minY, 50)
        XCTAssertEqual(bottom.maxY, 400 - 30, accuracy: 0.5)
        XCTAssertEqual(top.height, (320 * 400 / scroll.contentSize.height * 2).rounded() / 2, accuracy: 0.5)
    }

    func testASkinTrackClearsTheHostChromeAndKeepsItsOwnGaps() throws {
        let saved = LoomScrollIndicator.style
        defer { LoomScrollIndicator.style = saved }
        let (view, _) = try make(source())
        let scroll = try XCTUnwrap(view.firstScroll())
        let layer = try XCTUnwrap(scroll.renderObject as? ScrollLayer)
        view.setScrollInsets(top: 56, bottom: 20)
        view.updateNow()
        LoomScrollIndicator.style = nil
        XCTAssertEqual(layer.knobRect(offset: 0, contentSize: scroll.contentSize).minY, 0, "built in, the knob runs under the header")
        XCTAssertEqual(layer.knobRect(offset: scroll.maxScrollOffset, contentSize: scroll.contentSize).maxY, 400, accuracy: 0.5)
        LoomScrollIndicator.style = LoomScrollIndicator.Style(width: 4, radius: 2, inset: 3, day: nil, night: nil, top: 6, bottom: 6, hoverWidth: 4)
        let top = layer.knobRect(offset: 0, contentSize: scroll.contentSize)
        XCTAssertEqual(top.minY, 62)
        XCTAssertEqual(top.width, 4)
        XCTAssertEqual(top.maxX, 300 - 3)
        XCTAssertEqual(layer.knobRect(offset: scroll.maxScrollOffset, contentSize: scroll.contentSize).maxY, 400 - 26, accuracy: 0.5)
        view.scrollerInsets = NSEdgeInsets(top: 80, left: 0, bottom: 0, right: 0)
        XCTAssertEqual(layer.knobRect(offset: 0, contentSize: scroll.contentSize).minY, 86, "a larger scroller inset wins over the content inset")
        view.layerScrollMotion.hover(at: CGPoint(x: 295, y: 120))
        XCTAssertTrue(layer.indicatorExpanded)
        XCTAssertEqual(layer.indicator.frame.width, 4, "the skin's hover width replaces the built-in widening")
    }

    func testASkinSetsHowLongTheKnobStaysAndFades() throws {
        let saved = LoomScrollIndicator.style
        let savedClock = ScrollLayer.indicatorClock, savedSchedule = ScrollLayer.scheduleIndicatorWork
        defer {
            LoomScrollIndicator.style = saved
            ScrollLayer.indicatorClock = savedClock
            ScrollLayer.scheduleIndicatorWork = savedSchedule
        }
        let (view, _) = try make(source())
        let scroll = try XCTUnwrap(view.firstScroll())
        let layer = try XCTUnwrap(scroll.renderObject as? ScrollLayer)
        var now: CFTimeInterval = 100
        var scheduled: [(at: CFTimeInterval, work: () -> Void)] = []
        ScrollLayer.indicatorClock = { now }
        ScrollLayer.scheduleIndicatorWork = { delay, work in scheduled.append((now + delay, work)) }
        LoomScrollIndicator.style = LoomScrollIndicator.Style(width: 4, radius: 2, inset: 3, day: nil, night: nil, hold: 2, fade: 0.15)
        layer.flashIndicator()
        XCTAssertEqual(scheduled.first?.at, 102)
        now = 101.5
        XCTAssertEqual(layer.indicator.opacity, 1)
        now = 102
        while let i = scheduled.firstIndex(where: { $0.at <= now }) { scheduled.remove(at: i).work() }
        XCTAssertEqual(layer.indicator.opacity, 0)
        XCTAssertEqual(layer.indicator.animation(forKey: "flash")?.duration, 0.15)
    }

    func testTheFirstWholePointOfStretchAppearsAfterTheDeadZone() throws {
        let (view, _) = try make(source())
        let scroll = try XCTUnwrap(view.firstScroll())
        let p = CGPoint(x: 100, y: 100)
        wheel(view, try gesture(0, phase: 1), at: p)
        for _ in 0..<3 { wheel(view, try gesture(4), at: p) }
        XCTAssertEqual(scroll.scrollOffset.y, 0, "12 pt of pull stays inside the dead zone of 13.4 pt")
        wheel(view, try gesture(4), at: p)
        XCTAssertEqual(scroll.scrollOffset.y, -1)
    }

    func testADragThatStartsAtTheTopEdgeIsRubberBandedFromTheFirstDelta() throws {
        let (view, _) = try make(source())
        let scroll = try XCTUnwrap(view.firstScroll())
        let p = CGPoint(x: 100, y: 100)
        for round in 0..<2 {
            wheel(view, try gesture(0, phase: 128), at: p)
            wheel(view, try gesture(4, phase: 1), at: p)
            for _ in 0..<49 { wheel(view, try gesture(4), at: p) }
            let expected = appKitStretch(200, clip: scroll.frame.height)
            XCTAssertEqual(scroll.scrollOffset.y, expected, "round \(round)")
            wheel(view, try gesture(0, phase: 4), at: p)
            settle(view)
            XCTAssertEqual(scroll.scrollOffset.y, 0)
        }
    }
}
