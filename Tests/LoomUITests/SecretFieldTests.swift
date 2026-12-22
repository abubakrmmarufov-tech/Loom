import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@_spi(LoomTools) @testable import LoomUI

private final class SecretInput: LoomSecretInput {
    static var created = 0
    let field = NSTextField()
    var changed: ((Value) -> Void)?
    var onSubmit: ((String) -> Void)?
    var view: NSView { field }
    var responder: NSResponder? { field }

    init(_ changed: @escaping (Value) -> Void) {
        SecretInput.created += 1
        self.changed = changed
    }

    func update(_ element: Element, theme: LoomTheme, animated: Bool) {
        if element.style.secretField.isEmpty, field.stringValue != element.style.text { field.stringValue = element.style.text }
    }

    func frame(for rect: CGRect) -> CGRect { rect }

    func shake() {}

    var secretText: String { field.stringValue }

    func setSecretText(_ text: String) {
        field.stringValue = text
    }

    func submitSecretText() {
        onSubmit?(field.stringValue)
    }

    func type(_ text: String) {
        field.stringValue = text
        changed?(.string(text))
    }
}

final class SecretFieldTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        LoomCompilation.useInProcessCompiler()
    }

    private let codeSource = """
    state locked = false
    state edits = []
    state taps = 0
    state shown = ""
    VStack(spacing: 0) {
        CodeField(count: 4).secretField("code").frame(width: 204, height: 40).disabled(locked).id("code").accessibility("Code")
            .onChange { edits = edits + [newValue] }
            .onTap { taps = taps + 1 }
        Text(shown).id("shown")
    }.padding(20)
    """

    private let textSource = """
    state edits = []
    state taps = 0
    state locked = false
    state revealed = false
    VStack(spacing: 0) {
        TextField("Password").secure(!revealed).secretField("password").frame(width: 200, height: 20).disabled(locked).id("password")
            .onChange { edits = edits + [newValue] }
            .onTap { taps = taps + 1 }
    }.padding(20)
    """

    private var inputs: [SecretInput] = []

    private func make(_ source: String, native: Bool) throws -> (NSWindow, LoomView) {
        let doc = try LoomCompiler.compile(source)
        var context = LoomUIContext(theme: .light, localize: { $0 })
        if native {
            context.nativeControls = [.textField]
            context.makeNativeControl = { [weak self] element, changed in
                guard element.kind == .textField else { return nil }
                let input = SecretInput(changed)
                self?.inputs.append(input)
                return input
            }
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = LoomView(document: doc, context: context, frame: NSRect(x: 0, y: 0, width: 400, height: 100), trust: .app)
        window.contentView = view
        view.updateNow()
        return (window, view)
    }

    private func codeField(_ view: LoomView) throws -> CodeFieldLayer {
        let e = try XCTUnwrap(view.element(id: "code"))
        return try XCTUnwrap(e.renderObject as? CodeFieldLayer)
    }

    private func key(_ code: UInt16, _ field: CodeFieldLayer, _ characters: String = "") {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: field.view?.window?.windowNumber ?? 0, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        field.responder.keyDown(with: event)
    }

    private func digit(_ d: Int, _ field: CodeFieldLayer) {
        key([29, 18, 19, 20, 21, 23, 22, 26, 28, 25][d], field, "\(d)")
    }

    private func edits(_ view: LoomView) -> [[String: Value]] {
        guard case let .list(items)? = view.runtime.value(of: "edits") else { return [] }
        return items.compactMap { item in
            guard case let .record(r) = item else { return nil }
            return ["kind": r["kind"] ?? .null, "length": r["length"] ?? .null, "code": r["code"] ?? .null, "text": r["text"] ?? .null]
        }
    }

    private func everyStateValue(_ view: LoomView) -> String {
        view.runtime.document.state.map { "\($0.name)=\(String(describing: view.runtime.value(of: $0.name)))" }.joined(separator: "\n")
    }

    func testCodeTypedReachesTheHostWithoutEnteringState() throws {
        let (w, view) = try make(codeSource, native: false)
        let secret = LoomSecretField()
        var received: [String] = []
        secret.onSubmit = { received.append($0) }
        view.bindSecretField("code", secret)
        let f = try codeField(view)
        XCTAssertTrue(view.focusField(id: "code"))
        for d in [1, 2, 3] { digit(d, f) }
        XCTAssertEqual(received, [])
        XCTAssertEqual(secret.text, "123")
        digit(4, f)
        XCTAssertEqual(received, ["1234"])
        XCTAssertEqual(secret.text, "1234")
        XCTAssertEqual(view.runtime.value(of: "taps"), .int(1))
        XCTAssertEqual(edits(view).map { $0["kind"] }, [.string("type"), .string("type"), .string("type"), .string("type")])
        XCTAssertEqual(edits(view).map { $0["length"] }, [.int(1), .int(2), .int(3), .int(4)])
        XCTAssertTrue(edits(view).allSatisfy { $0["code"] == .null && $0["text"] == .null })
        for secretValue in ["1234", "123", "12"] { XCTAssertFalse(everyStateValue(view).contains(secretValue)) }
        w.close()
    }

    func testTheTypedCodeSurvivesStateUpdatesAndTheHostCanClearAndFillIt() throws {
        let (w, view) = try make(codeSource, native: false)
        let secret = LoomSecretField()
        var received: [String] = []
        secret.onSubmit = { received.append($0) }
        view.bindSecretField("code", secret)
        let f = try codeField(view)
        XCTAssertTrue(view.focusField(id: "code"))
        digit(7, f)
        digit(8, f)
        view.runtime.set("locked", .bool(true))
        view.updateNow()
        view.runtime.set("locked", .bool(false))
        view.updateNow()
        XCTAssertEqual(secret.text, "78")
        secret.clear()
        XCTAssertEqual(secret.text, "")
        XCTAssertEqual(f.code, "")
        XCTAssertEqual(edits(view).count, 2)
        secret.set("4321")
        XCTAssertEqual(f.code, "4321")
        XCTAssertEqual(received, [])
        secret.submit()
        XCTAssertEqual(received, ["4321"])
        XCTAssertEqual(view.runtime.value(of: "taps"), .int(1))
        w.close()
    }

    func testSubmitWithAShortCodeShakesInsteadOfSubmitting() throws {
        let (w, view) = try make(codeSource, native: false)
        let secret = LoomSecretField()
        var received: [String] = []
        secret.onSubmit = { received.append($0) }
        view.bindSecretField("code", secret)
        let f = try codeField(view)
        XCTAssertTrue(view.focusField(id: "code"))
        digit(1, f)
        secret.submit()
        XCTAssertEqual(received, [])
        XCTAssertEqual(f.focusedCell, 1)
        secret.set("1234")
        secret.submit()
        XCTAssertEqual(received, ["1234"])
        w.close()
    }

    func testAPastedCodeSubmitsOnceThroughTheHost() throws {
        let (w, view) = try make(codeSource, native: false)
        let secret = LoomSecretField()
        var received: [String] = []
        secret.onSubmit = { received.append($0) }
        view.bindSecretField("code", secret)
        let f = try codeField(view)
        f.insert([4, 3, 2, 1])
        XCTAssertEqual(received, ["4321"])
        XCTAssertEqual(edits(view).map { $0["kind"] }, [.string("paste")])
        XCTAssertEqual(edits(view).map { $0["length"] }, [.int(4)])
        XCTAssertFalse(everyStateValue(view).contains("4321"))
        w.close()
    }

    func testTheHostFocusesTheField() throws {
        let (w, view) = try make(codeSource, native: false)
        let secret = LoomSecretField()
        view.bindSecretField("code", secret)
        let f = try codeField(view)
        XCTAssertTrue(secret.focus())
        XCTAssertTrue(w.firstResponder === f.responder)
        w.close()
    }

    func testANativeTextInputIsUncontrolledAndKeepsItsTextAcrossUpdates() throws {
        let (w, view) = try make(textSource, native: true)
        let secret = LoomSecretField()
        var received: [String] = []
        secret.onSubmit = { received.append($0) }
        view.bindSecretField("password", secret)
        let element = try XCTUnwrap(view.element(id: "password"))
        let input = try XCTUnwrap(view.materializedInput(element) as? SecretInput)
        input.type("hunter2")
        XCTAssertEqual(secret.text, "hunter2")
        view.runtime.set("locked", .bool(true))
        view.updateNow()
        view.runtime.set("revealed", .bool(true))
        view.updateNow()
        XCTAssertEqual(secret.text, "hunter2")
        XCTAssertTrue(view.materializedInput(element) === input)
        XCTAssertEqual(edits(view).map { $0["length"] }, [.int(7)])
        XCTAssertEqual(edits(view).map { $0["kind"] }, [.string("type")])
        XCTAssertTrue(edits(view).allSatisfy { $0["text"] == .null })
        XCTAssertFalse(everyStateValue(view).contains("hunter2"))
        input.onSubmit?("hunter2")
        XCTAssertEqual(received, ["hunter2"])
        XCTAssertEqual(view.runtime.value(of: "taps"), .int(1))
        secret.clear()
        XCTAssertEqual(input.field.stringValue, "")
        secret.set("abc")
        secret.submit()
        XCTAssertEqual(received, ["hunter2", "abc"])
        w.close()
    }

    func testABindingAfterTheControlWasMadeStillAttaches() throws {
        let (w, view) = try make(textSource, native: true)
        let element = try XCTUnwrap(view.element(id: "password"))
        let input = try XCTUnwrap(view.materializedInput(element) as? SecretInput)
        input.type("late")
        let secret = LoomSecretField()
        view.bindSecretField("password", secret)
        XCTAssertEqual(secret.text, "late")
        w.close()
    }

    func testTheEngineFieldHandsTheTextToTheHostToo() throws {
        let (w, view) = try make(textSource, native: false)
        let secret = LoomSecretField()
        var received: [String] = []
        secret.onSubmit = { received.append($0) }
        view.bindSecretField("password", secret)
        let element = try XCTUnwrap(view.element(id: "password"))
        let field = try XCTUnwrap(view.textField(for: element))
        XCTAssertEqual(field.stringValue, "")
        field.stringValue = "pa55"
        view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        XCTAssertEqual(edits(view).map { $0["length"] }, [.int(4)])
        XCTAssertFalse(everyStateValue(view).contains("pa55"))
        view.runtime.set("revealed", .bool(true))
        view.updateNow()
        XCTAssertEqual(field.stringValue, "pa55")
        let textView = NSTextView()
        XCTAssertTrue(view.control(field, textView: textView, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(received, ["pa55"])
        XCTAssertEqual(view.runtime.value(of: "taps"), .int(1))
        XCTAssertEqual(secret.text, "pa55")
        secret.set("other")
        XCTAssertEqual(field.stringValue, "other")
        secret.clear()
        XCTAssertEqual(field.stringValue, "")
        secret.set("again")
        secret.submit()
        XCTAssertEqual(received, ["pa55", "again"])
        w.close()
    }

    func testAutomationTypingAppendsToTheSecretFieldAndReportsOnlyItsLength() throws {
        let (w, view) = try make(textSource, native: true)
        let secret = LoomSecretField()
        view.bindSecretField("password", secret)
        let element = try XCTUnwrap(view.element(id: "password"))
        XCTAssertTrue(view.automationType("abc", into: element))
        XCTAssertTrue(view.automationType("de", into: element))
        XCTAssertEqual(secret.text, "abcde")
        XCTAssertEqual(edits(view).map { $0["length"] }, [.int(3), .int(5)])
        XCTAssertTrue(edits(view).allSatisfy { $0["text"] == .null })
        XCTAssertFalse(everyStateValue(view).contains("abc"))
        w.close()
    }

    func testAutomationTypingFillsASecretCodeField() throws {
        let (w, view) = try make(codeSource, native: false)
        let secret = LoomSecretField()
        view.bindSecretField("code", secret)
        let element = try XCTUnwrap(view.element(id: "code"))
        XCTAssertTrue(view.automationType("12", into: element))
        XCTAssertEqual(secret.text, "12")
        XCTAssertEqual(edits(view).map { $0["length"] }, [.int(2)])
        w.close()
    }

    func testTheEngineFieldHidesSecureTextUntilItIsRevealed() throws {
        for startsRevealed in [false, true] {
            let (w, view) = try make("""
            state password = "hunter2"
            state revealed = \(startsRevealed)
            VStack { TextField("Password", text: $password).secure(!revealed).id("password").frame(width: 200, height: 20) }
            """, native: false)
            let element = try XCTUnwrap(view.element(id: "password"))
            XCTAssertEqual(try XCTUnwrap(view.textField(for: element)).cell is NSSecureTextFieldCell, !startsRevealed)
            XCTAssertTrue(w.makeFirstResponder(view.textField(for: element)))
            for revealed in [!startsRevealed, startsRevealed, !startsRevealed] {
                view.runtime.set("revealed", .bool(revealed))
                view.updateNow()
                let field = try XCTUnwrap(view.textField(for: element))
                XCTAssertEqual(field.cell is NSSecureTextFieldCell, !revealed)
                XCTAssertEqual(field.stringValue, "hunter2")
                XCTAssertNotNil(field.currentEditor())
                XCTAssertEqual(view.subviews.filter { $0 is NSTextField }, [field])
            }
            w.close()
        }
    }

    func testTheCompilerRejectsASecretFieldWithABindingOrOnAnotherView() throws {
        XCTAssertThrowsError(try LoomCompiler.compile("state t = \"\"\nTextField(\"x\", text: $t).secretField(\"a\")"))
        XCTAssertThrowsError(try LoomCompiler.compile("state c = \"\"\nCodeField(count: 4, code: $c).secretField(\"a\")"))
        XCTAssertThrowsError(try LoomCompiler.compile("Text(\"x\").secretField(\"a\")"))
        XCTAssertNoThrow(try LoomCompiler.compile("TextField(\"x\").secretField(\"a\")"))
        XCTAssertNoThrow(try LoomCompiler.compile("CodeField(count: 4).secretField(\"a\")"))
    }

    func testAFieldWithoutTheModifierKeepsItsBindingAndPayloads() throws {
        let doc = try LoomCompiler.compile("""
        state name = ""
        state edits = []
        state submitted = []
        VStack { TextField("Name", text: $name).id("name").frame(width: 200, height: 20).onChange { edits = edits + [newValue] }.onTap { submitted = submitted + [name] } }
        """)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = LoomView(document: doc, context: LoomUIContext(theme: .light, localize: { $0 }), frame: NSRect(x: 0, y: 0, width: 400, height: 100), trust: .app)
        window.contentView = view
        view.updateNow()
        let element = try XCTUnwrap(view.element(id: "name"))
        XCTAssertEqual(element.style.secretField, "")
        let field = try XCTUnwrap(view.textField(for: element))
        field.stringValue = "Ada"
        view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        XCTAssertEqual(view.runtime.value(of: "name"), .string("Ada"))
        XCTAssertTrue(view.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(view.runtime.value(of: "submitted"), .list([.string("Ada")]))
        window.close()
    }

    func testTheEngineFieldKeepsTypedAndPastedTextWithinItsLimit() throws {
        let (w, view) = try make("""
        state pin = ""
        VStack { TextField("PIN", text: $pin).limit(4).id("pin").frame(width: 200, height: 20) }
        """, native: false)
        let element = try XCTUnwrap(view.element(id: "pin"))
        let field = try XCTUnwrap(view.textField(for: element))
        XCTAssertTrue(w.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText("123456", replacementRange: editor.selectedRange())
        view.updateNow()
        XCTAssertEqual(field.stringValue, "1234")
        XCTAssertEqual(view.runtime.value(of: "pin"), .string("1234"))
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        editor.insertText("9", replacementRange: editor.selectedRange())
        view.updateNow()
        XCTAssertEqual(field.stringValue, "1234")
        XCTAssertEqual(view.runtime.value(of: "pin"), .string("1234"))
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 1, length: 0))
        w.close()
    }

    func testTheModifierIsAStyleProperty() throws {
        let (w, view) = try make(codeSource, native: false)
        XCTAssertEqual(try XCTUnwrap(view.element(id: "code")).style.secretField, "code")
        XCTAssertEqual(try XCTUnwrap(view.element(id: "shown")).style.secretField, "")
        w.close()
    }

    func testTheAgentTreeHidesSecretFields() throws {
        let (w, view) = try make(textSource, native: false)
        let item = view.agentTree(limit: 20).first { ($0["id"] as? String) == "password" }
        XCTAssertEqual(item?["secure"] as? Bool, true)
        w.close()
    }
}
