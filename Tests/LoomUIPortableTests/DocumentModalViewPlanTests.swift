import XCTest
import LoomGeometry
@testable import LoomUI

final class DocumentModalViewPlanTests: XCTestCase {
    func testUpdateAttachAndMotionKeys() {
        XCTAssertTrue(LoomDocumentModalViewPlan.shouldUpdateInitially(isPresented: false, hasPendingUpdate: false))
        XCTAssertTrue(LoomDocumentModalViewPlan.shouldUpdateInitially(isPresented: true, hasPendingUpdate: true))
        XCTAssertFalse(LoomDocumentModalViewPlan.shouldUpdateInitially(isPresented: true, hasPendingUpdate: false))
        XCTAssertEqual(LoomDocumentModalViewPlan.motionKey(for: "chrome"), "modal.motion.chrome")
        XCTAssertTrue(LoomDocumentModalViewPlan.shouldAttachContainer(isAttached: false))
        XCTAssertFalse(LoomDocumentModalViewPlan.shouldAttachContainer(isAttached: true))
        XCTAssertEqual(LoomDocumentModalViewPlan.resolvedFrame(elementFrame: nil), .zero)
        XCTAssertEqual(LoomDocumentModalViewPlan.resolvedFrame(elementFrame: CGRect(x: 1, y: 2, width: 3, height: 4)), CGRect(x: 1, y: 2, width: 3, height: 4))
    }
}
