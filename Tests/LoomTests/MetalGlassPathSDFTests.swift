import Foundation
import LoomCore
import XCTest

final class MetalGlassPathSDFTests: XCTestCase {
    func testMarginFollowsTheCapturedSwiftUIShapeImages() {
        XCTAssertEqual(MetalGlassPathSDF.margin(m: 190), 37.90279930729474, accuracy: 1e-12)
        XCTAssertEqual(MetalGlassPathSDF.margin(m: 160), 37.90279930729474, accuracy: 1e-12)
        XCTAssertEqual(MetalGlassPathSDF.margin(m: 150), 33.9567669781506, accuracy: 1e-12)
        XCTAssertEqual(MetalGlassPathSDF.margin(m: 100), 15.20403615531149, accuracy: 1e-12)
        XCTAssertEqual(MetalGlassPathSDF.margin(m: 80), 8.890357668551713, accuracy: 1e-12)
        XCTAssertEqual(MetalGlassPathSDF.margin(m: 40), 8.890357668551713, accuracy: 1e-12)
        let mid = MetalGlassPathSDF.margin(m: 115)
        XCTAssertGreaterThan(mid, 15.20403615531149)
        XCTAssertLessThan(mid, 26.2473000454228)
    }

    func testImageRectIsTheGrownBoxRoundedOutToWholePoints() {
        XCTAssertEqual(MetalGlassPathSDF.imageRect(box: [0.11088876850449481, 0, 199.77822246299098, 190]), [-38, -38, 276, 266])
        XCTAssertEqual(MetalGlassPathSDF.imageRect(box: [5.8708399882238345, 0, 188.25832002355233, 170]), [-33, -38, 266, 246])
        XCTAssertEqual(MetalGlassPathSDF.imageRect(box: [0, 0, 200, 180]), [-38, -38, 276, 256])
        XCTAssertEqual(MetalGlassPathSDF.imageRect(box: [0, 0, 200, 150]), [-34, -34, 268, 218])
    }

    func testGroupClampAndImageRectsFollowTheCapturedGlassEffectContainers() {
        XCTAssertEqual(MetalGlassPathSDF.groupClamp(m: 114, spacing: 20), 24.28562952656624, accuracy: 1e-9)
        XCTAssertEqual(MetalGlassPathSDF.groupClamp(m: 114, spacing: 40), 44, accuracy: 1e-12)
        XCTAssertEqual(MetalGlassPathSDF.groupClamp(m: 57, spacing: 0), 12.890357668551713, accuracy: 1e-12)
        XCTAssertEqual(MetalGlassPathSDF.groupClamp(m: 95, spacing: 0), 17.50482282025848, accuracy: 1e-9)
        XCTAssertEqual(MetalGlassPathSDF.groupClamp(m: 171, spacing: 20), 41.90279930729474, accuracy: 1e-12)
        XCTAssertEqual(MetalGlassPathSDF.groupImageRect(box: [80.066535949707031, 93, 119.86692810058594, 114], m: 114, spacing: 20), [59, 72, 162, 156])
        XCTAssertEqual(MetalGlassPathSDF.groupImageRect(box: [210, 96, 120, 108], m: 114, spacing: 40), [170, 56, 200, 188])
    }

    func testOutlinesFlattenToClosedSegmentsOnTheCurve() throws {
        let k = 0.5522847498
        let circle: [MetalGlassPathSDF.Step] = [
            .move([10, 0]), .cubic([10, 10 * k], [10 * k, 10], [0, 10]), .cubic([-10 * k, 10], [-10, 10 * k], [-10, 0]),
            .cubic([-10, -10 * k], [-10 * k, -10], [0, -10]), .cubic([10 * k, -10], [10, -10 * k], [10, 0]), .close,
        ]
        let s = try XCTUnwrap(MetalGlassPathSDF.segments(circle))
        XCTAssertEqual(s.count % 4, 0)
        for i in stride(from: 0, to: s.count, by: 4) {
            let next = (i + 4) % s.count
            XCTAssertEqual(s[i + 2], s[next], accuracy: 1e-5)
            XCTAssertEqual(s[i + 3], s[next + 1], accuracy: 1e-5)
            let middle = hypot(Double(s[i] + s[i + 2]) / 2, Double(s[i + 1] + s[i + 3]) / 2)
            XCTAssertEqual(middle, 10, accuracy: 0.021)
        }
        XCTAssertEqual(MetalGlassPathSDF.segments([.move([0, 0]), .line([4, 0]), .line([4, 3])]), [0, 0, 4, 0, 4, 0, 4, 3, 4, 3, 0, 0])
        XCTAssertNil(MetalGlassPathSDF.segments([]))
        XCTAssertNil(MetalGlassPathSDF.segments([.move([0, 0])] + (1...3000).map { .line([Double($0), Double($0 % 2)]) }))
    }

