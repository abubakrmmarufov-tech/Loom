import AppKit
import LoomCore

extension NSResponder: LoomFocusTarget {}
extension NSView: LoomHost {
    public var childHosts: [LoomHost] { subviews }
}
extension NSWindow: LoomHostWindow {
    public var focusTarget: LoomFocusTarget? { firstResponder }
}
extension CALayer: LoomHostLayer {}

public enum LoomColorPickerPalette {
    private static func deviceColor(_ value: UInt32, alpha: CGFloat) -> NSColor {
        NSColor(deviceRed: CGFloat((value >> 16) & 0xff) / 255, green: CGFloat((value >> 8) & 0xff) / 255, blue: CGFloat(value & 0xff) / 255, alpha: alpha)
    }

    public static func components(_ value: UInt32) -> (hue: CGFloat, saturation: CGFloat, brightness: CGFloat) {
        let color = deviceColor(value, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0
        color.getHue(&h, saturation: &s, brightness: &v, alpha: nil)
        return (h, s, v)
    }

    public static func rgb(_ value: UInt32, alpha: CGFloat) -> CGColor {
        deviceColor(value, alpha: alpha).cgColor
    }

    public static func background(_ brightness: CGFloat) -> CGColor {
        NSColor(white: brightness, alpha: 1).cgColor
    }

    public static var white: CGColor { NSColor.white.cgColor }
    public static var black: CGColor { NSColor.black.cgColor }
    public static var clear: CGColor { NSColor.clear.cgColor }
}

public enum LoomMotionPreferences {
    public static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
}

public extension LoomHost {
    var appKitView: NSView? { self as? NSView }
}

public extension LoomHostLayer {
    var appKitLayer: CALayer? { self as? CALayer }
}

public extension Element {
    var appKitLayer: CALayer? { renderObject as? CALayer }
}

public extension NSWindow {
    @_disfavoredOverload @discardableResult
    func makeFirstResponder(_ target: LoomFocusTarget?) -> Bool { makeFirstResponder(target as? NSResponder) }
}

public final class LoomOffscreenWindow {
    private let window: NSWindow

    public init(size: CGSize) {
        NSApplication.shared.setActivationPolicy(.accessory)
        window = NSWindow(contentRect: CGRect(x: -12000, y: -12000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
    }

    public func show() { window.orderFrontRegardless() }
    public func close() { window.close() }

    public func host(_ view: LoomHost?, size: CGSize? = nil) {
        if let size { window.setContentSize(size) }
        window.contentView = view?.appKitView
    }
}
