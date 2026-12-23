import LoomCore
import XCTest
@testable import LoomCompiler

final class ValueLintTests: XCTestCase {
    private func warnings(_ source: String) throws -> [CompileError] {
        var found: [CompileError] = []
        _ = try LoomCompiler.compile("state wide = true\n" + source, warnings: { found.append($0) })
        return found
    }

    func testValuesThatAPropertyCannotReadAreReported() throws {
        let cases = [
            ("Text(\"a\").padding(.horizontal)", 19, ".padding needs a number, so .horizontal has no effect; write .padding(horizontal: 16)"),
            ("Text(\"a\").cornerRadius(.infinity)", 24, ".cornerRadius needs a number, so .infinity has no effect"),
            ("Text(\"a\").opacity(wide ? \"half\" : 1)", 19, ".opacity needs a number, so \"half\" has no effect"),
            ("Text(\"a\").frame(maxWidth: .infinty)", 17, ".frame needs a number or .infinity, so .infinty has no effect"),
            ("Text(\"a\").font(.system(size: 14, weight: .bold))", 16, ".font takes a style such as .title, or size: and weight: as in .font(size: 14, weight: .bold), so .system(…) has no effect"),
            ("Text(\"a\").transition(.move(edge: \"top\"))", 22, ".transition takes a name such as .fade or .slide, so .move(…) has no effect"),
            ("VStack(spacing: .large) { Spacer() }", 8, "spacing: needs a number, so .large has no effect"),
            ("VStack(alignment: .leadin) { Spacer() }", 8, "alignment: needs an alignment such as .leading, .center or .topTrailing, so .leadin centres the content"),
        ]
        for (view, column, message) in cases {
            let found = try warnings(view)
            XCTAssertEqual(found.map(\.description), ["2:\(column): \(message)"], view)
            XCTAssertTrue(found.allSatisfy(\.strict), view)
        }
    }

    func testValuesThatWorkAreNotReported() throws {
        for view in [
            "Text(\"a\").padding(12).padding(h: wide ? 8 : 4).padding(\"6\").margin(nil)",
            "Text(\"a\").frame(width: \"50%\", height: 20).frame(maxWidth: .infinity, minHeight: \"fill\")",
            "Text(\"a\").font(.title).font(15).font(size: 14, weight: .bold)",
            "Text(\"a\").transition(\"grow|shrink\").transition(.fade)",
            "HStack(spacing: 8, alignment: .firstBaseline) { Text(\"a\").alignSelf(.bottom) }",
            "ZStack(alignment: .topLeading) { Text(\"a\") }.align(\"bottomTrailing\")",
            "component Box(gap) { VStack(spacing: gap) { Spacer() } }\nBox(gap: .large)",
        ] {
            XCTAssertEqual(try warnings(view).map(\.message), [], view)
        }
    }
}
