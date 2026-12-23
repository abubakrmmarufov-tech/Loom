@testable import LoomDesktop
import LoomCompiler
import LoomCore
import XCTest

final class WheelTests: XCTestCase {
    private let size = CGSize(width: 100, height: 100), point = CGPoint(x: 25, y: 50)
    private let list = "ScrollView { Rect().frame(width: 100, height: 400) }.frame(width: 100, height: 100)"

    private func open(_ source: String) throws -> Screen {
        try Screen(document: LoomCompiler.compile(source), title: "", size: size, state: [:])
    }

    private func wheel(_ screen: Screen, dx: Double = 0, precise: Bool = true) -> [[String]] {
        var events: [[String]] = []
        screen.emitted = { events.append([$0] + $1.map(\.text)); return true }
        screen.frame(size, scale: 1, time: 0)
        screen.scroll(point, dx: dx, dy: -20, precise: precise)
        return events
    }

    private func isScrolled(_ screen: Screen) throws -> Bool {
        try XCTUnwrap(screen.hit(point) { $0.kind == .scroll }).element.scrollOffset.y > 0
    }

    func testOnScrollReceivesWheelLinesRatherThanScaledPixels() throws {
        let document = try LoomCompiler.compile("""
        Rect().frame(width: 100, height: 100).onScroll { emit("wheel", dy, precise) }
        """)
        let size = CGSize(width: 100, height: 100), point = CGPoint(x: 50, y: 50)
        let screen = try Screen(document: document, title: "", size: size, state: [:])
        var events: [String] = []
        screen.emitted = { name, args in
            events.append(([name] + args.map(\.text)).joined(separator: " "))
            return true
        }
        screen.frame(size, scale: 1, time: 0)
        screen.scroll(point, dx: 0, dy: -120, precise: false)
        screen.scroll(point, dx: 0, dy: -20, precise: true)
        XCTAssertEqual(events, ["wheel -3 false", "wheel -20 true"])
    }

    func testOnScrollAndSwallowsScrollStopTheWheel() throws {
        let list = """
        ScrollView {
            VStack(spacing: 0) {
                Rect().frame(width: 100, height: 50).onScroll { emit("wheel") }
                Rect().frame(width: 100, height: 400)
            }
        }.frame(width: 100, height: 100)
        """
        func wheel(_ source: String, at y: CGFloat) throws -> (offset: CGFloat?, events: [String]) {
            let size = CGSize(width: 100, height: 100), point = CGPoint(x: 50, y: y)
            let screen = try Screen(document: try LoomCompiler.compile(source), title: "", size: size, state: [:])
            var events: [String] = []
            screen.emitted = { name, _ in
                events.append(name)
                return true
            }
            screen.frame(size, scale: 1, time: 0)
            screen.scroll(point, dx: 0, dy: -20, precise: true)
            return (screen.hit(point) { $0.kind == .scroll }?.element.scrollOffset.y, events)
        }

        let handled = try wheel(list, at: 25)
        XCTAssertEqual(handled.offset, 0)
        XCTAssertEqual(handled.events, ["wheel"])
        let passed = try wheel(list, at: 75)
        XCTAssertGreaterThan(try XCTUnwrap(passed.offset), 0)

        let covered = "ZStack { \(list)\nRect().frame(width: 100, height: 100).swallowsScroll() }"
        XCTAssertEqual(try wheel(covered, at: 75).offset, 0)

        let below = "ZStack { Rect().frame(width: 100, height: 100).onScroll { emit(\"wheel\") }.yieldsToControls()\n\(list) }"
        let yielded = try wheel(below, at: 75)
        XCTAssertGreaterThan(try XCTUnwrap(yielded.offset), 0)
        XCTAssertEqual(yielded.events, [])
    }

    func testAPlainWheelHasNoPhase() throws {
        let screen = try open("Rect().frame(width: 100, height: 100).onScroll { emit(\"wheel\", phase, x, dx, dy) }")
        XCTAssertEqual(wheel(screen, dx: 3, precise: false), [["wheel", "", "25", "0.075", "-0.5"]])
        XCTAssertEqual(wheel(screen, dx: 3), [["wheel", "changed", "25", "3", "-20"]])
    }

