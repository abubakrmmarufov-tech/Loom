import CLoomHost
import Foundation
import LoomCore

struct VectorStepPoints: RandomAccessCollection {
    let scalars: ArraySlice<Float>
    var startIndex: Int { 0 }
    var endIndex: Int { scalars.count / 2 }

    subscript(index: Int) -> (x: Double, y: Double) {
        let i = scalars.startIndex + index * 2
        return (Double(scalars[i]), Double(scalars[i + 1]))
    }
}

extension VectorContent {
    func affine(_ index: Int32) -> Affine {
        let i = Int(index) * 6
        guard index >= 0, i + 6 <= transforms.count else { return Affine() }
        return Affine(a: Double(transforms[i]), b: Double(transforms[i + 1]), c: Double(transforms[i + 2]), d: Double(transforms[i + 3]), tx: Double(transforms[i + 4]), ty: Double(transforms[i + 5]))
    }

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

    func box(_ n: VectorNode) -> CGRect? {
        var x: (Double, Double)?, y: (Double, Double)?
        steps(n) { _, points in
            for p in points {
                x = x.map { (min($0.0, p.x), max($0.1, p.x)) } ?? (p.x, p.x)
                y = y.map { (min($0.0, p.y), max($0.1, p.y)) } ?? (p.y, p.y)
            }
        }
        guard let x, let y else { return nil }
        return CGRect(x: x.0, y: y.0, width: x.1 - x.0, height: y.1 - y.0)
    }

    func fit(_ size: CGSize) -> Affine {
        let v = viewBox.map { Double($0) }
        guard v.count == 4, v[2] > 0, v[3] > 0 else {
            guard width > 0, height > 0 else { return Affine() }
            return .scale(Double(size.width) / Double(width), Double(size.height) / Double(height))
        }
        let sx = Double(size.width) / v[2], sy = Double(size.height) / v[3]
        guard align > 0 else { return Affine.translation(-v[0], -v[1]).then(.scale(sx, sy)) }
        let k = slice ? max(sx, sy) : min(sx, sy)
        let column = Double((align - 1) % 3) / 2, row = Double((align - 1) / 3) / 2
        return Affine.translation(-v[0], -v[1]).then(.scale(k, k)).then(.translation((Double(size.width) - v[2] * k) * column, (Double(size.height) - v[3] * k) * row))
    }
}

extension Canvas {
    func trace(_ c: VectorContent, _ n: VectorNode) {
        var last = (x: 0.0, y: 0.0)
        c.steps(n) { verb, p in
            switch verb {
            case .move: move(p[0].x, p[0].y)
            case .line: line(p[0].x, p[0].y)
            case .quad:
                cubic(last.x + (p[0].x - last.x) * 2 / 3, last.y + (p[0].y - last.y) * 2 / 3, p[1].x + (p[0].x - p[1].x) * 2 / 3, p[1].y + (p[0].y - p[1].y) * 2 / 3, p[1].x, p[1].y)
            case .cubic: cubic(p[0].x, p[0].y, p[1].x, p[1].y, p[2].x, p[2].y)
            case .close: loom_path_close()
            }
            last = p.last ?? last
        }
    }

    func vector(_ v: LoomVector, _ rect: CGRect, current: Ink, tint: Ink?) {
        guard rect.width > 0, rect.height > 0 else { return }
        let c = v.content
        var inner = self
        inner.t = c.fit(rect.size).then(.translation(Double(rect.minX), Double(rect.minY))).then(t)
        inner.nodes(c, 0, c.nodes.count, current, tint)
    }

