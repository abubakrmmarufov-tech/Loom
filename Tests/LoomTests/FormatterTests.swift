import XCTest
import LoomCompiler
import LoomCore

final class FormatterTests: XCTestCase {
    func testSpreadLinesKeepTheIndentOfTheirBrackets() {
        let source = """
        action add(item) {
        items = [
        ...items,
        item
        ]
        }
        """
        let expected = """
        action add(item) {
            items = [
                ...items,
                item
            ]
        }
        """
        XCTAssertEqual(LoomFormatter.format(source), expected)
    }

    func testFormattingPreservesOrdinaryMultilineStringValues() throws {
        let source = #"""
        VStack {
         Text("Control"); Text("Plain
          Café 👩🏽‍💻


         same indent")
         Text("Count: \(1 + 2)
           same café")
        }
        """#
        let expected = #"""
        VStack {
            Text("Control"); Text("Plain
          Café 👩🏽‍💻


         same indent")
            Text("Count: \(1 + 2)
           same café")
        }
        """#

        for lineEnding in ["\n", "\r\n"] {
            let original = source.replacingOccurrences(of: "Plain\n", with: "Plain   \n").replacingOccurrences(of: "\n", with: lineEnding)
            let formatted = LoomFormatter.format(original)
            let originalDocument = try LoomCompiler.compile(original)
            let formattedDocument = try LoomCompiler.compile(formatted)
            let before = LoomRuntime(document: originalDocument).root.children.map(\.style.text)
            let after = LoomRuntime(document: formattedDocument).root.children.map(\.style.text)
            XCTAssertEqual(before, [
                "Control",
                ["Plain   ", "  Café 👩🏽‍💻", "", "", " same indent"].joined(separator: lineEnding),
                ["Count: 3", "   same café"].joined(separator: lineEnding),
            ])
            XCTAssertEqual(after, before)
            XCTAssertTrue(formattedDocument.encoded() == originalDocument.encoded())
            let expectedSource = expected.replacingOccurrences(of: "Plain\n", with: "Plain   \n").replacingOccurrences(of: "\n", with: lineEnding)
            XCTAssertEqual(formatted, expectedSource)
            XCTAssertEqual(LoomFormatter.format(formatted), formatted)
        }
    }

    func testIndentationPreservesRepeatedMultilineStringsAndSourcePositions() {
        let source = #"""
        VStack {
         Text("""
          Café 👩🏽‍💻 (unchanged)
            café [indent]
          """)

         Text("""
         second verbatim
        """)
          // bracket in a comment [
         Text("Value \(3 + 2)")
        }
        """#
        let expected = #"""
        VStack {
            Text("""
          Café 👩🏽‍💻 (unchanged)
            café [indent]
          """)

            Text("""
         second verbatim
        """)
            // bracket in a comment [
            Text("Value \(3 + 2)")
        }
        """#
        XCTAssertTrue(LoomFormatter.format(source).utf8.elementsEqual(expected.utf8))

        let crlfSource = source.replacingOccurrences(of: "\n\n", with: "\n")
            .replacingOccurrences(of: "\n", with: "\r\n")
        let crlfExpected = expected.replacingOccurrences(of: "\n\n", with: "\n")
            .replacingOccurrences(of: "\n", with: "\r\n")
        XCTAssertTrue(LoomFormatter.format(crlfSource).utf8.elementsEqual(crlfExpected.utf8))
    }

    func testIndentationAfterLexerRecoveryIgnoresQuotedAndCommentedBrackets() {
        let lines = ["VStack {", "Text(\"Café 👋\") `", "HStack {", "Text(\"]}\") // {", "}", ".padding(4)", "}"]
        let expected = ["VStack {", "  Text(\"Café 👋\") `", "  HStack {", "    Text(\"]}\") // {", "  }", "    .padding(4)", "}"]
        for ending in ["\n", "\r\n"] {
            let formatted = LoomFormatter.format(lines.joined(separator: ending), indent: "  ")
            XCTAssertTrue(formatted.utf8.elementsEqual(expected.joined(separator: ending).utf8))
        }
    }

    func testFormattingKeepsCRLFAndCollapsesExtraBlankLines() throws {
        for ending in ["\r\n", "\n"] {
            let source = ["VStack {", " Text(\"one\")   ", " ", "\t", " Text(\"two\")  ", "}", "", ""].joined(separator: ending)
            let expected = ["VStack {", "    Text(\"one\")", "", "    Text(\"two\")", "}", ""].joined(separator: ending)
            let formatted = LoomFormatter.format(source)
            XCTAssertEqual(Array(formatted.utf8), Array(expected.utf8), ending.debugDescription)
            XCTAssertEqual(LoomFormatter.format(formatted), formatted)
            XCTAssertEqual(try LoomCompiler.compile(formatted).encoded(), try LoomCompiler.compile(source).encoded())
        }
    }
}
