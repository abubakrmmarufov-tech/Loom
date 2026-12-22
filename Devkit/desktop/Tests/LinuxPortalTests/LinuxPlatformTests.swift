import PlatformServices
import XCTest
@testable import LinuxPortal

final class LinuxPlatformTests: XCTestCase {
    func testServicesWithoutALinuxVersionComeFromTheInstalledPlatform() {
        let base = Platform.current
        let platform = LinuxPlatform(portal: nil, notifications: nil, monitors: nil)
        XCTAssertTrue(platform.mediaControls === base.mediaControls)
        XCTAssertTrue(platform.location === base.location)
        XCTAssertTrue(platform.userVerification === base.userVerification)
        XCTAssertTrue(platform.mapSnapshots === base.mapSnapshots)
        XCTAssertEqual(platform.biometricsAvailable, base.biometricsAvailable)
        XCTAssertEqual(platform.distanceString(meters: 1_500), base.distanceString(meters: 1_500))
        let helper = IsolatedHelper(name: "helper", operations: [.echo])
        XCTAssertTrue(platform.isolatedService(helper) === base.isolatedService(helper))
    }
}
