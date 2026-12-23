import Foundation
import LoomGeometry

enum LoomGlassTemplatePlan {
    static let side: CGFloat = 64
    static let cacheLimit = 32
    static let backdropFilterName = "glassBackground"

    static var templateBounds: CGRect {
        CGRect(x: 0, y: 0, width: side, height: side)
    }

    static var templateCornerRadius: CGFloat {
        side / 2
    }

    static func adaptiveAppearanceValue(dark: Bool) -> Int {
        dark ? 2 : 1
    }

    static func shouldEvictCache(count: Int) -> Bool {
        count >= cacheLimit
    }

    static func isCustomSDFLayer(className: String) -> Bool {
        className.hasSuffix("SDFLayer") && !className.hasPrefix("CA")
    }

    static func isPortalLayer(className: String) -> Bool {
        className.hasSuffix("SDFPortalLayer")
    }

    static func matchesTemplateSize(_ frame: CGRect) -> Bool {
        frame == templateBounds
    }

    static func matchesTemplateCornerRadius(_ radius: CGFloat) -> Bool {
        radius == templateCornerRadius
    }
}
