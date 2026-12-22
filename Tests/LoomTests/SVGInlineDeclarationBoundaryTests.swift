import XCTest
@testable import LoomCompiler
import LoomCore

final class SVGInlineDeclarationBoundaryTests: XCTestCase {
    func testSemicolonsInsideInlineValuesDoNotCreateDeclarations() throws {
        for style in [
            "font-family:'x;fill:red!important;y';stroke:blue",
            "background-image:url(data:image/svg+xml;fill:red!important;y);stroke:blue",
        ] {
            let svg = """
            <svg viewBox="0 0 10 10"><rect width="1" height="1" fill="green" style="\(style)"/></svg>
            """
            let node = try XCTUnwrap(LoomSVG.compile(svg).vector.content.nodes.first)
            XCTAssertEqual(node.fill, .color(0x0080_00ff), style)
            XCTAssertEqual(node.stroke, .color(0x0000_ffff), style)
        }
    }

    func testQuotedTextCannotBlockStylesheetImportantDeclarations() throws {
        let svg = """
        <svg viewBox="0 0 10 10"><style>.a { fill:blue!important }</style>
          <rect class="a" width="1" height="1" style="font-family:'x;fill:red!important;y';fill:green"/>
        </svg>
        """
        let node = try XCTUnwrap(LoomSVG.compile(svg).vector.content.nodes.first)
        XCTAssertEqual(node.fill, .color(0x0000_ffff))
    }

    func testRealDeclarationsAfterQuotesAndMalformedValues() throws {
        let valid = """
        <svg viewBox="0 0 10 10"><style>.a { fill:blue!important }</style>
          <rect class="a" width="1" height="1" style="font-family:'x;fill:red;y';fill:rgb(0,128,0)!important;stroke:blue"/>
        </svg>
        """
        let validNode = try XCTUnwrap(LoomSVG.compile(valid).vector.content.nodes.first)
        XCTAssertEqual(validNode.fill, .color(0x0080_00ff))
        XCTAssertEqual(validNode.stroke, .color(0x0000_ffff))

        let malformed = """
        <svg viewBox="0 0 10 10"><rect width="1" height="1" fill="green" style="font-family:'x;fill:red!important;y"/></svg>
        """
        let malformedNode = try XCTUnwrap(LoomSVG.compile(malformed).vector.content.nodes.first)
        XCTAssertEqual(malformedNode.fill, .color(0x0080_00ff))

        let styledMalformed = """
        <svg viewBox="0 0 10 10"><style>.a { fill:blue!important }</style>
          <rect class="a" width="1" height="1" fill="green" style="font-family:'x;fill:red!important;y"/>
        </svg>
        """
        let styledNode = try XCTUnwrap(LoomSVG.compile(styledMalformed).vector.content.nodes.first)
        XCTAssertEqual(styledNode.fill, .color(0x0000_ffff))
    }
}
