@testable import LoomDesktop
import XCTest

final class ClockTests: XCTestCase {
    func testDelayStartsAtTheCallAfterAnIdlePeriod() {
        let clock = Clock()
        var uptime = 100.0, fired = false
        clock.uptime = { uptime }
        clock.advance(to: 1)
        uptime += 2
        clock.schedule(0.5) { fired = true }
        clock.advance(to: 3)
        XCTAssertFalse(fired)
        clock.advance(to: 3.5)
        XCTAssertTrue(fired)
    }

    func testTheClockMovesInSmallSteps() throws {
        let clock = Clock()
        let steps = (0..<10).map { _ -> Double in
            let start = clock.uptime()
            var next = start
            while next == start { next = clock.uptime() }
            return next - start
        }
        XCTAssertLessThan(try XCTUnwrap(steps.min()), 0.002)
    }
}
