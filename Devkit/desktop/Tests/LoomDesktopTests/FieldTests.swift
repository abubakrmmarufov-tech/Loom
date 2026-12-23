@testable import LoomDesktop
import CLoomHost
import LoomCompiler
import LoomCore
import XCTest

final class FieldTests: XCTestCase {
    private final class Measurer: TextMeasurer {
        func measureText(_ element: Element, maxWidth: CGFloat) -> CGSize { CGSize(width: 40, height: 16) }
        func imageSize(_ element: Element) -> CGSize { .zero }
    }

    private func open(_ source: String) throws -> (LoomLayoutSession, Field) {
        let session = LoomLayoutSession(document: try LoomCompiler.compile(source), measurer: Measurer())
        var found: Element?
        session.layout(in: CGSize(width: 300, height: 100)).forEachDescendant { if Field.takes($0) { found = $0 } }
        return (session, Field(try XCTUnwrap(found), session: 1, since: 0))
    }

    private func type(_ text: String, into field: Field, _ session: LoomLayoutSession) {
        _ = field.editor.commitText(text, newCursorPosition: 1, session: 1)
        if let saved = field.unsaved(), let element = field.element { session.runtime.writeBinding(element, .string(saved)) }
        _ = session.layout(in: CGSize(width: 300, height: 100))
        _ = field.sync()
    }

    func testUnboundFieldKeepsTypedText() throws {
        let (session, field) = try open("""
        VStack { TextField("Name") }
        """)
        type("ab", into: field, session)
        XCTAssertEqual(field.edit.text, "ab")
    }

