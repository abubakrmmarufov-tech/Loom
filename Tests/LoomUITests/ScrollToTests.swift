import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@_spi(LoomTools) @testable import LoomUI

final class ScrollToTests: XCTestCase {
    func make(_ source: String, width: CGFloat = 400, height: CGFloat = 600) throws -> LoomView {
        let view = LoomView(document: try LoomCompiler.compile(source), frame: NSRect(x: 0, y: 0, width: width, height: height))
        view.updateNow()
        return view
    }

    func slot(_ view: LoomView, _ name: String) -> Value {
        view.runtime.value(of: name) ?? .null
    }

    func field(_ view: LoomView, _ name: String, _ key: String) -> Double? {
        guard case let .record(r) = slot(view, name) else { return nil }
        return r[key]?.asDouble
    }

    let chat = """
    import scroll
    state rows = map(range(300), i => ["id": i + 1])
    VStack(spacing: 0) {
        ScrollView(anchor: .bottom) {
            List { for r in rows key r.id { Text("Row \\(r.id)").frame(height: 30).fillWidth().id("r-\\(r.id)") } }
        }.grow().id("s")
    }
    on add() { rows.append(["id": count(rows) + 1]); scroll.to("s", "bottom", false) }
    on top() { scroll.to("s", "top", false) }
    on row(id, anchor) { scroll.to("r-\\(id)", anchor, false) }
    on offset(y) { scroll.toOffset("s", y, false) }
    on shifted(id, shift) { scroll.to("r-\\(id)", "top", false, shift) }
    on by(delta) { scroll.by("s", delta, false) }
    """

    func testScrollToEdgesAndAppendedRow() throws {
        let view = try make(chat)
        let scroll = try XCTUnwrap(view.element(id: "s"))
        view.scroll(scroll, toOffset: 1000, animated: false)
        XCTAssertFalse(scroll.sticksToBottom)
        view.handle("add")
        view.updateNow()
        XCTAssertEqual(scroll.scrollOffset.y, scroll.maxScrollOffset)
        XCTAssertTrue(scroll.sticksToBottom)
        XCTAssertNotNil(view.element(id: "r-301"))
        view.handle("top")
        view.updateNow()
        XCTAssertEqual(scroll.scrollOffset.y, 0)
        view.handle("offset", [.int(450)])
        view.updateNow()
        XCTAssertEqual(scroll.scrollOffset.y, 450)
    }

    func testScrollToARowRestsInsideTheContentInsets() throws {
        let view = try make(chat.replacingOccurrences(of: ".grow().id(\"s\")", with: ".contentInsets(top: 100, bottom: 50).grow().id(\"s\")"))
        let scroll = try XCTUnwrap(view.element(id: "s"))
        view.handle("row", [.int(50), .string("top")])
        view.updateNow()
        XCTAssertEqual(scroll.scrollOffset.y, 49 * 30)
        view.handle("row", [.int(100), .string("bottom")])
        view.updateNow()
        XCTAssertEqual(scroll.scrollOffset.y, 100 + 100 * 30 + 50 - scroll.frame.height)
        view.handle("row", [.int(150), .string("center")])
        view.updateNow()
        XCTAssertEqual(scroll.scrollOffset.y, 149 * 30 - (scroll.frame.height - 150 - 30) / 2)
    }

    func testScrollToAnUnrealisedRowWithAnchors() throws {
        let view = try make(chat)
        let scroll = try XCTUnwrap(view.element(id: "s"))
        XCTAssertNil(view.element(id: "r-5"))
        view.handle("row", [.int(5), .string("top")])
        view.updateNow()
        XCTAssertEqual(scroll.scrollOffset.y, 120)
        view.handle("row", [.int(100), .string("center")])
        view.updateNow()
        XCTAssertEqual(scroll.scrollOffset.y, 99 * 30 - (scroll.frame.height - 30) / 2)
        view.handle("row", [.int(150), .string("bottom")])
        view.updateNow()
        XCTAssertEqual(scroll.scrollOffset.y, 150 * 30 - scroll.frame.height)
        let before = scroll.scrollOffset.y
        view.handle("row", [.int(148), .string("")])
        view.updateNow()
        XCTAssertEqual(scroll.scrollOffset.y, before, "nearest leaves a visible row in place")
    }

    func testScrollToRowWithOffsetAndScrollByAreClamped() throws {
        let view = try make(chat)
        let scroll = try XCTUnwrap(view.element(id: "s"))
        XCTAssertNil(view.element(id: "r-50"))
        view.handle("shifted", [.int(50), .int(-10)])
        view.updateNow()
        XCTAssertEqual(scroll.scrollOffset.y, 49 * 30 - 10)
        view.handle("shifted", [.int(1), .int(-10)])
        view.updateNow()
        XCTAssertEqual(scroll.scrollOffset.y, 0)
        view.handle("by", [.int(75)])
        view.updateNow()
        XCTAssertEqual(scroll.scrollOffset.y, 75)
        view.handle("by", [.int(-50)])
        view.updateNow()
        XCTAssertEqual(scroll.scrollOffset.y, 25)
        view.handle("by", [.int(100000)])
        view.updateNow()
        XCTAssertEqual(scroll.scrollOffset.y, scroll.maxScrollOffset)
    }

    func testScrollToUnknownIdDoesNothing() throws {
        let view = try make(chat)
        let scroll = try XCTUnwrap(view.element(id: "s"))
        let before = scroll.scrollOffset.y
        view.handle("row", [.int(9999), .string("top")])
        view.updateNow()
        XCTAssertEqual(scroll.scrollOffset.y, before)
    }

    func testHorizontalScrollActionsRespectAnimation() throws {
        let view = try make("""
        import scroll
        ScrollView(.horizontal) {
            HList { for i in range(12) key i { Text("Card").frame(width: 90, height: 74).id("card-\\(i)") } }
        }.id("strip")
        on center() { scroll.to("card-4", "center") }
        on offset(animated) { scroll.toOffset("strip", 120, animated) }
        """, width: 300, height: 90)
        let strip = try XCTUnwrap(view.element(id: "strip"))
        let layer = try XCTUnwrap(strip.renderObject as? ScrollLayer)

        view.handle("center")
        view.updateNow()
        XCTAssertEqual(strip.scrollOffset.x, 255)
        let first = layer.content.animation(forKey: LoomView.revealKey) as? CABasicAnimation
        XCTAssertEqual(first?.fromValue as? CGFloat, 0)
        XCTAssertEqual(first?.toValue as? CGFloat, -255)

        view.handle("offset", [.bool(false)])
        view.updateNow()
        XCTAssertEqual(strip.scrollOffset.x, 120)
        XCTAssertNil(layer.content.animation(forKey: LoomView.revealKey))

        view.handle("center")
        view.updateNow()
        view.handle("offset", [.bool(true)])
        view.updateNow()
        XCTAssertEqual(strip.scrollOffset.x, 120)
        let last = layer.content.animation(forKey: LoomView.revealKey) as? CABasicAnimation
        XCTAssertEqual(last?.toValue as? CGFloat, -120)
    }
}
