@testable import LoomDesktop
import XCTest

final class TextSelectionTests: XCTestCase {
    private func piece(_ text: String, _ offset: Int, _ unit: TextSelection.Unit) -> String {
        String(decoding: Array(text.utf8)[TextSelection.span(text, offset, unit)], as: UTF8.self)
    }

    func testUnitsKeepWholeCharacters() {
        XCTAssertEqual(piece("Héllo wörld_1!", 2, .word), "Héllo")
        XCTAssertEqual(piece("Héllo wörld_1!", 8, .word), "wörld_1")
        XCTAssertEqual(piece("Héllo wörld_1!", 15, .word), "!")
        XCTAssertEqual(piece("a 👩‍👧 b", 5, .word), "👩‍👧")
        XCTAssertEqual(piece("one\ntwo three\nfour", 6, .paragraph), "two three")
        XCTAssertEqual(piece("one\ntwo", 0, .whole), "one\ntwo")
        XCTAssertEqual(TextSelection.span("é", 1, .character), 0..<0)
        for unit in [TextSelection.Unit.character, .word, .paragraph, .whole] { XCTAssertEqual(TextSelection.span("", 4, unit), 0..<0) }
    }
}
