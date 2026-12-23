import LoomCore
import XCTest
@testable import LoomCompiler

final class EnumValueCompletionTests: XCTestCase {
    private func labels(_ marked: String) -> [String] {
        let caret = (marked as NSString).range(of: "§").location
        let data = LoomCompletionData(colorTokens: ["accent", "text"])
        return LoomCompletion.complete(marked.replacingOccurrences(of: "§", with: ""), cursor: caret, data: data).items.map(\.label)
    }

    func testCasesAreOfferedWhereverAnEnumIsExpected() {
        let declarations = """
        enum Tab { all, unread, folder(string) }
        enum Size { small, large }
        type Chat { tab: Tab, title: string }
        state tab: Tab = .all
        state title: Size = .small
        state chat: Chat = ["tab": .all, "title": ""]
        component Row(tab: Tab, title = "") { Text(title) }
        func pick(tab: Tab, fallback: Tab?) -> Tab = tab

        """
        for use in [
            #"Button("Unread") { tab = .§ }"#,
            #"Button("Unread") { chat.tab = .§all }"#,
            #"Button("Unread") { tab = tab == Tab.all ? .§ }"#,
            #"Button("Unread") { tab = tab == Tab.all ? Tab.unread : .§ }"#,
            #"Button("Unread") { tab = tab == Tab.all ? tab == Tab.unread ? .§ }"#,
            #"Button("Unread") { chat = ["tab": .§, "title": ""] }"#,
            "Row(tab: .§)",
            #"Row(title: "Unread", tab: .§all)"#,
            "Text(pick(.§, nil))",
            "Text(pick(tab, .§))",
            #"VStack { if chat.tab == .§ { Text("") } }"#,
            #"Text("").color(chat.tab != .§all ? .accent : .text)"#,
            "VStack {\n    let size: Size = chat.tab == .§all ? .small : .large\n}",
            #"Button("Unread") { tab = .§"#,
        ] {
            XCTAssertEqual(labels(declarations + use), ["all", "unread"], use)
        }
        XCTAssertEqual(labels(declarations + "Row(tab: .un§)"), ["unread"])
        XCTAssertEqual(labels(declarations + #"Text("").color(.§)"#), ["accent", "text"])
        XCTAssertEqual(labels(declarations + "Text(chat.title == .§ ? \"\" : \"\")").prefix(2), ["accent", "text"])
    }
}
