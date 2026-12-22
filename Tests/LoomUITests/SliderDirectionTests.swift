import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class SliderDirectionTests: XCTestCase {
    private var windows: [NSWindow] = []
    private var savedLens: (() -> Bool)?
    private var savedReduceMotion: (() -> Bool)?

    override func setUp() {
        super.setUp()
        savedLens = LoomControlLens.enabled
        savedReduceMotion = LoomStepSliderMotion.reduceMotion
        LoomStepSliderMotion.reduceMotion = { true }
        LoomControlLens.enabled = { false }
    }

    override func tearDown() {
        if let savedLens { LoomControlLens.enabled = savedLens }
        if let savedReduceMotion { LoomStepSliderMotion.reduceMotion = savedReduceMotion }
        windows.forEach { $0.contentView = nil; $0.close() }
        windows = []
        super.tearDown()
    }

    private func view(_ source: String, rtl: Bool) throws -> LoomView {
        let document = try Document(data: LoomCompiler.compile(source).encoded())
        let view = LoomView(document: document, theme: .light, frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        if rtl { view.userInterfaceLayoutDirection = .rightToLeft }
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        view.updateNow()
        return view
    }

    private func mouse(_ type: NSEvent.EventType, _ view: LoomView, _ e: Element, x: CGFloat) -> NSEvent {
        let r = view.rect(of: e)
        let p = view.convert(NSPoint(x: r.minX + x, y: r.midY), to: nil)
        return NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 0, windowNumber: view.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
    }

    private func click(_ view: LoomView, _ id: String, x: CGFloat) throws {
        let e = try XCTUnwrap(view.element(id: id))
        view.mouseDown(with: mouse(.leftMouseDown, view, e, x: x))
        view.mouseUp(with: mouse(.leftMouseUp, view, e, x: x))
        view.updateNow()
    }

    private func key(_ view: LoomView, _ code: UInt16) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: view.window!.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
        view.keyDown(with: event)
        view.updateNow()
    }

    private func double(_ view: LoomView, _ name: String) -> Double { view.runtime.value(of: name)?.asDouble ?? .nan }

    private func sliders(_ extra: String) -> String {
        """
        state v = 50.0
        VStack(spacing: 10) {
            Slider(value: $v, min: 0, max: 100\(extra)).frame(width: 200, height: 20).id("s")
        }
        """
    }

    func testAPlainSliderFillsFromTheRightAndAClickMapsFromTheRight() throws {
        let view = try view(sliders(""), rtl: true)
        let e = try XCTUnwrap(view.element(id: "s"))
        XCTAssertTrue(e.style.flipsForRightToLeft)
        XCTAssertEqual((e.renderObject as? CALayer)?.transform.m11, -1)
        try click(view, "s", x: 50)
        XCTAssertEqual(double(view, "v"), 75, accuracy: 0.5)
    }

    func testALineSliderAndAKnobSliderMapClicksFromTheRight() throws {
        let line = try view(sliders(", lineWidth: 3"), rtl: true)
        try click(line, "s", x: 50)
        XCTAssertEqual(double(line, "v"), 75, accuracy: 1)
        let knob = try view(sliders(", knob: 17"), rtl: true)
        try click(knob, "s", x: 8.5 + 183 * 0.25)
        XCTAssertEqual(double(knob, "v"), 75, accuracy: 1)
    }

    func testAProgressBarReusingASliderLayerHasNoKnob() throws {
        let view = try view("""
        state slider = true
        state bar = false
        state v = 0.5
        VStack(spacing: 10) {
            if slider { Slider(v).frame(width: 200, height: 20).id("s") }
            if bar { ProgressBar(value: 0.5).frame(width: 200, height: 4).id("p") }
        }
        """, rtl: false)
        let used = try XCTUnwrap(view.element(id: "s")?.renderObject as? BarLayer)
        view.runtime.set("slider", .bool(false))
        view.updateNow()
        view.runtime.set("bar", .bool(true))
        view.updateNow()
        let layer = try XCTUnwrap(view.element(id: "p")?.renderObject as? BarLayer)
        XCTAssertTrue(layer === used)
        XCTAssertNil(layer.knob.superlayer)
    }

    func testArrowKeysMoveTheKnobTheWayTheyPoint() throws {
        let view = try view(sliders(", step: 10"), rtl: true)
        view.focus(try XCTUnwrap(view.element(id: "s")))
        key(view, 123)
        XCTAssertEqual(double(view, "v"), 60, accuracy: 0.001, "left moves the knob left, towards the maximum")
        key(view, 124)
        key(view, 124)
        XCTAssertEqual(double(view, "v"), 40, accuracy: 0.001)
    }

    func testLeftToRightAndVerticalSlidersKeepTheirDirection() throws {
        let ltr = try view(sliders(""), rtl: false)
        let e = try XCTUnwrap(ltr.element(id: "s"))
        XCTAssertFalse(e.style.flipsForRightToLeft)
        try click(ltr, "s", x: 50)
        XCTAssertEqual(double(ltr, "v"), 25, accuracy: 0.5)
        let vertical = try view("""
        state v = 0.5
        VStack { Slider(v, step: 0.1, vertical: true).frame(width: 30, height: 120).id("s") }
        """, rtl: true)
        XCTAssertFalse(try XCTUnwrap(vertical.element(id: "s")).style.flipsForRightToLeft)
        let timeline = try view("""
        state v = 50.0
        VStack { Slider(value: $v, min: 0, max: 100).frame(width: 200, height: 20).layoutDirection(.leftToRight).id("s") }
        """, rtl: true)
        XCTAssertFalse(try XCTUnwrap(timeline.element(id: "s")).style.flipsForRightToLeft)
        try click(timeline, "s", x: 50)
        XCTAssertEqual(double(timeline, "v"), 25, accuracy: 0.5)
    }

    func testAStepSliderPutsTheFirstStepOnTheRightWithReadableTitles() throws {
        let view = try view("""
        state v = 1
        VStack {
            StepSlider(value: v, steps: ["1h", "1d", "1w", "Never"]).padding(h: 14, v: 12).fillWidth().onChange { v = newValue }.id("slider")
        }.frame(width: 400)
        """, rtl: true)
        let e = try XCTUnwrap(view.element(id: "slider"))
        let layer = try XCTUnwrap(e.renderObject as? StepSliderLayer)
        XCTAssertEqual(layer.transform.m11, -1)
        XCTAssertEqual(layer.titleLayers.count, 4)
        XCTAssertTrue(layer.titleLayers.allSatisfy { $0.transform.m11 == -1 }, "titles are flipped back so they read normally")
        let g = try XCTUnwrap(layer.geometry)
        let physical = view.rect(of: e).width - g.center(0)
        view.mouseDown(with: mouse(.leftMouseDown, view, e, x: physical))
        view.mouseUp(with: mouse(.leftMouseUp, view, e, x: physical))
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "v"), .int(0), "the physical right end is the first step")
        view.focus(e)
        key(view, 123)
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "v"), .int(1), "left steps towards the last step")
    }
}
