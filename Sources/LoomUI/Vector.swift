import AppKit
import LoomCore

final class VectorPrepared {
    let paths: [CGPath?]
    let clipPaths: [CGPath?]
    let clipEvenOdd: [Bool]
    let gradients: [CGGradient?]
    let layerable: Bool
    let cost: Int
    let bytes: Int
    let gradientPaint: Bool

    init(_ c: VectorContent) {
        var paths: [CGPath?] = []
        paths.reserveCapacity(c.nodes.count)
        var bytes = 0
        for n in c.nodes {
            paths.append(n.group ? nil : LoomVectorRender.path(c, n))
            bytes += Int(n.verbCount) * 40
        }
        var clipPaths: [CGPath?] = []
        var clipEvenOdd: [Bool] = []
        var layerable = true
        for k in c.clips {
            let shapes = c.clipNodes[Int(k.start)..<Int(k.end)]
            if !k.userSpace { layerable = false }
            if shapes.count == 1, let n = shapes.first {
                var t = c.transform(n.transform)
                clipPaths.append(LoomVectorRender.path(c, n).copy(using: &t))
                clipEvenOdd.append(n.evenOdd)
                continue
            }
            var union: CGPath?
            for n in shapes {
                var t = c.transform(n.transform)
                guard let p = LoomVectorRender.path(c, n).copy(using: &t) else { continue }
                if #available(macOS 13, *) {
                    let normal = p.normalized(using: n.evenOdd ? .evenOdd : .winding)
                    union = union.map { $0.union(normal) } ?? normal
                } else {
                    let m = (union?.mutableCopy()) ?? CGMutablePath()
                    m.addPath(p)
                    union = m
                    layerable = false
                }
            }
            clipPaths.append(union ?? CGMutablePath())
            clipEvenOdd.append(false)
        }
        var gradients: [CGGradient?] = []
        for g in c.gradients {
            gradients.append(LoomVectorRender.gradient(g.offsets, g.colors))
            if g.spread != 0 { layerable = false }
            if g.radial, g.coords[0] != g.coords[3] || g.coords[1] != g.coords[4] || g.coords[5] != 0 { layerable = false }
        }
        var cost = 0
        var gradientPaint = false
        for n in c.nodes {
            if n.group {
                cost += (n.opacity < 1 || n.clip >= 0 ? 1 : 0) + (n.clip >= 0 ? 1 : 0)
                continue
            }
            for p in [n.fill, n.stroke] {
                switch p {
                case .none: break
                case .gradient: cost += 3; gradientPaint = true
                default: cost += 1
                }
            }
            if n.clip >= 0 { cost += 2 }
        }
        self.paths = paths
        self.clipPaths = clipPaths
        self.clipEvenOdd = clipEvenOdd
        self.gradients = gradients
        self.layerable = layerable
        self.cost = cost
        self.bytes = bytes
        self.gradientPaint = gradientPaint
    }
}

struct VectorRasterKey: Hashable {
    let digest: UInt64
    let width: Int
    let height: Int
    let current: UInt32
    let tint: UInt32
}

enum LoomVectorRender {
    static let cache = LoomImageCache<VectorRasterKey>(byteLimit: 32 << 20, countLimit: 512)
    static let srgb = LoomRasterSpace.sRGB
    static let layerBudget = 24

    static func prepared(_ v: LoomVector) -> VectorPrepared {
        if let p = v.renderCache as? VectorPrepared { return p }
        let p = VectorPrepared(v.content)
        v.renderCache = p
        return p
    }

    static func carryPreparation(from previous: [LoomVector], to next: [LoomVector]) {
        guard !next.isEmpty, !previous.isEmpty else { return }
        var preparedByVector: [LoomVector: VectorPrepared] = [:]
        for vector in previous {
            if let prepared = vector.renderCache as? VectorPrepared { preparedByVector[vector] = prepared }
        }
        guard !preparedByVector.isEmpty else { return }
        for vector in next where vector.renderCache == nil {
            if let prepared = preparedByVector[vector] { vector.renderCache = prepared }
        }
    }

