import AppKit
import CoreText
import XCTest
@testable import LoomCore
@testable import LoomUI

final class CaptionGeometryTests: XCTestCase {
    func testFinalLineReservationPreservesFitAndOnlyTruncatesFinalLine() {
        let font = NSFont.systemFont(ofSize: 13)
        func content(_ value: String) -> NSAttributedString {
            NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: NSColor.white])
        }
        let fitting = TextSystem.shapeAttributedParagraph(content("First line\nSecond"), width: 100, lineLimit: 2, truncationReserve: 75)
        XCTAssertFalse(fitting.truncated)
        XCTAssertEqual(fitting.lines.count, 2)
        XCTAssertGreaterThan(fitting.lines[1].frame.width, 25)
        let long = content("First line\nSecond line has enough words for the ending to overflow the maximum width.")
        let full = TextSystem.shapeAttributedParagraph(long, width: 100, lineLimit: 2)
        let reserved = TextSystem.shapeAttributedParagraph(long, width: 100, lineLimit: 2, truncationReserve: 35)
        XCTAssertTrue(full.truncated)
        XCTAssertTrue(reserved.truncated)
        XCTAssertEqual(full.lines[0].frame, reserved.lines[0].frame)
        XCTAssertEqual(full.lines[0].range, reserved.lines[0].range)
        XCTAssertGreaterThan(full.lines[1].frame.width, reserved.lines[1].frame.width)
        XCTAssertLessThanOrEqual(reserved.lines[1].frame.width, 65)
    }

    func testOptedInLeadingCutoutReservesOnlyIntersectingLines() throws {
        let font = NSFont.systemFont(ofSize: 13)
        let text = NSAttributedString(string: "one two three four five six seven eight nine ten", attributes: [.font: font])
        let standard = TextSystem.shapeAttributedParagraph(text, width: 125)
        let noCutout = TextSystem.shapeAttributedParagraph(text, width: 125, topLeadingCutout: nil)
        XCTAssertEqual(noCutout.size, standard.size)
        XCTAssertEqual(noCutout.lines.map(\.range), standard.lines.map(\.range))
        XCTAssertEqual(noCutout.lines.map(\.frame), standard.lines.map(\.frame))

        let reserve = CGSize(width: 72, height: 20)
        let shaped = TextSystem.shapeAttributedParagraph(text, width: 125, topLeadingCutout: reserve)
        let first = try XCTUnwrap(shaped.lines.first)
        XCTAssertEqual(first.frame.minX, reserve.width)
        XCTAssertEqual(first.frame.minY, standard.lines.first?.frame.minY)
        XCTAssertLessThan(first.range.length, try XCTUnwrap(standard.lines.first).range.length)
        XCTAssertTrue(shaped.lines.dropFirst().allSatisfy { $0.frame.minX == 0 })
        XCTAssertGreaterThanOrEqual(shaped.size.width, first.frame.maxX)
        XCTAssertEqual(shaped.lines.reduce(0) { $0 + $1.range.length }, text.length)
    }

    func testQuoteHeaderAndInsetsApplyBeforeDrawingLines() {
        let text = NSAttributedString(string: "First\nQuoted line\nAfter", attributes: [.font: NSFont.systemFont(ofSize: 13)])
        let quote = TextSystem.AttributedParagraphBlock(range: NSRange(location: 6, length: 12), padding: 4,
                                                        trailingInset: 20, headerSize: CGSize(width: 38, height: 20))
        let bare = TextSystem.shapeAttributedParagraph(text, width: 120)
        let quoted = TextSystem.shapeAttributedParagraph(text, width: 120, blocks: [quote])
        XCTAssertEqual(quoted.lines[0].frame, bare.lines[0].frame)
        XCTAssertEqual(quoted.lines[1].frame.minX, 8)
        XCTAssertEqual(quoted.lines[1].frame.minY - bare.lines[1].frame.minY, 25)
        XCTAssertEqual(quoted.lines[2].frame.minX, 0)
        XCTAssertEqual(quoted.blocks.first?.firstLine, NSRange(location: 6, length: 12))
    }

    func testOnlyOptedInHostDecorationMovesSelection() throws {
        let text = NSAttributedString(string: "normal selection", attributes: [.font: NSFont.systemFont(ofSize: 13)])
        let prepared = try XCTUnwrap(TextSystem.shapeAttributedText(text, maxWidth: 150, alignment: .leading))
        let key = TextKey(text: text.string, font: FontSpec(), lineLimit: 1, align: .start, strike: false, underline: false)
        let box = TextBox(key: key, width: prepared.size.width, lines: prepared.lines, origins: prepared.origins.map { CGPoint(x: $0.x + 8, y: $0.y) }, size: prepared.size)
        box.string = text.string as NSString
        box.lineHeight = prepared.lineHeight
        let range = NSRange(location: 1, length: 6)
        let expected = try XCTUnwrap(box.selectionRects(range).first)
        let start = CGPoint(x: 12, y: 7)
        let end = CGPoint(x: 75, y: 7)
        let existingDrag = box.selectedRange(start: start, current: end, byWord: false)
        let bounds = CGRect(origin: .zero, size: prepared.size)
        box.hostDecoration = LoomHostTextDecoration(bounds: bounds) { _, _, glyphs in glyphs() }
        XCTAssertEqual(box.selectionRects(range), [expected])
        XCTAssertEqual(box.selectedRange(start: start, current: end, byWord: false), existingDrag)
        let leading = CGPoint(x: 2, y: 7)
        XCTAssertTrue(box.isOutsideText(leading, line: 0, nativeParagraph: true))
        let geometry = LoomHostTextDecoration.SelectionGeometry(paintX: { line, point in
            XCTAssertEqual(line, 0)
            return point.x + 19
        }, dragX: { line in
            XCTAssertEqual(line, 0)
            return 18
        }, constrainsLeadingEdge: { _ in false })
        box.hostDecoration = LoomHostTextDecoration(bounds: bounds, selectionGeometry: geometry) { _, _, glyphs in glyphs() }
        XCTAssertEqual(box.selectionRects(range), [expected.offsetBy(dx: 19, dy: 0)])
        XCTAssertFalse(box.isOutsideText(leading, line: 0, nativeParagraph: true))
        XCTAssertNotEqual(box.selectedRange(start: start, current: end, byWord: false), existingDrag)
    }

    private func rightToLeftBox(_ value: String) -> TextBox {
        let style = NSMutableParagraphStyle()
        style.baseWritingDirection = .rightToLeft
        let text = NSAttributedString(string: value, attributes: [.font: NSFont.systemFont(ofSize: 14), .paragraphStyle: style])
        let line = CTLineCreateWithAttributedString(text)
        let key = TextKey(text: value, font: FontSpec(), lineLimit: 1, align: .start, strike: false, underline: false)
        let box = TextBox(key: key, width: 200, lines: [line], origins: [CGPoint(x: 8, y: 14)], size: CGSize(width: 200, height: 17))
        box.string = value as NSString
        box.lineHeight = 17
        return box
    }

    func testMixedDirectionSelectionLeavesUnselectedLettersBetweenTheHighlights() {
        let key = TextKey(text: "abc אבג def", font: FontSpec(), lineLimit: 1, align: .start, strike: false, underline: false)
        let selection = NSRange(location: 3, length: 2)
        for box in [TextSystem(theme: .light).box(for: key), rightToLeftBox("אבג abc דהו")] {
            var glyphs: [LoomFindGlyph] = []
            var budget = 100
            box.forEachFindGlyph(revealed: true, color: CGColor(gray: 0, alpha: 1), budget: &budget) { glyph in
                if glyph.rect.width > 0 { glyphs.append(glyph) }
            }
            XCTAssertEqual(glyphs.filter { NSIntersectionRange($0.range, selection).length > 0 }.count, 2)
            for tiles in [false, true] {
                let rects = box.selectionRects(selection, overTiles: tiles)
                XCTAssertEqual(rects.count, 2)
                for glyph in glyphs {
                    let covered = rects.contains { $0.minX <= glyph.rect.midX && glyph.rect.midX < $0.maxX }
                    XCTAssertEqual(covered, NSIntersectionRange(glyph.range, selection).length > 0)
                }
                XCTAssertEqual(box.selectionRects(NSRange(location: 0, length: box.string.length), overTiles: tiles).count, 1)
            }
        }
    }

    func testRightToLeftWordEndingALeftToRightLineIsCovered() throws {
        let key = TextKey(text: "abc אבג", font: FontSpec(), lineLimit: 1, align: .start, strike: false, underline: false)
        let box = TextSystem(theme: .light).box(for: key)
        let line = try XCTUnwrap(box.lines.first)
        let origin = try XCTUnwrap(box.origins.first)
        let word = NSRange(location: 4, length: 3)
        let left = origin.x + CTLineGetOffsetForStringIndex(line, word.location, nil)
        let right = origin.x + CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        box.spoilers = [word]
        box.links = [(range: word, target: "article")]
        let spoiler = try XCTUnwrap(box.spoilerRects().first)
        XCTAssertEqual(spoiler.minX, left, accuracy: 0.5)
        XCTAssertEqual(spoiler.maxX, right, accuracy: 0.5)
        XCTAssertEqual(box.linkHit(at: CGPoint(x: (left + right) / 2, y: origin.y - 2))?.target, "article")
        for (range, start) in [(word, left), (NSRange(location: 0, length: 7), origin.x)] {
            let selection = try XCTUnwrap(box.selectionRects(range).first).standardized
            XCTAssertEqual(selection.minX, start, accuracy: 0.5)
            XCTAssertEqual(selection.maxX, right, accuracy: 0.5)
        }
    }

    func testSelectionCoversTheLastLetterOfARightToLeftLine() throws {
        for value in ["שלום", "שלום\n", "سلام\n"] {
            let box = rightToLeftBox(value)
            let width = CGFloat(CTLineGetTypographicBounds(box.lines[0], nil, nil, nil))
            for length in Set([4, box.string.length]) {
                let rect = try XCTUnwrap(box.selectionRects(NSRange(location: 0, length: length)).first).standardized
                XCTAssertEqual(rect.minX, 8, accuracy: 0.5, "\(value.debugDescription) \(length)")
                XCTAssertEqual(rect.width, width, accuracy: 0.5, "\(value.debugDescription) \(length)")
            }
        }
        let spaced = rightToLeftBox("שלום ")
        let word = try XCTUnwrap(spaced.selectionRects(NSRange(location: 0, length: 4)).first).standardized
        XCTAssertEqual(word.minX, 8, accuracy: 0.5)
    }

    func testRightHalfOfTheLastLetterSelectsItsWord() throws {
        let text = NSAttributedString(string: "hello world", attributes: [.font: NSFont.systemFont(ofSize: 14)])
        let key = TextKey(text: text.string, font: FontSpec(), lineLimit: 1, align: .start, strike: false, underline: false)
        let box = TextBox(key: key, width: 200, lines: [CTLineCreateWithAttributedString(text)], origins: [CGPoint(x: 8, y: 14)], size: CGSize(width: 200, height: 17))
        box.string = text.string as NSString
        box.lineHeight = 17
        let point = CGPoint(x: 8 + CTLineGetOffsetForStringIndex(box.lines[0], 5, nil) - 1, y: 7)
        XCTAssertEqual(box.findCharacterIndex(point), 5)
        XCTAssertEqual(box.wordRange(at: point), NSRange(location: 0, length: 5))
        let mirrored = rightToLeftBox("שלום עולם")
        let left = CGPoint(x: 8 + CTLineGetOffsetForStringIndex(mirrored.lines[0], 4, nil) + 1, y: 7)
        XCTAssertEqual(mirrored.findCharacterIndex(left), 4)
        XCTAssertEqual(mirrored.wordRange(at: left), NSRange(location: 0, length: 4))
    }

    func testDoubleClickedWordAtTextStartLeavesTheOpeningMarkOut() throws {
        for (value, expected) in [("(hello", NSRange(location: 1, length: 5)), ("\"hello world", NSRange(location: 1, length: 5)),
                                  ("(hello.", NSRange(location: 1, length: 5)), ("(a", NSRange(location: 1, length: 1)),
                                  ("(a)", NSRange(location: 1, length: 1)), ("hello)", NSRange(location: 0, length: 5))] {
            let text = NSAttributedString(string: value, attributes: [.font: NSFont.systemFont(ofSize: 14)])
            let key = TextKey(text: value, font: FontSpec(), lineLimit: 1, align: .start, strike: false, underline: false)
            let box = TextBox(key: key, width: 200, lines: [CTLineCreateWithAttributedString(text)], origins: [CGPoint(x: 8, y: 14)], size: CGSize(width: 200, height: 17))
            box.string = value as NSString
            box.lineHeight = 17
            let point = CGPoint(x: 8 + CTLineGetOffsetForStringIndex(box.lines[0], expected.location, nil) + 1, y: 7)
            XCTAssertEqual(box.wordRange(at: point), expected, value)
        }
    }

    func testRightToLeftSelectionEndKeepsLeftToRightText() throws {
        let latin = rightToLeftBox("hello\n")
        let latinRect = try XCTUnwrap(latin.selectionRects(NSRange(location: 0, length: 6)).first).standardized
        XCTAssertEqual(latinRect.minX, 8, accuracy: 0.5)
        XCTAssertEqual(latinRect.maxX, 8 + CTLineGetOffsetForStringIndex(latin.lines[0], 4, nil), accuracy: 0.5)

        let mixed = rightToLeftBox("שלום hello")
        let mixedRect = try XCTUnwrap(mixed.selectionRects(NSRange(location: 0, length: 5)).first).standardized
        XCTAssertEqual(mixedRect.minX, 8 + CTLineGetOffsetForStringIndex(mixed.lines[0], 4, nil), accuracy: 0.5)
    }

    func testMultilineDragUsesHostOffsetsAndPreservesTraversalInEitherDirection() throws {
        let text = NSAttributedString(string: "Alpha\nBravo\nGamma", attributes: [.font: NSFont.systemFont(ofSize: 14)])
        let layout = try XCTUnwrap(TextSystem.shapeAttributedText(text, maxWidth: 200, alignment: .leading))
        guard layout.lines.count == 3 else { return XCTFail("Expected three lines") }
        let key = TextKey(text: text.string, font: FontSpec(), lineLimit: 3, align: .start, strike: false, underline: false)
        let box = TextBox(key: key, width: layout.size.width, lines: layout.lines, origins: layout.origins, size: layout.size)
        box.string = text.string as NSString
        box.lineHeight = layout.lineHeight
        let offsets: [CGFloat] = [16, 8, 24]
        var visited: [Int] = []
        let geometry = LoomHostTextDecoration.SelectionGeometry(paintX: { _, point in point.x }, dragX: { i in
            visited.append(i)
            return offsets[i]
        }, constrainsLeadingEdge: { _ in false })
        box.hostDecoration = LoomHostTextDecoration(bounds: CGRect(origin: .zero, size: layout.size), selectionGeometry: geometry) { _, _, glyphs in glyphs() }
        func point(_ line: Int, _ index: Int) -> CGPoint {
            let x = CTLineGetOffsetForStringIndex(layout.lines[line], index, nil)
            return CGPoint(x: x + offsets[line], y: layout.origins[line].y - 5)
        }
        let start = point(0, 2)
        let end = point(2, 15)
        let expected = box.string.range(of: "pha\nBravo\nGam")
        XCTAssertEqual(box.selectedRange(start: start, current: end, byWord: false), expected)
        XCTAssertEqual(visited, [0, 1, 2])
        visited.removeAll()
        XCTAssertEqual(box.selectedRange(start: end, current: start, byWord: false), expected)
        XCTAssertEqual(visited, [2, 1, 0])
    }

    func testOverlappingLinesPreferTheFirstHitBeforeTheClosestBaseline() throws {
        let text = NSAttributedString(string: "A\nLong second line\nLast", attributes: [.font: NSFont.systemFont(ofSize: 14)])
        let layout = try XCTUnwrap(TextSystem.shapeAttributedText(text, maxWidth: 200, alignment: .leading))
        guard layout.lines.count == 3 else { return XCTFail("Expected three lines") }
        let key = TextKey(text: text.string, font: FontSpec(), lineLimit: 3, align: .start, strike: false, underline: false)
        let origins = [CGPoint(x: 0, y: 20), CGPoint(x: 0, y: 24), CGPoint(x: 0, y: 60)]
        let box = TextBox(key: key, width: layout.size.width, lines: layout.lines, origins: origins, size: layout.size)
        box.lineHeight = 16
        XCTAssertEqual(box.findIndex(CGPoint(x: 2, y: 18)), 0)
        XCTAssertEqual(box.findIndex(CGPoint(x: 24, y: 18)), 1)
        XCTAssertEqual(box.findIndex(CGPoint(x: 2, y: 23)), 1)
        XCTAssertEqual(box.findIndex(CGPoint(x: 240, y: 17)), 0)
        XCTAssertEqual(box.findIndex(CGPoint(x: 240, y: 18)), 1)
    }
}
