@testable import LoomDesktop
import LoomCompiler
import XCTest

final class PressTests: XCTestCase {
    func testDisablingAPressedButtonOnlyReleasesThePress() throws {
        let document = try LoomCompiler.compile("""
        state locked = false
        Button { Text("Send") }.frame(width: 100, height: 100).disabled(locked)
            .onPress { emit("press", pressed) }.onTap { emit("tap") }
            .onDoubleTap { emit("double") }.onLongPress { emit("hold") }
        """)
        let size = CGSize(width: 100, height: 100)
        let point = CGPoint(x: 50, y: 50)
        let cases = [(1, 0.2, false), (2, 0.2, false), (1, 0.4, false), (1, 0.2, true), (1, 0.4, true)]
        for (clicks, delay, reenable) in cases {
            let screen = try Screen(document: document, title: "", size: size, state: [:])
            var events: [String] = []
            screen.emitted = { name, args in
                events.append(([name] + args.map(\.text)).joined(separator: " "))
                return true
            }
            screen.clock.uptime = { 0 }
            screen.frame(size, scale: 1, time: 0)
            screen.down(point, button: 0, clicks: clicks, modifiers: 0)
            screen.change(0) { $0.set("locked", .bool(true)) }
            screen.frame(size, scale: 1, time: 0.1)
            if reenable {
                screen.change(0) { $0.set("locked", .bool(false)) }
                screen.frame(size, scale: 1, time: 0.15)
            }
            screen.frame(size, scale: 1, time: delay)
            screen.up(point, button: 0, clicks: clicks, modifiers: 0)
            XCTAssertEqual(events, ["press true", "press false"])
            screen.change(0) { $0.set("locked", .bool(false)) }
            screen.frame(size, scale: 1, time: 1)
            screen.down(point, button: 0, clicks: 1, modifiers: 0)
            screen.up(point, button: 0, clicks: 1, modifiers: 0)
            XCTAssertEqual(events.suffix(3), ["press true", "press false", "tap"])
        }
    }

    func testDisabledRowCanStillExplainWhyItIsDisabled() throws {
        let document = try LoomCompiler.compile("""
        HStack { Text("Details") }.frame(width: 100, height: 100)
            .disabled(true).onTap { emit("explain") }
        """)
        let size = CGSize(width: 100, height: 100)
        let screen = try Screen(document: document, title: "", size: size, state: [:])
        var events: [String] = []
        screen.emitted = { name, _ in
            events.append(name)
            return true
        }
        screen.frame(size, scale: 1, time: 0)
        let point = CGPoint(x: 50, y: 50)
        screen.down(point, button: 0, clicks: 1, modifiers: 0)
        screen.up(point, button: 0, clicks: 1, modifiers: 0)
        XCTAssertEqual(events, ["explain"])
    }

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
        screen.clock.uptime = { 0 }
        screen.frame(size, scale: 1, time: 0)
        screen.down(point, button: 0, clicks: 1, modifiers: 0)
        let edge = CGPoint(x: 52, y: 52)
        screen.move(edge, held: true)
        screen.frame(size, scale: 1, time: 0.349)
        XCTAssertEqual(events, ["press true"])
        screen.frame(size, scale: 1, time: 0.35)
        XCTAssertEqual(events, ["press true", "hold"])
        screen.up(edge, button: 0, clicks: 1, modifiers: 0)
        XCTAssertEqual(events, ["press true", "hold", "press false"])
    }

    func testAPressOnALinkStartsNoLongPress() throws {
        let document = try LoomCompiler.compile("""
        VStack { Text("[Terms](terms)").markdown().frame(width: 100, height: 40).onLink { emit("link") } }
            .onLongPress { emit("hold") }
        """)
        let size = CGSize(width: 100, height: 40), point = CGPoint(x: 10, y: 20)
        let screen = try Screen(document: document, title: "", size: size, state: [:])
        screen.clock.uptime = { 0 }
        var events: [String] = []
        screen.emitted = { name, _ in events.append(name); return true }
        screen.frame(size, scale: 1, time: 0)
        screen.down(point, button: 0, clicks: 1, modifiers: 0)
        screen.frame(size, scale: 1, time: 1)
        screen.up(point, button: 0, clicks: 1, modifiers: 0)
        XCTAssertEqual(events, ["link"])
    }

    func testMovingThreePointsCancelsALongPress() throws {
        let document = try LoomCompiler.compile("""
        Rect().frame(width: 100, height: 100).onLongPress { emit("hold") }
        """)
        let size = CGSize(width: 100, height: 100)
        let screen = try Screen(document: document, title: "", size: size, state: [:])
        screen.clock.uptime = { 0 }
        var events: [String] = []
        screen.emitted = { name, _ in events.append(name); return true }
        screen.frame(size, scale: 1, time: 0)
        screen.down(CGPoint(x: 50, y: 50), button: 0, clicks: 1, modifiers: 0)
        screen.move(CGPoint(x: 50, y: 53), held: true)
        screen.frame(size, scale: 1, time: 1)
        XCTAssertTrue(events.isEmpty)
    }

    func testASecondPressStartsItsOwnDelay() throws {
        let document = try LoomCompiler.compile("""
        Rect().frame(width: 100, height: 100).onLongPress(delay: 0.5) { emit("hold") }
        """)
        let size = CGSize(width: 100, height: 100), point = CGPoint(x: 50, y: 50)
        let screen = try Screen(document: document, title: "", size: size, state: [:])
        screen.clock.uptime = { 0 }
        var events: [String] = []
        screen.emitted = { name, _ in events.append(name); return true }
        screen.frame(size, scale: 1, time: 0)
        screen.down(point, button: 0, clicks: 1, modifiers: 0)
        screen.frame(size, scale: 1, time: 0.25)
        screen.down(point, button: 0, clicks: 1, modifiers: 0)
        screen.frame(size, scale: 1, time: 0.6)
        XCTAssertTrue(events.isEmpty)
        screen.frame(size, scale: 1, time: 0.75)
        XCTAssertEqual(events, ["hold"])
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

    func testDoubleClickPassesThePointAndStillTaps() throws {
        let document = try LoomCompiler.compile("""
        VStack {
            Rect().frame(width: 100, height: 100)
                .onDoubleTap { emit("double", x, y) }
                .onTap { emit("tap") }
        }.padding(20)
        """)
        let size = CGSize(width: 140, height: 140), point = CGPoint(x: 50, y: 60)
        let screen = try Screen(document: document, title: "", size: size, state: [:])
        var events: [String] = []
        screen.emitted = { name, args in
            events.append(([name] + args.map(\.text)).joined(separator: " "))
            return true
        }
        screen.frame(size, scale: 1, time: 0)
        for clicks in 1...2 {
            screen.down(point, button: 0, clicks: clicks, modifiers: 0)
            screen.up(point, button: 0, clicks: clicks, modifiers: 0)
        }
        XCTAssertEqual(events, ["tap", "double 30 40", "tap"])
    }
}
