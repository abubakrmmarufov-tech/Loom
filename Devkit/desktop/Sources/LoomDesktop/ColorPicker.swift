import CLoomHost
import Foundation
import LoomCore

struct ColorPickerLayout {
    let plane: CGRect
    let bar: CGRect

    init(_ size: CGSize) {
        plane = CGRect(x: 0, y: 0, width: size.width, height: max(0, size.height - 40))
        bar = CGRect(x: 42, y: size.height - 40, width: max(0, size.width - 84), height: 29)
    }

    func knob(hue: Double, saturation: Double) -> CGRect {
        let side: CGFloat = 45
        let x = plane.width * CGFloat(hue) - side / 2, y = plane.height * CGFloat(1 - saturation) - side / 2
        return CGRect(x: max(0, min(x, plane.width - side)), y: max(0, min(y, plane.height - side)), width: side, height: side)
    }

    func pointer(brightness: Double) -> CGRect {
        CGRect(x: bar.minX + bar.width * CGFloat(1 - brightness) - 6, y: bar.minY - 6, width: 12, height: 42)
    }
}

final class ColorPicker {
    private enum Part { case color, brightness }

    private(set) var hue = 0.0
    private(set) var saturation = 1.0
    private(set) var brightness = 1.0
    private var applied: UInt32?
    private var part = Part.color

    static func of(_ e: Element) -> ColorPicker {
        let picker = e.renderObject as? ColorPicker ?? ColorPicker()
        e.renderObject = picker
        picker.apply(e.style.markers.asString)
        return picker
    }

    var ink: Ink { Ink(h: hue, s: saturation, v: brightness, a: 1) }
    private var rgb: UInt32 { ink.packed >> 8 }

    var hex: String {
        let digits = String(rgb, radix: 16)
        return "#" + String(repeating: "0", count: 6 - digits.count) + digits
    }

    private static func rgb(_ text: String) -> UInt32? {
        let digits = (text.hasPrefix("#") ? text.dropFirst() : text[...]).prefix(6)
        guard digits.utf8.count == 6, digits.allSatisfy(\.isHexDigit) else { return nil }
        return UInt32(digits, radix: 16)
    }

    private func apply(_ text: String?) {
        guard let color = text.flatMap(Self.rgb), color != applied else { return }
        applied = color
        if color != rgb { (hue, saturation, brightness) = Ink(rgb: color).hsb }
    }

    func press(_ p: CGPoint, in size: CGSize) -> String {
        let layout = ColorPickerLayout(size)
        let onBar = layout.bar.contains(p) || layout.pointer(brightness: brightness).contains(p)
        part = onBar && layout.bar.width > 0 ? .brightness : .color
        pick(p, layout)
        return hex
    }

    func drag(to p: CGPoint, in size: CGSize) -> String? {
        let before = rgb
        pick(CGPoint(x: part == .color ? max(1, p.x) : p.x, y: p.y), ColorPickerLayout(size))
        return rgb == before ? nil : hex
    }

    private func pick(_ p: CGPoint, _ layout: ColorPickerLayout) {
        func unit(_ v: CGFloat) -> Double { v > 0 ? min(1, Double(v)) : 0 }
        switch part {
        case .color:
            guard layout.plane.width > 0, layout.plane.height > 0 else { return }
            hue = unit(p.x / layout.plane.width)
            saturation = unit(1 - p.y / layout.plane.height)
        case .brightness:
            guard layout.bar.width > 0 else { return }
            brightness = unit(1 - (p.x - layout.bar.minX) / layout.bar.width)
        }
    }

    func paint(_ c: Canvas, _ bounds: CGRect, clip: Radii?) {
        if let clip { return c.clipping(bounds, clip) { paint($0, bounds, clip: nil) } }
        let layout = ColorPickerLayout(bounds.size)
        let white = Ink(1, 1, 1), black = Ink(0, 0, 0), gray = Ink(brightness, brightness, brightness)
        c.fill(CGRect(x: 0, y: layout.plane.height, width: bounds.width, height: bounds.height - layout.plane.height), gray)
        if layout.plane.height > 0 {
            let hues = (0...6).map { (at: Double($0) / 6, ink: Ink(h: Double($0) / 6, s: 1, v: brightness, a: 1)) }
            c.fill(layout.plane, Radii(), nil, gradient: Gradient(stops: hues, angle: 90))
            c.fill(layout.plane, Radii(), nil, gradient: Gradient(stops: [(0, gray.opaque(0)), (1, gray)], angle: 180))
        }
        if layout.bar.width > 0 {
            let full = Ink(h: hue, s: saturation, v: 1, a: 1)
            c.fill(layout.bar, Radii(14.5).clamped(layout.bar.size), nil, gradient: Gradient(stops: [(0, full), (1, black)], angle: 90), border: 1, borderInk: white)
        }
        if layout.plane.height > 0 {
            let knob = layout.knob(hue: hue, saturation: saturation)
            c.shadow(knob.insetBy(dx: 4, dy: 4), radius: 18.5, dx: 0, dy: 0.75, blur: 1.125, black.faded(0.25))
            c.fill(knob.insetBy(dx: 3, dy: 3), Radii(19.5), ink, border: 1, borderInk: white)
        }
        guard layout.bar.width > 0 else { return }
        let pointer = layout.pointer(brightness: brightness)
        c.clipping(pointer, Radii()) { c in
            let left = Double(pointer.minX) + 0.5, right = Double(pointer.maxX) - 0.5, top = Double(pointer.minY) + 0.5, bottom = Double(pointer.maxY) - 0.5
            for (base, tip) in [(top, top + 6), (bottom, bottom - 6)] {
                loom_path_begin()
                c.move(left, base)
                c.line(right, base)
                c.line((left + right) / 2, tip)
                loom_path_close()
                loom_path_fill(black.faded(c.alpha).packed, false)
                loom_path_stroke(white.faded(c.alpha).packed, Float(c.t.magnitude), 0, 0)
            }
        }
    }
}
