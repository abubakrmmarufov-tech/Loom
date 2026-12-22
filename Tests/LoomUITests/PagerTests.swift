import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class PagerTests: XCTestCase {
    static let source = """
    state page = 0
    state pos = 0.0
    state anim = false
    state positions = []
    VStack(spacing: 0) {
        Segments(titles: ["One", "Two", "Three"], selected: page, position: pos, compact: true).frame(width: 300, height: 30).id("tabs")
        Pager(selection: $page) {
            ScrollView { VStack(spacing: 0) { for i in range(30) { Text("a\\(i)").frame(height: 40) } } }.id("p0")
            ScrollView { VStack(spacing: 0) { for i in range(30) { Text("b\\(i)").frame(height: 40) } } }.id("p1")
            ScrollView { VStack(spacing: 0) { for i in range(30) { Text("c\\(i)").frame(height: 40) } } }.id("p2")
        }.onPage {
            pos = position
            anim = animated
            positions.append(position)
        }.fillWidth().fillHeight().id("pager")
    }
    on key(name) { if name == "tab" { page = (page + 1) % 3 } }
    """

    var window: NSWindow?

    override func tearDown() {
        window?.contentView = nil
        window?.close()
        window = nil
        super.tearDown()
    }

    func make(native: Bool = false, source: String = PagerTests.source, media: LoomNativeControlFactory? = nil, shown: Bool = false, rtl: Bool = false) throws -> LoomView {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 330), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = LoomView(document: try LoomCompiler.compile(source), frame: NSRect(x: 0, y: 0, width: 400, height: 330), media: media)
        if rtl { view.userInterfaceLayoutDirection = .rightToLeft }
        view.hostedViewsFollowScroll = native
        window.contentView = view
        self.window = window
        if shown { window.orderFrontRegardless() }
        view.updateNow()
        if shown { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        return view
    }

    static let began: Int64 = 1, changed: Int64 = 2, ended: Int64 = 4, cancelled: Int64 = 8
    static var clock: UInt64 = 1_000_000_000_000

    func wheel(finger: CGFloat = 0, dy: Int32 = 0, phase: Int64, momentum: Int64 = 0, ms: UInt64) -> NSEvent {
        let dx = Int32(LoomView.isScrollInverted ? finger : -finger)
        let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)!
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        cg.timestamp = PagerTests.clock + ms * 1_000_000
        return NSEvent(cgEvent: cg)!
    }

    let inside = CGPoint(x: 200, y: 180)

    func drag(_ view: LoomView, _ steps: [(CGFloat, Int64, UInt64)]) {
        for (finger, phase, ms) in steps { view.scrollWheel(with: wheel(finger: finger, phase: phase, ms: ms), at: inside) }
    }

    func element(_ view: LoomView, _ id: String) throws -> Element { try XCTUnwrap(view.element(id: id)) }
    func double(_ view: LoomView, _ name: String) -> Double { view.runtime.value(of: name)?.asDouble ?? .nan }
    func int(_ view: LoomView, _ name: String) -> Int { view.runtime.value(of: name)?.asInt ?? -1 }
    func spring(_ pager: Element) -> CASpringAnimation? { (pager.renderObject as? ScrollLayer)?.content.animation(forKey: LoomView.revealKey) as? CASpringAnimation }
    func waitUntil(_ condition: () -> Bool, timeout: Double = 5, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    func testPagesFillThePagerAndOnlyTheSelectedOneRenders() throws {
        let view = try make()
        let pager = try element(view, "pager"), p0 = try element(view, "p0"), p1 = try element(view, "p1"), p2 = try element(view, "p2")
        XCTAssertEqual(pager.kind, .hscroll)
        XCTAssertTrue(pager.isPager)
        XCTAssertEqual(pager.frame.size, CGSize(width: 400, height: 300))
        XCTAssertEqual(p0.frame, CGRect(x: 0, y: 0, width: 400, height: 300))
        XCTAssertEqual(p1.frame.minX, 400)
        XCTAssertEqual(p2.frame.minX, 400, "pages past the neighbour wait in the neighbour's slot, as SectionViewController attaches only ±1")
        XCTAssertTrue(p0.rendered)
        XCTAssertNil(p1.renderObject)
        XCTAssertNil(p2.renderObject)
        XCTAssertFalse(view.pagerBlocksSwipeBack)
    }

    func testScrollKeysActOnTheSelectedPage() throws {
        let view = try make()
        view.runtime.set("page", .int(1))
        view.updateNow()
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: try XCTUnwrap(window).windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ",
            isARepeat: true, keyCode: 49))
        view.keyDown(with: event)
        XCTAssertGreaterThan(try element(view, "p1").scrollOffset.y, 0)
        XCTAssertEqual(try element(view, "p0").scrollOffset.y, 0)
    }

    func testKeyboardFocusStaysOnTheSelectedPage() throws {
        let view = try make(source: """
        state page = 0
        state used = ""
        VStack(spacing: 0) {
            Button("Before") {}.id("before")
            Pager(selection: $page) {
                VStack { Button("First page") { used = "first" }.id("first") }
                VStack { Button("Second page") { used = "second" }.id("second") }
            }.frame(height: 160).id("pager")
            Button("After") {}.id("after")
        }
        """)
        let window = try XCTUnwrap(window)
        let before = try element(view, "before")
        let first = try element(view, "first")
        let second = try element(view, "second")
        let after = try element(view, "after")
        let pager = try element(view, "pager")
        func key(_ code: UInt16, _ characters: String, flags: NSEvent.ModifierFlags = []) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: code))
            view.keyDown(with: event)
        }

        view.focus(before)
        try key(48, "\t")
        XCTAssertTrue(view.focused === first)
        try key(48, "\t")
        XCTAssertTrue(view.focused === after)
        XCTAssertEqual(pager.scrollOffset.x, 0)
        try key(48, "\t", flags: .shift)
        XCTAssertTrue(view.focused === first)

        view.runtime.set("page", .int(1))
        view.updateNow()
        try key(36, "\r")
        XCTAssertEqual(view.runtime.value(of: "used"), .string(""))
        view.focus(before)
        try key(48, "\t")
        XCTAssertTrue(view.focused === second)
        try key(36, "\r")
        XCTAssertEqual(view.runtime.value(of: "used"), .string("second"))
        try key(48, "\t")
        XCTAssertTrue(view.focused === after)
    }

    func testDragParksTheNeighbourOnTheFirstEventThenFollowsTheFinger() throws {
        let view = try make()
        let pager = try element(view, "pager"), p1 = try element(view, "p1")
        drag(view, [(0, PagerTests.began, 0), (-30, PagerTests.changed, 16)])
        XCTAssertTrue(p1.rendered, "the neighbour is attached on the first event")
        XCTAssertEqual(pager.scrollOffset.x, 0, "and nothing moves yet, as legacy's parked page")
        XCTAssertEqual(view.runtime.value(of: "positions")?.asList?.count, 0)
        drag(view, [(-30, PagerTests.changed, 32)])
        XCTAssertEqual(pager.scrollOffset.x, 60)
        XCTAssertEqual((pager.renderObject as? ScrollLayer)?.content.position.x, -60)
        XCTAssertEqual(double(view, "pos"), 0.15, accuracy: 0.0001)
        XCTAssertEqual(view.runtime.value(of: "anim"), .bool(false))
        drag(view, [(500, PagerTests.changed, 48)])
        XCTAssertEqual(pager.scrollOffset.x, 0, "clamped at the first page, no rubber band")
        XCTAssertEqual(int(view, "page"), 0)
    }

    func testReleasePastAThirdOfTheWidthSwitchesWithTheSectionSpring() throws {
        let view = try make()
        let pager = try element(view, "pager"), p0 = try element(view, "p0"), p1 = try element(view, "p1")
        drag(view, [(0, PagerTests.began, 0), (-60, PagerTests.changed, 16), (-60, PagerTests.changed, 32), (-60, PagerTests.changed, 48)])
        XCTAssertEqual(pager.scrollOffset.x, 180, "the parked event's delta counts, as legacy's offset")
        drag(view, [(0, PagerTests.ended, 600)])
        XCTAssertEqual(int(view, "page"), 1)
        XCTAssertEqual(double(view, "pos"), 1)
        XCTAssertEqual(view.runtime.value(of: "anim"), .bool(true))
        XCTAssertEqual(pager.scrollOffset.x, 400)
        let s = try XCTUnwrap(spring(pager))
        XCTAssertEqual(s.mass, 3)
        XCTAssertEqual(s.stiffness, 1000)
        XCTAssertEqual(s.damping, 500)
        XCTAssertEqual(Double(s.duration) / Double(s.speed), 0.4, accuracy: 0.0001)
        XCTAssertEqual(s.fromValue as? CGFloat, -180)
        XCTAssertEqual(s.toValue as? CGFloat, -400)
        XCTAssertTrue(p0.rendered, "the leaving page stays until the spring ends")
        XCTAssertTrue(view.pagerBlocksSwipeBack)
        waitUntil { p0.renderObject == nil }
        XCTAssertNil(p0.renderObject, "and is detached after it")
        XCTAssertTrue(p1.rendered)
        XCTAssertEqual(pager.pagerKeep, -1)
    }

    func testShortSlowDragSettlesBack() throws {
        let view = try make()
        let pager = try element(view, "pager"), p1 = try element(view, "p1")
        drag(view, [(0, PagerTests.began, 0), (-30, PagerTests.changed, 16), (-30, PagerTests.changed, 32), (-30, PagerTests.changed, 48)])
        drag(view, [(0, PagerTests.ended, 600)])
        XCTAssertEqual(int(view, "page"), 0)
        XCTAssertEqual(pager.scrollOffset.x, 0)
        XCTAssertEqual(spring(pager)?.fromValue as? CGFloat, -90)
        XCTAssertEqual(double(view, "pos"), 0)
        XCTAssertEqual(view.runtime.value(of: "anim"), .bool(true))
        waitUntil { p1.renderObject == nil }
        XCTAssertNil(p1.renderObject)
    }

    func testFlingSwitchesOnVelocity() throws {
        let view = try make()
        drag(view, [(0, PagerTests.began, 0), (-30, PagerTests.changed, 16), (-30, PagerTests.changed, 32), (-30, PagerTests.changed, 48), (0, PagerTests.ended, 60)])
        XCTAssertEqual(int(view, "page"), 1, "faster than 180 pt/s over the last 0.1 s in the drag direction")
    }

    func testMomentumAfterTheReleaseIsSwallowedAndAVerticalGestureScrollsThePage() throws {
        let view = try make()
        let p0 = try element(view, "p0"), pager = try element(view, "pager")
        drag(view, [(0, PagerTests.began, 0), (-30, PagerTests.changed, 16), (-30, PagerTests.changed, 32), (0, PagerTests.ended, 600)])
        view.scrollWheel(with: wheel(dy: -40, phase: 0, momentum: 1, ms: 610), at: inside)
        view.scrollWheel(with: wheel(dy: -40, phase: 0, momentum: 3, ms: 620), at: inside)
        XCTAssertEqual(p0.scrollOffset.y, 0, "momentum of a paging gesture is consumed")
        waitUntil { self.spring(pager) == nil && pager.pagerKeep == -1 }
        view.scrollWheel(with: wheel(phase: PagerTests.began, ms: 700), at: inside)
        view.scrollWheel(with: wheel(finger: -2, dy: -40, phase: PagerTests.changed, ms: 716), at: inside)
        view.scrollWheel(with: wheel(dy: -40, phase: PagerTests.changed, ms: 732), at: inside)
        XCTAssertEqual(pager.pagerOffset, 0)
        XCTAssertGreaterThan(p0.scrollOffset.y, 0, "a vertical gesture goes to the page's own scroll")
    }

    func testNoPagingTowardsAMissingNeighbour() throws {
        let view = try make()
        let pager = try element(view, "pager"), p1 = try element(view, "p1")
        drag(view, [(0, PagerTests.began, 0), (30, PagerTests.changed, 16), (30, PagerTests.changed, 32), (0, PagerTests.ended, 600)])
        XCTAssertEqual(pager.pagerOffset, 0)
        XCTAssertNil(p1.renderObject)
        XCTAssertFalse(view.pagerBlocksSwipeBack, "the first page leaves the back swipe to navigation")
    }

    func testRightToLeftPutsTheNextPageOnTheLeftAndATabSlidesTowardsIt() throws {
        let view = try make(rtl: true)
        let pager = try element(view, "pager"), p0 = try element(view, "p0"), p1 = try element(view, "p1")
        XCTAssertEqual(pager.scrollOffset.x, 800, "the first page sits at the right end of the strip")
        XCTAssertEqual(p0.frame.minX, 800)
        XCTAssertTrue(view.handle("key", [.string("tab")]))
        XCTAssertEqual(int(view, "page"), 1)
        XCTAssertEqual(pager.scrollOffset.x, 400)
        XCTAssertEqual(p1.frame.minX, 400, "the next page is to the left of the first")
        XCTAssertEqual(p0.frame.minX, 800)
        XCTAssertEqual(spring(pager)?.fromValue as? CGFloat, -800)
        XCTAssertEqual(spring(pager)?.toValue as? CGFloat, -400)
        waitUntil { p0.renderObject == nil }
        XCTAssertTrue(view.handle("key", [.string("tab")]))
        XCTAssertEqual(pager.scrollOffset.x, 0)
    }

    func testRightToLeftFingerMovingRightRevealsTheNextPageAndReleaseSwitches() throws {
        let view = try make(rtl: true)
        let pager = try element(view, "pager"), p1 = try element(view, "p1")
        drag(view, [(0, PagerTests.began, 0), (60, PagerTests.changed, 16), (60, PagerTests.changed, 32), (60, PagerTests.changed, 48)])
        XCTAssertTrue(p1.rendered)
        XCTAssertEqual(pager.scrollOffset.x, 620)
        XCTAssertEqual((pager.renderObject as? ScrollLayer)?.content.position.x, -620)
        XCTAssertEqual(double(view, "pos"), 0.45, accuracy: 0.0001)
        drag(view, [(0, PagerTests.ended, 600)])
        XCTAssertEqual(int(view, "page"), 1)
        XCTAssertEqual(pager.scrollOffset.x, 400)
        XCTAssertEqual(spring(pager)?.fromValue as? CGFloat, -620)
        XCTAssertTrue(view.pagerBlocksSwipeBack)
    }

    func testRightToLeftNoPagingTowardsAMissingNeighbourAndAShortDragSettlesBack() throws {
        let view = try make(rtl: true)
        let pager = try element(view, "pager"), p1 = try element(view, "p1")
        drag(view, [(0, PagerTests.began, 0), (-30, PagerTests.changed, 16), (-30, PagerTests.changed, 32), (0, PagerTests.ended, 600)])
        XCTAssertEqual(pager.pagerOffset, 0)
        XCTAssertNil(p1.renderObject)
        XCTAssertEqual(pager.scrollOffset.x, 800)
        waitUntil { self.spring(pager) == nil && pager.pagerKeep == -1 }
        drag(view, [(0, PagerTests.began, 1000), (30, PagerTests.changed, 1016), (30, PagerTests.changed, 1032), (30, PagerTests.changed, 1048), (0, PagerTests.ended, 1600)])
        XCTAssertEqual(int(view, "page"), 0)
        XCTAssertEqual(pager.scrollOffset.x, 800)
        XCTAssertEqual(spring(pager)?.fromValue as? CGFloat, -710)
    }

    func testSelectionFromTheScreenAndTabSettleOnTheSameSpring() throws {
        let view = try make()
        let pager = try element(view, "pager"), p0 = try element(view, "p0"), p1 = try element(view, "p1")
        XCTAssertTrue(view.handle("key", [.string("tab")]))
        XCTAssertEqual(int(view, "page"), 1)
        XCTAssertEqual(pager.scrollOffset.x, 400)
        XCTAssertEqual(spring(pager)?.fromValue as? CGFloat, 0)
        XCTAssertEqual(Double(spring(pager)?.duration ?? 0) / Double(spring(pager)?.speed ?? 1), 0.4, accuracy: 0.0001)
        XCTAssertTrue(p0.rendered)
        XCTAssertTrue(p1.rendered)
        waitUntil { p0.renderObject == nil }
        XCTAssertNil(p0.renderObject)
    }

    func testAFarSelectionSlidesInFromTheNextSlot() throws {
        let view = try make()
        let pager = try element(view, "pager"), p0 = try element(view, "p0"), p1 = try element(view, "p1"), p2 = try element(view, "p2")
        view.runtime.set("page", .int(2))
        view.updateNow()
        XCTAssertEqual(p2.frame.minX, 800)
        XCTAssertEqual(p0.frame.minX, 400)
        XCTAssertEqual(spring(pager)?.fromValue as? CGFloat, -400, "the leaving page sits next to the new one, as SectionViewController's ±1 frames")
        XCTAssertEqual(spring(pager)?.toValue as? CGFloat, -800)
        XCTAssertTrue(p0.rendered)
        XCTAssertNil(p1.renderObject, "the page in between never shows")
        waitUntil { p0.renderObject == nil }
        XCTAssertNil(p0.renderObject)
    }

    private final class LayerBackedPage: LoomNativeControl {
        let view: NSView = {
            let page = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 330))
            page.wantsLayer = true
            return page
        }()
        var followsAncestorMotion: Bool { true }
        func update(_ element: Element, theme: LoomTheme, animated: Bool) {}
    }

    private func followAnimations(_ layer: CALayer?) -> [String: CABasicAnimation] {
        guard let layer else { return [:] }
        var result: [String: CABasicAnimation] = [:]
        for key in layer.animationKeys() ?? [] where key.hasPrefix(LoomNativeFollow.keyPrefix) {
            if let animation = layer.animation(forKey: key) as? CABasicAnimation { result[key] = animation }
        }
        return result
    }

    private func values(_ animation: CABasicAnimation) -> [Double] {
        [(animation.fromValue as? NSNumber)?.doubleValue ?? .nan, (animation.toValue as? NSNumber)?.doubleValue ?? .nan]
    }

    private func nativeLayer(_ view: LoomView, _ id: String) throws -> CALayer {
        let control = try XCTUnwrap(view.natives[ObjectIdentifier(try element(view, id))], id)
        return try XCTUnwrap(control.view.layer, id)
    }

    private static let clipped = """
    state page = 0
    on pick(index) { page = index }
    ZStack {
        Pager(selection: page) {
            Media("a").fillWidth().fillHeight().id("a")
            Media("b").fillWidth().fillHeight().id("b")
        }.fillWidth().fillHeight().id("pager")
    }.fillWidth().fillHeight().cornerRadius(18).clip()
    """

    func testAHostedPageThatIsLayerBackedBeforeItIsPlacedFollowsTheSettleSpring() throws {
        let source = """
        state page = 0
        on pick(index) { page = index }
        Pager(selection: page) {
            Media("a").fillWidth().fillHeight().id("a")
            Media("b").fillWidth().fillHeight().id("b")
        }.fillWidth().fillHeight().id("pager")
        """
        let view = try make(native: true, source: source, media: { _, _ in LayerBackedPage() }, shown: true)
        XCTAssertTrue(view.handle("pick", [.int(1)]))
        XCTAssertNotNil(spring(try element(view, "pager")))
        var mirrored: [String: [[Double]]] = [:]
        for id in ["a", "b"] {
            let animations = followAnimations(try nativeLayer(view, id))
            XCTAssertFalse(animations.isEmpty, "the \(id) page slides with the pager")
            mirrored[id] = animations.values.map(values)
        }
        XCTAssertEqual(mirrored["a"], mirrored["b"])
    }

    func testTheClipOfAHostedPageUnderTheRoundedContainerStaysPutWhileThePageSlides() throws {
        let view = try make(native: true, source: PagerTests.clipped, media: { _, _ in LayerBackedPage() }, shown: true)
        XCTAssertTrue(view.handle("pick", [.int(1)]))
        for id in ["a", "b"] {
            let layer = try nativeLayer(view, id)
            let mask = try XCTUnwrap(layer.mask as? CAShapeLayer, "the \(id) page is clipped to the rounded container")
            XCTAssertEqual(layer.frame.minX + (try XCTUnwrap(mask.path)).boundingBox.minX, 0, accuracy: 0.5, "the clip rect sits on the container at rest")
            let page = followAnimations(layer).values.map(values)
            let clip = followAnimations(mask).values.map(values)
            XCTAssertFalse(page.isEmpty)
            XCTAssertEqual(clip, page.map { $0.map { -$0 } }, "the \(id) page's clip is pinned to the container")
        }
    }

    func testAClipInsideTheSlidingPageTravelsWithThePage() throws {
        let source = """
        state page = 0
        on pick(index) { page = index }
        Pager(selection: page) {
            ZStack { Media("a").fillWidth().fillHeight().id("a") }.fillWidth().fillHeight().cornerRadius(18).clip()
            ZStack { Media("b").fillWidth().fillHeight().id("b") }.fillWidth().fillHeight().cornerRadius(18).clip()
        }.fillWidth().fillHeight().id("pager")
        """
        let view = try make(native: true, source: source, media: { _, _ in LayerBackedPage() }, shown: true)
        XCTAssertTrue(view.handle("pick", [.int(1)]))
        for id in ["a", "b"] {
            let layer = try nativeLayer(view, id)
            XCTAssertFalse(followAnimations(layer).isEmpty, id)
            let mask = try XCTUnwrap(layer.mask, id)
            XCTAssertTrue(followAnimations(mask).isEmpty, "the \(id) page's clip moves with the page")
        }
    }

    func testNestedClipMasksPinOnlyTheLevelsAboveTheMovingPager() throws {
        let source = """
        state page = 0
        on pick(index) { page = index }
        ZStack {
            Pager(selection: page) {
                ZStack { Media("a").fillWidth().fillHeight().id("a") }.fillWidth().fillHeight().cornerRadius(18).clip()
                ZStack { Media("b").fillWidth().fillHeight().id("b") }.fillWidth().fillHeight().cornerRadius(18).clip()
            }.fillWidth().fillHeight().id("pager")
        }.fillWidth().fillHeight().cornerRadius(24).clip()
        """
        let view = try make(native: true, source: source, media: { _, _ in LayerBackedPage() }, shown: true)
        XCTAssertTrue(view.handle("pick", [.int(1)]))
        for id in ["a", "b"] {
            let layer = try nativeLayer(view, id)
            let page = followAnimations(layer).values.map(values)
            XCTAssertFalse(page.isEmpty, id)
            let inner = try XCTUnwrap(layer.mask, id)
            let outer = try XCTUnwrap(inner.mask, id)
            XCTAssertTrue(followAnimations(inner).isEmpty, "the clip inside the page moves with the page")
            XCTAssertEqual(followAnimations(outer).values.map(values), page.map { $0.map { -$0 } }, "the clip of the container above the pager is pinned")
        }
    }

    func testAVerticalFollowUnderTheRoundedContainerPinsTheClipWithTheRightSign() throws {
        let source = """
        state lifted = false
        on lift() { lifted = true }
        ZStack {
            Media("a").fillWidth().fillHeight().offset(y: lifted ? 60 : 0).animation(duration: 0.4, curve: "easeOut").id("a")
        }.fillWidth().fillHeight().cornerRadius(18).clip()
        """
        let view = try make(native: true, source: source, media: { _, _ in LayerBackedPage() }, shown: true)
        XCTAssertTrue(view.handle("lift"))
        let layer = try nativeLayer(view, "a")
        func shifts(_ layer: CALayer) -> [[Double]] {
            followAnimations(layer).values.filter { $0.keyPath == "transform" }.map { animation in
                [animation.fromValue, animation.toValue].map { ($0 as? NSValue)?.caTransform3DValue.m42 ?? .nan }
            }
        }
        let mask = try XCTUnwrap(layer.mask as? CAShapeLayer)
        let page = shifts(layer)
        XCTAssertFalse(page.isEmpty)
        XCTAssertNotEqual(page, [[0, 0]])
        let sign: Double = layer.isGeometryFlipped ? 1 : -1
        XCTAssertEqual(shifts(mask), page.map { $0.map { $0 * sign } })
        let space = try XCTUnwrap(layer.superlayer)
        let rest = mask.convert(CGPoint.zero, to: space)
        func start(_ layer: CALayer) throws -> CATransform3D {
            let animation = try XCTUnwrap(followAnimations(layer).values.first { $0.keyPath == "transform" })
            return try XCTUnwrap((animation.fromValue as? NSValue)?.caTransform3DValue)
        }
        let pageStart = try start(layer), clipStart = try start(mask)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = pageStart
        mask.transform = clipStart
        let atStart = mask.convert(CGPoint.zero, to: space)
        layer.transform = CATransform3DIdentity
        mask.transform = CATransform3DIdentity
        CATransaction.commit()
        XCTAssertNotEqual(pageStart.m42, 0)
        XCTAssertEqual(atStart.y, rest.y, accuracy: 0.001, "the clip does not move on the container when the page starts from its offset")
    }

    func testEachPageKeepsItsOwnScrollPosition() throws {
        let view = try make(native: true)
        let p0 = try element(view, "p0"), p1 = try element(view, "p1")
        view.scroll(p0, toOffset: 200, animated: false)
        XCTAssertEqual(p0.scrollOffset.y, 200)
        view.runtime.set("page", .int(1))
        view.updateNow()
        waitUntil { p0.renderObject == nil }
        XCTAssertNil(p0.renderObject)
        XCTAssertEqual(p1.scrollOffset.y, 0)
        view.runtime.set("page", .int(0))
        view.updateNow()
        waitUntil { p1.renderObject == nil }
        XCTAssertEqual(p0.scrollOffset.y, 200)
        XCTAssertEqual(view.visualScrollOffset(of: p0).y, 200, "the page comes back at its offset")
    }

    static let framedSource = """
    meta widthState = "width"
    meta heightState = "height"
    state width = 400
    state height = 330
    state page = 0
    Pager(selection: $page) {
        ScrollView { VStack(spacing: 0, alignment: .leading) { for i in range(24) { Text("Post \\(i): a long line of news text that wraps over several lines and is cut after the third one when the column gets narrow").lineLimit(3).padding(h: 12, v: 8) } } }.frame(width: width, height: height).id("p0")
        ScrollView { VStack(spacing: 0, alignment: .leading) { for i in range(24) { Text("Post \\(i): a long line of news text that wraps over several lines and is cut after the third one when the column gets narrow").lineLimit(3).padding(h: 12, v: 8) } } }.frame(width: width, height: height).id("p1")
    }.frame(width: width, height: height).id("pager")
    """

    func texts(_ page: Element) -> [Element] {
        var out: [Element] = []
        page.forEachDescendant { if $0.kind == .text { out.append($0) } }
        return out
    }

    func testALiveResizeLaysOutOnlyTheShownPageAndTheOtherOneWhenItEnds() throws {
        let view = try make(source: PagerTests.framedSource)
        let p0 = try element(view, "p0"), p1 = try element(view, "p1")
        XCTAssertEqual(p0.frame, CGRect(x: 0, y: 0, width: 400, height: 330))
        XCTAssertEqual(p1.frame, CGRect(x: 400, y: 0, width: 400, height: 330))
        var detached: [(Element, CGSize?)] = []
        p1.forEachDescendant { if $0 !== p1, !$0.kind.isTransparent { detached.append(($0, $0.measuredFor)) } }
        XCTAssertEqual(texts(p1).count, 24)
        XCTAssertTrue(detached.allSatisfy { $0.1 != nil })

        view.viewWillStartLiveResize()
        for w in stride(from: CGFloat(398), through: 340, by: -2) {
            view.setFrameSize(NSSize(width: w, height: 330))
        }
        XCTAssertEqual(p0.frame, CGRect(x: 0, y: 0, width: 340, height: 330))
        XCTAssertLessThanOrEqual(texts(p0).filter { $0.frame.minY < 330 }.map(\.frame.maxX).max() ?? .infinity, 340)
        XCTAssertEqual(p1.frame.minX, 340, "the detached page waits in its slot")
        XCTAssertEqual(p1.frame.width, 400, "with the layout it had before the resize")
        for (e, measured) in detached {
            XCTAssertEqual(e.measuredFor, measured, "nothing on the detached page is measured while the resize runs")
        }
        XCTAssertTrue(view.layoutEngine.hasDeferredResize)

        view.viewDidEndLiveResize()
        XCTAssertFalse(view.layoutEngine.hasDeferredResize)
        XCTAssertLessThanOrEqual(texts(p0).map(\.frame.maxX).max() ?? .infinity, 340)
        XCTAssertEqual(p1.frame, CGRect(x: 340, y: 0, width: 340, height: 330))
        XCTAssertEqual(texts(p1).map(\.frame), texts(p0).map(\.frame), "the detached page settles exactly like the shown one")

        view.setFrameSize(NSSize(width: 360, height: 330))
        XCTAssertEqual(p1.frame, CGRect(x: 360, y: 0, width: 360, height: 330), "outside a live resize both pages follow the width")
        XCTAssertEqual(texts(p1).map(\.frame), texts(p0).map(\.frame))
    }

    func testASwipeDuringALiveResizeLaysOutTheNeighbourAtTheNewWidthBeforeItShows() throws {
        let view = try make(source: PagerTests.framedSource)
        let p0 = try element(view, "p0"), p1 = try element(view, "p1")
        view.viewWillStartLiveResize()
        view.setFrameSize(NSSize(width: 360, height: 330))
        XCTAssertEqual(p1.frame.width, 400)
        XCTAssertNil(p1.renderObject)
        drag(view, [(0, PagerTests.began, 0), (-30, PagerTests.changed, 16)])
        XCTAssertTrue(p1.rendered)
        XCTAssertEqual(p1.frame, CGRect(x: 360, y: 0, width: 360, height: 330))
        XCTAssertEqual(texts(p1).map(\.frame), texts(p0).map(\.frame))
        drag(view, [(-60, PagerTests.changed, 32), (-60, PagerTests.changed, 48), (-60, PagerTests.changed, 64), (0, PagerTests.ended, 600)])
        XCTAssertEqual(int(view, "page"), 1)
        view.setFrameSize(NSSize(width: 350, height: 330))
        XCTAssertEqual(p1.frame, CGRect(x: 350, y: 0, width: 350, height: 330))
        view.viewDidEndLiveResize()
        XCTAssertFalse(view.layoutEngine.hasDeferredResize)
        XCTAssertEqual(p0.frame, CGRect(x: 0, y: 0, width: 350, height: 330))
        XCTAssertEqual(texts(p1).map(\.frame), texts(p0).map(\.frame))
    }

    static let listsSource = """
    state page = 0
    state pos = 0.0
    state first = []
    state second = []
    state third = []
    component Rows(rows) {
        ScrollView { List(spacing: 0) { for r in rows key r.id {
            VStack(spacing: 2, alignment: .leading) {
                HStack { Text(r.title).lineLimit(1); Spacer(); if r.count > 0 { Text("\\(r.count)") } }
                Text(r.text)
            }.padding(h: 12, v: 8).fillWidth()
        } } }.fillWidth().fillHeight()
    }
    VStack(spacing: 0) {
        Text("header").frame(height: 30)
        Pager(selection: $page) {
            ZStack { Rows(rows: first) }.id("p0")
            ZStack { Rows(rows: second) }.id("p1")
            ZStack { Rows(rows: third) }.id("p2")
        }.onPage { pos = position }.fillWidth().fillHeight().id("pager")
    }
    on key(name) { if name == "tab" { page = (page + 1) % 3 } }
    """

    static func rows(_ name: String, long: Int = 0) -> Value {
        .list((0..<20).map { i in
            let text = i < long ? "\(name) \(i) grew into a much longer text that wraps over several lines in a narrow column of four hundred points or fewer" : "\(name) \(i)"
            return .record(["id": .int(i), "title": .string("\(name) \(i)"), "count": .int(i < long ? i + 1 : 0), "text": .string(text)])
        })
    }

    private func listsView() throws -> LoomView {
        let view = try make(source: PagerTests.listsSource)
        for name in ["first", "second", "third"] { view.runtime.set(name, PagerTests.rows(name)) }
        view.updateNow()
        return view
    }

    private func change(_ view: LoomView, _ name: String, row: Int, _ text: String) {
        _ = view.runtime.applyListOps(name, [.patch(key: .int(row), fields: ["text": .string(text), "count": .int(row + 1)], at: row)])
        view.updateNow()
    }

    private func assertLaidOut(_ view: LoomView, _ id: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let page = try element(view, id)
        func shot() -> [String] {
            let origin = view.rect(of: page).origin
            return texts(page).map { "\($0.style.text) \(view.rect(of: $0).offsetBy(dx: -origin.x, dy: -origin.y))" }
        }
        let shown = shot()
        XCTAssertTrue(page.rendered, file: file, line: line)
        XCTAssertFalse(shown.isEmpty, file: file, line: line)
        view.runtime.invalidateAllLayout()
        view.updateNow()
        XCTAssertEqual(shown, shot(), file: file, line: line)
    }

    private let grown = "changed while hidden into a much longer text that wraps over several lines in a narrow column of four hundred points or fewer"

    func testChangesOnAHiddenPageAreLaidOutWhenADragAttachesIt() throws {
        let view = try listsView()
        let pager = try element(view, "pager"), p1 = try element(view, "p1")
        let measures = view.layoutEngine.measureCount
        for row in 0..<4 { change(view, "second", row: row, grown) }
        XCTAssertEqual(view.layoutEngine.measureCount, measures, "nothing on the hidden page is measured")
        XCTAssertTrue(view.layoutEngine.holdsLayout(in: p1))
        drag(view, [(0, PagerTests.began, 0), (-30, PagerTests.changed, 16)])
        XCTAssertTrue(p1.rendered)
        XCTAssertEqual(pager.scrollOffset.x, 0)
        XCTAssertFalse(view.layoutEngine.holdsLayout(in: p1))
        let attached = view.layoutEngine.measureCount
        XCTAssertGreaterThan(attached, measures)
        drag(view, [(-30, PagerTests.changed, 32), (-30, PagerTests.changed, 48)])
        XCTAssertEqual(pager.scrollOffset.x, 90)
        XCTAssertEqual(double(view, "pos"), 0.225, accuracy: 0.0001)
        change(view, "third", row: 0, grown)
        XCTAssertEqual(view.layoutEngine.measureCount, attached, "dragging measures nothing")
        try assertLaidOut(view, "p1")
    }

    func testAChangedHiddenPageIsLaidOutHoweverItIsReached() throws {
        let ways: [(LoomView) throws -> Void] = [
            { view in XCTAssertTrue(view.handle("key", [.string("tab")])); XCTAssertTrue(view.handle("key", [.string("tab")])) },
            { view in view.runtime.set("page", .int(2)); view.updateNow() },
            { view in
                view.runtime.set("third", PagerTests.rows("third", long: 9))
                view.runtime.set("page", .int(2))
                view.updateNow()
            },
            { view in
                for start in [UInt64(1000), 1100] {
                    self.drag(view, [(0, PagerTests.began, start), (-60, PagerTests.changed, start + 8), (-60, PagerTests.changed, start + 16), (-60, PagerTests.changed, start + 24), (0, PagerTests.ended, start + 32)])
                }
            },
        ]
        for (i, reach) in ways.enumerated() {
            let view = try listsView()
            for row in 0..<4 {
                change(view, "second", row: row, grown)
                change(view, "third", row: row, grown)
            }
            try reach(view)
            XCTAssertEqual(int(view, "page"), 2, "way \(i)")
            try assertLaidOut(view, "p2")
        }
    }

    func testAHiddenPageKeepsUpWithResizeThemeAndRowChanges() throws {
        let changes: [(LoomView) -> Void] = [
            { $0.setFrameSize(NSSize(width: 300, height: 330)) },
            { $0.theme = .dark },
            { view in view.runtime.set("second", PagerTests.rows("second", long: 7)); view.updateNow() },
            { view in _ = view.runtime.applyListOps("second", [.remove(key: .int(2), at: 2)]); view.updateNow() },
            { view in view.viewWillStartLiveResize(); view.setFrameSize(NSSize(width: 280, height: 330)) },
        ]
        for (i, apply) in changes.enumerated() {
            for swipes in [false, true] {
                let view = try listsView()
                for row in 0..<4 { change(view, "second", row: row, grown) }
                apply(view)
                change(view, "second", row: 1, "short again")
                if swipes {
                    drag(view, [(0, PagerTests.began, 0), (-30, PagerTests.changed, 16)])
                } else {
                    view.runtime.set("page", .int(1))
                    view.updateNow()
                }
                if i == 4 { view.viewDidEndLiveResize() }
                try assertLaidOut(view, "p1")
            }
        }
    }

    func testAHiddenPageShowsTheColorsOfAThemeSetWhileHidden() throws {
        let source = """
        state page = 0
        Pager(selection: $page) {
            Text("first").id("p0")
            VStack { Text(spans: [["text": "Name: ", "color": "text"], ["text": "message"]]) }.id("p1")
        }
        """
        func pixels(_ prepare: (LoomView) -> Void) throws -> Data {
            let view = try make(source: source)
            prepare(view)
            view.updateNow()
            CATransaction.flush()
            let context = try XCTUnwrap(CGContext(data: nil, width: 800, height: 660, bitsPerComponent: 8, bytesPerRow: 3200, space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue))
            context.scaleBy(x: 2, y: 2)
            view.layer?.render(in: context)
            return Data(bytes: try XCTUnwrap(context.data), count: 3200 * 660)
        }
        let dark = try pixels { $0.theme = .dark; $0.updateNow(); $0.runtime.set("page", .int(1)) }
        let expected = try pixels { $0.runtime.set("page", .int(1)); $0.updateNow(); $0.theme = .dark }
        let light = try pixels { $0.runtime.set("page", .int(1)) }
        XCTAssertNotEqual(expected, light)
        XCTAssertEqual(dark, expected)
    }

    func testScrollingAHiddenPageUsesItsChangedLayout() throws {
        let view = try listsView()
        let p1 = try element(view, "p1")
        let scroll = try XCTUnwrap(p1.layoutChildren.first)
        let before = scroll.contentSize.height
        for row in 0..<4 { change(view, "second", row: row, grown) }
        XCTAssertEqual(scroll.contentSize.height, before)
        view.requestScroll(LoomScrollRequest(id: "p1", target: .reveal(gap: 0), animated: false))
        view.updateNow()
        XCTAssertGreaterThan(scroll.contentSize.height, before)
        XCTAssertFalse(view.layoutEngine.holdsLayout(in: p1))
    }

    func testTheSegmentsPillFollowsThePositionAndSpringsOnTheSettle() throws {
        let view = try make()
        let tabs = try element(view, "tabs")
        let layer = try XCTUnwrap(tabs.renderObject as? SegmentsLayer)
        drag(view, [(0, PagerTests.began, 0), (-30, PagerTests.changed, 16), (-100, PagerTests.changed, 32)])
        XCTAssertEqual(double(view, "pos"), 0.325, accuracy: 0.0001)
        XCTAssertNil(layer.selectionLayer.animation(forKey: "position"), "a drag moves the pill at once")
        let expected = LoomSegmentsGeometry.selectionFrame(at: 0.325, slots: layer.slotFrames)
        XCTAssertEqual(layer.selectionLayer.frame.minX, expected.minX, accuracy: 0.5)
        drag(view, [(0, PagerTests.ended, 600)])
        XCTAssertEqual(int(view, "page"), 0)
        XCTAssertNotNil(layer.selectionLayer.animation(forKey: "position"), "the settle springs it to the selected tab")
    }

    func testSegmentsBoundsNumericSelectionFromDecodedDocuments() throws {
        let source = """
        state selection = 0.0
        Segments(titles: ["One", "Two", "Three"], selected: selection).id("tabs")
        """
        let document = try Document(data: LoomCompiler.compile(source).encoded())
        let view = LoomView(document: document, frame: CGRect(x: 0, y: 0, width: 400, height: 330))
        view.updateNow()
        let tabs = try element(view, "tabs")
        let layer = try XCTUnwrap(tabs.renderObject as? SegmentsLayer)
        let selections: [(Double, Int?)] = [
            (.greatestFiniteMagnitude, 2), (-.greatestFiniteMagnitude, 0),
            (1.75, 1), (.infinity, 2), (0, 0), (.nan, 0), (-.infinity, 0), (2, 2),
        ]
        for (value, expected) in selections {
            view.runtime.set("selection", .double(value))
            view.updateNow()
            XCTAssertEqual(layer.selectedIndex, expected, "\(value)")
        }
    }

    func testPagerCompilesTheSelectionAsABindingOrAValue() throws {
        let bound = try LoomCompiler.compile("state p = 1\nPager(selection: $p) { Text(\"a\"); Text(\"b\") }")
        XCTAssertTrue(bound.nodes.contains { $0.kind == .hscroll && $0.prop(.pager) != nil && $0.prop(.binding) != nil })
        let value = try LoomCompiler.compile("state p = 1\nPager(selection: p) { Text(\"a\"); Text(\"b\") }.onChange { p = newValue }")
        XCTAssertTrue(value.nodes.contains { $0.kind == .hscroll && $0.prop(.value) != nil && $0.prop(.onChange) != nil })
        XCTAssertThrowsError(try LoomCompiler.compile("Pager(reveal: \"x\") { Text(\"a\") }"))
    }

    func testTheBinaryFormatKeepsThePagerPositionAndOnPage() throws {
        let compiled = try LoomCompiler.compile(PagerTests.source)
        let decoded = try Document(data: compiled.encoded())
        XCTAssertEqual(decoded, compiled)
        XCTAssertTrue(decoded.nodes.contains { $0.kind == .hscroll && $0.prop(.pager) == .constant(.bool(true)) && $0.prop(.onPage) != nil })
        XCTAssertTrue(decoded.nodes.contains { $0.kind == .segments && $0.prop(.position) != nil })
        let view = LoomView(document: decoded, frame: NSRect(x: 0, y: 0, width: 400, height: 330))
        view.updateNow()
        XCTAssertTrue(view.element(id: "pager")?.isPager == true)
    }

    func testAValueSelectionSwitchesThroughOnChange() throws {
        let view = try make(source: PagerTests.source.replacingOccurrences(of: "Pager(selection: $page) {", with: "Pager(selection: page) {").replacingOccurrences(of: "}.onPage {", with: "}.onChange { page = newValue }.onPage {"))
        drag(view, [(0, PagerTests.began, 0), (-60, PagerTests.changed, 16), (-60, PagerTests.changed, 32), (-60, PagerTests.changed, 48), (0, PagerTests.ended, 600)])
        XCTAssertEqual(int(view, "page"), 1)
    }

    func testOwnsHorizontalSwipeOverARevealRowEdgeAndAnOverflowingStrip() throws {
        let source = ##"""
        state page = 0
        Pager(selection: $page) {
            VStack(spacing: 0) {
                ScrollView(.horizontal) { HStack(spacing: 0) { for i in range(10) { Rect().frame(width: 100, height: 60) } } }.frame(height: 60).fillWidth().id("strip")
                VStack(spacing: 0) { Text("row").frame(height: 60) }
                    .frame(height: 60).fillWidth().background(.card).id("row")
                    .reveal(trailing: [["id": "pin", "title": "Pin", "color": "#34c759"]]) { }
                Rect().frame(height: 60).fillWidth().id("gap")
            }
            Rect()
        }.fillWidth().fillHeight()
        """##
        let view = try make(source: source)
        let zone: (CGFloat) -> CGFloat = { max(22, min(80, $0 / 6)) }
        func owns(_ x: CGFloat, _ y: CGFloat) -> Bool {
            view.ownsHorizontalSwipe(atWindowPoint: view.convert(CGPoint(x: x, y: y), to: nil), edgeZone: zone)
        }
        XCTAssertTrue(view.isFlipped)
        let strip = view.rect(of: try element(view, "strip"))
        let row = view.rect(of: try element(view, "row"))
        let gap = view.rect(of: try element(view, "gap"))
        XCTAssertTrue(owns(strip.midX, strip.midY))
        XCTAssertTrue(owns(row.minX + 10, row.midY))
        XCTAssertTrue(owns(row.maxX - 10, row.midY))
        XCTAssertFalse(owns(row.midX, row.midY))
        XCTAssertFalse(owns(gap.midX, gap.midY))
    }

    func testDetachedPagesAreHiddenFromVoiceOver() throws {
        let view = try make()
        let labels = view.accessibilityChildrenThroughScrollAreas().compactMap { ($0 as? NSAccessibilityElement)?.accessibilityLabel() }
        XCTAssertTrue(labels.contains("a0"))
        XCTAssertFalse(labels.contains("b0"))
    }

    func testOnlyADocumentWithAPagerTurnsThePagerBookkeepingOn() throws {
        XCTAssertTrue(LoomRuntime(document: try LoomCompiler.compile(PagerTests.source)).hasPagers)
        let plain = try make(source: "HStack { ScrollView(.horizontal) { HStack { for i in range(20) { Text(\"t\\(i)\").frame(width: 60) } } }.id(\"strip\") }")
        XCTAssertFalse(plain.runtime.hasPagers)
        XCTAssertFalse(plain.renderer.pagers)
        XCTAssertFalse(try element(plain, "strip").isPager)
        XCTAssertFalse(plain.pagerBlocksSwipeBack)
        plain.update(context: LoomUIContext(theme: .light, localize: { $0 }), document: try LoomCompiler.compile(PagerTests.source))
        XCTAssertTrue(plain.runtime.hasPagers)
        XCTAssertTrue(plain.renderer.pagers)
    }
}
