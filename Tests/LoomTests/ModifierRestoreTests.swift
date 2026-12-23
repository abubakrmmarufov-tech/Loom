import XCTest
import LoomCompiler
import LoomCore

final class ModifierRestoreTests: XCTestCase {
    private func restore(_ property: String, in current: String, from prior: String) throws -> String {
        try LoomElementSource.edit(current, ["op": "restore", "element": "t", "property": property, "prior": prior])
    }

    func testRestoredPaddingKeepsTheCurrentTopOverride() throws {
        let prior = #"Rect().id("t").padding(4).paddingTop(12)"#
        let current = #"Rect().id("t").paddingTop(20)"#
        let restored = try restore("padding", in: current, from: prior)
        let padding = LoomRuntime(document: try LoomCompiler.compile(restored)).root.style.padding
        XCTAssertEqual(padding.top, 20, restored)
        XCTAssertEqual(padding.bottom, 4, restored)
    }

    func testRestoreUsesTheNextSurvivingModifierAfterOtherEdits() throws {
        let prior = #"Text("Old").id("t").padding(4).color(.red).paddingTop(12)"#
        let current = #"Text("New").font(.title).id("t").opacity(0.5).paddingTop(20)"#
        XCTAssertEqual(try restore("padding", in: current, from: prior),
                       #"Text("New").font(.title).id("t").opacity(0.5).padding(4).paddingTop(20)"#)
    }

    func testRemoveAndRestoreBetweenRepeatedModifiersKeepsTheirLines() throws {
        let prior = """
        Text("🍓").id("t")
            .frame(width: 80)
            .padding(4)
            .frame(height: 30)
        """
        let current = try LoomElementSource.edit(prior, ["op": "removeModifier", "element": "t", "modifier": "padding"])
        XCTAssertEqual(try restore("padding", in: current, from: prior), prior)
    }

    func testRestoringALineCommentKeepsTheFollowingModifierActive() throws {
        let prior = "Rect().id(\"t\").padding(4) // inset\r\n    .paddingTop(12)\r\n"
        let current = "Rect().id(\"t\").paddingTop(20)\r\n"
        let restored = try restore("padding", in: current, from: prior)
        XCTAssertEqual(restored, prior.replacingOccurrences(of: "12", with: "20"))
    }

    func testRestoringAModifierKeepsTheCommentOfTheNextOne() throws {
        let current = """
        Text("a").id("t")
            .padding(8)
            // brand colour
            .color(.red)
        """
        let prior = """
        Text("a").id("t")
            .padding(4) // inset
            .color(.red)
        """
        XCTAssertEqual(try restore("padding", in: current, from: prior), """
        Text("a").id("t")
            .padding(4) // inset
            // brand colour
            .color(.red)
        """)
        XCTAssertEqual(try restore("padding", in: current, from: "Text(\"a\").id(\"t\").color(.red)"), """
        Text("a").id("t")
            // brand colour
            .color(.red)
        """)
        XCTAssertEqual(try restore("padding", in: "HStack { Text(\"a\").id(\"t\").padding(8) }", from: prior), """
        HStack { Text("a").id("t")
            .padding(4) // inset
         }
        """)
    }

    func testRestoredLinesFollowTheViewToItsNewDepth() throws {
        let prior = """
        VStack {
            HStack {
                Text(\"\"\"
          raw
        \"\"\")
            }
            .id("t")
            .onTap {
                emit("tap")
            }
        }
        """
        let deeper = try LoomElementSource.edit(prior, ["op": "wrap", "element": "t", "container": "ZStack"])
        let changed = deeper.replacingOccurrences(of: "raw", with: "new").replacingOccurrences(of: "tap", with: "press")
        let untapped = try LoomElementSource.edit(deeper, ["op": "removeModifier", "element": "t", "modifier": "onTap"])
        XCTAssertEqual(try LoomElementSource.edit(changed, ["op": "restore", "element": "t", "prior": prior]), deeper)
        XCTAssertEqual(try restore("onTap", in: changed, from: prior), deeper.replacingOccurrences(of: "raw", with: "new"))
        XCTAssertEqual(try restore("content", in: changed, from: prior), deeper.replacingOccurrences(of: "tap", with: "press"))
        XCTAssertEqual(try restore("onTap", in: untapped, from: prior), deeper)
    }

    func testRestoreKeepsAmbiguousPropertiesAnError() {
        let once = #"Rect().id("t").padding(4)"#
        let twice = once + ".padding(6)"
        XCTAssertThrowsError(try restore("padding", in: #"Rect().id("t")"#, from: twice))
        XCTAssertThrowsError(try restore("padding", in: twice, from: once))
    }
}
