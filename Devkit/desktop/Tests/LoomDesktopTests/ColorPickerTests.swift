@testable import LoomDesktop
import LoomCompiler
import LoomCore
import XCTest

final class ColorPickerTests: XCTestCase {
    private let size = CGSize(width: 350, height: 122)
    private var seen: [String] = []

    private func open(_ picker: String = "ColorPicker(color: color)", color: String = "\"#2481cc\"", keeps: Bool = true, size: CGSize? = nil) throws -> Screen {
        let size = size ?? self.size
        let screen = try Screen(document: try LoomCompiler.compile("""
        state color = \(color)
        state locked = false
        state saving = false
        on paint(c) { color = c }
        on lock(v) { locked = v }
        on save(v) { saving = v }
        VStack(spacing: 0) {
            \(picker).frame(width: \(Int(size.width)), height: \(Int(size.height))).disabled(locked).onTap { emit("tap") }
                .onChange { \(keeps ? "color = newValue; " : "")emit("color", newValue) }
        }.busy(saving)
        """), title: "", size: size, state: [:])
        seen = []
        screen.emitted = { [unowned self] name, args in
            seen.append(name == "color" ? args.first?.text ?? "" : name)
            return true
        }
        screen.frame(size, scale: 2, time: 0)
        return screen
    }

    private func picker(_ screen: Screen) throws -> ColorPicker {
        ColorPicker.of(try XCTUnwrap(screen.hit(CGPoint(x: 1, y: 1)) { $0.kind == .colorPicker }).element)
    }

    private func paint(_ screen: Screen, _ color: Value) {
        screen.send("paint", [color])
        screen.frame(size, scale: 2, time: 0)
    }

    private func gesture(_ screen: Screen, _ points: [(Double, Double)], release: Bool = true) {
        for (i, p) in points.enumerated() {
            let point = CGPoint(x: p.0, y: p.1)
            if i == 0 { screen.down(point, button: 0, clicks: 1, modifiers: 0) } else { screen.move(point, held: true) }
            screen.frame(size, scale: 2, time: 0)
        }
        guard release, let last = points.last else { return }
        screen.up(CGPoint(x: last.0, y: last.1), button: 0, clicks: 1, modifiers: 0)
        screen.frame(size, scale: 2, time: 0)
    }

    func testTheKnobAndPointerFollowTheColour() {
        let layout = ColorPickerLayout(size)
        XCTAssertEqual(layout.plane, CGRect(x: 0, y: 0, width: 350, height: 82))
        XCTAssertEqual(layout.bar, CGRect(x: 42, y: 82, width: 266, height: 29))
        XCTAssertEqual(layout.knob(hue: 0.5, saturation: 0.5), CGRect(x: 152.5, y: 18.5, width: 45, height: 45))
        XCTAssertEqual(layout.knob(hue: 0, saturation: 1), CGRect(x: 0, y: 0, width: 45, height: 45))
        XCTAssertEqual(layout.knob(hue: 1, saturation: 0), CGRect(x: 305, y: 37, width: 45, height: 45))
        XCTAssertEqual(layout.pointer(brightness: 1), CGRect(x: 36, y: 76, width: 12, height: 42))
        XCTAssertEqual(layout.pointer(brightness: 0), CGRect(x: 302, y: 76, width: 12, height: 42))
    }

    func testEveryColourSurvivesTheConversion() throws {
        let screen = try open(), picker = try picker(screen)
        for channel in stride(from: 0, through: 255, by: 15) {
            for (r, g, b) in [(channel, 40, 200), (200, channel, 40), (40, 200, channel), (channel, channel, channel), (channel, channel, 90)] {
                let hex = "#" + [r, g, b].map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
                paint(screen, .string(hex))
                XCTAssertEqual(picker.hex, hex)
            }
        }
    }

    func testPressDragAndReleaseReportTheColour() throws {
        let screen = try open(color: "\"#ff0000\"")
        gesture(screen, [(175, 41), (175, 41), (70, 0)])
        XCTAssertEqual(seen, ["#80ffff", "#ccff00", "#ccff00"])
    }

    func testAGestureKeepsItsPart() throws {
        let screen = try open(color: "\"#ff0000\""), picker = try picker(screen)
        gesture(screen, [(175, 97), (241.5, 10)])
        XCTAssertEqual(picker.brightness, 0.25)
        XCTAssertEqual([picker.hue, picker.saturation], [0, 1])
        gesture(screen, [(241.5, 77), (42, 40)])
        XCTAssertEqual(picker.brightness, 1)
        gesture(screen, [(70, 41), (140, 97)])
        XCTAssertEqual([picker.hue, picker.saturation, picker.brightness], [0.4, 0, 1])
    }

    func testADragOutsideIsClamped() throws {
        let screen = try open(), picker = try picker(screen)
        gesture(screen, [(100, 30), (-900, -900)])
        XCTAssertEqual([picker.hue, picker.saturation], [1.0 / 350, 1])
        gesture(screen, [(100, 30), (.infinity, 900)])
        XCTAssertEqual([picker.hue, picker.saturation], [1, 0])
        gesture(screen, [(100, 97), (900, 900)])
        XCTAssertEqual(seen.last, "#000000")
        gesture(screen, [(100, 97), (-900, 97)])
        XCTAssertEqual(seen.last, "#ffffff")
    }

