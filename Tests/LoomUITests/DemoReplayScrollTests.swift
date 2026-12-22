import AppKit
import LoomCompiler
import LoomCore
@testable import LoomTools
import LoomUI
import XCTest

final class DemoReplayScrollTests: XCTestCase {
    func testScrollReversalAtLeadingEdgeIsReplayedAndExported() throws {
        for horizontal in [false, true] {
            let axis = horizontal ? "(.horizontal)" : ""
            let childSize = horizontal ? "width: 1500, height: 60" : "height: 1500"
            let source = """
            ScrollView\(axis) {
                Rect().frame(\(childSize))
            }.id("scroller")
            """
            let view = try makeView(source)
            let scroll = try XCTUnwrap(view.element(id: "scroller"))
            let replay = record([-40, -20, 50, 25], in: view, scroll: scroll, horizontal: horizontal)

            XCTAssertEqual(offset(scroll, horizontal: horizontal), 75)
            try replay.play(view)
            XCTAssertEqual(offset(scroll, horizontal: horizontal), 75)

            let exported = try XCTUnwrap(replay.test)
            let steps = exported.split(separator: "\n").filter { $0.contains("scroll(") }
            XCTAssertEqual(steps, [#"    scroll(to: 0.0, id: "scroller")"#, #"    scroll(-60.0, id: "scroller")"#, #"    scroll(75.0, id: "scroller")"#])
            try checkExport(exported, screen: source)
        }
    }

    func testScrollReversalAtTrailingEdgePreservesTheReverseDistance() throws {
        let view = try makeView("""
        ScrollView {
            Rect().frame(height: 1500)
        }.id("scroller")
        """)
        let scroll = try XCTUnwrap(view.element(id: "scroller"))
        view.scroll(scroll, toOffset: scroll.maxScrollOffset, animated: false)
        let end = scroll.scrollOffset.y
        XCTAssertGreaterThan(end, 75)
        let replay = record([40, 20, -50, -25], in: view, scroll: scroll, horizontal: false)

        XCTAssertEqual(scroll.scrollOffset.y, end - 75)
        try replay.play(view)
        XCTAssertEqual(scroll.scrollOffset.y, end - 75)
    }

    func testExportRestoresAbsoluteOffsetsForScreensThatOpenScrolled() throws {
        for horizontal in [false, true] {
            let source: String
            if horizontal {
                source = #"""
                ScrollView(.horizontal, reveal: "item7") {
                    for i in range(12) {
                        Rect().frame(width: 90, height: 50).id("item\(i)")
                    }
                }.frame(width: 400, height: 50).id("scroller")
                """#
            } else {
                source = """
                ScrollView(anchor: .bottom) {
                    Rect().frame(height: 1500)
                }.frame(height: 220).id("scroller")
                """
            }
            let view = try makeView(source)
            let scroll = try XCTUnwrap(view.element(id: "scroller"))
            XCTAssertGreaterThan(offset(scroll, horizontal: horizontal), 70)
            let start: CGFloat = horizontal ? 120 : 0
            let resetBy = start - offset(scroll, horizontal: horizontal)
            if horizontal { view.scroll(scroll, byX: resetBy) } else { view.scroll(scroll, by: resetBy) }
            XCTAssertEqual(offset(scroll, horizontal: horizontal), start)

            let replay = record([70], in: view, scroll: scroll, horizontal: horizontal)
            let expected = Int(start + 70)
            XCTAssertEqual(offset(scroll, horizontal: horizontal), CGFloat(expected))
            try replay.play(view)
            XCTAssertEqual(offset(scroll, horizontal: horizontal), CGFloat(expected))

            let exported = try XCTUnwrap(replay.test)
            try checkExport(exported, screen: source, expectedOffset: expected)
            XCTAssertTrue(exported.contains("scroll(to: \(start), id: \"scroller\")"))
        }
    }

    func testMouseWheelIsReplayedByTheDistanceTheViewMoved() throws {
        for (horizontal, dx, dy) in [(false, Int32(0), Int32(-5)), (true, -5, 0), (true, 0, -5)] {
            let view = try makeView("""
            ScrollView\(horizontal ? "(.horizontal)" : "") {
                Rect().frame(width: \(horizontal ? 1500 : 400), height: \(horizontal ? 220 : 1500))
            }.frame(width: 400, height: 220).id("scroller")
            """)
            let scroll = try XCTUnwrap(view.element(id: "scroller"))
            let event = try wheel(dx: dx, dy: dy)
            let replay = DemoReplay()
            replay.start(view)
            replay.record(event)
            view.scrollWheel(with: event)
            replay.stop()
            let live = offset(scroll, horizontal: horizontal)
            XCTAssertGreaterThan(live, 5)

            try replay.play(view)
            XCTAssertEqual(offset(scroll, horizontal: horizontal), live)
        }
    }

    func testMouseWheelOverAStripThatCannotScrollRecordsTheOuterScroll() throws {
        let view = try makeView("""
        ScrollView {
            VStack(spacing: 0) {
                ScrollView(.horizontal) {
                    Rect().frame(width: 400, height: 220)
                }.frame(width: 400, height: 220).id("strip")
                Rect().frame(width: 400, height: 1500)
            }
        }.frame(width: 400, height: 220).id("page")
        """)
        let page = try XCTUnwrap(view.element(id: "page"))
        let event = try wheel(dx: 0, dy: -5)
        let replay = DemoReplay()
        replay.start(view)
        replay.record(event)
        view.scrollWheel(with: event)
        replay.stop()
        let live = page.scrollOffset.y
        XCTAssertGreaterThan(live, 5)

        try replay.play(view)
        XCTAssertEqual(page.scrollOffset.y, live)
    }

    private func wheel(dx: Int32, dy: Int32) throws -> NSEvent {
        let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0))
        cg.location = CGPoint(x: 100, y: 0)
        let top = try XCTUnwrap(NSEvent(cgEvent: cg)).locationInWindow.y
        cg.location = CGPoint(x: 100, y: top - 100)
        return try XCTUnwrap(NSEvent(cgEvent: cg))
    }

    private func makeView(_ source: String) throws -> LoomView {
        let view = LoomView(document: try LoomCompiler.compile(source), frame: NSRect(x: 0, y: 0, width: 400, height: 220))
        view.updateNow()
        return view
    }

    private func record(_ deltas: [CGFloat], in view: LoomView, scroll: Element, horizontal: Bool) -> DemoReplay {
        let replay = DemoReplay()
        replay.start(view)
        for delta in deltas {
            replay.append(.scroll("scroller", Double(delta)))
            if horizontal { view.scroll(scroll, byX: delta) } else { view.scroll(scroll, by: delta) }
        }
        replay.stop()
        return replay
    }

    private func offset(_ scroll: Element, horizontal: Bool) -> CGFloat {
        horizontal ? scroll.scrollOffset.x : scroll.scrollOffset.y
    }

    private func checkExport(_ body: String, screen: String, expectedOffset: Int = 75) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("loom-scroll-replay-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try screen.write(to: folder.appendingPathComponent("scroll.loom"), atomically: true, encoding: .utf8)
        let test = folder.appendingPathComponent("scroll.test.loom")
        let end = try XCTUnwrap(body.lastIndex(of: "}"))
        let check = #"    expect(element("scroller").scrollOffset == \#(expectedOffset))"#
        try (body[..<end] + check + "\n}\n").write(to: test, atomically: true, encoding: .utf8)
        let report = try LoomDeveloperTools().test(test)
        XCTAssertEqual(report.passed, 1, report.tests.compactMap(\.error).joined(separator: "\n"))
    }
}
