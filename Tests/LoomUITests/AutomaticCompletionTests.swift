import AppKit
@testable import LoomCompiler
import XCTest
@testable import LoomTools

final class AutomaticCompletionTests: XCTestCase {
    private func withEditor(_ run: (LoomCodeEditorView, LoomCodeTextView) throws -> Void) throws {
        let frame = NSRect(x: 0, y: 0, width: 650, height: 480)
        let editor = LoomCodeEditorView(frame: frame)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor
        defer { window.close() }
        let view = try XCTUnwrap(editor.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? LoomCodeTextView }.first)
        defer { view.hidePopovers() }
        try run(editor, view)
    }

    func testHiddenMenuSkipsProviderButStillRefreshesSignatureHelp() throws {
        try withEditor { editor, view in
            var requests = 0
            var signatures = 0
            view.completionProvider = { _, cursor in
                requests += 1
                return (NSRange(location: cursor, length: 0), [])
            }
            view.signatureProvider = { _, _ in
                signatures += 1
                return nil
            }
            for text in ["", "Text(", "Text(\"x\")", "Text(x, ", "a:", "a\n", "a\r\n", "a+", "a[", "🙌"] {
                editor.setText(text, language: .loom)
                view.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
                let before = (requests, signatures)
                view.refreshCompletion(force: false)
                XCTAssertEqual(requests, before.0, text)
                XCTAssertEqual(signatures, before.1 + 1, text)
                let prior = requests
                view.refreshCompletion(force: true)
                XCTAssertEqual(requests, prior + 1, text)
            }
        }
    }

    func testAutomaticTriggersAndJSONKeysKeepTheirProvider() throws {
        try withEditor { editor, view in
            var requests = 0
            view.completionProvider = { _, cursor in
                requests += 1
                return (NSRange(location: cursor, length: 0), [])
            }
            for text in ["Tr", "id_", "v2", "имя", "文字", "e\u{301}", "row.", "$", "Image(\"", "Image(\"a."] {
                editor.setText(text, language: .loom)
                view.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
                let before = requests
                view.refreshCompletion(force: false)
                XCTAssertEqual(requests, before + 1, text)
            }
            let key = "{\"font "
            for language in [LoomCodeEditorView.Language.json, .loom, .json] {
                editor.setText(key, language: language)
                view.setSelectedRange(NSRange(location: key.utf16.count, length: 0))
                let before = requests
                view.refreshCompletion(force: false)
                XCTAssertEqual(requests, before + (language == .json ? 1 : 0))
            }
        }
    }

    func testOpeningCallDismissesSuggestionsAndShowsParameters() throws {
        try withEditor { editor, view in
            editor.setText("Te", language: .loom)
            view.setSelectedRange(NSRange(location: 2, length: 0))
            view.refreshCompletion(force: false)
            XCTAssertTrue(view.popup.items.contains { $0.label == "Text" })
            XCTAssertTrue(view.popup.isVisible)
            view.insertText("xt", replacementRange: NSRange(location: NSNotFound, length: 0))
            view.insertText("(", replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertEqual(editor.text, "Text()")
            XCTAssertFalse(view.popup.isVisible)
            XCTAssertEqual(view.signaturePopover.currentHelp?.name, "Text")
            view.refreshCompletion(force: true)
            XCTAssertTrue(view.popup.isVisible)
        }
    }

    func testMovingTheCaretAwayOrScrollingDismissesSuggestions() throws {
        try withEditor { editor, view in
            let source = "Text(\"x\")\nTe"
            editor.setText(source, language: .loom)
            view.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
            view.refreshCompletion(force: false)
            XCTAssertTrue(view.popup.isVisible)
            view.setSelectedRange(NSRange(location: 0, length: 0))
            XCTAssertFalse(view.popup.isVisible)
            view.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
            view.refreshCompletion(force: false)
            XCTAssertTrue(view.popup.isVisible)
            try XCTUnwrap(view.enclosingScrollView).contentView.setBoundsOrigin(NSPoint(x: 0, y: 20))
            XCTAssertFalse(view.popup.isVisible)
        }
    }

    func testEmbeddedEditorsKeepExactInsertionsAndPreludeLocations() throws {
        let session = LoomCompletionSession()
        try withEditor { first, _ in
            try withEditor { second, _ in
                let cases = [
                    (first, "K.Caf\u{E9}", "\u{212B}"),
                    (second, "K.Cafe\u{301}", "\u{212B}"),
                    (second, "K.Caf\u{E9}", "\u{212B}"),
                    (first, "K.Caf\u{E9}", "A\u{30A}")
                ]
                for (editor, key, letter) in cases {
                    let prelude = "component Start() { Text(\"\(letter)\") }\ncomponent Next() { Text(\"next\") }"
                    editor.completion = LoomCompletionData(prelude: prelude, images: [key], localizationKeys: [key])
                    for source in ["l10n(\"K.", "Image(\"K."] {
                        let item = try XCTUnwrap(editor.completions(source, cursor: source.utf16.count).items.first)
                        XCTAssertEqual(Array(item.insert.utf8), Array(key.utf8), source)
                    }
                    let next = try XCTUnwrap(editor.completions("Nex", cursor: 3).items.first { $0.label == "Next" })
                    guard case let .prelude(_, range, _)? = next.doc?.sourceLocation else { return XCTFail("Missing prelude location") }
                    XCTAssertEqual(range.location, (prelude as NSString).range(of: "component Next").location)
                }
            }
        }
        withExtendedLifetime(session) {}
    }

    func testAttachedEditorReusesCompletionIndexUntilLanguageChangeOrDetach() throws {
        try withEditor { editor, _ in
            _ = editor.completions("VSt", cursor: 3)
            weak var first = LoomCompletionIndex.cachedIndex
            XCTAssertNotNil(first)
            let edited = "Text(\"b\")\nVSta"
            editor.setText(edited, language: .loom)
            _ = editor.completions(edited, cursor: edited.utf16.count)
            XCTAssertTrue(first != nil && first === LoomCompletionIndex.cachedIndex)
            editor.setText("{}", language: .json)
            XCTAssertNil(first)
            editor.setText("VSt", language: .loom)
            _ = editor.completions("VSt", cursor: 3)
            weak var second = LoomCompletionIndex.cachedIndex
            XCTAssertNotNil(second)
            editor.window?.contentView = nil
            XCTAssertNil(second)
        }
    }
}
