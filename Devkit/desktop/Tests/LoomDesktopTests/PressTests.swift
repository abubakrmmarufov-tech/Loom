@testable import LoomDesktop
import LoomCompiler
import XCTest

final class PressTests: XCTestCase {
    func testPressesAndDoubleTapsReportThePoint() throws {
        let document = try LoomCompiler.compile("""
        Rect().frame(width: 40, height: 40).margin(leading: 30, top: 10)
            .onPress { emit("press", pressed, x, y) }
            .onDoubleTap { emit("double", x, y) }
        """)
        let size = CGSize(width: 100, height: 100), inside = CGPoint(x: 40, y: 30), outside = CGPoint(x: 90, y: 5)
        let screen = try Screen(document: document, title: "", size: size, state: [:])
        var events: [String] = []
        screen.emitted = { name, args in
            events.append(([name] + args.map(\.text)).joined(separator: " "))
            return true
        }
        screen.frame(size, scale: 1, time: 0)
        screen.down(inside, button: 0, clicks: 1, modifiers: 0)
        screen.move(outside, held: true)
        screen.up(outside, button: 0, clicks: 1, modifiers: 0)
        XCTAssertEqual(events, ["press true 10 20", "press false 60 -5"])
        events = []
        screen.down(inside, button: 0, clicks: 2, modifiers: 0)
        screen.up(inside, button: 0, clicks: 2, modifiers: 0)
        XCTAssertEqual(events, ["press true 10 20", "press false 10 20", "double 10 20"])
        events = []
        screen.down(inside, button: 0, clicks: 1, modifiers: 0)
        screen.move(outside, held: true)
        screen.move(inside, held: false)
        screen.down(inside, button: 0, clicks: 1, modifiers: 0)
        XCTAssertEqual(events, ["press true 10 20", "press false 60 -5", "press true 10 20"])
    }

    func testPressIsReleasedAfterALongPress() throws {
        let document = try LoomCompiler.compile("""
        Rect().frame(width: 100, height: 100)
            .onPress { emit("press", pressed) }
            .onLongPress { emit("hold") }
            .onTap { emit("tap") }
        """)
        let size = CGSize(width: 100, height: 100), point = CGPoint(x: 50, y: 50)
        let screen = try Screen(document: document, title: "", size: size, state: [:])
        var events: [String] = []
        screen.emitted = { name, args in
            events.append(([name] + args.map(\.text)).joined(separator: " "))
            return true
        }
        screen.frame(size, scale: 1, time: 0)
        screen.down(point, button: 0, clicks: 1, modifiers: 0)
        screen.frame(size, scale: 1, time: 5)
        screen.up(point, button: 0, clicks: 1, modifiers: 0)
        XCTAssertEqual(events, ["press true", "hold", "press false"])
    }

    func testTapListsTheHeldModifiers() throws {
        let document = try LoomCompiler.compile("""
        Rect().frame(width: 100, height: 100)
            .onTap { emit("tap", contains(modifiers, "shift"), join(modifiers, "+")) }
        """)
        let size = CGSize(width: 100, height: 100), point = CGPoint(x: 50, y: 50)
        let screen = try Screen(document: document, title: "", size: size, state: [:])
        var taps: [[String]] = []
        screen.emitted = { _, args in
            taps.append(args.map(\.text))
            return true
        }
        screen.frame(size, scale: 1, time: 0)
        for mask: UInt32 in [0, 1, 4, 8, 13] {
            screen.down(point, button: 0, clicks: 1, modifiers: mask)
            screen.up(point, button: 0, clicks: 1, modifiers: mask)
        }
        XCTAssertEqual(taps, [["false", ""], ["true", "shift"], ["false", "option"], ["false", "cmd"], ["true", "shift+cmd+option"]])
    }
}
