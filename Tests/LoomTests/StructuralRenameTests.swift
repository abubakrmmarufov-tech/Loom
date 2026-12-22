import XCTest
import LoomCompiler
import LoomCore

final class StructuralRenameTests: XCTestCase {
    private func rename(_ child: String) throws -> String {
        let source = """
        state title = "Homepage"
        state item = ["title": "Settings"]
        VStack { Text(title); \(child) }
        """
        return try LoomElementSource.edit(source, ["op": "rename", "from": "title", "toName": "heading"])
    }

    func testRenameStateKeepsOptionalMemberInView() throws {
        let child = #"Text(item?.title ?? "Missing")"#
        let edited = try rename(child)
        let runtime = LoomRuntime(document: try LoomCompiler.compile(edited))
        XCTAssertEqual(runtime.root.children.map(\.style.text), ["Homepage", "Settings"])
        XCTAssertTrue(edited.contains("Text(heading)"))
    }

    func testRenameDistinguishesOptionalMembersFromStateInsideInterpolation() throws {
        let child = #"Text("Selected: \("\(item?.title)")")"#
        let edited = try rename(child)
        XCTAssertTrue(edited.contains(child))
        let runtime = LoomRuntime(document: try LoomCompiler.compile(edited))
        XCTAssertEqual(runtime.root.children.map(\.style.text), ["Homepage", "Selected: Settings"])
        XCTAssertThrowsError(try rename(#"Text("Selected: \("\(title)")")"#))
    }
}
