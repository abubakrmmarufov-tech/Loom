#if (DEBUG || LOOM_BENCH) && os(macOS)
import AppKit
import LoomCore

final class GPUIFlatScene: GPUIDrawing {
    indirect enum Part {
        case quad(GPUIQuad)
        case image(CGImage, CGRect, source: CGRect, radius: Float, opacity: Float)
        case text(GPUIText, CGRect)
        case group(Float, [Part])

        func fits(in bounds: CGRect) -> Bool {
            switch self {
            case let .quad(quad): return bounds.contains(quad.rect)
            case let .image(_, rect, _, _, _), let .text(_, rect): return bounds.contains(rect)
            case let .group(_, parts): return parts.allSatisfy { $0.fits(in: bounds) }
            }
        }
    }

    static var enabled = GPUIText.enabled && ProcessInfo.processInfo.environment["LOOM_GPUI_SCENE"] != "0"
    private(set) static var made = 0
    private(set) static var pictures = 0

    let size: CGSize
    let parts: [Part]
    let needsClip: Bool
    private let ops: [DrawOp]
    private let scale: CGFloat
    private let space: CGColorSpace
    private(set) lazy var picture: CGImage? = Flattener.draw(ops, size: size, scale: scale, space: space)

    init(_ ops: [DrawOp], size: CGSize, scale: CGFloat, space: CGColorSpace) {
        self.ops = ops
        self.size = size
        self.scale = scale
        self.space = space
        parts = Self.parts(ops, scale: scale, space: space)
        let bounds = CGRect(origin: .zero, size: size)
        needsClip = !parts.allSatisfy { $0.fits(in: bounds) }
        Self.made += 1
    }

    func natural(_ shown: CALayer) -> CGSize { size }

    private static func parts(_ ops: [DrawOp], scale: CGFloat, space: CGColorSpace) -> [Part] {
        var parts: [Part] = []
        parts.reserveCapacity(ops.count)
        for op in ops {
            if case let .translucent(_, opacity, inner) = op {
                if opacity > 0 { parts.append(.group(Float(opacity), Self.parts(inner, scale: scale, space: space))) }
            } else if let part = native(op, scale: scale) ?? drawn(op, scale: scale, space: space) {
                parts.append(part)
            }
        }
        return parts
    }

    private static func native(_ op: DrawOp, scale: CGFloat) -> Part? {
        switch op {
        case let .fill(rect, color, radius, ellipse):
            guard !ellipse || rect.width == rect.height else { return nil }
            let limit = min(rect.width, rect.height) / 2
            return .quad(GPUIQuad(rect: rect, radii: GPUIRadii(all: Float(ellipse ? limit : max(0, min(radius, limit)))), fill: GPUIColor.packed(color)))
        case let .drawnFill(rect, color, corners):
            guard !corners.masked else { return nil }
            let limit = min(rect.width, rect.height) / 2
            func radius(_ value: CGFloat) -> Float { Float(max(0, min(value, limit))) }
            let radii = GPUIRadii(topLeft: radius(corners.topLeading), topRight: radius(corners.topTrailing), bottomRight: radius(corners.bottomTrailing), bottomLeft: radius(corners.bottomLeading))
            return .quad(GPUIQuad(rect: rect, radii: radii, fill: GPUIColor.packed(color)))
        case let .stroke(rect, color, width, radius):
            let inner = min(radius, min(rect.width, rect.height) / 2 - width / 2)
            return .quad(GPUIQuad(rect: rect, radii: GPUIRadii(all: Float(inner > 0 ? inner + width / 2 : 0)), borderWidth: Float(width), border: GPUIColor.packed(color)))
        case let .text(rect, box, color, inset, align):
            return GPUIText.make(box, color: color, in: rect, inset: inset, align: align, scale: scale).map { .text($0.text, $0.rect) }
        case let .image(rect, image, mode, density, opacity, radius):
            return Self.image(image, in: rect, mode: mode, density: density, opacity: opacity, radius: radius)
        case let .vector(rect, vector, _, current, tint):
            guard isWhole(rect, scale: scale), let image = LoomVectorRender.raster(vector, size: rect.size, scale: scale, current: current, tint: tint) else { return nil }
            return .image(image, rect, source: CGRect(x: 0, y: 0, width: 1, height: 1), radius: 0, opacity: 1)
        case .translucent:
            return nil
        }
    }

    private static func isWhole(_ rect: CGRect, scale: CGFloat) -> Bool {
        [rect.minX, rect.minY, rect.width, rect.height].allSatisfy { abs(($0 * scale).rounded() - $0 * scale) < 0.001 }
    }

    private static func image(_ image: CGImage, in rect: CGRect, mode: String, density: CGFloat, opacity: CGFloat, radius: CGFloat) -> Part? {
        guard LoomImageTransform.slice(mode) == nil, LoomImageTransform.nine(mode) == nil, image.width > 0, image.height > 0 else { return nil }
        let natural = CGSize(width: CGFloat(image.width) / density, height: CGFloat(image.height) / density)
        let bounds = CGRect(origin: .zero, size: rect.size)
        let full = LoomImageTransform.drawRect(natural, in: bounds, mode: mode.isEmpty ? "fit" : mode)
        let shown = radius > 0 || ImageLayer.clips(mode) ? full.intersection(bounds) : full
        guard full.width > 0, full.height > 0, !shown.isNull, radius == 0 || shown == bounds else { return nil }
        let source = CGRect(x: (shown.minX - full.minX) / full.width, y: (full.maxY - shown.maxY) / full.height, width: shown.width / full.width, height: shown.height / full.height)
        let target = CGRect(x: rect.minX + shown.minX, y: rect.minY + bounds.maxY - shown.maxY, width: shown.width, height: shown.height)
        return .image(image, target, source: source, radius: Float(radius), opacity: Float(opacity))
    }

    private static func drawn(_ op: DrawOp, scale: CGFloat, space: CGColorSpace) -> Part? {
        guard !op.rect.isEmpty else { return nil }
        let left = (op.rect.minX * scale).rounded(.down) / scale, top = (op.rect.minY * scale).rounded(.down) / scale
        let size = CGSize(width: (op.rect.maxX * scale).rounded(.up) / scale - left, height: (op.rect.maxY * scale).rounded(.up) / scale - top)
        let local = [op.offsetBy(dx: -left, dy: -top)]
        let image = FlatImageKey(local, size: size, scale: scale, space: space).map { $0.image(local, size: size, scale: scale) } ?? Flattener.draw(local, size: size, scale: scale, space: space)
        guard let image else { return nil }
        pictures += 1
        let rect = CGRect(x: left, y: top, width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        return .image(image, rect, source: CGRect(x: 0, y: 0, width: 1, height: 1), radius: 0, opacity: 1)
    }
}
#endif
