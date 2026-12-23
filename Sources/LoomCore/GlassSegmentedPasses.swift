import Foundation

struct GlassSegmentedLensShape {
    let frame: CGRect
    let radius: Double
    let unflexed: CGRect
    let transform: [Double]?

    init(_ f: GlassProgramSegmented) {
        let flex = f.state.platter.scale, stretch = f.state.lensScale
        frame = f.flexed(f.state.rect)
        radius = Double(frame.height) / 2
        let stretched = abs(stretch.width - 1) > 1e-5 || abs(stretch.height - 1) > 1e-5
        let size = stretched ? CGSize(width: frame.width / stretch.width, height: frame.height / stretch.height) : frame.size
        unflexed = CGRect(x: frame.minX / flex, y: frame.minY / flex, width: size.width / flex, height: size.height / flex)
        transform = stretched ? [Double(frame.minX / flex), Double(frame.minY / flex), Double(stretch.width), Double(stretch.height)] : nil
    }
}

extension GlassProgramSegmented {
    func labelRect(_ raster: CGRect) -> CGRect {
        flexed(CGRect(x: raster.minX - origin.x, y: raster.minY - origin.y, width: raster.width, height: raster.height))
    }

    func contentLabelRect(_ raster: CGRect) -> CGRect {
        let placed = labelRect(raster)
        let anchor = (origin.x.rounded(.down) + origin.x + layout.controlSize.width) / 2
        return CGRect(x: anchor + state.platter.scale * (raster.minX - anchor), y: placed.minY, width: placed.width, height: placed.height)
    }

    func cloneRect(_ rect: CGRect, of index: Int) -> CGRect {
        let k = state.labelScale, c = flexed(layout.cloneAnchor(index))
        return CGRect(x: c.x + k * (rect.minX - c.x), y: c.y + k * (rect.minY - c.y), width: rect.width * k, height: rect.height * k)
    }
}

public struct GlassSegmentedPasses {
    public struct Displacement {
        public var scene: MetalGlassScene
        public let lens: CGRect
        public let height: Double
        public let amount: Float
        public let flex: Float

        public func parameters(scale: Double) -> [Float] {
            [Float(lens.minX * scale), Float(lens.minY * scale), Float(lens.maxX * scale), Float(lens.maxY * scale), Float(height), amount, flex]
        }
    }

    public enum Pass {
        case displacement(Displacement)
        case vibrant(MetalGlassVibrant, label: Int?)
    }

    public struct Lens {
        public let scene: MetalGlassScene
        public let foregroundAspect: Double
        public let opacity: Double
    }

    public private(set) var platter: [Pass] = []
    public private(set) var clones: [Pass] = []
    public private(set) var lens: Lens?

    public init(_ f: GlassProgramSegmented, root: MetalGlassScene, labels: [CGRect?]) {
        let layout = f.layout, state = f.state, scale = root.scale, flex = state.platter.scale
        let shape = GlassSegmentedLensShape(f)
        let outline = f.flexed(CGRect(origin: .zero, size: layout.controlSize))
        let ink = MetalGlassVibrant.offset(f.labelOffset)
        let placed = layout.labels.indices.filter { $0 < labels.count }.compactMap { i in labels[i].map { (index: i, rect: $0) } }
        func lensScene() -> MetalGlassScene? {
            var scene = MetalGlassControlScenes.lens(frame: shape.unflexed, canvas: root.canvas.map { $0 / flex }, scale: scale * flex)
            if let transform = shape.transform { scene?.shapeTransform = transform }
            return scene
        }

        if state.lifted, state.p > 0, var scene = lensScene() {
            scene.elements[0].gradientOvalization = 0.5
            platter.append(.displacement(Displacement(scene: scene, lens: shape.frame, height: layout.size.displacementHeight,
                                                      amount: Float(9 * state.p * scale * flex), flex: Float(flex))))
        }
        let pill = state.lifted ? MetalGlassVibrant.layerOpacity(1 - state.p) : 1
        if pill > 0 {
            let vibrant = MetalGlassVibrant(matrix: MetalGlassVibrant.offset(f.pillOffset), opacity: pill, shape: (shape.frame, shape.radius),
                                            clip: (outline, Double(outline.height) / 2))
            platter += Array(repeating: .vibrant(vibrant, label: nil), count: max(1, state.pillLayers))
        }
        if !state.lifted, let label = placed.first(where: { $0.index == state.selected }) {
            platter.append(.vibrant(MetalGlassVibrant(matrix: ink, mask: f.contentLabelRect(label.rect)), label: label.index))
        }
        platter += placed.map { label in
            .vibrant(MetalGlassVibrant(matrix: ink, mask: f.contentLabelRect(label.rect), knock: (shape.frame, shape.radius), offscreen8: true), label: label.index)
        }
        platter += MetalGlassVibrant.glows(state.platter, shape: outline, map: { f.flexed($0) }, scale: flex, dark: f.dark).map { .vibrant($0, label: nil) }

        guard state.lifted else { return }
        clones = placed.map { label in
            let box = f.cloneRect(f.flexed(layout.labelTextBox(label.index)), of: label.index)
            let offscreen = state.clonesGrouped || MetalGlassVibrant.cloneNeedsOffscreen(box, lens: shape.frame, radius: shape.radius)
            return .vibrant(MetalGlassVibrant(matrix: ink, mask: f.cloneRect(f.labelRect(label.rect), of: label.index),
                                              clip: (shape.frame, shape.radius), offscreen8: offscreen), label: label.index)
        }
        guard state.p > 0, var scene = lensScene() else { return }
        scene.renderOptions.targetGamma = root.renderOptions.targetGamma
        let source = MetalGlassPress.lensSourceSize(lens: shape.frame, scale: scale)
        lens = Lens(scene: scene, foregroundAspect: Double(source.width / source.height), opacity: MetalGlassVibrant.layerOpacity(state.p))
    }
}
