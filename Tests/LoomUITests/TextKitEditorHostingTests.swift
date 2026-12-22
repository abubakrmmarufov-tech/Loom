import AppKit
import LoomCore
import LoomUI
import XCTest

final class TextKitEditorHostingTests: XCTestCase {
    private let notFound = NSRange(location: NSNotFound, length: 0)
    private let font = NSFont.systemFont(ofSize: 13)

    private func makeEditor(width: CGFloat = 300, height: CGFloat = 200, container: NSTextContainer? = nil) -> (editor: LoomTextKitEditor, view: LoomView, window: NSWindow) {
        let window = NSWindow(contentRect: NSRect(x: 120, y: 140, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: true)
        let view = LoomView(document: Document(nodes: [Node(kind: .spacer)]), trust: .app, usesContextInk: true)
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        window.contentView?.addSubview(view)
        let editor = LoomTextKitEditor(attributes: [.font: font, .foregroundColor: NSColor.black], textContainer: container)
        editor.caretBlinkInterval = 0
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.attach(to: view)
        return (editor, view, window)
    }

    private func press(_ view: NSView, at point: CGPoint, in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    private func flushMainQueue() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }

    func testFirstMouseMatchesTheStockTextViewAndTheHostCanAcceptMore() throws {
        let (editor, view, window) = makeEditor()
        editor.setAttributedText(NSAttributedString(string: "hello world here", attributes: [.font: font]))
        let reference = NSTextView(frame: view.frame)
        reference.textContainer?.lineFragmentPadding = 0
        reference.textContainerInset = .zero
        reference.textStorage?.setAttributedString(editor.attributedText)
        window.contentView?.addSubview(reference)
        let inside = CGPoint(x: editor.caretRect(at: 2).midX, y: editor.caretRect(at: 2).midY)
        let outside = CGPoint(x: editor.caretRect(at: 12).midX, y: editor.caretRect(at: 12).midY)

        XCTAssertEqual(view.acceptsFirstMouse(for: nil), reference.acceptsFirstMouse(for: nil))
        for selection in [NSRange(location: 0, length: 0), NSRange(location: 0, length: 5)] {
            editor.select(selection)
            reference.setSelectedRange(selection)
            for point in [inside, outside] {
                XCTAssertEqual(view.acceptsFirstMouse(for: try press(view, at: point, in: window)),
                               reference.acceptsFirstMouse(for: try press(reference, at: point, in: window)), "\(selection) \(point)")
            }
        }
        editor.select(NSRange(location: 0, length: 5))
        XCTAssertTrue(view.acceptsFirstMouse(for: try press(view, at: inside, in: window)))
        XCTAssertFalse(view.acceptsFirstMouse(for: try press(view, at: outside, in: window)))

        var seen: CGPoint?
        editor.firstMouseHandler = { _, point in
            seen = point
            return true
        }
        XCTAssertTrue(view.acceptsFirstMouse(for: try press(view, at: outside, in: window)))
        XCTAssertEqual(seen?.x ?? 0, outside.x, accuracy: 0.5)

        editor.detach()
        XCTAssertTrue(view.acceptsFirstMouse(for: nil))
    }

    func testHostStorageEditsKeepTheSelectionLikeTheStockTextView() {
        let cases: [(NSRange, NSRange, String)] = [
            (NSRange(location: 8, length: 0), NSRange(location: 0, length: 2), ""),
            (NSRange(location: 8, length: 0), NSRange(location: 0, length: 0), "abc"),
            (NSRange(location: 2, length: 0), NSRange(location: 4, length: 3), "xy"),
            (NSRange(location: 3, length: 4), NSRange(location: 5, length: 4), ""),
            (NSRange(location: 3, length: 4), NSRange(location: 1, length: 4), "Q"),
            (NSRange(location: 5, length: 0), NSRange(location: 5, length: 0), "zz"),
            (NSRange(location: 5, length: 0), NSRange(location: 2, length: 3), "z"),
            (NSRange(location: 12, length: 0), NSRange(location: 0, length: 12), ""),
        ]
        for (selection, edit, replacement) in cases {
            let (editor, _, _) = makeEditor()
            editor.setAttributedText(NSAttributedString(string: "hello world!", attributes: [.font: font]))
            editor.select(selection)
            let reference = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
            reference.string = "hello world!"
            reference.setSelectedRange(selection)
            var changes = 0
            editor.onTextChange = { changes += 1 }

            editor.textStorage.replaceCharacters(in: edit, with: NSAttributedString(string: replacement, attributes: [.font: font]))
            reference.textStorage?.replaceCharacters(in: edit, with: replacement)

            XCTAssertEqual(editor.selection, reference.selectedRange(), "\(selection) \(edit) \(replacement)")
            XCTAssertEqual(changes, 0)
            flushMainQueue()
            XCTAssertLessThanOrEqual(NSMaxRange(editor.selection), editor.textStorage.length)
        }
    }

    func testHostStorageEditsDuringTypingKeepTheCaretInPlace() {
        let (editor, view, _) = makeEditor()
        view.insertText("abc", replacementRange: notFound)
        editor.textStorage.addAttribute(.foregroundColor, value: NSColor.red, range: NSRange(location: 0, length: 1))
        editor.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "x")
        XCTAssertEqual(editor.selection, NSRange(location: 4, length: 0))
        flushMainQueue()
        XCTAssertEqual(editor.caretRect(at: 4), editor.caretRect(at: editor.selection.location))
    }

