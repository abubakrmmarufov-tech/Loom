import AppKit
import LoomCore
import LoomDeformables
import LoomSIMD

final class P2Deformable {
    weak var element: Element?
    weak var maskedLayer: CALayer?
    var priorMask: CALayer?
    weak var hiddenLayer: CALayer?
    let clipping = CAShapeLayer()
    let drawing = CAShapeLayer()
    let spec: Value
    let size: CGSize
    let drag: Bool
    var layout: CGPoint
    var body: ParticleBody
    var sensors = ParticleSensorTracker()
    var displayedCenter: SIMD3<Float>
    var dirty = true

    var drawnBounds: CGRect? { drawing.path?.boundingBox }

    init(element: Element, spec: Value, layout: CGPoint, body: ParticleBody, drag: Bool) {
        self.element = element
        self.spec = spec
        size = element.frame.size
        self.layout = layout
        self.body = body
        displayedCenter = body.center
        self.drag = drag
    }

    func remove() {
        if let layer = maskedLayer, layer.mask === clipping { layer.mask = priorMask }
        maskedLayer = nil
        priorMask = nil
        if let element, let layer = hiddenLayer { layer.opacity = Float(element.style.opacity) }
        hiddenLayer = nil
        drawing.removeFromSuperlayer()
    }
}

extension LoomPhysicsPlugin {
    func syncDeformable(_ e: Element, origin: CGPoint, kind: ParticleKind, spec: LoomRecord) -> Bool {
        let key = ObjectIdentifier(e)
        let (layout, start) = center(of: e, origin: origin)
        if let model = deformables.first(where: { $0.element === e }), model.spec == e.style.body, model.size == e.frame.size {
            model.layout = layout
            model.dirty = true
            return true
        }
        if let index = deformables.firstIndex(where: { $0.element === e }) { removeDeformable(index) }
        let limit = view?.trust == .untrusted ? 96 : 384
        let used = deformables.reduce(0) { $0 + $1.body.positions.count }
        guard used + 8 <= limit, e.frame.width > 0, e.frame.height > 0 else { return false }
        let maximum = min(limit - used, ParticleBody.maxParticles)
        let count = Int(clamp(spec["particles"], Float(min(24, maximum)), 4...Float(maximum)))
        let initial = SIMD3(Float(start.x), Float(start.y), 0)
        let dimensions = SIMD3(Float(e.frame.width), Float(e.frame.height), 0)
        let velocity = LoomPhysicsMaterial.vector(spec["velocity"], dimensions: 2, limit: 20_000) ?? .zero
        var seed = config.seed
        for byte in e.style.id.utf8 { seed = (seed ^ UInt64(byte)) &* 1099511628211 }
        var body = ParticleBody(kind: kind, center: initial, size: dimensions, count: count,
                                pressure: clamp(spec["pressure"], 1, 0.1...2), compressibility: clamp(spec["compressibility"], 0.05, 0...20),
                                minimumMeasure: clamp(spec["minArea"], 0.55, 0.1...1), stiffness: clamp(spec["stiffness"], 0.65, 0.05...1),
                                tearRatio: clamp(spec["tear"], 0, 0...20), damping: clamp(spec["linearDamping"], 4, 0...60),
                                pinned: spec["pinned"]?.isTruthy ?? false, velocity: velocity, seed: seed)
        body.gravityScale = clamp(spec["gravityScale"], 1, -10...10)
        body.category = game.bits(spec["layer"]) ?? LoomPhysicsMaterial.bits(spec["category"], default: 1)
        body.mask = spec["collide"]?.isTruthy == false ? 0 : game.bits(spec["collidesWith"]) ?? LoomPhysicsMaterial.bits(spec["mask"], default: .max)
        let model = P2Deformable(element: e, spec: e.style.body, layout: layout, body: body, drag: spec["drag"]?.isTruthy ?? false)
        deformables.append(model)
        if let i = index[key] { remove(at: i) }
        return true
    }

    func removeDeformable(_ index: Int) {
        let model = deformables.remove(at: index)
        model.remove()
        if grabbedDeformable?.model === model { grabbedDeformable = nil }
    }

