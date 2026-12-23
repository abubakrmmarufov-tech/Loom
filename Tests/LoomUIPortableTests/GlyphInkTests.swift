import XCTest
@testable import LoomUI

final class GlyphInkTests: XCTestCase {
    private final class Font {}

    func testInkCombinesPositionedGlyphsAndCachesEmptyOnes() {
        let ink = LoomGlyphInk()
        let font = Font()
        var bounds: LoomGlyphInk.Bounds = (.infinity, .infinity, -.infinity, -.infinity)
        var measured: [UInt16] = []
        ink.include(font: font, count: 4, into: &bounds, read: { glyphs, positions in
            glyphs[0] = 4
            glyphs[1] = 7
            glyphs[2] = 4
            glyphs[3] = 7
            positions[0] = CGPoint(x: -3.5, y: 1)
            positions[1] = CGPoint(x: 100, y: 100)
            positions[2] = CGPoint(x: 5, y: -2)
            positions[3] = CGPoint(x: -100, y: -100)
        }, boundsOf: { glyph in
            measured.append(glyph)
            return glyph == 4 ? CGRect(x: -1, y: -2, width: 3.5, height: 7) : .zero
        })
        XCTAssertEqual(measured, [4, 7])
        XCTAssertEqual(bounds.minX, -4.5)
        XCTAssertEqual(bounds.minY, -4)
        XCTAssertEqual(bounds.maxX, 7.5)
        XCTAssertEqual(bounds.maxY, 6)
    }

    func testCollidingGlyphsAreReplacedPerFontAndPurgeForgetsBothFonts() {
        let ink = LoomGlyphInk()
        let first = Font(), second = Font()
        var measured: [UInt16] = []
        func width(_ font: Font, _ glyph: UInt16) -> CGFloat {
            var bounds: LoomGlyphInk.Bounds = (.infinity, .infinity, -.infinity, -.infinity)
            ink.include(font: font, count: 1, into: &bounds, read: { glyphs, positions in
                glyphs[0] = glyph
                positions[0] = .zero
            }, boundsOf: { id in
                measured.append(id)
                return CGRect(x: 0, y: 0, width: font === first ? CGFloat(id) : 9, height: 1)
            })
            return bounds.maxX
        }
        XCTAssertEqual(width(first, 1), 1)
        XCTAssertEqual(width(second, 1), 9)
        XCTAssertEqual(width(first, 257), 257)
        XCTAssertEqual(width(first, 1), 1)
        XCTAssertEqual(width(second, 1), 9)
        XCTAssertEqual(measured, [1, 1, 257, 1])
        ink.purge()
        XCTAssertEqual(width(first, 1), 1)
        XCTAssertEqual(width(second, 1), 9)
        XCTAssertEqual(measured, [1, 1, 257, 1, 1, 1])
    }
}
