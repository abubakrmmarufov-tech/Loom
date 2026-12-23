import XCTest
import LoomCoreAnimation
@testable import LoomUI

final class PixelStepTrackTests: XCTestCase {
    private let linear = (0.0, 0.0, 1.0, 1.0), easeOut = (0.0, 0.0, 0.58, 1.0)

    func testALinearMoveChangesPixelHalfwayBetweenTwoPixels() throws {
        let up = try XCTUnwrap(LoomPixelStepTrack(from: 10, to: 14, scale: 1, controls: linear))
        XCTAssertEqual(up.values, [10, 11, 12, 13, 14])
        XCTAssertEqual(up.times.count, up.values.count + 1)
        for (time, expected) in zip(up.times, [0, 0.125, 0.375, 0.625, 0.875, 1]) { XCTAssertEqual(time, expected, accuracy: 1e-9) }
        let down = try XCTUnwrap(LoomPixelStepTrack(from: 1, to: -0.5, scale: 2, controls: linear))
        XCTAssertEqual(down.values, [1, 0.5, 0, -0.5])
    }

    func testStepsStartAndEndOnThePixelGrid() throws {
        let track = try XCTUnwrap(LoomPixelStepTrack(from: 0.2, to: 2.9, scale: 2, controls: linear))
        XCTAssertEqual(track.values, [0, 0.5, 1, 1.5, 2, 2.5, 3])
        XCTAssertEqual(track.times[1], 0.05 / 2.7, accuracy: 1e-9)
        XCTAssertEqual(track.times[6], 2.55 / 2.7, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(LoomPixelStepTrack(from: 0, to: 2, scale: 0, controls: linear)).values, [0, 1, 2])
    }

    func testAnEasedMoveReachesEarlyPixelsSooner() throws {
        let track = try XCTUnwrap(LoomPixelStepTrack(from: 0, to: 100, scale: 2, controls: easeOut))
        XCTAssertEqual(track.times, track.times.sorted())
        XCTAssertLessThan(track.times[100], 0.35)
        let time = LoomPixelStepTrack.time(forProgress: 0.5, easeOut)
        XCTAssertEqual(LoomResidualCurve.bezier(time, easeOut.0, easeOut.1, easeOut.2, easeOut.3), 0.5, accuracy: 1e-5)
    }

    func testAMoveWithoutAStepHasNoTrack() {
        var asked = 0
        func controls() -> (Double, Double, Double, Double) {
            asked += 1
            return linear
        }
        XCTAssertNil(LoomPixelStepTrack(from: 3, to: 3, scale: 2, controls: controls()))
        XCTAssertNil(LoomPixelStepTrack(from: 3, to: 3.2, scale: 2, controls: controls()))
        XCTAssertEqual(asked, 0)
        XCTAssertNil(LoomPixelStepTrack(from: 0, to: 4097, scale: 1, controls: controls()))
        XCTAssertNotNil(LoomPixelStepTrack(from: 0, to: 4096, scale: 1, controls: controls()))
    }
}
