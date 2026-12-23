import Foundation
@testable import LoomUI
import XCTest

final class FlatLevelsTests: XCTestCase {
    private func box(_ x: CGFloat, _ width: CGFloat = 10) -> CGRect { CGRect(x: x, y: 0, width: width, height: 10) }

    func testWithoutLiftedViewsNothingIsMeasured() {
        var levels = FlatLevels()
        func measured() -> CGRect {
            XCTFail("the frame was not needed")
            return .zero
        }
        XCTAssertEqual(levels.level(of: measured()), 0)
    }

    func testAPictureGoesAboveTheHighestViewItOverlaps() {
        var levels = FlatLevels()
        levels.lift(box(0))
        levels.lift(box(20))
        XCTAssertEqual(levels.level(of: box(12, 5)), 0)
        XCTAssertEqual(levels.level(of: box(5)), 1)
        XCTAssertEqual(levels.level(of: box(25)), 2)
        XCTAssertEqual(levels.level(of: box(5, 20)), 2)
    }

    func testAPictureStaysAboveWhatIsAlreadyRaised() {
        var levels = FlatLevels()
        levels.lift(box(0))
        levels.lift(box(20))
        XCTAssertEqual(levels.level(of: box(35)), 0)
        XCTAssertEqual(levels.level(of: box(25, 20)), 2)
        XCTAssertEqual(levels.level(of: box(35)), 2)
        XCTAssertEqual(levels.level(of: box(8, 4)), 1)
        XCTAssertEqual(levels.level(of: box(11, 5)), 1)
        XCTAssertEqual(levels.level(of: box(50)), 0)
    }

    func testTouchingEdgesAndEmptyFramesDoNotOverlap() {
        XCTAssertTrue(FlatLevels.overlaps(box(0), box(9)))
        XCTAssertFalse(FlatLevels.overlaps(box(0), box(10)))
        XCTAssertFalse(FlatLevels.overlaps(box(0), box(30)))
        XCTAssertFalse(FlatLevels.overlaps(box(0), box(5, 0)))
        XCTAssertFalse(FlatLevels.overlaps(box(0), CGRect(x: 0, y: 10, width: 10, height: 10)))
    }
}
