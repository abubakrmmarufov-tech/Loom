import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@_spi(LoomTools) @testable import LoomUI

final class KeyRoutingTests: XCTestCase {
    func make(_ source: String, width: CGFloat = 400, height: CGFloat = 600) throws -> LoomView {
        let view = LoomView(document: try LoomCompiler.compile(source), frame: NSRect(x: 0, y: 0, width: width, height: height))
        view.updateNow()
        return view
    }

    func slot(_ view: LoomView, _ name: String) -> Value {
        view.runtime.value(of: name) ?? .null
    }

    func field(_ view: LoomView, _ name: String, _ key: String) -> Double? {
        guard case let .record(r) = slot(view, name) else { return nil }
        return r[key]?.asDouble
    }

    let keys = """
    state log = []
    state index = 0
    VStack { Text("\\(index)").id("index") }
    on key(name, mods) { log.append(count(mods) > 0 ? name + "+" + mods[0] : name); if name == "right" { index += 1 } }
    """

    func testKeysReachTheDocument() throws {
        let view = try make(keys)
        view.routesKeys = true
        for name in ["right", "left", "escape", "pageup", "pagedown", "home", "end", "shift+up", "cmd+down"] {
            XCTAssertTrue(view.automationKey(name), name)
        }
        view.updateNow()
        XCTAssertEqual(slot(view, "log"), .list(["right", "left", "escape", "pageUp", "pageDown", "home", "end", "up+shift", "down+cmd"].map { .string($0) }))
        XCTAssertEqual(slot(view, "index").asInt, 1)
    }

    func testKeysStayWithTheHostUnlessItTurnsRoutingOn() throws {
        let view = try make(keys)
        XCTAssertFalse(view.routesKeys)
        XCTAssertTrue(view.automationKey("right"))
        view.updateNow()
        XCTAssertEqual(slot(view, "index").asInt, 0)
    }

    func testFocusedSliderKeepsArrows() throws {
        let view = try make("""
        state v = 0.5
        state log = []
        VStack { Slider(value: $v).frame(width: 200).id("slider") }
        on key(name) { log.append(name) }
        """)
        view.routesKeys = true
        view.focus(try XCTUnwrap(view.element(id: "slider")))
        XCTAssertTrue(view.automationKey("right"))
        XCTAssertTrue(view.automationKey("up"))
        view.updateNow()
        XCTAssertEqual(slot(view, "log"), .list([.string("up")]))
        XCTAssertGreaterThan(slot(view, "v").asDouble ?? 0, 0.5)
    }

    func testFocusedStepSliderKeepsArrows() throws {
        let view = try make("""
        state v = 0
        state log = []
        VStack { StepSlider(value: v, steps: ["A", "B", "C"]).fillWidth().onChange { v = newValue }.id("slider") }
        on key(name) { log.append(name) }
        """)
        view.routesKeys = true
        view.focus(try XCTUnwrap(view.element(id: "slider")))
        XCTAssertTrue(view.automationKey("right"))
        view.updateNow()
        XCTAssertEqual(slot(view, "v"), .int(1))
        XCTAssertTrue(view.automationKey("left"))
        XCTAssertTrue(view.automationKey("up"))
        view.updateNow()
        XCTAssertEqual(slot(view, "v"), .int(0))
        XCTAssertEqual(slot(view, "log"), .list([.string("up")]))
    }

