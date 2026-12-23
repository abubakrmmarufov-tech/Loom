import LoomCore
import XCTest
@testable import LoomCompiler

final class ActionBlockCompletionTests: XCTestCase {
    private func scope(_ marked: String) -> DocumentSymbols.CursorScope {
        let caret = (marked as NSString).range(of: "§").location
        return DocumentSymbols.scan(marked.replacingOccurrences(of: "§", with: "")).scope(at: caret)
    }

    func testEveryModifierWithActionsOpensAnActionBlock() {
        for name in Codegen.actionModifierNames + ["onMove"] {
            XCTAssertEqual(scope("Text(\"\").\(name) { § }"), .action, name)
            XCTAssertEqual(scope("Text(\"\").\(name)(1) { § }"), .action, name)
        }
        XCTAssertEqual(scope("Text(\"\").overlay { § }"), .view)
    }

    func testBlocksPassedAsArgumentsAreActions() throws {
        for call in [#"Button("a", action: { § })"#, #"Text("a", onTap: { if true { § } })"#, "Text(\"\").onTap({ § })",
                     "Text(\"\").reveal(trailing: [[\"id\": \"a\"]], { § })", "Toggle(value: true, onChange: { § })"] {
            XCTAssertNoThrow(try LoomCompiler.compile(call.replacingOccurrences(of: "§", with: #"emit("a")"#)), call)
            XCTAssertEqual(scope(call), .action, call)
        }
        XCTAssertEqual(scope("state item = [\"id\": 1]\nText(str({ ...item, done: § }))"), .topLevel)
        XCTAssertEqual(scope("Text(str(1))\nVStack(spacing: 4) { § }"), .view)

        let source = #"Button("a", action: { em"#
        let completion = LoomCompletion.complete(source + " })", cursor: source.utf16.count, data: LoomCompletionData())
        XCTAssertEqual(completion.items.first?.label, "emit")
    }
}
