import AppKit
@testable import LoomUI
import XCTest

final class ImagePixelsTests: XCTestCase {
    func testAnImageGivesItsPixelsAsPremultipliedRGBA() throws {
        let image = try XCTUnwrap(LoomBitmap.draw(width: 3, height: 2, space: LoomRasterSpace.sRGB) { context in
            context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 1, width: 1, height: 1))
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
            context.fill(CGRect(x: 2, y: 0, width: 1, height: 1))
        })
        let pixels = try XCTUnwrap(LoomImage(image, size: CGSize(width: 1.5, height: 1)).pixels)
        XCTAssertEqual([pixels.width, pixels.height], [3, 2])
        XCTAssertEqual(pixels.scale, 2)
        let expected: [UInt8] = [
            255, 0, 0, 255, 0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 255, 255
        ]
        XCTAssertEqual([UInt8](pixels.premultipliedRGBA), expected)
    }

    func testAnEmptyImageHasNoPixels() {
        XCTAssertNil(LoomImage(size: .zero).pixels)
    }
}
