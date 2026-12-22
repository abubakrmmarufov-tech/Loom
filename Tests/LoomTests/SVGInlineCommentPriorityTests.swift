import XCTest
@testable import LoomCompiler
import LoomCore

final class SVGInlineCommentPriorityTests: XCTestCase {
    func testCommentTextDoesNotBlockAStylesheetImportantDeclaration() throws {
        for style in [
            "/* hidden; fill:red!important; */ fill:green",
            "fill:green; /* open comment",
        ] {
            let source = "<svg viewBox='0 0 10 10'><style>.a { fill:blue!important }</style><rect class='a' width='1' height='1' style='\(style)'/></svg>"
            let result = try LoomSVG.compile(source)
            XCTAssertEqual(result.vector.content.nodes.first?.fill, .color(0x0000_ffff), style)
        }
    }

    func testARealInlineImportantDeclarationStillWins() throws {
        let source = "<svg viewBox='0 0 10 10'><style>.a { fill:blue!important }</style><rect class='a' width='1' height='1' style='fill /* comment */ :red!important /* comment */'/></svg>"
        let result = try LoomSVG.compile(source)
        XCTAssertEqual(result.vector.content.nodes.first?.fill, .color(0xff00_00ff))
    }
}
