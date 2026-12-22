import XCTest
@testable import LoomCompiler

final class CompletionCacheTests: XCTestCase {
    func testSignatureHelpTracksDeclarationsAcrossEdits() throws {
        var data = LoomCompletionData()
        data.enableDocumentSymbolCaching()
        let call = "Text(\"new"
        let builtin = try XCTUnwrap(LoomCompletion.signatureHelp(call, cursor: call.utf16.count, data: data))
        let helper = "func /* note */ Text(label) = label\n"
        let component = "component\r\nText(caption) { Spacer() }\n"
        for (prefix, name) in [(helper, "label"), (helper + component, "caption"), (component, "caption")] {
            let source = prefix + call
            let help = try XCTUnwrap(LoomCompletion.signatureHelp(source, cursor: source.utf16.count, data: data))
            XCTAssertEqual(help.parameters.first?.name, name)
            XCTAssertEqual(help.activeParameter, 0)
            XCTAssertEqual(LoomCompletion.signatureHelp(call, cursor: call.utf16.count, data: data), builtin)
        }
    }

    func testCompletionInitialsKeepWordBreaksAndWholeCharacters() {
        let cases = [
            ("", ""),
            ("__Chat..Preview--Title_", "cpt"),
            ("URLRequest.image2D_Light-mode", "uilm"),
            ("userID9Next.File_name", "uifn"),
            ("9Patch.+Badge", "9+"),
            ("HTTPServer.fooBARBaz", "hfb"),
            ("plain.E\u{301}cran-Язык", "pe\u{301}я"),
            ("Chat.👩🏽‍💻-Title", "c👩🏽‍💻t"),
            ("Row.\r\nNext", "r\r\n")
        ]
        for (name, expected) in cases {
            let label = LoomCompletionIndex.SearchLabel(name)
            XCTAssertEqual(Array(label.initials.utf8), Array(expected.utf8), name)
        }
    }

    func testLocalizationInitialsKeepRankAndInsertionOrder() {
        let names = ["a_scpt_tail", "Settings.ChatPreview.Title", "SCPTBranch", "SCPT", "Settings_chat-Preview.Title", "scpt_extra"]
        let data = LoomCompletionData(localizationKeys: names)
        let source = "l10n(\"scpt"
        let completion = LoomCompletion.complete(source, cursor: source.utf16.count, data: data)
        XCTAssertEqual(completion.range, NSRange(location: 6, length: 4))
        XCTAssertEqual(completion.items.map(\.label), [names[3], names[5], names[2], names[1], names[4], names[0]])
        XCTAssertTrue(completion.items.allSatisfy { $0.insert == $0.label && $0.doc?.name == $0.label })
    }

    func testCompletionSymbolCacheUsesExactSourcePositionsAndRefreshesAfterEdits() throws {
        let session = LoomCompletionSession()
        let uncached = LoomCompletionData()
        var cached = LoomCompletionData()
        cached.enableDocumentSymbolCaching()

        func stateEntry(_ source: String, data: LoomCompletionData) throws -> LoomDocEntry {
            let entries = LoomCompletion.browserSections(source: source, data: data, query: "picked").flatMap(\.items)
            return try XCTUnwrap(entries.first { $0.name == "picked" && $0.kind == .state })
        }

        let suffix = "\r\nstate picked: int = 0\r\nText(picked)"
        let composed = "// Café 👩🏽‍💻" + suffix
        let decomposed = "// Cafe\u{301} 👩🏽‍💻" + suffix
        XCTAssertEqual(composed, decomposed)

        let original = try stateEntry(composed, data: cached)
        XCTAssertEqual(try stateEntry(composed, data: cached), original)
        let fresh = try stateEntry(decomposed, data: uncached)
        XCTAssertNotEqual(fresh.sourceLocation, original.sourceLocation)
        XCTAssertEqual(try stateEntry(decomposed, data: cached), fresh)

        let edited = decomposed.replacingOccurrences(of: "int = 0", with: "string = \"sample\"")
        let updated = try stateEntry(edited, data: cached)
        XCTAssertEqual(updated, try stateEntry(edited, data: uncached))
        XCTAssertEqual(updated.signature, "state picked: string")
        withExtendedLifetime(session) {}
    }

    func testCompletionRespectsBlockCommentsAndRawStrings() {
        let data = LoomCompletionData()
        let blockInline = "/* VSt"
        XCTAssertTrue(LoomCompletion.complete(blockInline, cursor: blockInline.utf16.count, data: data).items.isEmpty)
        let blockMultiline = "/*\nVSt"
        XCTAssertTrue(LoomCompletion.complete(blockMultiline, cursor: blockMultiline.utf16.count, data: data).items.isEmpty)
        let afterBlockWithQuote = "/* \" */ VSt"
        let afterBlockItems = LoomCompletion.complete(afterBlockWithQuote, cursor: afterBlockWithQuote.utf16.count, data: data).items
        XCTAssertTrue(afterBlockItems.contains { $0.label == "VStack" })
        let lineCommentAfterBlockQuote = "/* \" */ // VSt"
        XCTAssertTrue(LoomCompletion.complete(lineCommentAfterBlockQuote, cursor: lineCommentAfterBlockQuote.utf16.count, data: data).items.isEmpty)
        let insideRawString = "Text(\"\"\"\nVSt"
        XCTAssertTrue(LoomCompletion.isInsideString(insideRawString as NSString, insideRawString.utf16.count))
        XCTAssertTrue(LoomCompletion.complete(insideRawString, cursor: insideRawString.utf16.count, data: data).items.isEmpty)
        let afterRawString = "Text(\"\"\"\n\"\"\" )\nVSt"
        XCTAssertTrue(LoomCompletion.complete(afterRawString, cursor: afterRawString.utf16.count, data: data).items.contains { $0.label == "VStack" })
    }
}
