import Foundation
import LoomGeometry

public enum LoomProgressControlPlan {
    public static let cacheByteLimit = 4 << 20
    public static let cacheCountLimit = 256
    public static let minMorphAlpha: CGFloat = 0.001
    public static let minStemLength: CGFloat = 0.5

    public static func shouldDrawRing(alpha: CGFloat, cutout: Bool) -> Bool {
        alpha > 0 && !cutout
    }

    public static func isEmptyRingPart(alpha: CGFloat, cutout: Bool, hasBadge: Bool) -> Bool {
        !shouldDrawRing(alpha: alpha, cutout: cutout) && !hasBadge
    }

    public static func clampedAlpha(_ alpha: CGFloat) -> CGFloat {
        min(1, alpha)
    }

    public static func ringCenterY(diameter: CGFloat, scale: CGFloat) -> CGFloat {
        floor(diameter / 2 * scale) / scale
    }

    public static func shouldScaleAroundCenter(scale: CGFloat) -> Bool {
        scale != 1
    }

    public static func shouldDrawMorph(alpha: CGFloat) -> Bool {
        alpha > minMorphAlpha
    }

    public static func shouldDrawStem(includeStem: Bool, length: CGFloat) -> Bool {
        includeStem && length > minStemLength
    }
}
