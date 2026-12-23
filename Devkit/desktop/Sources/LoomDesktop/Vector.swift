import CLoomHost
import Foundation
import LoomCore
import LoomGeometry

struct VectorStepPoints: RandomAccessCollection {
    let scalars: ArraySlice<Float>
    var startIndex: Int { 0 }
    var endIndex: Int { scalars.count / 2 }

    subscript(index: Int) -> (x: Double, y: Double) {
        let i = scalars.startIndex + index * 2
        return (Double(scalars[i]), Double(scalars[i + 1]))
    }
}

extension Affine {
    init(_ t: CGAffineTransform) {
        self.init(a: Double(t.a), b: Double(t.b), c: Double(t.c), d: Double(t.d), tx: Double(t.tx), ty: Double(t.ty))
    }
}

extension VectorContent {
    func affine(_ index: Int32) -> Affine { Affine(transform(index)) }

    func steps(_ n: VectorNode, _ visit: (VectorVerb, VectorStepPoints) -> Void) {
        var p = Int(n.pointStart)
        for i in Int(n.verbStart)..<Int(n.verbStart + n.verbCount) {
            guard verbs.indices.contains(i), let verb = VectorVerb(rawValue: verbs[i]) else { return }
            let end = p + verb.pointCount * 2
            guard end <= points.count else { return }
            visit(verb, VectorStepPoints(scalars: points[p..<end]))
            p = end
        }
    }

    func clipsAll(_ n: VectorNode) -> Bool {
        n.clip >= 0 && clips[Int(n.clip)].start == clips[Int(n.clip)].end
    }

    func box(_ n: VectorNode) -> CGRect? {
        let bounds = pathBounds(n, at: Affine(), moves: true)
        return bounds.isNull ? nil : bounds
    }
}

extension Canvas {
    func trace(_ c: VectorContent, _ n: VectorNode, stroke: Value = .null) {
        var last = (x: 0.0, y: 0.0), start = last
        c.steps(n, stroke: stroke) { verb, p in
            switch verb {
            case .move:
                move(p[0].x, p[0].y)
                start = p[0]
            case .line: line(p[0].x, p[0].y)
            case .quad:
                cubic(last.x + (p[0].x - last.x) * 2 / 3, last.y + (p[0].y - last.y) * 2 / 3, p[1].x + (p[0].x - p[1].x) * 2 / 3, p[1].y + (p[0].y - p[1].y) * 2 / 3, p[1].x, p[1].y)
            case .cubic: cubic(p[0].x, p[0].y, p[1].x, p[1].y, p[2].x, p[2].y)
            case .close: loom_path_close()
            }
            last = p.last ?? start
        }
    }

    func vector(_ v: LoomVector, _ rect: CGRect, current: Ink, tint: Ink?) {
        guard rect.width > 0, rect.height > 0 else { return }
        let c = v.content
        var inner = self
        inner.t = Affine(c.fit(rect.size)).then(.translation(Double(rect.minX), Double(rect.minY))).then(t)
        inner.nodes(c, 0, c.nodes.count, current, tint)
    }

    private func nodes(_ c: VectorContent, _ from: Int, _ to: Int, _ current: Ink, _ tint: Ink?) {
        var i = from
        while i < to {
            let n = c.nodes[i]
            if c.clipsAll(n) {
                i = n.group ? Int(n.end) : i + 1
                continue
            }
            var inner = self
            inner.t = c.affine(n.transform).then(t)
            inner.alpha *= Double(n.opacity)
            func draw(_ canvas: Canvas) {
                if n.group { canvas.nodes(c, i + 1, Int(n.end), current, tint) } else { canvas.shape(c, n, current, tint) }
            }
            if n.clip < 0 {
                draw(inner)
            } else {
                let clip = c.clips[Int(n.clip)]
                if let (area, placement) = c.placedClip(clip, for: i, at: inner.t),
                   !inner.cutout(c, clip, placement, area, i, current, tint) {
                    loom_clip_push(Float(area.minX), Float(area.minY), Float(area.width), Float(area.height))
                    draw(inner)
                    loom_clip_pop()
                }
            }
            i = n.group ? Int(n.end) : i + 1
        }
    }

