import LoomCore
import XCTest
@testable import LoomCompiler

final class LoopKeyCompletionTests: XCTestCase {
    private let declarations = """
    type Message { id: string, text: string }
    state messages: [Message] = []
    state message = "draft"
    state key = "text"

    """

    func testTheItemAndIndexAreKnownInTheKeyOfALoop() throws {
        for (use, label) in [
            ("VStack { for message in messages key mess§age.id { Text(message.text) } }", "message"),
            ("VStack { for message, place in messages key pla§ce { Text(message.text) } }", "place"),
            ("VStack { for message, place in slice(messages, 0, 9) id pla§ce { Text(message.text) } }", "place"),
            ("VStack { ForEach message in messages key message.te§xt { Text(message.text) } }", "text"),
            ("VStack { for message, place in messages key pla§", "place"),
        ] {
            let source = declarations + use
            let caret = (source as NSString).range(of: "§").location
            let items = LoomCompletion.complete(source.replacingOccurrences(of: "§", with: ""), cursor: caret, data: LoomCompletionData()).items
            XCTAssertEqual(items.first?.label, label, use)
        }

        let source = declarations + "VStack { for message in messages key message.id { Text(message.text) } }\nText(message)"
        let text = source as NSString
        let item = text.range(of: "message in")
        for (reference, declaration) in [("message.id", item.location), ("message.text", item.location), ("message)", text.range(of: "message =").location)] {
            let hover = try XCTUnwrap(LoomCompletion.documentation(source, at: text.range(of: reference, options: .backwards).location, data: LoomCompletionData()))
            XCTAssertEqual(hover.doc.sourceLocation, .document(NSRange(location: declaration, length: 7)), reference)
        }
    }

    func testTheItemIsUnknownInTheCollectionOfItsLoop() {
        for use in ["for entry in key {", "for entry in [key, message] {", "for entry in filter(messages, x => x.text != key) {"] {
            let source = declarations + "VStack { " + use + " Text(\"\") } }"
            let symbols = DocumentSymbols.scan(source)
            let collection = (source as NSString).range(of: "entry in ").location + 9
            let end = (source as NSString).range(of: " { Text").location
            XCTAssertFalse((collection...end).contains { offset in symbols.localsInScope(at: offset).contains { $0.name == "entry" } }, use)
        }
    }
}
