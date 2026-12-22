import AppKit
import LoomCompiler
import XCTest
@testable import LoomUI

final class MenuPointerRowsTests: XCTestCase {
    func testRefreshingMenuRowsCancelsPendingHoverAndShortcut() throws {
        let doc = try LoomCompiler.compile("state items = []\nstate selected = -1\nText(\"Row\")")
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 300, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let source = NSObject()
        let copy = LoomMenuEntry(title: "Copy", key: "⌘C", hovers: true)
        let other = LoomMenuEntry(title: "Archive", hovers: true)
        let menu = LoomMenuPresenter(entries: [other, copy], style: .init(backdrop: .veil, dark: false, fill: CGColor(gray: 1, alpha: 1))) { items in
            LoomView(document: doc, initialState: ["items": items], frame: NSRect(x: 0, y: 0, width: 180, height: 50))
        }
        menu.rootSource = source
        menu.onLevel = { [weak menu] _, _ in
            menu?.windows.first?.alphaValue = 0
            menu?.windows.first?.ignoresMouseEvents = true
        }
        var actions: [String] = []
        menu.onHover = { _, entry in actions.append(entry.title) }
        let picked = expectation(description: "Fresh shortcut")
        menu.onPick = { [weak menu] _ in
            actions.append(menu?.pickedRow?.entry.title ?? "")
            picked.fulfill()
        }
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        menu.show(event: click, from: try XCTUnwrap(window.contentView))
        defer { menu.close() }
        let level = try XCTUnwrap(menu.levels.first)
        menu.arm(level, 1)
        let timer = try XCTUnwrap(level.hoverTimer)
        menu.invokeKeyEquivalent("⌘C")
        XCTAssertEqual(level.selected, 1)
        menu.update(source: source, entries: [copy, other])
        timer.fire()
        XCTAssertTrue(actions.isEmpty)
        menu.arm(level, 0)
        try XCTUnwrap(level.hoverTimer).fire()
        menu.invokeKeyEquivalent("⌘C")
        wait(for: [picked], timeout: 1)
        XCTAssertEqual(actions, ["Copy", "Copy"])
    }

