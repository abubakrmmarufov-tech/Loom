import XCTest
import LoomUI

final class ChartLegendChipLayoutTests: XCTestCase {
    func testVisibilityAndTitleFromOutsideLoomUI() {
        XCTAssertFalse(ChartLegendChipLayout.shouldRender(seriesCount: 1, width: 200))
        XCTAssertFalse(ChartLegendChipLayout.shouldRender(seriesCount: 2, width: 1))
        XCTAssertTrue(ChartLegendChipLayout.shouldRender(seriesCount: 2, width: 120))
        XCTAssertEqual(ChartLegendChipLayout.displayTitle("Joined", active: true), "✓ Joined")
        XCTAssertEqual(ChartLegendChipLayout.displayTitle("Joined", active: false), "Joined")
    }

    func testGlassAndFlatStylesKeepThePublicGeometryEvenWhenTheSheenIsHidden() {
        let glass = ChartLegendChipLayout.chipStyle(width: 80, height: 28, isGlass: true, active: true)
        let expected = ChartLegendChipLayout.ChipStyle(cornerRadius: 14, borderWidth: 1, showsSheen: true,
                                                       sheenFrame: .init(x: 1, y: 1, width: 78, height: 26), sheenCornerRadius: 13)
        XCTAssertEqual(glass, expected)
        let disabled = ChartLegendChipLayout.chipStyle(width: 80, height: 28, isGlass: true, active: false)
        XCTAssertFalse(disabled.showsSheen)
        XCTAssertEqual(disabled.sheenFrame, glass.sheenFrame)
        XCTAssertEqual(disabled.sheenCornerRadius, glass.sheenCornerRadius)
        let flat = ChartLegendChipLayout.chipStyle(width: 1, height: 24, isGlass: false, active: true)
        XCTAssertEqual(flat.cornerRadius, 6)
        XCTAssertEqual(flat.borderWidth, 0)
        XCTAssertFalse(flat.showsSheen)
        XCTAssertEqual(flat.sheenFrame.width, 0)
        XCTAssertEqual(ChartLegendChipLayout.chipStyle(width: 60, height: 24, isGlass: false, active: false).borderWidth, 1)
    }

    func testGlassBorderOpacities() {
        XCTAssertEqual(ChartLegendChipLayout.glassActiveBorderAlpha(isDark: true), ChartLegendChipLayout.glassBorderDarkAlpha)
        XCTAssertEqual(ChartLegendChipLayout.glassActiveBorderAlpha(isDark: false), ChartLegendChipLayout.glassBorderLightAlpha)
        XCTAssertEqual(ChartLegendChipLayout.glassBorderDarkAlpha, 0.22)
        XCTAssertEqual(ChartLegendChipLayout.glassBorderLightAlpha, 0.38)
        XCTAssertEqual(ChartLegendChipLayout.inactiveGlassBorderAlpha, 0.55)
    }

    func testLabelFrameAndShakeConstants() {
        let rect = ChartLegendChipLayout.labelFrame(chipWidth: 81, chipHeight: 29, labelWidth: 40, labelHeight: 14)
        XCTAssertEqual(rect.origin.x, 20)
        XCTAssertEqual(rect.origin.y, 7)
        XCTAssertEqual(rect.width, 40)
        XCTAssertEqual(rect.height, 14)
        XCTAssertEqual(ChartLegendChipLayout.shakeValues, [0, -5, 5, -3.5, 3.5, -1.5, 0])
        XCTAssertEqual(ChartLegendChipLayout.shakeDuration, 0.28)
        XCTAssertEqual(ChartLegendChipLayout.shakeKey, "chartLegendShake")
    }
}
