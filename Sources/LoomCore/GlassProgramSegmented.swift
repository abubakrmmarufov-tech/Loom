import Foundation

public struct GlassProgramSegmented {
    public static let platterPad: Double = 12
    public static let lensPad: Double = 4

    public var layout: MetalGlassSegmentedLayout
    public var state: MetalGlassSegmentedLens.State
    public var dark: Bool
    public var key: Bool
    public var origin: CGPoint

    public init(layout: MetalGlassSegmentedLayout, state: MetalGlassSegmentedLens.State, dark: Bool, key: Bool, origin: CGPoint) {
        self.layout = layout
        self.state = state
        self.dark = dark
        self.key = key
        self.origin = origin
    }

    public var pillOffset: Double { dark ? 0.08 : -0.08 }
    public var labelOffset: Double { dark ? (key ? 0.95 : 0.2) : (key ? -1 : -0.3) }

    public static func labelBaseline(_ layout: MetalGlassSegmentedLayout, index: Int) -> CGPoint {
        let box = layout.labelTextBox(index)
        return CGPoint(x: box.minX + 1, y: box.minY + 10.75)
    }

    public func flexed(_ p: CGPoint) -> CGPoint {
        let size = layout.controlSize
        let fs = state.platter.scale
        let cc = CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
        return CGPoint(x: cc.x + fs * (p.x - size.width / 2), y: cc.y + fs * (p.y - size.height / 2))
    }

    public func flexed(_ r: CGRect) -> CGRect {
        let a = flexed(r.origin)
        return CGRect(x: a.x, y: a.y, width: r.width * state.platter.scale, height: r.height * state.platter.scale)
    }

    public func plan(canvas: [Double], scale: Double, gamma: Double) -> (plan: MetalGlassPlan, platter: MetalGlassScene)? {
        guard let base = MetalGlassControlScenes.platter(layout.size, dark: dark, key: key) else { return nil }
        return plan(platter: base, canvas: canvas, scale: scale, gamma: gamma)
    }

    public func plan(platter base: MetalGlassScene, canvas: [Double], scale: Double, gamma: Double) -> (plan: MetalGlassPlan, platter: MetalGlassScene)? {
        var platter = base
        let size = layout.controlSize
        let pr = flexed(CGRect(origin: .zero, size: size))
        platter.canvas = canvas
        platter.scale = scale
        platter.elements[0].frame = [Double(pr.minX), Double(pr.minY), Double(pr.width), Double(pr.height)]
        platter.elements[0].cornerRadius = Double(pr.height) / 2
        platter.renderOptions.targetGamma = gamma
        let edge = MetalGlassRecipe.edgeHighlight(scale: scale)
        platter.inputs.numbers["KeyFillHighlightHeight"] = edge
        platter.inputs.numbers["KeyFillHighlightEffectOffset"] = -edge
        if scale > 2 { platter.inputs.numbers["KeyFillHighlightColorBias"] = (platter.inputs.numbers["KeyFillHighlightColorBias"] ?? 0) * 1.2 }
        var fixed = platter
        let rest = CGRect(origin: origin, size: size)
        fixed.elements[0].frame = [Double(rest.minX), Double(rest.minY), Double(rest.width), Double(rest.height)]
        guard let shared = MetalGlassPlan(scene: fixed, pad: GlassProgramSegmented.platterPad) else { return nil }
        return (shared.sharing(platter), platter)
    }
}

extension GlassProgramBuilder {
    @discardableResult
    public func segmented(_ f: GlassProgramSegmented, plan: MetalGlassPlan, labels: [GlassProgramMask?]) -> Bool {
        let scene = plan.root
        let passes = GlassSegmentedPasses(f, root: scene, labels: labels.map { $0?.rect })
        let canvas = CGSize(width: scene.canvas[0], height: scene.canvas[1])
        func put(_ pass: GlassSegmentedPasses.Pass, on builder: GlassProgramBuilder) -> Bool {
            switch pass {
            case let .displacement(displacement):
                return builder.displacement(plan: plan, displacement)
            case let .vibrant(vibrant, label):
                var mask = label.flatMap { labels[$0] }
                if let rect = vibrant.mask { mask?.rect = rect }
                return self.vibrant(vibrant, mask: mask, canvas: canvas, scale: scene.scale, gamma: scene.renderOptions.targetGamma)
            }
        }
        guard glass(GlassProgramGlass(plan: plan), beforeRim: { builder in passes.platter.allSatisfy { put($0, on: builder) } }),
              passes.clones.allSatisfy({ put($0, on: self) }) else { return false }
        guard let lens = passes.lens else { return true }
        var base = plan
        base.canvas = plan.canvas.map { $0 / f.state.platter.scale }
        return glass(GlassProgramGlass(plan: base.sharing(lens.scene), foregroundAspect: lens.foregroundAspect, opacity: lens.opacity))
    }

    private func displacement(plan: MetalGlassPlan, _ displacement: GlassSegmentedPasses.Displacement) -> Bool {
        let s = plan.root.scale
        guard let area = box(displacement.lens, scale: s) else { return true }
        var platter = plan.root
        platter.originPx = [Double(frame.originPixels[0]), Double(frame.originPixels[1])]
        var ds = displacement.scene
        ds.originPx = platter.originPx
        let clip = texture(area.width, area.height, .rgba8Unorm)
        let platterU = GlassProgramBuilder.padded(MetalGlassPacker.pack(scene: platter, capture: plan.pyramid.geometry), 332)
        let lensU = GlassProgramBuilder.padded(MetalGlassPacker.pack(scene: ds, capture: plan.pyramid.geometry), 332)
        draw(.controls, .clipFrag, controlBindings(.frame, uniforms: platterU, params: controlParameters(target: area)), .texture(clip, mip: 0), area: nil)
        var d = [Float](repeating: 0, count: 23)
        d.replaceSubrange(0..<7, with: displacement.parameters(scale: s))
        d[22] = Float(s)
        draw(.controls, .displaceFrag, controlBindings(.frame, uniforms: lensU, params: controlParameters(d, aux: area), aux: .texture(clip)), .frame, area: area)
        return true
    }

    @discardableResult
    public func lens(rect: CGRect, canvas: [Double], scale: Double, progress: Double, dark: Bool, plan: MetalGlassPlan) -> Bool {
        let size = CGSize(width: canvas[0], height: canvas[1])
        if progress < 1, !vibrant(MetalGlassVibrant(matrix: MetalGlassVibrant.offset(dark ? 0.08 : -0.08), opacity: 1 - progress,
                                                    shape: (rect, Double(rect.height) / 2)), canvas: size, scale: scale, gamma: 2.2) { return false }
        guard progress > 0.001 else { return true }
        let z = MetalGlassPress.lensSourceSize(lens: rect, scale: scale)
        return glass(GlassProgramGlass(plan: plan, foregroundAspect: Double(z.width / z.height), opacity: progress))
    }

    public static func lensPlan(rect: CGRect, canvas: [Double], scale: Double) -> MetalGlassPlan? {
        guard var lens = MetalGlassControlScenes.lens(frame: rect, canvas: canvas, scale: scale) else { return nil }
        lens.renderOptions.targetGamma = 2.2
        return MetalGlassPlan(scene: lens, pad: GlassProgramSegmented.lensPad)
    }
}
