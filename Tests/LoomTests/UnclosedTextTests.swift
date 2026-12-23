import LoomCore
import XCTest
@testable import LoomCompiler

final class UnclosedTextTests: XCTestCase {
    private func diagnostic(_ source: String) -> String {
        do {
            _ = try LoomCompiler.compile(source)
            return "compiled"
        } catch {
            return "\(error)"
        }
    }

    func testAMissingQuoteIsReportedInItsLine() {
        XCTAssertEqual(diagnostic("""
        state name = "Ann"
        VStack {
            Text("Hello)
            Text("World").color("#ff0000")
            Text("\\(name) is here").id("name")
        }
        """), "3:10: unterminated string")
        XCTAssertEqual(diagnostic("""
        VStack {
            Text(Hello")
            Text("World").id("world")
        }
        """), "2:15: unterminated string")
        XCTAssertEqual(diagnostic("""
        state people = [
            ["name": "Ann, "city": "Oslo"],
            ["name": "Bo", "city": "Rome"]
        ]
        Text("\\(count(people)) people")
        """), "2:21: expected ',' or ']'")
        XCTAssertEqual(diagnostic("""
        VStack {
            Text("One").id("one)
            Text("Two · \\("a" + "b")").id("two")
            Text("Three").id("three")
        }
        """), "2:20: unterminated string")
    }

    func testStringsThatSpanLinesStayValid() {
        XCTAssertEqual(diagnostic("Text(\"one\ntwo\")\nText(\"three\")"), "compiled")
        XCTAssertEqual(diagnostic("""
        Text("first line
        second line, it goes on
        and ends")
        VStack {
            Text("Hello)
            Text("World")
            Text("again").id("again")
        }
        """), "5:10: unterminated string")
        XCTAssertEqual(diagnostic("Text(\"one\ntwo\")\nText('three')"), "3:6: unexpected character '''")
    }

    func testAStringAtTheEndIsReportedWhereItStarts() {
        XCTAssertEqual(diagnostic("Text(\"One\")\nText(\"Two)\n"), "2:6: unterminated string")
        XCTAssertEqual(diagnostic("Text(\"One\")\nText(\"Two"), "2:6: unterminated string")
    }

    func testAMissingQuoteInAModuleIsReportedInItsLine() {
        XCTAssertThrowsError(try LoomCompiler.compile("import \"./rows.loom\"\nRow()", modules: { path, _ in
            LoomModuleSource(id: path, text: "component Row() {\n    Text(\"One)\n}\ncomponent Title() { Text(\"Two\") }")
        })) { error in
            XCTAssertEqual("\(error)", "2:10: unterminated string")
            XCTAssertEqual((error as? CompileError)?.file, "./rows.loom")
        }
    }

    func testAMissingCommentEndIsReportedAtTheComment() {
        XCTAssertEqual(diagnostic("""
        VStack {
            Text("One") /* the title
            Text("Two")
        }
        Text("Three")
        """), "2:17: unterminated comment")
        XCTAssertEqual(diagnostic("/* The title\nText(\"One\")"), "1:1: unterminated comment")
        XCTAssertEqual(diagnostic("VStack { Text(\"a\" }\n/* later"), "1:19: expected ',' or ')'")
    }

    func testACommentThatHidesTheRestIsReportedByTheCheck() throws {
        var warnings: [CompileError] = []
        _ = try LoomCompiler.compile("Text(\"One\")\n/* later\nText(\"Two\")", warnings: { warnings.append($0) })
        XCTAssertEqual(warnings.map(\.description), ["2:1: this /* has no */, so the rest of the document is a comment"])
        XCTAssertEqual(warnings.map(\.strict), [true])
        warnings = []
        _ = try LoomCompiler.compile("Text(\"One\") /* done */\n/* end **/", warnings: { warnings.append($0) })
        XCTAssertEqual(warnings.map(\.message), [])
    }
}
