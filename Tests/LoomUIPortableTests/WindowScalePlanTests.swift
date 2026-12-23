import XCTest
import LoomGeometry
@testable import LoomUI

final class WindowScalePlanTests: XCTestCase {
    func testMinimumAndResizeRules() {
        XCTAssertEqual(LoomWindowScalePlan.defaultPercent, 100)
        XCTAssertEqual(
            LoomWindowScalePlan.clampedMinimum(
                minimum: CGSize(width: 400, height: 300),
                frame: CGSize(width: 500, height: 250),
                maximum: CGSize(width: 600, height: 600),
                available: CGSize(width: 350, height: 0)
            ),
            CGSize(width: 350, height: 250)
        )
        XCTAssertTrue(LoomWindowScalePlan.shouldResizeSubviews(autoresizesSubviews: true, previous: CGSize(width: 10, height: 10), next: CGSize(width: 20, height: 10)))
        XCTAssertFalse(LoomWindowScalePlan.shouldResizeSubviews(autoresizesSubviews: false, previous: CGSize(width: 10, height: 10), next: CGSize(width: 20, height: 10)))
        XCTAssertFalse(LoomWindowScalePlan.shouldResizeSubviews(autoresizesSubviews: true, previous: CGSize(width: 10, height: 10), next: CGSize(width: 10, height: 10)))
        XCTAssertEqual(
            LoomWindowScalePlan.resizeOldSize(frame: CGSize(width: 100, height: 80), previous: CGSize(width: 50, height: 40), next: CGSize(width: 60, height: 30)),
            CGSize(width: 90, height: 90)
        )
    }
}