    static func path(_ c: VectorContent, _ n: VectorNode) -> CGPath {
        let path = CGMutablePath()
        var k = Int(n.pointStart)
        let pts = c.points
        func pt() -> CGPoint {
            defer { k += 2 }
            return CGPoint(x: CGFloat(pts[k]), y: CGFloat(pts[k + 1]))
        }
        for i in Int(n.verbStart)..<Int(n.verbStart + n.verbCount) {
            switch VectorVerb(rawValue: c.verbs[i]) ?? .close {
            case .move: path.move(to: pt())
            case .line: path.addLine(to: pt())
            case .quad:
                let a = pt()
                path.addQuadCurve(to: pt(), control: a)
            case .cubic:
                let a = pt(), b = pt()
                path.addCurve(to: pt(), control1: a, control2: b)
            case .close: path.closeSubpath()
            }
        }
        return path
    }

    static func color(_ rgba: UInt32, alpha: CGFloat = 1) -> CGColor {
        CGColor.loomSRGB(red: CGFloat(rgba >> 24) / 255, green: CGFloat((rgba >> 16) & 0xff) / 255, blue: CGFloat((rgba >> 8) & 0xff) / 255, alpha: CGFloat(rgba & 0xff) / 255 * alpha)
    }

    static func rgba(_ c: CGColor?) -> UInt32 {
        guard let c = c, let s = c.converted(to: srgb, intent: .defaultIntent, options: nil), let comps = s.components, comps.count >= 4 else { return 0 }
        func b(_ v: CGFloat) -> UInt32 { UInt32(max(0, min(255, (v * 255).rounded()))) }
        return b(comps[0]) << 24 | b(comps[1]) << 16 | b(comps[2]) << 8 | b(comps[3])
    }

    static func gradient(_ offsets: [Float], _ colors: [UInt32]) -> CGGradient? {
        var comps: [CGFloat] = []
        comps.reserveCapacity(colors.count * 4)
        for c in colors {
            comps += [CGFloat(c >> 24) / 255, CGFloat((c >> 16) & 0xff) / 255, CGFloat((c >> 8) & 0xff) / 255, CGFloat(c & 0xff) / 255]
        }
        return CGGradient(colorSpace: srgb, colorComponents: comps, locations: offsets.map { CGFloat($0) }, count: colors.count)
    }