    private func nodes(_ c: VectorContent, _ from: Int, _ to: Int, _ current: Ink, _ tint: Ink?) {
        var i = from
        while i < to {
            let n = c.nodes[i]
            var inner = self
            inner.t = c.affine(n.transform).then(t)
            inner.alpha *= Double(n.opacity)
            func draw(_ canvas: Canvas) {
                if n.group { canvas.nodes(c, i + 1, Int(n.end), current, tint) } else { canvas.shape(c, n, current, tint) }
            }
            if n.clip >= 0, inner.cutout(c, c.clips[Int(n.clip)], n, i, current, tint) {
                i = n.group ? Int(n.end) : i + 1
                continue
            }
            if n.clip >= 0, let area = inner.clipBox(c, c.clips[Int(n.clip)]) {
                loom_clip_push(Float(area.minX), Float(area.minY), Float(area.width), Float(area.height))
                draw(inner)
                loom_clip_pop()
            } else {
                draw(inner)
            }
            i = n.group ? Int(n.end) : i + 1
        }
    }

    private func cutout(_ c: VectorContent, _ clip: VectorClip, _ n: VectorNode, _ index: Int, _ current: Ink, _ tint: Ink?) -> Bool {
        guard clip.userSpace, let area = clipBox(c, clip) else { return false }
        let outlines = (Int(clip.start)..<Int(clip.end)).filter { c.clipNodes.indices.contains($0) && !c.clipNodes[$0].group }
        guard outlines.count == 1, let outline = outlines.first.map({ c.clipNodes[$0] }), outline.verbCount > 5 else { return false }
        var path = Affine(), opacity = 1.0, painted: VectorNode?
        var stack: [(end: Int, at: Affine)] = []
        for i in index..<(n.group ? Int(n.end) : index + 1) {
            let node = c.nodes[i]
            while let last = stack.last, last.end <= i { stack.removeLast() }
            let at = i == index ? t : c.affine(node.transform).then(stack.last?.at ?? t)
            if node.group {
                stack.append((Int(node.end), at))
                if i != index { opacity *= Double(node.opacity) }
                continue
            }
            guard painted == nil, node.stroke.isNone, !node.fill.isNone, let box = c.box(node), at.bounds(box).insetBy(dx: -1, dy: -1).contains(area) else { return false }
            painted = node
            path = at
        }
        guard var painted else { return false }
        if case .gradient = painted.fill, tint == nil { return false }
        (painted.verbStart, painted.verbCount, painted.pointStart, painted.evenOdd) = (outline.verbStart, outline.verbCount, outline.pointStart, outline.evenOdd)
        path = c.affine(outline.transform).then(c.affine(clip.transform)).then(t)
        var inner = self
        inner.t = path
        inner.alpha *= opacity
        inner.shape(c, painted, current, tint)
        return true
    }

    private func clipBox(_ c: VectorContent, _ clip: VectorClip) -> CGRect? {
        guard clip.userSpace else { return nil }
        var area: CGRect?
        for i in Int(clip.start)..<Int(clip.end) where c.clipNodes.indices.contains(i) && !c.clipNodes[i].group {
            guard let box = c.box(c.clipNodes[i]) else { continue }
            let placed = c.affine(c.clipNodes[i].transform).then(c.affine(clip.transform)).then(t).bounds(box)
            area = area.map { $0.union(placed) } ?? placed
        }
        return area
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
        let count = max(1, Int((abs(to - from) / (.pi / 4)).rounded(.up)))
        let step = (to - from) / Double(count), k = 4.0 / 3 * tan(step / 4) * radius
        let cx = Double(center.x), cy = Double(center.y)
        loom_path_begin()
        move(cx + cos(from) * radius, cy + sin(from) * radius)
        for i in 0..<count {
            let a = from + Double(i) * step, b = a + step
            cubic(cx + cos(a) * radius - sin(a) * k, cy + sin(a) * radius + cos(a) * k, cx + cos(b) * radius + sin(b) * k, cy + sin(b) * radius - cos(b) * k, cx + cos(b) * radius, cy + sin(b) * radius)
        }
        loom_path_stroke(ink.faded(alpha).packed, Float(width * t.magnitude), round ? 1 : 0, 1)
    }
}
