import Foundation
import LoomGeometry

public enum LoomChartLegendLayerPlan {
    public static let titleFontSize: CGFloat = 14
    public static let sheenTopAlpha: CGFloat = 0.24
    public static let sheenBottomAlpha: CGFloat = 0.0
    public static let sheenLocations: [Double] = [0, 0.6]

    public static func shouldRenderOnLayout(boundsWidth: CGFloat) -> Bool {
        boundsWidth > 0
    }

    public static func resolvedScale(contentsScale: CGFloat) -> CGFloat {
        max(1, contentsScale)
    }

    public static func canShakeChip(index: Int, count: Int) -> Bool {
        index >= 0 && index < count
    }
}
