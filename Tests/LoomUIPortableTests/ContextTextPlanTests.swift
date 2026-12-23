import XCTest
import LoomGeometry
@testable import LoomUI

final class ContextTextPlanTests: XCTestCase {
    func testSmoothingAndGlyphRect() {
        XCTAssertTrue(LoomContextTextPlan.shouldSmoothFonts(ctmA: 1, ctmB: 0))
        XCTAssertTrue(LoomContextTextPlan.shouldSmoothFonts(ctmA: 0.6, ctmB: 0.8))
        XCTAssertFalse(LoomContextTextPlan.shouldSmoothFonts(ctmA: 2, ctmB: 0))
        XCTAssertEqual(
            LoomContextTextPlan.visibleGlyphRect(dirtyRect: CGRect(x: 10, y: 20, width: 30, height: 40), origin: CGPoint(x: 4, y: 5)),
            CGRect(x: 6, y: 15, width: 30, height: 40)
        )
        XCTAssertTrue(LoomContextTextPlan.shouldDrawGlyphs(length: 1))
        XCTAssertFalse(LoomContextTextPlan.shouldDrawGlyphs(length: 0))
    }
}