    private func nameScreen() throws -> Screen {
        let document = try LoomCompiler.compile(#"VStack { TextField("Name").id("name") }"#)
        let size = CGSize(width: 300, height: 100)
        let screen = try Screen(document: document, title: "", size: size, state: [:])
        screen.frame(size, scale: 1, time: 0)
        return screen
    }

    func testExternalReplacementBringsTheCaretBackIntoView() throws {
        let image = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: image) }
        let captured = loom_host_capture(image.path, 96, 96, 1, { _, _, _, _ in },
                                         { _, _, _, _, _, _ in }, { _, _, _, _, _ in }, { _, _, _ in }, { _ in false })
        guard captured else { return XCTFail("Could not initialize the desktop text system") }
        let document = try LoomCompiler.compile(#"""
        state text = ""
        VStack { TextField("Message", text: $text).id("message").frame(width: 120, height: 32) }
        """#)
        let size = CGSize(width: 200, height: 100)
        let screen = try Screen(document: document, title: "", size: size, state: [:])
        screen.frame(size, scale: 1, time: 0)
        var synced: Field?
        screen.onFieldSync = { field, _ in synced = field }
        XCTAssertTrue(screen.focus(on: "message"))
        screen.type(String(repeating: "a long message ", count: 12))
        let field = try XCTUnwrap(synced)
        XCTAssertGreaterThan(field.shift, 0)
        screen.change(0) { $0.set("text", .string("")) }
        screen.frame(size, scale: 1, time: 1)
        XCTAssertEqual(field.edit.text, "")
        XCTAssertEqual(field.shift, 0)
    }

    func testBackspaceRunsOnRemoveOnlyInAnEmptyField() throws {
        let document = try LoomCompiler.compile(#"VStack { TextField("Name").id("name").onRemove { emit("removed") } }"#)
        let size = CGSize(width: 300, height: 100)
        let screen = try Screen(document: document, title: "", size: size, state: [:])
        var events: [String] = []
        screen.emitted = { name, _ in
            events.append(name)
            return true
        }
        screen.frame(size, scale: 1, time: 0)
        XCTAssertTrue(screen.focus(on: "name"))
        screen.type("a")
        for name in ["left", "right", "backspace"] { screen.key(name, modifiers: 0) }
        XCTAssertEqual(screen.text("name"), "")
        XCTAssertEqual(events, [])
        for name in ["left", "delete", "backspace"] { screen.key(name, modifiers: 0) }
        XCTAssertEqual(events, ["removed"])
    }

    func testHostReplacementUsesTheNewUTF16Caret() throws {
        let screen = try nameScreen()
        XCTAssertTrue(screen.focus(on: "name"))
        screen.setText("name", "\u{e9}X", caret: 1)
        screen.setText("name", "e\u{301}X", caret: 2)
        screen.type("!")
        XCTAssertEqual(Array(screen.text("name").utf16), Array("e\u{301}!X".utf16))
    }

    func testEquivalentReplacementReachesTheHostOnce() throws {
        let screen = try nameScreen()
        screen.setText("name", "e\u{301}")
        var changes: [[UInt16]] = []
        screen.typed = { _, text, _ in changes.append(Array(text.utf16)) }
        for _ in 0..<2 {
            XCTAssertTrue(screen.focus(on: "name", selectAll: true))
            screen.type("\u{e9}")
        }
        XCTAssertEqual(Array(screen.text("name").utf16), [0xe9])
        XCTAssertEqual(changes, [[0xe9]])
    }

    func testFieldEmptiedByItsDocumentShowsItsStart() throws {
        let document = try LoomCompiler.compile("""
        state text = ""
        on clear() { text = "" }
        VStack { TextField("Message", text: $text).frame(width: 120, height: 32).id("name") }
        """)
        let size = CGSize(width: 300, height: 100)
        let screen = try Screen(document: document, title: "", size: size, state: [:])
        var focused: Field?
        screen.onFieldSync = { field, _ in focused = field }
        screen.frame(size, scale: 1, time: 0)
        XCTAssertTrue(screen.focus(on: "name"))
        screen.type(String(repeating: "long message ", count: 12))
        screen.frame(size, scale: 1, time: 0.1)
        let field = try XCTUnwrap(focused)
        XCTAssertGreaterThan(field.shift, 0)
        XCTAssertTrue(screen.send("clear"))
        screen.frame(size, scale: 1, time: 0.2)
        XCTAssertEqual(field.edit.text, "")
        XCTAssertEqual(field.shift, 0)
    }

    func testHostReplacementInvalidatesTheColumnAtTheSameOffset() throws {
        let screen = try nameScreen()
        var focused: Field?
        screen.onFieldSync = { field, _ in focused = field }
        XCTAssertTrue(screen.focus(on: "name"))
        let field = try XCTUnwrap(focused)
        screen.setText("name", "\u{e9}ab", caret: 3)
        field.place(FieldSpot(offset: 3, line: 0, column: 24))
        XCTAssertNotNil(field.spot)
        screen.setText("name", "e\u{301}ab", caret: 3)
        XCTAssertEqual(field.edit.caret, 3)
        XCTAssertNil(field.spot)
    }

    func testTheKeyboardActionHandsASecretFieldToTheHost() throws {
        let document = try LoomCompiler.compile(#"VStack { TextField("Password").secretField("password") }"#)
        let size = CGSize(width: 300, height: 100)
        let screen = try Screen(document: document, title: "", size: size, state: [:])
        screen.frame(size, scale: 1, time: 0)
        var focused: Field?
        var submitted: [String] = []
        screen.onFieldSync = { field, _ in focused = field }
        screen.submitted = { submitted.append("\($0) \($1)") }
        XCTAssertTrue(screen.focus(on: "password"))
        screen.type("hunter")
        let session = try XCTUnwrap(focused).session
        XCTAssertTrue(screen.imePerformAction(4, session: UInt64(session)))
        XCTAssertEqual(submitted, ["password hunter"])
    }

    func testFieldRejectsTextItsAllowPatternDoesNotMatch() throws {
        let (session, field) = try open("""
        state amount = ""
        VStack { TextField("Amount", text: $amount).allow("[0-9.,]") }
        """)
        type("12", into: field, session)
        field.edit.select(0..<2)
        type("abc", into: field, session)
        field.edit.replace(with: "abc")
        field.edit.mark(with: "abc")
        field.edit.unmark()
        XCTAssertEqual(field.edit.text, "12")
        XCTAssertEqual(field.edit.selection, 0..<2)
    }

    func testAnUnfinishedDraftReachesTheBindingOnlyWithoutAnAllowPattern() throws {
        let cases = [("", ["12x", "12xy"]), (".allow(\"[0-9]\")", []), (".allow(\"[a-z]\")", ["12xy"])]
        for (modifier, expected) in cases {
            let size = CGSize(width: 300, height: 100)
            let screen = try Screen(document: LoomCompiler.compile("""
            state amount = "12"
            VStack { TextField("Amount", text: $amount).id("amount")\(modifier).onChange { emit("changed", amount) } }
            """), title: "", size: size, state: [:])
            var session: UInt64?, changes: [String] = []
            screen.onFieldSync = { field, _ in session = field?.editor.sessionID }
            screen.emitted = { _, args in changes.append(args.map(\.text).joined()); return true }
            screen.frame(size, scale: 1, time: 0)
            XCTAssertTrue(screen.focus(on: "amount"))
            let id = UInt32(try XCTUnwrap(session))
            for draft in ["x", "xy"] { screen.edit(1, session: id, range: nil, text: draft, selected: nil) }
            XCTAssertEqual(changes, modifier.isEmpty ? ["12x", "12xy"] : [], modifier)
            screen.edit(2, session: id, range: nil, text: "", selected: nil)
            XCTAssertEqual(changes, expected, modifier)
        }
    }

    func testBoundFieldShowsAValueRestoredByItsAction() throws {
        let (session, field) = try open("""
        state code = ""
        VStack { TextField("Code", text: $code).onChange { if code == "1234" { code = "123" } } }
        """)
        type("123", into: field, session)
        type("4", into: field, session)
        XCTAssertEqual(field.edit.text, "123")
    }

    func testACompositionOutlivesFramesInAFieldThatFormatsItsText() throws {
        let document = try LoomCompiler.compile("""
        state name = ""
        VStack { TextField("Name", text: $name).id("name").onChange { name = replace(newValue, " ", "") } }
        """)
        let size = CGSize(width: 300, height: 100)
        let screen = try Screen(document: document, title: "", size: size, state: [:])
        var focused: Field?
        screen.onFieldSync = { field, _ in focused = field }
        screen.frame(size, scale: 1, time: 0)
        XCTAssertTrue(screen.focus(on: "name"))
        let field = try XCTUnwrap(focused)
        for (frame, draft) in ["ni", "ni h", "ni hao"].enumerated() {
            screen.edit(1, session: field.session, range: nil, text: draft, selected: nil)
            screen.frame(size, scale: 1, time: Double(frame))
            XCTAssertEqual(field.edit.text, draft)
            XCTAssertEqual(field.edit.marked, 0..<draft.count)
        }
        screen.edit(0, session: field.session, range: nil, text: "你 好", selected: nil)
        XCTAssertEqual(field.edit.text, "你好")
        XCTAssertNil(field.edit.marked)
    }

    func testFocusSkipsFieldsInsideHiddenContainers() throws {
        let document = try LoomCompiler.compile("""
        state hidden = true
        VStack {
            TextField("First").id("first")
            VStack { TextField("Middle").id("middle") }.hidden(hidden)
            TextField("Last").id("last")
        }
        """)
        let size = CGSize(width: 300, height: 200)
        let screen = try Screen(document: document, title: "", size: size, state: [:])
        screen.frame(size, scale: 1, time: 0)
        XCTAssertFalse(screen.focus(on: "middle"))
        XCTAssertTrue(screen.focus(on: "first"))
        screen.key("tab", modifiers: 0)
        XCTAssertEqual(screen.accessNodes().first(where: \.focused)?.label, "Last")
        XCTAssertTrue(screen.focus(on: "last"))
        screen.key("tab", modifiers: 1)
        XCTAssertEqual(screen.accessNodes().first(where: \.focused)?.label, "First")

        screen.change(0) { $0.set("hidden", .bool(false)) }
        screen.frame(size, scale: 1, time: 1)
        XCTAssertTrue(screen.focus(on: "middle"))
        screen.change(0) { $0.set("hidden", .bool(true)) }
        screen.frame(size, scale: 1, time: 2)
        XCTAssertFalse(screen.editing)
    }

    func testTabSkipsOptedOutFieldsWithoutBlockingExplicitFocus() throws {
        let document = try LoomCompiler.compile("""
        state include = false
        VStack {
            TextField("First").id("first")
            TextField("Middle").id("middle").focusable(false)
            VStack { TextField("Last").id("last") }.focusable(include)
        }
        """)
        let size = CGSize(width: 300, height: 200)
        let screen = try Screen(document: document, title: "", size: size, state: [:])
        screen.frame(size, scale: 1, time: 0)
        XCTAssertFalse(screen.hasMultipleFields)
        XCTAssertTrue(screen.focus(on: "last"))
        screen.key("tab", modifiers: 1)
        XCTAssertEqual(screen.accessNodes().first(where: \.focused)?.label, "First")
        screen.key("tab", modifiers: 0)
        XCTAssertEqual(screen.accessNodes().first(where: \.focused)?.label, "First")

        screen.change(0) { $0.set("include", .bool(true)) }
        screen.frame(size, scale: 1, time: 1)
        XCTAssertTrue(screen.hasMultipleFields)
        screen.key("tab", modifiers: 0)
        XCTAssertEqual(screen.accessNodes().first(where: \.focused)?.label, "Last")
        screen.key("tab", modifiers: 1)
        XCTAssertEqual(screen.accessNodes().first(where: \.focused)?.label, "First")
        XCTAssertTrue(screen.focus(on: "middle"))
        screen.frame(size, scale: 1, time: 2)
        XCTAssertEqual(screen.accessNodes().first(where: \.focused)?.label, "Middle")
    }

    func testFocusOnlyVisitsTheSelectedPagerPage() throws {
        let document = try LoomCompiler.compile("""
        state page = 0
        on check() { emit("current", focusedField) }
        Pager(selection: $page) {
            VStack { TextField("First").id("first") }
            VStack { TextField("Second").id("second") }
        }
        """)
        let size = CGSize(width: 300, height: 200)
        let screen = try Screen(document: document, title: "", size: size, state: [:])
        var current: String?
        screen.emitted = { _, args in
            current = args.first?.text
            return true
        }
        screen.frame(size, scale: 1, time: 0)
        XCTAssertFalse(screen.hasMultipleFields)
        XCTAssertFalse(screen.focus(on: "second"))
        XCTAssertTrue(screen.focus(on: "first"))
        screen.key("tab", modifiers: 0)
        screen.send("check")
        XCTAssertEqual(current, "first")
        screen.key("tab", modifiers: 1)
        screen.send("check")
        XCTAssertEqual(current, "first")

        screen.change(0) { $0.set("page", .int(1)) }
        screen.frame(size, scale: 1, time: 1)
        XCTAssertFalse(screen.editing)
        screen.send("check")
        XCTAssertEqual(current, "")
        XCTAssertFalse(screen.focus(on: "first"))
        XCTAssertTrue(screen.focus(on: "second"))
        screen.key("tab", modifiers: 1)
        screen.send("check")
        XCTAssertEqual(current, "second")
    }

    func testFocusLeavesAnInactiveAlternative() throws {
        let document = try LoomCompiler.compile("""
        ViewThatFits {
            VStack { TextField("Wide").id("wide") }.frame(minWidth: 500)
            TextField("Narrow").id("narrow")
        }
        """)
        let size = CGSize(width: 300, height: 100)
        let screen = try Screen(document: document, title: "", size: size, state: [:])
        screen.frame(size, scale: 1, time: 0)
        XCTAssertFalse(screen.focus(on: "wide"))
        XCTAssertTrue(screen.focus(on: "narrow"))
        screen.frame(CGSize(width: 600, height: 100), scale: 1, time: 1)
        XCTAssertFalse(screen.editing)
        XCTAssertTrue(screen.focus(on: "wide"))
    }

    func testAPressOnTheTitleBarKeepsTheFieldFocused() throws {
        let document = try LoomCompiler.compile("""
        VStack { TextField("Name").id("name") }
        """)
        let size = CGSize(width: 200, height: 100), titleBar = CGPoint(x: 100, y: -10)
        let screen = try Screen(document: document, title: "", size: size, state: [:])
        screen.frame(size, scale: 1, time: 0)
        XCTAssertTrue(screen.focus(on: "name"))
        screen.down(titleBar, button: 0, clicks: 1, modifiers: 0)
        screen.up(titleBar, button: 0, clicks: 1, modifiers: 0)
        XCTAssertTrue(screen.editing)
        screen.down(CGPoint(x: 100, y: 90), button: 0, clicks: 1, modifiers: 0)
        XCTAssertFalse(screen.editing)
    }

    func testAPressAroundAnEmbeddedScreenEndsItsEditing() throws {
        let size = CGSize(width: 200, height: 100)
        let window = try Screen(document: LoomCompiler.compile("Media(\"screen:child\").padding(20).frame(width: 200, height: 100)"), title: "", size: size, state: [:])
        let child = try Screen(document: LoomCompiler.compile("VStack { TextField(\"Name\").id(\"name\") }"), title: "", size: size, state: [:])
        window.embedded = { $0 == "screen:child" ? child : nil }
        window.frame(size, scale: 1, time: 0)
        XCTAssertTrue(child.focus(on: "name"))
        window.down(CGPoint(x: 5, y: 5), button: 0, clicks: 1, modifiers: 0)
        XCTAssertFalse(child.editing)
    }

    func testFocusedFieldTracksTheNearestIdAndClearsOnBlur() throws {
        let document = try LoomCompiler.compile("""
        state query = ""
        state locked = false
        state shown = true
        on check() { emit("current", focusedField) }
        VStack {
            SearchField("Search", text: $query).id("search").disabled(locked)
                .onFocus { emit("focus", focused, focusedField) }
            if shown { VStack { TextField("Name") }.id("group") }
            TextField("Password").secretField("password")
            Text("[" + focusedField + "]")
        }
        """)
        let size = CGSize(width: 300, height: 200)
        let screen = try Screen(document: document, title: "", size: size, state: [:])
        var events: [[String]] = []
        screen.emitted = { _, args in
            events.append(args.map(\.text))
            return true
        }
        screen.frame(size, scale: 1, time: 0)
        XCTAssertTrue(screen.focus(on: "search"))
        XCTAssertTrue(screen.focus(on: "search"))
        screen.frame(size, scale: 1, time: 0.1)
        XCTAssertEqual(screen.accessNodes().last?.label, "[search]")
        screen.key("tab", modifiers: 0)
        screen.send("check")
        screen.key("tab", modifiers: 0)
        XCTAssertTrue(screen.editing)
        screen.send("check")
        screen.key("tab", modifiers: 1)
        screen.send("check")
        screen.key("escape", modifiers: 0)
        screen.send("check")
        XCTAssertEqual(events, [["true", "search"], ["false", ""], ["group"], [""], ["group"], [""]])
        events.removeAll()
        XCTAssertTrue(screen.focus(on: "search"))
        screen.change(0) { $0.set("locked", .bool(true)) }
        screen.frame(size, scale: 1, time: 1)
        screen.key("tab", modifiers: 0)
        screen.send("check")
        screen.change(0) { $0.set("shown", .bool(false)) }
        screen.frame(size, scale: 1, time: 2)
        screen.frame(size, scale: 1, time: 3)
        XCTAssertEqual(screen.accessNodes().last?.label, "[]")
        screen.send("check")
        XCTAssertEqual(events, [["true", "search"], ["false", ""], ["group"], [""]])
    }

    private func startTextSystem() throws {
        let image = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: image) }
        let captured = loom_host_capture(image.path, 96, 96, 1, { _, _, _, _ in },
                                         { _, _, _, _, _, _ in }, { _, _, _, _, _ in }, { _, _, _ in }, { _ in false })
        guard captured else { throw Failure("Could not initialize the desktop text system") }
    }

    private func noteScreen(_ note: String) throws -> (Screen, Field) {
        try startTextSystem()
        let document = try LoomCompiler.compile("""
        state note = "\(note)"
        VStack { TextField("Note", text: $note).id("note").fillWidth() }
        """)
        let size = CGSize(width: 300, height: 400)
        let screen = try Screen(document: document, title: "", size: size, state: [:])
        var focused: Field?
        screen.onFieldSync = { field, _ in focused = field }
        screen.frame(size, scale: 1, time: 0)
        XCTAssertTrue(screen.focus(on: "note"))
        return (screen, try XCTUnwrap(focused))
    }

    private func point(_ screen: Screen, _ field: Field, on letter: Int, _ part: CGFloat = 0.5) throws -> CGPoint {
        let left = try XCTUnwrap(screen.caret(field.session, letter..<letter)), right = try XCTUnwrap(screen.caret(field.session, letter + 1..<letter + 1))
        return CGPoint(x: left.minX + (right.minX - left.minX) * part, y: left.midY)
    }

    func testDraggingAfterADoubleClickSelectsWholeWords() throws {
        let (screen, field) = try noteScreen("one two three four")
        let start = try point(screen, field, on: 5)
        for (letter, selected, caret) in [(5, "two", 7), (9, "two three", 13), (6, "two", 7), (1, "one two", 0), (17, "two three four", 18)] {
            let end = try point(screen, field, on: letter)
            screen.down(start, button: 0, clicks: 1, modifiers: 0)
            screen.up(start, button: 0, clicks: 1, modifiers: 0)
            screen.down(start, button: 0, clicks: 2, modifiers: 0)
            screen.move(CGPoint(x: 299, y: end.y), held: true)
            screen.move(end, held: true)
            XCTAssertEqual(field.edit.selected, selected)
            XCTAssertEqual(field.edit.caret, caret)
            screen.up(end, button: 0, clicks: 2, modifiers: 0)
            screen.move(start, held: false)
            XCTAssertEqual(field.edit.selected, selected)
        }
    }

    func testARightClickOnEitherHalfOfASelectedLetterKeepsTheSelection() throws {
        let (screen, field) = try noteScreen("one two")
        for (letter, part, kept) in [(0, 0.25, true), (2, 0.25, true), (2, 0.75, true), (3, 0.25, false), (6, 0.75, false)] {
            field.edit.select(0..<3)
            screen.down(try point(screen, field, on: letter, part), button: 1, clicks: 1, modifiers: 0)
            XCTAssertEqual(field.edit.selected, kept ? "one" : "")
            XCTAssertEqual(screen.openMenu?.enabled.contains(.copy), kept)
            screen.key("escape", modifiers: 0)
        }
    }

    func testWrappedFieldEdgesUseOriginalTextOffsets() throws {
        try startTextSystem()
        let typesetter = try Typesetter(palette: Palette(file: nil, name: "Day"), images: Images(icons: nil, media: nil))
        for secure in [false, true] {
            let (session, field) = try open("""
            VStack { TextField("Message").secure(\(secure)).lineLimit(5).frame(width: 96) }
            """)
            let element = try XCTUnwrap(field.element)
            let text = String(repeating: secure ? "👩‍👧a" : "éé", count: 48)
            type(text, into: field, session)
            let layout = FieldLayout(element, typesetter, field: field, texts: FieldTexts())
            let block = layout.block
            guard block.lines > 1 else { return XCTFail("Expected wrapped text") }
            let stride = (secure ? "•" : "é").utf8.count
            let firstEnd = text.prefix(block.end(0) / stride).utf16.count
            let lastStart = text.prefix(block.start(block.lines - 1) / stride).utf16.count
            XCTAssertEqual(layout.edge(0, end: true).offset, firstEnd)
            XCTAssertEqual(layout.edge(text.utf16.count, end: false).offset, lastStart)
        }
    }
}
