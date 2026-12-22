import AppKit
import IOSurface
import LoomCore
import Metal
import QuartzCore

final class LoomMetalGlassLayer: CALayer {
    override func action(forKey event: String) -> CAAction? { NSNull() }
}

struct LoomMetalGlassLook: Equatable {
    var dark = false
    var clear = false
    var keyWindow = true
    var interacting = false
    var tint: [Double]?
    var radius: CGFloat = 16
    var clip = false
    var contentLensing = false

    func recipe(smoothness: Double) -> MetalGlassRecipe {
        MetalGlassRecipe(dark: dark, style: clear ? .clear : .regular, keyWindow: keyWindow, interacting: interacting,
                         tint: tint.map { MetalGlassTintRule.tint(color: $0, dark: dark, clear: clear, keyWindow: keyWindow) }, smoothness: smoothness)
    }
}

public enum LoomMetalGlassSettings {
    @_spi(LoomTools) public static var enabled: Bool {
        get { LoomMetalGlass.enabled }
        set { LoomMetalGlass.enabled = newValue }
    }

    @_spi(LoomTools) public static var clock: (() -> Double)? {
        get { LoomMetalGlass.clock }
        set { LoomMetalGlass.clock = newValue }
    }

    @_spi(LoomTools) public static var frameGrid: MetalGlassSegmentedLens.FrameGrid? {
        get { LoomMetalGlass.frameGrid }
        set { LoomMetalGlass.frameGrid = newValue }
    }

    @_spi(LoomTools) public static var segmentsPlatterPressLead: Double? {
        get { LoomMetalGlass.platterPressLead }
        set { LoomMetalGlass.platterPressLead = newValue }
    }

    @_spi(LoomTools) public static var segmentsStallRepeat: Bool? {
        get { LoomMetalGlass.hidStallRepeat }
        set { LoomMetalGlass.hidStallRepeat = newValue }
    }

    @_spi(LoomTools) public static var stillKeyWindow: Bool {
        get { LoomMetalGlass.stillKey }
        set { LoomMetalGlass.stillKey = newValue }
    }

    @_spi(LoomTools) public static var workingSpace: CGColorSpace? {
        get { LoomMetalGlass.workingSpace }
        set { LoomMetalGlass.workingSpace = newValue }
    }

    @_spi(LoomTools) public static var forceNoFramebufferFetch: Bool {
        get {
            if #available(macOS 10.14, *) { return LoomMetalGlassPipelines.forceFetchFree }
            return true
        }
        set {
            if #available(macOS 10.14, *) { LoomMetalGlassPipelines.forceFetchFree = newValue }
        }
    }

    @_spi(LoomTools) public static func pressFrame(backdrop: CGImage, canvas: CGSize, frame fa: CGRect, radius: Double, dark: Bool, key: Bool,
                                                   pressScale ps: Double, glowOpacity: Double, glowSize: Double, glowCenter: CGPoint, bigGlowOpacity: Double) -> CGImage? {
        guard #available(macOS 10.14, *), let pipelines = LoomMetalGlassPipelines.shared else { return nil }
        let W = backdrop.width, H = backdrop.height, k = Double(W) / Double(canvas.width)
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: LoomRasterSpace.sRGB,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.draw(backdrop, in: CGRect(x: 0, y: 0, width: W, height: H))
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: W, height: H, mipmapped: false)
        d.usage = [.shaderRead, .renderTarget]
        guard let data = ctx.data, let tex = pipelines.device.makeTexture(descriptor: d) else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0, withBytes: data, bytesPerRow: ctx.bytesPerRow)
        let w = fa.width * CGFloat(ps), h = fa.height * CGFloat(ps)
        let fr = CGRect(x: fa.minX - (w - fa.width) / 2, y: fa.minY - (h - fa.height) / 2, width: w, height: h)
        var look = LoomMetalGlassLook()
        look.dark = dark
        look.keyWindow = key
        var scene = look.recipe(smoothness: 8).scene(canvas: [Double(canvas.width), Double(canvas.height)], scale: k,
                                                     elements: [([Double(fr.minX), Double(fr.minY), Double(fr.width), Double(fr.height)], radius * ps)], layerScale: ps)
        scene.renderOptions.targetGamma = 2.2
        let pyramid = MetalGlassPyramidPlan(scene: scene)
        let plan = LoomMetalGlassGroup.Plan(root: scene, scene: scene, pyramid: pyramid, geometry: pyramid.geometry, canvas: CGRect(origin: .zero, size: canvas),
                                            originPixels: [0, 0], rootPixels: [W, H], width: W, height: H)
        var st = MetalGlassPress.State(scale: ps, glowCenter: glowCenter, glowSize: glowSize, glowOpacity: glowOpacity, bigGlowOpacity: bigGlowOpacity, active: true)
        st.glowBaseSize = MetalGlassPress.glowSide(width: Double(fa.width), height: Double(fa.height))
        let composite = pipelines.render(plan, backdrop: tex, overlay: nil, keepComposite: true, content: { cb, out in
            let map: (CGPoint) -> CGPoint = { CGPoint(x: fr.minX + $0.x * CGFloat(ps), y: fr.minY + $0.y * CGFloat(ps)) }
            return LoomGlassSegmentedRenderer.glows(st, shape: fr, map: map, scale: ps, pipelines: pipelines, cb: cb, out: out, canvas: canvas,
                                                    s: k, gamma: 2.2, radius: radius * ps, dark: dark)
        })
        return LoomShaders.readBack(composite)
    }
}

final class LoomMetalGlass {
    static var enabled = ProcessInfo.processInfo.environment["TG_LOOM_METAL_GLASS"] == "1"
    static var reduceTransparency: () -> Bool = { LoomAccessibilityDisplay.reduceTransparency() }
    static var stills = false
    static var sharesCaptures = true
    static var stillKey = true
    static var clock: (() -> Double)?
    static var frameGrid: MetalGlassSegmentedLens.FrameGrid?
    static var platterPressLead: Double?
    static var hidStallRepeat: Bool?
    static var workingSpace: CGColorSpace?
    static var usable: Bool {
        guard enabled, !reduceTransparency() else { return false }
        if #available(macOS 10.14, *) { return LoomMetalGlassPipelines.shared != nil }
        return false
    }

    private static let renderers = NSHashTable<Renderer>.weakObjects()
    private static var mediaObserver: NSObjectProtocol?

    static func track(_ r: Renderer) {
        renderers.add(r)
        if mediaObserver == nil {
            mediaObserver = NotificationCenter.default.addObserver(forName: LoomMediaData.didChange, object: nil, queue: .main) { _ in contentsChanged() }
        }
    }

    static func contentsChanged() {
        guard renderers.count > 0 else { return }
        for r in renderers.allObjects { r.markMetalGlassDirty() }
    }

    weak var layer: LoomLayer?
    var look = LoomMetalGlassLook()
    var path: CGPath?
    weak var group: LoomMetalGlassGroup?
    private(set) lazy var own = LoomMetalGlassGroup(spacing: -1)
    var press: MetalGlassPress?
    var pressState: MetalGlassPress.State?
    var pressLink: LoomFrameLink?
    var restTransform: CATransform3D?

    deinit { pressLink?.invalidate() }

    init(layer: LoomLayer) {
        self.layer = layer
    }
}

extension Hasher {
    mutating func combine(transform t: CATransform3D) {
        combine(t.m11); combine(t.m12); combine(t.m13); combine(t.m14)
        combine(t.m21); combine(t.m22); combine(t.m23); combine(t.m24)
        combine(t.m31); combine(t.m32); combine(t.m33); combine(t.m34)
        combine(t.m41); combine(t.m42); combine(t.m43); combine(t.m44)
    }
}

final class LoomMetalGlassGroup {
    let output = LoomMetalGlassLayer()
    weak var owner: CALayer?
    let spacing: CGFloat
    private(set) var members: [LoomMetalGlassWeak] = []
    var signature: Int?
    var dirty = true
    private var surfaces: [IOSurface] = []
    private var surfaceSpace = ""
    private var next = 0
    private(set) var draws = 0
    private(set) var contentKey: Int?
    private(set) var latest: (texture: MTLTexture, origin: [Int])?
    private(set) var lastCaptureSeconds = 0.0
    private(set) var lastGPUSeconds = 0.0
    private(set) var lastActive = false
    private(set) var inFlight = 0
    private(set) var lastCopiedLayers = 0
    private(set) var usesField = false
    private(set) var onTop = false
    private var fieldPath: CGPath?
    private var fieldGroup: [CGPath] = []

    init(spacing: CGFloat) {
        self.spacing = spacing
        output.anchorPoint = .zero
        output.isGeometryFlipped = false
        output.contentsGravity = .resize
    }

    var current: [LoomMetalGlass] { members.compactMap { $0.glass } }
    var masksOutput: Bool { output.mask != nil || current.contains { $0.look.clip || $0.path != nil || $0.press != nil } }

    func add(_ g: LoomMetalGlass) {
        members.removeAll { $0.glass == nil }
        if !members.contains(where: { $0.glass === g }) { members.append(LoomMetalGlassWeak(g)) }
        g.group = self
        dirty = true
    }

    func remove(_ g: LoomMetalGlass) {
        members.removeAll { $0.glass == nil || $0.glass === g }
        if g.group === self { g.group = nil }
        dirty = true
    }

    func mount(on owner: CALayer) {
        self.owner = owner
        attach(to: owner)
    }

    private func attach(to owner: CALayer) {
        if onTop {
            if output.superlayer !== owner || owner.sublayers?.last !== output { owner.addSublayer(output) }
        } else if output.superlayer !== owner || owner.sublayers?.first !== output {
            owner.insertSublayer(output, at: 0)
        }
    }

    func unmount() {
        output.removeFromSuperlayer()
        output.contents = nil
        owner = nil
        surfaces = []
        latest = nil
        signature = nil
        dirty = true
    }

    static func rootFrame(_ layer: CALayer, in root: CALayer, live: Bool) -> CGRect {
        if live, let p = layer.presentation(), let r = root.presentation() { return p.convert(p.bounds, to: r) }
        return layer.convert(layer.bounds, to: root)
    }

    struct Plan {
        var root: MetalGlassScene
        var scene: MetalGlassScene
        var pyramid: MetalGlassPyramidPlan
        var geometry: MetalGlassCapture
        var canvas: CGRect
        var originPixels: [Int]
        var rootPixels: [Int]
        var width: Int
        var height: Int
        var sdfPath: CGPath?
        var sdfRect = CGRect.zero
        var sdfGroup: [(path: CGPath, rect: CGRect, rounded: MetalGlassElement?)] = []
        var sdfSmoothness = 0.0
        var sdfClamp = 0.0
        var sdfDark = false
        var lensed: (layer: CALayer, rect: CGRect, local: CGPoint, frame: CGRect)?

        var shader: MetalGlassScene {
            var s = root
            s.originPx = [Double(originPixels[0]), Double(originPixels[1])]
            return s
        }

        func rootRect(_ r: CGRect) -> [Float] {
            [Float(r.minX + canvas.minX), Float(r.minY + canvas.minY), Float(r.width), Float(r.height)]
        }
    }

