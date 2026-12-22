@testable import LoomDesktop
import LoomCompiler
import XCTest

final class TooltipTests: XCTestCase {
    private let size = CGSize(width: 200, height: 200)

    private func open(_ source: String) throws -> Screen { try Screen(document: LoomCompiler.compile(source), title: "", size: size, state: [:]) }

    private func buttons() throws -> Screen {
        let screen = try open("""
        VStack(spacing: 0) {
            Rect().frame(width: 200, height: 50).tooltip("First").onTap { emit("tap") }
            Rect().frame(width: 200, height: 50).help("Second")
            Rect().frame(width: 200, height: 100)
        }
        """)
        screen.frame(size, scale: 1, time: 0)
        return screen
    }

    func testATooltipShowsAfterThePointerRests() throws {
        let screen = try buttons()
        screen.move(CGPoint(x: 20, y: 20), held: false)
        screen.frame(size, scale: 1, time: 0.8)
        screen.move(CGPoint(x: 22, y: 20), held: false)
        screen.frame(size, scale: 1, time: 1.5)
        XCTAssertNil(screen.tooltip)
        screen.frame(size, scale: 1, time: 1.9)
        XCTAssertEqual(screen.tooltip?.text, "First")
        XCTAssertEqual(screen.tooltip?.at, CGPoint(x: 22, y: 20))
        screen.move(CGPoint(x: 20, y: 70), held: false)
        XCTAssertEqual(screen.tooltip?.text, "Second")
        screen.move(CGPoint(x: 20, y: 150), held: false)
        XCTAssertNil(screen.tooltip)
    }

    func testAPressHidesATooltipUntilThePointerLeaves() throws {
        let screen = try buttons(), p = CGPoint(x: 20, y: 20)
        screen.move(p, held: false)
        screen.frame(size, scale: 1, time: 1.1)
        XCTAssertNotNil(screen.tooltip)
        screen.down(p, button: 0, clicks: 1, modifiers: 0)
        screen.up(p, button: 0, clicks: 1, modifiers: 0)
        screen.move(CGPoint(x: 25, y: 20), held: false)
        screen.frame(size, scale: 1, time: 3)
        XCTAssertNil(screen.tooltip)
        screen.move(CGPoint(x: 20, y: 150), held: false)
        screen.move(p, held: false)
        screen.frame(size, scale: 1, time: 4.1)
        XCTAssertNotNil(screen.tooltip)
        screen.frame(size, scale: 1, time: 14.2)
        XCTAssertNil(screen.tooltip)
    }

    func testATooltipInAnEmbeddedScreenIsPlacedInTheWindow() throws {
        let window = try open("VStack(spacing: 0) { Rect().frame(width: 200, height: 40); Media(\"screen:child\").frame(width: 200, height: 160) }")
        let child = try open("Rect().fillWidth().fillHeight().tooltip(\"Inside\")")
        window.embedded = { $0 == "screen:child" ? child : nil }
        window.frame(size, scale: 1, time: 0)
        window.move(CGPoint(x: 30, y: 60), held: false)
        window.frame(size, scale: 1, time: 1.1)
        XCTAssertEqual(window.tooltip?.text, "Inside")
        XCTAssertEqual(window.tooltip?.at, CGPoint(x: 30, y: 60))
        window.exit()
        XCTAssertNil(window.tooltip)
    }

    func testATooltipStaysInTheWindow() {
        let text = CGSize(width: 80, height: 12)
        XCTAssertEqual(Painter.tooltipFrame(text, at: CGPoint(x: 10, y: 10), in: size), CGRect(x: 10, y: 30, width: 96, height: 20))
        XCTAssertEqual(Painter.tooltipFrame(text, at: CGPoint(x: 190, y: 190), in: size), CGRect(x: 100, y: 164, width: 96, height: 20))
    }
}
