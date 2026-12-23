import Foundation
import LoomGeometry
import LoomCore
import QuartzCore

extension CALayer: LoomCaptureLayer {}

typealias LoomLayerCopyLimit = LoomCaptureLimit<CALayer>
typealias LoomLayerCopy = LoomCaptureTree<CALayer, LoomCapturedProperties>

extension LoomLayerCopy {
    static func filtersAlpha(_ layer: CALayer) -> Bool {
        LoomElementCapturePlan.shouldFilterAlpha(
            hasMorphology: (layer as? LoomLayer)?.surface?.morphology != nil,
            anySublayerFilters: (layer.sublayers ?? []).contains { filtersAlpha($0) }
        )
    }

    convenience init?(_ layer: CALayer, presentation: Bool, limit: LoomLayerCopyLimit? = nil) {
        self.init(layer, limit: limit) { LoomCapturedProperties($0, presentation: presentation) }
    }

    func make() -> CALayer {
        make { $0.make() }
    }
}

struct LoomCapturedProperties {
    private let kind: LoomCaptureNodeKind
    private var values: [(String, Any)] = []
    private var contents: Any?
    private var filters: [Any]?
    #if (DEBUG || LOOM_BENCH) && os(macOS)
    private var blend: Any?
    #endif

    init?(_ layer: CALayer, presentation: Bool) {
        guard let classified = LoomCaptureNodePolicy.classify(
            isSkippedLayer: layer is CAReplicatorLayer || layer is CAEmitterLayer || layer is CAMetalLayer || layer is CATransformLayer,
            isShapeLayer: layer is CAShapeLayer,
            isGradientLayer: layer is CAGradientLayer
        ) else { return nil }
        let shown = presentation ? layer.presentation() ?? layer : layer
        let includeCornerCurve: Bool
        if #available(macOS 10.15, *) {
            includeCornerCurve = true
        } else {
            includeCornerCurve = false
        }
        kind = classified
        let keys = LoomCaptureKeyPolicy.keys(for: kind, includeCornerCurve: includeCornerCurve)
        for key in keys { if let value = shown.value(forKey: key) { values.append((key, value)) } }
        if let held = shown.contents {
            let type = CFGetTypeID(held as AnyObject)
            if LoomCaptureNodePolicy.shouldCopyRawContents(isCGImage: type == CGImage.typeID, isIOSurface: type == IOSurfaceGetTypeID()) {
                contents = held
            } else if let image = Self.drawn(layer) {
                contents = image
            }
        }
        #if (DEBUG || LOOM_BENCH) && os(macOS)
        if contents == nil { contents = (layer as? TextLayer)?.gpuiText?.picture ?? (layer as? LoomGPUIOverlay)?.drawing?.picture }
        #endif
        filters = layer.filters.map { $0.map { ($0 as? NSObject)?.copy() ?? $0 } }
        #if (DEBUG || LOOM_BENCH) && os(macOS)
        if LoomHeadless.enabled { blend = layer.compositingFilter }
        #endif
    }

    private static func drawn(_ layer: CALayer) -> CGImage? {
        let scale = layer.contentsScale
        let (width, height) = LoomCaptureCanvasGeometry.pixelSize(boundsSize: layer.bounds.size, scale: scale)
        guard LoomShaderTextureSpec.valid(width, height), let ctx = LoomShaderState.context(width, height) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: scale, y: -scale)
        let originOffset = LoomElementCapturePlan.drawOriginOffset(bounds: layer.bounds)
        ctx.translateBy(x: originOffset.x, y: originOffset.y)
        layer.draw(in: ctx)
        return ctx.makeImage()
    }

    func make() -> CALayer {
        let layer: CALayer
        switch kind {
        case .plain: layer = LoomShaderSource()
        case .shape: layer = LoomCapturedShape()
        case .gradient: layer = LoomCapturedGradient()
        }
        for (key, value) in values { layer.setValue(value, forKey: key) }
        layer.contents = contents
        layer.filters = filters
        #if (DEBUG || LOOM_BENCH) && os(macOS)
        if let blend { layer.compositingFilter = blend }
        #endif
        return layer
    }
}

