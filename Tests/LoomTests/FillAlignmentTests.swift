import LoomCompiler
import LoomCore
import XCTest

final class FillAlignmentTests: XCTestCase {
    private func size(_ modifiers: String) throws -> CGSize {
        let runtime = LoomRuntime(document: try LoomCompiler.compile("ZStack { HStack { Rect().frame(width: 40, height: 20) }\(modifiers) }"))
        LayoutEngine(measurer: FixedMeasurer()).layout(runtime.root, in: CGSize(width: 300, height: 100))
        let row = try XCTUnwrap(runtime.root.children.first)
        return CGSize(width: row.frame.width, height: row.frame.height)
    }

    func testFillingWithAnAlignmentStillFills() throws {
        XCTAssertEqual(try size(".fillWidth()"), CGSize(width: 300, height: 20))
        XCTAssertEqual(try size(".fillWidth(alignment: .leading)"), CGSize(width: 300, height: 20))
        XCTAssertEqual(try size(".fillHeight(alignment: .top)"), CGSize(width: 40, height: 100))
    }

    func testTheAlignmentIsKept() throws {
        let filled = try LoomCompiler.compile("ZStack { Text(\"Name\") }.fillWidth(alignment: .leading)")
        let written = try LoomCompiler.compile("ZStack { Text(\"Name\") }.frame(alignment: .leading).fillWidth()")
        XCTAssertEqual(filled.encoded(), written.encoded())
    }
}
