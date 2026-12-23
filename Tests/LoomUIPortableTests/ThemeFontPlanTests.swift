import XCTest
@testable import LoomUI

final class ThemeFontPlanTests: XCTestCase {
    func testSizesAndDesignFallbacks() {
        XCTAssertEqual(LoomThemeFontPlan.small, 11.0)
        XCTAssertEqual(LoomThemeFontPlan.short, 12.0)
        XCTAssertEqual(LoomThemeFontPlan.text, 13.0)
        XCTAssertEqual(LoomThemeFontPlan.title, 14.0)
        XCTAssertEqual(LoomThemeFontPlan.header, 15.0)
        XCTAssertEqual(LoomThemeFontPlan.huge, 18.0)
        XCTAssertTrue(LoomThemeFontPlan.isMonospacedDesign("monospaced"))
        XCTAssertFalse(LoomThemeFontPlan.isMonospacedDesign("rounded"))
        XCTAssertTrue(LoomThemeFontPlan.shouldFallbackToBaseItalic(italic: true, hasItalicDescriptor: false))
        XCTAssertFalse(LoomThemeFontPlan.shouldFallbackToBaseItalic(italic: true, hasItalicDescriptor: true))
        XCTAssertFalse(LoomThemeFontPlan.shouldFallbackToBaseItalic(italic: false, hasItalicDescriptor: false))
    }
}
