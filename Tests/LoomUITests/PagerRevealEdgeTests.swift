import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class PagerRevealEdgeTests: XCTestCase {
    static let behaviour = [
        "a swipe over a reveal row inside a Pager reveals it as before when the row has no edge: option",
        "with edge: n the row claims a horizontal swipe only within n points of its leading or trailing side, and the pager takes a swipe that starts farther in",
        "while a row with edge: is open the pager does not page",
        "outside a Pager edge: still limits where a swipe starts the reveal",
    ]

    private var window: NSWindow?
    private var ignoredOcclusion = false

    override func setUp() {
        super.setUp()
        ignoredOcclusion = LoomView.framesIgnoreOcclusion
        LoomView.framesIgnoreOcclusion = true
    }

    override func tearDown() {
        window?.contentView = nil
        window?.close()
        window = nil
        LoomView.framesIgnoreOcclusion = ignoredOcclusion
        super.tearDown()
    }

    private func source(edge: String, pager: Bool = true) -> String {
        let list = """
        ScrollView {
            List(spacing: 0) {
                for i in range(12) {
                    Rect().fill(.card).frame(height: 60).fillWidth()
                        .reveal(leading: [["id": "read", "title": "Read", "color": "#8e8e93"]], trailing: [["id": "pin", "title": "Pin", "color": "#34c759"]]\(edge)) { emit("reveal", i, action) }
                }
            }
        }.fillWidth().fillHeight()
        """
        guard pager else { return "state page = 0\n" + list }
        return """
        state page = 0
        Pager(selection: $page) {
            \(list)
            ScrollView { VStack(spacing: 0) { for i in range(12) { Text("b\\(i)").frame(height: 60) } } }.fillWidth().fillHeight()
        }.fillWidth().fillHeight().id("pager")
        """
    }

    private func make(_ source: String) throws -> LoomView {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 330), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = LoomView(document: try LoomCompiler.compile(source), frame: NSRect(x: 0, y: 0, width: 400, height: 330))
        view.hostedViewsFollowScroll = true
        window.contentView = view
        self.window = window
        view.updateNow()
        return view
    }

    private static let began: Int64 = 1, changed: Int64 = 2, ended: Int64 = 4
    private static var clock: UInt64 = 3_000_000_000_000

    private func wheel(dx: CGFloat, phase: Int64, ms: UInt64) -> NSEvent {
        let x = Int32(LoomView.isScrollInverted ? dx : -dx)
        let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: x, wheel3: 0)!
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 0)
        cg.timestamp = PagerRevealEdgeTests.clock + ms * 1_000_000
        return NSEvent(cgEvent: cg)!
    }

    private func swipe(_ view: LoomView, at p: CGPoint, dx: CGFloat = -60, finish: Bool = true) {
        var steps: [(CGFloat, Int64, UInt64)] = [(0, Self.began, 0), (dx, Self.changed, 16), (dx, Self.changed, 32), (dx, Self.changed, 48)]
        if finish { steps.append((0, Self.ended, 600)) }
        for (delta, phase, ms) in steps { view.scrollWheel(with: wheel(dx: delta, phase: phase, ms: ms), at: p) }
        PagerRevealEdgeTests.clock += 10_000_000_000
    }

    private let middle = CGPoint(x: 200, y: 100)
    private let nearTrailing = CGPoint(x: 380, y: 100)

    func testWithoutEdgeTheRowKeepsTheSwipeAndThePagerStaysPut() throws {
        let view = try make(source(edge: ""))
        swipe(view, at: middle, finish: false)
        XCTAssertTrue(view.isRevealActive)
        XCTAssertEqual(view.runtime.value(of: "page")?.asInt, 0)
    }

    func testTheMiddleOfAnEdgeRowPagesAndTheEdgeReveals() throws {
        let view = try make(source(edge: ", edge: 60"))
        swipe(view, at: middle)
        XCTAssertFalse(view.isRevealActive)
        XCTAssertEqual(view.runtime.value(of: "page")?.asInt, 1)

        let edge = try make(source(edge: ", edge: 60"))
        swipe(edge, at: nearTrailing, finish: false)
        XCTAssertTrue(edge.isRevealActive)
        XCTAssertEqual(edge.runtime.value(of: "page")?.asInt, 0)
    }

    func testADisabledRevealRowLeavesTheSwipeToThePager() throws {
        let view = try make(source(edge: "").replacingOccurrences(of: "emit(\"reveal\", i, action) }", with: "emit(\"reveal\", i, action) }.disabled(true)"))
        swipe(view, at: middle)
        XCTAssertFalse(view.isRevealActive)
        XCTAssertEqual(view.runtime.value(of: "page")?.asInt, 1)
    }

    func testTheEdgeFollowsState() throws {
        let view = try make("state w = 60\n" + source(edge: ", edge: w"))
        swipe(view, at: middle)
        XCTAssertEqual(view.runtime.value(of: "page")?.asInt, 1)
        let wide = try make("state w = 250\n" + source(edge: ", edge: w"))
        swipe(wide, at: middle, finish: false)
        XCTAssertTrue(wide.isRevealActive)
        XCTAssertEqual(wide.runtime.value(of: "page")?.asInt, 0)
    }

    func testAnOpenEdgeRowKeepsThePagerFromPaging() throws {
        let view = try make(source(edge: ", edge: 60"))
        swipe(view, at: nearTrailing)
        XCTAssertTrue(view.isRevealOpen || view.isRevealActive)
        swipe(view, at: CGPoint(x: 200, y: 250))
        XCTAssertEqual(view.runtime.value(of: "page")?.asInt, 0)
    }

    func testOutsideAPagerEdgeStillLimitsWhereTheRevealStarts() throws {
        let view = try make(source(edge: ", edge: 60", pager: false))
        swipe(view, at: middle, finish: false)
        XCTAssertFalse(view.isRevealActive)
        let edge = try make(source(edge: ", edge: 60", pager: false))
        swipe(edge, at: nearTrailing, finish: false)
        XCTAssertTrue(edge.isRevealActive)
        let plain = try make(source(edge: "", pager: false))
        swipe(plain, at: middle, finish: false)
        XCTAssertTrue(plain.isRevealActive)
    }
}