    static func fit(_ c: VectorContent, _ size: CGSize) -> CGAffineTransform {
        let vb = CGRect(x: CGFloat(c.viewBox[0]), y: CGFloat(c.viewBox[1]), width: CGFloat(c.viewBox[2]), height: CGFloat(c.viewBox[3]))
        var sx = size.width / vb.width, sy = size.height / vb.height
        var tx: CGFloat = 0, ty: CGFloat = 0
        if c.align != 0 {
            let k = c.slice ? max(sx, sy) : min(sx, sy)
            sx = k
            sy = k
            tx = (size.width - vb.width * k) * CGFloat((Int(c.align) - 1) % 3) / 2
            ty = (size.height - vb.height * k) * CGFloat((Int(c.align) - 1) / 3) / 2
        }
        return CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: tx - vb.minX * sx, ty: ty - vb.minY * sy)
    }

    static func raster(_ v: LoomVector, size: CGSize, scale: CGFloat, current: CGColor, tint: CGColor?) -> CGImage? {
        let pw = Int((size.width * scale).rounded(.up)), ph = Int((size.height * scale).rounded(.up))
        guard pw > 0, ph > 0, pw <= 8192, ph <= 8192 else { return nil }
        let key = VectorRasterKey(digest: v.digest, width: pw, height: ph, current: rgba(current), tint: tint.map(rgba) ?? 1)
        if let hit = cache.get(key) { return hit }
        let image = render(v, prepared(v), width: pw, height: ph, size: size, current: current, tint: tint)
        cache.set(key, image)
        return image
    }

    static func render(_ v: LoomVector, _ p: VectorPrepared, width pw: Int, height ph: Int, size: CGSize, current: CGColor, tint: CGColor?) -> CGImage? {
        guard let bitmap = LoomBitmap(width: pw, height: ph, space: LoomRasterSpace.sRGB) else { return nil }
        let ctx = bitmap.context
        ctx.scaleBy(x: CGFloat(pw) / size.width, y: CGFloat(ph) / size.height)
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        draw(v, p, in: ctx, rect: CGRect(origin: .zero, size: size), current: current, tint: tint)
        return bitmap.makeImage()
    }

    static func draw(_ v: LoomVector, _ p: VectorPrepared, in ctx: CGContext, rect: CGRect, current: CGColor, tint: CGColor?) {
        let c = v.content
        ctx.saveGState()
        ctx.clip(to: rect)
        if tint != nil { ctx.beginTransparencyLayer(auxiliaryInfo: nil) }
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.minY)
        ctx.concatenate(fit(c, rect.size))
        var drawer = Drawer(c: c, p: p, ctx: ctx, current: current)
        drawer.range(0, c.nodes.count)
        ctx.restoreGState()
        if let tint = tint {
            ctx.setBlendMode(.sourceIn)
            ctx.setFillColor(tint)
            ctx.fill(rect)
            ctx.endTransparencyLayer()
        }
        ctx.restoreGState()
    }

    struct Drawer {
        let c: VectorContent
        let p: VectorPrepared
        let ctx: CGContext
        let current: CGColor

        func bbox(_ i: Int) -> CGRect {
            let n = c.nodes[i]
            if !n.group { return p.paths[i]?.boundingBoxOfPath ?? .null }
            var r = CGRect.null
            var k = i + 1
            while k < Int(n.end) {
                let m = c.nodes[k]
                var box = bbox(k)
                if !box.isNull { box = box.applying(c.transform(m.transform)) }
                r = r.union(box)
                k = Int(m.end)
            }
            return r
        }

        func clip(_ index: Int32, bbox: () -> CGRect) {
            let k = c.clips[Int(index)]
            var m = c.transform(k.transform)
            if !k.userSpace {
                let b = bbox()
                guard !b.isNull, b.width > 0, b.height > 0 else { ctx.clip(to: .zero); return }
                m = m.concatenating(CGAffineTransform(a: b.width, b: 0, c: 0, d: b.height, tx: b.minX, ty: b.minY))
            }
            guard let path = p.clipPaths[Int(index)]?.copy(using: &m), !path.isEmpty else { ctx.clip(to: .zero); return }
            ctx.addPath(path)
            ctx.clip(using: p.clipEvenOdd[Int(index)] ? .evenOdd : .winding)
        }

        mutating func range(_ from: Int, _ to: Int) {
            var i = from
            while i < to {
                let n = c.nodes[i]
                ctx.saveGState()
                ctx.concatenate(c.transform(n.transform))
                if n.clip >= 0 { clip(n.clip) { bbox(i) } }
                if n.group {
                    if n.opacity < 1 { ctx.setAlpha(CGFloat(n.opacity)); ctx.beginTransparencyLayer(auxiliaryInfo: nil) }
                    range(i + 1, Int(n.end))
                    if n.opacity < 1 { ctx.endTransparencyLayer() }
                    ctx.restoreGState()
                    i = Int(n.end)
                    continue
                }
                if let path = p.paths[i] { shape(n, path) }
                ctx.restoreGState()
                i += 1
            }
        }

        func shape(_ n: VectorNode, _ path: CGPath) {
            let layered = n.opacity < 1 && !n.fill.isNone && !n.stroke.isNone
            let alpha = layered ? 1 : CGFloat(n.opacity)
            if layered { ctx.setAlpha(CGFloat(n.opacity)); ctx.beginTransparencyLayer(auxiliaryInfo: nil) }
            let box = path.boundingBoxOfPath
            let rule: CGPathFillRule = n.evenOdd ? .evenOdd : .winding
            switch n.fill {
            case .none: break
            case let .color(col):
                ctx.addPath(path)
                ctx.setFillColor(LoomVectorRender.color(col, alpha: alpha * CGFloat(n.fillOpacity)))
                ctx.fillPath(using: rule)
            case .current:
                ctx.addPath(path)
                ctx.setFillColor(current.copy(alpha: current.alpha * alpha * CGFloat(n.fillOpacity)) ?? current)
                ctx.fillPath(using: rule)
            case let .gradient(g):
                ctx.saveGState()
                ctx.addPath(path)
                ctx.clip(using: rule)
                ctx.setAlpha(alpha * CGFloat(n.fillOpacity))
                gradient(Int(g), box: box)
                ctx.restoreGState()
            }
            if !n.stroke.isNone, n.strokeWidth > 0 {
                ctx.setLineWidth(CGFloat(n.strokeWidth))
                ctx.setLineCap([CGLineCap.butt, .round, .square][Int(n.cap)])
                ctx.setLineJoin([CGLineJoin.miter, .round, .bevel][Int(n.join)])
                ctx.setMiterLimit(CGFloat(n.miter))
                if n.dashCount > 0 {
                    ctx.setLineDash(phase: CGFloat(n.dashOffset), lengths: c.dashes[Int(n.dashStart)..<Int(n.dashStart + n.dashCount)].map { CGFloat($0) })
                }
                switch n.stroke {
                case .none: break
                case let .color(col):
                    ctx.addPath(path)
                    ctx.setStrokeColor(LoomVectorRender.color(col, alpha: alpha * CGFloat(n.strokeOpacity)))
                    ctx.strokePath()
                case .current:
                    ctx.addPath(path)
                    ctx.setStrokeColor(current.copy(alpha: current.alpha * alpha * CGFloat(n.strokeOpacity)) ?? current)
                    ctx.strokePath()
                case let .gradient(g):
                    ctx.saveGState()
                    ctx.addPath(path)
                    ctx.replacePathWithStrokedPath()
                    ctx.clip()
                    ctx.setAlpha(alpha * CGFloat(n.strokeOpacity))
                    gradient(Int(g), box: box)
                    ctx.restoreGState()
                }
            }
            if layered { ctx.endTransparencyLayer() }
        }

        func gradient(_ index: Int, box: CGRect) {
            let g = c.gradients[index]
            guard let cg = p.gradients[index] else { return }
            ctx.saveGState()
            defer { ctx.restoreGState() }
            if !g.userSpace {
                guard box.width > 0, box.height > 0 else { return }
                ctx.concatenate(CGAffineTransform(a: box.width, b: 0, c: 0, d: box.height, tx: box.minX, ty: box.minY))
            }
            ctx.concatenate(c.transform(g.transform))
            let k = g.coords.map { CGFloat($0) }
            let extend: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            if g.spread == 0 {
                if g.radial {
                    ctx.drawRadialGradient(cg, startCenter: CGPoint(x: k[3], y: k[4]), startRadius: k[5], endCenter: CGPoint(x: k[0], y: k[1]), endRadius: k[2], options: extend)
                } else {
                    ctx.drawLinearGradient(cg, start: CGPoint(x: k[0], y: k[1]), end: CGPoint(x: k[2], y: k[3]), options: extend)
                }
                return
            }
            let area = ctx.boundingBoxOfClipPath
            let corners = [CGPoint(x: area.minX, y: area.minY), CGPoint(x: area.maxX, y: area.minY), CGPoint(x: area.minX, y: area.maxY), CGPoint(x: area.maxX, y: area.maxY)]
            var t0: CGFloat, t1: CGFloat
            if g.radial {
                guard k[2] > 0 else { return }
                t0 = 0
                t1 = corners.map { hypot($0.x - k[0], $0.y - k[1]) / k[2] }.max() ?? 1
            } else {
                let dx = k[2] - k[0], dy = k[3] - k[1], len2 = dx * dx + dy * dy
                guard len2 > 0 else { return }
                let ts = corners.map { (($0.x - k[0]) * dx + ($0.y - k[1]) * dy) / len2 }
                t0 = ts.min() ?? 0
                t1 = ts.max() ?? 1
            }
            let k0 = Int(floor(max(-256, t0))), k1 = max(k0 + 1, Int(ceil(min(256, t1))))
            var stops = Array(zip(g.offsets, g.colors))
            if let first = stops.first, first.0 > 0 { stops.insert((0, first.1), at: 0) }
            if let last = stops.last, last.0 < 1 { stops.append((1, last.1)) }
            var offsets: [Float] = [], colors: [UInt32] = []
            for period in k0..<k1 {
                let reflected = g.spread == 1 && period & 1 != 0
                for stop in reflected ? stops.reversed() : stops {
                    let o = reflected ? 1 - stop.0 : stop.0
                    offsets.append(Float(CGFloat(period - k0) + CGFloat(o)) / Float(k1 - k0))
                    colors.append(stop.1)
                }
            }
            guard let repeated = LoomVectorRender.gradient(offsets, colors) else { return }
            if g.radial {
                ctx.drawRadialGradient(repeated, startCenter: CGPoint(x: k[0], y: k[1]), startRadius: 0, endCenter: CGPoint(x: k[0], y: k[1]), endRadius: k[2] * CGFloat(k1), options: extend)
            } else {
                let dx = k[2] - k[0], dy = k[3] - k[1]
                ctx.drawLinearGradient(repeated, start: CGPoint(x: k[0] + dx * CGFloat(k0), y: k[1] + dy * CGFloat(k0)), end: CGPoint(x: k[0] + dx * CGFloat(k1), y: k[1] + dy * CGFloat(k1)), options: extend)
            }
        }
    }
}