    func plan(root: CALayer, scale: CGFloat, live: Bool, gamma: Double) -> Plan? {
        guard let owner else { return nil }
        let glasses = current.filter { $0.layer != nil && $0.layer?.isHidden == false }
        guard let first = glasses.first else { return nil }
        var frames: [(frame: [Double], cornerRadius: Double)] = []
        var shape: (path: CGPath, rect: CGRect)?
        let grouped = glasses.count > 1 && glasses.contains { $0.path != nil }
            && LoomMetalGlassGroup.buildableGroup(glasses, root: root, live: live, spacing: spacing >= 0 ? Double(spacing) : 8, scale: Double(scale), dark: first.look.dark)
        var members: [(path: CGPath, rounded: MetalGlassElement?)] = []
        for g in glasses.prefix(MetalGlassUniforms.maxElements) {
            guard let l = g.layer else { continue }
            let f = LoomMetalGlassGroup.rootFrame(l, in: root, live: live)
            guard f.width >= 1, f.height >= 1, MetalGlassPathSDF.usable([Double(f.minX), Double(f.minY), Double(f.maxX), Double(f.maxY)]) else { continue }
            if grouped, l.bounds.width > 0, l.bounds.height > 0 {
                let r = max(0, min(g.look.radius * CGFloat(g.pressState?.scale ?? 1), min(l.bounds.width, l.bounds.height) / 2))
                let outline = g.path ?? CGPath(roundedRect: l.bounds, cornerWidth: r, cornerHeight: r, transform: nil)
                if let mapped = LoomMetalGlassGroup.pathShape(outline, bounds: l.bounds, frame: f, dark: first.look.dark) {
                    let radius = Double(min(g.look.radius * CGFloat(g.pressState?.scale ?? 1), min(f.width, f.height) / 2))
                    let rounded = g.path == nil ? MetalGlassElement(frame: [Double(f.minX), Double(f.minY), Double(f.width), Double(f.height)], cornerRadius: max(0, radius)) : nil
                    members.append((mapped.path, rounded))
                    let b = mapped.path.boundingBoxOfPath
                    frames.append(([Double(b.minX), Double(b.minY), Double(b.width), Double(b.height)], 0))
                    continue
                }
            }
            if glasses.count == 1, let path = g.path, l.bounds.width > 0, l.bounds.height > 0,
               let mapped = LoomMetalGlassGroup.pathShape(path, bounds: l.bounds, frame: f, dark: first.look.dark),
               LoomMetalGlassGroup.buildable(mapped.path, rect: mapped.rect, scale: Double(scale)) {
                shape = mapped
                let b = mapped.path.boundingBoxOfPath
                frames.append(([Double(b.minX), Double(b.minY), Double(b.width), Double(b.height)], 0))
                continue
            }
            let r = Double(max(0, min(g.look.radius * CGFloat(g.pressState?.scale ?? 1), min(f.width, f.height) / 2)))
            frames.append(([Double(f.minX), Double(f.minY), Double(f.width), Double(f.height)], r))
        }
        var innerMin: Double?
        if members.count == frames.count, members.count > 1 {
            let u = members.dropFirst().reduce(members[0].path.boundingBoxOfPath) { $0.union($1.path.boundingBoxOfPath) }
            innerMin = members.map { Double(min($0.path.boundingBoxOfPath.width, $0.path.boundingBoxOfPath.height)) }.min()
            frames = [([Double(u.minX), Double(u.minY), Double(u.width), Double(u.height)], 0)]
        }
        let size = root.bounds.size
        guard !frames.isEmpty, owner.superlayer != nil, size.width >= 1, size.height >= 1 else { return nil }
        let smoothness = spacing >= 0 ? Double(spacing) : 8
        let layerScale = glasses.count == 1 && innerMin == nil ? first.pressState?.scale ?? 1 : 1
        var scene = first.look.recipe(smoothness: smoothness).scene(canvas: [Double(size.width), Double(size.height)], scale: Double(scale), elements: frames, layerScale: layerScale)
        scene.renderOptions.targetGamma = gamma
        if let m = innerMin, scene.inputs.numbers["InnerRefractionAmount"] != nil {
            scene.inputs.numbers["InnerRefractionAmount"] = -min(60, m / 2)
            scene.inputs.numbers["InnerRefractionHeight"] = min(20, m / 4)
        }
        let lensing = glasses.count == 1 && first.look.contentLensing
        if lensing { scene.foreground = .contentLensing }
        guard var plan = LoomMetalGlassGroup.plan(scene, pad: 8) else { return nil }
        if lensing, let l = first.layer {
            let f = LoomMetalGlassGroup.rootFrame(l, in: root, live: live)
            let k = Double(scale)
            let px = [(Double(f.minX - plan.canvas.minX)) * k, (Double(f.minY - plan.canvas.minY)) * k, Double(f.width) * k, Double(f.height) * k]
            let o = MetalGlassForeground.contentOffscreen(glassPixels: px)
            let rect = CGRect(x: Double(o[0]) / k, y: Double(o[1]) / k, width: Double(o[2]) / k, height: Double(o[3]) / k)
            let sx = l.bounds.width / max(f.width, 1), sy = l.bounds.height / max(f.height, 1)
            let local = CGPoint(x: l.bounds.minX + (rect.minX - (f.minX - plan.canvas.minX)) * sx, y: l.bounds.minY + (rect.minY - (f.minY - plan.canvas.minY)) * sy)
            plan.lensed = (l, rect, local, f.offsetBy(dx: -plan.canvas.minX, dy: -plan.canvas.minY))
        }
        if members.count > 1, frames.count == 1 {
            let union = members.dropFirst().reduce(members[0].path.boundingBoxOfPath) { $0.union($1.path.boundingBoxOfPath) }
            let m = Double(min(union.width, union.height))
            var shift = CGAffineTransform(translationX: -plan.canvas.minX, y: -plan.canvas.minY)
            let group = members.compactMap { p -> (path: CGPath, rect: CGRect, rounded: MetalGlassElement?)? in
                let b = p.path.boundingBoxOfPath
                let r = MetalGlassPathSDF.groupImageRect(box: [Double(b.minX), Double(b.minY), Double(b.width), Double(b.height)], m: m, spacing: smoothness, dark: first.look.dark)
                guard let moved = p.path.copy(using: &shift) else { return nil }
                var rounded = p.rounded
                rounded?.frame[0] -= Double(plan.canvas.minX)
                rounded?.frame[1] -= Double(plan.canvas.minY)
                rounded?.gradientOvalization = scene.elements[0].gradientOvalization
                return (moved, CGRect(x: r[0], y: r[1], width: r[2], height: r[3]).offsetBy(dx: -plan.canvas.minX, dy: -plan.canvas.minY), rounded)
            }
            let rect = group.dropFirst().reduce(group.first?.rect ?? .zero) { $0.union($1.rect) }
            if group.count == members.count, rect.width * scale <= 4096, rect.height * scale <= 4096 {
                plan.sdfGroup = group
                plan.sdfRect = rect
                plan.sdfSmoothness = smoothness
                plan.sdfClamp = MetalGlassPathSDF.groupClamp(m: m, spacing: smoothness, dark: first.look.dark)
                plan.sdfDark = first.look.dark
            }
        }
        if let shape, shape.rect.width * scale <= 4096, shape.rect.height * scale <= 4096, shape.rect.width * scale > 2, shape.rect.height * scale > 2 {
            var shift = CGAffineTransform(translationX: -plan.canvas.minX, y: -plan.canvas.minY)
            plan.sdfPath = shape.path.copy(using: &shift)
            plan.sdfRect = shape.rect.offsetBy(dx: -plan.canvas.minX, dy: -plan.canvas.minY)
            plan.sdfDark = first.look.dark
        }
        return plan
    }

    static func hashContent(_ layer: CALayer, skipping output: CALayer, into h: inout Hasher) -> Bool {
        var active = false
        func visit(_ l: CALayer) {
            for c in l.sublayers ?? [] where c !== output && !c.isHidden {
                h.combine(ObjectIdentifier(c))
                h.combine(c.position.x)
                h.combine(c.position.y)
                h.combine(c.bounds.width)
                h.combine(c.bounds.height)
                h.combine(c.opacity)
                h.combine(c.shownContents.map(ObjectIdentifier.init))
                h.combine(c.backgroundColor)
                if !CATransform3DIsIdentity(c.transform) { h.combine(transform: c.transform) }
                if let live = c as? LiveTextLayer { h.combine(live.version) }
                if c.animationKeys()?.isEmpty == false { active = true }
                visit(c)
            }
        }
        visit(layer)
        return active
    }

    static func pathShape(_ path: CGPath, bounds: CGRect, frame f: CGRect, dark: Bool = false) -> (path: CGPath, rect: CGRect)? {
        let box = path.boundingBoxOfPath
        guard box.width >= 1, box.height >= 1, MetalGlassPathSDF.usable([Double(box.minX), Double(box.minY), Double(box.maxX), Double(box.maxY)]) else { return nil }
        let sx = f.width / bounds.width, sy = f.height / bounds.height
        var toRoot = CGAffineTransform(translationX: f.minX, y: f.minY).scaledBy(x: sx, y: sy).translatedBy(x: -bounds.minX, y: -bounds.minY)
        guard let mapped = path.copy(using: &toRoot) else { return nil }
        let r = MetalGlassPathSDF.imageRect(box: [Double(box.minX), Double(box.minY), Double(box.width), Double(box.height)], dark: dark)
        let rect = CGRect(x: r[0], y: r[1], width: r[2], height: r[3]).applying(toRoot)
        return (mapped, rect)
    }

    private static var verdicts: [(path: CGPath, rect: CGRect, scale: Double, fill: Bool, verdict: Bool)] = []

    private static func verdict(_ path: CGPath, rect: CGRect, scale: Double, fill: Bool, _ work: () -> Bool) -> Bool {
        if let v = verdicts.first(where: { $0.rect == rect && $0.scale == scale && $0.fill == fill && $0.path == path }) { return v.verdict }
        let v = work()
        if verdicts.count >= 32 { verdicts.removeFirst() }
        verdicts.append((path, rect, scale, fill, v))
        return v
    }

    static func fillable(_ path: CGPath, scale: Double) -> Bool {
        guard #available(macOS 10.14, *) else { return true }
        let box = path.boundingBoxOfPath
        return verdict(path, rect: box, scale: scale, fill: true) {
            LoomSurfaceValues.elementCount(path) <= MetalGlassPathSDF.elementLimit
                && MetalGlassPathSDF.fillable(LoomMetalGlassPipelines.steps(path, rect: box), scale: scale)
        }
    }

    static func buildable(_ path: CGPath, rect: CGRect, scale: Double) -> Bool {
        guard #available(macOS 10.14, *), let size = MetalGlassPathSDF.pixelSize(width: Double(rect.width), height: Double(rect.height), scale: scale) else { return true }
        return verdict(path, rect: rect, scale: scale, fill: false) {
            guard LoomSurfaceValues.elementCount(path) <= MetalGlassPathSDF.elementLimit else { return false }
            let steps = LoomMetalGlassPipelines.steps(path, rect: rect)
            if let outline = MetalGlassPathSDF.segments(steps), MetalGlassPathSDF.affordable(width: size.width, height: size.height, segments: outline.count / 4) { return true }
            return MetalGlassPathSDF.fillable(steps, scale: scale)
        }
    }

    static func buildableGroup(_ glasses: [LoomMetalGlass], root: CALayer, live: Bool, spacing: Double, scale: Double, dark: Bool) -> Bool {
        var boxes: [CGRect] = []
        var paths: [(path: CGPath, box: CGRect)] = []
        for g in glasses.prefix(MetalGlassUniforms.maxElements) {
            guard let l = g.layer, l.bounds.width > 0, l.bounds.height > 0 else { continue }
            let f = rootFrame(l, in: root, live: live)
            guard let path = g.path else {
                boxes.append(f)
                continue
            }
            guard let mapped = pathShape(path, bounds: l.bounds, frame: f, dark: dark) else { continue }
            let box = mapped.path.boundingBoxOfPath
            boxes.append(box)
            paths.append((mapped.path, box))
        }
        guard let first = boxes.first else { return true }
        let union = boxes.dropFirst().reduce(first) { $0.union($1) }
        let m = Double(min(union.width, union.height))
        return paths.allSatisfy { p in
            let r = MetalGlassPathSDF.groupImageRect(box: [Double(p.box.minX), Double(p.box.minY), Double(p.box.width), Double(p.box.height)], m: m, spacing: spacing, dark: dark)
            return buildable(p.path, rect: CGRect(x: r[0], y: r[1], width: r[2], height: r[3]), scale: scale)
        }
    }

    static func plan(_ scene: MetalGlassScene, pad: Double) -> Plan? {
        let k = scene.scale
        let pyramid = MetalGlassPyramidPlan(scene: scene)
        let u = scene.unionFrame
        let m = scene.marginWidth + pad
        let x0 = max(0, Int(((u[0] - m) * k).rounded(.down)) & ~1), y0 = max(0, Int(((u[1] - m) * k).rounded(.down)) & ~1)
        let x1 = min(Int((scene.canvas[0] * k).rounded()), Int(((u[0] + u[2] + m) * k).rounded(.up)))
        let y1 = min(Int((scene.canvas[1] * k).rounded()), Int(((u[1] + u[3] + m) * k).rounded(.up)))
        let width = x1 - x0, height = y1 - y0
        guard width > 0, height > 0, width <= 8192, height <= 8192, width * height <= 16_777_216 else { return nil }
        let ox = Double(x0) / k, oy = Double(y0) / k
        var geometry = pyramid.geometry
        geometry.originPoints = [geometry.originPoints[0] - ox, geometry.originPoints[1] - oy]
        let local = scene.offset(by: ox, oy, canvas: [Double(width) / k, Double(height) / k])
        return Plan(root: scene, scene: local, pyramid: pyramid, geometry: geometry,
                    canvas: CGRect(x: ox, y: oy, width: Double(width) / k, height: Double(height) / k),
                    originPixels: [x0, y0], rootPixels: [Int((scene.canvas[0] * k).rounded()), Int((scene.canvas[1] * k).rounded())],
                    width: width, height: height)
    }

    static func plan(_ scene: MetalGlassScene, sharing base: Plan) -> Plan {
        let pyramid = MetalGlassPyramidPlan(scene: scene)
        let ox = Double(base.canvas.minX), oy = Double(base.canvas.minY)
        var geometry = pyramid.geometry
        geometry.originPoints = [geometry.originPoints[0] - ox, geometry.originPoints[1] - oy]
        let local = scene.offset(by: ox, oy, canvas: [Double(base.canvas.width), Double(base.canvas.height)])
        return Plan(root: scene, scene: local, pyramid: pyramid, geometry: geometry, canvas: base.canvas, originPixels: base.originPixels,
                    rootPixels: base.rootPixels, width: base.width, height: base.height)
    }

    func hash(root: CALayer, plan: Plan, skipped: Set<ObjectIdentifier>, into h: inout Hasher) -> Bool {
        guard let owner else { return false }
        return LoomMetalGlassGroup.hashBackdrop(root: root, stop: owner, plan: plan, skipped: skipped, into: &h)
    }