    func testFocusedStepSliderKeepsRoutedGameArrows() throws {
        let view = try make("""
        state v = 0
        state log = []
        VStack { StepSlider(value: v, steps: ["A", "B", "C"]).fillWidth().onChange { v = newValue }.id("slider") }
        on key(name) { log.append(name) }
        """)
        view.focus(try XCTUnwrap(view.element(id: "slider")))
        let right = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                                   characters: "\u{f703}", charactersIgnoringModifiers: "\u{f703}", isARepeat: false, keyCode: 124))
        view.routeGameKey(right, down: true)
        view.updateNow()
        XCTAssertEqual(slot(view, "v"), .int(1))
        XCTAssertEqual(slot(view, "log"), .list([]))
    }

    func testTabActivatesOnlyTheChosenViewThatFitsAlternative() throws {
        let view = try make("""
        state activated = []
        VStack {
            ViewThatFits {
                Group {
                    Button("Wide") { activated.append("wide") }.frame(minWidth: 480)
                    Button("Narrow") { activated.append("narrow") }
                }
            }
            Button("Next") { activated.append("next") }
        }
        """, width: 400)

        for key in ["tab", "return", "tab", "return", "shift+tab", "space"] {
            XCTAssertTrue(view.automationKey(key), key)
        }
        view.updateNow()
        XCTAssertEqual(slot(view, "activated"), .list([.string("narrow"), .string("next"), .string("narrow")]))
    }

    func testResizingReleasesFocusOnlyWhenTheAlternativeChanges() throws {
        let document = try LoomCompiler.compile("""
        state log = []
        ViewThatFits {
            Group {
                HStack { Button("Wide") { log.append("wide") } }.frame(minWidth: 480)
                Button("Narrow") { log.append("narrow") }
            }
        }
        on key(name) { log.append(name) }
        """)
        for ink in [false, true] {
            let view = LoomView(document: document, frame: NSRect(x: 0, y: 0, width: 600, height: 600), trust: .app, usesContextInk: ink)
            view.updateNow()
            view.routesKeys = true
            XCTAssertTrue(view.automationKey("tab"))
            view.setFrameSize(CGSize(width: 520, height: 600))
            view.updateNow()
            XCTAssertTrue(view.automationKey("return"))

            view.setFrameSize(CGSize(width: 400, height: 600))
            view.updateNow()
            XCTAssertNil(view.focused)
            XCTAssertTrue(view.focusRing.isHidden)
            for key in ["return", "tab", "space"] {
                XCTAssertTrue(view.automationKey(key), key)
            }
            XCTAssertEqual(slot(view, "log"), .list([.string("wide"), .string("return"), .string("narrow")]))
        }
    }

    func testDismissingTheFocusedButtonReleasesFocus() throws {
        let view = try make("""
        state shown = true
        state log = []
        VStack {
            if shown {
                HStack { Button("Dismiss") { log.append("dismiss"); shown = false } }
            }
            Button("Next") { log.append("next") }
        }
        on key(name) { log.append(name) }
        """)
        view.routesKeys = true
        XCTAssertTrue(view.automationKey("tab"))
        XCTAssertTrue(view.automationKey("space"))
        view.updateNow()
        XCTAssertNil(view.focused)
        XCTAssertTrue(view.focusRing.isHidden)

        XCTAssertTrue(view.automationKey("return"))
        XCTAssertTrue(view.automationKey("tab"))
        XCTAssertTrue(view.automationKey("space"))
        view.updateNow()
        XCTAssertEqual(slot(view, "log"), .list([.string("dismiss"), .string("return"), .string("next")]))
    }
}

final class ShortcutKeyRoutingTests: XCTestCase {
    private var marks: [Bool] = []

    private func make(_ source: String) throws -> (NSWindow, LoomView) {
        let libraries = LoomLibraries([LoomLibrary(name: "probe", summary: "Test probe.", functions: [
            LoomFunction("mark", ["name"], parameterTypes: ["string"], kind: .action, access: .user, summary: "Records whether a direct input is being handled.")
        ])])
        weak var holder: LoomView?
        libraries.implementAction("probe.mark") { [weak self] _, _ in self?.marks.append(holder?.runtime.isHandlingDirectInput == true) }
        var context = LoomUIContext(theme: .light, localize: { $0 })
        context.libraries = libraries
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        addTeardownBlock { window.close() }
        let view = LoomView(document: try LoomCompiler.compile(source, libraries: libraries), context: context,
                            frame: NSRect(x: 0, y: 0, width: 400, height: 200), trust: .user)
        holder = view
        window.contentView = view
        view.updateNow()
        return (window, view)
    }

    private func slot(_ view: LoomView, _ name: String) -> Value { view.runtime.value(of: name) ?? .null }

