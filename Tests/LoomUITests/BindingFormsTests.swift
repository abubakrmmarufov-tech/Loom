import AppKit
@testable import LoomCore
@testable import LoomCompiler
@testable import LoomTools
@testable import LoomUI
import XCTest

final class BindingFormsTests: XCTestCase {
    private func compileError(_ source: String) -> CompileError? {
        do {
            _ = try LoomCompiler.compile(source)
            return nil
        } catch {
            return error as? CompileError
        }
    }

    private func run(_ screen: String, tests: String, trust: LoomTrust = .app) throws -> LoomTestReport {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("loom-bindings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        try screen.write(to: folder.appendingPathComponent("s.loom"), atomically: true, encoding: .utf8)
        try tests.write(to: folder.appendingPathComponent("s.test.loom"), atomically: true, encoding: .utf8)
        return try LoomDeveloperTools(trust: trust).test(folder.appendingPathComponent("s.loom"))
    }

    func testAFieldOrAListItemInABindingNamesTheAlternativesAtTheArgument() {
        let field = compileError("state packs = [[\"id\": 1, \"archived\": false]]\nVStack {\n    for p in packs key p.id {\n        Toggle(isOn: $p.archived)\n    }\n}")
        XCTAssertEqual(field?.line, 4)
        XCTAssertEqual(field?.column, 22)
        XCTAssertEqual(field?.message.hasPrefix("expected a $binding: isOn: takes $slot, a whole state slot, or a component parameter that was given one; a field or a list item cannot be bound"), true, field?.message ?? "")
        XCTAssertEqual(field?.message.hasSuffix("Toggle(value: item.on).onTap { … }"), true, field?.message ?? "")
        let item = compileError("state packs = [[\"id\": 1, \"archived\": false]]\nToggle(isOn: $packs[0].archived)")
        XCTAssertEqual(item?.column, 14)
        XCTAssertEqual(item?.message.contains("Toggle(value: item.on).onTap"), true)
        let plain = compileError("state level = 1\nstate rows = [[\"v\": 1]]\nSlider(value: rows[0].v)")
        XCTAssertEqual(plain?.message.contains("Slider(item.level).onChange"), true, plain?.message ?? "")
        let text = compileError("state rows = [[\"t\": \"a\"]]\nTextField(\"Name\", text: rows[0].t)")
        XCTAssertEqual(text?.message.contains("keep the text in a slot of its own"), true, text?.message ?? "")
        let notSlot = compileError("VStack {\n    for p in [1] { Toggle(isOn: $p) }\n}")
        XCTAssertEqual(notSlot?.message.hasPrefix("unknown state p: isOn: takes $slot"), true, notSlot?.message ?? "")
        XCTAssertNil(compileError("state on = false\ncomponent Row(bound) { Toggle(isOn: bound) }\nRow(bound: $on)"))
    }

    func testADollarBindingOfAParameterWritesTheSlotItWasGiven() throws {
        let screen = """
        state draft = false
        state flag = false
        component Row(flag) { Toggle(isOn: $flag).id("row") }
        component Outer(flag) { Row(flag: $flag) }
        Outer(flag: $draft)
        """
        let tests = """
        test "bound" {
            tap("row")
            expect(state("draft") == true && state("flag") == false)
        }
        """
        let report = try run(screen, tests: tests)
        XCTAssertEqual(report.failed, 0, "\(report.tests.compactMap(\.error))")
        XCTAssertEqual(report.passed, 1)
        XCTAssertNil(compileError("state value = false\ncomponent Row(bound) { Toggle(isOn: $bound) }\nRow(bound: $value)"))
        let loop = compileError("state flag = false\nVStack {\n    for flag in [true] { Toggle(isOn: $flag) }\n}")
        XCTAssertEqual(loop?.message.hasPrefix("unknown state flag: isOn: takes $slot"), true, loop?.message ?? "")
    }

    func testPlainValueToggleRunsOnChangeWithTheNewValueAtEveryTrust() throws {
        let screen = """
        state packs = [["id": 1, "archived": false], ["id": 2, "archived": true]]
        state taps = 0
        state changes = []
        func setArchived(id, v) { packs[findIndex(packs, p => p.id == id)].archived = v }
        VStack {
            for p in packs key p.id {
                Toggle(value: p.archived).onChange { setArchived(p.id, newValue); changes.append(newValue) }.id("a-\\(p.id)")
            }
            Toggle(value: false).onTap { taps += 1 }.id("tap")
            Toggle(value: false).onChange { changes.append("both") }.onTap { taps += 100 }.id("both")
        }
        """
        let tests = """
        test "onChange" {
            tap("a-1")
            expect(state("packs")[0].archived == true)
            tap("a-2")
            expect(state("packs")[1].archived == false)
            tap("a-1")
            expect(state("packs")[0].archived == false)
            expect(count(state("changes")) == 3 && state("changes")[0] == true && state("changes")[1] == false)
        }
        test "onTap" {
            tap("tap")
            expect(state("taps") == 1)
        }
        test "onChange wins over onTap" {
            tap("both")
            expect(state("taps") == 0 && count(state("changes")) == 1)
        }
        """
        for trust in [LoomTrust.app, .user, .untrusted] {
            let report = try run(screen, tests: tests, trust: trust)
            XCTAssertEqual(report.failed, 0, "\(trust): \(report.tests.compactMap(\.error))")
            XCTAssertEqual(report.passed, 3)
        }
    }

    private final class Switch: LoomNativeControl {
        let view = NSView()
        var changed: ((Value) -> Void)?
        func update(_ element: Element, theme: LoomTheme, animated: Bool) {}
    }

    func testNativeToggleRunsItsOwnOnTapWhenItHasNoOnChange() throws {
        var made: [String: Switch] = [:]
        let document = try Document(data: LoomCompiler.compile("""
        state taps = 0
        state parent = 0
        VStack {
            Toggle(value: false).onTap { taps += 1 }.id("own")
            HStack { Toggle(value: false).id("inner") }.onTap { parent += 1 }
        }
        """).encoded())
        var context = LoomUIContext(theme: .light, localize: { $0 })
        context.nativeControls = [.toggle]
        context.makeNativeControl = { element, changed in
            let control = Switch()
            control.changed = changed
            made[element.style.id] = control
            return control
        }
        let view = LoomView(document: document, context: context, frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        addTeardownBlock { window.close() }
        view.updateNow()
        XCTAssertEqual(made.count, 2)
        made["own"]?.changed?(.bool(true))
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "taps"), .int(1))
        XCTAssertEqual(view.runtime.value(of: "parent"), .int(0))
        made["inner"]?.changed?(.bool(true))
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "parent"), .int(1))
    }

    func testSegmentsWithOnTapDoNotTapTheirParent() throws {
        for isNative in [false, true] {
            var made: Switch?
            let document = try Document(data: LoomCompiler.compile("""
            state own = 0
            state parent = 0
            VStack {
                VStack { Segments(titles: ["A", "B"], selected: 0).onTap { own += 1 }.id("s") }.onTap { parent += 1 }
            }
            """).encoded())
            var context = LoomUIContext(theme: .light, localize: { $0 })
            if isNative {
                context.nativeControls = [.segments]
                context.makeNativeControl = { _, changed in
                    let control = Switch()
                    control.changed = changed
                    made = control
                    return control
                }
            }
            let view = LoomView(document: document, context: context, frame: NSRect(x: 0, y: 0, width: 300, height: 200))
            let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            addTeardownBlock { window.close() }
            view.updateNow()
            if isNative {
                try XCTUnwrap(made?.changed)(.int(1))
            } else {
                view.pickSegment(try XCTUnwrap(view.element(id: "s")), 1, changed: true)
            }
            view.updateNow()
            XCTAssertEqual(view.runtime.value(of: "own"), .int(1), "native: \(isNative)")
            XCTAssertEqual(view.runtime.value(of: "parent"), .int(0), "native: \(isNative)")
        }
    }
}
