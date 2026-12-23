import XCTest
import LoomGeometry
@testable import LoomUI

final class RowMotionRuntimePlanTests: XCTestCase {
    func testKeysAndGuards() {
        XCTAssertEqual(LoomRowMotionRuntimePlan.positionKey, "tableRowResize.position")
        XCTAssertEqual(LoomRowMotionRuntimePlan.verticalDirection(isFlipped: true), 1)
        XCTAssertEqual(LoomRowMotionRuntimePlan.verticalDirection(isFlipped: false), -1)
        let frame = CGRect(x: 5, y: 10, width: 20, height: 30)
        XCTAssertEqual(LoomRowMotionRuntimePlan.shiftedFrame(frame, held: 0), frame)
        XCTAssertEqual(LoomRowMotionRuntimePlan.shiftedFrame(frame, held: 12), CGRect(x: 5, y: 22, width: 20, height: 30))
        XCTAssertTrue(LoomRowMotionRuntimePlan.shouldCaptureDrawnLayer(isLayerless: true, isFirst: true))
        XCTAssertFalse(LoomRowMotionRuntimePlan.shouldCaptureDrawnLayer(isLayerless: false, isFirst: true))
        XCTAssertTrue(LoomRowMotionRuntimePlan.shouldCaptureDrawnLayer(isLayerless: false, isFirst: false))
        XCTAssertTrue(LoomRowMotionRuntimePlan.shouldHoldInner(reshaped: true, entering: false, hasInner: true))
        XCTAssertFalse(LoomRowMotionRuntimePlan.shouldHoldInner(reshaped: true, entering: true, hasInner: true))
        XCTAssertTrue(LoomRowMotionRuntimePlan.shouldRunEnd(hasMotion: true, hasFading: false, rescaling: false))
        XCTAssertTrue(LoomRowMotionRuntimePlan.shouldRunEnd(hasMotion: false, hasFading: true, rescaling: false))
        XCTAssertFalse(LoomRowMotionRuntimePlan.shouldRunEnd(hasMotion: true, hasFading: true, rescaling: true))
        XCTAssertFalse(LoomRowMotionRuntimePlan.shouldRunEnd(hasMotion: false, hasFading: false, rescaling: false))
    }
}