    private let shortcuts = """
    import probe
    state log = []
    VStack { Button("A") { }.id("a") }
    on key(name, mods) { log.append(count(mods) > 0 ? name + "+" + mods[0] : name); probe.mark(name) }
    """

    func testShortcutKeysNeedTheirOwnSwitch() throws {
        let (_, view) = try make(shortcuts)
        view.routesKeys = true
        XCTAssertTrue(view.automationKey("ctrl+k"))
        XCTAssertTrue(view.automationKey("tab"))
        view.updateNow()
        XCTAssertEqual(slot(view, "log"), .list([]))
        XCTAssertEqual(marks, [])

        view.routesShortcutKeys = true
        view.focus(nil)
        for name in ["ctrl+k", "cmd+l", "ctrl+1", "tab", "shift+tab", "option+k", "k"] { XCTAssertTrue(view.automationKey(name), name) }
        view.updateNow()
        XCTAssertEqual(slot(view, "log"), .list(["k+ctrl", "l+cmd", "1+ctrl", "tab", "tab+shift"].map { .string($0) }))
        XCTAssertEqual(marks, [true, true, true, true, true], "a real key press is a direct input")
    }

    private let prompt = """
    import probe
    state cmd = ""
    state log = []
    state submitted = 0
    VStack { TextField("Command", text: $cmd).frame(width: 200, height: 22).id("prompt").onTap { submitted += 1; probe.mark("return") } }
    on fieldKey(name, id, send, mods) { log.append(name + ":" + id); probe.mark(name) }
    """

    private func field(_ view: LoomView, _ id: String) throws -> NSTextField {
        try XCTUnwrap(view.textField(for: try XCTUnwrap(view.element(id: id))))
    }