    func testHostCharacterEditsDropTheUndoStepsTheyInvalidate() throws {
        let (editor, view, _) = makeEditor()
        let undo = try XCTUnwrap(editor.undoManager)
        view.insertText("abc", replacementRange: notFound)
        editor.textStorage.addAttribute(.foregroundColor, value: NSColor.red, range: NSRange(location: 0, length: 3))
        XCTAssertTrue(undo.canUndo)
        editor.textStorage.setAttributedString(NSAttributedString())
        XCTAssertFalse(undo.canUndo)
        undo.undo()
        XCTAssertEqual(editor.string, "")

        view.insertText("abc", replacementRange: notFound)
        editor.onTextChange = { [unowned editor] in
            if editor.string.isEmpty { editor.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: ">") }
        }
        undo.undo()
        XCTAssertEqual(editor.string, ">")
        XCTAssertFalse(undo.canUndo)
        XCTAssertFalse(undo.canRedo)
        flushMainQueue()
    }

    func testBreakingUndoCoalescingClosesTheTypingGroup() {
        let (editor, view, _) = makeEditor()
        view.insertText("ab", replacementRange: notFound)
        view.insertText("cd", replacementRange: notFound)
        editor.undoManager?.undo()
        XCTAssertEqual(editor.string, "")
        view.insertText("ab", replacementRange: notFound)
        editor.breakUndoCoalescing()
        view.insertText("cd", replacementRange: notFound)
        editor.undoManager?.undo()
        XCTAssertEqual(editor.string, "ab")
        editor.undoManager?.undo()
        XCTAssertEqual(editor.string, "")
    }

    func testCancellingACompositionKeepsHostEditsAroundIt() {
        let (editor, view, _) = makeEditor()
        view.insertText("ab", replacementRange: notFound)
        view.setMarkedText("k", selectedRange: NSRange(location: 1, length: 0), replacementRange: notFound)
        editor.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "> ")
        editor.textStorage.replaceCharacters(in: NSRange(location: 5, length: 0), with: "!")
        XCTAssertEqual(view.markedRange(), NSRange(location: 4, length: 1))
        view.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: notFound)
        XCTAssertEqual(editor.string, "> ab!")
        XCTAssertEqual(editor.selection, NSRange(location: 4, length: 0))
        flushMainQueue()
    }

    func testAHostContainerKeepsItsSizeWhenItDoesNotTrackTheView() {
        let container = NSTextContainer(size: CGSize(width: 120, height: 500))
        let (editor, view, _) = makeEditor(container: container)
        XCTAssertEqual(container.size.width, 300)
        editor.textContainerTracksViewWidth = false
        container.size = CGSize(width: 120, height: 500)
        view.frame.size.width = 280
        editor.layout()
        XCTAssertEqual(container.size, CGSize(width: 120, height: 500))
        editor.textContainerTracksViewWidth = true
        XCTAssertEqual(container.size.width, 280)
    }

    func testContentSizeChangesAndCaretRevealGoThroughTheHost() {
        let (editor, view, window) = makeEditor(width: 200, height: 40)
        var sizes: [CGSize] = []
        editor.onContentSizeChange = { sizes.append($0) }
        var revealed: [CGRect] = []
        editor.revealHandler = { rect in
            revealed.append(rect)
            return true
        }
        window.makeFirstResponder(view)
        view.insertText("one", replacementRange: notFound)
        let oneLine = sizes.last?.height ?? 0
        XCTAssertGreaterThan(oneLine, 0)
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertGreaterThan(sizes.last?.height ?? 0, oneLine)
        XCTAssertEqual(revealed.last, editor.caretRect(at: editor.selection.location))
        let count = sizes.count
        editor.layout()
        XCTAssertEqual(sizes.count, count)
    }

    func testCaretRevealScrollsAnEnclosingScrollViewByDefault() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 40), styleMask: [.borderless], backing: .buffered, defer: true)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
        window.contentView?.addSubview(scroll)
        let view = LoomView(document: Document(nodes: [Node(kind: .spacer)]), trust: .app, usesContextInk: true)
        view.frame = NSRect(x: 0, y: 0, width: 200, height: 40)
        scroll.documentView = view
        let editor = LoomTextKitEditor(attributes: [.font: font, .foregroundColor: NSColor.black])
        editor.caretBlinkInterval = 0
        editor.attach(to: view)
        editor.onContentSizeChange = { size in view.frame.size.height = max(40, size.height) }
        window.makeFirstResponder(view)
        for _ in 0..<6 { view.insertText("line\n", replacementRange: notFound) }
        XCTAssertGreaterThan(scroll.contentView.bounds.minY, 0)
        let caret = editor.caretRect(at: editor.selection.location)
        XCTAssertTrue(scroll.contentView.bounds.insetBy(dx: 0, dy: -0.5).contains(CGPoint(x: 1, y: caret.maxY - 0.5)))
    }
}