final class LoomVectorLayer: CALayer {
    var builtKey: VectorRasterKey?
    var builtStyle = ""
    var builtLayers = false
    var strokeLayers: [CAShapeLayer] = []
    var layerCount = 0

    override func action(forKey event: String) -> CAAction? { NSNull() }

    func clear() {
        sublayers?.forEach { $0.removeFromSuperlayer() }
        strokeLayers = []
        layerCount = 0
        builtLayers = false
    }
}

final class VectorShapeLayer: CAShapeLayer {
    override func action(forKey event: String) -> CAAction? { NSNull() }
}

final class VectorPlainLayer: CALayer {
    override func action(forKey event: String) -> CAAction? { NSNull() }
}

final class VectorGradientLayer: CAGradientLayer {
    override func action(forKey event: String) -> CAAction? { NSNull() }
}

struct VectorLayerBuilder {
    let c: VectorContent
    let p: VectorPrepared
    let bounds: CGRect
    let current: CGColor
    let tint: CGColor?
    let lineCap: String
    let lineJoin: String
    let dash: Value
    var strokes: [CAShapeLayer] = []
    var ink = CGRect.null
    var count = 0
    var failed = false

    static func similarity(_ t: CGAffineTransform) -> CGFloat? {
        let sx = hypot(t.a, t.b), sy = hypot(t.c, t.d)
        guard sx > 0, abs(sx - sy) <= sx * 1e-4, abs(t.a * t.c + t.b * t.d) <= sx * sy * 1e-4 else { return nil }
        return sx
    }