    static func hashBackdrop(root: CALayer, stop owner: CALayer, plan: Plan, skipped: Set<ObjectIdentifier>, into h: inout Hasher) -> Bool {
        var active = false
        let limit = LoomLayerCopyLimit(stop: owner, skipped: skipped, clip: plan.canvas)
        var reached = false
        func visit(_ l: CALayer, _ clip: CGRect?) {
            for c in l.sublayers ?? [] {
                if reached { return }
                if c === owner {
                    reached = true
                    return
                }
                let check = limit.excludes(c, in: l, clip: clip)
                if check.skip { continue }
                h.combine(ObjectIdentifier(c))
                h.combine(c.position.x)
                h.combine(c.position.y)
                h.combine(c.bounds.width)
                h.combine(c.bounds.height)
                h.combine(c.bounds.minX)
                h.combine(c.bounds.minY)
                h.combine(c.opacity)
                h.combine(c.shownContents.map(ObjectIdentifier.init))
                h.combine(c.backgroundColor)
                if !CATransform3DIsIdentity(c.transform) { h.combine(transform: c.transform) }
                if let live = c as? LiveTextLayer { h.combine(live.version) }
                if let shape = c as? CAShapeLayer { h.combine(shape.path.map(ObjectIdentifier.init)); h.combine(shape.fillColor) }
                if c.animationKeys()?.isEmpty == false { active = true }
                visit(c, check.clip)
            }
        }
        visit(root, plan.canvas)
        h.combine(plan.scene)
        h.combine(plan.geometry)
        h.combine(plan.sdfPath)
        h.combine(plan.sdfRect.minX)
        h.combine(plan.sdfRect.minY)
        h.combine(plan.sdfRect.width)
        h.combine(plan.sdfRect.height)
        return active
    }

    @available(macOS 10.14, *)
    func draw(root: CALayer, scale: CGFloat, background: CGColor, space: LoomMetalGlassSpace, skipped: Set<ObjectIdentifier>, still: Bool, batch: LoomMetalGlassBatch? = nil) -> Bool {
        guard let pipelines = LoomMetalGlassPipelines.shared, let owner, let plan = batch?.plan(self) ?? plan(root: root, scale: scale, live: !still, gamma: space.gamma) else {
            output.contents = nil
            return false
        }
        usesField = plan.sdfPath != nil || !plan.sdfGroup.isEmpty
        onTop = plan.lensed != nil
        if plan.sdfPath != fieldPath {
            fieldPath = plan.sdfPath
            dirty = true
        }
        let groupPaths = plan.sdfGroup.map(\.path)
        if groupPaths != fieldGroup {
            fieldGroup = groupPaths
            dirty = true
        }
        var h = Hasher()
        var active: Bool
        if let batch, let content = batch.content(self) {
            h.combine(content.key)
            active = content.active
            contentKey = content.key
            batch.hashGlassesBelow(self, into: &h)
        } else {
            active = hash(root: root, plan: plan, skipped: skipped, into: &h)
            contentKey = nil
        }
        if let lensed = plan.lensed {
            active = LoomMetalGlassGroup.hashContent(lensed.layer, skipping: output, into: &h) || active
        }
        lastActive = active || inFlight > 0
        h.combine(space.name)
        let key = h.finalize()
        if !dirty, !active, signature == key, output.contents != nil, !still || !(output.contents is IOSurface) {
            place(plan, owner: owner, root: root, scale: scale, live: !still)
            return false
        }
        if !still, inFlight >= 2 {
            dirty = true
            return false
        }
        let start = CACurrentMediaTime()
        let backdrop: MTLTexture
        if let batch {
            guard let made = batch.backdrop(self) else { return false }
            backdrop = made
            lastCopiedLayers = batch.copiedLayers
        } else {
            let limit = LoomLayerCopyLimit(stop: owner, skipped: skipped, clip: plan.canvas)
            guard let copy = LoomLayerCopy(root, presentation: !still, limit: limit),
                  let made = pipelines.capture(copy, origin: plan.canvas.origin, width: plan.width, height: plan.height, scale: scale,
                                               background: background, space: space.cgSpace, owner: self) else { return false }
            backdrop = made
            lastCopiedLayers = limit.copied
        }
        lastCaptureSeconds = CACurrentMediaTime() - start
        if surfaces.count < 3 || surfaces[0].width != plan.width || surfaces[0].height != plan.height || surfaceSpace != space.name {
            surfaces = (0..<3).compactMap { _ in LoomShaders.shared.makeStillTarget(width: plan.width, height: plan.height, space: space.cgSpace.copyPropertyList())?.0 }
            surfaceSpace = space.name
            next = 0
        }
        guard surfaces.count == 3, let target = pipelines.device.makeTexture(descriptor: LoomMetalGlassPipelines.surfaceDescriptor(plan.width, plan.height), iosurface: surfaces[next], plane: 0) else { return false }
        var lensedContent: (MTLTexture, CGRect)?
        if let lensed = plan.lensed {
            let k = scale
            let limit = LoomLayerCopyLimit(stop: CALayer(), skipped: skipped.union([ObjectIdentifier(output)]))
            guard let copy = LoomLayerCopy(lensed.layer, presentation: !still, limit: limit),
                  let tex = pipelines.capture(copy, origin: lensed.local, width: Int((lensed.rect.width * k).rounded()), height: Int((lensed.rect.height * k).rounded()),
                                              scale: scale, background: CGColor(gray: 0, alpha: 0), space: space.cgSpace, owner: output) else { return false }
            lensedContent = (tex, lensed.rect)
        }
        let gpu = CACurrentMediaTime()
        let pressed = glasses(pressedIn: root, plan: plan, live: !still)
        let content: ((MTLCommandBuffer, MTLTexture) -> Bool)? = pressed.isEmpty ? nil : { cb, out in
            let canvas = CGSize(width: plan.root.canvas[0], height: plan.root.canvas[1]), s = plan.scene.scale, gamma = plan.scene.renderOptions.targetGamma
            for (st, local, radius) in pressed {
                let frame = local.offsetBy(dx: plan.canvas.minX, dy: plan.canvas.minY)
                let map: (CGPoint) -> CGPoint = { CGPoint(x: frame.minX + $0.x * CGFloat(st.scale), y: frame.minY + $0.y * CGFloat(st.scale)) }
                if !LoomGlassSegmentedRenderer.glows(st, shape: frame, map: map, scale: st.scale, pipelines: pipelines, cb: cb, out: out, canvas: canvas,
                                                     s: s, gamma: gamma, radius: radius, dark: self.current.first?.look.dark ?? false) { return false }
            }
            return true
        }
        signature = key
        dirty = false
        if still {
            guard let composite = pipelines.render(plan, backdrop: backdrop, overlay: target, keepComposite: true, content: content, lensed: lensedContent) else { return false }
            lastGPUSeconds = CACurrentMediaTime() - gpu
            let image = LoomShaders.readBack(plan.lensed != nil ? target : composite)
            output.contents = space.name == LoomMetalGlassSpace.sRGB.name ? image : image?.copy(colorSpace: space.cgSpace)
            draws += 1
            place(plan, owner: owner, root: root, scale: scale, live: false)
            return true
        }
        let surface = surfaces[next], before = (latest: latest, next: next)
        next = (next + 1) % 3
        inFlight += 1
        latest = (target, plan.originPixels)
        guard pipelines.render(plan, backdrop: backdrop, overlay: target, keepComposite: false, content: content, lensed: lensedContent, batch: batch, completion: { [weak self, weak owner, weak root] ok, seconds in
            guard let self else { return }
            self.inFlight -= 1
            self.lastGPUSeconds = seconds
            guard ok, let owner, let root, self.owner === owner else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.output.contents = surface
            self.place(plan, owner: owner, root: root, scale: scale, live: true)
            CATransaction.commit()
        }) != nil else {
            inFlight -= 1
            (latest, next) = before
            signature = nil
            dirty = true
            return false
        }
        draws += 1
        return true
    }

    func glasses(pressedIn root: CALayer, plan: Plan, live: Bool) -> [(MetalGlassPress.State, CGRect, Double)] {
        current.compactMap { g in
            guard let st = g.pressState, st.glowOpacity > 1e-4 || st.bigGlowOpacity > 1e-4, let l = g.layer else { return nil }
            let f = LoomMetalGlassGroup.rootFrame(l, in: root, live: live).offsetBy(dx: -plan.canvas.minX, dy: -plan.canvas.minY)
            return (st, f, Double(min(g.look.radius * CGFloat(st.scale), min(f.width, f.height) / 2)))
        }
    }

    private func place(_ plan: Plan, owner: CALayer, root: CALayer, scale: CGFloat, live: Bool) {
        let frame: CGRect
        if live, let p = owner.presentation(), let r = root.presentation() {
            frame = p.convert(plan.canvas, from: r)
        } else {
            frame = owner.convert(plan.canvas, from: root)
        }
        if output.frame != frame { output.frame = frame }
        if output.contentsScale != scale { output.contentsScale = scale }
        attach(to: owner)
        var masked = current.count == 1 && (current.first?.look.clip == true || !usesField) ? current.first?.path : nil
        if let path = masked, !LoomMetalGlassGroup.fillable(path, scale: Double(scale)) { masked = nil }
        if masked == nil, current.count == 1, let g = current.first, g.look.clip, let l = g.layer {
            let r = min(g.look.radius * CGFloat(g.pressState?.scale ?? 1), min(l.bounds.width, l.bounds.height) / 2)
            masked = CGPath(roundedRect: l.bounds, cornerWidth: r, cornerHeight: r, transform: nil)
        }
        if let path = masked, let l = current.first?.layer {
            let mask = output.mask as? LoomGlassOutlineMask ?? LoomGlassOutlineMask()
            let at = owner.convert(CGPoint.zero, from: l)
            var shift = CGAffineTransform(translationX: at.x - frame.minX, y: at.y - frame.minY)
            mask.frame = CGRect(origin: .zero, size: frame.size)
            mask.path = path.copy(using: &shift)
            if output.mask !== mask { output.mask = mask }
        } else if output.mask != nil {
            output.mask = nil
        }
    }
}

@available(macOS 10.14, *)
final class LoomMetalGlassBatch {
    private struct Entry {
        let group: LoomMetalGlassGroup
        let plan: LoomMetalGlassGroup.Plan
        let below: [Int]
        let clip: [Int]?
        var content: (key: Int, active: Bool, stale: Bool)?
    }

    private let pipelines: LoomMetalGlassPipelines
    private let root: CALayer
    private let scale: CGFloat
    private let background: CGColor
    private let space: LoomMetalGlassSpace
    private let skipped: Set<ObjectIdentifier>
    private var entries: [Entry] = []
    private var index: [ObjectIdentifier: Int] = [:]
    private var foreign: [CGRect] = []
    private var planned = false
    private var shared: (texture: MTLTexture, origin: [Int])?
    private var made: MTLCommandBuffer?
    private var held: Int?
    private(set) var outputs = Set<ObjectIdentifier>()
    private(set) var copiedLayers = 0
    var completions: [(Bool, Double) -> Void] = []

    init?(_ groups: [LoomMetalGlassGroup], root: CALayer, scale: CGFloat, background: CGColor, space: LoomMetalGlassSpace, skipped: Set<ObjectIdentifier>) {
        guard groups.count > 1, let pipelines = LoomMetalGlassPipelines.shared else { return nil }
        self.pipelines = pipelines
        self.root = root
        self.scale = scale
        self.background = background
        self.space = space
        self.skipped = skipped
        let owners = Dictionary(groups.compactMap { g in g.owner.map { (ObjectIdentifier($0), g) } }, uniquingKeysWith: { a, _ in a })
        var painted: [CGRect] = []
        var remaining = owners.count
        func visit(_ l: CALayer, _ clip: CGRect) {
            for c in l.sublayers ?? [] {
                if remaining == 0 { return }
                if c.isHidden || skipped.contains(ObjectIdentifier(c)) || outputs.contains(ObjectIdentifier(c)) { continue }
                let g = owners[ObjectIdentifier(c)], paints = LoomMetalGlassBatch.paints(c)
                let frame = g != nil || paints || c.masksToBounds ? LoomMetalGlassGroup.rootFrame(c, in: root, live: true) : .null
                let inner = c.masksToBounds ? clip.intersection(frame) : clip
                if let g {
                    remaining -= 1
                    add(g, painted, inner)
                }
                if !entries.isEmpty || g != nil, paints {
                    let reach = LoomMetalGlassBatch.reach(c)
                    let area = frame.insetBy(dx: -reach, dy: -reach).intersection(clip)
                    if !area.isNull { painted.append(area) }
                }
                visit(c, inner)
            }
        }
        visit(root, .infinite)
        guard entries.count > 1 else { return nil }
    }

