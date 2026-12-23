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

    func testLineCommentEndingInBlockTerminatorKeepsClosingBrace() throws {
        let source = "VStack { Text(\"a\").id(\"t\") // was /* bold */\n    .padding(4) }"
        XCTAssertEqual(try edit(source, "removeModifier", "padding"),
                       "VStack { Text(\"a\").id(\"t\") // was /* bold */\n }")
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

    func testArgumentsOfAnImportedComponentAreEditedInItsOwnList() throws {
        func change(_ call: String, _ fields: [String: String]) throws -> String {
            let header = "import kit from \"./kit.loom\"\n"
            let result = try LoomElementSource.edit(header + "VStack { \(call) }", fields.merging(["element": "@kit.Tile"]) { $1 })
            XCTAssertTrue(result.hasPrefix(header + "VStack { "), result)
            return String(result.dropFirst((header + "VStack { ").count).dropLast(2))
        }
        XCTAssertEqual(try change("kit.Tile(text: \"a\", size: 2)", ["op": "set", "parameter": "text", "value": "\"b\""]), "kit.Tile(text: \"b\", size: 2)")
        XCTAssertEqual(try change("kit.Tile(text: \"a\", size: 2)", ["op": "remove", "parameter": "text"]), "kit.Tile(size: 2)")
        XCTAssertEqual(try change("kit.Tile", ["op": "set", "parameter": "text", "value": "\"b\""]), "kit.Tile(text: \"b\")")
        XCTAssertEqual(try change("kit.Tile().padding(4)", ["op": "set", "parameter": "0", "modifier": "padding", "value": "8"]), "kit.Tile().padding(8)")
    }

    func testMovedAndWrappedViewsAreIndentedAlikeWithCRLF() throws {
        let source = "VStack {\n    HStack {\n        VStack {\n            Text(\"a\")\n\n            Text(\"\"\"\n  raw\n\"\"\")\n        }.id(\"m\")\n    }\n    Text(\"end\").id(\"e\")\n}\n"
        let wide = source.replacingOccurrences(of: "\n", with: "\r\n")
        let operations = [
            ["op": "wrap", "element": "m", "container": "ZStack"],
            ["op": "move", "element": "m", "before": "e"],
            ["op": "extract", "element": "m", "component": "Middle"],
        ]
        for operation in operations {
            let expected = try LoomElementSource.edit(source, operation).replacingOccurrences(of: "\n", with: "\r\n")
            XCTAssertEqual(try LoomElementSource.edit(wide, operation), expected)
        }
    }

    func testExtractingKeepsOtherViewsOfTheDocument() throws {
        let source = "VStack { Divider(); if true { Text(\"a\").id(\"t\") } }"
        for name in ["Divider", "Text"] {
            XCTAssertThrowsError(try LoomElementSource.edit(source, ["op": "extract", "element": "t", "component": name]))
        }
        let result = try LoomElementSource.edit(source, ["op": "extract", "element": "t", "component": "Badge"])
        XCTAssertEqual(try LoomCompiler.compile(result), try LoomCompiler.compile(source))
    }

    func testExtractedComponentReceivesTheNamesOfItsSurroundings() throws {
        let documents = [
            ("VStack { let size = 4 Text(\"a\").frame(width: size, height: size).id(\"t\") }", "Part(size: size)"),
            ("VStack { inline for item, i in [[\"name\": \"a\"]] { Text(\"\\(i) \\(item.name)\").id(\"t\") } }", "Part(item: item, i: i)"),
            ("VStack { for item in [\"a\", \"b\"] key item { let size = 4 let gap = 2 Text(item).padding(size).id(\"t\") } }", "Part(item: item, size: size)"),
            ("component Rows() { VStack { slot row(1) } }\nRows { slot row(value) { Text(str(value)).id(\"t\") } }", "Part(value: value)"),
            ("Card(title: \"a\")\ncomponent Card(title, note = \"\") { VStack { Text(title).id(\"t\") } }", "Part(title: title)"),
            ("state size = 1\nVStack { let size = 4 Text(\"a\").padding(size).onTap { emit(\"tap\") }.id(\"t\") }", "Part(size: size)"),
            ("Card { Text(\"a\") }\ncomponent Card() { ZStack { VStack { content }.id(\"t\") } }", "Part() { content }"),
        ]
        for (source, call) in documents {
            let result = try LoomElementSource.edit(source, ["op": "extract", "element": "t", "component": "Part"])
            XCTAssertTrue(result.contains(call), result)
            XCTAssertEqual(try LoomCompiler.compile(result), try LoomCompiler.compile(source), result)
        }
    }

    func testSettingAnActionReplacesItsBlock() throws {
        let block = "{ if ready { emit(\"old\") } }", action = "{ emit(\"new\") }"
        for (view, parameter, modifier) in [
            ("Text(\"a\").onTap BLOCK.id(\"t\")", "0", "onTap"),
            ("Text(\"a\").id(\"t\").onTap(exclusive: true) BLOCK", "1", "onTap"),
            ("Text(\"a\").id(\"t\").onChange(of: ready) BLOCK", "1", "onChange"),
            ("Button(\"Go\") BLOCK.id(\"t\")", "1", nil),
        ] as [(String, String, String?)] {
            var fields = ["op": "set", "element": "t", "parameter": parameter, "value": action]
            fields["modifier"] = modifier
            let header = "state ready = true\n"
            let result = try LoomElementSource.edit(header + view.replacingOccurrences(of: "BLOCK", with: block), fields)
            XCTAssertEqual(result, header + view.replacingOccurrences(of: "BLOCK", with: action))
            _ = try LoomCompiler.compile(result)
        }
        XCTAssertEqual(try LoomElementSource.edit("Button { Text(\"Go\") }.id(\"t\")", ["op": "set", "element": "t", "parameter": "exclusive", "value": "true"]),
                       "Button(exclusive: true) { Text(\"Go\") }.id(\"t\")")
        XCTAssertEqual(try LoomElementSource.edit("VStack() { Text(\"a\") }.id(\"t\")", ["op": "set", "element": "t", "parameter": "0", "value": "4"]),
                       "VStack(4) { Text(\"a\") }.id(\"t\")")
        XCTAssertEqual(try LoomElementSource.edit("Text(\"a\").id(\"t\").onTap { emit(\"tap\") }", ["op": "set", "element": "t", "modifier": "onTap", "parameter": "0", "value": "max(3, 4)"]),
                       "Text(\"a\").id(\"t\").onTap(max(3, 4)) { emit(\"tap\") }")
    }

    func testUnwrappingKeepsTheCommentsOfTheContainer() throws {
        let source = """
        VStack {
            HStack { // the header
                // shown in bold
                Text("a")
                    .bold() // for now
            }.id("t")
            Divider()
        }
        """
        XCTAssertEqual(try LoomElementSource.edit(source, ["op": "unwrap", "element": "t"]), """
        VStack {
            // the header
            // shown in bold
            Text("a")
                .bold() // for now
            Divider()
        }
        """)
        XCTAssertEqual(try LoomElementSource.edit("HStack { VStack { Text(\"a\") // label\n}.id(\"t\"); Divider() }", ["op": "unwrap", "element": "t"]),
                       "HStack { Text(\"a\") // label\n; Divider() }")
    }

    func testAddingStaysNextToTheChain() throws {
        XCTAssertEqual(try LoomElementSource.edit("Text(\"a\") // label", ["op": "addModifier", "element": "@Text", "value": "padding(4)"]), "Text(\"a\").padding(4) // label")
        XCTAssertThrowsError(try LoomElementSource.edit(multiline, ["op": "addModifier", "element": "t", "value": "padding(4) Text(\"c\")"]))
    }
}