    func plain() -> CALayer {
        let l = VectorPlainLayer()
        l.frame = bounds
        l.allowsGroupOpacity = true
        return l
    }

    func tinted(_ color: CGColor) -> CGColor {
        guard let tint = tint else { return color }
        return tint.copy(alpha: tint.alpha * color.alpha) ?? tint
    }

    func paintColor(_ paint: VectorPaint, alpha: CGFloat) -> CGColor? {
        switch paint {
        case .none, .gradient: return nil
        case let .color(c): return tinted(LoomVectorRender.color(c, alpha: alpha))
        case .current: return current.copy(alpha: current.alpha * alpha).map(tinted)
        }
    }

    func clipMask(_ index: Int32, _ t: CGAffineTransform) -> CALayer? {
        var m = c.transform(c.clips[Int(index)].transform).concatenating(t)
        let mask = VectorShapeLayer()
        mask.frame = bounds
        mask.path = p.clipPaths[Int(index)]?.copy(using: &m)
        mask.fillRule = p.clipEvenOdd[Int(index)] ? .evenOdd : .nonZero
        mask.fillColor = LoomTheme.rgb(0)
        return mask
    }

    mutating func build(into root: CALayer, fit: CGAffineTransform) -> Bool {
        walk(0, c.nodes.count, parent: root, m: fit)
        return !failed
    }

