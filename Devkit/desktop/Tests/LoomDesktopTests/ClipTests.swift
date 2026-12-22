@testable import LoomDesktop
import XCTest

final class ClipTests: XCTestCase {
    func testARoundedClipCutsAChildOnlyWhereItReachesACorner() {
        var canvas = Canvas()
        canvas.clip = (CGRect(x: 0, y: 0, width: 200, height: 100), Radii(12))
        let inset = CGRect(x: 16, y: -20, width: 168, height: 40)
        XCTAssertEqual(canvas.rounded(inset, Radii(8)).0, inset)
        XCTAssertEqual(canvas.rounded(inset, Radii(8)).1, Radii(8))
        let row = CGRect(x: 0, y: -20, width: 200, height: 40)
        var top = Radii()
        top.tl = 12
        top.tr = 12
        XCTAssertEqual(canvas.rounded(row, Radii()).0, CGRect(x: 0, y: 0, width: 200, height: 20))
        XCTAssertEqual(canvas.rounded(row, Radii()).1, top)
    }
}
