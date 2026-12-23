import LoomCore
import XCTest
@testable import LoomCompiler

final class LostContentLintTests: XCTestCase {
    private func warnings(_ source: String, modules: LoomModuleResolver? = nil) throws -> [CompileError] {
        var found: [CompileError] = []
        _ = try LoomCompiler.compile(source, modules: modules, warnings: { found.append($0) })
        return found
    }

    func testViewsGivenToAComponentWithoutContentAreReported() throws {
        let source = """
        component Card(title) { VStack { Text(title) } }
        VStack {
            Card(title: "One")
            Card(title: "Two") {
                Text("Details")
            }
        }
        """
        let found = try warnings(source)
        XCTAssertEqual(found.map(\.line), [4])
        XCTAssertTrue(found.first?.message.hasPrefix("Card has no `content`") == true, "\(found)")
        XCTAssertTrue(found.first?.strict == true)
    }

    func testAComponentUsedTwiceReportsItsCallOnce() throws {
        XCTAssertEqual(try warnings("""
        component Card(title) { VStack { Text(title) } }
        component Pair(title) { HStack { Card(title: title) { Spacer() } } }
        VStack { Pair(title: "One"); Pair(title: "Two") }
        """).map(\.line), [2])
    }

    func testContentThatIsShownOrOnlyPassedOnIsNotReported() throws {
        for source in [
            "component Card(title) { VStack { Text(title); content } }\nCard(title: \"One\") { Text(\"Details\") }",
            "component Card(title, open = false) { VStack { Text(title); if open { content } } }\nCard(title: \"One\") { Text(\"Details\") }",
            "component Card(title) { VStack { Text(title); slot footer { content } } }\nCard(title: \"One\") { slot footer { Text(\"End\") }; Text(\"Details\") }",
            "component Card(title) { VStack { Text(title) } }\ncomponent Row(title) { Card(title: title) { content } }\nRow(title: \"One\")",
        ] {
            XCTAssertEqual(try warnings(source).map(\.message), [], source)
        }
    }

    func testAModuleReportsItsOwnFile() throws {
        let found = try warnings("import \"./cards.loom\"\nPair()", modules: { path, _ in
            LoomModuleSource(id: path, text: "component Card() { Text(\"One\") }\ncomponent Pair() {\n    Card() { Text(\"Two\") }\n}")
        })
        XCTAssertEqual(found.map { "\($0.file ?? ""):\($0.line)" }, ["./cards.loom:3"])
    }
}