    func testUnusableOutlinesAreRejectedInsteadOfTrapping() {
        for bad in [Double.nan, .infinity, -.infinity, 1e40, 1e300, 1e7] {
            XCTAssertNil(MetalGlassPathSDF.segments([.move([0, 0]), .quad([bad, 0], [10, 10]), .close]), "\(bad)")
            XCTAssertNil(MetalGlassPathSDF.segments([.move([0, 0]), .cubic([0, bad], [5, 5], [10, 10]), .close]), "\(bad)")
            XCTAssertNil(MetalGlassPathSDF.segments([.move([0, 0]), .line([bad, 3]), .close]), "\(bad)")
            XCTAssertNil(MetalGlassPathSDF.segments([.move([bad, 0]), .line([1, 3]), .close]), "\(bad)")
        }
        XCTAssertNil(MetalGlassPathSDF.segments([.move([0, 0]), .quad([1e6, 1e6], [1, 0]), .close]))
        let curves = (0..<5000).map { MetalGlassPathSDF.Step.quad([Double($0), 40], [Double($0) + 1, 0]) }
        XCTAssertNil(MetalGlassPathSDF.segments([.move([0, 0])] + curves))
        XCTAssertNil(MetalGlassPathSDF.segments([]))
        XCTAssertNil(MetalGlassPathSDF.segments([.close]))
        XCTAssertNil(MetalGlassPathSDF.segments([.line([5, 5]), .line([9, 5]), .close]))
        XCTAssertEqual(MetalGlassPathSDF.segments([.line([5, 5]), .move([0, 0]), .line([4, 0]), .close]), [0, 0, 4, 0, 4, 0, 0, 0])
    }

    func testFieldSizesAndWorkAreBounded() {
        for bad in [Double.nan, .infinity, -.infinity, 1e40, -5, 0, 4097] {
            XCTAssertNil(MetalGlassPathSDF.pixelSize(width: bad, height: 100, scale: 1), "\(bad)")
            XCTAssertNil(MetalGlassPathSDF.pixelSize(width: 100, height: bad, scale: 1), "\(bad)")
        }
        XCTAssertNil(MetalGlassPathSDF.pixelSize(width: 100, height: 100, scale: .nan))
        XCTAssertEqual(MetalGlassPathSDF.pixelSize(width: 276, height: 266, scale: 2)?.width, 552)
        XCTAssertTrue(MetalGlassPathSDF.affordable(width: 552, height: 532, segments: 12))
        XCTAssertFalse(MetalGlassPathSDF.affordable(width: 4096, height: 4096, segments: MetalGlassPathSDF.segmentLimit))
    }

    func testJumpFloodStepsHalveDownToOne() {
        XCTAssertEqual(MetalGlassPathSDF.jumps(width: 552, height: 532), [512, 256, 128, 64, 32, 16, 8, 4, 2, 1])
        XCTAssertEqual(MetalGlassPathSDF.jumps(width: 3, height: 2), [2, 1])
    }

    func testHalfBitsAreBinary16() {
        XCTAssertEqual(MetalGlassPathSDF.halfBits(0.5), 0x3800)
        XCTAssertEqual(MetalGlassPathSDF.halfBits(1), 0x3c00)
        XCTAssertEqual(MetalGlassPathSDF.halfBits(512), 0x6000)
        XCTAssertEqual(MetalGlassPathSDF.halfBits(-2), 0xc000)
        XCTAssertEqual(MetalGlassPathSDF.halfBits(0), 0)
        XCTAssertEqual(MetalGlassPathSDF.halfBits(1e-7), 2)
        XCTAssertEqual(MetalGlassPathSDF.halves([0.5, 1]), [0x00, 0x38, 0x00, 0x3c])
    }

    func testContentOffscreenIsTheGlassAtA23PixelInsetRoundedUpTo64() {
        XCTAssertEqual(MetalGlassForeground.contentOffscreen(glassPixels: [200, 150, 400, 300]), [177, 127, 448, 384])
        XCTAssertEqual(MetalGlassForeground.contentOffscreen(glassPixels: [0, 0, 240, 200]), [-23, -23, 320, 256])
        XCTAssertEqual(MetalGlassForeground.contentOffscreen(glassPixels: [0, 0, 600, 120]), [-23, -23, 704, 192])
        let f = MetalGlassForeground.contentLensing
        XCTAssertEqual(f.refractionAmount, -16)
        XCTAssertEqual(f.aberrationAmount, -5)
        XCTAssertEqual(f.aberrationAngle, Double.pi / 2)
    }
}