    var deformablesAwake: Bool { deformables.contains { !$0.body.sleeping } }

    func stepDeformables(_ elapsed: Double) -> (alpha: Float, events: [(String, [Value])]) {
        guard !deformables.isEmpty else { return (1, []) }
        let h = 1.0 / 240
        deformableTime += min(max(elapsed, 0), 0.1)
        guard deformableTime >= h, deformablesAwake else { return (1, []) }
        let steps = min(8, Int(deformableTime / h))
        deformableTime = (deformableTime - Double(steps) * h).truncatingRemainder(dividingBy: h)
        let tracksSensors = handlers.contains("physicsSensorEnter") || handlers.contains("physicsSensorExit")
        var colliders: [ParticleCollider] = []
        var sensors: [ParticleSensor] = []
        for body in bodies where colliders.count + sensors.count < 64 {
            guard case let .record(r) = body.spec else { continue }
            let isSensor = r["type"]?.asString == "sensor" || r["sensor"]?.isTruthy == true
            if isSensor && !tracksSensors { continue }
            let geometry = geometry(body.element, r)
            var half = SIMD3<Float>.zero
            var rounded: Float = 0
            switch geometry {
            case let .circle(_, radius): rounded = radius * config.scale
            default:
                guard let hull = P2GeometryBuilder.hull(geometry) else { continue }
                for vertex in hull.points {
                    half.x = max(half.x, abs(vertex.x * config.scale))
                    half.y = max(half.y, abs(vertex.y * config.scale))
                }
                rounded = hull.radius * config.scale
            }
            let position = world.position(body.id) * config.scale
            let collider = ParticleCollider(center: SIMD3(position.x, position.y, 0), half: half,
                                            rotation: simd_quatf(angle: world.angle(body.id), axis: SIMD3(0, 0, 1)), rounded: rounded,
                                            category: body.category, mask: body.mask, oneWay: !isSensor && r["oneWay"]?.isTruthy == true)
            if isSensor {
                sensors.append(ParticleSensor(key: body.id, name: body.element.style.id, shape: collider))
            } else {
                colliders.append(collider)
            }
        }
        let xmax = Float(containerSize.width), ymax = Float(containerSize.height)
        let gravity = world.gravity * config.scale
        let g = SIMD3(gravity.x, gravity.y, 0)
        var events: [(String, [Value])] = []
        let surfaces: [(P2Deformable, ParticleSurface)] = deformables.count > 1 ? deformables.compactMap {
            guard let surface = ParticleSurface($0.body) else { return nil }
            return ($0, surface)
        } : []
        for model in deformables where !model.body.sleeping {
            let category = model.body.category, mask = model.body.mask, scale = model.body.gravityScale
            let bounds = model.body.bounds
            let neighbors = surfaces.filter { other, surface in
                other !== model && surface.category & mask != 0 && surface.mask & category != 0 &&
                    surface.overlaps(lower: bounds.lower, upper: bounds.upper, radius: model.body.radius + 16)
            }.map { $0.1 }
            let visibleColliders = colliders.filter { $0.category & mask != 0 && $0.mask & category != 0 }
            let id = Value.string(model.element?.style.id ?? "")
            let applyBounds = config.bounds
            for _ in 0..<steps {
                let sleeping = model.body.sleeping
                model.body.step(gravity: g, acceleration: { p, v in
                    self.fieldAcceleration(p, velocity: v, gravity: g * scale, category: category)
                }, project: { p, previous, radius in
                    var result = p
                    for surface in neighbors { result = surface.project(result, radius: radius) }
                    for collider in visibleColliders { result = collider.project(result, previous: previous, radius: radius) }
                    if applyBounds {
                        result.x = min(max(result.x, radius), max(radius, xmax - radius))
                        result.y = min(max(result.y, radius), max(radius, ymax - radius))
                    }
                    return result
                })
                if tracksSensors {
                    model.sensors.track(model.body, sensors: sensors) { sensor, entered in
                        let event = entered ? "physicsSensorEnter" : "physicsSensorExit"
                        if self.handlers.contains(event) && events.count < Self.maxEventsPerFrame {
                            events.append((event, [.string(sensor), id]))
                        }
                    }
                }
                if model.body.torn > 0 && handlers.contains("physicsBreak") && events.count < Self.maxEventsPerFrame {
                    events.append(("physicsBreak", [id, .string("edge"), .double(Double(model.body.torn))]))
                }
                if model.body.sleeping && !sleeping && handlers.contains("physicsSleep") && events.count < Self.maxEventsPerFrame {
                    events.append(("physicsSleep", [id]))
                }
                if model.body.sleeping { break }
            }
            model.dirty = true
        }
        return (Float(deformableTime / h), events)
    }