private final class LoomCapturedShape: CAShapeLayer {
    override func action(forKey event: String) -> CAAction? { NSNull() }
}

private final class LoomCapturedGradient: CAGradientLayer {
    override func action(forKey event: String) -> CAAction? { NSNull() }
}

enum LoomElementCapture {
    static let idle = LoomCaptureRendererCache<CARenderer>.idle
    private static var cache = LoomCaptureRendererCache<CARenderer>()
    private static var release: DispatchWorkItem?
    static var renderersMade: Int { cache.renderersMade }

    private static func renderer(_ texture: MTLTexture, device: MTLDevice, queue: MTLCommandQueue) -> CARenderer {
        guard #available(macOS 10.14, *) else { return CARenderer(mtlTexture: texture, options: [kCARendererColorSpace: LoomRasterSpace.sRGB]) }
        return cache.acquire(
            device: ObjectIdentifier(device),
            reuse: { $0.setDestination(texture) },
            make: { CARenderer(mtlTexture: texture, options: [kCARendererColorSpace: LoomRasterSpace.sRGB, kCARendererMetalCommandQueue: queue]) }
        )
    }

    static func releaseRenderer(on worker: DispatchQueue, after delay: Double = idle) {
        release?.cancel()
        let item = DispatchWorkItem {
            cache.clear()
            release = nil
        }
        release = item
        worker.asyncAfter(deadline: .now() + delay, execute: item)
    }

    static func clearedTexture(width: Int, height: Int, mipmapped: Bool, device: MTLDevice, queue: MTLCommandQueue) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: mipmapped)
        d.usage = [.shaderRead, .renderTarget]
        d.storageMode = .private
        guard let texture = device.makeTexture(descriptor: d), let clear = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        guard let encoder = clear.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        encoder.endEncoding()
        clear.commit()
        return texture
    }

    static func texture(_ copy: LoomLayerCopy, width: Int, height: Int, scale: CGFloat, mipmapped: Bool, device: MTLDevice, queue: MTLCommandQueue) -> MTLTexture? {
        guard let texture = clearedTexture(width: width, height: height, mipmapped: mipmapped, device: device, queue: queue) else { return nil }
        let renderer = renderer(texture, device: device, queue: queue)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let canvas = LoomShaderSource()
        canvas.anchorPoint = .zero
        canvas.frame = LoomElementCapturePlan.canvasFrame(pixelWidth: width, pixelHeight: height)
        canvas.sublayerTransform = CATransform3DScale(CATransform3DMakeTranslation(0, CGFloat(height), 0), scale, -scale, 1)
        let root = copy.make()
        root.anchorPoint = .zero
        root.position = .zero
        root.transform = CATransform3DIdentity
        root.opacity = 1
        root.isHidden = false
        let holder = LoomShaderSource()
        holder.anchorPoint = .zero
        holder.frame = LoomCaptureCanvasGeometry.holderFrame(pixelWidth: width, pixelHeight: height, scale: scale)
        holder.isGeometryFlipped = true
        holder.addSublayer(root)
        canvas.addSublayer(holder)
        renderer.layer = canvas
        renderer.bounds = canvas.bounds
        CATransaction.commit()
        CATransaction.flush()
        renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        renderer.addUpdate(renderer.bounds)
        renderer.render()
        renderer.endFrame()
        renderer.layer = nil
        CATransaction.flush()
        if LoomElementCapturePlan.shouldGenerateMipmaps(mipmapped: mipmapped, mipmapLevelCount: texture.mipmapLevelCount) {
            guard let buffer = queue.makeCommandBuffer(), let blit = buffer.makeBlitCommandEncoder() else { return nil }
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
            buffer.commit()
        }
        return texture
    }
}
