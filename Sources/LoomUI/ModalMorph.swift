import Foundation
import LoomCore
import LoomNavigation

public final class LoomModalMorph {
    public static let allCorners = LoomModalTransition.allCorners

    public static var reduceMotion: () -> Bool = systemReducesMotion
    public static var captureScreenRect: ((CGRect, UInt32) -> CGImage?)?
    public static var primaryScreenHeight: () -> CGFloat? = systemScreenHeight
    public static var durationScale: () -> Double = { 1 }
    public static var beep: () -> Void = systemBeep

    private let transition: LoomModalTransition

    init(_ transition: LoomModalTransition) {
        self.transition = transition
    }

    public var isOpening: Bool { transition.isOpening }
    public var presentedOpeningFrame: CGRect? { transition.presentedOpeningFrame }

    public func retarget(to modal: CGRect, contentSize: CGSize) {
        transition.retarget(to: modal, contentSize: contentSize)
    }

    public func cancel() {
        transition.cancel()
    }

    static func image(_ request: ModalMorphCapture.Request) -> CGImage? {
        if let captureScreenRect { return captureScreenRect(request.screenRect, request.window) }
        return capture(LoomModalMorphGeometry.cgScreenRect(nsRect: request.screenRect, primaryScreenHeight: primaryScreenHeight()), window: request.window)
    }

    package static func capture(_ cg: CGRect, window: UInt32) -> CGImage? {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else {
            return nil
        }
        typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let create = unsafeBitCast(symbol, to: Fn.self)
        guard let image = create(cg, 8, window, 1)?.takeRetainedValue(), image.width > 0 else {
            return nil
        }
        return image
    }

    static func isMostlyBlank(_ image: CGImage) -> Bool {
        let side = LoomModalMorphGeometry.blankSampleSide
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return false
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let sample = ctx.makeImage(), let data = sample.dataProvider?.data else { return false }
        return LoomModalMorphGeometry.isMostlyBlank(pixels: data as Data, width: side, height: side, bytesPerRow: sample.bytesPerRow)
    }
}
