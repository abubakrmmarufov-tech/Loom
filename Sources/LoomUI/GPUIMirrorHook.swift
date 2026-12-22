#if (DEBUG || LOOM_BENCH) && os(macOS)
import AppKit

enum GPUIMirrorKind: UInt8 {
    case plain, shape, gradient, replicator, emitter, transform, material, native, backdrop
    var isSpecial: Bool { self != .plain && self != .transform && self != .native && self != .backdrop }
}

struct GPUIMirrorNode {
    let layer: CALayer
    let shown: CALayer
    let kind: GPUIMirrorKind
    var space: GPUIMirrorSpace
    var bounds: CGRect
    var still: LoomLayer?
    var rect: CGRect { space.rect(bounds) }
    var radii: GPUIRadii {
        if kind == .material, #available(macOS 26.0, *), let glass = layer.delegate as? NSGlassEffectView {
            return space.radii(glass.cornerRadius, corners: .init(rawValue: 15), size: bounds.size)
        }
        if let still { return space.radii(still.modelCornerRadius, corners: still.modelMaskedCorners, size: bounds.size) }
        return space.radii(shown.cornerRadius, corners: shown.maskedCorners, size: bounds.size)
    }
}

enum GPUIMirrorPainted {
    case unsupported
    case paint
    case subtree
}

protocol GPUIMirrorHook: AnyObject {
    func paint(_ node: GPUIMirrorNode, in mirror: GPUIMirror) -> GPUIMirrorPainted
    func clip(_ mask: CALayer, of owner: GPUIMirrorNode, in mirror: GPUIMirror) -> (rect: CGRect, radii: GPUIRadii)?
    func shown(_ layer: CALayer, delay: Double, in mirror: GPUIMirror) -> CALayer?
}

extension GPUIMirrorHook {
    func clip(_ mask: CALayer, of owner: GPUIMirrorNode, in mirror: GPUIMirror) -> (rect: CGRect, radii: GPUIRadii)? { nil }
    func shown(_ layer: CALayer, delay: Double, in mirror: GPUIMirror) -> CALayer? { nil }
}
#endif
