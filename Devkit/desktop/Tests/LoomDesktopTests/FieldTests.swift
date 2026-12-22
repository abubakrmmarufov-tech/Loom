@testable import LoomDesktop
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

    func testBoundFieldShowsAValueRestoredByItsAction() throws {
        let (session, field) = try open("""
        state code = ""
        VStack { TextField("Code", text: $code).onChange { if code == "1234" { code = "123" } } }
        """)
        type("123", into: field, session)
        type("4", into: field, session)
        XCTAssertEqual(field.edit.text, "123")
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
}
