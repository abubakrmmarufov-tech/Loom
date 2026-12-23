import Foundation
import LoomCore
import LoomCoreAnimation
import QuartzCore

public final class LoomQuartzRenderer {
    private final class Binding {
        weak var target: CALayer?

        init(_ target: CALayer) {
            self.target = target
        }
    }

    private let targets = NSMapTable<LoomAnimationLayer, Binding>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory
    )
    private let owners = NSMapTable<CALayer, LoomAnimationLayer>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .weakMemory
    )
    private var bindingRevision = 0

    public init() {}

    public func state(of target: LoomHostLayer) -> LoomLayerState {
        guard let target = target.appKitLayer else { return LoomLayerState() }
        return LoomLayerState(positionX: target.position.x, positionY: target.position.y, opacity: Double(target.opacity))
    }

    @discardableResult public func bind(_ layer: LoomAnimationLayer, to target: LoomHostLayer) -> LoomAnimationLayer? {
        target.appKitLayer.flatMap { bind(layer, to: $0) }
    }

    @discardableResult public func bind(_ layer: LoomAnimationLayer, to target: CALayer) -> LoomAnimationLayer? {
        guard layer.isAttached else { return nil }
        unbind(layer)
        let previous = owners.object(forKey: target)
        if let previous {
            targets.removeObject(forKey: previous)
        }
        targets.setObject(Binding(target), forKey: layer)
        owners.setObject(layer, forKey: target)
        layer.synchronizeRenderer {
            withoutActions {
                let state = layer.presentation
                target.position = CGPoint(x: state.positionX, y: state.positionY)
                guard layer.isAttached, targets.object(forKey: layer)?.target === target else { return }
                target.opacity = Float(state.opacity)
            }
        }
        return previous
    }

    public func unbind(_ layer: LoomAnimationLayer) {
        bindingRevision &+= 1
        if let target = targets.object(forKey: layer)?.target {
            owners.removeObject(forKey: target)
        }
        targets.removeObject(forKey: layer)
    }

    public func render(_ updates: [LoomAnimationUpdate]) {
        guard !updates.isEmpty else { return }
        withoutActions {
            var lastLayer: LoomAnimationLayer?
            var lastBinding: Binding?
            var lastBindingRevision = bindingRevision
            for update in updates {
                guard update.layer.isAttached, update.layer.presentation[update.property] == update.value else { continue }
                if lastLayer !== update.layer || lastBindingRevision != bindingRevision {
                    lastLayer = update.layer
                    lastBindingRevision = bindingRevision
                    lastBinding = targets.object(forKey: update.layer)
                }
                guard let target = lastBinding?.target else { continue }
                switch update.property {
                case .positionX: target.position.x = CGFloat(update.value)
                case .positionY: target.position.y = CGFloat(update.value)
                case .opacity: target.opacity = Float(update.value)
                }
            }
        }
    }

    private func withoutActions(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        body()
    }
}

private struct SurfaceError: LocalizedError, CustomStringConvertible {
    let description: String
    var errorDescription: String? { description }
    init(_ description: String) { self.description = description }
}

@available(macOS 10.15, *)
public final class LoomAnimationSurface {
    public let root = CALayer()
    private let texture: MTLTexture
    private let queue: MTLCommandQueue
    private let renderer: CARenderer
    private let clearPass = MTLRenderPassDescriptor()
    private var hasFrame = false
    public var deviceID: UInt64 { texture.device.registryID }

    public static func makeLayer() -> CALayer { CALayer() }

    public init(width: Int, height: Int) throws {
        guard (1...16384).contains(width), (1...16384).contains(height) else {
            throw SurfaceError("Invalid Metal surface size \(width) × \(height)")
        }
        guard let device = MTLCreateSystemDefaultDevice() else { throw SurfaceError("Animation rendering requires a Metal device") }
        guard let queue = device.makeCommandQueue() else { throw SurfaceError("Could not create the Metal command queue") }
        self.queue = queue
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw SurfaceError("Could not allocate the \(width) × \(height) Metal texture")
        }
        self.texture = texture
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { throw SurfaceError("Could not create the sRGB color space") }
        renderer = CARenderer(mtlTexture: texture, options: [kCARendererColorSpace: colorSpace, kCARendererMetalCommandQueue: queue])
        root.anchorPoint = .zero
        root.frame = CGRect(x: 0, y: 0, width: width, height: height)
        renderer.layer = root
        renderer.bounds = root.bounds
        clearPass.colorAttachments[0].texture = texture
        clearPass.colorAttachments[0].loadAction = .clear
        clearPass.colorAttachments[0].storeAction = .store
        clearPass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
    }

    public func render() throws {
        hasFrame = false
        guard let clear = queue.makeCommandBuffer(), let encoder = clear.makeRenderCommandEncoder(descriptor: clearPass) else {
            throw SurfaceError("Could not encode the Metal surface clear")
        }
        encoder.endEncoding()
        clear.commit()
        CATransaction.flush()
        renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        renderer.addUpdate(root.bounds)
        renderer.render()
        renderer.endFrame()
        guard let barrier = queue.makeCommandBuffer() else { throw SurfaceError("Could not create the Metal frame barrier") }
        barrier.commit()
        barrier.waitUntilCompleted()
        try check(clear, "Surface clear")
        try check(barrier, "Frame barrier")
        hasFrame = true
    }

    public func pixels() throws -> [UInt8] {
        guard hasFrame else { throw SurfaceError("No completed animation frame to read") }
        if texture.storageMode == .managed {
            guard let buffer = queue.makeCommandBuffer(), let blit = buffer.makeBlitCommandEncoder() else {
                throw SurfaceError("Could not encode the Metal texture synchronization")
            }
            blit.synchronize(resource: texture)
            blit.endEncoding()
            buffer.commit()
            buffer.waitUntilCompleted()
            try check(buffer, "Texture synchronization")
        }
        let stride = texture.width * 4
        var bytes = [UInt8](repeating: 0, count: stride * texture.height)
        texture.getBytes(&bytes, bytesPerRow: stride, from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        return bytes
    }

    private func check(_ buffer: MTLCommandBuffer, _ operation: String) throws {
        guard buffer.status == .completed else {
            throw SurfaceError("\(operation) failed: \(buffer.error?.localizedDescription ?? "Metal status \(buffer.status.rawValue)")")
        }
    }
}
