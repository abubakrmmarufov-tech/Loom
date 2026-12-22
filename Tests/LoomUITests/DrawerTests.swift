import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

@MainActor final class DrawerTests: XCTestCase {
    var windows: [NSWindow] = []
    var savedReduce: (() -> Bool)?

    override func setUp() {
        savedReduce = LoomDrawer.reducesMotion
        LoomDrawer.reducesMotion = { false }
    }

    override func tearDown() {
        if let savedReduce { LoomDrawer.reducesMotion = savedReduce }
        windows.forEach { $0.contentView = nil; $0.close() }
        windows = []
    }

    private func makeParent(width: CGFloat = 800) -> NSView {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 500), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 500))
        window.contentView = root
        windows.append(window)
        return root
    }

    private func page(_ text: String = "Menu") throws -> LoomView {
        let doc = try LoomCompiler.compile("""
        state count = 0
        VStack { Text("\(text)"); Button("More") { count += 1 }.id("more") }.fillWidth().fillHeight().background(.card)
        """)
        return LoomView(document: doc, frame: .zero, trust: .user, rendersInitially: false)
    }

    private func assertCurve(_ timing: CAMediaTimingFunction?, _ expected: [Float], line: UInt = #line) {
        var values: [Float] = []
        for index in 1...2 {
            var point: [Float] = [0, 0]
            timing?.getControlPoint(at: index, values: &point)
            values += point
        }
        for (a, b) in zip(values, expected) { XCTAssertEqual(a, b, accuracy: 0.0001, line: line) }
    }

    private func slide(_ view: LoomView) -> CGFloat {
        (view.layer?.presentation()?.value(forKeyPath: "transform.translation.x") as? CGFloat) ?? .nan
    }

    func testThePanelSlidesInFromTheLeadingEdgeOnTheMotionCurve() throws {
        let parent = makeParent()
        let content = try page()
        let drawer = LoomDrawer(content: content, motion: .named("desktop", milliseconds: 250))
        drawer.rightToLeft = false
        let clock = try XCTUnwrap(LoomTestAnimationClock(view: content, framesPerSecond: 120))
        drawer.present(in: parent)
        XCTAssertEqual(content.frame, CGRect(x: 0, y: 0, width: 304, height: 500))
        let slideAnimation = try XCTUnwrap(content.layer?.animation(forKey: LoomDrawer.slideKey) as? CABasicAnimation)
        XCTAssertEqual(slideAnimation.duration, 0.25)
        assertCurve(slideAnimation.timingFunction, [0.16, 0.72, 0.24, 1])
        XCTAssertEqual(slideAnimation.fromValue as? CGFloat, -304)
        var samples: [CGFloat] = []
        for _ in 0..<32 {
            clock.advance()
            samples.append(slide(content))
        }
        XCTAssertLessThan(samples[0], -100)
        XCTAssertEqual(samples.last ?? .nan, 0, accuracy: 0.5)
        XCTAssertEqual(samples, samples.sorted())
        let scrim = try XCTUnwrap(drawer.view.layer?.animation(forKey: LoomDrawer.scrimKey) as? CABasicAnimation)
        XCTAssertEqual(scrim.duration, 0.25)
        XCTAssertEqual(drawer.view.layer?.backgroundColor?.alpha ?? 0, 0.32, accuracy: 0.001)
    }

    func testDismissReversesFromTheCurrentPositionOnTheExitCurve() throws {
        let parent = makeParent()
        let content = try page()
        let drawer = LoomDrawer(content: content, motion: .named("desktop"))
        drawer.rightToLeft = false
        let clock = try XCTUnwrap(LoomTestAnimationClock(view: content, framesPerSecond: 120))
        drawer.present(in: parent)
        for _ in 0..<6 { clock.advance() }
        let midway = slide(content)
        drawer.dismiss()
        let back = try XCTUnwrap(content.layer?.animation(forKey: LoomDrawer.slideKey) as? CABasicAnimation)
        XCTAssertEqual(back.fromValue as? CGFloat ?? .nan, midway, accuracy: 0.5)
        XCTAssertEqual(back.toValue as? CGFloat, -304)
        assertCurve(back.timingFunction, [0.4, 0, 0.8, 0.4])
        XCTAssertTrue(drawer.isClosing)
    }

    func testAReopenedDrawerCanBeDismissedAgain() throws {
        LoomDrawer.reducesMotion = { true }
        let parent = makeParent()
        let drawer = LoomDrawer(content: try page())
        drawer.present(in: parent)
        drawer.dismiss()
        XCTAssertNil(drawer.view.superview)
        drawer.present(in: parent)
        XCTAssertFalse(drawer.isClosing)
        drawer.dismiss()
        XCTAssertNil(drawer.view.superview)
    }

    func testDrawerLeavesTheScrimVisibleOutsideThePanel() throws {
        LoomDrawer.reducesMotion = { true }
        let parent = makeParent()
        let drawer = LoomDrawer(content: try page())
        drawer.scrimOpacity = 0.4
        drawer.present(in: parent)
        defer { drawer.removeImmediately() }
        for theme in [LoomTheme.light, .dark] {
            drawer.view.theme = theme
            drawer.view.updateNow()
            XCTAssertEqual(drawer.view.content.backgroundColor?.alpha ?? 0, 0)
            XCTAssertEqual(drawer.view.layer?.backgroundColor?.alpha ?? 0, 0.4, accuracy: 0.001)
            XCTAssertEqual(drawer.content.content.backgroundColor?.alpha, 1)
        }
    }

    func testReduceMotionPresentsAndRemovesAtOnce() throws {
        LoomDrawer.reducesMotion = { true }
        let parent = makeParent()
        let drawer = LoomDrawer(content: try page())
        var dismissed = 0
        drawer.onDismiss = { dismissed += 1 }
        drawer.present(in: parent)
        XCTAssertNil(drawer.content.layer?.animation(forKey: LoomDrawer.slideKey))
        drawer.dismiss()
        XCTAssertNil(drawer.view.superview)
        XCTAssertEqual(dismissed, 1)
    }

    func testEscapeDismissesOtherKeysAreSwallowedAndCommandKeysPass() throws {
        LoomDrawer.reducesMotion = { true }
        let parent = makeParent()
        let drawer = LoomDrawer(content: try page())
        drawer.present(in: parent)
        func key(_ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: parent.window?.windowNumber ?? 0, context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
        }
        XCTAssertNil(drawer.handleKeyDown(key(0, "a")))
        XCTAssertNotNil(drawer.handleKeyDown(key(12, "q", .command)))
        XCTAssertNotNil(drawer.view.superview)
        XCTAssertNil(drawer.handleKeyDown(key(53, "\u{1b}")))
        XCTAssertNil(drawer.view.superview)
    }

    func testAClickOutsideThePanelDismissesAndInsideDoesNot() throws {
        LoomDrawer.reducesMotion = { true }
        let parent = makeParent()
        let drawer = LoomDrawer(content: try page())
        drawer.rightToLeft = false
        drawer.present(in: parent)
        func click(_ x: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: x, y: 100), modifierFlags: [], timestamp: 0, windowNumber: parent.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        drawer.view.mouseDown(with: click(100))
        XCTAssertNotNil(drawer.view.superview)
        drawer.view.mouseDown(with: click(600))
        XCTAssertNil(drawer.view.superview)
    }

    func testResizeKeepsTheChildAndItsStateAndRightToLeftUsesTheTrailingEdge() throws {
        LoomDrawer.reducesMotion = { true }
        let parent = makeParent()
        let content = try page()
        let drawer = LoomDrawer(content: content)
        drawer.rightToLeft = true
        drawer.present(in: parent)
        content.runtime.set("count", .int(3))
        parent.setFrameSize(NSSize(width: 300, height: 400))
        drawer.view.layoutSubtreeIfNeeded()
        XCTAssertTrue(drawer.content === content)
        XCTAssertEqual(content.runtime.value(of: "count"), .int(3))
        XCTAssertEqual(content.frame, CGRect(x: 36, y: 0, width: 264, height: 400))
        let next = try page("Other")
        drawer.replaceContent(next)
        XCTAssertNil(content.superview)
        XCTAssertTrue(next.superview === drawer.view)
        XCTAssertEqual(next.frame, CGRect(x: 36, y: 0, width: 264, height: 400))
    }

    func testAPresentedDrawerLivesUntilItIsDismissedAndTakesOnlyTheScrimAndPanelHits() throws {
        LoomDrawer.reducesMotion = { true }
        let parent = makeParent()
        let content = try page()
        weak var weakDrawer: LoomDrawer?
        var dismissed = 0
        autoreleasepool {
            let drawer = LoomDrawer(content: content)
            drawer.rightToLeft = false
            drawer.onDismiss = { dismissed += 1 }
            drawer.present(in: parent)
            weakDrawer = drawer
        }
        let shown = try XCTUnwrap(weakDrawer?.view)
        autoreleasepool { XCTAssertTrue(LoomDrawer.hosting(shown) === weakDrawer) }
        XCTAssertTrue(shown.superview === parent)
        XCTAssertEqual(shown.frame, parent.bounds)
        XCTAssertTrue(shown.hitTest(NSPoint(x: 600, y: 100)) === shown)
        XCTAssertTrue(shown.hitTest(NSPoint(x: 100, y: 100))?.isDescendant(of: content) == true)
        let secondPage = try page("Second")
        let second = autoreleasepool {
            let second = LoomDrawer(content: secondPage)
            second.present(in: parent)
            return second
        }
        XCTAssertNil(shown.superview)
        XCTAssertEqual(dismissed, 1)
        XCTAssertNil(weakDrawer)
        XCTAssertTrue(second.view.superview === parent)
        second.dismiss()
        XCTAssertNil(second.view.superview)
    }

    func testAClosingDrawerLetsClicksThrough() throws {
        let parent = makeParent()
        let drawer = LoomDrawer(content: try page(), motion: .named("desktop"))
        drawer.rightToLeft = false
        drawer.present(in: parent)
        XCTAssertNotNil(drawer.view.hitTest(NSPoint(x: 600, y: 100)))
        drawer.dismiss()
        XCTAssertTrue(drawer.isClosing)
        XCTAssertNil(drawer.view.hitTest(NSPoint(x: 600, y: 100)))
        XCTAssertNil(drawer.view.hitTest(NSPoint(x: 100, y: 100)))
    }

    func testKeyMonitorSwallowsPlainKeysAndEscapeInsteadOfForwardingThem() throws {
        final class RecordingWindow: NSWindow {
            var seenKeyCodes: [UInt16] = []
            override var canBecomeKey: Bool { true }
            override func sendEvent(_ event: NSEvent) {
                if event.type == .keyDown { seenKeyCodes.append(event.keyCode) }
                super.sendEvent(event)
            }
        }
        LoomDrawer.reducesMotion = { true }
        let window = RecordingWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        window.contentView = root
        window.makeKeyAndOrderFront(nil)
        windows.append(window)
        let drawer = LoomDrawer(content: try page())
        drawer.present(in: root)
        defer { drawer.removeImmediately() }
        let plain = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
        let command = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "k", charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40))
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
        NSApp.sendEvent(plain)
        NSApp.sendEvent(command)
        NSApp.sendEvent(escape)
        XCTAssertEqual(window.seenKeyCodes, [40])
        XCTAssertNil(drawer.view.superview)
    }
}
