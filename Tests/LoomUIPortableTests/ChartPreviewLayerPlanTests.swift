import XCTest
import LoomGeometry
@testable import LoomUI

final class ChartPreviewLayerPlanTests: XCTestCase {
    func testLayoutAndRenderGuards() {
        XCTAssertTrue(LoomChartPreviewLayerPlan.canLayout(size: CGSize(width: 0.5, height: 0.5)))
        XCTAssertFalse(LoomChartPreviewLayerPlan.canLayout(size: CGSize(width: 0, height: 10)))
        XCTAssertFalse(LoomChartPreviewLayerPlan.canLayout(size: CGSize(width: CGFloat.nan, height: 10)))
        XCTAssertFalse(LoomChartPreviewLayerPlan.canRender(size: CGSize(width: 1, height: 10)))
        XCTAssertTrue(LoomChartPreviewLayerPlan.canRender(size: CGSize(width: 2, height: 2)))
        XCTAssertFalse(LoomChartPreviewLayerPlan.canRender(size: CGSize(width: CGFloat.infinity, height: 2)))
        XCTAssertEqual(LoomChartPreviewLayerPlan.clipCornerRadius, 9)
        XCTAssertEqual(LoomChartPreviewLayerPlan.frameBorderWidth, 1.5)
    }
}
