import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class DocumentEventsTests: XCTestCase {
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

    private let source = """
    state phases = []
    state inputs = []
    on liveScroll(phase, y, id, t) { phases = phases + [[phase, y, id, t > 0]] }
    on windowInput(kind, dx, dy, phase, precise, over, momentum) { inputs = inputs + [[kind, dy, phase, precise, over]] }
    ScrollView {
        VStack(spacing: 0) {
            for i in range(60) { Text("Row \\(i)").frame(height: 40).fillWidth() }
        }
    }.id("feed")
    """

    private func make(_ source: String, trust: LoomTrust = .app) throws -> (LoomView, NSWindow) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = LoomView(document: try LoomCompiler.compile(source), frame: NSRect(x: 0, y: 0, width: 300, height: 400))
        view.runtime.trust = trust
        window.contentView = view
        view.updateNow()
        view.layerScrollMotion.glide.now = { [unowned self] in self.clock }
        return (view, window)
    }

    private func gesture(_ dy: Int32, phase: Int64 = 2) throws -> NSEvent {
        let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: dy, wheel2: 0, wheel3: 0))
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        return try XCTUnwrap(NSEvent(cgEvent: cg))
    }

    private func list(_ view: LoomView, _ name: String) -> [[Value]] {
        (view.runtime.value(of: name)?.asList ?? []).map { $0.asList ?? [] }
    }

    func testLiveScrollReportsTheUsersGestureWithItsOffset() throws {
        let (view, _) = try make(source)
        let p = CGPoint(x: 100, y: 100)
        view.scrollWheel(with: try gesture(0, phase: 1), at: p)
        view.scrollWheel(with: try gesture(-30), at: p)
        view.layerScrollMotion.flush()
        view.scrollWheel(with: try gesture(0, phase: 4), at: p)
        view.layerScrollMotion.flush()
        let phases = list(view, "phases")
        XCTAssertEqual(phases.first?.first?.asString, "began")
        XCTAssertEqual(phases.first?[2].asString, "feed")
        XCTAssertEqual(phases.first?.last, .bool(true))
        let changed = phases.filter { $0.first?.asString == "changed" }
        XCTAssertFalse(changed.isEmpty)
        XCTAssertEqual(changed.last?[1].asDouble ?? 0, 30, accuracy: 0.5)
    }

    func testAPullPastTheTopReportsNegativeOffsetsAndEndsAfterTheSpringBack() throws {
        let (view, _) = try make(source)
        let p = CGPoint(x: 100, y: 100)
        view.scrollWheel(with: try gesture(0, phase: 1), at: p)
        view.scrollWheel(with: try gesture(60), at: p)
        view.layerScrollMotion.flush()
        let pulled = list(view, "phases").filter { $0.first?.asString == "changed" }
        XCTAssertLessThan(pulled.last?[1].asDouble ?? 0, -2)
        view.scrollWheel(with: try gesture(0, phase: 4), at: p)
        view.layerScrollMotion.flush()
        for _ in 0..<240 {
            clock += 1.0 / 120
            view.layerScrollMotion.tick(1.0 / 120)
        }
        let phases = list(view, "phases")
        XCTAssertEqual(phases.last?.first?.asString, "ended")
        XCTAssertEqual(phases.last?[1].asDouble ?? -1, 0, accuracy: 0.5)
    }

    func testLiveScrollOffsetStartsAtZeroUnderATopContentInset() throws {
        let (view, _) = try make(source.replacingOccurrences(of: "}.id(", with: "}.contentInsets(top: 100).id("))
        let p = CGPoint(x: 100, y: 200)
        view.scrollWheel(with: try gesture(0, phase: 1), at: p)
        view.scrollWheel(with: try gesture(-30), at: p)
        view.layerScrollMotion.flush()
        let phases = list(view, "phases")
        XCTAssertEqual(phases.first?[1].asDouble ?? -1, 0, accuracy: 0.5)
        XCTAssertEqual(phases.last?.first?.asString, "changed")
        XCTAssertEqual(phases.last?[1].asDouble ?? 0, 30, accuracy: 0.5)
        view.scrollWheel(with: try gesture(0, phase: 4), at: p)
        view.layerScrollMotion.flush()
    }

    func testProgrammaticScrollsDoNotRunLiveScroll() throws {
        let (view, _) = try make(source)
        view.scroll(try XCTUnwrap(view.firstScroll()), toOffset: 120, animated: false)
        XCTAssertTrue(list(view, "phases").isEmpty)
    }

    func testWindowInputMonitorFollowsTheHandlerAndTheWindow() throws {
        let (view, window) = try make(source)
        XCTAssertNotNil(view.windowInputMonitor)
        window.contentView = nil
        XCTAssertNil(view.windowInputMonitor)
        let (plain, _) = try make("Text(\"x\")")
        XCTAssertNil(plain.windowInputMonitor)
        let (untrusted, _) = try make(source, trust: .user)
        XCTAssertNil(untrusted.windowInputMonitor)
        untrusted.trust = .app
        XCTAssertNotNil(untrusted.windowInputMonitor)
    }

    func testWindowInputReportsScrollsOverTheViewWithoutConsumingThem() throws {
        let (view, window) = try make(source)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 50, y: 50), modifierFlags: [], timestamp: 0,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        view.reportWindowInput(event, in: window)
        let inputs = list(view, "inputs")
        XCTAssertEqual(inputs.count, 1)
        XCTAssertEqual(inputs.first?.first?.asString, "press")
        XCTAssertEqual(inputs.first?.last, .bool(true))
    }

    func testCompilerRejectsExtraParameters() {
        XCTAssertThrowsError(try LoomCompiler.compile("on liveScroll(phase, y, id, t, extra) {}\nText(\"x\")"))
        XCTAssertThrowsError(try LoomCompiler.compile("on windowInput(a, b, c, d, e, f, g, h) {}\nText(\"x\")"))
        XCTAssertNoThrow(try LoomCompiler.compile("on liveScroll(phase) {}\nText(\"x\")"))
    }
}