    private func add(_ g: LoomMetalGlassGroup, _ painted: [CGRect], _ clip: CGRect) {
        guard let plan = g.plan(root: root, scale: scale, live: true, gamma: space.gamma) else { return }
        let bounds = pixels(clip)
        guard plan.lensed == nil, let owner = g.owner, LoomMetalGlassBatch.plain(from: owner, to: root), !g.masksOutput, clip.isInfinite || bounds != nil,
              !painted.contains(where: { $0.intersects(plan.canvas) }), !foreign.contains(where: { $0.intersects(plan.canvas) }) else {
            let area = plan.canvas.intersection(clip)
            if !area.isNull { foreign.append(area) }
            return
        }
        let below = entries.indices.filter { entries[$0].plan.canvas.intersects(plan.canvas) }
        index[ObjectIdentifier(g)] = entries.count
        entries.append(Entry(group: g, plan: plan, below: below, clip: bounds))
        outputs.insert(ObjectIdentifier(g.output))
    }

    private func pixels(_ clip: CGRect) -> [Int]? {
        guard !clip.isInfinite else { return nil }
        guard !clip.isNull else { return [0, 0, 0, 0] }
        let edges = [clip.minX, clip.minY, clip.maxX, clip.maxY].map { $0 * scale }
        guard edges.allSatisfy({ abs($0) < 1e6 && abs($0 - $0.rounded()) < 1e-3 }) else { return nil }
        return edges.map { Int($0.rounded()) }
    }

    static func paints(_ l: CALayer) -> Bool {
        guard type(of: l) == LoomLayer.self || type(of: l) == CALayer.self else { return true }
        return l.contents != nil || l.backgroundColor != nil || l.borderWidth > 0 || l.shadowOpacity > 0 || l.filters?.isEmpty == false || l.backgroundFilters?.isEmpty == false || l.compositingFilter != nil
    }

    static func reach(_ l: CALayer) -> CGFloat {
        let kept = type(of: l) == LoomLayer.self || type(of: l) == CALayer.self || l is TextLayer || l is ImageLayer || l is LiveTextLayer || l is LoomMetalGlassLayer
        guard kept, l.shadowOpacity == 0, l.filters?.isEmpty != false else { return LoomLayerCopyLimit.reach }
        guard let contents = l.contents, !l.masksToBounds, l.contentsGravity != .resize, l.contentsGravity != .resizeAspect else { return 1 }
        guard CFGetTypeID(contents as CFTypeRef) == CGImage.typeID, l.contentsScale > 0 else { return LoomLayerCopyLimit.reach }
        let image = contents as! CGImage
        return 1 + max(0, CGFloat(image.width) / l.contentsScale - l.bounds.width, CGFloat(image.height) / l.contentsScale - l.bounds.height)
    }

    static func plain(from layer: CALayer, to root: CALayer) -> Bool {
        var next: CALayer? = layer
        while let l = next, l !== root {
            if l.opacity != 1 || l.mask != nil || (l.masksToBounds && l.cornerRadius > 0) || l.filters?.isEmpty == false || l.compositingFilter != nil || l.shouldRasterize || l.zPosition != 0
                || !CATransform3DIsAffine(l.transform) { return false }
            let t = CATransform3DGetAffineTransform(l.transform)
            if t.a != 1 || t.b != 0 || t.c != 0 || t.d != 1 || l.animationKeys()?.isEmpty == false { return false }
            next = l.superlayer
        }
        return next === root
    }

    func contains(_ g: LoomMetalGlassGroup) -> Bool { index[ObjectIdentifier(g)] != nil }

    func plan(_ g: LoomMetalGlassGroup) -> LoomMetalGlassGroup.Plan? { index[ObjectIdentifier(g)].map { entries[$0].plan } }

    func hashGlassesBelow(_ g: LoomMetalGlassGroup, into h: inout Hasher) {
        guard let i = index[ObjectIdentifier(g)] else { return }
        for j in entries[i].below {
            h.combine(ObjectIdentifier(entries[j].group))
            h.combine(entries[j].group.draws)
            h.combine(entries[j].clip)
        }
    }

    var commandBuffer: MTLCommandBuffer? {
        if made == nil {
            made = pipelines.queue.makeCommandBuffer()
            if made != nil { held = pipelines.holdTextures() }
        }
        return made
    }

    func content(_ g: LoomMetalGlassGroup) -> (key: Int, active: Bool, stale: Bool)? { index[ObjectIdentifier(g)].map(content(at:)) }

    private func content(at i: Int) -> (key: Int, active: Bool, stale: Bool) {
        if let known = entries[i].content { return known }
        let g = entries[i].group
        var h = Hasher()
        let active = g.hash(root: root, plan: entries[i].plan, skipped: skipped.union(outputs), into: &h)
        h.combine(space.name)
        let key = h.finalize()
        let made = (key: key, active: active, stale: active || g.dirty || g.contentKey != key || g.output.contents == nil)
        entries[i].content = made
        return made
    }

    func backdrop(_ g: LoomMetalGlassGroup) -> MTLTexture? {
        guard let i = index[ObjectIdentifier(g)], let cb = commandBuffer else { return nil }
        let plan = entries[i].plan
        if !planned { capture() }
        let out: MTLTexture
        if let shared, let cropped = pipelines.crop(cb, from: shared.texture, at: [plan.originPixels[0] - shared.origin[0], plan.originPixels[1] - shared.origin[1]],
                                                    width: plan.width, height: plan.height, owner: g) {
            out = cropped
        } else {
            guard let own = capture([plan.originPixels[0], plan.originPixels[1], plan.width, plan.height], owner: g) else { return nil }
            out = own
        }
        let below = entries[i].below.compactMap { j in
            entries[j].group.latest.map { l in
                (texture: l.texture, x: l.origin[0] - plan.originPixels[0], y: l.origin[1] - plan.originPixels[1],
                 clip: entries[j].clip.map { [$0[0] - plan.originPixels[0], $0[1] - plan.originPixels[1], $0[2] - plan.originPixels[0], $0[3] - plan.originPixels[1]] })
            }
        }
        return below.isEmpty || pipelines.over(cb, below, onto: out) ? out : nil
    }

    private func capture() {
        planned = true
        var stale = Set<Int>(), box = [Int.max, Int.max, 0, 0], sum = 0
        for i in entries.indices where content(at: i).stale || entries[i].below.contains(where: stale.contains) {
            let p = entries[i].plan
            stale.insert(i)
            box = [min(box[0], p.originPixels[0]), min(box[1], p.originPixels[1]), max(box[2], p.originPixels[0] + p.width), max(box[3], p.originPixels[1] + p.height)]
            sum += p.width * p.height
        }
        let width = box[2] - box[0], height = box[3] - box[1]
        guard stale.count > 1, width <= 8192, height <= 8192, width * height <= sum * 3 / 2,
              let texture = capture([box[0], box[1], width, height], owner: root) else { return }
        shared = (texture, [box[0], box[1]])
    }

    private func capture(_ px: [Int], owner: AnyObject) -> MTLTexture? {
        guard let first = entries.first, let stop = first.group.owner else { return nil }
        let k = CGFloat(first.plan.root.scale)
        let area = CGRect(x: CGFloat(px[0]) / k, y: CGFloat(px[1]) / k, width: CGFloat(px[2]) / k, height: CGFloat(px[3]) / k)
        let limit = LoomLayerCopyLimit(stop: stop, skipped: skipped, clip: area)
        guard let copy = LoomLayerCopy(root, presentation: true, limit: limit) else { return nil }
        copiedLayers = limit.copied
        return pipelines.capture(copy, origin: area.origin, width: px[2], height: px[3], scale: scale, background: background, space: space.cgSpace, owner: owner)
    }

    func commit() {
        guard let cb = made else { return }
        let done = completions
        cb.addCompletedHandler { cb in
            let ok = cb.error == nil
            let seconds = cb.loomGPUSeconds / Double(max(1, done.count))
            DispatchQueue.main.async {
                CATransaction.begin()
                for completion in done { completion(ok, seconds) }
                CATransaction.commit()
            }
        }
        pipelines.submit(cb, holding: held)
    }
}

struct LoomMetalGlassSpace {
    let name: String
    let cgSpace: CGColorSpace
    let gamma: Double

    static let sRGB = LoomMetalGlassSpace(name: "sRGB", cgSpace: LoomRasterSpace.sRGB, gamma: 2.2)

    static func of(_ space: CGColorSpace?) -> LoomMetalGlassSpace {
        guard let space, space.model == .rgb else { return .sRGB }
        let name = (space.name as String?) ?? (space.copyICCData().map { "icc\(($0 as Data).hashValue)" } ?? "")
        if name.isEmpty || name == (CGColorSpace.sRGB as String) { return .sRGB }
        return LoomMetalGlassSpace(name: name, cgSpace: space, gamma: estimatedGamma(space) ?? 2.2)
    }

    static func estimatedGamma(_ space: CGColorSpace) -> Double? {
        guard space.copyICCData() != nil, let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) else { return nil }
        func g(_ v: CGFloat) -> Double? {
            guard let c = CGColor(colorSpace: space, components: [v, v, v, 1])?.converted(to: linear, intent: .defaultIntent, options: nil),
                  let comps = c.components, comps.count >= 3, comps[1] > 0 else { return nil }
            return log(Double(comps[1])) / log(Double(v))
        }
        guard let a = g(0.25), let b = g(0.5), let c = g(0.75), abs(a - c) < 1e-3 else { return nil }
        return (b * 1000).rounded() / 1000
    }
}

struct LoomMetalGlassWeak {
    weak var glass: LoomMetalGlass?
    init(_ g: LoomMetalGlass) { glass = g }
}

final class LoomMetalGlassBoard {
    var groups: [ObjectIdentifier: LoomMetalGlassGroup] = [:]
    var controls: [ObjectIdentifier: LoomGlassSegmentedControl] = [:]
    var scheduled = false
    var stopFrames: (() -> Void)?
    var idleFrames = 0
    var busy = false
    var observers: [NSObjectProtocol] = []
    private(set) var passes = 0
    private(set) var lastPassSeconds = 0.0
    private(set) var lastHashSeconds = 0.0

    var isEmpty: Bool { groups.isEmpty && controls.isEmpty }

    func register(_ g: LoomMetalGlassGroup, owner: CALayer) {
        groups[ObjectIdentifier(owner)] = g
    }

    func drop(owner: CALayer) {
        groups[ObjectIdentifier(owner)] = nil
    }

    func register(control: LoomGlassSegmentedControl, owner: CALayer) {
        controls[ObjectIdentifier(owner)] = control
    }

    func drop(control owner: CALayer) {
        controls[ObjectIdentifier(owner)] = nil
    }

    func record(pass seconds: Double) {
        passes += 1
        lastPassSeconds = seconds
    }

    func record(hash seconds: Double) {
        lastHashSeconds = seconds
    }
}

@available(macOS 10.14, *)
final class LoomMetalGlassPipelines {
    private static var made = false
    private static var instance: LoomMetalGlassPipelines?
    static var shared: LoomMetalGlassPipelines? {
        if made { return instance }
        made = true
        instance = LoomMetalGlassPipelines()
        return instance
    }

    let device: MTLDevice
    let queue: MTLCommandQueue
    let library: MTLLibrary
    let kernels: MTLLibrary
    let compiledAtRunTime: Bool
    private var pipelines: [String: MTLRenderPipelineState] = [:]
    private var computes: [String: MTLComputePipelineState] = [:]
    private(set) var textures = LoomTextureCache<MTLTexture>(floor: 16 << 20)
    static var idleRelease = 3.0
    private var lastSubmit = 0.0
    private var releaseScheduled = false
    private var renderer: CARenderer?
    private var rendererSpace: CGColorSpace?
    private(set) var fields: [String: [(path: CGPath, texture: MTLTexture)]] = [:]
    static let fetchFree: Set<String> = ["gc_vibrant_frag", "gc_displace_frag", "gc_displace_native_frag", "gc_mix_frag", "gc_group_frag"]
    static var forceFetchFree = false
    private(set) lazy var deviceFetches = LoomMetalGlassPipelines.fetches(device)

    static func fetches(_ device: MTLDevice) -> Bool {
        if #available(macOS 10.15, *) { return device.supportsFamily(.apple1) }
        return false
    }

