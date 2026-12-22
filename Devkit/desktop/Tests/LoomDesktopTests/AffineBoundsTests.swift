@testable import LoomDesktop
import XCTest

final class AffineBoundsTests: XCTestCase {
    private func cornerBounds(_ transform: Affine, _ rect: CGRect) -> CGRect {
        let corners = [rect.origin, CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)].map { transform.apply($0) }
        let x = corners.map(\.x), y = corners.map(\.y)
        let left = x.min()!, top = y.min()!
        return CGRect(x: left, y: top, width: x.max()! - left, height: y.max()! - top)
    }

    func testBoundsMatchFourCornerProjection() {
        let transforms = [Affine(), .translation(-21.5, 144.1), Affine(a: 0.92, d: 1.25, tx: 37.7, ty: -0.25),
                          Affine(a: 0, d: 2), Affine(a: -2, d: 1.5), .rotation(0.31), Affine(a: 1.7, b: -0.3, c: 0.6, d: -0.9),
                          Affine(a: 1, b: -1e-10, c: 1e-10, d: 1), .translation(1e16, -1e16)]
        let rects = [CGRect.zero, CGRect(x: -5.5, y: 7.25, width: 63, height: 19), CGRect(x: 0, y: 0, width: 0, height: 122),
                     CGRect(x: 2, y: -4, width: 13, height: 0), CGRect(x: 10, y: 20, width: -6, height: -9),
                     CGRect(x: 2, y: 5, width: -10, height: 4), CGRect(x: -3, y: 12, width: 8, height: -3),
                     CGRect(x: -3, y: 5, width: 1, height: 3)]
        for transform in transforms {
            for rect in rects {
                XCTAssertEqual(transform.bounds(rect), cornerBounds(transform, rect))
            }
        }
    }

    func testTinyShearStillReachesTheOtherTwoCorners() {
        let transform = Affine(b: -1e-10, c: 1e-10)
        let rect = CGRect(x: 0, y: 0, width: 1e9, height: 1e9)
        let bounds = transform.bounds(rect)
        XCTAssertEqual(bounds.minY, -0.1, accuracy: 1e-12)
        XCTAssertEqual(bounds.maxY, 1e9, accuracy: 1e-8)
    }

    func testRoundedEndpointsAreNotARescaledSize() {
        let transform = Affine.translation(1e16, 1e16)
        let rect = CGRect(x: 0, y: 0, width: 1, height: 3)
        XCTAssertEqual(transform.bounds(rect), CGRect(x: 1e16, y: 1e16, width: 0, height: 4))
    }
}