    mutating func walk(_ from: Int, _ to: Int, parent: CALayer, m: CGAffineTransform) {
        var i = from
        while i < to, !failed {
            let n = c.nodes[i]
            let t = c.transform(n.transform).concatenating(m)
            if n.group {
                var target = parent
                if n.opacity < 1 || n.clip >= 0 {
                    let g = plain()
                    g.opacity = n.opacity
                    if n.clip >= 0 { g.mask = clipMask(n.clip, t); count += 1 }
                    parent.addSublayer(g)
                    count += 1
                    target = g
                }
                walk(i + 1, Int(n.end), parent: target, m: t)
                i = Int(n.end)
                continue
            }
            if let path = p.paths[i] { shape(n, path, t, parent) }
            i += 1
        }
    }

    mutating func shape(_ n: VectorNode, _ userPath: CGPath, _ t: CGAffineTransform, _ parent: CALayer) {
        var tt = t
        guard let path = userPath.copy(using: &tt) else { return }
        var target = parent
        var alpha = CGFloat(n.opacity)
        if n.clip >= 0 || (n.opacity < 1 && !n.fill.isNone && !n.stroke.isNone) {
            let g = plain()
            g.opacity = n.opacity
            if n.clip >= 0 { g.mask = clipMask(n.clip, t); count += 1 }
            parent.addSublayer(g)
            count += 1
            target = g
            alpha = 1
        }
        let box = userPath.boundingBoxOfPath
        let outline = path.boundingBoxOfPath
        if !n.fill.isNone {
            ink = ink.union(outline)
            let a = alpha * CGFloat(n.fillOpacity)
            if let col = paintColor(n.fill, alpha: a) {
                let l = VectorShapeLayer()
                l.frame = bounds
                l.path = path
                l.fillColor = col
                l.fillRule = n.evenOdd ? .evenOdd : .nonZero
                target.addSublayer(l)
                count += 1
            } else if case let .gradient(g) = n.fill {
                let mask = VectorShapeLayer()
                mask.frame = bounds
                mask.path = path
                mask.fillRule = n.evenOdd ? .evenOdd : .nonZero
                mask.fillColor = LoomTheme.rgb(0)
                gradient(Int(g), user: box, t: t, extent: outline, mask: mask, alpha: a, into: target)
            }
        }
        if !n.stroke.isNone, n.strokeWidth > 0 {
            guard let s = VectorLayerBuilder.similarity(t) else { failed = true; return }
            let a = alpha * CGFloat(n.strokeOpacity)
            let l = VectorShapeLayer()
            l.frame = bounds
            l.path = path
            l.fillColor = nil
            l.lineWidth = CGFloat(n.strokeWidth) * s
            l.lineCap = lineCap.isEmpty ? [CAShapeLayerLineCap.butt, .round, .square][Int(n.cap)] : LoomSurfaceValues.lineCap(lineCap)
            l.lineJoin = lineJoin.isEmpty ? [CAShapeLayerLineJoin.miter, .round, .bevel][Int(n.join)] : LoomSurfaceValues.lineJoin(lineJoin)
            l.miterLimit = CGFloat(n.miter)
            if let d = LoomSurfaceValues.dashPattern(dash) {
                l.lineDashPattern = d
                l.lineDashPhase = LoomSurfaceValues.number(dash, "phase", default: 0)
            } else if n.dashCount > 0 {
                l.lineDashPattern = c.dashes[Int(n.dashStart)..<Int(n.dashStart + n.dashCount)].map { NSNumber(value: Double(CGFloat($0) * s)) }
                l.lineDashPhase = CGFloat(n.dashOffset) * s
            }
            strokes.append(l)
            let reach = l.lineWidth / 2 * max(l.lineJoin == .miter ? l.miterLimit : 1, CGFloat(2).squareRoot())
            ink = ink.union(outline.insetBy(dx: -reach, dy: -reach))
            if let col = paintColor(n.stroke, alpha: a) {
                l.strokeColor = col
                target.addSublayer(l)
                count += 1
            } else if case let .gradient(g) = n.stroke {
                l.strokeColor = LoomTheme.rgb(0)
                let cap: CGLineCap = l.lineCap == .round ? .round : l.lineCap == .square ? .square : .butt
                let join: CGLineJoin = l.lineJoin == .round ? .round : l.lineJoin == .bevel ? .bevel : .miter
                let extent = path.copy(strokingWithWidth: l.lineWidth, lineCap: cap, lineJoin: join, miterLimit: l.miterLimit).boundingBoxOfPath
                gradient(Int(g), user: box, t: t, extent: extent, mask: l, alpha: a, into: target)
            }
        }
    }

