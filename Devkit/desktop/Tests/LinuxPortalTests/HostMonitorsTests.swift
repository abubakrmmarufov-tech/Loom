import Foundation
import XCTest
@testable import LinuxPortal

final class HostMonitorsTests: XCTestCase {
    func testMonitorsOfTheRunningSession() throws {
        guard let expected = ProcessInfo.processInfo.environment["LOOM_MONITORS_SMOKE"] else { throw XCTSkip("LOOM_MONITORS_SMOKE is not set") }
        let monitors = try XCTUnwrap(HostMonitors.connect()).currentMonitors()
        let found = monitors.map { "\($0.name) \(Int($0.geometry.x)),\(Int($0.geometry.y)) \(Int($0.geometry.width))x\(Int($0.geometry.height)) @\($0.scale) \($0.framesPerSecond)" }
        XCTAssertEqual(found.sorted().joined(separator: " | "), expected)
    }
}
