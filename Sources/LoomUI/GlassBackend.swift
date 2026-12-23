import Foundation
import Metal
import LoomCore
import LoomGeometry

typealias LoomGlassSurface = IOSurface

public enum LoomGlassSetup {
    public static var isEnabled: Bool {
        get { LoomMetalGlass.enabled }
        set {
            guard newValue != LoomMetalGlass.enabled else { return }
            LoomMetalGlass.enabled = newValue
            LoomMetalGlass.contentsChanged()
        }
    }

    public static var backend: LoomGlassBackend {
        get { LoomGlassBackends.shared.requested }
        set {
            LoomGlassBackends.shared.requested = newValue
            LoomGlassBackends.shared.prepare()
        }
    }

    public static var activeBackend: LoomGlassBackend? { LoomMetalGlass.usable ? LoomGlassBackends.shared.active : nil }

    public static func use(_ backend: LoomGlassBackend, gpui bundle: Bundle? = nil) {
        if let bundle { LoomGlassBackends.shared.bundle = bundle }
        self.backend = backend
        isEnabled = true
    }
}

final class LoomGlassBackends {
    static let shared = LoomGlassBackends(environment: ProcessInfo.processInfo.environment)
    static let bundleName = "LoomGPUI.bundle"

    private var policy: LoomGlassBackendPolicy
    var isRequestedByEnvironment: Bool { policy.isRequestedByEnvironment }
    var requested: LoomGlassBackend {
        get { policy.requested }
        set { if policy.select(newValue) { changed() } }
    }
    var bundle: Bundle? { didSet { if bundle !== oldValue { changed() } } }
    private let find: (LoomGlassBackends) -> LoomGlassGPUI?
    private let warm: (LoomGlassGPUI) -> Void
    private var resolved: LoomGlassGPUI??

    init(environment: [String: String], find: @escaping (LoomGlassBackends) -> LoomGlassGPUI? = { $0.load() },
         warm: @escaping (LoomGlassGPUI) -> Void = { LoomGlassWarmUp.shared.start($0) }) {
        policy = LoomGlassBackendPolicy(environment: environment)
        self.find = find
        self.warm = warm
    }

    var active: LoomGlassBackend { policy.active(hasGPUI: gpui != nil) }

    var gpui: LoomGlassGPUI? {
        guard requested == .gpui else { return nil }
        if let resolved { return resolved }
        let made = find(self)
        if made == nil { NSLog("Loom glass: the GPUI renderer is not available, Metal draws the glass") }
        resolved = .some(made)
        if let made { warm(made) }
        return made
    }

    func prepare() {
        guard requested == .gpui else { return }
        DispatchQueue.main.async { _ = self.gpui }
    }

    private func changed() {
        resolved = nil
        LoomMetalGlass.contentsChanged()
    }

    private func load() -> LoomGlassGPUI? {
        let candidates = [bundle, namedBundle, Bundle.main.builtInPlugInsURL.flatMap { Bundle(url: $0.appendingPathComponent(Self.bundleName)) }]
        for case let candidate? in candidates {
            guard let type = candidate.principalClass as? ValueTransformer.Type else { continue }
            if let gpui = LoomGlassGPUI(type.init()) { return gpui }
        }
        return nil
    }

    private var namedBundle: Bundle? {
#if DEBUG || LOOM_BENCH
        return policy.bundlePath.flatMap { Bundle(path: $0) }
#else
        return nil
#endif
    }
}

@available(macOS 10.14, *)
extension LoomMetalGlassPipelines {
    func lensContent(_ plan: LoomMetalGlassGroup.Plan, rect: CGRect, canvas: [Double], scale: Double, progress: Double, dark: Bool) -> (MTLCommandBuffer, MTLTexture) -> Bool {
        let local = CGRect(x: rect.minX - plan.canvas.minX, y: rect.minY - plan.canvas.minY, width: rect.width, height: rect.height)
        let pillOffset = dark ? 0.08 : -0.08
        return { cb, out in
            if self.drawsGPUI(plan, over: out, commandBuffer: cb, build: {
                $0.lens(rect: rect, canvas: canvas, scale: scale, progress: progress, dark: dark, plan: plan.core)
            }) { return true }
            let saved = self.gcOrigin
            self.gcOrigin = [Float(plan.originPixels[0]), Float(plan.originPixels[1]), Float(scale)]
            defer { self.gcOrigin = saved }
            if progress < 1, !self.vibrant(cb, out, MetalGlassVibrant(matrix: MetalGlassVibrant.offset(pillOffset), opacity: 1 - progress,
                                                                      shape: (rect, Double(rect.height) / 2)),
                                           canvas: CGSize(width: canvas[0], height: canvas[1]), scale: scale, gamma: 2.2) { return false }
            guard progress > 0.001 else { return true }
            let z = MetalGlassPress.lensSourceSize(lens: local, scale: scale)
            return self.encode(plan, source: out, out: out, commandBuffer: cb, foregroundAspect: Double(z.width / z.height), layerOpacity: progress)
        }
    }
}

extension LoomGlassWarmUp {
    func start(_ gpui: LoomGlassGPUI, completion: ((Bool) -> Void)? = nil) {
        start(target: gpui.warmUpTarget, completion: completion)
    }
}

final class LoomGlassGPUI {
    private let renderer: ValueTransformer
    private var stats = LoomGlassDrawStats()
    var draws: Int { stats.draws }
    var misses: Int { stats.misses }

    init?(_ renderer: ValueTransformer) {
        guard (renderer.transformedValue(["glass"]) as? NSNumber)?.boolValue == true else { return nil }
        self.renderer = renderer
    }

    func missed(_ reason: String) -> Bool {
        if stats.missed(reason) { NSLog("Loom glass: Metal draws a frame because %@", reason) }
        return false
    }

    fileprivate func warmUpTarget() -> LoomGlassWarmUp.Target? {
        guard #available(macOS 10.14, *), let device = MTLCreateSystemDefaultDevice() else { return nil }
        return (device.registryID, { side in
            let descriptor = LoomMetalGlassPipelines.surfaceDescriptor(side, side)
            descriptor.storageMode = .private
            guard let frame = device.makeTexture(descriptor: descriptor),
                  let commandBuffer = device.makeCommandQueue()?.makeCommandBuffer() else { return nil }
            return { program in
                let encoded = self.warm(program, over: frame, commandBuffer: commandBuffer)
                if !encoded { NSLog("Loom glass: the GPUI renderer could not be warmed up") }
                return encoded
            }
        })
    }

    func warm(_ program: Data, over texture: MTLTexture, commandBuffer: MTLCommandBuffer) -> Bool {
        (renderer.transformedValue(["glassWarm", commandBuffer, texture, program]) as? NSNumber)?.boolValue == true
    }

    func encode(_ program: Data, over texture: MTLTexture, commandBuffer: MTLCommandBuffer) -> Bool {
        guard (renderer.transformedValue(["glass", commandBuffer, texture, program]) as? NSNumber)?.boolValue == true else { return false }
        stats.drew()
        return true
    }
}