    mutating func gradient(_ index: Int, user box: CGRect, t: CGAffineTransform, extent: CGRect, mask: CAShapeLayer, alpha: CGFloat, into target: CALayer) {
        let g = c.gradients[index]
        var units = CGAffineTransform.identity
        if !g.userSpace {
            guard box.width > 0, box.height > 0 else { return }
            units = CGAffineTransform(a: box.width, b: 0, c: 0, d: box.height, tx: box.minX, ty: box.minY)
        }
        let space = c.transform(g.transform).concatenating(units).concatenating(t)
        let det = space.a * space.d - space.b * space.c
        guard abs(det) > 1e-12, !extent.isNull, extent.width.isFinite else { return }
        let local = extent.insetBy(dx: -1, dy: -1).applying(space.inverted())
        let side = max(local.width, local.height)
        guard side > 0, side.isFinite else { return }
        let region = CGRect(x: local.midX - side / 2, y: local.midY - side / 2, width: side, height: side)
        let k = max(abs(det).squareRoot(), 1e-6)
        let layer = VectorGradientLayer()
        layer.anchorPoint = .zero
        layer.bounds = CGRect(x: 0, y: 0, width: side * k, height: side * k)
        layer.position = .zero
        layer.setAffineTransform(CGAffineTransform(scaleX: 1 / k, y: 1 / k).concatenating(CGAffineTransform(translationX: region.minX, y: region.minY)).concatenating(space))
        let co = g.coords.map { CGFloat($0) }
        func unit(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: (x - region.minX) / side, y: (y - region.minY) / side) }
        layer.colors = g.colors.map { tinted(LoomVectorRender.color($0)) }
        layer.locations = g.offsets.map { NSNumber(value: $0) }
        if g.radial {
            layer.type = .radial
            layer.startPoint = unit(co[0], co[1])
            layer.endPoint = unit(co[0] + co[2], co[1] + co[2])
        } else {
            layer.type = .axial
            layer.startPoint = unit(co[0], co[1])
            layer.endPoint = unit(co[2], co[3])
        }
        let holder = plain()
        holder.opacity = Float(alpha)
        holder.mask = mask
        holder.addSublayer(layer)
        target.addSublayer(holder)
        count += 3
    }
}

