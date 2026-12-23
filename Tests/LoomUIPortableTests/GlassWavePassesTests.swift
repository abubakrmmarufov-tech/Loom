import LoomCore
@testable import LoomUI
import XCTest

final class GlassWavePassesTests: XCTestCase {
    private func spec(_ fields: [String: Value]) -> LoomGlassWaveSpec { LoomGlassWaveSpec(.record(LoomRecord(fields))) }

    func testBothEndsTakeTheFirstColorWhenTheSecondIsMissing() {
        let two = spec(["colors": .list([.string("red"), .string("blue")])])
        XCTAssertEqual([two.color(at: 0), two.color(at: 1)], [.string("red"), .string("blue")])
        let one = spec(["colors": .list([.string("red")])])
        XCTAssertEqual([one.color(at: 0), one.color(at: 1)], [.string("red"), .string("red")])
        XCTAssertEqual([spec([:]).color(at: 0), spec([:]).color(at: 1)], [.null, .null])
    }

    func testPicturesAreAsLargeAsTheLayerAndTheMaskOfABarIsNarrow() throws {
        let bar = try XCTUnwrap(LoomGlassWaveRaster(size: CGSize(width: 100.2, height: 40.1), scale: 2, disc: false))
        XCTAssertEqual([bar.width, bar.height, bar.maskWidth], [201, 81, 101])
        let disc = try XCTUnwrap(LoomGlassWaveRaster(size: CGSize(width: 100.2, height: 40.1), scale: 2, disc: true))
        XCTAssertEqual([disc.width, disc.height, disc.maskWidth], [201, 81, 201])
    }

    func testEmptyAndHugeLayersHaveNoPicture() {
        for size in [CGSize(width: 0, height: 10), CGSize(width: 10, height: 0)] {
            XCTAssertNil(LoomGlassWaveRaster(size: size, scale: 2, disc: false))
        }
        XCTAssertNil(LoomGlassWaveRaster(size: CGSize(width: 10, height: 10), scale: 0, disc: false))
        XCTAssertNotNil(LoomGlassWaveRaster(size: CGSize(width: 4096, height: 4096), scale: 2, disc: false))
        XCTAssertNil(LoomGlassWaveRaster(size: CGSize(width: 4097, height: 10), scale: 2, disc: false))
        XCTAssertNil(LoomGlassWaveRaster(size: CGSize(width: 10, height: 4097), scale: 2, disc: false))
    }

    func testTheAtlasGoesRoundItsPhasesAndIsFreshOnlyOnce() {
        let layout = LoomGlassWaveLayout.atlasLayout([(30, 10), (15, 10)])
        var cycle = LoomGlassWaveCycle(layout.slots)
        XCTAssertTrue(cycle.isFresh)
        var seen: [[LoomGlassWaveSlot]] = []
        for _ in 0..<4 {
            seen.append(cycle.current)
            XCTAssertEqual(cycle.current, cycle.current)
            cycle.advance()
            XCTAssertFalse(cycle.isFresh)
        }
        XCTAssertEqual(seen, layout.slots + [layout.slots[0]])
    }

    func testTheMaskIsAPillWithAFadeBelowIt() {
        let wide = LoomGlassWaveMaskLayout(size: CGSize(width: 200, height: 60), spec: spec(["rest": .double(40)]))
        XCTAssertEqual(wide.bar, CGRect(x: 0, y: 0, width: 200, height: 40))
        XCTAssertEqual(wide.cornerRadius, 20)
        XCTAssertEqual(wide.overflow, CGRect(x: 0, y: 40, width: 200, height: 20))
        XCTAssertEqual(wide.stops, [0, 0.05, 0.1, 0.9, 0.95, 1])
        let narrow = LoomGlassWaveMaskLayout(size: CGSize(width: 20, height: 30), spec: spec(["rest": .double(40)]))
        XCTAssertEqual(narrow.cornerRadius, 10)
        XCTAssertEqual(narrow.overflow, CGRect(x: 0, y: 40, width: 20, height: 0))
        XCTAssertEqual(narrow.stops, [0, 0.125, 0.25, 0.75, 0.875, 1])
    }
}
