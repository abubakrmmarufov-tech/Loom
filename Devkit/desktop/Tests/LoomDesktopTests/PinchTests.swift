@testable import LoomDesktop
import LoomCompiler
import XCTest

final class PinchTests: XCTestCase {
    private let size = CGSize(width: 200, height: 200)
    private var events: [String] = []

    private func open(_ source: String) throws -> Screen {
        let screen = try Screen(document: LoomCompiler.compile(source), title: "", size: size, state: [:])
        screen.emitted = { name, args in
            self.events.append(([name] + args.map(\.text)).joined(separator: " "))
            return true
        }
        return screen
    }

    func testAPinchStaysWithTheViewItStartedOver() throws {
        let screen = try open("""
        VStack(spacing: 0) {
            Rect().frame(width: 200, height: 100).onMagnify { emit("top", magnification, ended, x, y, cancelled) }
            Rect().frame(width: 200, height: 100).onMagnify { emit("bottom", magnification, ended) }
        }
        """)
        screen.frame(size, scale: 1, time: 0)
        screen.pinch(CGPoint(x: 20, y: 90), by: 0, .began)
        screen.pinch(CGPoint(x: 20, y: 120), by: 0.5, .changed)
        screen.pinch(CGPoint(x: 20, y: 120), by: 0, .cancelled)
        screen.pinch(CGPoint(x: 20, y: 120), by: 0.5, .changed)
        XCTAssertEqual(events, ["top 0 false 20 90 false", "top 0.5 false 20 120 false", "top 0 true 20 120 true"])
    }

    func testAControlAboveTakesThePinchFromAViewThatYields() throws {
        let screen = try open("""
        ZStack { Rect().frame(width: 200, height: 200).onMagnify { emit("pinch") }.yieldsToControls(); Rect().frame(width: 60, height: 60).onTap { emit("tap") } }
        """)
        screen.frame(size, scale: 1, time: 0)
        screen.pinch(CGPoint(x: 100, y: 100), by: 0, .began)
        XCTAssertEqual(events, [])
        screen.pinch(CGPoint(x: 10, y: 10), by: 0, .began)
        XCTAssertEqual(events, ["pinch"])
    }

    func testAnEmbeddedScreenTakesThePinch() throws {
        let window = try open("VStack(spacing: 0) { Rect().frame(width: 200, height: 50); Media(\"screen:child\").frame(width: 200, height: 150) }")
        let child = try open("Rect().fillWidth().fillHeight().onMagnify { emit(\"child\", magnification, x, y) }")
        window.embedded = { $0 == "screen:child" ? child : nil }
        window.frame(size, scale: 1, time: 0)
        window.pinch(CGPoint(x: 30, y: 60), by: 0, .began)
        window.pinch(CGPoint(x: 30, y: 60), by: 0.25, .changed)
        XCTAssertEqual(events, ["child 0 30 10", "child 0.25 30 10"])
    }
}
