import Foundation
import LoomCore

enum LoomGlassSegmentedText {
    static let font = LoomFont.systemFont(ofSize: CGFloat(MetalGlassSegmentedLayout.fontSize))

    static func advance(_ s: String) -> Double {
        Double(LoomCoreTextBackend.line(s, font: font).metrics.width)
    }

    static func layout(_ labels: [String], size: MetalGlassSegmentSize) -> MetalGlassSegmentedLayout {
        MetalGlassSegmentedLayout(labels: labels, advances: labels.map(advance), size: size)
    }
}

final class LoomGlassLabelRaster {
    private var coverages: [String: GlassProgramMask] = [:]

    func placements(_ f: LoomGlassSegmentedFrame, scale: Double) -> [LoomGlassLabelPlacement?] {
        f.layout.labels.indices.map { i in
            let text = f.layout.labels[i], at = GlassProgramSegmented.labelBaseline(f.layout, index: i)
            return LoomGlassLabelPlacement(text, advance: LoomGlassSegmentedText.advance(text), origin: CGPoint(x: at.x + f.origin.x, y: at.y + f.origin.y),
                                           scale: scale, light: f.dark)
        }
    }

    func coverage(_ text: String, at place: LoomGlassLabelPlacement, scale: Double, light: Bool) -> GlassProgramMask? {
        if var kept = coverages[place.key] {
            kept.rect = place.rect
            return kept
        }
        guard let coverage = draw(text, at: place, scale: scale, light: light)?.loomCoverage else { return nil }
        let mask = GlassProgramMask(coverage: coverage, width: place.width, height: place.height, rect: place.rect)
        if coverages.count > 256 { coverages.removeAll() }
        coverages[place.key] = mask
        return mask
    }

    func draw(_ text: String, at place: LoomGlassLabelPlacement, scale s: Double, light: Bool) -> CGContext? {
        guard let ctx = CGContext(data: nil, width: place.width, height: place.height, bitsPerComponent: 8, bytesPerRow: place.width,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return nil }
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(true)
        ctx.setShouldSmoothFonts(true)
        ctx.setAllowsFontSubpixelPositioning(true)
        ctx.setShouldSubpixelPositionFonts(true)
        ctx.setAllowsFontSubpixelQuantization(true)
        ctx.setShouldSubpixelQuantizeFonts(true)
        ctx.translateBy(x: place.baseline.x, y: place.baseline.y)
        ctx.scaleBy(x: s, y: s)
        LoomCoreTextBackend.line(text, font: LoomGlassSegmentedText.font, ink: CGColor(gray: light ? 1 : 0, alpha: 1)).draw(in: ctx, at: .zero)
        return ctx
    }
}

final class LoomGlassSegmentedRenderer {
    static let shared = LoomGlassSegmentedRenderer()
    let labels = LoomGlassLabelRaster()
    let textures = LoomGlassLabelTextures()

    func plan(_ f: LoomGlassSegmentedFrame, canvas: [Double], scale: Double, gamma: Double) -> (LoomMetalGlassGroup.Plan, MetalGlassScene)? {
        guard let base = LoomGlassSegmentedScenes.platter(f.layout.size, dark: f.dark, key: f.key),
              let made = f.core.plan(platter: base, canvas: canvas, scale: scale, gamma: gamma) else { return nil }
        return (LoomMetalGlassGroup.Plan(made.plan), made.platter)
    }

    func program(_ builder: GlassProgramBuilder, frame f: LoomGlassSegmentedFrame, plan: LoomMetalGlassGroup.Plan) -> Bool {
        let scale = plan.scene.scale
        let masks = zip(f.layout.labels, labels.placements(f, scale: scale)).map { text, place in
            place.flatMap { labels.coverage(text, at: $0, scale: scale, light: f.dark) }
        }
        return builder.segmented(f.core, plan: plan.core, labels: masks)
    }
}