    func testABusyViewLetsTheWheelThrough() throws {
        for modifier in ["onScroll { emit(\"wheel\") }", "swallowsScroll()"] {
            for busy in [true, false] {
                let screen = try open("ZStack { \(list)\nRect().frame(width: 100, height: 100).\(modifier).busy(\(busy)) }")
                XCTAssertEqual(wheel(screen).isEmpty, busy || modifier == "swallowsScroll()", modifier)
                XCTAssertEqual(try isScrolled(screen), busy, modifier)
            }
        }
    }

    func testOnScrollYieldsToAListAboveIt() throws {
        for (above, yields) in [("List { Rect().frame(width: 100, height: 400) }", true), ("Rect().frame(width: 100, height: 400).onTap { }", false)] {
            let screen = try open("""
            ScrollView {
                ZStack {
                    Rect().frame(width: 100, height: 400).onScroll { emit("wheel") }.yieldsToControls()
                    \(above)
                }.frame(width: 100, height: 400)
            }.frame(width: 100, height: 100)
            """)
            XCTAssertEqual(wheel(screen).isEmpty, yields, above)
            XCTAssertEqual(try isScrolled(screen), yields, above)
        }
    }

    func testAnEmbeddedScreenGetsTheWheelOnlyWhereNothingAboveTakesIt() throws {
        let media = "Media(\"screen:child\").frame(width: 100, height: 100)", cover = "Rect().frame(width: 100, height: 100)"
        let cases: [(source: String, events: [[String]], reaches: Bool)] = [
            ("ZStack { \(media)\n\(cover) }", [], true),
            ("ZStack { \(media)\n\(cover).onScroll { emit(\"wheel\") } }", [["wheel"]], false),
            ("ZStack { \(media)\n\(cover).swallowsScroll() }", [], false),
            ("ZStack { \(media) }.onScroll { emit(\"wheel\") }", [], true),
            ("ZStack { \(media) }.swallowsScroll()", [], true),
        ]
        for (source, events, reaches) in cases {
            let window = try open(source), child = try open(list)
            window.embedded = { $0 == "screen:child" ? child : nil }
            XCTAssertEqual(wheel(window), events, source)
            XCTAssertEqual(try isScrolled(child), reaches, source)
        }
    }

    func testSwallowsScrollStopsTheWheelAnEmbeddedScreenDoesNotUse() throws {
        let window = try open("ZStack { \(list)\nZStack { Media(\"screen:child\").frame(width: 100, height: 100) }.swallowsScroll() }")
        let child = try open("Rect().frame(width: 100, height: 100)")
        window.embedded = { $0 == "screen:child" ? child : nil }
        XCTAssertEqual(wheel(window), [])
        XCTAssertFalse(try isScrolled(window))
    }

    func testAViewMovedByOnScrollFollowsTheFingersInSpiteOfItsAnimation() throws {
        let size = CGSize(width: 100, height: 100), point = CGPoint(x: 50, y: 50)
        let document = try LoomCompiler.compile("""
        state pos = 0
        ZStack(alignment: .topLeading) {
            ZStack { Image("face").frame(width: 40, height: 40) }.frame(width: 40, height: 40)
                .offset(y: pos).animation(duration: 1, curve: "linear")
        }.frame(width: 100, height: 100).onScroll { pos = pos + dy }
        """)
        let screen = try Screen(document: document, title: "", size: size, state: [:])
        var top: CGFloat?
        screen.draw { _, canvas, rect in
            top = canvas.t.bounds(rect).minY
            return true
        }
        screen.frame(size, scale: 1, time: 0)
        screen.scroll(point, dx: 0, dy: 20, precise: true)
        screen.frame(size, scale: 1, time: 0.1)
        XCTAssertEqual(try XCTUnwrap(top), 20, accuracy: 0.001)
        XCTAssertTrue(screen.glide(point, dx: 0, dy: 10))
        screen.frame(size, scale: 1, time: 0.2)
        XCTAssertEqual(try XCTUnwrap(top), 30, accuracy: 0.001)
    }
}
