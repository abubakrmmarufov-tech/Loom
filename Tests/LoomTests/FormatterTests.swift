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

    func testBracketsOpenedOnOneLineIndentOnce() {
        let source = """
        func rows() = groups([
        [1, 2],
        filter([
        3
        ], item => item != nil)
        ], {
        gap: 4
        })
        """
        let expected = """
        func rows() = groups([
            [1, 2],
            filter([
                3
            ], item => item != nil)
        ], {
            gap: 4
        })
        """
        XCTAssertEqual(LoomFormatter.format(source), expected)
    }

    func testBlocksAreIndentedFromTheLineThatOpensThem() {
        let formatted = """
        VStack {
            Text("Save")
                .color(isDone ?
                    .green :
                    .red)
                .onTap {
                    count += 1
                    emit("save", count)
                    // the host answers later
                }
                // as wide as the title
                .padding(4)
            Physics(fields: [
                .gravity(center: [200, 75]),
                .wind(center: [65, 100])
            ])
            Row(title: "One",
                value: user
                    ?.name) {
                Text("Two")
            }
            join(["a", "b"], [
                "c"
            ])
        }
        """
        let flat = formatted.split(separator: "\n").map { $0.drop { $0 == " " } }.joined(separator: "\n")
        XCTAssertEqual(LoomFormatter.format(flat), formatted)
        XCTAssertEqual(LoomFormatter.format(formatted), formatted)
    }

    func testWrappedExpressionsAreIndentedOnce() {
        let formatted = """
        func width(kind) =
            kind == "wide" ? 320
            : kind == "narrow" ? 160
            : 240
        on add(item) {
            if isReady &&
                item.price > 0 {
                items = items
                    + [item]
            }
            total +=
                price({
                    ...item,
                    count: 1
                })
        }
        VStack {
            let isReady = count(items) > 1 &&
                // set by the host
                isLoaded &&
                !isBusy
            let names = map(items, item =>
                item.name)
            Text(isReady
                ? "ready"
                : "loading")
        }
        """
        let flat = formatted.split(separator: "\n").map { $0.drop { $0 == " " } }.joined(separator: "\n")
        XCTAssertEqual(LoomFormatter.format(flat), formatted)
        XCTAssertEqual(LoomFormatter.format(formatted), formatted)
        XCTAssertEqual(LoomFormatter.format("on a { x =\n1 } on b {\ny = 2\n}"), "on a { x =\n        1 } on b {\n    y = 2\n}")
    }

    func testBlockCommentsMoveAsAWhole() {
        let source = """
        VStack {
          /*
          HStack {
              Text("old")
                  .bold()


              Text("older")
          }
          */
          Text("new") /* first
                         second */
          Text("newest") /*
        Text("outdented")
              */
        }
        """
        let expected = """
        VStack {
            /*
            HStack {
                Text("old")
                    .bold()


                Text("older")
            }
            */
            Text("new") /* first
                           second */
            Text("newest") /*
        Text("outdented")
              */
        }
        """
        for ending in ["\n", "\r\n"] {
            let formatted = LoomFormatter.format(source.replacingOccurrences(of: "\n", with: ending))
            XCTAssertEqual(formatted, expected.replacingOccurrences(of: "\n", with: ending))
            XCTAssertEqual(LoomFormatter.format(formatted), formatted)
        }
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

    func testFormattingKeepsMultilineStringsAfterAnUnexpectedCharacter() {
        let strings = ["Text(\"\"\"", "      <svg>", "", "", "    {  ", "\"\"\")", "Text(\"first", "      second\")"]
        for ending in ["\n", "\r\n"] {
            let source = (["VStack {", "Text(\"Café\") #"] + strings + ["Spacer()", "}"]).joined(separator: ending)
            let expected = ["VStack {", "    Text(\"Café\") #", "    Text(\"\"\"", "      <svg>", "", "", "    {  ", "\"\"\")",
                            "    Text(\"first", "      second\")", "    Spacer()", "}"].joined(separator: ending)
            let formatted = LoomFormatter.format(source)
            XCTAssertEqual(formatted, expected)
            XCTAssertEqual(LoomFormatter.format(formatted), formatted)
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
