import Foundation
import LoomGeometry

public enum LoomContextTextPlan {
    public static func shouldSmoothFonts(ctmA: CGFloat, ctmB: CGFloat) -> Bool {
        hypot(ctmA, ctmB) <= 1
    }

    public static func visibleGlyphRect(dirtyRect: CGRect, origin: CGPoint) -> CGRect {
        dirtyRect.offsetBy(dx: -origin.x, dy: -origin.y)
    }

    public static func shouldDrawGlyphs(length: Int) -> Bool {
        length > 0
    }
}
