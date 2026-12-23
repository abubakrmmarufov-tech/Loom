import Foundation
import LoomCore
import LoomGeometry

public enum ChartLegendChipLayout {
    public static let shakeValues: [Double] = [0, -5, 5, -3.5, 3.5, -1.5, 0]
    public static let shakeDuration: Double = 0.28
    public static let shakeKey = "chartLegendShake"
    public static let fontSize: CGFloat = 14
    public static let glassBorderLightAlpha = CGFloat(ChartLegendChip.glassBorderLightAlpha)
    public static let glassBorderDarkAlpha = CGFloat(ChartLegendChip.glassBorderDarkAlpha)
    public static let inactiveGlassBorderAlpha = CGFloat(ChartLegendChip.inactiveGlassBorderAlpha)

    public struct ChipStyle: Equatable {
        public let cornerRadius: CGFloat
        public let borderWidth: CGFloat
        public let showsSheen: Bool
        public let sheenFrame: LoomRect
        public let sheenCornerRadius: CGFloat

        public init(cornerRadius: CGFloat, borderWidth: CGFloat, showsSheen: Bool, sheenFrame: LoomRect, sheenCornerRadius: CGFloat) {
            self.cornerRadius = cornerRadius
            self.borderWidth = borderWidth
            self.showsSheen = showsSheen
            self.sheenFrame = sheenFrame
            self.sheenCornerRadius = sheenCornerRadius
        }
    }

    public static func shouldRender(seriesCount: Int, width: CGFloat) -> Bool {
        ChartLegendChip.shouldRender(seriesCount: seriesCount, width: width)
    }

    public static func displayTitle(_ fittedTitle: String, active: Bool) -> String {
        ChartLegendChip.displayTitle(fittedTitle, active: active)
    }

    public static func glassActiveBorderAlpha(isDark: Bool) -> CGFloat {
        CGFloat(ChartLegendChip.glassActiveBorderAlpha(isDark: isDark))
    }

    public static func chipStyle(width: CGFloat, height: CGFloat, isGlass: Bool, active: Bool) -> ChipStyle {
        let style = ChartLegendChip.geometry(width: width, height: height, glass: isGlass, active: active)
        let frame = style.sheen.frame
        return ChipStyle(cornerRadius: style.cornerRadius, borderWidth: style.borderWidth, showsSheen: style.showsSheen,
                         sheenFrame: LoomRect(x: frame.origin.x, y: frame.origin.y, width: frame.size.width, height: frame.size.height),
                         sheenCornerRadius: style.sheen.cornerRadius)
    }

    public static func labelFrame(chipWidth: CGFloat, chipHeight: CGFloat, labelWidth: CGFloat, labelHeight: CGFloat) -> LoomRect {
        let lx = floor((chipWidth - labelWidth) * 0.5)
        let ly = floor((chipHeight - labelHeight) * 0.5)
        return LoomRect(x: lx, y: ly, width: labelWidth, height: labelHeight)
    }
}
