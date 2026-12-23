import LoomCore
import XCTest
@testable import LoomCompiler

final class MemberCompletionCaretTests: XCTestCase {
    func testFieldsAreOfferedWithTheCaretInsideAName() {
        let declarations = """
        type Message { body: string, bodySize: int, tags: [string] }
        type Chat { message: Message }
        state chat: Chat = ["message": ["body": "", "bodySize": 0, "tags": []]]
        state chats: [Chat] = []

        """
        var data = LoomCompletionData()
        data.enableDocumentSymbolCaching()
        for (use, fields) in [
            (#"VStack { if chat.message.bo§dy == "" { Text("") } }"#, ["body", "bodySize"]),
            (#"VStack { if chat.message.§body == "" { Text("") } }"#, ["body", "bodySize", "tags"]),
            (#"VStack { if chat.message.body§ == "" { Text("") } }"#, ["body", "bodySize"]),
            ("VStack { for tag in chat.message.ta§gs key tag { Text(tag) } }", ["tags"]),
            ("VStack { for chat in slice(sortBy(chats, x => x.message.bo§dy), 0, 9) { Text(chat.message.body) } }", ["body", "bodySize"]),
            ("Text(chat.message.bo§dy)", ["body", "bodySize"]),
        ] {
            let source = declarations + use
            let caret = (source as NSString).range(of: "§").location
            let completion = LoomCompletion.complete(source.replacingOccurrences(of: "§", with: ""), cursor: caret, data: data)
            XCTAssertEqual(completion.items.map(\.label), fields, use)
            XCTAssertEqual(Set(completion.items.map(\.kind)), [.field], use)
        }
    }
}