    static func withoutFetch(_ program: String) -> String {
        var out = program
        for name in fetchFree {
            guard let start = out.range(of: "fragment float4 \(name)(") ?? out.range(of: "fragment half4 \(name)(") else { continue }
            var depth = 0
            var opened = false
            var end = start.lowerBound
            for i in out[start.lowerBound...].indices {
                let c = out[i]
                if c == "{" {
                    depth += 1
                    opened = true
                } else if c == "}" {
                    depth -= 1
                    if opened && depth == 0 {
                        end = out.index(after: i)
                        break
                    }
                }
            }
            if end > start.lowerBound { out.removeSubrange(start.lowerBound..<end) }
        }
        return out
    }
    var framebufferFetch: Bool { deviceFetches && !LoomMetalGlassPipelines.forceFetchFree }
    var gcOrigin: [Float] = [0, 0, 1]
    private lazy var parked: MTLTexture? = device.makeTexture(descriptor: LoomMetalGlassPipelines.surfaceDescriptor(1, 1))
    private(set) lazy var noField: MTLTexture? = {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
        d.usage = .shaderRead
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        t.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: [UInt8](repeating: 0, count: 8), bytesPerRow: 8)
        return t
    }()

    private init?() {
        guard let device = LoomShaders.shared.device, let queue = LoomShaders.shared.queue else { return nil }
        self.device = device
        self.queue = queue
        if let bundled = LoomShaders.builtinBundle().flatMap({ try? device.makeDefaultLibrary(bundle: $0) }),
           bundled.makeFunction(name: "glass_frag") != nil, bundled.makeFunction(name: "lg_capture") != nil, bundled.makeFunction(name: "gc_vibrant_frag") != nil, bundled.makeFunction(name: "loom_glass_diff_frag") != nil {
            library = bundled
            kernels = bundled
            compiledAtRunTime = false
        } else {
            let options = MTLCompileOptions()
            options.fastMathEnabled = true
            let program = LoomMetalGlassPipelines.fetches(device) ? LoomMetalGlassSource.program : LoomMetalGlassPipelines.withoutFetch(LoomMetalGlassSource.program)
            guard let compiled = try? device.makeLibrary(source: program, options: options),
                  let pyramid = try? device.makeLibrary(source: LoomMetalGlassSource.pyramid, options: options) else { return nil }
            library = compiled
            kernels = pyramid
            compiledAtRunTime = true
        }
    }

    static func surfaceDescriptor(_ width: Int, _ height: Int) -> MTLTextureDescriptor {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.shaderRead, .renderTarget]
        return d
    }

    func pipeline(_ vertex: String, _ fragment: String, _ format: MTLPixelFormat, blend: Bool) -> MTLRenderPipelineState? {
        let key = "\(vertex)/\(fragment)/\(format.rawValue)/\(blend)"
        if let p = pipelines[key] { return p }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: vertex)
        d.fragmentFunction = library.makeFunction(name: fragment)
        guard d.vertexFunction != nil, d.fragmentFunction != nil, let a = d.colorAttachments[0] else { return nil }
        a.pixelFormat = format
        if blend {
            a.isBlendingEnabled = true
            a.rgbBlendOperation = .add
            a.alphaBlendOperation = .add
            a.sourceRGBBlendFactor = .one
            a.sourceAlphaBlendFactor = .one
            a.destinationRGBBlendFactor = .oneMinusSourceAlpha
            a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        guard let p = try? device.makeRenderPipelineState(descriptor: d) else { return nil }
        pipelines[key] = p
        return p
    }

    func compute(_ name: String) -> MTLComputePipelineState? {
        if let p = computes[name] { return p }
        guard let f = kernels.makeFunction(name: name), let p = try? device.makeComputePipelineState(function: f) else { return nil }
        computes[name] = p
        return p
    }

    func cached(_ role: String, _ w: Int, _ h: Int, _ format: MTLPixelFormat, mips: Int = 1, writable: Bool = false) -> MTLTexture? {
        let key = "\(role)/\(w)x\(h)/\(format.rawValue)/\(mips)/\(writable)"
        if let t = textures.value(key) { return t }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: mips > 1)
        d.mipmapLevelCount = mips
        d.usage = writable ? [.shaderRead, .shaderWrite, .pixelFormatView] : [.shaderRead, .renderTarget, .pixelFormatView]
        d.storageMode = .private
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        _ = textures.insert(key, t, bytes: t.allocatedSize)
        return t
    }

    func lossyTexture(_ w: Int, _ h: Int, mips: Int) -> MTLTexture? {
        let key = "lossy/\(w)x\(h)/\(mips)"
        if let t = textures.value(key) { return t }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: mips > 1)
        d.mipmapLevelCount = mips
        d.usage = [.shaderRead, .renderTarget]
        d.storageMode = .private
        if #available(macOS 12.5, *) { d.compressionType = .lossy }
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        _ = textures.insert(key, t, bytes: t.allocatedSize)
        return t
    }

    func lossyCaptureRoundTrip(_ cb: MTLCommandBuffer, capture cap: MTLTexture) -> Bool {
        let w = cap.width, h = cap.height
        let key = "lossy-capture-pipeline"
        var state = pipelines[key]
        if state == nil {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = kernels.makeFunction(name: "lg_lossy_vert")
            d.fragmentFunction = kernels.makeFunction(name: "lg_lossy_cap_frag")
            d.colorAttachments[0].pixelFormat = .bgra8Unorm
            guard d.vertexFunction != nil, d.fragmentFunction != nil, let p = try? device.makeRenderPipelineState(descriptor: d) else { return false }
            pipelines[key] = p
            state = p
        }
        guard let state, let back = compute("lg_lossy_cap_back"), let lossy = lossyTexture((w + 63) / 64 * 64, (h + 63) / 64 * 64, mips: 1) else { return false }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = lossy
        rp.colorAttachments[0].loadAction = .dontCare
        rp.colorAttachments[0].storeAction = .store
        guard let re = cb.makeRenderCommandEncoder(descriptor: rp) else { return false }
        let p: [UInt32] = [UInt32(w), UInt32(h)]
        re.setRenderPipelineState(state)
        re.setFragmentTexture(cap, index: 0)
        re.setFragmentBytes(p, length: 8, index: 0)
        re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        re.endEncoding()
        guard let ce = cb.makeComputeCommandEncoder() else { return false }
        ce.setComputePipelineState(back)
        ce.setTexture(lossy, index: 0)
        ce.setTexture(cap, index: 1)
        dispatch(ce, w, h)
        ce.endEncoding()
        return true
    }

    func lossyRoundTrip(_ cb: MTLCommandBuffer, pyramid: MTLTexture, lossy: MTLTexture, level l: Int, flip: Bool) -> Bool {
        let w = max(1, pyramid.width >> l), h = max(1, pyramid.height >> l)
        let key = "lossy-pipeline"
        var state = pipelines[key]
        if state == nil {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = kernels.makeFunction(name: "lg_lossy_vert")
            d.fragmentFunction = kernels.makeFunction(name: "lg_lossy_frag")
            d.colorAttachments[0].pixelFormat = .bgra8Unorm
            guard d.vertexFunction != nil, d.fragmentFunction != nil, let p = try? device.makeRenderPipelineState(descriptor: d) else { return false }
            pipelines[key] = p
            state = p
        }
        guard let state, let back = compute("lg_lossy_back"),
              let view = pyramid.makeTextureView(pixelFormat: pyramid.pixelFormat, textureType: .type2D, levels: l..<(l + 1), slices: 0..<1) else { return false }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = lossy
        rp.colorAttachments[0].level = l
        rp.colorAttachments[0].loadAction = .dontCare
        rp.colorAttachments[0].storeAction = .store
        guard let re = cb.makeRenderCommandEncoder(descriptor: rp) else { return false }
        var f: UInt32 = flip ? 1 : 0
        re.setRenderPipelineState(state)
        re.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(w), height: Double(h), znear: 0, zfar: 1))
        re.setFragmentTexture(view, index: 0)
        re.setFragmentBytes(&f, length: 4, index: 0)
        re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        re.endEncoding()
        guard let ce = cb.makeComputeCommandEncoder() else { return false }
        let p: [UInt32] = [f, UInt32(l)]
        ce.setComputePipelineState(back)
        ce.setTexture(lossy, index: 0)
        ce.setTexture(view, index: 1)
        ce.setBytes(p, length: 8, index: 0)
        dispatch(ce, w, h)
        ce.endEncoding()
        return true
    }

    func beginPass() { textures.beginPass() }

    func holdTextures() -> Int { textures.submit() }

    @discardableResult
    func submit(_ cb: MTLCommandBuffer, holding held: Int? = nil) -> Int {
        let serial = textures.submit()
        cb.addCompletedHandler { [weak self] _ in
            DispatchQueue.main.async {
                self?.textures.complete(serial)
                if let held { self?.textures.complete(held) }
            }
        }
        cb.commit()
        lastSubmit = CACurrentMediaTime()
        scheduleRelease(after: LoomMetalGlassPipelines.idleRelease)
        return serial
    }

    func finish(_ cb: MTLCommandBuffer) {
        let serial = submit(cb)
        cb.waitUntilCompleted()
        textures.complete(serial)
    }

    private func scheduleRelease(after delay: Double) {
        guard !releaseScheduled else { return }
        releaseScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.releaseScheduled = false
            let quiet = CACurrentMediaTime() - self.lastSubmit
            if quiet < LoomMetalGlassPipelines.idleRelease {
                self.scheduleRelease(after: LoomMetalGlassPipelines.idleRelease - quiet)
            } else {
                self.releaseIdle()
            }
        }
    }

    func releaseIdle() {
        _ = textures.removeIdle()
        fields.removeAll()
        if let parked { renderer?.setDestination(parked) }
    }

    func purge() {
        textures = LoomTextureCache(floor: textures.floor)
        fields.removeAll()
        renderer = nil
    }

    static func steps(_ path: CGPath, rect: CGRect) -> [MetalGlassPathSDF.Step] {
        var steps: [MetalGlassPathSDF.Step] = []
        path.applyWithBlock { element in
            let e = element.pointee
            func p(_ i: Int) -> [Double] { [Double(e.points[i].x - rect.minX), Double(rect.maxY - e.points[i].y)] }
            switch e.type {
            case .moveToPoint: steps.append(.move(p(0)))
            case .addLineToPoint: steps.append(.line(p(0)))
            case .addQuadCurveToPoint: steps.append(.quad(p(0), p(1)))
            case .addCurveToPoint: steps.append(.cubic(p(0), p(1), p(2)))
            case .closeSubpath: steps.append(.close)
            @unknown default: break
            }
        }
        return steps
    }

    private func flood(_ path: CGPath, rect: CGRect, scale: Double, width w: Int, height h: Int, into dist: MTLTexture, commandBuffer cb: MTLCommandBuffer) -> Bool {
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
        ctx.setShouldAntialias(true)
        ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        ctx.translateBy(x: -rect.minX, y: -rect.minY)
        ctx.addPath(path)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fillPath()
        let md = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .a8Unorm, width: w, height: h, mipmapped: false)
        md.usage = .shaderRead
        guard let data = ctx.data, let mask = device.makeTexture(descriptor: md),
              var src = cached("field.seedA", w, h, .rg32Uint), var dst = cached("field.seedB", w, h, .rg32Uint) else { return false }
        mask.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: ctx.bytesPerRow)
        let thr = MetalGlassPathSDF.threshold
        guard fieldPass(cb, "brim_init", into: src, textures: [mask], bytes: MetalGlassPathSDF.halves([thr])) else { return false }
        for jump in MetalGlassPathSDF.jumps(width: w, height: h) {
            guard fieldPass(cb, "brim_jump", into: dst, textures: [src, mask], bytes: MetalGlassPathSDF.halves([Float(jump), 0, thr])) else { return false }
            swap(&src, &dst)
        }
        return fieldPass(cb, "sdf_gen_field", into: dist, textures: [src, mask], floats: [thr, 0, Float(1 / scale), 0])
    }

    func field(_ path: CGPath, rect: CGRect, scale: Double, distances: (zero: Double, one: Double)? = nil, dark: Bool = false, commandBuffer cb: MTLCommandBuffer) -> MTLTexture? {
        guard let (w, h) = MetalGlassPathSDF.pixelSize(width: Double(rect.width), height: Double(rect.height), scale: scale) else { return nil }
        let box = path.boundingBoxOfPath
        let m = Double(min(box.width, box.height))
        let distances = distances ?? (MetalGlassPathSDF.margin(m: m, dark: dark), -m / 2)
        let key = "\(box.minX)/\(box.minY)/\(box.width)/\(box.height)/\(rect.minX)/\(rect.minY)/\(w)x\(h)/\(scale)/\(distances)"
        if let t = fields[key]?.first(where: { $0.path == path })?.texture { return t }
        let od = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        od.usage = [.shaderRead, .renderTarget]
        od.storageMode = .private
        guard let out = device.makeTexture(descriptor: od), let dist = cached("field.dist", w, h, .r32Float),
              let tmp = cached("field.tmp", w, h, .r16Float), let blurred = cached("field.blur", w, h, .r16Float) else { return nil }
        if let outline = MetalGlassPathSDF.segments(LoomMetalGlassPipelines.steps(path, rect: rect)), MetalGlassPathSDF.affordable(width: w, height: h, segments: outline.count / 4),
           let buffer = device.makeBuffer(bytes: outline, length: outline.count * 4, options: .storageModeShared) {
            guard fieldPass(cb, "sdf_gen_path", into: dist, textures: [], floats: [Float(1 / scale), Float(outline.count / 4)], buffer: buffer) else { return nil }
        } else if !flood(path, rect: rect, scale: scale, width: w, height: h, into: dist, commandBuffer: cb) {
            return nil
        }
        let sigma = Float(MetalGlassPathSDF.normalSigmaPixels)
        guard fieldPass(cb, "sdf_gen_blur", into: tmp, textures: [dist], floats: [1, 0, sigma]),
              fieldPass(cb, "sdf_gen_blur", into: blurred, textures: [tmp], floats: [0, 1, sigma]),
              fieldPass(cb, "sdf_gen_gradients", into: out, textures: [dist, blurred], floats: [1, 0, 1, 0, Float(distances.zero), Float(distances.one)]) else { return nil }
        let held = fields.values.joined().reduce((count: 0, pixels: 0)) { ($0.count + 1, $0.pixels + $1.texture.width * $1.texture.height) }
        if held.count >= MetalGlassPathSDF.cachedFields || held.pixels + w * h > MetalGlassPathSDF.cachedFieldPixels { fields.removeAll() }
        fields[key, default: []].append((path, out))
        return out
    }

    private func roundedField(_ e: MetalGlassElement, index: Int, rect: CGRect, scale: Double, commandBuffer cb: MTLCommandBuffer) -> MTLTexture? {
        guard let (w, h) = MetalGlassPathSDF.pixelSize(width: Double(rect.width), height: Double(rect.height), scale: scale), let out = cached("group.rounded.\(index)", w, h, .rgba16Float) else { return nil }
        let a = MetalGlassPacker.sdfArgs(e)
        let origin = [Float(Double(rect.minX) - e.frame[0] - e.frame[2] / 2), Float(Double(rect.maxY) - e.frame[1] - e.frame[3] / 2), Float(scale), 0]
        return fieldPass(cb, "loom_sdf_rounded_frag", into: out, textures: [], floats: origin + a.arg + a.arg2) ? out : nil
    }

    func groupField(_ group: [(path: CGPath, rect: CGRect, rounded: MetalGlassElement?)], rect: CGRect, smoothness: Double, clamp: Double, scale: Double,
                    commandBuffer cb: MTLCommandBuffer) -> MTLTexture? {
        guard MetalGlassPathSDF.usable([Double(rect.minX), Double(rect.maxY)]), let (w, h) = MetalGlassPathSDF.pixelSize(width: Double(rect.width), height: Double(rect.height), scale: scale), var src = cached("group.a", w, h, .rgba16Float), var dst = cached("group.b", w, h, .rgba16Float) else { return nil }
        let inner = (group.map { Double(min($0.path.boundingBoxOfPath.width, $0.path.boundingBoxOfPath.height)) }.min() ?? 0) / 2
        var parts: [(field: MTLTexture, x: Int, y: Int)] = []
        for e in group {
            guard let f = e.rounded.map({ roundedField($0, index: parts.count, rect: e.rect, scale: scale, commandBuffer: cb) }) ?? field(e.path, rect: e.rect, scale: scale, distances: (clamp, -inner), commandBuffer: cb) else { return nil }
            guard MetalGlassPathSDF.usable([Double(e.rect.minX), Double(e.rect.maxY)]) else { return nil }
            parts.append((f, Int((Double(e.rect.minX - rect.minX) * scale).rounded()), Int((Double(rect.maxY - e.rect.maxY) * scale).rounded())))
        }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = src
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: clamp, green: 0, blue: 0, alpha: 0)
        rp.colorAttachments[0].storeAction = .store
        guard let clear = cb.makeRenderCommandEncoder(descriptor: rp) else { return nil }
        clear.endEncoding()
        for p in parts {
            guard fieldPass(cb, "sdf_group_union", into: dst, textures: [src, p.field], floats: [Float(p.x), Float(p.y), Float(smoothness), Float(clamp)]) else { return nil }
            swap(&src, &dst)
        }
        return src
    }

    private func fieldPass(_ cb: MTLCommandBuffer, _ fragment: String, into t: MTLTexture, textures: [MTLTexture], bytes: [UInt8]? = nil, floats: [Float]? = nil, buffer: MTLBuffer? = nil) -> Bool {
        guard let state = pipeline("sdf_gen_vert", fragment, t.pixelFormat, blend: false) else { return false }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = t
        rp.colorAttachments[0].loadAction = .dontCare
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return false }
        enc.setRenderPipelineState(state)
        for (i, x) in textures.enumerated() { enc.setFragmentTexture(x, index: i) }
        if let bytes { enc.setFragmentBytes(bytes, length: bytes.count, index: 0) }
        if let floats { enc.setFragmentBytes(floats, length: floats.count * 4, index: 0) }
        if let buffer { enc.setFragmentBuffer(buffer, offset: 0, index: 1) }
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        enc.endEncoding()
        return true
    }

    func capture(_ copy: LoomLayerCopy, origin: CGPoint, width: Int, height: Int, scale: CGFloat, background: CGColor, space: CGColorSpace, owner: AnyObject? = nil) -> MTLTexture? {
        guard let texture = cached("backdrop.\(owner.map { ObjectIdentifier($0).hashValue } ?? 0)", width, height, .bgra8Unorm), let clear = queue.makeCommandBuffer() else { return nil }
        let rgba = background.converted(to: space, intent: .defaultIntent, options: nil)?.components ?? [1, 1, 1, 1]
        let c = rgba.count >= 4 ? rgba : [rgba[0], rgba[0], rgba[0], rgba.count > 1 ? rgba[1] : 1]
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(Double(c[0] * c[3]), Double(c[1] * c[3]), Double(c[2] * c[3]), Double(c[3]))
        guard let encoder = clear.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        encoder.endEncoding()
        clear.commit()
        let r: CARenderer
        if let kept = renderer, rendererSpace === space {
            kept.setDestination(texture)
            r = kept
        } else {
            r = CARenderer(mtlTexture: texture, options: [kCARendererColorSpace: space, kCARendererMetalCommandQueue: queue])
            renderer = r
            rendererSpace = space
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let canvas = LoomShaderSource()
        canvas.anchorPoint = .zero
        canvas.frame = CGRect(x: 0, y: 0, width: width, height: height)
        canvas.sublayerTransform = CATransform3DScale(CATransform3DMakeTranslation(0, CGFloat(height), 0), scale, -scale, 1)
        let holder = LoomShaderSource()
        holder.anchorPoint = .zero
        holder.frame = CGRect(x: 0, y: 0, width: CGFloat(width) / scale, height: CGFloat(height) / scale)
        holder.bounds.origin = origin
        holder.isGeometryFlipped = true
        let root = copy.make()
        root.anchorPoint = .zero
        root.position = .zero
        root.transform = CATransform3DIdentity
        root.opacity = 1
        root.isHidden = false
        holder.addSublayer(root)
        canvas.addSublayer(holder)
        r.layer = canvas
        r.bounds = canvas.bounds
        CATransaction.commit()
        CATransaction.flush()
        r.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        r.addUpdate(r.bounds)
        r.render()
        r.endFrame()
        r.layer = nil
        CATransaction.flush()
        return texture
    }

    private func pass(_ cb: MTLCommandBuffer, target: MTLTexture, load: Bool) -> MTLRenderCommandEncoder? {
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = load ? .load : .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        rp.colorAttachments[0].storeAction = .store
        return cb.makeRenderCommandEncoder(descriptor: rp)
    }

    func render(_ plan: LoomMetalGlassGroup.Plan, backdrop: MTLTexture, overlay: MTLTexture?, keepComposite: Bool, into target: MTLTexture? = nil,
                content: ((MTLCommandBuffer, MTLTexture) -> Bool)? = nil, lensed: (MTLTexture, CGRect)? = nil, batch: LoomMetalGlassBatch? = nil, completion: ((Bool, Double) -> Void)? = nil) -> MTLTexture? {
        guard let cb = batch?.commandBuffer ?? queue.makeCommandBuffer() else { return nil }
        let W = backdrop.width, H = backdrop.height
        guard let out = target ?? (keepComposite ? device.makeTexture(descriptor: LoomMetalGlassPipelines.surfaceDescriptor(W, H)) : cached("composite", W, H, .bgra8Unorm)),
              copy(cb, from: backdrop, to: out), encode(plan, source: backdrop, out: out, commandBuffer: cb, content: lensed, beforeRim: content.map { c in { c($0, out) } }) else { return nil }
        if let overlay {
            var keep: [Float]?
            if let l = plan.lensed {
                let k = Float(plan.scene.scale)
                let f = l.frame
                keep = [Float(f.minX) * k, Float(f.minY) * k, Float(f.maxX) * k, Float(f.maxY) * k]
            }
            if !diff(cb, composite: out, backdrop: backdrop, into: overlay, keep: keep) { return nil }
        }
        if let batch, let completion {
            batch.completions.append(completion)
            return out
        }
        if let completion {
            cb.addCompletedHandler { done in
                let ok = done.error == nil
                let seconds = done.loomGPUSeconds
                DispatchQueue.main.async { completion(ok, seconds) }
            }
            submit(cb)
            return out
        }
        finish(cb)
        return cb.error == nil ? out : nil
    }

    func crop(_ cb: MTLCommandBuffer, from src: MTLTexture, at o: [Int], width: Int, height: Int, owner: AnyObject) -> MTLTexture? {
        guard o[0] >= 0, o[1] >= 0, o[0] + width <= src.width, o[1] + height <= src.height,
              let out = cached("backdrop.\(ObjectIdentifier(owner).hashValue)", width, height, .bgra8Unorm), let blit = cb.makeBlitCommandEncoder() else { return nil }
        blit.copy(from: src, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: o[0], y: o[1], z: 0), sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: out, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
        return out
    }

    func over(_ cb: MTLCommandBuffer, _ glasses: [(texture: MTLTexture, x: Int, y: Int, clip: [Int]?)], onto out: MTLTexture) -> Bool {
        guard let state = pipeline("gc_vert", "loom_glass_over_frag", out.pixelFormat, blend: true), let enc = pass(cb, target: out, load: true) else { return false }
        let c = gcC(CGSize(width: out.width, height: out.height))
        enc.setRenderPipelineState(state)
        enc.setVertexBytes(c, length: c.count * 4, index: 1)
        for g in glasses {
            let c = g.clip ?? [Int.min, Int.min, Int.max, Int.max]
            let x0 = max(0, g.x, c[0]), y0 = max(0, g.y, c[1]), x1 = min(out.width, g.x + g.texture.width, c[2]), y1 = min(out.height, g.y + g.texture.height, c[3])
            guard x1 > x0, y1 > y0 else { continue }
            let at = [Int32(g.x), Int32(g.y)]
            enc.setScissorRect(MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
            enc.setFragmentBytes(at, length: 8, index: 0)
            enc.setFragmentTexture(g.texture, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        enc.endEncoding()
        return true
    }

    func gcC(_ canvas: CGSize) -> [Float] { [Float(canvas.width), Float(canvas.height)] + gcOrigin }

    func copy(_ cb: MTLCommandBuffer, from src: MTLTexture, to dst: MTLTexture) -> Bool {
        guard let blit = cb.makeBlitCommandEncoder() else { return false }
        blit.copy(from: src, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0), sourceSize: MTLSize(width: min(src.width, dst.width), height: min(src.height, dst.height), depth: 1),
                  to: dst, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
        return true
    }

    func snapshot(_ cb: MTLCommandBuffer, _ out: MTLTexture, role: String) -> MTLTexture? {
        guard let t = cached(role, out.width, out.height, out.pixelFormat), copy(cb, from: out, to: t) else { return nil }
        return t
    }

    func diff(_ cb: MTLCommandBuffer, composite: MTLTexture, backdrop: MTLTexture, into overlay: MTLTexture, keep: [Float]? = nil) -> Bool {
        guard let state = pipeline("gc_vert", keep == nil ? "loom_glass_diff_frag" : "loom_glass_diff_keep_frag", overlay.pixelFormat, blend: false),
              let enc = pass(cb, target: overlay, load: false) else { return false }
        if let keep { enc.setFragmentBytes(keep, length: 16, index: 0) }
        let c = gcC(CGSize(width: overlay.width, height: overlay.height))
        enc.setRenderPipelineState(state)
        enc.setVertexBytes(c, length: c.count * 4, index: 1)
        enc.setFragmentTexture(composite, index: 0)
        enc.setFragmentTexture(backdrop, index: 1)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        enc.endEncoding()
        return true
    }

    func encode(_ plan: LoomMetalGlassGroup.Plan, source: MTLTexture, out: MTLTexture, commandBuffer cb: MTLCommandBuffer,
                foregroundAspect: Double? = nil, layerOpacity: Double? = nil, content: (MTLTexture, CGRect)? = nil, beforeRim: ((MTLCommandBuffer) -> Bool)? = nil) -> Bool {
        let scene = plan.scene
        guard scene.renderOptions.drawGlass, !scene.elements.isEmpty else { return beforeRim?(cb) ?? true }
        let W = out.width, H = out.height
        var layerBefore: MTLTexture?
        func open() -> Bool {
            guard layerOpacity != nil else { return true }
            layerBefore = snapshot(cb, out, role: "layer.before")
            return layerBefore != nil
        }
        func close() -> Bool {
            guard let o = layerOpacity, let b = layerBefore else { return true }
            return controlPass(cb, out, "gc_mix_frag", canvas: CGSize(width: W, height: H), params: [Float(o)], texture: b)
        }
        if let o = layerOpacity, o < 1, content == nil, plan.sdfPath == nil, plan.sdfGroup.isEmpty {
            return encodeGroup(plan, source: source, out: out, commandBuffer: cb, foregroundAspect: foregroundAspect, opacity: o, beforeRim: beforeRim)
        }
        guard let pyr = buildPyramid(plan, source: source, commandBuffer: cb), open() else { return false }
        let saved = gcOrigin
        gcOrigin = [Float(plan.originPixels[0]), Float(plan.originPixels[1]), Float(plan.root.scale)]
        defer { gcOrigin = saved }
        let RW = plan.rootPixels[0], RH = plan.rootPixels[1]
        let u = MetalGlassPacker.pack(scene: plan.shader, capture: plan.pyramid.geometry)
        var sdf = noField
        var q: [Float] = [0, 0, 1, 1]
        if let path = plan.sdfPath, let t = field(path, rect: plan.sdfRect, scale: scene.scale, dark: plan.sdfDark, commandBuffer: cb) {
            sdf = t
            q = plan.rootRect(plan.sdfRect)
        } else if !plan.sdfGroup.isEmpty,
                  let t = groupField(plan.sdfGroup, rect: plan.sdfRect, smoothness: plan.sdfSmoothness, clamp: plan.sdfClamp, scale: scene.scale, commandBuffer: cb) {
            sdf = t
            q = plan.rootRect(plan.sdfRect)
        }
        guard let sdf else { return false }
        let textured = sdf !== noField
        func frag(_ name: String) -> String { textured ? name + "_sdf" : name }
        guard let glass = pipeline("canvas_vert", frag("glass_frag"), out.pixelFormat, blend: true), let enc = pass(cb, target: out, load: true) else { return false }
        enc.setRenderPipelineState(glass)
        enc.setVertexBytes(u, length: u.count * 4, index: 1)
        enc.setFragmentBytes(u, length: u.count * 4, index: 1)
        enc.setFragmentTexture(pyr, index: 0)
        enc.setFragmentTexture(sdf, index: 7)
        enc.setFragmentBytes(q, length: q.count * 4, index: 7)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        enc.endEncoding()
        guard close() else { return false }
        func stage(_ fragment: String, _ params: [Float], blend: Bool = false, source: MTLTexture? = nil) -> Bool {
            guard let copy = source ?? snapshot(cb, out, role: "snapshot"), let state = pipeline("canvas_vert", fragment, out.pixelFormat, blend: blend),
                  let enc = pass(cb, target: out, load: true) else { return false }
            enc.setRenderPipelineState(state)
            enc.setVertexBytes(u, length: u.count * 4, index: 1)
            enc.setFragmentBytes(u, length: u.count * 4, index: 1)
            enc.setFragmentBytes(params, length: params.count * 4, index: 2)
            enc.setFragmentTexture(copy, index: 0)
            enc.setFragmentTexture(sdf, index: 7)
            enc.setFragmentBytes(q, length: q.count * 4, index: 7)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            enc.endEncoding()
            return true
        }
        let gamma = scene.renderOptions.targetGamma
        if let t = scene.tint, !stage(frag("tint_frag"), MetalGlassTintPacker.pack(t, gamma: gamma, offscreen8: true)) { return false }
        if let f = scene.contentFill, !stage(frag("tint_frag"), MetalGlassTintPacker.pack(f, gamma: gamma)) { return false }
        if let f = scene.foreground, let (tex, rect) = content {
            var fp = MetalGlassForegroundPacker.pack(f, scale: scene.scale, width: tex.width, height: tex.height)
            fp[18] = Float(rect.minX + plan.canvas.minX)
            fp[19] = Float(rect.minY + plan.canvas.minY)
            fp[20] = Float(rect.width)
            fp[21] = Float(rect.height)
            if !stage("foreground_frag_sdf", fp, blend: true, source: tex) { return false }
        } else if let f = scene.foreground {
            var fp = MetalGlassForegroundPacker.pack(f, scale: scene.scale, width: RW, height: RH)
            if let a = foregroundAspect, a > 0 {
                fp[0] = Float(scene.scale / (a * Double(RH)))
                fp[3] = Float(scene.scale * a / Double(RW))
            }
            if !open() || !stage(frag("foreground_frag"), fp, blend: true) || !close() { return false }
        }
        if let beforeRim, !beforeRim(cb) { return false }
        if scene.renderOptions.drawRim, let rim = scene.rim, rim.opacity > 0,
           !open() || !stage(frag("rim_frag"), MetalGlassRimPacker.pack(rim, gamma: gamma)) || !close() { return false }
        return true
    }

    func overPass(_ cb: MTLCommandBuffer, _ out: MTLTexture, _ fragment: String, canvas: CGSize, params: [Float], texture: MTLTexture) -> Bool {
        guard let state = pipeline("gc_vert", fragment, out.pixelFormat, blend: true) else { return false }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = out
        rp.colorAttachments[0].loadAction = .load
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return false }
        enc.setRenderPipelineState(state)
        let c = gcC(CGSize(width: canvas.width, height: canvas.height))
        enc.setVertexBytes(c, length: c.count * 4, index: 1)
        let ps = params.isEmpty ? [Float(0)] : params
        enc.setFragmentBytes(ps, length: ps.count * 4, index: 2)
        enc.setFragmentTexture(texture, index: 0)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        enc.endEncoding()
        return true
    }

    private func encodeGroup(_ plan: LoomMetalGlassGroup.Plan, source: MTLTexture, out: MTLTexture, commandBuffer cb: MTLCommandBuffer,
                             foregroundAspect: Double?, opacity o: Double, beforeRim: ((MTLCommandBuffer) -> Bool)?) -> Bool {
        let scene = plan.scene
        let W = out.width, H = out.height
        let canvas = CGSize(width: W, height: H)
        guard let pyr = buildPyramid(plan, source: source, commandBuffer: cb), let off = cached("layer.group", W, H, out.pixelFormat) else { return false }
        let saved = gcOrigin
        gcOrigin = [Float(plan.originPixels[0]), Float(plan.originPixels[1]), Float(plan.root.scale)]
        defer { gcOrigin = saved }
        let RW = plan.rootPixels[0], RH = plan.rootPixels[1]
        let u = MetalGlassPacker.pack(scene: plan.shader, capture: plan.pyramid.geometry)
        let q: [Float] = [0, 0, 1, 1]
        guard let sdf = noField else { return false }
        func into(_ fragment: String, _ params: [Float]?, _ tex: MTLTexture) -> Bool {
            guard let state = pipeline("canvas_vert", fragment, out.pixelFormat, blend: false), let enc = pass(cb, target: off, load: false) else { return false }
            enc.setRenderPipelineState(state)
            enc.setVertexBytes(u, length: u.count * 4, index: 1)
            enc.setFragmentBytes(u, length: u.count * 4, index: 1)
            if let params { enc.setFragmentBytes(params, length: params.count * 4, index: 2) }
            enc.setFragmentTexture(tex, index: 0)
            enc.setFragmentTexture(sdf, index: 7)
            enc.setFragmentBytes(q, length: q.count * 4, index: 7)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            enc.endEncoding()
            return true
        }
        guard into("glass_frag", nil, pyr), controlPass(cb, out, "gc_group_frag", canvas: canvas, params: [Float(o)], texture: off) else { return false }
        if let f = scene.foreground {
            var fp = MetalGlassForegroundPacker.pack(f, scale: scene.scale, width: RW, height: RH)
            if let a = foregroundAspect, a > 0 {
                fp[0] = Float(scene.scale / (a * Double(RH)))
                fp[3] = Float(scene.scale * a / Double(RW))
            }
            guard let snap = snapshot(cb, out, role: "snapshot"), into("foreground_frag", fp, snap),
                  overPass(cb, out, "gc_over_p_frag", canvas: canvas, params: [Float(o)], texture: off) else { return false }
        }
        if let beforeRim, !beforeRim(cb) { return false }
        if scene.renderOptions.drawRim, var rim = scene.rim, rim.opacity > 0 {
            rim.opacity *= o
            guard let snap = snapshot(cb, out, role: "snapshot"), let state = pipeline("canvas_vert", "rim_frag", out.pixelFormat, blend: false),
                  let enc = pass(cb, target: out, load: true) else { return false }
            let rp = MetalGlassRimPacker.pack(rim, gamma: scene.renderOptions.targetGamma)
            enc.setRenderPipelineState(state)
            enc.setVertexBytes(u, length: u.count * 4, index: 1)
            enc.setFragmentBytes(u, length: u.count * 4, index: 1)
            enc.setFragmentBytes(rp, length: rp.count * 4, index: 2)
            enc.setFragmentTexture(snap, index: 0)
            enc.setFragmentTexture(sdf, index: 7)
            enc.setFragmentBytes(q, length: q.count * 4, index: 7)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            enc.endEncoding()
        }
        return true
    }

    private func dispatch(_ enc: MTLComputeCommandEncoder, _ w: Int, _ h: Int) {
        let tw = 16, th = 16
        enc.dispatchThreadgroups(MTLSize(width: (w + tw - 1) / tw, height: (h + th - 1) / th, depth: 1), threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
    }

    private func buildPyramid(_ glass: LoomMetalGlassGroup.Plan, source frame: MTLTexture, commandBuffer cb: MTLCommandBuffer) -> MTLTexture? {
        let plan = glass.pyramid
        let stored = plan.storedSize
        guard let cap = cached("capture", plan.capSize[0], plan.capSize[1], plan.captureHalf ? .rgba16Float : .rgba8Unorm, writable: true),
              let pyr = cached("pyramid8", stored[0], stored[1], .rgba8Unorm, mips: plan.mips, writable: true),
              let capture = compute("lg_capture"), var enc = cb.makeComputeCommandEncoder() else { return nil }
        let ro = glass.scene.renderOptions
        let co = plan.capOriginCanvas
        let cp: [Float] = [Float(co[0]), Float(co[1]), Float(plan.capSize[0]), Float(plan.capSize[1]),
                           Float(plan.cpx), plan.downsampleCapture ? 1 : 0, Float(glass.rootPixels[0]), Float(glass.rootPixels[1]),
                           plan.yUp ? 1 : 0, Float(glass.originPixels[0]), Float(glass.originPixels[1])]
        enc.setComputePipelineState(capture)
        enc.setTexture(frame, index: 0)
        enc.setTexture(cap, index: 1)
        enc.setBytes(cp, length: cp.count * 4, index: 0)
        dispatch(enc, plan.capSize[0], plan.capSize[1])
        if (ro.captureLossy || (ro.compressionRule && plan.captureLossyByRule)) && !plan.captureHalf && plan.yUp {
            enc.endEncoding()
            guard lossyCaptureRoundTrip(cb, capture: cap), let e = cb.makeComputeCommandEncoder() else { return nil }
            enc = e
        }
        if plan.skipsPyramid {
            enc.endEncoding()
            return cap
        }
        let base = plan.texCoordBase
        let flip: Int32 = plan.yUp ? 1 : 0
        let hi = [plan.capSize[0] - 1, plan.capSize[1] - 1]
        let edgeMode = Int32(glass.scene.renderOptions.pyramidEdgeMode)
        var l1Level = 0
        func level(_ l: Int) -> MTLTexture? {
            pyr.makeTextureView(pixelFormat: .rgba8Unorm, textureType: .type2D, levels: l..<(l + 1), slices: 0..<1)
        }
        if !plan.noBaseMip {
            guard let copy = compute("lg_copy_base"), let l0 = level(0) else { enc.endEncoding(); return nil }
            let p: [Int32] = [Int32(base[0]), Int32(base[1]), Int32(hi[0]), Int32(hi[1]), Int32(stored[0]), Int32(stored[1]), edgeMode,
                              flip, Int32(plan.capSize[1])]
            enc.setComputePipelineState(copy)
            enc.setTexture(cap, index: 0)
            enc.setTexture(l0, index: 1)
            enc.setBytes(p, length: p.count * 4, index: 0)
            dispatch(enc, stored[0], stored[1])
            l1Level = 1
        }
        if l1Level < plan.mips {
            guard let blur = compute("lg_copy_blur"), let l1 = level(l1Level) else { enc.endEncoding(); return nil }
            let w = max(1, plan.dst0[0] >> 1), h = max(1, plan.dst0[1] >> 1)
            let p: [Int32] = [Int32(base[0]), Int32(base[1]), Int32(hi[0]), Int32(hi[1]), Int32(w), Int32(h), edgeMode,
                              flip, Int32(plan.capSize[1])]
            enc.setComputePipelineState(blur)
            enc.setTexture(cap, index: 0)
            enc.setTexture(l1, index: 1)
            enc.setBytes(p, length: p.count * 4, index: 0)
            dispatch(enc, w, h)
        }
        let lossy = ro.pyramidLossy && (!ro.compressionRule || plan.pyramidLossyByRule) ? lossyTexture(stored[0], stored[1], mips: plan.mips) : nil
        var open: MTLComputeCommandEncoder? = enc
        if let lossy {
            enc.endEncoding()
            open = nil
            for l in 0...min(l1Level, plan.mips - 1) where !lossyRoundTrip(cb, pyramid: pyr, lossy: lossy, level: l, flip: plan.yUp) { return nil }
        }
        if l1Level + 1 < plan.mips {
            guard let down = compute("lg_downsample") else { open?.endEncoding(); return nil }
            for l in (l1Level + 1)..<plan.mips {
                if open == nil { open = cb.makeComputeCommandEncoder() }
                guard let e = open, let src = level(l - 1), let dst = level(l) else { open?.endEncoding(); return nil }
                let w = max(1, stored[0] >> l), h = max(1, stored[1] >> l)
                let p: [Float] = [Float(w), Float(h), 1 / Float(w), 1 / Float(h), plan.yUp ? 1 : 0]
                e.setComputePipelineState(down)
                e.setTexture(src, index: 0)
                e.setTexture(dst, index: 1)
                e.setBytes(p, length: p.count * 4, index: 0)
                dispatch(e, w, h)
                if let lossy {
                    e.endEncoding()
                    open = nil
                    if !lossyRoundTrip(cb, pyramid: pyr, lossy: lossy, level: l, flip: plan.yUp) { return nil }
                }
            }
        }
        open?.endEncoding()
        return pyr
    }
}

extension Renderer {
    static func metalGlassLook(_ v: Value, _ e: Element, theme: LoomTheme, keyWindow: Bool, pressed: Bool) -> LoomMetalGlassLook {
        var look = LoomMetalGlassLook()
        switch LoomSurfaceValues.field(v, "appearance")?.text {
        case "dark": look.dark = true
        case "light": look.dark = false
        case "chrome": look.dark = Renderer.lightness(theme.color(.token("background"), default: "background")) < 0.5
        default: look.dark = theme.isDark
        }
        look.clear = LoomSurfaceValues.field(v, "style")?.text == "clear"
        look.keyWindow = keyWindow
        look.interacting = pressed && LoomGlassTouch.isInteractive(e)
        if let t = LoomSurfaceValues.field(v, "tint"), t != .null {
            var tint = Renderer.glassTint(t, theme: theme)
            if let a = LoomSurfaceValues.field(v, "tintAlpha")?.asDouble { tint = tint.copy(alpha: CGFloat(a)) ?? tint }
            let srgb = tint.converted(to: LoomRasterSpace.sRGB, intent: .defaultIntent, options: nil) ?? tint
            let c = (srgb.components ?? []).map(Double.init)
            look.tint = c.count >= 4 ? Array(c.prefix(4)) : (c.count == 2 ? [c[0], c[0], c[0], c[1]] : nil)
        }
        look.radius = LoomSurfaceValues.number(v, "radius", "cornerRadius", default: e.style.cornerRadius > 0 ? e.style.cornerRadius : 16)
        look.clip = LoomSurfaceValues.field(v, "clip")?.isTruthy ?? false
        look.contentLensing = LoomSurfaceValues.field(v, "contentLensing")?.isTruthy ?? false
        return look
    }

    func metalGlassContainer(_ e: Element) -> (Element, LoomLayer)? {
        var p = e.parent
        while let x = p {
            if x.style.glassGroup >= 0 {
                guard let l = x.renderObject as? LoomLayer else { return nil }
                return (x, l)
            }
            p = x.parent
        }
        return nil
    }

    func applyMetalGlass(_ l: LoomLayer, _ e: Element, _ v: Value) {
        if let g = l.surface?.glass {
            recycleGlass(g)
            l.surface?.glass = nil
        }
        if let h = l.surface?.hostedGlass {
            recycleHostedGlass(h)
            l.surface?.hostedGlass = nil
        }
        let surface = l.surfaceIfNeeded()
        let glass = surface.metalGlass ?? LoomMetalGlass(layer: l)
        surface.metalGlass = glass
        glass.layer = l
        let key = LoomMetalGlass.stills ? LoomMetalGlass.stillKey : metalGlassKeyWindow
        glass.look = Renderer.metalGlassLook(v, e, theme: theme, keyWindow: key, pressed: l.pressTransform != nil)
        glass.path = glassOutline(l, e)
        let target: LoomMetalGlassGroup
        let owner: CALayer
        if let (container, cl) = metalGlassContainer(e) {
            let cs = cl.surfaceIfNeeded()
            let spacing = max(0, container.style.glassGroup)
            if cs.metalGlassGroup == nil || cs.metalGlassGroup?.spacing != spacing {
                cs.metalGlassGroup?.unmount()
                cs.metalGlassGroup = LoomMetalGlassGroup(spacing: spacing)
            }
            target = cs.metalGlassGroup ?? glass.own
            owner = cl
            if glass.own.owner != nil {
                glass.own.unmount()
                metalGlass.drop(owner: l)
            }
        } else {
            target = glass.own
            owner = l
        }
        if let old = glass.group, old !== target { old.remove(glass) }
        target.add(glass)
        target.mount(on: owner)
        metalGlass.register(target, owner: owner)
        LoomMetalGlass.track(self)
        scheduleMetalGlass()
    }

    func recycleMetalGlass(_ glass: LoomMetalGlass, from l: LoomLayer) {
        if let g = glass.group {
            g.remove(glass)
            if g.current.isEmpty, let owner = g.owner {
                g.unmount()
                metalGlass.drop(owner: owner)
            } else {
                scheduleMetalGlass()
            }
        }
        if glass.own.owner != nil {
            glass.own.unmount()
            metalGlass.drop(owner: l)
        }
        l.surface?.metalGlass = nil
    }

    func recycleMetalGlassGroup(_ group: LoomMetalGlassGroup, from l: LoomLayer) {
        group.unmount()
        metalGlass.drop(owner: l)
        l.surface?.metalGlassGroup = nil
    }

    func metalPress(_ l: LoomLayer, local p: CGPoint, tracking: Bool) {
        guard let m = l.surface?.metalGlass else { return }
        let t = LoomMetalGlass.clock?() ?? LoomScreenFrames.shared.hostTime()
        let grid = LoomMetalGlass.clock == nil ? LoomScreenFrames.shared.frameGrid : LoomMetalGlass.frameGrid
        if tracking {
            if var pr = m.press, pr.pressed {
                pr.drag(to: p, time: t)
                m.press = pr
            } else {
                var pr = m.press ?? MetalGlassPress(width: Double(l.bounds.width), height: Double(l.bounds.height))
                pr.frameGrid = grid
                pr.press(at: p, time: t)
                m.press = pr
            }
        } else if var pr = m.press {
            pr.frameGrid = grid
            pr.endPress(at: pr.pointer, time: t)
            m.press = pr
        }
        if m.restTransform == nil { m.restTransform = l.transform }
        tickMetalPress(m, layer: l)
        guard m.pressLink == nil, !LoomMetalGlass.stills else { return }
        m.pressLink = LoomScreenFrames.shared.link(maxFps: 0) { [weak self, weak m, weak l] _ in
            DispatchQueue.main.async {
                guard let self, let m, let l, m.pressLink != nil else { return }
                self.tickMetalPress(m, layer: l)
            }
        }
    }

    func tickMetalPress(_ m: LoomMetalGlass, layer l: LoomLayer) {
        let now = LoomMetalGlass.clock?() ?? LoomScreenFrames.shared.modelTime
        let grid = LoomMetalGlass.clock == nil ? LoomScreenFrames.shared.frameGrid : LoomMetalGlass.frameGrid
        if let grid, grid.live { m.press?.follow(grid) }
        let period = grid?.period ?? 1.0 / 160
        let st = m.press?.state(at: now + period) ?? .rest
        let s = CGFloat(st.scale)
        let off = CGPoint(x: (0.5 - l.anchorPoint.x) * l.bounds.width, y: (0.5 - l.anchorPoint.y) * l.bounds.height)
        let about = CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-off.x, -off.y, 0), CATransform3DMakeScale(s, s, 1)),
                                        CATransform3DMakeTranslation(off.x, off.y, 0))
        let base = m.restTransform ?? l.transform
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        l.transform = st.active ? CATransform3DConcat(about, base) : base
        CATransaction.commit()
        m.pressState = st.active ? st : nil
        m.group?.dirty = true
        if !st.active {
            m.pressLink?.invalidate()
            m.pressLink = nil
            m.press = nil
            m.restTransform = nil
        }
        if LoomMetalGlass.stills {
            drawMetalGlass(still: true)
        } else {
            DispatchQueue.main.async { [weak self] in self?.drawMetalGlass(still: false) }
        }
    }

    func scheduleMetalGlass() {
        guard !metalGlass.scheduled else { return }
        metalGlass.scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.metalGlass.scheduled = false
            self.drawMetalGlass(still: LoomMetalGlass.stills)
        }
        watchMetalGlass()
    }

    func markMetalGlassDirty() {
        guard !metalGlass.isEmpty else { return }
        scheduleMetalGlass()
    }

    private func watchMetalGlass() {
        if metalGlass.observers.isEmpty {
            let center = NotificationCenter.default
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification] {
                metalGlass.observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                    guard let self, let w = note.object as? NSWindow, w === self.hostView?.window else { return }
                    self.refreshMetalGlassKeyState()
                })
            }
        }
        guard metalGlass.stopFrames == nil, !LoomMetalGlass.stills, let view = hostView as? LoomView else { return }
        metalGlass.stopFrames = view.loomFrames(maxFps: 60) { [weak self] _ in
            guard let self else { return }
            if self.metalGlass.isEmpty {
                self.metalGlass.stopFrames?()
                self.metalGlass.stopFrames = nil
                return
            }
            DispatchQueue.main.async { [weak self] in self?.watchTick() }
        }
    }

    private func watchTick() {
        do {
            guard metalGlass.stopFrames != nil else { return }
            let drawn = drawMetalGlass(still: false)
            self.metalGlass.idleFrames = drawn > 0 || self.metalGlass.busy ? 0 : self.metalGlass.idleFrames + 1
            if self.metalGlass.idleFrames > 30 {
                self.metalGlass.idleFrames = 0
                self.metalGlass.stopFrames?()
                self.metalGlass.stopFrames = nil
            }
        }
    }

    var metalGlassKeyWindow: Bool {
        guard let w = hostView?.window else { return true }
        return w.isKeyWindow || w.isMainWindow
    }

    private func refreshMetalGlassKeyState() {
        let key = metalGlassKeyWindow
        for c in metalGlass.controls.values where c.key != key {
            c.key = key
            c.dirty = true
        }
        for g in metalGlass.groups.values {
            for m in g.current where m.look.keyWindow != key {
                m.look.keyWindow = key
                g.dirty = true
            }
        }
        scheduleMetalGlass()
    }

    func metalGlassSkipped() -> Set<ObjectIdentifier> {
        var skipped = Set<ObjectIdentifier>()
        if let view = hostView as? LoomView {
            func visit(_ e: Element) {
                if e.style.preventsCapture, let l = e.renderObject as? CALayer {
                    skipped.insert(ObjectIdentifier(l))
                    return
                }
                for c in e.children { visit(c) }
            }
            visit(view.runtime.root)
        }
        return skipped
    }

    func metalGlassSpace(still: Bool) -> LoomMetalGlassSpace {
        LoomMetalGlassSpace.of(LoomMetalGlass.workingSpace ?? (still ? nil : hostView?.window?.colorSpace?.cgColorSpace))
    }

    func drawMetalControl(_ c: LoomGlassSegmentedControl?) {
        guard #available(macOS 10.14, *), let c, !LoomMetalGlass.stills else { return }
        _ = c.draw(root: root, scale: scale, background: theme.color(nil, default: "background"), space: metalGlassSpace(still: false),
                   skipped: metalGlassSkipped(), still: false)
    }

    @discardableResult
    func drawMetalGlass(still: Bool) -> Int {
        guard #available(macOS 10.14, *), !metalGlass.isEmpty else { return 0 }
        LoomMetalGlassPipelines.shared?.beginPass()
        let start = CACurrentMediaTime()
        let background = theme.color(nil, default: "background")
        let space = metalGlassSpace(still: still)
        let skipped = metalGlassSkipped()
        if !still {
            let key = metalGlassKeyWindow
            for g in metalGlass.groups.values {
                for m in g.current where m.look.keyWindow != key {
                    m.look.keyWindow = key
                    g.dirty = true
                }
            }
            for c in metalGlass.controls.values where c.key != key {
                c.key = key
                c.dirty = true
            }
        }
        var order: [ObjectIdentifier: Int] = [:]
        var index = 0
        func number(_ l: CALayer) {
            order[ObjectIdentifier(l)] = index
            index += 1
            for c in l.sublayers ?? [] { number(c) }
        }
        if metalGlass.groups.count > 1 { number(root) }
        var drawn = 0
        var busy = false
        let groups = metalGlass.groups.sorted { (order[$0.key] ?? Int.max) < (order[$1.key] ?? Int.max) }
        let batch = still || !LoomMetalGlass.sharesCaptures ? nil : LoomMetalGlassBatch(groups.map { $0.value }, root: root, scale: scale, background: background, space: space, skipped: skipped)
        for (id, g) in groups {
            guard g.owner != nil, !g.current.isEmpty else {
                g.unmount()
                metalGlass.groups[id] = nil
                continue
            }
            if g.draw(root: root, scale: scale, background: background, space: space, skipped: skipped, still: still,
                      batch: batch?.contains(g) == true ? batch : nil) { drawn += 1 }
            busy = busy || g.lastActive || g.current.contains { $0.pressLink != nil }
        }
        batch?.commit()
        for (id, c) in metalGlass.controls {
            guard c.host?.superlayer != nil else {
                c.unmount()
                metalGlass.controls[id] = nil
                continue
            }
            if c.draw(root: root, scale: scale, background: background, space: space, skipped: skipped, still: still) { drawn += 1 }
            busy = busy || c.isBusy
        }
        metalGlass.busy = busy
        if drawn > 0 { metalGlass.record(pass: CACurrentMediaTime() - start) } else { metalGlass.record(hash: CACurrentMediaTime() - start) }
        return drawn
    }
}