    func renderDeformables(alpha: Float) {
        guard let host = container?.renderObject as? CALayer else { return }
        for model in deformables where model.dirty {
            guard let element = model.element, let layer = element.renderObject as? CALayer else { continue }
            let state = model.body
            let fraction: Float = state.sleeping ? 1 : alpha
            let positions = state.positions.indices.map { state.sample($0, alpha: fraction) }
            let center = positions.reduce(.zero, +) / Float(positions.count)
            model.displayedCenter = center
            let path = CGMutablePath()
            func point(_ p: SIMD3<Float>) -> CGPoint { CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)) }
            let color = layer.backgroundColor ?? model.drawing.fillColor ?? NSColor.systemTeal.cgColor
            let inset = SIMD3(Float(layer.bounds.midX), Float(layer.bounds.midY), 0)
            switch state.kind {
            case .soft:
                let clip = CGMutablePath()
                path.move(to: point(positions[0]))
                clip.move(to: point(positions[0] - center + inset))
                for p in positions.dropFirst() {
                    path.addLine(to: point(p))
                    clip.addLine(to: point(p - center + inset))
                }
                path.closeSubpath()
                clip.closeSubpath()
                if layer.mask !== model.clipping {
                    model.priorMask = layer.mask
                    layer.mask = model.clipping
                    model.maskedLayer = layer
                }
                model.clipping.path = clip
                layer.transform = view?.composedTransform(element, from: self, deformableTransform(model)) ?? deformableTransform(model)
                model.drawing.fillColor = layer.backgroundColor
            case .rope, .chain, .cloth:
                for edge in state.edges where edge.intact {
                    path.move(to: point(positions[edge.a]))
                    path.addLine(to: point(positions[edge.b]))
                }
                model.drawing.fillColor = nil
                model.drawing.strokeColor = color
                model.drawing.lineCap = .round
                model.drawing.lineWidth = state.kind == .cloth ? 2 : CGFloat(state.radius * 2)
                layer.opacity = 0
                model.hiddenLayer = layer
            case .fluid, .particles:
                let radius = CGFloat(state.radius * (state.kind == .fluid ? 1.45 : 1))
                for particle in positions {
                    let p = point(particle)
                    path.addEllipse(in: CGRect(x: p.x - radius, y: p.y - radius, width: 2 * radius, height: 2 * radius))
                }
                model.drawing.fillColor = color
                layer.opacity = 0
                model.hiddenLayer = layer
            }
            if model.drawing.superlayer !== host { host.insertSublayer(model.drawing, at: 0) }
            model.drawing.opacity = Float(element.style.opacity)
            model.drawing.path = path
            model.dirty = false
        }
    }

    func deformableTransform(_ model: P2Deformable) -> CATransform3D {
        CATransform3DMakeTranslation(CGFloat(model.displayedCenter.x) - model.layout.x, CGFloat(model.displayedCenter.y) - model.layout.y, 0)
    }

    func hitDeformable(_ point: SIMD3<Float>) -> P2Deformable? {
        deformables.reversed().first { model in
            let p = CGPoint(x: CGFloat(point.x), y: CGFloat(point.y))
            if model.body.kind == .soft, model.drawing.path?.contains(p) == true { return true }
            let reach = model.body.radius + 7
            return model.body.positions.contains { simd_distance_squared($0, point) <= reach * reach }
        }
    }
}
