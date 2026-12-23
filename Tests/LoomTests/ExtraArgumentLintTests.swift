import LoomCore
import XCTest
@testable import LoomCompiler

final class ExtraArgumentLintTests: XCTestCase {
    private func warnings(_ source: String) throws -> [CompileError] {
        var found: [CompileError] = []
        _ = try LoomCompiler.compile(source, warnings: { found.append($0) })
        return found
    }

    func testAnArgumentThatReplacesAnotherIsReported() throws {
        let found = try warnings("""
        state total = 5
        VStack {
            Text("Total:", total)
            Image("one", "two")
            VStack(8, 12) { Spacer() }
        }
        """)
        XCTAssertEqual(found.map { "\($0.line):\($0.column)" }, ["3:20", "4:18", "5:15"])
        XCTAssertTrue(found.allSatisfy(\.strict))
        XCTAssertTrue(found.first?.message.hasPrefix("Text takes one argument without a label") == true, "\(found)")
    }

    func testLabelsBindingsAndActionsAreNotExtraArguments() throws {
        XCTAssertEqual(try warnings("""
        state name = ""
        state on = true
        VStack(8, alignment: .leading) {
            TextField("Name", $name)
            Toggle("Sound", $on)
            Button("Save", action: { emit("save") })
            Text("a", color: "secondary")
        }
        """).map(\.message), [])
    }
}
