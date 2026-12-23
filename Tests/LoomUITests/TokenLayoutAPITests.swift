import LoomUI
import XCTest

final class TokenLayoutAPITests: XCTestCase {
    func testPublicLayoutIncludesSpaceForTheEditor() {
        let layout = LoomTokenizedView.layout(widths: [100], width: 179)
        XCTAssertEqual(layout.origins, [NSPoint(x: 5, y: 4)])
        XCTAssertEqual(layout.end, NSPoint(x: 5, y: 30))
        XCTAssertEqual(layout.contentHeight, 56)
        XCTAssertEqual(LoomTokenizedView.layout(widths: [100], width: 180).contentHeight, 30)
    }
}
