import XCTest
@testable import LoomUI

final class PointerStateTests: XCTestCase {
    func testWeightedStateAndHostPlan() {
        let state = LoomPointerState.weighted(x: 0.5, y: -0.25, hover: 0.4, roll: 1, pitch: 2, yaw: 3)
        XCTAssertEqual(state.x, 0.2, accuracy: 1e-9)
        XCTAssertEqual(state.y, -0.1, accuracy: 1e-9)
        XCTAssertEqual(state.hover, 0.4, accuracy: 1e-9)
        XCTAssertEqual(state.roll, 1, accuracy: 1e-9)
        XCTAssertEqual(state.pitch, 2, accuracy: 1e-9)
        XCTAssertEqual(state.yaw, 3, accuracy: 1e-9)

        XCTAssertEqual(LoomPointerHostPlan.untrustedMaxFPS, 30)
        XCTAssertTrue(LoomPointerHostPlan.shouldClearBackground(hadColors: true, hasColors: false))
        XCTAssertFalse(LoomPointerHostPlan.shouldClearBackground(hadColors: true, hasColors: true))
        XCTAssertTrue(LoomPointerHostPlan.shouldUnbindDriver(isEmpty: true))
        XCTAssertFalse(LoomPointerHostPlan.shouldUnbindDriver(isEmpty: false))
    }
}
