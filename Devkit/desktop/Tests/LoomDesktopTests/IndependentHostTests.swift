@testable import LoomDesktop
import LoomCompiler
import LoomCore
import XCTest
final class IndependentHostTests: XCTestCase {
    private var events: [String] = []
    private let size = CGSize(width: 200, height: 100)
    private let left = CGPoint(x: 50, y: 50), right = CGPoint(x: 150, y: 50)
    private func make(_ source: String) throws -> Screen {
        events = []
        let s = try Screen(document: LoomCompiler.compile(source), title: "", size: size, state: [:])
        s.clock.uptime = { 0 }
        s.emitted = { name, args in
            self.events.append(([name] + args.map(\.text)).joined(separator: " "))
            return true
        }
        draw(s, 0)
        return s
    }
    private func draw(_ s: Screen, _ times: Double...) { for t in times { s.frame(size, scale: 1, time: t) } }
    private func press(_ s: Screen, _ p: CGPoint) { s.down(p, button: 0, clicks: 1, modifiers: 0) }
    private func lift(_ s: Screen, _ p: CGPoint) { s.up(p, button: 0, clicks: 1, modifiers: 0) }
    private func click(_ s: Screen, _ points: CGPoint...) { for p in points { press(s, p); lift(s, p) } }
    private func adjust(_ s: Screen, _ ups: Bool...) throws {
        let n = try XCTUnwrap(s.accessNodes().first { $0.label == "Volume" })
        for up in ups { s.perform(n, up ? .increment : .decrement, value: .nan, text: "") }
    }
    private func slider(_ extra: String = "") -> String {
        "state v = 1\nSlider(value: $v, min: 1, max: 3, step: 0.5).accessibilityLabel(\"Volume\").onChange { emit(\"value\", v, newValue)\(extra) }"
    }
    private func segments(_ extra: String, _ suffix: String) -> String {
        "state tab = 0\nSegments(titles: [\"A\", \"B\"], binding: $tab).frame(width: 200, height: 100).onChange { emit(\"value\", tab)\(extra) }\(suffix)"
    }
    private func target(_ delay: String = "") -> String {
        "Rect().frame(width: 200, height: 100).onLongPress\(delay) { emit(\"hold\") }.onTap { emit(\"tap\") }"
    }
    func testLifecycleOfRootAndRecreatedChild() throws {
        let root = try make("Text(\"Root\").onAppear { emit(\"in\") }.onDisappear { emit(\"out\") }")
        draw(root, 0.1, 0.2)
        XCTAssertEqual(events, ["in"])
        let s = try make("state flag = true\nVStack { if flag { Text(\"Hello\").onAppear { emit(\"in\") }.onDisappear { emit(\"out\") } } }.onAppear { emit(\"root\") }.onDisappear { emit(\"gone\") }")
        draw(s, 0.1)
        XCTAssertEqual(events.sorted(), ["in", "root"])
        events = []
        for (i, visible) in [true, false, false, true, false].enumerated() {
            s.show(["flag": .bool(visible)])
            draw(s, Double(i) + 1, Double(i) + 1.5)
        }
        XCTAssertEqual(events, ["out", "in", "out"])
        s.show(["flag": .bool(true)])
        s.show(["flag": .bool(false)])
        draw(s, 7, 8)
        XCTAssertEqual(events, ["out", "in", "out"], "a child never framed must not appear")
    }
    func testFractionalSliderFromNonzeroMinimum() throws {
        let s = try make(slider())
        try adjust(s, false)
        XCTAssertEqual(events, [], "decrement at minimum is not an edit")
        try adjust(s, true, true)
        draw(s, 0.1, 0.2)
        XCTAssertEqual(events, ["value 1.5 1.5", "value 2 2"])
        try adjust(s, true, true, true, false)
        draw(s, 0.3, 0.4)
        XCTAssertEqual(Array(events.dropFirst(2)), ["value 2.5 2.5", "value 3 3", "value 2.5 2.5"])
    }
    func testHandlersRewritingTheirOwnSlotStayLive() throws {
        let volume = try make(slider("; v = 3"))
        try adjust(volume, true, true, false)
        draw(volume, 0.1)
        try adjust(volume, false)
        XCTAssertEqual(events, ["value 1.5 1.5", "value 2.5 2.5", "value 2.5 2.5"])
        let toggle = try make("state flag = true\nToggle(isOn: $flag).frame(width: 200, height: 100).onChange { emit(\"v\", flag); flag = false }")
        click(toggle, left, left, left)
        draw(toggle, 0.1)
        click(toggle, left)
        XCTAssertEqual(events, ["v false", "v true", "v true", "v true"])
        let tabs = try make(segments("; tab = 0", ""))
        click(tabs, right, right, left)
        draw(tabs, 0.1)
        click(tabs, left, right)
        XCTAssertEqual(events, ["value 1", "value 1", "value 1"])
    }
    func testReselectingSegmentOnlyTaps() throws {
        let s = try make(segments("", ".onTap { emit(\"tap\") }"))
        let steps: [([CGPoint], [String])] = [([left], ["tap"]), ([right, right], ["tap", "tap", "value 1"]), ([right], ["tap"]), ([left, left], ["tap", "tap", "value 0"])]
        for (i, step) in steps.enumerated() {
            events = []
            for p in step.0 { click(s, p) }
            draw(s, Double(i) + 1, Double(i) + 1.5)
            XCTAssertEqual(events.sorted(), step.1, "step \(i)")
        }
    }
    func testHoldDelayReleaseAndNextGesture() throws {
        for (delay, early, late) in [("", 0.34, 0.36), ("(delay: 0.2)", 0.19, 0.21), ("(delay: 0.8)", 0.79, 0.81)] {
            let s = try make(target(delay))
            for start in [0.0, 5.0] {
                events = []
                draw(s, start); press(s, left); draw(s, start + early / 2, start + early)
                XCTAssertEqual(events, [], "early \(delay) from \(start)")
                draw(s, start + late)
                XCTAssertEqual(events, ["hold"], "late \(delay) from \(start)")
                draw(s, start + 2); s.move(right, held: true); lift(s, right); click(s, left); draw(s, start + 4)
                XCTAssertEqual(events, ["hold", "tap"], "release \(delay) from \(start)")
            }
        }
    }
    func testHoldMovementIsPerAxisFromPressOrigin() throws {
        let cases: [([(CGFloat, CGFloat)], Bool)] = [([(2, 2), (-2, -2)], true), ([(2.5, 0)], false), ([(0, -2.5)], false), ([(1.5, 0), (3, 0)], false), ([(0, 3), (0, 0)], false)]
        for (moves, holds) in cases {
            let s = try make(target())
            press(s, left)
            for (dx, dy) in moves { s.move(CGPoint(x: left.x + dx, y: left.y + dy), held: true) }
            draw(s, 0.2, 0.4)
            XCTAssertEqual(events, holds ? ["hold"] : [], "\(moves)")
        }
    }
    func testHoldSurvivesRedrawThenRemovesItsOwnView() throws {
        let s = try make("state live = true\nstate flag = true\nVStack { if flag { Rect().frame(width: 200, height: 100).onLongPress { emit(\"hold\", live); flag = false }.onTap { emit(\"tap\") }.onDisappear { emit(\"out\") } } }")
        press(s, left); draw(s, 0.1); s.show(["live": .bool(false)]); draw(s, 0.2, 0.34)
        XCTAssertEqual(events, [])
        draw(s, 0.36, 0.5); lift(s, left); draw(s, 0.6)
        XCTAssertEqual(events, ["hold false", "out"])
        s.show(["flag": .bool(true)]); draw(s, 1, 1.1); click(s, left); draw(s, 2)
        XCTAssertEqual(events, ["hold false", "out", "tap"])
    }
    func testRootFieldKeepsFocusAcrossRedraws() throws {
        for byClick in [false, true] {
            let s = try make("TextField(\"Name\").id(\"name\").frame(width: 200, height: 100)")
            s.type("z")
            XCTAssertFalse(s.editing)
            XCTAssertFalse(s.focus(on: "missing"))
            if byClick { click(s, left) } else { XCTAssertTrue(s.focus(on: "name")) }
            for (i, letter) in ["a", "b", "c"].enumerated() { draw(s, Double(i) + 1, Double(i) + 1.5); XCTAssertTrue(s.editing); s.type(letter) }
            draw(s, 5)
            XCTAssertEqual(s.text("name"), "abc", "byClick \(byClick)")
        }
    }
    func testNestedBoundFieldEmitsOncePerEdit() throws {
        for (reset, expected) in [("", ["v a", "v ab", "v abc"]), ("; q = \"\"", ["v a", "v b", "v c"])] {
            let s = try make("state q = \"\"\nVStack { TextField(\"Name\", text: $q).id(\"name\").onChange { emit(\"v\", q)\(reset) } }")
            XCTAssertTrue(s.focus(on: "name"))
            draw(s, 0.1, 0.2)
            XCTAssertEqual(events, [], "focus is not an edit")
            s.type("a"); s.type("b"); draw(s, 0.3, 0.4); s.type("c"); draw(s, 0.5, 0.6)
            XCTAssertEqual(events, expected)
        }
    }
}
