import XCTest
import LoomGeometry
@testable import LoomUI

final class ElementCapturePlanTests: XCTestCase {
    func testCaptureGeometryAndGuards() {
        XCTAssertEqual(LoomElementCapturePlan.canvasFrame(pixelWidth: 64, pixelHeight: 32), CGRect(x: 0, y: 0, width: 64, height: 32))
        XCTAssertTrue(LoomElementCapturePlan.shouldGenerateMipmaps(mipmapped: true, mipmapLevelCount: 4))
        XCTAssertFalse(LoomElementCapturePlan.shouldGenerateMipmaps(mipmapped: true, mipmapLevelCount: 1))
        XCTAssertFalse(LoomElementCapturePlan.shouldGenerateMipmaps(mipmapped: false, mipmapLevelCount: 4))
        XCTAssertEqual(LoomElementCapturePlan.drawOriginOffset(bounds: CGRect(x: 8, y: -4, width: 20, height: 30)), CGPoint(x: -8, y: 4))
        XCTAssertTrue(LoomElementCapturePlan.shouldFilterAlpha(hasMorphology: true, anySublayerFilters: false))
        XCTAssertTrue(LoomElementCapturePlan.shouldFilterAlpha(hasMorphology: false, anySublayerFilters: true))
        XCTAssertFalse(LoomElementCapturePlan.shouldFilterAlpha(hasMorphology: false, anySublayerFilters: false))
    }
}
