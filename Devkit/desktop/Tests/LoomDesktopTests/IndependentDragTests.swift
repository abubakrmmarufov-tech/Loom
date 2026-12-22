@testable import LoomDesktop
import LoomCompiler
import XCTest

final class IndependentDragTests: XCTestCase {
    private let size = CGSize(width: 100, height: 100)
    private var events: [String] = []
    private let first = CGPoint(x: 20, y: 20)
    private let second = CGPoint(x: 70, y: 70)

    private func make() throws -> Screen {
        let document = try LoomCompiler.compile("""
        Rect().frame(width: 100, height: 100)
            .onPress { emit("press", pressed, x, y) }
            .onLongPress { emit("hold") }
            .onDrag { emit("drag", dx, ended) }
            .onTap { emit("tap") }
        """)
        let screen = try Screen(document: document, title: "", size: size, state: [:])
        screen.clock.uptime = { 0 }
        screen.emitted = { name, args in
            self.events.append(([name] + args.map(\.text)).joined(separator: " "))
            return true
        }
        screen.frame(size, scale: 1, time: 0)
        return screen
    }

    func testLostReleaseAndDrag() throws {
        let s = try make()
        let edge = CGPoint(x: 72, y: 68)
        s.down(first, button: 0, clicks: 1, modifiers: 0)
        s.move(CGPoint(x: 30, y: 20), held: true)
        s.frame(size, scale: 1, time: 0.30)
        s.move(CGPoint(x: 90, y: 90), held: false)
        s.down(second, button: 0, clicks: 1, modifiers: 0)
        s.move(edge, held: true)
        let prefix = ["press true 20 20", "drag 10 false", "press false 30 20", "drag 10 true", "press true 70 70"]
        for t in [0.36, 0.64] {
            s.frame(size, scale: 1, time: t)
            XCTAssertEqual(events, prefix)
        }
        s.frame(size, scale: 1, time: 0.66)
        XCTAssertEqual(events, prefix + ["hold"])
        s.frame(size, scale: 1, time: 0.70)
        s.up(edge, button: 0, clicks: 1, modifiers: 0)
        s.frame(size, scale: 1, time: 1.10)
        XCTAssertEqual(events, prefix + ["hold", "press false 72 68"])
    }

    func testLostReleaseWithPendingTimer() throws {
        let s = try make()
        s.down(first, button: 0, clicks: 1, modifiers: 0)
        s.frame(size, scale: 1, time: 0.20)
        s.down(second, button: 0, clicks: 1, modifiers: 0)
        let prefix = ["press true 20 20", "press false 20 20", "press true 70 70"]
        for t in [0.36, 0.54] {
            s.frame(size, scale: 1, time: t)
            XCTAssertEqual(events, prefix)
        }
        s.frame(size, scale: 1, time: 0.56)
        XCTAssertEqual(events, prefix + ["hold"])
        s.frame(size, scale: 1, time: 0.60)
        s.up(second, button: 0, clicks: 1, modifiers: 0)
        XCTAssertEqual(events, prefix + ["hold", "press false 70 70"])
    }
}
