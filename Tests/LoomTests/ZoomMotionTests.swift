import Foundation
import LoomCoreAnimation
import LoomGeometry
import XCTest

final class ZoomMotionTests: XCTestCase {
    private let old = CGRect(x: 10, y: 20, width: 120, height: 80)
    private let new = CGRect(x: 100, y: 50, width: 60, height: 40)

    func testInterruptedZoomUsesPresentedRadiusAndCustomAnchor() throws {
        let motion = try XCTUnwrap(LoomZoomMotion(from: old, to: new, anchor: CGPoint(x: 0.25, y: 1),
                                                  presentedAxis: CGPoint(x: 0.9, y: 1.2), presentedRadius: 8, targetRadius: 30))
        XCTAssertEqual(motion.transform, LoomTransform(a: 2, b: 0, c: 0, d: 2, tx: -75, ty: 10))
        let radius = try XCTUnwrap(motion.radius)
        XCTAssertEqual(radius.from, 6, accuracy: 1e-12)
        XCTAssertEqual(radius.to, 20)
        XCTAssertTrue(radius.animated)
    }

    func testRadiusAnimationChecksBothModelAndVisualChange() throws {
        func radius(_ frame: CGRect, target: CGFloat?) throws -> Bool? {
            let motion = try XCTUnwrap(LoomZoomMotion(from: frame, to: new, anchor: .zero, presentedAxis: CGPoint(x: 1, y: 0),
                                                      presentedRadius: 8, targetRadius: target))
            return motion.radius?.animated
        }
        XCTAssertEqual(try radius(old, target: 8), true)
        XCTAssertEqual(try radius(old, target: 4), true)
        XCTAssertEqual(try radius(new, target: 8.005), false)
        XCTAssertNil(try radius(old, target: nil))
    }

    func testDescendantsFollowingParentNeedNoExtraTransform() {
        let group = LoomZoomGroup(oldFrame: old, newFrame: new)
        XCTAssertNil(group.descendantStart(from: old, to: new))
        XCTAssertNil(group.descendantStart(from: old.offsetBy(dx: 0.5, dy: -0.5), to: new))
        XCTAssertNotNil(group.descendantStart(from: old.offsetBy(dx: 0.52, dy: 0), to: new))
    }

    func testFixedSizeBadgeCancelsParentScaleInBothDirections() {
        let before = CGRect(x: 14, y: 24, width: 18, height: 10)
        let after = CGRect(x: 104, y: 54, width: 18, height: 10)
        XCTAssertEqual(LoomZoomGroup(oldFrame: old, newFrame: new).descendantStart(from: before, to: after),
                       CGRect(x: 102, y: 52, width: 9, height: 5))
        XCTAssertEqual(LoomZoomGroup(oldFrame: new, newFrame: old).descendantStart(from: after, to: before),
                       CGRect(x: 18, y: 28, width: 36, height: 20))
    }

    func testAFrameReadAfterTheParentMovedStartsAtTheOldPlace() {
        let group = LoomZoomGroup(oldFrame: old, newFrame: new)
        XCTAssertEqual(group.beforeMove(CGRect(x: 104, y: 54, width: 18, height: 10)), CGRect(x: 14, y: 24, width: 18, height: 10))
        XCTAssertNil(group.descendantStart(from: group.beforeMove(CGRect(origin: new.origin, size: old.size)), to: new))
    }

    func testDegenerateGeometrySkipsFlipAndFallsBackToUnmappedFrame() {
        XCTAssertNil(LoomZoomMotion(from: old, to: .zero, anchor: .zero, presentedAxis: .zero, presentedRadius: 1, targetRadius: 0))
        let group = LoomZoomGroup(oldFrame: .zero, newFrame: new)
        XCTAssertEqual(group.descendantStart(from: old, to: new), old)
        XCTAssertNil(group.descendantStart(from: new, to: new))
    }
}
