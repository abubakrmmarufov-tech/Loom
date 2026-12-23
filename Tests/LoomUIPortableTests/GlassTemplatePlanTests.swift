import XCTest
import LoomGeometry
@testable import LoomUI

final class GlassTemplatePlanTests: XCTestCase {
    func testTemplateBoundsLayerNamesAndCache() {
        XCTAssertEqual(LoomGlassTemplatePlan.templateBounds, CGRect(x: 0, y: 0, width: 64, height: 64))
        XCTAssertEqual(LoomGlassTemplatePlan.templateCornerRadius, 32)
        XCTAssertTrue(LoomGlassTemplatePlan.matchesTemplateSize(CGRect(x: 0, y: 0, width: 64, height: 64)))
        XCTAssertFalse(LoomGlassTemplatePlan.matchesTemplateSize(CGRect(x: 1, y: 0, width: 64, height: 64)))
        XCTAssertTrue(LoomGlassTemplatePlan.matchesTemplateCornerRadius(32))
        XCTAssertEqual(LoomGlassTemplatePlan.adaptiveAppearanceValue(dark: true), 2)
        XCTAssertEqual(LoomGlassTemplatePlan.adaptiveAppearanceValue(dark: false), 1)
        XCTAssertFalse(LoomGlassTemplatePlan.shouldEvictCache(count: 31))
        XCTAssertTrue(LoomGlassTemplatePlan.shouldEvictCache(count: 32))
        XCTAssertTrue(LoomGlassTemplatePlan.isCustomSDFLayer(className: "NSSDFSDFLayer"))
        XCTAssertFalse(LoomGlassTemplatePlan.isCustomSDFLayer(className: "CASDFLayer"))
        XCTAssertTrue(LoomGlassTemplatePlan.isPortalLayer(className: "NSSDFPortalLayer"))
        XCTAssertFalse(LoomGlassTemplatePlan.isPortalLayer(className: "CALayer"))
    }
}
