import AppKit
import LoomCore
import LoomUI
import XCTest

final class TextKitEditorHostHookTests: XCTestCase {
    private let notFound = NSRange(location: NSNotFound, length: 0)

    private func makeEditor(container: NSTextContainer? = nil) -> (editor: LoomTextKitEditor, view: LoomView, window: NSWindow) {
        let window = NSWindow(contentRect: NSRect(x: 120, y: 140, width: 300, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
        let view = LoomView(document: Document(nodes: [Node(kind: .spacer)]), trust: .app, usesContextInk: true)
        view.frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        window.contentView?.addSubview(view)
        let editor = LoomTextKitEditor(attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.black], textContainer: container)
        editor.caretBlinkInterval = 0
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.attach(to: view)
        return (editor, view, window)
    }

    func testAHostTextContainerShapesTheLinesAndSeesStorageEdits() {
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.exclusionPaths = [NSBezierPath(rect: CGRect(x: 0, y: 0, width: 20, height: 10_000))]
        let (editor, view, _) = makeEditor(container: container)
        XCTAssertIdentical(editor.textContainer, container)
        XCTAssertIdentical(editor.layoutManager.textContainers.first, container)
        var edits: [(NSRange, Int)] = []
        editor.onProcessEditing = { mask, range, delta in
            if mask.contains(.editedCharacters) { edits.append((range, delta)) }
        }
        view.insertText("abc", replacementRange: notFound)
        XCTAssertEqual(edits.last?.0, NSRange(location: 0, length: 3))
        XCTAssertEqual(edits.last?.1, 3)
        XCTAssertEqual(editor.caretRect(at: 0).minX, 20 + container.lineFragmentPadding, accuracy: 0.5)
        XCTAssertEqual(container.size.width, 300)
    }

    func testASelectionFilterSnapsSelectionsButNotCompositions() {
        let (editor, view, _) = makeEditor()
        view.insertText("ab[token]cd", replacementRange: notFound)
        let token = NSRange(location: 2, length: 7)
        editor.selectionFilter = { proposed, _ in
            guard proposed.length == 0, proposed.location > token.location, proposed.location < NSMaxRange(token) else { return proposed }
            return NSRange(location: NSMaxRange(token), length: 0)
        }
        editor.select(NSRange(location: 4, length: 0))
        XCTAssertEqual(editor.selection, NSRange(location: 9, length: 0))
        view.doCommand(by: #selector(NSResponder.moveLeft(_:)))
        XCTAssertEqual(editor.selection, NSRange(location: 9, length: 0))
        editor.select(NSRange(location: 1, length: 0))
        XCTAssertEqual(editor.selection, NSRange(location: 1, length: 0))
        view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: notFound)
        XCTAssertEqual(editor.selection, NSRange(location: 2, length: 0))
    }

    func testASelectionFilterSnapsDraggedSelections() throws {
        let (editor, view, window) = makeEditor()
        view.insertText("ab[token]cd", replacementRange: notFound)
        let token = NSRange(location: 2, length: 7)
        editor.selectionFilter = { proposed, current in
            if NSIntersectionRange(proposed, token).length > 0 { return NSUnionRange(proposed, token) }
            guard proposed.length == 0, proposed.location > token.location, proposed.location < NSMaxRange(token) else { return proposed }
            return NSRange(location: proposed.location > current.location ? NSMaxRange(token) : token.location, length: 0)
        }
        func event(_ type: NSEvent.EventType, _ index: Int) throws -> NSEvent {
            let caret = editor.caretRect(at: index)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: view.convert(NSPoint(x: caret.minX + 0.5, y: caret.midY), to: nil), modifierFlags: [], timestamp: 0,
                                                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try event(.leftMouseDown, 5))
        for _ in 0..<2 {
            view.mouseDragged(with: try event(.leftMouseDragged, 5))
            XCTAssertEqual(editor.selection, NSRange(location: 2, length: 0))
        }
        view.mouseUp(with: try event(.leftMouseUp, 5))

        view.mouseDown(with: try event(.leftMouseDown, 0))
        view.mouseDragged(with: try event(.leftMouseDragged, 5))
        XCTAssertEqual(editor.selection, NSRange(location: 0, length: 9))
        view.mouseDragged(with: try event(.leftMouseDragged, 1))
        XCTAssertEqual(editor.selection, NSRange(location: 0, length: 1))
        view.mouseUp(with: try event(.leftMouseUp, 1))

        view.mouseDown(with: try event(.leftMouseDown, 11))
        view.mouseDragged(with: try event(.leftMouseDragged, 5))
        XCTAssertEqual(editor.selection, NSRange(location: 2, length: 9))
        view.mouseUp(with: try event(.leftMouseUp, 5))
    }

    func testInsertionHandlerWrapsTypingAndInputChangesCanBeRefused() {
        let (editor, view, _) = makeEditor()
        var wrapped: [String] = []
        editor.insertionHandler = { value, native in
            wrapped.append(value)
            editor.typingAttributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            native()
        }
        view.insertText("hi", replacementRange: notFound)
        XCTAssertEqual(wrapped, ["hi"])
        XCTAssertEqual(editor.textStorage.attribute(.underlineStyle, at: 0, effectiveRange: nil) as? Int, NSUnderlineStyle.single.rawValue)

        var allows = false
        editor.allowsInputChanges = { allows }
        view.insertText("!", replacementRange: notFound)
        view.setMarkedText("x", selectedRange: NSRange(location: 1, length: 0), replacementRange: notFound)
        XCTAssertEqual(editor.string, "hi")
        XCTAssertFalse(view.hasMarkedText())
        allows = true
        view.setMarkedText("x", selectedRange: NSRange(location: 1, length: 0), replacementRange: notFound)
        XCTAssertTrue(view.hasMarkedText())
        allows = false
        editor.unmark()
        XCTAssertTrue(view.hasMarkedText())
    }

    func testHistoryCanBeLockedAndReportsAppliedSteps() throws {
        let (editor, view, _) = makeEditor()
        view.insertText("one", replacementRange: notFound)
        var applied = 0
        var allows = false
        editor.allowsHistoryChanges = { allows }
        editor.onHistoryApplied = { applied += 1 }
        let undo = try XCTUnwrap(editor.undoManager)
        XCTAssertFalse(undo.canUndo)
        undo.undo()
        XCTAssertEqual(editor.string, "one")
        XCTAssertEqual(applied, 0)
        allows = true
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertEqual(editor.string, "")
        XCTAssertEqual(applied, 1)
        allows = false
        XCTAssertFalse(undo.canRedo)
        allows = true
        undo.redo()
        XCTAssertEqual(editor.string, "one")
        XCTAssertEqual(applied, 2)
    }

    func testPressHandlerSeesClicksBeforeTheEditorAndFocusChangesAreReported() throws {
        let (editor, view, window) = makeEditor()
        view.insertText("hello world", replacementRange: notFound)
        var focus: [Bool] = []
        editor.onFocusChange = { focus.append($0) }
        window.makeFirstResponder(nil)
        var presses = 0
        editor.pressHandler = { _, _, native in
            presses += 1
            return native()
        }
        let caret = editor.caretRect(at: 3)
        let point = view.convert(NSPoint(x: caret.minX + 1, y: caret.midY), to: nil)
        let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let up = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        view.mouseDown(with: down)
        view.mouseUp(with: up)
        XCTAssertEqual(presses, 1)
        XCTAssertEqual(editor.selection, NSRange(location: 3, length: 0))
        XCTAssertEqual(focus.last, true)
        window.makeFirstResponder(nil)
        XCTAssertEqual(focus.last, false)

        editor.pressHandler = { _, _, _ in true }
        view.mouseDown(with: down)
        XCTAssertEqual(window.firstResponder === view, false)
    }

    func testAPasteboardHandlerTakesPasteAndServiceRepliesFirst() {
        let (editor, view, _) = makeEditor()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        editor.pasteboard = pasteboard
        pasteboard.clearContents()
        pasteboard.setString("plain", forType: .string)
        var offered = 0
        var takes = true
        editor.pasteboardHandler = { board in
            XCTAssertIdentical(board, pasteboard)
            offered += 1
            return takes
        }
        XCTAssertTrue(editor.performCommand(#selector(NSText.paste(_:)), sender: nil))
        XCTAssertTrue(editor.readSelection(from: pasteboard))
        XCTAssertEqual(offered, 2)
        XCTAssertEqual(editor.string, "")
        takes = false
        XCTAssertTrue(editor.performCommand(#selector(NSText.paste(_:)), sender: nil))
        XCTAssertEqual(editor.string, "plain")
        _ = view
    }

    func testAPasteboardHandlerKeepsPasteEnabledForContentThatIsNotText() {
        let (editor, view, _) = makeEditor()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        editor.pasteboard = pasteboard
        let paste = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        pasteboard.clearContents()
        editor.pasteboardHandler = { _ in true }
        XCTAssertFalse(view.validateUserInterfaceItem(paste))
        pasteboard.setData(Data([0]), forType: .png)
        XCTAssertTrue(view.validateUserInterfaceItem(paste))
        XCTAssertEqual(editor.allowsCommand(NSSelectorFromString("pasteAsPlainText:")), true)
        editor.pasteboardHandler = nil
        XCTAssertFalse(view.validateUserInterfaceItem(paste))
    }
}
