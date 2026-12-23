import Foundation
import LoomCore

enum ModalMorphCapture {
    struct Request: Equatable {
        let window: UInt32
        let screenRect: CGRect
    }

    static func hasArea(_ size: CGSize) -> Bool {
        size.width >= 1 && size.height >= 1
    }

    static func request(rect: CGRect, windowNumber: Int?, screenRect: (CGRect) -> CGRect) -> Request? {
        guard let windowNumber, hasArea(rect.size), let window = UInt32(exactly: windowNumber) else { return nil }
        return Request(window: window, screenRect: screenRect(rect))
    }

    static func controlImage<Image>(isAttached: Bool, size: CGSize, hasChildren: Bool, contents: () -> Image?, capture: () -> Image?) -> Image? {
        guard isAttached, hasArea(size) else { return nil }
        if !hasChildren, let image = contents() { return image }
        return capture()
    }

    static func snapshot<Image>(size: CGSize, cached: () -> Image?, isBlank: (Image) -> Bool, rendered: () -> Image?) -> Image? {
        guard hasArea(size) else { return nil }
        if let image = cached(), !isBlank(image) { return image }
        return rendered()
    }
}
