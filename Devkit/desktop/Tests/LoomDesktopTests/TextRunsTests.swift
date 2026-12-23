@testable import LoomDesktop
import XCTest

final class TextRunsTests: XCTestCase {
    private let mixed = [
        LineRun(bytes: 0..<3, left: 0, right: 30, rightToLeft: false),
        LineRun(bytes: 3..<11, left: 30, right: 70, rightToLeft: true),
        LineRun(bytes: 11..<14, left: 70, right: 100, rightToLeft: false),
    ]

    private func spans(_ runs: [LineRun], _ bytes: Range<Int>, lineEnd: Int, width: Double, x: [Int: Double] = [:]) -> [ClosedRange<Double>] {
        runs.spans(bytes, lineEnd: lineEnd, width: width) { x[$0] ?? 0 }
    }

    func testASeamHasOneCaretPlaceOnEachSide() {
        let places: [(Int, CaretSide, Double)] = [(3, .previous, 30), (3, .next, 70), (11, .previous, 30), (11, .next, 70), (0, .previous, 0), (14, .next, 100)]
        for (byte, side, x) in places {
            XCTAssertEqual(mixed.run(at: byte, side)?.edge(byte), x, "\(byte) \(side)")
        }
        XCTAssertNil(mixed.run(at: 15, .previous))
        XCTAssertNil(mixed[1].edge(5))
    }

    func testAPointKeepsTheNearerPlaceOfASeam() {
        let points: [(Int, Double, CaretSide)] = [(3, 29, .previous), (3, 69, .next), (11, 31, .previous), (11, 71, .next), (5, 90, .previous), (0, 90, .previous)]
        for (byte, x, side) in points {
            XCTAssertEqual(mixed.side(at: byte, near: x), side, "\(byte) \(x)")
        }
    }

    func testAnEmptyLineHasNoRunUnderTheCaret() {
        let empty = [LineRun(bytes: 4..<4, left: 0, right: 0, rightToLeft: false)]
        XCTAssertNil(empty.run(at: 4, .previous))
        XCTAssertNil(empty.run(at: 4, .next))
        XCTAssertEqual(spans(empty, 4..<4, lineEnd: 4, width: 0), [])
    }

    func testAHighlightCoversEachPaintedPartOfItsRange() {
        XCTAssertEqual(spans(mixed, 1..<7, lineEnd: 14, width: 100, x: [1: 10, 7: 50]), [10...30, 50...70])
        XCTAssertEqual(spans(mixed, 5..<14, lineEnd: 14, width: 100, x: [5: 60]), [30...60, 70...100])
        XCTAssertEqual(spans(mixed, 0..<11, lineEnd: 14, width: 100), [0...70])
        XCTAssertEqual(spans(mixed, 0..<14, lineEnd: 14, width: 100), [0...100])
        XCTAssertEqual(spans(mixed, 5..<7, lineEnd: 14, width: 100, x: [5: 60, 7: 50]), [50...60])
    }

    func testOnlyTrailingSpaceAtTheRightIsLeftOutOfAHighlight() {
        let latin = [LineRun(bytes: 0..<6, left: 0, right: 45, rightToLeft: false)]
        XCTAssertEqual(spans(latin, 0..<6, lineEnd: 6, width: 40), [0...40])
        XCTAssertEqual(spans(latin, 0..<5, lineEnd: 6, width: 40, x: [5: 38]), [0...38])
        let hebrew = [LineRun(bytes: 0..<9, left: 0, right: 45, rightToLeft: true)]
        XCTAssertEqual(spans(hebrew, 0..<9, lineEnd: 9, width: 40), [0...45])
        let ending = [LineRun(bytes: 9..<12, left: 0, right: 20, rightToLeft: false), LineRun(bytes: 0..<9, left: 20, right: 60, rightToLeft: true)]
        XCTAssertEqual(spans(ending, 9..<12, lineEnd: 12, width: 60), [0...20])
    }

    func testSpaceHangingBeforeTheLineIsLeftOutOfAHighlight() {
        let hebrew = [LineRun(bytes: 0..<9, left: -5, right: 40, rightToLeft: true)]
        XCTAssertEqual(spans(hebrew, 0..<9, lineEnd: 9, width: 40), [0...40])
        XCTAssertEqual(spans(hebrew, 0..<8, lineEnd: 9, width: 40, x: [8: 0]), [0...40])
        XCTAssertEqual(spans(hebrew, 4..<9, lineEnd: 9, width: 40, x: [4: 20]), [0...20])
    }
}
