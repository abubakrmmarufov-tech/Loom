import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class FocusableOptOutTests: XCTestCase {
    var windows: [NSWindow] = []

    override func tearDown() {
        windows.forEach { $0.contentView = nil; $0.close() }
        windows = []
    }

    private func makeView(_ body: String) throws -> LoomView {
        let doc = try Document(data: LoomCompiler.compile("""
        state taps = 0
        state size = 0.5
        state text = ""
        state tabbable = false
        \(body)
        """).encoded())
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        view.updateNow()
        return view
    }

    private func event(_ view: LoomView, _ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: view.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    private func tab(_ view: LoomView) {
        let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: view.window?.windowNumber ?? 0, context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)!
        view.keyDown(with: e)
    }

    private let picker = """
    ZStack(alignment: .topLeading) {
        Rect().frame(width: 32, height: 32).margin(leading: 20, top: 20).onTap { taps += 1 }.id("close")
        Rect().frame(width: 32, height: 32).margin(leading: 100, top: 20).onTap { taps += 1 }.focusable(false).id("swatch")
        Button("Done") { taps += 10 }.margin(leading: 160, top: 20).focusable(false).id("done")
        Slider(size).frame(width: 100, height: 20).margin(leading: 220, top: 20).onChange { size = newValue }.focusable(false).id("slider")
        TextField("Hex", text: $text).frame(width: 100, height: 22).margin(leading: 20, top: 100).id("hex")
    }
    """

    func testOptedOutControlsLeaveTheTabOrder() throws {
        let view = try makeView(picker)
        XCTAssertEqual(view.focusables().map { $0.style.id }, ["close", "hex"])
    }

    func testWithoutTheModifierEveryControlIsATabStop() throws {
        let view = try makeView(picker.replacingOccurrences(of: ".focusable(false)", with: ""))
        XCTAssertEqual(view.focusables().map { $0.style.id }, ["close", "swatch", "done", "slider", "hex"])
        let explicit = try makeView(picker.replacingOccurrences(of: ".focusable(false)", with: ".focusable()"))
        XCTAssertEqual(explicit.focusables().map { $0.style.id }, ["close", "swatch", "done", "slider", "hex"])
    }

    func testTabSkipsOptedOutControls() throws {
        let view = try makeView("""
        ZStack(alignment: .topLeading) {
            Rect().frame(width: 32, height: 32).margin(leading: 20, top: 20).onTap { taps += 1 }.id("close")
            Rect().frame(width: 32, height: 32).margin(leading: 100, top: 20).onTap { taps += 1 }.focusable(false).id("swatch")
            Rect().frame(width: 32, height: 32).margin(leading: 160, top: 20).onTap { taps += 1 }.id("eyedropper")
        }
        """)
        tab(view)
        XCTAssertEqual(view.focused?.style.id, "close")
        tab(view)
        XCTAssertEqual(view.focused?.style.id, "eyedropper")
        tab(view)
        XCTAssertEqual(view.focused?.style.id, "close")
    }

    func testAnOptedOutViewStillTapsWithTheMouse() throws {
        let view = try makeView(picker)
        view.mouseDown(with: event(view, .leftMouseDown, CGPoint(x: 116, y: 36)))
        view.mouseUp(with: event(view, .leftMouseUp, CGPoint(x: 116, y: 36)))
        XCTAssertEqual(view.runtime.value(of: "taps")?.asInt, 1)
        XCTAssertNil(view.focused)
    }

    func testTabSkipsDisabledViewsAndMovesOnFromOneThatBecameDisabled() throws {
        let view = try makeView("""
        VStack {
            Button("First") {}.id("first")
            Button("Save") {}.disabled(tabbable).id("save")
            Rect().frame(width: 32, height: 32).onTap { taps += 1 }.disabled(true).id("row")
            Toggle(value: false).onTap { taps += 1 }.disabled(true).id("toggle")
            Button("Last") {}.id("last")
        }
        """)
        view.focus(view.element(id: "save"))
        view.runtime.set("tabbable", .bool(true))
        view.updateNow()
        XCTAssertEqual(view.focusables().map { $0.style.id }, ["first", "last"])
        tab(view)
        XCTAssertEqual(view.focused?.style.id, "last")
    }

    func testTheModifierRemovesTheWholeSubtree() throws {
        let view = try makeView("""
        VStack {
            Rect().frame(width: 32, height: 32).onTap { taps += 1 }.id("first")
            HStack {
                Rect().frame(width: 32, height: 32).onTap { taps += 1 }.id("inner")
                TextField("Hex", text: $text).frame(width: 100, height: 22).id("field")
            }.focusable(false)
        }
        """)
        XCTAssertEqual(view.focusables().map { $0.style.id }, ["first"])
    }

    func testTheModifierFollowsState() throws {
        let view = try makeView("""
        HStack {
            Rect().frame(width: 32, height: 32).onTap { taps += 1 }.id("first")
            Rect().frame(width: 32, height: 32).onTap { taps += 1 }.focusable(tabbable).id("second")
        }
        """)
        XCTAssertEqual(view.focusables().map { $0.style.id }, ["first"])
        view.runtime.set("tabbable", .bool(true))
        view.updateNow()
        XCTAssertEqual(view.focusables().map { $0.style.id }, ["first", "second"])
    }
}
