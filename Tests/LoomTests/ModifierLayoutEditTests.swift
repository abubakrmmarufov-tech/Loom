import XCTest
@testable import LoomCompiler

final class ModifierLayoutEditTests: XCTestCase {
    private let multiline = """
    VStack {
        Text("a").id("t")
            .font(.title)
            .color(.red)
            .padding(4)
        Text("b")
    }
    """

    private func edit(_ source: String, _ op: String, _ modifier: String, index: Int? = nil) throws -> String {
        var fields = ["op": op, "element": "t", "modifier": modifier]
        fields["index"] = index.map(String.init)
        let result = try LoomElementSource.edit(source, fields)
        _ = try LoomCompiler.compile(result)
        return result
    }

    func testRemovesAnyModifierOfAMultilineChain() throws {
        for line in [".font(.title)", ".color(.red)", ".padding(4)"] {
            let name = String(line.dropFirst().prefix { $0 != "(" })
            XCTAssertEqual(try edit(multiline, "removeModifier", name),
                           multiline.replacingOccurrences(of: "\n        " + line, with: ""), name)
        }
    }

    func testReordersToAndFromTheEndOfAMultilineChain() throws {
        let last = try edit(multiline, "reorderModifier", "padding", index: 1)
        XCTAssertTrue(last.contains("""
            Text("a").id("t")
                .padding(4)
                .font(.title)
                .color(.red)
            Text("b")
        """), last)
        let first = try edit(multiline, "reorderModifier", "font")
        XCTAssertTrue(first.contains("""
            Text("a").id("t")
                .color(.red)
                .padding(4)
                .font(.title)
            Text("b")
        """), first)
    }

    func testCommentsStayWithTheirModifier() throws {
        let source = """
        VStack { Text("a").id("t")
            .font(.title) // big
            // brand colour
            .color(.red) /* warm */
            .padding(4) }
        """
        XCTAssertEqual(try edit(source, "removeModifier", "font"), """
        VStack { Text("a").id("t")
            // brand colour
            .color(.red) /* warm */
            .padding(4) }
        """)
        XCTAssertEqual(try edit(source, "removeModifier", "color"), """
        VStack { Text("a").id("t")
            .font(.title) // big
            .padding(4) }
        """)
        XCTAssertEqual(try edit(source, "removeModifier", "padding"), """
        VStack { Text("a").id("t")
            .font(.title) // big
            // brand colour
            .color(.red) /* warm */ }
        """)
    }

    func testALineCommentNeverSwallowsTheCodeAfterIt() throws {
        let source = """
        VStack { Text("a").id("t")
            .font(.title) // big
            .padding(4) }
        """
        XCTAssertEqual(try edit(source, "removeModifier", "padding"), """
        VStack { Text("a").id("t")
            .font(.title) // big
         }
        """)
        XCTAssertEqual(try edit(source, "reorderModifier", "font"), """
        VStack { Text("a").id("t")
            .padding(4)
            .font(.title) // big
         }
        """)
        XCTAssertEqual(try edit("Text(\"a\").id(\"t\").font(.title) // big\n    .padding(4)", "reorderModifier", "id", index: 1),
                       "Text(\"a\").font(.title) // big\n    .id(\"t\")\n    .padding(4)")
    }

    func testCommentAfterTheLastModifier() throws {
        XCTAssertEqual(try edit("Text(\"a\").id(\"t\")\n    .font(.title)\n    .padding(4) // inset\n", "removeModifier", "padding"),
                       "Text(\"a\").id(\"t\")\n    .font(.title)\n")
        XCTAssertEqual(try edit("Text(\"a\").id(\"t\").padding(4) // label\n", "removeModifier", "padding"),
                       "Text(\"a\").id(\"t\") // label\n")
    }

    func testRemovesTheOnlyModifierOnItsOwnLine() throws {
        let source = "Text(\"a\")\n    .padding(4)\n"
        XCTAssertEqual(try LoomElementSource.edit(source, ["op": "removeModifier", "element": "@Text", "modifier": "padding"]), "Text(\"a\")\n")
    }

    func testCRLFAndSingleLineChains() throws {
        let crlf = multiline.replacingOccurrences(of: "\n", with: "\r\n")
        XCTAssertEqual(try edit(crlf, "removeModifier", "padding"), crlf.replacingOccurrences(of: "\r\n        .padding(4)", with: ""))
        XCTAssertEqual(try edit(#"Text("a").id("t").font(.title).padding(4)"#, "reorderModifier", "padding", index: 0),
                       #"Text("a").padding(4).id("t").font(.title)"#)
    }

    func testStructuralEditsPreserveCRLF() throws {
        let source = "VStack {\r\n    Text(\"a\").id(\"t\")\r\n    Text(\"b\").id(\"other\")\r\n}"
        let operations = [
            ["op": "wrap", "element": "t", "container": "HStack"],
            ["op": "move", "element": "other", "before": "t"],
            ["op": "extract", "element": "t", "component": "ExtractedLabel"],
        ]
        for operation in operations {
            let result = try LoomElementSource.edit(source, operation)
            XCTAssertFalse(result.contains("\n" as Character), result)
            _ = try LoomCompiler.compile(result)
        }

        let comment = "VStack { Text(\"a\").id(\"t\")\r\n    .font(.title) // big\r\n    .padding(4) }"
        XCTAssertEqual(try edit(comment, "removeModifier", "padding"), "VStack { Text(\"a\").id(\"t\")\r\n    .font(.title) // big\r\n }")
    }

    func testAddingStaysNextToTheChain() throws {
        XCTAssertEqual(try LoomElementSource.edit("Text(\"a\") // label", ["op": "addModifier", "element": "@Text", "value": "padding(4)"]), "Text(\"a\").padding(4) // label")
        XCTAssertThrowsError(try LoomElementSource.edit(multiline, ["op": "addModifier", "element": "t", "value": "padding(4) Text(\"c\")"]))
    }
}
