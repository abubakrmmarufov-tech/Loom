import LoomCoreAnimation
import XCTest

final class FramePacerTests: XCTestCase {
    private let period = 1.0 / 60
    private let native = 1.0 / 120

    private func feed(_ pacer: inout LoomFramePacer, frames: Int, work: Double, from start: Double) -> Double {
        var time = start
        for _ in 0 ..< frames {
            time += period
            _ = pacer.frame(timestamp: time, period: period, end: time, work: work, nativePeriod: native)
        }
        return time
    }

    func testLightLoadKeepsTheNativeRate() {
        var pacer = LoomFramePacer()
        var time = feed(&pacer, frames: 240, work: 0.004, from: 0)
        XCTAssertEqual(pacer.divisor, 1)
        XCTAssertEqual(pacer.transitions, 0)
        XCTAssertEqual(pacer.reason, .none)
        XCTAssertEqual(pacer.missedFrames, 0)
        time = feed(&pacer, frames: 60, work: 0.010, from: time)
        XCTAssertGreaterThan(time, 4)
        XCTAssertEqual(pacer.divisor, 1)
    }

    func testSustainedOverrunStepsDownTheRate() {
        var pacer = LoomFramePacer()
        _ = feed(&pacer, frames: 12, work: 0.030, from: 0)
        XCTAssertGreaterThanOrEqual(pacer.divisor, 2)
        XCTAssertGreaterThan(pacer.transitions, 0)
        XCTAssertNotEqual(pacer.reason, .none)
    }

    func testRecoveryReturnsToTheNativeRateAfterCalmFrames() {
        var pacer = LoomFramePacer()
        var time = feed(&pacer, frames: 12, work: 0.030, from: 0)
        XCTAssertGreaterThanOrEqual(pacer.divisor, 2)
        let stepped = pacer.divisor
        time = feed(&pacer, frames: 1200, work: 0.001, from: time)
        XCTAssertGreaterThan(time, 8)
        XCTAssertLessThan(pacer.divisor, stepped)
        XCTAssertEqual(pacer.divisor, 1)
    }

    func testFittingGrowsWithThePeakDemand() {
        var pacer = LoomFramePacer()
        XCTAssertEqual(pacer.fitting(0.001, nativePeriod: native), 2)
        XCTAssertEqual(pacer.fitting(0.050, nativePeriod: native), LoomFramePacer.lowest)
    }

    func testStaleHistoryIsForgottenOnResume() {
        var pacer = LoomFramePacer()
        let time = feed(&pacer, frames: 30, work: 0.004, from: 0)
        XCTAssertGreaterThan(pacer.level, 0)
        pacer.resume(at: time + 5)
        XCTAssertEqual(pacer.level, 0)
        XCTAssertEqual(pacer.trend, 0)
        XCTAssertEqual(pacer.peak, 0)
    }
}