    func testBlackWhiteAndGrayKeepTheHue() throws {
        let screen = try open(), picker = try picker(screen)
        let hue = picker.hue, saturation = picker.saturation
        gesture(screen, [(100, 97), (500, 97)])
        XCTAssertEqual(seen.last, "#000000")
        XCTAssertEqual([picker.hue, picker.saturation], [hue, saturation])
        gesture(screen, [(100, 97), (0, 97)])
        gesture(screen, [(140, 40), (140, 300)])
        XCTAssertEqual(seen.last, "#ffffff")
        XCTAssertEqual(picker.hue, 0.4)
    }

    func testTheScreensColourWinsAndItsEchoDoesNot() throws {
        let screen = try open(keeps: false), picker = try picker(screen)
        gesture(screen, [(175, 41)], release: false)
        let picked = picker.hex
        XCTAssertNotEqual(picked, "#2481cc")
        paint(screen, .string("#ff6a00"))
        XCTAssertEqual(picker.hex, "#ff6a00")
        screen.move(CGPoint(x: 175, y: 41), held: true)
        XCTAssertEqual(seen, [picked, "#80ffff"])
        screen.up(CGPoint(x: 175, y: 41), button: 0, clicks: 1, modifiers: 0)
        paint(screen, .string("#123456"))
        XCTAssertEqual(picker.hex, "#123456")
        for bad in [Value.null, .int(5), .string(""), .string("#12345"), .string("+12345"), .string("red"), .string("#zzzzzz"), .double(.nan)] {
            paint(screen, bad)
            XCTAssertEqual(picker.hex, "#123456")
        }
    }

    func testADisabledOrBusyPickerEndsTheDragWithoutARelease() throws {
        for block in ["lock", "save"] {
            let screen = try open()
            gesture(screen, [(100, 30)], release: false)
            for on in [true, false] {
                screen.send(block, [.bool(on)])
                screen.frame(size, scale: 2, time: 0)
            }
            screen.move(CGPoint(x: 200, y: 50), held: true)
            screen.up(CGPoint(x: 200, y: 50), button: 0, clicks: 1, modifiers: 0)
            XCTAssertEqual(seen.count, 1)
            screen.send(block, [.bool(true)])
            screen.frame(size, scale: 2, time: 0)
            gesture(screen, [(100, 30), (200, 50)])
            XCTAssertEqual(seen.count, 1)
        }
    }

    func testARemovedPickerEndsTheDrag() throws {
        let screen = try Screen(document: try LoomCompiler.compile("""
        state shown = true
        on hide() { shown = false }
        VStack { if shown { HStack { ColorPicker(color: "#2481cc").frame(width: 350, height: 122).onChange { emit("color") } } } }
        """), title: "", size: size, state: [:])
        screen.emitted = { [unowned self] name, _ in
            seen.append(name)
            return true
        }
        seen = []
        screen.frame(size, scale: 2, time: 0)
        gesture(screen, [(100, 30)], release: false)
        screen.send("hide")
        screen.frame(size, scale: 2, time: 0)
        screen.move(CGPoint(x: 200, y: 50), held: true)
        screen.up(CGPoint(x: 200, y: 50), button: 0, clicks: 1, modifiers: 0)
        XCTAssertEqual(seen, ["color"])
    }

    func testAPickerCanBeTheWholeScreen() throws {
        let screen = try Screen(document: try LoomCompiler.compile("""
        ColorPicker(color: "#ff0000").fillWidth().fillHeight().onChange { emit("color", newValue) }
        """), title: "", size: size, state: [:])
        screen.emitted = { [unowned self] _, args in
            seen.append(args.first?.text ?? "")
            return true
        }
        seen = []
        screen.frame(size, scale: 2, time: 0)
        gesture(screen, [(175, 41), (70, 0)])
        XCTAssertEqual(seen, ["#80ffff", "#ccff00", "#ccff00"])
    }

    func testAPressKeepsTheFocusedField() throws {
        let screen = try Screen(document: try LoomCompiler.compile("""
        state name = ""
        VStack(spacing: 0) {
            TextField("Name", text: $name).id("name").frame(width: 350, height: 30)
            ColorPicker(color: "#2481cc").frame(width: 350, height: 122)
        }
        """), title: "", size: CGSize(width: 350, height: 152), state: [:])
        screen.frame(CGSize(width: 350, height: 152), scale: 2, time: 0)
        XCTAssertTrue(screen.focus(on: "name"))
        screen.down(CGPoint(x: 60, y: 60), button: 0, clicks: 1, modifiers: 0)
        screen.up(CGPoint(x: 60, y: 60), button: 0, clicks: 1, modifiers: 0)
        XCTAssertTrue(screen.editing)
    }

    func testTinyPickersStaySafe() throws {
        for tiny in [CGSize(width: 1, height: 1), CGSize(width: 60, height: 122), CGSize(width: 84, height: 41), CGSize(width: 350, height: 20)] {
            let screen = try open(color: "\"#2481cc\"", size: tiny)
            let middle = (Double(tiny.width) / 2, Double(tiny.height) / 2)
            gesture(screen, [middle, (-10, 900), (900, -10)])
            XCTAssertTrue(seen.allSatisfy { $0.count == 7 && $0.hasPrefix("#") })
            XCTAssertGreaterThanOrEqual(seen.count, 2)
        }
    }
}
