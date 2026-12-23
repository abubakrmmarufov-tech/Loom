import Foundation
import LoomGeometry

enum LoomChartPreviewLayerPlan {
    static let clipCornerRadius: CGFloat = 9
    static let frameBorderWidth: CGFloat = 1.5

    static func canLayout(size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
    }

    static func canRender(size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width > 1 && size.height > 1
    }
}