    private func cutout(_ c: VectorContent, _ clip: VectorClip, _ placement: Affine, _ area: CGRect, _ index: Int, _ current: Ink, _ tint: Ink?) -> Bool {
        guard clip.end - clip.start == 1 else { return false }
        let outline = c.clipNodes[Int(clip.start)]
        guard outline.verbCount > 5 else { return false }
        let n = c.nodes[index]
        var opacity = 1.0, painted: VectorNode?
        var stack: [(end: Int, at: Affine, opacity: Double)] = []
        var hidden = index
        for i in index..<(n.group ? Int(n.end) : index + 1) {
            let node = c.nodes[i]
            if c.clipsAll(node) { hidden = max(hidden, node.group ? Int(node.end) : i + 1) }
            while let last = stack.last, last.end <= i { stack.removeLast() }
            let at = i == index ? t : c.affine(node.transform).then(stack.last?.at ?? t)
            if i != index, i >= hidden, !c.clipContains(area, for: i, at: at) { return false }
            let fade = i == index ? 1 : (stack.last?.opacity ?? 1) * Double(node.opacity)
            if node.group {
                stack.append((Int(node.end), at, fade))
                continue
            }
            guard painted == nil, i >= hidden, node.stroke.isNone, !node.fill.isNone else { return false }
            if clip.userSpace {
                guard let box = c.box(node), at.bounds(box).insetBy(dx: -1, dy: -1).contains(area) else { return false }
            } else if !c.coversClip(node, at: at, area: area) {
                return false
            }
            painted = node
            opacity = fade
        }
        guard var painted else { return false }
        if case .gradient = painted.fill, tint == nil { return false }
        (painted.verbStart, painted.verbCount, painted.pointStart, painted.evenOdd) = (outline.verbStart, outline.verbCount, outline.pointStart, outline.evenOdd)
        var inner = self
        inner.t = c.affine(outline.transform).then(placement)
        inner.alpha *= opacity
        inner.shape(c, painted, current, tint)
        return true
    }

    private func shape(_ c: VectorContent, _ n: VectorNode, _ current: Ink, _ tint: Ink?) {
        func paint(_ paint: VectorPaint, _ opacity: Float) -> (ink: Ink, gradient: Bool)? {
            let k = Double(opacity) * alpha
            switch paint {
            case .none: return nil
            case let .color(v): return ((tint.map { $0.faded(Double(v & 0xff) / 255) } ?? Ink(rgba: v)).faded(k), false)
            case .current: return ((tint ?? current).faded(k), false)
            case let .gradient(index):
                if let tint { return (tint.faded(k), false) }
                let g = c.gradients[Int(index)]
                guard let first = g.colors.first else { return nil }
                guard !g.radial, g.coords.count >= 4, let box = c.box(n) else {
                    return (Ink(rgba: g.colors[g.colors.count / 2]).faded(k), false)
                }
                let unit = g.userSpace ? Affine() : Affine.scale(Double(box.width), Double(box.height)).then(.translation(Double(box.minX), Double(box.minY)))
                let place = c.affine(g.transform).then(unit).then(t)
                let from = place.apply(Double(g.coords[0]), Double(g.coords[1])), to = place.apply(Double(g.coords[2]), Double(g.coords[3]))
                let area = t.bounds(box)
                let dx = to.x - from.x, dy = to.y - from.y, length = hypot(dx, dy)
                guard length > 0 else { return (Ink(rgba: first).faded(k), false) }
                let ux = dx / length, uy = dy / length
                let span = abs(ux) * Double(area.width) + abs(uy) * Double(area.height)
                let start = Double(area.midX) * ux + Double(area.midY) * uy - span / 2
                let offset = from.x * ux + from.y * uy - start
                loom_gradient(Float(atan2(dy, dx) * 180 / .pi + 90))
                for (at, color) in zip(g.offsets, g.colors) { loom_gradient_stop(Float((offset + Double(at) * length) / max(span, 0.001)), Ink(rgba: color).faded(k).packed) }
                return (Ink(rgba: first).faded(k), true)
            }
        }
        if !n.fill.isNone {
            loom_path_begin()
            trace(c, n)
            if let fill = paint(n.fill, n.fillOpacity) { loom_path_fill(fill.ink.packed, n.evenOdd) }
        }
        if !n.stroke.isNone, n.strokeWidth > 0 {
            loom_path_begin()
            trace(c, n)
            if n.dashCount > 0 {
                for i in Int(n.dashStart)..<Int(n.dashStart + n.dashCount) { loom_path_dash(Float(Double(c.dashes[i]) * t.magnitude)) }
            }
            if let stroke = paint(n.stroke, n.strokeOpacity) { loom_path_stroke(stroke.ink.packed, Float(Double(n.strokeWidth) * t.magnitude), UInt32(n.cap), UInt32(n.join)) }
        }
    }

    func arc(_ center: CGPoint, _ radius: Double, _ from: Double, _ to: Double, width: Double, _ ink: Ink, round: Bool = true) {
        guard abs(to - from) > 0.001, radius > 0 else { return }
        loom_path_begin()
        addArc(center, radius, from, to)
        loom_path_stroke(ink.faded(alpha).packed, Float(width * t.magnitude), round ? 1 : 0, 1)
    }

    func addArc(_ center: CGPoint, _ radius: Double, _ from: Double, _ to: Double) {
        let count = max(1, Int((abs(to - from) / (.pi / 4)).rounded(.up)))
        let step = (to - from) / Double(count), k = 4.0 / 3 * tan(step / 4) * radius
        let cx = Double(center.x), cy = Double(center.y)
        move(cx + cos(from) * radius, cy + sin(from) * radius)
        for i in 0..<count {
            let a = from + Double(i) * step, b = a + step
            cubic(cx + cos(a) * radius - sin(a) * k, cy + sin(a) * radius + cos(a) * k, cx + cos(b) * radius + sin(b) * k, cy + sin(b) * radius - cos(b) * k, cx + cos(b) * radius, cy + sin(b) * radius)
        }
    }
}
