import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class ToggleLensTests: XCTestCase {
    private var windows: [NSWindow] = []
    private var savedLens: (() -> Bool)?

    override func setUp() {
        super.setUp()
        savedLens = LoomControlLens.enabled
    }

    override func tearDown() {
        if let savedLens { LoomControlLens.enabled = savedLens }
        windows.forEach { $0.contentView = nil; $0.close() }
        windows = []
        super.tearDown()
    }

    private func makeView(_ body: String = "Toggle(value: on).onTap { on = !on }") throws -> (LoomView, Element, ToggleLayer) {
        let doc = try Document(data: LoomCompiler.compile("state on = false\nVStack { \(body) }").encoded())
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        view.updateNow()
        var found: Element?
        view.runtime.root.forEachDescendant { if found == nil, $0.kind == .toggle { found = $0 } }
        let toggle = try XCTUnwrap(found)
        return (view, toggle, try XCTUnwrap(toggle.renderObject as? ToggleLayer))
    }

    private func mouse(_ type: NSEvent.EventType, at e: Element, dx: CGFloat = 0, in view: LoomView) -> NSEvent {
        let r = view.rect(of: e)
        let p = view.convert(NSPoint(x: r.midX + dx, y: r.midY), to: nil)
        return NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 0, windowNumber: view.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    func testPressShowsTheGlassLensOverTheLiftedThumbAndReleaseDropsIt() throws {
        try XCTSkipIf(LoomLensRuntime.shared == nil, "no liquid glass lens on this system")
        LoomControlLens.enabled = { true }
        let (view, toggle, layer) = try makeView()
        XCTAssertNil(layer.lens)
        view.mouseDown(with: mouse(.leftMouseDown, at: toggle, in: view))
        let lens = try XCTUnwrap(layer.lens)
        XCTAssertTrue(lens.root.superlayer === layer.lensHost)
        XCTAssertTrue(layer.lensHost.superlayer === layer.slider)
        XCTAssertEqual(lens.currentProgress, 1)
        XCTAssertEqual(lens.currentFrame, layer.thumbFrame(lifted: true))
        XCTAssertTrue(lens.hasSurface)
        XCTAssertEqual(layer.knob.opacity, 0)
        let lift = try XCTUnwrap(layer.knob.animation(forKey: "switchThumb") as? CAAnimationGroup)
        let fade = try XCTUnwrap(lift.animations?.compactMap { $0 as? CABasicAnimation }.first { $0.keyPath == "opacity" })
        XCTAssertEqual(fade.fromValue as? NSNumber, 1)
        XCTAssertEqual(fade.toValue as? NSNumber, 0)
        view.mouseUp(with: mouse(.leftMouseUp, at: toggle, in: view))
        XCTAssertEqual(lens.currentProgress, 0)
        XCTAssertEqual(lens.currentFrame, layer.thumbFrame(lifted: false))
        XCTAssertEqual(layer.knob.opacity, 1)
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "on"), .bool(true))
    }

    func testDragMovesTheLensWithTheThumb() throws {
        try XCTSkipIf(LoomLensRuntime.shared == nil, "no liquid glass lens on this system")
        LoomControlLens.enabled = { true }
        let (view, toggle, layer) = try makeView()
        view.mouseDown(with: mouse(.leftMouseDown, at: toggle, in: view))
        view.mouseDragged(with: mouse(.leftMouseDragged, at: toggle, dx: 6, in: view))
        XCTAssertNotEqual(layer.dragOffset, 0)
        XCTAssertEqual(layer.lensHost.transform.m41, layer.dragOffset, accuracy: 1e-9)
        XCTAssertEqual(layer.knob.transform.m41, layer.dragOffset, accuracy: 1e-9)
        view.mouseUp(with: mouse(.leftMouseUp, at: toggle, dx: 6, in: view))
        XCTAssertEqual(layer.lensHost.transform.m41, 0)
    }

    func testDraggingAMirroredSwitchTowardsItsLeftTurnsItOn() throws {
        LoomControlLens.enabled = { false }
        let (view, toggle, layer) = try makeView()
        view.userInterfaceLayoutDirection = .rightToLeft
        view.updateNow()
        view.mouseDown(with: mouse(.leftMouseDown, at: toggle, in: view))
        view.mouseDragged(with: mouse(.leftMouseDragged, at: toggle, dx: -30, in: view))
        XCTAssertTrue(layer.isOn)
        view.mouseUp(with: mouse(.leftMouseUp, at: toggle, dx: -30, in: view))
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "on"), .bool(true))
    }

    func testNoLensWhenTheHostTurnsItOff() throws {
        LoomControlLens.enabled = { false }
        let (view, toggle, layer) = try makeView()
        view.mouseDown(with: mouse(.leftMouseDown, at: toggle, in: view))
        XCTAssertTrue(layer.lifted)
        XCTAssertNil(layer.lens)
        XCTAssertEqual(layer.knob.opacity, 1)
        view.mouseUp(with: mouse(.leftMouseUp, at: toggle, in: view))
        XCTAssertNil(layer.lens)
    }

    func testResigningKeyOrActiveCancelsAPress() throws {
        LoomControlLens.enabled = { true }
        for name in [NSWindow.didResignKeyNotification, NSApplication.didResignActiveNotification] {
            let (view, toggle, layer) = try makeView()
            view.mouseDown(with: mouse(.leftMouseDown, at: toggle, in: view))
            view.mouseDragged(with: mouse(.leftMouseDragged, at: toggle, dx: 12, in: view))
            XCTAssertTrue(layer.lifted)
            XCTAssertTrue(layer.isOn)
            NotificationCenter.default.post(name: name, object: name == NSWindow.didResignKeyNotification ? view.window : nil)
            XCTAssertFalse(layer.lifted, name.rawValue)
            XCTAssertFalse(layer.isOn, name.rawValue)
            XCTAssertNil(layer.lens, name.rawValue)
            XCTAssertEqual(layer.knob.opacity, 1)
            view.mouseUp(with: mouse(.leftMouseUp, at: toggle, dx: 12, in: view))
            view.updateNow()
            XCTAssertEqual(view.runtime.value(of: "on"), .bool(false), name.rawValue)
        }
    }

    private func hostedView(_ source: String) throws -> (LoomView, Element, ToggleLayer) {
        let doc = try Document(data: LoomCompiler.compile(source).encoded())
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        view.updateNow()
        var found: Element?
        view.runtime.root.forEachDescendant { if found == nil, $0.kind == .toggle { found = $0 } }
        let toggle = try XCTUnwrap(found)
        return (view, toggle, try XCTUnwrap(toggle.renderObject as? ToggleLayer))
    }

    func testDisablingAButtonCancelsItsDraggedSwitch() throws {
        let (view, toggle, layer) = try hostedView("""
        state locked = false
        state taps = 0
        Button { Toggle(value: false).controlled(true) }.disabled(locked).onTap { taps += 1 }
        """)
        view.mouseDown(with: mouse(.leftMouseDown, at: toggle, in: view))
        view.runtime.set("locked", .bool(true))
        view.updateNow()
        view.mouseDragged(with: mouse(.leftMouseDragged, at: toggle, dx: 12, in: view))
        XCTAssertTrue(layer.isOn)
        view.mouseUp(with: mouse(.leftMouseUp, at: toggle, dx: 12, in: view))
        view.updateNow()
        XCTAssertFalse(layer.isOn)
        XCTAssertEqual(view.runtime.value(of: "taps"), .int(0))
    }

    func testADisabledViewRunsItsTapAndKeepsItsSwitch() throws {
        for source in [
            "Toggle(value: false).disabled(true).onTap { taps += 1 }",
            "HStack { Toggle(value: false) }.disabled(true).onTap { taps += 1 }",
        ] {
            let (view, toggle, layer) = try hostedView("state taps = 0\nVStack { \(source) }")
            view.mouseDown(with: mouse(.leftMouseDown, at: toggle, in: view))
            view.mouseUp(with: mouse(.leftMouseUp, at: toggle, in: view))
            let row = try XCTUnwrap(toggle.parent)
            view.activate(toggle.style.disabled ? toggle : row)
            view.updateNow()
            XCTAssertEqual(view.runtime.value(of: "taps"), .int(2), source)
            XCTAssertFalse(layer.isOn, source)
        }
    }

    func testADisabledBoundToggleTellsWhyWithoutChangingItsValue() throws {
        let (view, toggle, layer) = try hostedView("""
        state on = false
        state taps = 0
        VStack { Toggle(isOn: $on).disabled(true).onTap { taps += 1 } }
        """)
        view.mouseDown(with: mouse(.leftMouseDown, at: toggle, in: view))
        view.mouseUp(with: mouse(.leftMouseUp, at: toggle, in: view))
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "taps"), .int(1))
        XCTAssertEqual(view.runtime.value(of: "on"), .bool(false))
        XCTAssertFalse(layer.isOn)
    }

    func testASwitchDraggedInADisabledRowRunsTheTapAndGoesBack() throws {
        let (view, toggle, layer) = try hostedView("""
        state taps = 0
        HStack { Toggle(value: false) }.disabled(true).onTap { taps += 1 }
        """)
        view.mouseDown(with: mouse(.leftMouseDown, at: toggle, in: view))
        view.mouseDragged(with: mouse(.leftMouseDragged, at: toggle, dx: 12, in: view))
        XCTAssertTrue(layer.isOn)
        view.mouseUp(with: mouse(.leftMouseUp, at: toggle, dx: 12, in: view))
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "taps"), .int(1))
        XCTAssertFalse(layer.isOn)
    }

    func testASwitchDisabledDuringADragInsideATappableRowGoesBack() throws {
        let (view, toggle, layer) = try hostedView("""
        state locked = false
        state taps = 0
        HStack { Toggle(value: false).disabled(locked) }.onTap { taps += 1 }
        """)
        view.mouseDown(with: mouse(.leftMouseDown, at: toggle, in: view))
        view.runtime.set("locked", .bool(true))
        view.updateNow()
        view.mouseDragged(with: mouse(.leftMouseDragged, at: toggle, dx: 12, in: view))
        XCTAssertTrue(layer.isOn)
        view.mouseUp(with: mouse(.leftMouseUp, at: toggle, dx: 12, in: view))
        view.updateNow()
        XCTAssertFalse(layer.isOn)
        XCTAssertEqual(view.runtime.value(of: "taps"), .int(1))
    }

    func testADraggedSwitchInsideATappableRowKeepsItsPositionUnlessControlled() throws {
        for (allow, controlled) in [(false, false), (true, false), (false, true), (true, true)] {
            let body = "HStack { Text(\"Row\"); Spacer(); Toggle(value: on).controlled(\(controlled)) }.frame(width: 180, height: 44).onTap { taps = taps + 1; if \(allow) { on = !on } }"
            let (view, toggle, layer) = try hostedView("state on = false\nstate taps = 0\nVStack { \(body) }")
            let label = "allow \(allow) controlled \(controlled)"
            view.mouseDown(with: mouse(.leftMouseDown, at: toggle, in: view))
            view.mouseDragged(with: mouse(.leftMouseDragged, at: toggle, dx: 12, in: view))
            XCTAssertTrue(layer.isOn, label)
            view.mouseUp(with: mouse(.leftMouseUp, at: toggle, dx: 12, in: view))
            view.updateNow()
            XCTAssertEqual(view.runtime.value(of: "taps"), .int(1), label)
            XCTAssertEqual(view.runtime.value(of: "on"), .bool(allow), label)
            XCTAssertEqual(layer.isOn, allow || !controlled, label)
        }
    }

    func testAClickMovesASwitchWhoseHostAnswersLaterUnlessControlled() throws {
        for controlled in [false, true] {
            let (view, toggle, layer) = try hostedView("state on = false\nstate asks = 0\nVStack { Toggle(value: on).controlled(\(controlled)).onTap { asks = asks + 1 } }")
            view.mouseDown(with: mouse(.leftMouseDown, at: toggle, in: view))
            view.mouseUp(with: mouse(.leftMouseUp, at: toggle, in: view))
            view.updateNow()
            XCTAssertEqual(view.runtime.value(of: "asks"), .int(1))
            XCTAssertEqual(layer.isOn, !controlled, "controlled \(controlled)")
            view.runtime.set("on", .bool(true))
            view.updateNow()
            XCTAssertTrue(layer.isOn, "the host's answer settles the switch, controlled \(controlled)")
        }
    }

    func testAClickOnASwitchWithItsOwnStateFlipsItOnce() throws {
        for body in ["Toggle(value: on).onTap { on = !on }", "Toggle(isOn: $on)", "HStack { Toggle(value: on) }.frame(width: 180, height: 44).onTap { on = !on }"] {
            let (view, toggle, layer) = try hostedView("state on = false\nVStack { \(body) }")
            view.mouseDown(with: mouse(.leftMouseDown, at: toggle, in: view))
            view.mouseUp(with: mouse(.leftMouseUp, at: toggle, in: view))
            view.updateNow()
            XCTAssertEqual(view.runtime.value(of: "on"), .bool(true), body)
            XCTAssertTrue(layer.isOn, body)
        }
    }

    func testKeyboardAndVoiceOverPressMoveTheSwitchLikeAClick() throws {
        for controlled in [false, true] {
            let (view, toggle, layer) = try hostedView("state on = false\nstate asks = 0\nVStack { Toggle(value: on).controlled(\(controlled)).onTap { asks = asks + 1 } }")
            view.activate(toggle, flipping: toggle)
            XCTAssertEqual(view.runtime.value(of: "asks"), .int(1))
            XCTAssertEqual(layer.isOn, !controlled, "controlled \(controlled)")
        }
    }

    func testReuseClearsTheLens() throws {
        try XCTSkipIf(LoomLensRuntime.shared == nil, "no liquid glass lens on this system")
        LoomControlLens.enabled = { true }
        let (view, toggle, layer) = try makeView()
        view.mouseDown(with: mouse(.leftMouseDown, at: toggle, in: view))
        XCTAssertNotNil(layer.lens)
        layer.reset()
        XCTAssertNil(layer.lens)
        XCTAssertNil(layer.lensHost.sublayers?.first)
        XCTAssertEqual(layer.knob.opacity, 1)
    }
}
