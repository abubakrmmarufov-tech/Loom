import Foundation
import LoomGeometry

public enum LoomModalViewPlan {
    public static let defaultCornerRadius: CGFloat = 20
    public static let shadowBlurRadius: CGFloat = 20
    public static let shadowAlpha: CGFloat = 0.3

    public static func borderWidth(scale: CGFloat) -> CGFloat {
        1 / scale
    }

    public static func shouldStripBorder(fullScreen: Bool, contentBelowBackground: Bool) -> Bool {
        fullScreen || contentBelowBackground
    }

    public static func shouldPassThroughHit(blocksScroll: Bool, hitIsChrome: Bool) -> Bool {
        blocksScroll || !hitIsChrome
    }

    public static func isPresented(hasSuperview: Bool, isClosing: Bool) -> Bool {
        hasSuperview && !isClosing
    }
}