    func testFieldKeysReachTheDocumentOnlyWithTheSwitch() throws {
        let (_, view) = try make(prompt)
        let input = try field(view, "prompt")
        let editor = NSTextView()
        view.routesKeys = true
        XCTAssertFalse(view.control(input, textView: editor, doCommandBy: #selector(NSResponder.moveUp(_:))))
        XCTAssertFalse(view.control(input, textView: editor, doCommandBy: #selector(NSResponder.insertTab(_:))))
        view.updateNow()
        XCTAssertEqual(slot(view, "log"), .list([]))

        view.routesShortcutKeys = true
        for selector in [#selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)),
                         #selector(NSResponder.insertBacktab(_:)), #selector(NSResponder.cancelOperation(_:))] {
            XCTAssertTrue(view.control(input, textView: editor, doCommandBy: selector), "\(selector)")
        }
        XCTAssertFalse(view.control(input, textView: editor, doCommandBy: #selector(NSResponder.moveLeft(_:))), "editing keys stay with the field")
        XCTAssertTrue(view.control(input, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        view.updateNow()
        XCTAssertEqual(slot(view, "log"), .list(["up:prompt", "down:prompt", "tab:prompt", "tab:prompt", "escape:prompt"].map { .string($0) }))
        XCTAssertEqual(slot(view, "submitted").asInt, 1)
        XCTAssertEqual(marks, [false, false, false, false, false, false], "commands without a real key event are not direct input")
    }

    func testFieldKeyEditsShowInTheFocusedField() throws {
        let (window, view) = try make("""
        state line = "li"
        VStack { TextField("Command", text: $line).frame(width: 200, height: 22).id("prompt") }
        on fieldKey(name, id) { if name == "up" { line = "history" } else { line = line + " status" } }
        """)
        view.routesShortcutKeys = true
        let input = try field(view, "prompt")
        XCTAssertTrue(window.makeFirstResponder(input))
        let editor = try XCTUnwrap(input.currentEditor() as? NSTextView)
        editor.doCommand(by: #selector(NSResponder.moveUp(_:)))
        XCTAssertEqual(editor.string, "history")
        editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        XCTAssertEqual(editor.string, "history status")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 14, length: 0))
        editor.insertText("!", replacementRange: editor.selectedRange())
        XCTAssertEqual(slot(view, "line"), .string("history status!"))
    }

    func testLaterStateChangesShowInTheFocusedField() throws {
        let (window, view) = try make("""
        state line = "li"
        VStack { TextField("Command", text: $line).frame(width: 200, height: 22).id("prompt") }
        """)
        let input = try field(view, "prompt")
        XCTAssertTrue(window.makeFirstResponder(input))
        let editor = try XCTUnwrap(input.currentEditor() as? NSTextView)
        editor.insertText("st", replacementRange: NSRange(location: 2, length: 0))
        view.updateNow()
        view.runtime.set("line", .string(""))
        view.updateNow()
        XCTAssertEqual(editor.string, "")
        editor.insertText("!", replacementRange: editor.selectedRange())
        XCTAssertEqual(slot(view, "line"), .string("!"))
    }

    func testFormattedEditsKeepTheCaretAfterTheSameDigit() throws {
        let (window, view) = try make("""
        state phone = "917 123"
        state removed = 0
        func digits(value) = fromCodepoints(filter(codepoints(value), point => point >= 48 && point < 58))
        VStack {
            TextField("Phone", text: $phone).frame(width: 200, height: 22).id("prompt")
                .onChange { phone = substring(digits(newValue), 0, 3) + " " + substring(digits(newValue), 3) }
                .onRemove { removed += 1 }
        }
        """)
        let input = try field(view, "prompt")
        XCTAssertTrue(window.makeFirstResponder(input))
        let editor = try XCTUnwrap(input.currentEditor() as? NSTextView)
        editor.insertText("5", replacementRange: NSRange(location: 1, length: 0))
        XCTAssertEqual(editor.string, "951 7123")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 2, length: 0))
        view.updateNow()
        XCTAssertEqual(editor.string, "951 7123")
        editor.setSelectedRange(NSRange(location: 8, length: 0))
        editor.insertText("4", replacementRange: editor.selectedRange())
        XCTAssertEqual(editor.string, "951 71234")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 9, length: 0))
        XCTAssertEqual(slot(view, "removed"), .int(0))
        XCTAssertTrue(window.makeFirstResponder(nil))
        XCTAssertTrue(view.focusField(id: "prompt"))
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 9, length: 0), "focusing a field selects nothing")
        view.textFieldInset = 0
        view.runtime.set("phone", .string(""))
        view.updateNow()
        XCTAssertEqual(input.frame.width, 200)
        editor.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(slot(view, "removed"), .int(1))
    }

    func testShortcutNamesComeFromTheKeyEvent() throws {
        func event(_ characters: String, _ flags: NSEvent.ModifierFlags, code: UInt16 = 40) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                             characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        }
        let deleteToEnd = #selector(NSResponder.deleteToEndOfParagraph(_:))
        XCTAssertEqual(LoomView.fieldKeyName(deleteToEnd, event: event("k", .control)), "k")
        XCTAssertEqual(LoomView.fieldKeyName(NSSelectorFromString("noop:"), event: event("l", .command, code: 37)), "l")
        XCTAssertNil(LoomView.fieldKeyName(deleteToEnd, event: event("k", .option)))
        XCTAssertNil(LoomView.fieldKeyName(deleteToEnd, event: nil))
        XCTAssertNil(LoomView.fieldKeyName(NSSelectorFromString("noop:"), event: event("é", .control)))
        XCTAssertEqual(LoomView.fieldKeyName(#selector(NSResponder.complete(_:)), event: event("\u{1b}", [], code: 53)), "escape")
    }

    func testSecretFieldsNeverRouteKeys() throws {
        let (_, view) = try make("""
        import probe
        state log = []
        VStack { TextField("Password").secure(true).secretField("password").frame(width: 200, height: 22).id("password") }
        on fieldKey(name, id) { log.append(name) }
        """)
        view.routesKeys = true
        view.routesShortcutKeys = true
        let input = try field(view, "password")
        XCTAssertFalse(view.control(input, textView: NSTextView(), doCommandBy: #selector(NSResponder.moveUp(_:))))
        view.updateNow()
        XCTAssertEqual(slot(view, "log"), .list([]))
    }
}