extension Renderer {
    func applyVector(_ l: LoomLayer, _ e: Element) {
        let s = e.style
        let existing = l.sublayers?.first(where: { $0 is LoomVectorLayer }) as? LoomVectorLayer
        guard e.kind == .svg, let v = s.vector, l.bounds.width > 0, l.bounds.height > 0 else {
            existing?.removeFromSuperlayer()
            return
        }
        let host = existing ?? LoomVectorLayer()
        if existing == nil { l.addSublayer(host) }
        let sizeChanged = host.bounds.size != l.bounds.size
        if host.frame != l.bounds { host.frame = l.bounds }
        let edges: CAEdgeAntialiasingMask = s.hardEdges ? [] : [.layerLeftEdge, .layerRightEdge, .layerBottomEdge, .layerTopEdge]
        if host.edgeAntialiasingMask != edges { host.edgeAntialiasingMask = edges }
        let prepared = LoomVectorRender.prepared(v)
        let current = theme.color(e.effectiveForeground, default: "text")
        let tint = theme.colorOrNil(s.tint)
        let animated = s.stroke != .null || s.dash != .null || !s.lineCap.isEmpty || !s.lineJoin.isEmpty
        let forced: Bool? = s.rasterize == .null ? nil : s.rasterize.isTruthy
        var layers = prepared.layerable && (forced == false || (forced == nil && (animated || (prepared.cost <= LoomVectorRender.layerBudget && !prepared.gradientPaint))))
        let key = VectorRasterKey(digest: v.digest, width: Int((l.bounds.width * scale).rounded(.up)), height: Int((l.bounds.height * scale).rounded(.up)), current: LoomVectorRender.rgba(current), tint: tint.map(LoomVectorRender.rgba) ?? 1)
        let style = animated ? "\(s.lineCap)|\(s.lineJoin)|\(s.dash)" : ""
        if layers {
            if sizeChanged || host.builtKey != key || !host.builtLayers || host.builtStyle != style {
                host.clear()
                host.contents = nil
                var b = VectorLayerBuilder(c: v.content, p: prepared, bounds: host.bounds, current: current, tint: tint, lineCap: s.lineCap, lineJoin: s.lineJoin, dash: s.dash)
                if b.build(into: host, fit: LoomVectorRender.fit(v.content, host.bounds.size)) {
                    host.builtLayers = true
                    host.masksToBounds = !host.bounds.insetBy(dx: -0.01, dy: -0.01).contains(b.ink)
                    host.strokeLayers = b.strokes
                    host.layerCount = b.count
                    host.builtKey = key
                    host.builtStyle = style
                } else {
                    host.clear()
                    layers = false
                }
            }
            if layers { applyVectorStroke(host, s, l) }
        }
        if !layers {
            if host.builtLayers { host.clear() }
            if host.builtKey != key || host.contents == nil {
                host.contentsScale = scale
                host.contentsGravity = .resize
                host.contents = LoomVectorRender.raster(v, size: host.bounds.size, scale: scale, current: current, tint: tint)
                host.builtKey = key
            }
        }
    }

    private func applyVectorStroke(_ host: LoomVectorLayer, _ s: ElementStyle, _ l: LoomLayer) {
        if s.stroke == .null {
            guard let first = host.strokeLayers.first, first.strokeStart != 0 || first.strokeEnd != 1 else { return }
        }
        let start = max(0, min(1, LoomSurfaceValues.number(s.stroke, "start", default: 0)))
        let end = max(0, min(1, LoomSurfaceValues.number(s.stroke, "end", "value", default: s.stroke.asDouble.map { CGFloat($0) } ?? 1)))
        let curve = l.animating && l.curve != nil && !l.geometryOnly ? l.curve : nil
        for layer in host.strokeLayers {
            if let curve = curve {
                let p = layer.presentation() ?? layer
                if p.strokeStart != start { layer.add(curve.animation(keyPath: "strokeStart", from: p.strokeStart), forKey: "strokeStart") }
                if p.strokeEnd != end { layer.add(curve.animation(keyPath: "strokeEnd", from: p.strokeEnd), forKey: "strokeEnd") }
            }
            layer.strokeStart = start
            layer.strokeEnd = end
        }
    }
}
