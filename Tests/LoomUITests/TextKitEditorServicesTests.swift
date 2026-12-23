import AppKit
import LoomCore
import LoomUI
import XCTest

final class TextKitEditorServicesTests: XCTestCase {
    func testServicesSendAndReturnTheSelection() throws {
        let view = LoomView(document: Document(nodes: [Node(kind: .spacer)]), trust: .app, usesContextInk: true)
        view.frame = NSRect(x: 0, y: 0, width: 300, height: 100)
        let editor = LoomTextKitEditor(attributes: [.font: NSFont.systemFont(ofSize: 15)])
        editor.caretBlinkInterval = 0
        editor.attach(to: view)
        editor.setAttributedText(NSAttributedString(string: "make upper", attributes: [.font: NSFont.systemFont(ofSize: 15)]))
        XCTAssertNil(view.validRequestor(forSendType: .string, returnType: nil) as? LoomView)
        XCTAssertTrue(view.validRequestor(forSendType: nil, returnType: .string) as? LoomView === view)
        editor.select(NSRange(location: 5, length: 5))
        XCTAssertTrue(view.validRequestor(forSendType: .string, returnType: .string) as? LoomView === view)
        XCTAssertNil(view.validRequestor(forSendType: .tiff, returnType: nil) as? LoomView)

        let board = NSPasteboard(name: NSPasteboard.Name("loom.textkit.services.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        XCTAssertTrue(view.writeSelection(to: board, types: [.string, .rtf]))
        XCTAssertEqual(board.string(forType: .string), "upper")
        XCTAssertNotNil(board.data(forType: .rtf))
        board.clearContents()
        board.setString("UPPER", forType: .string)
        XCTAssertTrue(view.readSelection(from: board))
        XCTAssertEqual(editor.string, "make UPPER")
        view.undo(nil)
        XCTAssertEqual(editor.string, "make upper")

        editor.isEditable = false
        XCTAssertNil(view.validRequestor(forSendType: .string, returnType: .string) as? LoomView)
        XCTAssertTrue(view.validRequestor(forSendType: .string, returnType: nil) as? LoomView === view)
        editor.detach()
        XCTAssertNil(view.validRequestor(forSendType: .string, returnType: nil) as? LoomView)
    }

    func testCallbacksDoNothingOnceServicesAreSwitchedOff() {
        let (editor, view) = makeEditor()
        let board = makeBoard(holding: "UPPER")
        defer { board.releaseGlobally() }
        var offered = 0
        editor.pasteboardHandler = { _ in
            offered += 1
            return false
        }
        XCTAssertTrue(view.validRequestor(forSendType: .string, returnType: .string) as? LoomView === view)

        editor.acceptsTextServices = false
        let changes = board.changeCount
        XCTAssertFalse(view.writeSelection(to: board, types: [.string, .rtf]))
        XCTAssertEqual(board.changeCount, changes)
        XCTAssertEqual(board.string(forType: .string), "UPPER")
        XCTAssertFalse(view.readSelection(from: board))
        XCTAssertEqual(offered, 0)
        XCTAssertEqual(editor.string, "make upper")
        XCTAssertEqual(editor.selection, NSRange(location: 5, length: 5))
        XCTAssertEqual(editor.undoManager?.canUndo, false)

        editor.acceptsTextServices = true
        XCTAssertTrue(view.readSelection(from: board))
        XCTAssertEqual(offered, 1)
        XCTAssertEqual(editor.string, "make UPPER")
        view.undo(nil)
        XCTAssertEqual(editor.string, "make upper")
        XCTAssertEqual(editor.selection, NSRange(location: 5, length: 5))
        XCTAssertTrue(view.writeSelection(to: board, types: [.string]))
        XCTAssertEqual(board.string(forType: .string), "upper")
    }

    func testARefusedReplyKeepsTheComposition() {
        let (editor, view) = makeEditor()
        let board = makeBoard(holding: "UPPER")
        defer { board.releaseGlobally() }
        view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.acceptsTextServices = false
        XCTAssertFalse(view.readSelection(from: board))
        XCTAssertEqual(editor.string, "make に")
        XCTAssertEqual(editor.markedRange, NSRange(location: 5, length: 1))
    }

    func testAReplyWaitsForTheHostToAllowTheCompositionToEnd() {
        let (editor, view) = makeEditor()
        let board = makeBoard(holding: "UPPER")
        defer { board.releaseGlobally() }
        view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.allowsInputChanges = { false }
        XCTAssertFalse(view.readSelection(from: board))
        XCTAssertEqual(editor.string, "make に")
        XCTAssertEqual(editor.markedRange, NSRange(location: 5, length: 1))
        editor.allowsInputChanges = { true }
        view.unmarkText()
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertEqual(editor.string, "make に")
    }

    func testAHandlerThatSwitchesServicesOffStopsTheReply() {
        let (editor, view) = makeEditor()
        let board = makeBoard(holding: "UPPER")
        defer { board.releaseGlobally() }
        editor.pasteboardHandler = { [weak editor] _ in
            editor?.acceptsTextServices = false
            return false
        }
        XCTAssertFalse(view.readSelection(from: board))
        XCTAssertEqual(editor.string, "make upper")
        XCTAssertEqual(editor.selection, NSRange(location: 5, length: 5))
        XCTAssertEqual(editor.undoManager?.canUndo, false)
    }

    func testAHandlerThatSwitchesServicesOffKeepsTheComposition() {
        let (editor, view) = makeEditor()
        let board = makeBoard(holding: "UPPER")
        defer { board.releaseGlobally() }
        view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        var changes = 0
        editor.onTextChange = { changes += 1 }
        editor.pasteboardHandler = { [weak editor] _ in
            editor?.acceptsTextServices = false
            return false
        }
        XCTAssertFalse(view.readSelection(from: board))
        XCTAssertFalse(editor.acceptsTextServices)
        XCTAssertEqual(changes, 0)
        XCTAssertEqual(editor.string, "make に")
        XCTAssertEqual(editor.markedRange, NSRange(location: 5, length: 1))
        XCTAssertEqual(editor.selection, NSRange(location: 6, length: 0))

        view.setMarkedText("日本", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        view.unmarkText()
        XCTAssertEqual(editor.string, "make 日本")
        view.undo(nil)
        XCTAssertEqual(editor.string, "make upper")
    }

    func testServicesSwitchedOffWhileTheCompositionEndsStopTheReply() {
        let (editor, view) = makeEditor()
        let board = makeBoard(holding: "UPPER")
        defer { board.releaseGlobally() }
        view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.onTextChange = { [weak editor] in editor?.acceptsTextServices = false }
        XCTAssertFalse(view.readSelection(from: board))
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertEqual(editor.string, "make に")
        view.undo(nil)
        XCTAssertEqual(editor.string, "make upper")
    }

    func testADetachedEditorIgnoresARequestItAcceptedEarlier() {
        let (editor, view) = makeEditor()
        let board = makeBoard(holding: "UPPER")
        defer { board.releaseGlobally() }
        XCTAssertTrue(view.validRequestor(forSendType: .string, returnType: .string) as? LoomView === view)
        editor.detach()
        let changes = board.changeCount
        XCTAssertFalse(view.writeSelection(to: board, types: [.string]))
        XCTAssertEqual(board.changeCount, changes)
        XCTAssertFalse(view.readSelection(from: board))
        XCTAssertEqual(editor.string, "make upper")
    }

    func testCopyPasteAndItsHandlerWorkWhileServicesAreOff() {
        let (editor, view) = makeEditor()
        let board = makeBoard(holding: "UPPER")
        defer { board.releaseGlobally() }
        editor.pasteboard = board
        editor.acceptsTextServices = false
        var offered = 0
        var takes = true
        editor.pasteboardHandler = { _ in
            offered += 1
            return takes
        }
        view.paste(nil)
        XCTAssertEqual(offered, 1)
        XCTAssertEqual(editor.string, "make upper")
        takes = false
        view.paste(nil)
        XCTAssertEqual(offered, 2)
        XCTAssertEqual(editor.string, "make UPPER")
        view.undo(nil)
        XCTAssertEqual(editor.string, "make upper")
        XCTAssertTrue(editor.performCommand(NSSelectorFromString("copy:"), sender: nil))
        XCTAssertEqual(board.string(forType: .string), "upper")
    }

    func testAReadOnlyEditorSendsButNeverOffersTheReply() {
        let (editor, view) = makeEditor()
        let board = makeBoard(holding: "UPPER")
        defer { board.releaseGlobally() }
        editor.isEditable = false
        editor.pasteboardHandler = { _ in
            XCTFail("a read-only editor offered the reply")
            return true
        }
        XCTAssertFalse(view.readSelection(from: board))
        XCTAssertEqual(editor.string, "make upper")
        XCTAssertTrue(view.writeSelection(to: board, types: [.string, .rtf]))
        XCTAssertEqual(board.string(forType: .string), "upper")
        XCTAssertNotNil(board.data(forType: .rtf))
    }

    func testTheSelectionIsSentOnlyInTheRequestedFormats() throws {
        let (editor, view) = makeEditor()
        let board = makeBoard(holding: "kept")
        defer { board.releaseGlobally() }
        XCTAssertTrue(view.validRequestor(forSendType: .rtf, returnType: .rtf) as? LoomView === view)
        let changes = board.changeCount
        XCTAssertFalse(view.writeSelection(to: board, types: [.tiff]))
        editor.select(NSRange(location: 5, length: 0))
        XCTAssertFalse(view.writeSelection(to: board, types: [.string, .rtf]))
        XCTAssertEqual(board.changeCount, changes)
        XCTAssertEqual(board.string(forType: .string), "kept")

        editor.select(NSRange(location: 5, length: 5))
        XCTAssertTrue(view.writeSelection(to: board, types: [.string]))
        XCTAssertEqual(board.types?.contains(.rtf), false)
        XCTAssertTrue(view.writeSelection(to: board, types: [.string, .tiff, .rtf]))
        let types = try XCTUnwrap(board.types)
        XCTAssertFalse(types.contains(.tiff))
        XCTAssertLessThan(try XCTUnwrap(types.firstIndex(of: .rtf)), try XCTUnwrap(types.firstIndex(of: .string)))
        let data = try XCTUnwrap(board.data(forType: .rtf))
        XCTAssertEqual(NSAttributedString(rtf: data, documentAttributes: nil)?.string, "upper")
    }

    func testARichReplyKeepsItsAttributesOnlyWhenRichPasteIsAllowed() {
        let (editor, view) = makeEditor()
        let board = makeBoard(holding: "plain")
        defer { board.releaseGlobally() }
        board.clearContents()
        let reply = NSAttributedString(string: "UPPER", attributes: [.font: NSFont.systemFont(ofSize: 15), .underlineStyle: NSUnderlineStyle.single.rawValue])
        XCTAssertTrue(board.writeObjects([reply]))
        XCTAssertTrue(view.readSelection(from: board))
        XCTAssertEqual(editor.string, "make UPPER")
        XCTAssertNil(editor.textStorage.attribute(.underlineStyle, at: 5, effectiveRange: nil))
        view.undo(nil)
        XCTAssertEqual(editor.string, "make upper")

        editor.allowsRichPaste = true
        XCTAssertTrue(view.readSelection(from: board))
        XCTAssertEqual(editor.string, "make UPPER")
        XCTAssertEqual(editor.textStorage.attribute(.underlineStyle, at: 5, effectiveRange: nil) as? Int, NSUnderlineStyle.single.rawValue)
        view.undo(nil)
        XCTAssertEqual(editor.string, "make upper")
    }

    private func makeEditor() -> (editor: LoomTextKitEditor, view: LoomView) {
        let view = LoomView(document: Document(nodes: [Node(kind: .spacer)]), trust: .app, usesContextInk: true)
        view.frame = NSRect(x: 0, y: 0, width: 300, height: 100)
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15)]
        let editor = LoomTextKitEditor(attributes: attributes)
        editor.caretBlinkInterval = 0
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.attach(to: view)
        editor.setAttributedText(NSAttributedString(string: "make upper", attributes: attributes))
        editor.select(NSRange(location: 5, length: 5))
        return (editor, view)
    }

    private func makeBoard(holding text: String) -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("loom.textkit.services.\(UUID().uuidString)"))
        board.clearContents()
        board.setString(text, forType: .string)
        return board
    }
}
