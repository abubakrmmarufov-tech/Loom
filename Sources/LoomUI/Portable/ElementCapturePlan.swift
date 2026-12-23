import Foundation
import LoomGeometry

public enum LoomElementCapturePlan {
    public static func canvasFrame(pixelWidth: Int, pixelHeight: Int) -> CGRect {
        CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight)
    }

    public static func shouldGenerateMipmaps(mipmapped: Bool, mipmapLevelCount: Int) -> Bool {
        mipmapped && mipmapLevelCount > 1
    }

    public static func drawOriginOffset(bounds: CGRect) -> CGPoint {
        CGPoint(x: -bounds.minX, y: -bounds.minY)
    }

    public static func shouldFilterAlpha(hasMorphology: Bool, anySublayerFilters: @autoclosure () -> Bool) -> Bool {
        hasMorphology || anySublayerFilters()
    }
}
