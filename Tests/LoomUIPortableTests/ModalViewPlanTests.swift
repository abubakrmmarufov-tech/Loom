import XCTest
import LoomGeometry
@testable import LoomUI

final class ModalViewPlanTests: XCTestCase {
    func testModalRules() {
        XCTAssertEqual(LoomModalViewPlan.defaultCornerRadius, 20)
        XCTAssertEqual(LoomModalViewPlan.shadowBlurRadius, 20)
        XCTAssertEqual(LoomModalViewPlan.shadowAlpha, 0.3)
        XCTAssertEqual(LoomModalViewPlan.borderWidth(scale: 2), 0.5)
        XCTAssertTrue(LoomModalViewPlan.shouldStripBorder(fullScreen: true, contentBelowBackground: false))
        XCTAssertTrue(LoomModalViewPlan.shouldStripBorder(fullScreen: false, contentBelowBackground: true))
        XCTAssertFalse(LoomModalViewPlan.shouldStripBorder(fullScreen: false, contentBelowBackground: false))
        XCTAssertTrue(LoomModalViewPlan.shouldPassThroughHit(blocksScroll: true, hitIsChrome: true))
        XCTAssertTrue(LoomModalViewPlan.shouldPassThroughHit(blocksScroll: false, hitIsChrome: false))
        XCTAssertFalse(LoomModalViewPlan.shouldPassThroughHit(blocksScroll: false, hitIsChrome: true))
        XCTAssertTrue(LoomModalViewPlan.isPresented(hasSuperview: true, isClosing: false))
        XCTAssertFalse(LoomModalViewPlan.isPresented(hasSuperview: true, isClosing: true))
        XCTAssertFalse(LoomModalViewPlan.isPresented(hasSuperview: false, isClosing: false))
    }
}
