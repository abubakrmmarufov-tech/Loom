import Foundation
import XCTest
@testable import LoomUI

final class TextStreamPlanTests: XCTestCase {
    private let outset = CGSize(width: 2, height: 3)

    private func plan(width: CGFloat, start: CGFloat = 0, interrupted: Bool = false) -> TextStreamPlan {
        TextStreamPlan(size: CGSize(width: width, height: 20), outset: outset, start: start, interrupted: interrupted)
    }

    func testTheCoverHidesTheTextUntilTheSoftEdgeHasPassedIt() {
        let plan = plan(width: 100, start: 40)
        XCTAssertEqual(plan.cover, CGRect(x: -2, y: -3, width: 156, height: 26))
        XCTAssertEqual(plan.solid, CGRect(x: 0, y: 0, width: 130, height: 26))
        XCTAssertEqual(plan.edge, CGRect(x: 130, y: 0, width: 26, height: 26))
        XCTAssertEqual(plan.edge.maxX, plan.cover.width)
        XCTAssertEqual([plan.from, plan.to], [42, 130])
    }

    func testAShortTextIsNotTooFastAndALongOneNotTooSlow() {
        XCTAssertEqual(plan(width: 10).duration, 0.22)
        XCTAssertEqual(plan(width: 98).duration, 0.3, accuracy: 1e-9)
        XCTAssertEqual(plan(width: 900).duration, 0.5)
    }

    func testAnInterruptedStreamGoesOnAtOnceFromWhereItWas() {
        let plan = plan(width: 100, start: TextStreamPlan.visiblePrefix(shown: 62, outset: outset), interrupted: true)
        XCTAssertEqual(plan.wait, 0)
        XCTAssertEqual(plan.from, 62)
        XCTAssertGreaterThan(self.plan(width: 100).wait, 0)
    }

    func testThePrefixStaysInsideTheText() {
        XCTAssertEqual(TextStreamPlan.advance(line: 4, caret: 30, width: 100), 34)
        XCTAssertEqual(TextStreamPlan.advance(line: -40, caret: 30, width: 100), 0)
        XCTAssertEqual(TextStreamPlan.advance(line: 4, caret: 300, width: 100), 100)
        XCTAssertEqual(TextStreamPlan.suffix(of: CGSize(width: 100, height: 20), from: 34, outset: outset), CGRect(x: 34, y: -3, width: 68, height: 26))
    }
}
