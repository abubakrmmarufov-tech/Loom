import AppKit
import LoomCore
import LoomUI
import XCTest

final class TextKitEditorTests: XCTestCase {
    private let font = NSFont.systemFont(ofSize: 13)
    private let notFound = NSRange(location: NSNotFound, length: 0)

    private func makeEditor(width: CGFloat = 300) -> (editor: LoomTextKitEditor, view: LoomView, window: NSWindow) {
        let window = NSWindow(contentRect: NSRect(x: 120, y: 140, width: width, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
        let view = LoomView(document: Document(nodes: [Node(kind: .spacer)]), trust: .app, usesContextInk: true)
        view.frame = NSRect(x: 0, y: 0, width: width, height: 200)
        window.contentView?.addSubview(view)
        let editor = LoomTextKitEditor(attributes: [.font: font, .foregroundColor: NSColor.black])
        editor.caretBlinkInterval = 0
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.textInset = CGSize(width: 6, height: 4)
        editor.attach(to: view)
        return (editor, view, window)
    }

    private func screenRect(_ rect: NSRect, in view: LoomView, window: NSWindow) -> NSRect {
        window.convertToScreen(view.convert(rect, to: nil))
    }

    func testInsertTextUsesTypingAttributesAndReplacementRange() {
        let (editor, view, _) = makeEditor()
        view.insertText("Hello", replacementRange: notFound)
        XCTAssertEqual(editor.string, "Hello")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 5, length: 0))
        XCTAssertEqual(editor.textStorage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont, font)
        view.insertText(NSAttributedString(string: "J", attributes: [.font: NSFont.boldSystemFont(ofSize: 30)]), replacementRange: NSRange(location: 0, length: 1))
        XCTAssertEqual(editor.string, "Jello")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 1, length: 0))
        XCTAssertEqual(editor.textStorage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont, font)
        XCTAssertFalse(view.hasMarkedText())
    }

    func testMarkedTextSelectionAndUnmark() {
        let (editor, view, _) = makeEditor()
        view.insertText("ab", replacementRange: notFound)
        view.setMarkedText("k", selectedRange: NSRange(location: 1, length: 0), replacementRange: notFound)
        XCTAssertEqual(editor.string, "abk")
        XCTAssertTrue(view.hasMarkedText())
        XCTAssertEqual(view.markedRange(), NSRange(location: 2, length: 1))
        XCTAssertEqual(view.selectedRange(), NSRange(location: 3, length: 0))
        view.setMarkedText("かな", selectedRange: NSRange(location: 0, length: 1), replacementRange: notFound)
        XCTAssertEqual(editor.string, "abかな")
        XCTAssertEqual(view.markedRange(), NSRange(location: 2, length: 2))
        XCTAssertEqual(view.selectedRange(), NSRange(location: 2, length: 1))
        XCTAssertEqual(view.attributedSubstring(forProposedRange: view.markedRange(), actualRange: nil)?.string, "かな")
        view.unmarkText()
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertEqual(view.markedRange().location, NSNotFound)
        XCTAssertEqual(editor.string, "abかな")
    }

    func testInsertTextCommitsMarkedText() {
        let (editor, view, _) = makeEditor()
        view.insertText("ab", replacementRange: notFound)
        view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: notFound)
        view.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: notFound)
        view.insertText("日本", replacementRange: notFound)
        XCTAssertEqual(editor.string, "ab日本")
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertEqual(view.selectedRange(), NSRange(location: 4, length: 0))
        XCTAssertEqual(editor.textStorage.attribute(.foregroundColor, at: 3, effectiveRange: nil) as? NSColor, NSColor.black)
    }

    func testReplacingTheTextDuringACompositionEndsIt() {
        let (editor, view, _) = makeEditor()
        view.insertText("a long draft", replacementRange: notFound)
        view.setMarkedText("prediction", selectedRange: NSRange(location: 0, length: 0), replacementRange: notFound)
        editor.shouldChangeText = { range, _ in NSMaxRange(range) <= editor.textStorage.length }
        editor.textStorage.setAttributedString(NSAttributedString(string: "Hi", attributes: editor.typingAttributes))
        XCTAssertFalse(view.hasMarkedText())
        view.insertText("!", replacementRange: NSRange(location: 2, length: 0))
        XCTAssertEqual(editor.string, "Hi!")
        view.setMarkedText("abc", selectedRange: NSRange(location: 3, length: 0), replacementRange: notFound)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(view.hasMarkedText())
        view.unmarkText()
        XCTAssertEqual(editor.string, "Hi!abc")
    }

    func testEditingOutsideTheMarkedTextKeepsTheComposition() {
        let (editor, view, _) = makeEditor()
        view.insertText("draft ", replacementRange: notFound)
        view.setMarkedText("ab", selectedRange: NSRange(location: 2, length: 0), replacementRange: notFound)
        editor.textStorage.replaceCharacters(in: NSRange(location: 0, length: 5), with: "x")
        XCTAssertEqual(view.markedRange(), NSRange(location: 2, length: 2))
        view.unmarkText()
        XCTAssertEqual(editor.string, "x ab")
    }

    func testEmptyMarkedTextCancelsCompositionAndRestoresSelection() {
        let (editor, view, _) = makeEditor()
        view.insertText("hello", replacementRange: notFound)
        editor.select(NSRange(location: 1, length: 3))
        view.setMarkedText("x", selectedRange: NSRange(location: 1, length: 0), replacementRange: notFound)
        XCTAssertEqual(editor.string, "hxo")
        view.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: notFound)
        XCTAssertEqual(editor.string, "hello")
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertEqual(view.selectedRange(), NSRange(location: 1, length: 3))
    }

    func testAttributedSubstringClampsAndReportsActualRange() {
        let (editor, view, _) = makeEditor()
        defer { withExtendedLifetime(editor) {} }
        view.insertText("Hello", replacementRange: notFound)
        var actual = NSRange(location: 0, length: 0)
        XCTAssertEqual(view.attributedSubstring(forProposedRange: NSRange(location: 3, length: 10), actualRange: &actual)?.string, "lo")
        XCTAssertEqual(actual, NSRange(location: 3, length: 2))
        XCTAssertNil(view.attributedSubstring(forProposedRange: NSRange(location: 9, length: 1), actualRange: nil))
        XCTAssertNil(view.attributedSubstring(forProposedRange: notFound, actualRange: nil))
        XCTAssertEqual(view.attributedSubstring(forProposedRange: NSRange(location: 5, length: 0), actualRange: &actual)?.length, 0)
        XCTAssertEqual(actual, NSRange(location: 5, length: 0))
    }

    func testFirstRectIsClippedToTheFirstLineInScreenCoordinates() throws {
        let (editor, view, window) = makeEditor()
        view.insertText("first line", replacementRange: notFound)
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        view.insertText("second", replacementRange: notFound)
        var actual = NSRange(location: 0, length: 0)
        let whole = view.firstRect(forCharacterRange: NSRange(location: 0, length: 17), actualRange: &actual)
        XCTAssertEqual(actual.location, 0)
        XCTAssertTrue(actual.length == 10 || actual.length == 11, "\(actual)")
        let local = try XCTUnwrap(editor.rect(for: NSRange(location: 0, length: 17)))
        XCTAssertEqual(whole, screenRect(local.rect, in: view, window: window))
        XCTAssertEqual(local.rect.minX, 6, accuracy: 0.5)
        XCTAssertEqual(local.rect.minY, 4, accuracy: 0.5)
        XCTAssertGreaterThan(whole.minX, window.frame.minX)
        XCTAssertGreaterThan(whole.height, font.pointSize)

        let second = view.firstRect(forCharacterRange: NSRange(location: 11, length: 6), actualRange: &actual)
        XCTAssertEqual(actual, NSRange(location: 11, length: 6))
        XCTAssertLessThan(second.maxY, whole.maxY)
        XCTAssertEqual(second.minY, whole.minY - whole.height, accuracy: 0.5)

        let caret = view.firstRect(forCharacterRange: NSRange(location: 17, length: 0), actualRange: &actual)
        XCTAssertEqual(actual, NSRange(location: 17, length: 0))
        XCTAssertEqual(caret.minY, second.minY, accuracy: 0.5)
        XCTAssertEqual(caret.minX, second.maxX, accuracy: 0.5)
    }

    func testFirstRectForMarkedTextAndEmptyLines() {
        let (editor, view, window) = makeEditor()
        let empty = view.firstRect(forCharacterRange: NSRange(location: 0, length: 0), actualRange: nil)
        XCTAssertEqual(empty, screenRect(NSRect(x: 6, y: 4, width: 1, height: editor.caretRect(at: 0).height), in: view, window: window))
        XCTAssertGreaterThan(empty.height, 0)

        view.insertText("abc", replacementRange: notFound)
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let afterNewline = editor.caretRect(at: 4)
        XCTAssertEqual(afterNewline.minX, 6, accuracy: 0.5)
        XCTAssertGreaterThan(afterNewline.minY, editor.caretRect(at: 0).maxY - 0.5)

        view.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: notFound)
        var actual = NSRange(location: 0, length: 0)
        let marked = view.firstRect(forCharacterRange: view.markedRange(), actualRange: &actual)
        XCTAssertEqual(actual, NSRange(location: 4, length: 2))
        XCTAssertEqual(marked.minY, screenRect(afterNewline, in: view, window: window).minY, accuracy: 0.5)
        XCTAssertGreaterThan(marked.width, 0)
        let caret = view.firstRect(forCharacterRange: view.selectedRange(), actualRange: nil)
        XCTAssertEqual(caret.minX, marked.maxX, accuracy: 0.5)
    }

    func testCharacterIndexForScreenPoint() {
        let (editor, view, window) = makeEditor()
        view.insertText("Hello world", replacementRange: notFound)
        let caret = editor.caretRect(at: 6)
        let point = screenRect(NSRect(x: caret.minX + 1, y: caret.midY, width: 0, height: 0), in: view, window: window).origin
        XCTAssertEqual(view.characterIndex(for: point), 6)
        let below = screenRect(NSRect(x: 2, y: 150, width: 0, height: 0), in: view, window: window).origin
        XCTAssertEqual(view.characterIndex(for: below), 11)
    }

    func testUndoAfterCommittedCompositionRestoresTheOriginalText() {
        let (editor, view, _) = makeEditor()
        view.insertText("hi", replacementRange: notFound)
        view.insertText(" ", replacementRange: notFound)
        view.setMarkedText("k", selectedRange: NSRange(location: 1, length: 0), replacementRange: notFound)
        view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: notFound)
        view.insertText("漢", replacementRange: notFound)
        XCTAssertEqual(editor.string, "hi 漢")
        view.undo(nil)
        XCTAssertEqual(editor.string, "hi ")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 3, length: 0))
        view.undo(nil)
        XCTAssertEqual(editor.string, "")
        view.redo(nil)
        XCTAssertEqual(editor.string, "hi ")
        view.redo(nil)
        XCTAssertEqual(editor.string, "hi 漢")
    }

    func testCompositionUndoPreservesAnIdenticalCharacterWithDifferentAttributes() {
        let (editor, view, _) = makeEditor()
        let text = NSMutableAttributedString(string: "A日", attributes: editor.typingAttributes)
        text.addAttribute(.foregroundColor, value: NSColor.red, range: NSRange(location: 1, length: 1))
        editor.setAttributedText(text)
        let caret = NSRange(location: 1, length: 0)
        editor.select(caret)
        let original = editor.attributedText
        view.setMarkedText("に", selectedRange: caret, replacementRange: notFound)
        view.insertText("日", replacementRange: notFound)
        XCTAssertEqual(editor.string, "A日日")
        let committed = editor.attributedText

        view.undo(nil)
        XCTAssertEqual(editor.attributedText, original)
        XCTAssertEqual(view.selectedRange(), caret)
        view.redo(nil)
        XCTAssertEqual(editor.attributedText, committed)
    }

    func testCompositionUndoRestoresFormattingForAnExplicitReplacement() {
        let (editor, view, _) = makeEditor()
        let text = NSMutableAttributedString(string: "A日", attributes: editor.typingAttributes)
        text.addAttribute(.foregroundColor, value: NSColor.red, range: NSRange(location: 1, length: 1))
        editor.setAttributedText(text)
        editor.select(NSRange(location: 0, length: 0))
        let original = editor.attributedText
        view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 1, length: 1))
        view.insertText("日", replacementRange: notFound)
        XCTAssertEqual(editor.string, "A日")
        XCTAssertNotEqual(editor.attributedText, original)
        view.undo(nil)
        XCTAssertEqual(editor.attributedText, original)
        XCTAssertEqual(view.selectedRange(), NSRange(location: 0, length: 0))
    }

    func testRejectedCompositionPreservesFormattingOutsideTheReplacement() {
        let (editor, view, _) = makeEditor()
        let text = NSMutableAttributedString(string: "A日", attributes: editor.typingAttributes)
        text.addAttribute(.foregroundColor, value: NSColor.red, range: NSRange(location: 1, length: 1))
        editor.setAttributedText(text)
        editor.select(NSRange(location: 0, length: 0))
        let expected = NSMutableAttributedString(attributedString: editor.attributedText)
        editor.shouldChangeText = { _, _ in false }
        view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 1, length: 1))
        editor.textStorage.addAttribute(.foregroundColor, value: NSColor.blue, range: NSRange(location: 0, length: 1))
        view.insertText("日", replacementRange: notFound)
        expected.addAttribute(.foregroundColor, value: NSColor.blue, range: NSRange(location: 0, length: 1))
        XCTAssertEqual(editor.attributedText, expected)
    }

    func testRevertedMarkDoesNotExpandALaterExplicitReplacement() {
        let (editor, view, _) = makeEditor()
        let caret = NSRange(location: 1, length: 0)
        let last = NSRange(location: 2, length: 1)
        editor.setAttributedText(NSAttributedString(string: "ABC", attributes: editor.typingAttributes))
        view.setMarkedText("XB", selectedRange: caret, replacementRange: NSRange(location: 0, length: 2))
        view.setMarkedText("A", selectedRange: caret, replacementRange: NSRange(location: 0, length: 1))
        editor.textStorage.addAttribute(.foregroundColor, value: NSColor.red, range: NSRange(location: 1, length: 1))
        let before = editor.attributedText
        editor.shouldChangeText = { range, _ in
            XCTAssertEqual(range, last)
            return true
        }
        view.insertText("D", replacementRange: last)
        XCTAssertEqual(editor.string, "ABD")
        view.undo(nil)
        XCTAssertEqual(editor.attributedText, before)
    }

    func testMovingTheMarkAcrossRepeatedCharactersUndoesTheOriginalInsertion() {
        let (editor, view, _) = makeEditor()
        let text = NSMutableAttributedString(string: "AA", attributes: editor.typingAttributes)
        text.addAttribute(.foregroundColor, value: NSColor.red, range: NSRange(location: 1, length: 1))
        editor.setAttributedText(text)
        editor.select(NSRange(location: 0, length: 0))
        let original = editor.attributedText
        let caret = NSRange(location: 1, length: 0)
        view.setMarkedText("A", selectedRange: caret, replacementRange: NSRange(location: 2, length: 0))
        view.setMarkedText("A", selectedRange: caret, replacementRange: NSRange(location: 0, length: 1))
        view.unmarkText()
        view.undo(nil)
        XCTAssertEqual(editor.attributedText, original)
    }

    func testRejectingADisjointCommitRestoresTheEarlierMark() {
        let (editor, view, _) = makeEditor()
        let text = NSMutableAttributedString(string: "ABC", attributes: editor.typingAttributes)
        text.addAttribute(.foregroundColor, value: NSColor.red, range: NSRange(location: 0, length: 1))
        editor.setAttributedText(text)
        editor.select(NSRange(location: 3, length: 0))
        let original = editor.attributedText
        editor.shouldChangeText = { _, _ in false }
        view.setMarkedText("A", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 0, length: 1))
        XCTAssertNotEqual(editor.attributedText, original)
        view.insertText("D", replacementRange: NSRange(location: 2, length: 1))
        XCTAssertEqual(editor.attributedText, original)
    }

    func testTypingCoalescesUntilTheSelectionMoves() {
        let (editor, view, _) = makeEditor()
        for letter in ["a", "b", "c"] { view.insertText(letter, replacementRange: notFound) }
        view.doCommand(by: #selector(NSResponder.moveLeft(_:)))
        view.insertText("x", replacementRange: notFound)
        XCTAssertEqual(editor.string, "abxc")
        view.undo(nil)
        XCTAssertEqual(editor.string, "abc")
        view.undo(nil)
        XCTAssertEqual(editor.string, "")
        XCTAssertFalse(editor.undoManager?.canUndo ?? true)
    }

    func testDirectUndoManagerCallsKeepGroupingBalanced() throws {
        let (editor, view, _) = makeEditor()
        for letter in ["a", "b", "c"] { view.insertText(letter, replacementRange: notFound) }
        try XCTUnwrap(view.undoManager).undo()
        XCTAssertEqual(editor.string, "")
        view.insertText("d", replacementRange: notFound)
        view.insertText("e", replacementRange: notFound)
        XCTAssertEqual(editor.string, "de")
        try XCTUnwrap(editor.undoManager).undo()
        XCTAssertEqual(editor.string, "")
        view.redo(nil)
        XCTAssertEqual(editor.string, "de")
        view.undo(nil)
        XCTAssertEqual(editor.string, "")
    }

    func testDeletionAndMovementCommands() {
        let (editor, view, _) = makeEditor()
        view.insertText("one two 👍🏽", replacementRange: notFound)
        view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(editor.string, "one two ")
        view.doCommand(by: #selector(NSResponder.deleteWordBackward(_:)))
        XCTAssertEqual(editor.string, "one ")
        view.undo(nil)
        XCTAssertEqual(editor.string, "one two 👍🏽")
        view.doCommand(by: #selector(NSResponder.moveToBeginningOfDocument(_:)))
        view.doCommand(by: #selector(NSResponder.moveWordRightAndModifySelection(_:)))
        XCTAssertEqual(view.selectedRange(), NSRange(location: 0, length: 3))
        view.doCommand(by: #selector(NSResponder.moveRight(_:)))
        XCTAssertEqual(view.selectedRange(), NSRange(location: 3, length: 0))
        view.doCommand(by: #selector(NSResponder.moveToEndOfLine(_:)))
        XCTAssertEqual(view.selectedRange(), NSRange(location: 12, length: 0))
        view.doCommand(by: #selector(NSResponder.moveLeft(_:)))
        XCTAssertEqual(view.selectedRange(), NSRange(location: 8, length: 0))
        view.selectAll(nil)
        XCTAssertEqual(view.selectedRange(), NSRange(location: 0, length: 12))
    }

    func testParagraphSelectionMovesPastTheCurrentBoundary() {
        let (editor, view, _) = makeEditor()
        view.insertText("alpha\nbeta\ngamma", replacementRange: notFound)
        editor.select(NSRange(location: 0, length: 0))
        view.doCommand(by: #selector(NSResponder.moveParagraphForwardAndModifySelection(_:)))
        XCTAssertEqual(view.selectedRange(), NSRange(location: 0, length: 5))
        view.doCommand(by: #selector(NSResponder.moveToEndOfParagraphAndModifySelection(_:)))
        XCTAssertEqual(view.selectedRange(), NSRange(location: 0, length: 5))
        view.doCommand(by: #selector(NSResponder.moveParagraphForwardAndModifySelection(_:)))
        XCTAssertEqual(view.selectedRange(), NSRange(location: 0, length: 10))

        editor.select(NSRange(location: 16, length: 0))
        view.doCommand(by: #selector(NSResponder.moveParagraphBackwardAndModifySelection(_:)))
        XCTAssertEqual(view.selectedRange(), NSRange(location: 11, length: 5))
        view.doCommand(by: #selector(NSResponder.moveParagraphBackwardAndModifySelection(_:)))
        XCTAssertEqual(view.selectedRange(), NSRange(location: 6, length: 10))
        view.insertText("X", replacementRange: notFound)
        XCTAssertEqual(editor.string, "alpha\nX")
    }

    func testParagraphSelectionTreatsCRLFAsOneBreak() {
        let (editor, view, _) = makeEditor()
        view.insertText("a\r\n\r\nb", replacementRange: notFound)
        editor.select(NSRange(location: 0, length: 0))
        for end in [1, 3, 6, 6] {
            view.doCommand(by: #selector(NSResponder.moveParagraphForwardAndModifySelection(_:)))
            XCTAssertEqual(view.selectedRange(), NSRange(location: 0, length: end))
        }
    }

    func testVerticalMovementKeepsTheColumn() {
        let (editor, view, _) = makeEditor()
        view.insertText("abcdef\nab\nabcdef", replacementRange: notFound)
        editor.select(NSRange(location: 4, length: 0))
        view.doCommand(by: #selector(NSResponder.moveDown(_:)))
        XCTAssertEqual(view.selectedRange(), NSRange(location: 9, length: 0))
        view.doCommand(by: #selector(NSResponder.moveDown(_:)))
        XCTAssertEqual(view.selectedRange(), NSRange(location: 14, length: 0))
        view.doCommand(by: #selector(NSResponder.moveUp(_:)))
        view.doCommand(by: #selector(NSResponder.moveUp(_:)))
        XCTAssertEqual(view.selectedRange(), NSRange(location: 4, length: 0))
    }

    func testCopyAndPasteAttributedText() throws {
        let (editor, view, _) = makeEditor()
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("loom.textkit.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        editor.pasteboard = pasteboard
        let bold = NSFont.boldSystemFont(ofSize: 15)
        editor.setAttributedText(NSAttributedString(string: "bold", attributes: [.font: bold]))
        editor.select(NSRange(location: 0, length: 4))
        XCTAssertTrue(view.validateUserInterfaceItem(NSMenuItem(title: "", action: #selector(NSText.copy(_:)), keyEquivalent: "")))
        XCTAssertTrue(view.tryToPerform(#selector(NSText.copy(_:)), with: nil))
        XCTAssertEqual(pasteboard.string(forType: .string), "bold")
        XCTAssertNotNil(pasteboard.data(forType: .rtf))

        editor.select(NSRange(location: 4, length: 0))
        editor.typingAttributes = [.font: font]
        view.paste(nil)
        XCTAssertEqual(editor.string, "boldbold")
        XCTAssertEqual(editor.textStorage.attribute(.font, at: 5, effectiveRange: nil) as? NSFont, font)

        editor.allowsRichPaste = true
        view.paste(nil)
        XCTAssertEqual(editor.string, "boldboldbold")
        let pasted = try XCTUnwrap(editor.textStorage.attribute(.font, at: 9, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(NSFontManager.shared.traits(of: pasted).contains(.boldFontMask))

        editor.select(NSRange(location: 0, length: 4))
        view.cut(nil)
        XCTAssertEqual(editor.string, "boldbold")
        view.undo(nil)
        XCTAssertEqual(editor.string, "boldboldbold")
    }

    func testShouldChangeTextRejectsEdits() {
        let (editor, view, _) = makeEditor()
        editor.shouldChangeText = { range, text in range.location + text.length <= 3 }
        view.insertText("abc", replacementRange: notFound)
        view.insertText("d", replacementRange: notFound)
        XCTAssertEqual(editor.string, "abc")
        view.setMarkedText("x", selectedRange: NSRange(location: 1, length: 0), replacementRange: notFound)
        view.unmarkText()
        XCTAssertEqual(editor.string, "abc")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 3, length: 0))
    }

    func testReplacedTextDropsTheOldTypingAttributes() {
        let (editor, view, _) = makeEditor()
        editor.setAttributedText(NSAttributedString(string: "bold", attributes: [.font: NSFont.boldSystemFont(ofSize: 15)]))
        editor.select(NSRange(location: 4, length: 0))
        editor.setAttributedText(NSAttributedString())
        view.insertText("next", replacementRange: notFound)
        XCTAssertEqual(editor.textStorage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont, font)
    }

    func testCommandHandlerRunsFirst() {
        let (editor, view, _) = makeEditor()
        var sent = 0
        editor.commandHandler = { action, _ in
            guard action == #selector(NSResponder.insertNewline(_:)) else { return false }
            sent += 1
            return true
        }
        view.insertText("hi", replacementRange: notFound)
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(editor.string, "hi")
    }

    func testAccessibilityExposesTheEditableText() {
        let (editor, view, _) = makeEditor()
        view.insertText("one", replacementRange: notFound)
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        view.insertText("two", replacementRange: notFound)
        XCTAssertEqual(view.accessibilityRole(), .textArea)
        XCTAssertEqual(view.accessibilityValue() as? String, "one\ntwo")
        XCTAssertEqual(view.accessibilityNumberOfCharacters(), 7)
        XCTAssertEqual(view.accessibilityRange(forLine: 1), NSRange(location: 4, length: 3))
        XCTAssertEqual(view.accessibilityLine(for: 5), 1)
        view.setAccessibilitySelectedTextRange(NSRange(location: 0, length: 3))
        XCTAssertEqual(view.accessibilitySelectedText(), "one")
        XCTAssertEqual(editor.selection, NSRange(location: 0, length: 3))
        XCTAssertGreaterThan(view.accessibilityFrame(for: NSRange(location: 4, length: 3)).width, 0)
    }

    func testPaintDrawsTextSelectionAndCaret() throws {
        let (editor, view, window) = makeEditor(width: 120)
        let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        let blue = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        editor.selectionColor = red
        editor.caretColor = blue
        editor.caretWidth = 2
        window.makeFirstResponder(view)
        view.insertText("MMMM", replacementRange: notFound)
        editor.select(NSRange(location: 0, length: 2))
        let selection = try XCTUnwrap(editor.rect(for: NSRange(location: 0, length: 2))).rect
        var image = try render(editor.paint, size: CGSize(width: 120, height: 40), reference: red)
        assertSame(color(in: image, at: CGPoint(x: selection.minX + 1, y: selection.minY + 1)), color(in: image, at: CGPoint(x: 115, y: 35)))
        editor.select(NSRange(location: 4, length: 0))
        let caret = editor.caretRect(at: 4)
        image = try render(editor.paint, size: CGSize(width: 120, height: 40), reference: blue)
        assertSame(color(in: image, at: CGPoint(x: caret.midX, y: caret.midY)), color(in: image, at: CGPoint(x: 115, y: 35)))
        XCTAssertGreaterThan(darkPixels(in: image, from: 6, to: Int(caret.minX), y: caret.midY), 4)
    }

    func testPointerClicksFocusPlaceTheCaretAndSelectWords() throws {
        let (editor, view, window) = makeEditor()
        view.insertText("hello brave world", replacementRange: notFound)
        window.makeFirstResponder(nil)
        func event(_ type: NSEvent.EventType, at index: Int, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            let caret = editor.caretRect(at: index)
            let point = view.convert(NSPoint(x: caret.minX + 1, y: caret.midY), to: nil)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                                                    context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
        }
        view.mouseDown(with: try event(.leftMouseDown, at: 3))
        view.mouseUp(with: try event(.leftMouseUp, at: 3))
        XCTAssertTrue(window.firstResponder === view)
        XCTAssertEqual(view.selectedRange(), NSRange(location: 3, length: 0))
        view.mouseDown(with: try event(.leftMouseDown, at: 14, flags: .shift))
        XCTAssertEqual(view.selectedRange(), NSRange(location: 3, length: 11))
        view.mouseDown(with: try event(.leftMouseDown, at: 8, clicks: 2))
        XCTAssertEqual(view.selectedRange(), NSRange(location: 6, length: 5))
        view.mouseDragged(with: try event(.leftMouseDragged, at: 15, clicks: 2))
        XCTAssertEqual(view.selectedRange(), NSRange(location: 6, length: 11))
        view.mouseUp(with: try event(.leftMouseUp, at: 15, clicks: 2))
    }

    func testDoubleClickOnTheRightHalfOfTheLastLetterSelectsItsWord() throws {
        let (editor, view, window) = makeEditor()
        view.insertText("hello brave world", replacementRange: notFound)
        func event(_ type: NSEvent.EventType, before index: Int) throws -> NSEvent {
            let caret = editor.caretRect(at: index)
            let point = view.convert(NSPoint(x: caret.minX - 1, y: caret.midY), to: nil)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                    context: nil, eventNumber: 0, clickCount: 2, pressure: 1))
        }
        let menu = editor.standardMenu(for: try event(.leftMouseDown, before: 5))
        XCTAssertTrue(menu.items.contains { $0.action == NSSelectorFromString("lookUpInDictionary:") && $0.title.contains("hello") })
        view.mouseDown(with: try event(.leftMouseDown, before: 5))
        XCTAssertEqual(view.selectedRange(), NSRange(location: 0, length: 5))
        view.mouseDragged(with: try event(.leftMouseDragged, before: 11))
        XCTAssertEqual(view.selectedRange(), NSRange(location: 0, length: 11))
        view.mouseUp(with: try event(.leftMouseUp, before: 11))
    }

    func testHostedViewDrawsTheEditorPaint() throws {
        let (editor, view, window) = makeEditor(width: 120)
        editor.caretColor = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        editor.caretWidth = 2
        window.makeFirstResponder(view)
        view.insertText("MMMM", replacementRange: notFound)
        let caret = editor.caretRect(at: 4)
        let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        let scale = CGFloat(image.pixelsWide) / view.bounds.width
        let pixel = try XCTUnwrap(image.colorAt(x: Int(caret.midX * scale), y: Int(caret.midY * scale))?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(pixel.blueComponent, 0.8)
        XCTAssertLessThan(pixel.redComponent, 0.3)
        var dark = 0
        for x in Int(6 * scale)..<Int(caret.minX * scale) {
            if let value = image.colorAt(x: x, y: Int(caret.midY * scale))?.usingColorSpace(.sRGB), value.alphaComponent > 0.5, value.brightnessComponent < 0.5 { dark += 1 }
        }
        XCTAssertGreaterThan(dark, 4)
    }

    private func darkPixels(in image: NSBitmapImageRep, from start: Int, to end: Int, y: CGFloat) -> Int {
        var dark = 0
        for x in start..<end {
            if let pixel = color(in: image, at: CGPoint(x: CGFloat(x) + 0.5, y: y)), pixel.brightnessComponent < 0.5 { dark += 1 }
        }
        return dark
    }

    private func assertSame(_ actual: NSColor?, _ expected: NSColor?, file: StaticString = #filePath, line: UInt = #line) {
        guard let actual, let expected else { return XCTFail("no pixel", file: file, line: line) }
        XCTAssertEqual(actual.redComponent, expected.redComponent, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(actual.greenComponent, expected.greenComponent, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(actual.blueComponent, expected.blueComponent, accuracy: 0.01, file: file, line: line)
    }

    private func render(_ paint: LoomContextPaint, size: CGSize, reference: NSColor) throws -> NSBitmapImageRep {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                              bytesPerRow: Int(size.width) * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        XCTAssertTrue(paint.draw(in: context, dirtyRect: CGRect(origin: .zero, size: size)))
        reference.setFill()
        CGRect(x: size.width - 10, y: size.height - 10, width: 10, height: 10).fill()
        NSGraphicsContext.restoreGraphicsState()
        return NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
    }

    private func color(in image: NSBitmapImageRep, at point: CGPoint) -> NSColor? {
        image.colorAt(x: Int(point.x), y: Int(point.y))?.usingColorSpace(.sRGB)
    }
}