final class LoomGlassSegmentedControl {
    let output = LoomMetalGlassLayer()
    weak var host: LoomLayer?
    let input: LoomGlassSegmentedInput
    var pacing = LoomGlassSegmentedPacing()
    var targets = LoomMetalGlassTargets()
    var redraw: (() -> Void)?
    private var link: LoomFrameLink?
    var lastSeconds = 0.0
    var lastGPUSeconds = 0.0
    var lastCopiedLayers = 0

    init(labels: [String], size: MetalGlassSegmentSize, selected: Int) {
        input = LoomGlassSegmentedInput(labels: labels, size: size, selected: selected, measure: LoomGlassSegmentedText.layout) {
            LoomMetalGlass.clock.map {
                .init(time: $0(), frameGrid: LoomMetalGlass.frameGrid, platterPressLead: LoomMetalGlass.platterPressLead, hidStallRepeat: LoomMetalGlass.hidStallRepeat)
            }
        }
        output.anchorPoint = .zero
        output.contentsGravity = .resize
        output.isGeometryFlipped = false
    }

    deinit { link?.invalidate() }

    var model: MetalGlassSegmentedLens { input.model }
    var layout: MetalGlassSegmentedLayout { input.model.layout }
    var labels: [String] { input.labels }
    var size: MetalGlassSegmentSize { input.size }
    var draws: Int { pacing.draws }
    var isBusy: Bool { link != nil || pacing.inFlight > 0 }
    var inFlightDraws: Int { pacing.inFlight }

    var dark: Bool {
        get { input.dark }
        set { input.dark = newValue }
    }

    var key: Bool {
        get { input.key }
        set { input.key = newValue }
    }

    var dirty: Bool {
        get { pacing.isDirty }
        set { pacing.isDirty = newValue }
    }

    func configure(labels: [String], size: MetalGlassSegmentSize, selected: Int?, dark: Bool, key: Bool) {
        if input.configure(labels: labels, size: size, selected: selected, dark: dark, key: key) { animate() }
        dirty = true
    }

    func mount(on layer: LoomLayer) {
        host = layer
        if output.superlayer !== layer || layer.sublayers?.first !== output { layer.insertSublayer(output, at: 0) }
    }

    func unmount() {
        link?.invalidate()
        link = nil
        output.removeFromSuperlayer()
        output.contents = nil
        targets.clear()
        host = nil
    }

    func modelTime() -> Double { input.modelTime() }

    func press(at p: CGPoint) {
        input.press(at: p)
        animate()
    }

    func drag(to p: CGPoint) {
        input.drag(to: p)
        animate()
    }

    func release(at p: CGPoint) -> Int? {
        guard let index = input.release(at: p) else { return nil }
        animate()
        return index
    }

    func hover(at p: CGPoint?) {
        if input.hover(at: p) { animate() }
    }

    func select(_ index: Int, animated: Bool) {
        input.select(index, animated: animated)
        animate()
    }

    func cancel() {
        input.cancel()
        animate()
    }

    func animate() {
        dirty = true
        redraw?()
        guard link == nil, !LoomMetalGlass.stills else { return }
        link = LoomScreenFrames.shared.link(maxFps: 0) { [weak self] _ in
            guard let self else { return }
            self.redraw?()
            guard self.pacing.isFinished(isAnimating: self.input.isAnimating) else { return }
            self.link?.invalidate()
            self.link = nil
            self.dirty = true
            self.redraw?()
        }
    }

    func localPoint(_ p: CGPoint, hostBounds: CGRect) -> CGPoint {
        input.localPoint(p, hostSize: hostBounds.size)
    }

    func place(_ frame: CGRect, on host: LoomLayer, scale: CGFloat) {
        if output.frame != frame { output.frame = frame }
        if output.contentsScale != scale { output.contentsScale = scale }
        if output.superlayer !== host || host.sublayers?.first !== output { host.insertSublayer(output, at: 0) }
    }
}
