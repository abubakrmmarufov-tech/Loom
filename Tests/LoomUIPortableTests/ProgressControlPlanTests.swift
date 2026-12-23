import XCTest
import LoomGeometry
@testable import LoomUI

final class ProgressControlPlanTests: XCTestCase {
    func testRingAndMorphRules() {
        XCTAssertEqual(LoomProgressControlPlan.cacheByteLimit, 4 << 20)
        XCTAssertEqual(LoomProgressControlPlan.cacheCountLimit, 256)
        XCTAssertTrue(LoomProgressControlPlan.shouldDrawRing(alpha: 0.5, cutout: false))
        XCTAssertFalse(LoomProgressControlPlan.shouldDrawRing(alpha: 0.5, cutout: true))
        XCTAssertFalse(LoomProgressControlPlan.shouldDrawRing(alpha: 0, cutout: false))
        XCTAssertTrue(LoomProgressControlPlan.isEmptyRingPart(alpha: 0, cutout: false, hasBadge: false))
        XCTAssertFalse(LoomProgressControlPlan.isEmptyRingPart(alpha: 0, cutout: false, hasBadge: true))
        XCTAssertEqual(LoomProgressControlPlan.clampedAlpha(1.5), 1)
        XCTAssertEqual(LoomProgressControlPlan.ringCenterY(diameter: 21, scale: 2), 10.5)
        XCTAssertTrue(LoomProgressControlPlan.shouldScaleAroundCenter(scale: 0.5))
        XCTAssertFalse(LoomProgressControlPlan.shouldScaleAroundCenter(scale: 1))
        XCTAssertTrue(LoomProgressControlPlan.shouldDrawMorph(alpha: 0.01))
        XCTAssertFalse(LoomProgressControlPlan.shouldDrawMorph(alpha: 0.001))
        XCTAssertTrue(LoomProgressControlPlan.shouldDrawStem(includeStem: true, length: 1))
        XCTAssertFalse(LoomProgressControlPlan.shouldDrawStem(includeStem: false, length: 2))
        XCTAssertFalse(LoomProgressControlPlan.shouldDrawStem(includeStem: true, length: 0.5))
    }
}
