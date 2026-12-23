import XCTest
import LoomGeometry
@testable import LoomUI

final class RevealRuntimePlanTests: XCTestCase {
    func testOffsetAndAnchorCalculations() {
        XCTAssertEqual(LoomRevealRuntimePlan.defaultRasterScale, 2)
        XCTAssertEqual(LoomRevealRuntimePlan.fallbackFocusAlpha, 0.4)
        XCTAssertEqual(LoomRevealRuntimePlan.revealContentOffset(rowMinY: 120, scrollMinY: 20, scrollOffsetY: 50), 150)
        XCTAssertEqual(LoomRevealRuntimePlan.startPosition(near: true, currentPositionY: -12, fromOffset: 80), -12)
        XCTAssertEqual(LoomRevealRuntimePlan.startPosition(near: false, currentPositionY: -12, fromOffset: 80), -80)
        XCTAssertEqual(
            LoomRevealRuntimePlan.anchoredScrollOffset(
                frameMidY: 200,
                viewportMinY: 0,
                viewportMaxY: 300,
                frameHeight: 40,
                insetTop: 10,
                insetBottom: 10,
                currentOffset: 100,
                center: 150,
                scale: 2,
                maxScrollOffset: 500
            ),
            150
        )
    }
}
