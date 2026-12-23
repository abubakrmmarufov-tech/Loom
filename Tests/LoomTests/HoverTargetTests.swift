import LoomCore
import XCTest
@testable import LoomCompiler

final class HoverTargetTests: XCTestCase {
    private let source = """
    enum Tab { all, unread }
    type Message { body: string, count: int }
    type Chat { title: string, message: Message, tab: Tab }
    state title = "Inbox"
    state unread = 3
    state spacing = 4
    state chat: Chat = ["title": "", "message": ["body": "", "count": 0], "tab": .unread]
    state rows = [["id": 1, "title": "One", "accent": "#ff0000"]]
    component Row(title: string, note = "") { Text(title) }
    VStack(spacing: 8) {
        for row in rows key row.id {
            Row(title: row.title)
            Text(row["title"]).color(row.accent).id("label")
        }
        for title in ["a"] { Text(title) }
        Text(chat.message.body + str(chat.message.count) + str(rows.count))
        Text(first(rows).title + rows[0].title + (rows[0]?.title ?? title))
    }
    """

    private func hover(_ context: String, _ word: String) -> (range: NSRange, doc: LoomDocEntry)? {
        let place = (source as NSString).range(of: context)
        let start = (source as NSString).range(of: word, range: place).location
        return LoomCompletion.documentation(source, at: start + 1, data: LoomCompletionData(colorTokens: ["accent"]))
    }

    func testFieldsNeverShowAStateOrModifierWithTheirName() throws {
        XCTAssertNoThrow(try LoomCompiler.compile(source))
        for (context, word) in [("Row(title: row.title)", "title)"), ("row.id {", "id"), ("row.accent", "accent"),
                                ("first(rows).title", "title"), ("rows[0].title", "title"), ("rows[0]?.title", "title")] {
            XCTAssertNil(hover(context, word), context)
        }
        XCTAssertEqual(hover("chat.message.body", "body")?.doc.signature, "body: string")
        XCTAssertEqual(hover("chat.message.count", "count")?.doc.signature, "count: int")
        XCTAssertEqual(hover("rows.count", "count")?.doc.kind, .stdlib)
        XCTAssertEqual(hover(#".id("label")"#, "id")?.doc.kind, .modifier)
        XCTAssertEqual(hover(#""tab": .unread"#, "unread")?.doc.kind, .enumCase)
    }

    func testLabelsAndDeclarationsShowTheirOwnEntry() throws {
        let label = try XCTUnwrap(hover("Row(title: row.title)", "title"))
        XCTAssertEqual(label.doc.signature, "title: string")
        XCTAssertEqual(label.doc.sourceLocation, .document((source as NSString).range(of: "Row")))
        XCTAssertEqual(hover("VStack(spacing: 8)", "spacing")?.doc.category, "VStack")
        XCTAssertNil(hover("type Chat { title: string", "title"))
        for (context, word) in [("Row(title: string", "title"), ("for title in", "title"), ("for row in", "row")] {
            let declaration = try XCTUnwrap(hover(context, word), context)
            XCTAssertEqual(declaration.doc.sourceLocation, .document(declaration.range), context)
        }
        XCTAssertEqual(hover("?? title", "title")?.doc.signature, "state title")
    }
}
