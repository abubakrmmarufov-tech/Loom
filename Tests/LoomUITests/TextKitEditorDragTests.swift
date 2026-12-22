import AppKit
import LoomCore
@testable import LoomUI
import XCTest

final class TextKitEditorDragTests: XCTestCase {
    private func makeEditor(height: CGFloat = 120) -> (editor: LoomTextKitEditor, view: LoomView, window: NSWindow) {
        let window = NSWindow(contentRect: NSRect(x: 120, y: 140, width: 300, height: 120), styleMask: [.borderless], backing: .buffered, defer: true)
        let view = LoomView(document: Document(nodes: [Node(kind: .spacer)]), trust: .app, usesContextInk: true)
        view.frame = NSRect(x: 0, y: 0, width: 300, height: height)
        let editor = LoomTextKitEditor(attributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.black])
        editor.caretBlinkInterval = 0
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.attach(to: view)
        return (editor, view, window)
    }

    private func pasteboard(_ text: String) -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("loom.textkit.drag.\(UUID().uuidString)"))
        board.clearContents()
        board.writeObjects([NSAttributedString(string: text)])
        return board
    }

    private func point(_ editor: LoomTextKitEditor, _ index: Int) -> NSPoint {
        let caret = editor.caretRect(at: index)
        return NSPoint(x: caret.minX + 0.5, y: caret.midY)
    }

    func testDropFromAnotherSourceInsertsAndSelectsTheText() {
        let (editor, view, window) = makeEditor()
        window.contentView?.addSubview(view)
        XCTAssertEqual(Set(editor.draggedTypes), [.rtf, .string])
        editor.setAttributedText(NSAttributedString(string: "hello world", attributes: [.font: NSFont.systemFont(ofSize: 15)]))
        let board = pasteboard("big ")
        defer { board.releaseGlobally() }
        XCTAssertEqual(editor.dropOperation(pasteboard: board, at: point(editor, 6), fromSelf: false, allowed: [.copy, .generic]), .copy)
        XCTAssertEqual(editor.dropCaretIndex, 6)
        XCTAssertEqual(editor.performDrop(pasteboard: board, at: point(editor, 6), fromSelf: false, allowed: [.copy]), true)
        XCTAssertNil(editor.dropCaretIndex)
        XCTAssertEqual(editor.string, "hello big world")
        XCTAssertEqual(editor.selection, NSRange(location: 6, length: 4))
        XCTAssertTrue(window.firstResponder === view)
        view.undo(nil)
        XCTAssertEqual(editor.string, "hello world")
        let empty = NSPasteboard(name: NSPasteboard.Name("loom.textkit.drag.empty.\(UUID().uuidString)"))
        defer { empty.releaseGlobally() }
        empty.clearContents()
        XCTAssertNil(editor.dropOperation(pasteboard: empty, at: point(editor, 1), fromSelf: false, allowed: .copy))
    }

    func testDraggingTheSelectionWithinTheEditorMovesItAsOneUndoStep() {
        let (editor, view, window) = makeEditor()
        window.contentView?.addSubview(view)
        editor.setAttributedText(NSAttributedString(string: "one two three", attributes: [.font: NSFont.systemFont(ofSize: 15)]))
        editor.select(NSRange(location: 0, length: 4))
        editor.draggedRange = editor.selection
        let board = pasteboard("one ")
        defer { board.releaseGlobally() }
        XCTAssertEqual(editor.dropOperation(pasteboard: board, at: point(editor, 2), fromSelf: true, allowed: [.copy, .move]), [])
        XCTAssertEqual(editor.performDrop(pasteboard: board, at: point(editor, 8), fromSelf: true, allowed: [.copy, .move]), true)
        XCTAssertEqual(editor.string, "two one three")
        XCTAssertEqual(editor.selection, NSRange(location: 4, length: 4))
        view.undo(nil)
        XCTAssertEqual(editor.string, "one two three")
    }

    func testAMoveTheHostRefusesKeepsTheDraggedText() {
        let (editor, view, window) = makeEditor()
        window.contentView?.addSubview(view)
        editor.setAttributedText(NSAttributedString(string: "one two three", attributes: [.font: NSFont.systemFont(ofSize: 15)]))
        editor.select(NSRange(location: 0, length: 4))
        editor.draggedRange = editor.selection
        editor.shouldChangeText = { _, text in text.length == 0 }
        let board = pasteboard("one ")
        defer { board.releaseGlobally() }
        XCTAssertEqual(editor.performDrop(pasteboard: board, at: point(editor, 8), fromSelf: true, allowed: [.copy, .move]), false)
        XCTAssertEqual(editor.string, "one two three")
        XCTAssertEqual(editor.selection, NSRange(location: 0, length: 4))
    }

    func testMovingTheDragElsewhereRemovesTheSourceText() {
        let (editor, _, _) = makeEditor()
        editor.setAttributedText(NSAttributedString(string: "one two three"))
        editor.draggedRange = NSRange(location: 4, length: 4)
        editor.finishTextDrag(operation: .copy)
        XCTAssertEqual(editor.string, "one two three")
        XCTAssertNil(editor.draggedRange)
        editor.draggedRange = NSRange(location: 4, length: 4)
        editor.finishTextDrag(operation: .move)
        XCTAssertEqual(editor.string, "one three")
        editor.draggedRange = NSRange(location: 0, length: 4)
        editor.finishTextDrag(operation: .delete)
        XCTAssertEqual(editor.string, "three")
    }

    func testScrolledSelectionIncludesTheTrailingLineUntilItShrinks() throws {
        let (editor, view, window) = makeEditor(height: 60)
        window.contentView?.addSubview(view)
        editor.textInset = CGSize(width: 8, height: 6)
        editor.scrollsWithinBounds = true
        editor.setAttributedText(NSAttributedString(string: "a\nb\nc\nd\n", attributes: editor.defaultAttributes))
        editor.scroll(to: editor.maximumScrollOffset)
        XCTAssertGreaterThan(editor.scrollOffset, 0)
        editor.select(NSRange(location: 4, length: 4))
        let end = point(editor, 8)
        XCTAssertTrue(editor.pointInSelection(point(editor, 4)))
        XCTAssertTrue(editor.pointInSelection(end))
        XCTAssertTrue(editor.paintedArea.contains(end))

        editor.select(NSRange(location: 4, length: 1))
        XCTAssertFalse(editor.pointInSelection(end))
        XCTAssertFalse(editor.paintedArea.contains(end))
        XCTAssertTrue(try XCTUnwrap(editor.invalidatedArea).contains(end))
    }

    func testClickInsideTheSelectionWaitsForADragAndCollapsesOnRelease() throws {
        let (editor, view, window) = makeEditor()
        window.contentView?.addSubview(view)
        editor.setAttributedText(NSAttributedString(string: "one two three", attributes: [.font: NSFont.systemFont(ofSize: 15)]))
        editor.select(NSRange(location: 4, length: 3))
        func event(_ type: NSEvent.EventType, _ index: Int) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: view.convert(point(editor, index), to: nil), modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try event(.leftMouseDown, 5))
        XCTAssertEqual(editor.selection, NSRange(location: 4, length: 3))
        view.mouseUp(with: try event(.leftMouseUp, 5))
        XCTAssertEqual(editor.selection, NSRange(location: 5, length: 0))
    }

    func testDragSelectingBelowTheVisibleAreaAutoscrolls() throws {
        let (editor, view, window) = makeEditor(height: 1000)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 120))
        scroll.documentView = view
        window.contentView?.addSubview(scroll)
        editor.setAttributedText(NSAttributedString(string: (0..<60).map { "line \($0)" }.joined(separator: "\n"), attributes: [.font: NSFont.systemFont(ofSize: 15)]))
        editor.select(NSRange(location: 0, length: 0))
        let start = view.convert(point(editor, 0), to: nil)
        view.mouseDown(with: try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: start, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                              context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        let before = scroll.contentView.bounds.origin.y
        view.mouseDragged(with: try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDragged, location: NSPoint(x: start.x, y: -30), modifierFlags: [], timestamp: 0,
                                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        let first = scroll.contentView.bounds.origin.y
        XCTAssertGreaterThan(first, before)
        XCTAssertGreaterThan(editor.selection.length, 0)
        XCTAssertNotNil(editor.autoscrollTimer)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        XCTAssertGreaterThan(scroll.contentView.bounds.origin.y, first)
        view.mouseUp(with: try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: start.x, y: -30), modifierFlags: [], timestamp: 0,
                                                            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        XCTAssertNil(editor.autoscrollTimer)
    }
}