    func testSpaceStaysInTheOpenMenuAndContinuesTypeSelect() throws {
        let doc = try LoomCompiler.compile("state items = []\nstate selected = -1\nText(\"Row\")")
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 300, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let menu = LoomMenuPresenter(entries: [LoomMenuEntry(title: "New Window"), LoomMenuEntry(title: "New Folder")], style: .init(backdrop: .veil, dark: false, fill: CGColor(gray: 1, alpha: 1))) { items in
            LoomView(document: doc, initialState: ["items": items], frame: NSRect(x: 0, y: 0, width: 180, height: 50))
        }
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        menu.show(event: click, from: try XCTUnwrap(window.contentView))
        defer { menu.close() }
        func press(_ characters: String, _ code: UInt16) throws -> Bool {
            menu.handleKeyDown(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)))
        }
        XCTAssertTrue(try press(" ", 49))
        for (characters, code): (String, UInt16) in [("n", 45), ("e", 14), ("w", 13), (" ", 49), ("f", 3)] {
            XCTAssertTrue(try press(characters, code))
        }
        XCTAssertEqual(menu.levels.first?.selected, 1)
    }

    func testRefreshingMenuRowsDoesNotHandASubmenuToAnotherRow() throws {
        let doc = try LoomCompiler.compile("""
        state items = []
        state selected = -1
        VStack(spacing: 0) {
            Text("First").frame(width: 120, height: 30).id("menu.0")
            Text("Second").frame(width: 120, height: 30).id("menu.1")
        }
        """)
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 300, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let source = NSObject()
        var finish: (([LoomMenuEntry]) -> Void)?
        let move = LoomMenuEntry(title: "Move", submenu: [LoomMenuEntry(title: "Work")])
        let mute = LoomMenuEntry(title: "Mute", submenu: [LoomMenuEntry(title: "1 hour")])
        let folders = LoomMenuEntry(title: "Folders", loadSubmenu: { finish = $0 })
        let menu = LoomMenuPresenter(entries: [move, mute], style: .init(backdrop: .veil, dark: false, fill: CGColor(gray: 1, alpha: 1))) { items in
            LoomView(document: doc, initialState: ["items": items], frame: NSRect(x: 0, y: 0, width: 180, height: 60))
        }
        menu.rootSource = source
        menu.onLevel = { [weak menu] _, _ in
            menu?.windows.first?.alphaValue = 0
            menu?.windows.first?.ignoresMouseEvents = true
        }
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        menu.show(event: click, from: try XCTUnwrap(window.contentView))
        defer { menu.close() }
        let level = try XCTUnwrap(menu.levels.first)
        menu.presentSubmenu(from: level, row: 0)
        XCTAssertEqual(menu.levels.count, 2)
        menu.update(source: source, entries: [move, mute])
        XCTAssertEqual(menu.levels.count, 2)
        menu.update(source: source, entries: [mute, move])
        XCTAssertEqual(menu.levels.count, 1)

        menu.update(source: source, entries: [folders, mute])
        menu.presentSubmenu(from: level, row: 0)
        menu.update(source: source, entries: [LoomMenuEntry(title: "Copy"), folders])
        try XCTUnwrap(finish)([LoomMenuEntry(title: "Archive")])
        XCTAssertTrue(level.entries[0].submenu.isEmpty)
        XCTAssertEqual(menu.levels.count, 1)
    }

    func testPointerRowsKeepEntryOrderAndFirstDuplicate() throws {
        let document = try LoomCompiler.compile("""
        ZStack(alignment: .topLeading) {
            Rect().frame(width: 26, height: 24).background(.surface).offset(x: 55, y: 30).id("menu.2")
            Rect().frame(width: 56, height: 30).background(.surface).offset(x: 0, y: 30).id("menu.2")
            Rect().frame(width: 35, height: 24).background(.surface).offset(x: 8, y: 32).id("menu.3")
            Rect().frame(width: 31, height: 25).background(.surface).offset(x: 12, y: 35).id("menu.1")
            Rect().frame(width: 32, height: 21).background(.surface).id("menu.0")
            Rect().frame(width: 32, height: 8).background(.surface).offset(x: 55, y: 65).id("menu.4")
        }.fillWidth().fillHeight()
        """)
        let view = LoomView(document: document, frame: NSRect(x: 0, y: 0, width: 120, height: 100), trust: .app)
        view.updateNow()
        var inert = LoomMenuEntry(title: "Inert")
        inert.inert = true
        let entries = [LoomMenuEntry(title: "First"), LoomMenuEntry(title: "Disabled", enabled: false), LoomMenuEntry(title: "Duplicate"), inert, LoomMenuEntry(title: "", separator: true)]

        func reference(_ point: CGPoint, highlight: Bool) -> Int? {
            entries.indices.first { index in
                guard entries[index].selectable, let row = view.element(id: "menu.\(index)") else { return false }
                return view.rect(of: row).insetBy(dx: highlight ? 5 : 0, dy: highlight ? 1 : 0).contains(point)
            }
        }

        func hit(_ x: CGFloat, _ y: CGFloat) -> (Int?, Int?) {
            let rows = LoomMenuPresenter.pointerRows(in: view, entries: entries, at: CGPoint(x: x, y: y), includingHighlight: true)
            return (rows.hovered, rows.highlighted)
        }
        XCTAssertEqual(hit(15, 42).0, 1)
        XCTAssertEqual(hit(65, 42).0, 2)
        XCTAssertNil(hit(3, 42).0)
        XCTAssertNil(hit(64, 69).0)
        XCTAssertNil(hit(12, 25).0)
        XCTAssertEqual(hit(2, 8).0, 0)
        XCTAssertNil(hit(2, 8).1)

        for y in 0..<75 {
            for x in 0..<95 {
                let point = CGPoint(x: x, y: y)
                let both = LoomMenuPresenter.pointerRows(in: view, entries: entries, at: point, includingHighlight: true)
                let hover = LoomMenuPresenter.pointerRows(in: view, entries: entries, at: point, includingHighlight: false)
                XCTAssertEqual(both.hovered, reference(point, highlight: false))
                XCTAssertEqual(both.highlighted, reference(point, highlight: true))
                XCTAssertEqual(hover.hovered, both.hovered)
                XCTAssertNil(hover.highlighted)
            }
        }
    }
}
