import AppKit
import LoomCore

final class TextPathLetters {
    struct Cluster {
        let layer: CALayer
        let distance: CGFloat
        var copy: Int = 0
    }

    let container: CALayer
    let clusters: [Cluster]
    private let boxSerial: UInt64
    private let color: CGColor
    private let size: CGSize
    private let scale: CGFloat
    private(set) var placed: LoomTextPathSpec?
    private var animatedFrom: CFTimeInterval?
    private(set) var carried: CGFloat = 0
    private let layout: (centered: Bool, copies: Int, tracking: CGFloat)

    func builtFor(_ spec: LoomTextPathSpec) -> Bool {
        layout.centered == spec.centered && layout.copies == spec.copies && layout.tracking == spec.tracking
    }

    static let maxClusters = 2000
    static let animationKey = "loom.alongPath"

    init?(box: TextBox, spec: LoomTextPathSpec, color: CGColor, bounds: CGRect, scale rawScale: CGFloat, inset: Insets, align: Align, space: CGColorSpace) {
        guard let atlas = LoomGlyphAtlas.make(box: box, color: color, bounds: bounds, scale: rawScale, inset: inset, align: align, space: space, limit: TextPathLetters.maxClusters) else { return nil }
        let layerScale = max(1, rawScale)
        let pens = TextPathLetters.pens(box)
        let container = LetterLayer()
        container.frame = bounds
        container.contentsScale = layerScale
        var clusters: [Cluster] = []
        clusters.reserveCapacity(atlas.glyphs.count)
        let lineBox = box.lines.isEmpty ? 0 : box.size.height / CGFloat(box.lines.count)
        let ordered = pens.sorted { ($0.value.lineStart + $0.value.x, $0.key.location) < ($1.value.lineStart + $1.value.x, $1.key.location) }
        var rank: [PenKey: Int] = [:]
        for (k, pen) in ordered.enumerated() { rank[pen.key] = k }
        for copy in 0..<spec.copies {
            for g in atlas.glyphs {
                let key = PenKey(line: g.line, location: g.location)
                guard let pen = pens[key], g.frame.width > 0, g.frame.height > 0 else { continue }
                let o = box.origins[g.line]
                let y = spec.centered ? atlas.at.y + CGFloat(g.line) * lineBox + lineBox / 2 : atlas.at.y + o.y
                let centre = CGPoint(x: atlas.at.x + o.x + pen.x + pen.advance / 2, y: y)
                let l = LetterLayer()
                l.contents = atlas.image
                l.contentsScale = layerScale
                l.contentsRect = g.cell
                l.bounds = CGRect(origin: .zero, size: g.frame.size)
                l.anchorPoint = CGPoint(x: (centre.x - g.frame.minX) / g.frame.width, y: (centre.y - g.frame.minY) / g.frame.height)
                l.position = centre
                container.addSublayer(l)
                let tracked = pen.lineStart + pen.x + pen.advance / 2 + spec.tracking * (CGFloat(rank[key] ?? 0) + 0.5)
                clusters.append(Cluster(layer: l, distance: tracked, copy: copy))
            }
        }
        layout = (spec.centered, spec.copies, spec.tracking)
        self.container = container
        self.clusters = clusters
        boxSerial = box.serial
        self.color = color
        size = bounds.size
        scale = rawScale
    }

    func matches(_ box: TextBox, _ color: CGColor, _ size: CGSize, _ scale: CGFloat) -> Bool {
        boxSerial == box.serial && size == self.size && scale == self.scale && CFEqual(color, self.color)
    }

    struct PenKey: Hashable {
        let line: Int
        let location: Int
    }

    struct Pen {
        let x: CGFloat
        let advance: CGFloat
        let lineStart: CGFloat
    }

    static func pens(_ box: TextBox) -> [PenKey: Pen] {
        var out: [PenKey: Pen] = [:]
        var lineStart: CGFloat = 0
        for (index, line) in box.lines.enumerated() {
            for cluster in line.clusters(in: box.string) {
                out[PenKey(line: index, location: cluster.location)] = Pen(x: cluster.extent.minX, advance: max(0, cluster.extent.maxX - cluster.extent.minX), lineStart: lineStart)
            }
            lineStart += line.metrics.width
        }
        return out
    }

    func travelled(_ spec: LoomTextPathSpec) -> CGFloat? {
        guard placed == spec, spec.speed > 0, let from = animatedFrom else { return nil }
        return carried + CGFloat(container.convertTime(CACurrentMediaTime(), from: nil) - from) * spec.speed
    }

    func place(_ spec: LoomTextPathSpec, bounds: CGRect, animate: Bool, carried: CGFloat = 0) {
        let path = LoomRoundedRectPath(rect: spec.rect ?? CGRect(origin: .zero, size: bounds.size), radius: spec.radius)
        let moving = animate && spec.speed > 0 && path.length > 0
        guard placed != spec else { return }
        placed = spec
        self.carried = moving ? carried.truncatingRemainder(dividingBy: max(1, path.length)) : 0
        animatedFrom = nil
        let spacing = path.length / CGFloat(spec.copies)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for c in clusters {
            let at = path.point(at: c.distance + spec.offset + self.carried + CGFloat(c.copy) * spacing, inset: spec.inset)
            c.layer.position = at.point
            c.layer.transform = CATransform3DMakeRotation(at.angle, 0, 0, 1)
            c.layer.removeAnimation(forKey: TextPathLetters.animationKey)
            c.layer.removeAnimation(forKey: TextPathLetters.animationKey + ".rotation")
        }
        if moving {
            let steps = max(8, min(4096, Int((path.length / 2).rounded(.up))))
            var points: [NSValue] = []
            var angles: [NSNumber] = []
            var times: [NSNumber] = []
            points.reserveCapacity(steps + 1)
            angles.reserveCapacity(steps + 1)
            times.reserveCapacity(steps + 1)
            for (step, at) in path.unwrappedAngles(steps: steps, inset: spec.inset).enumerated() {
                points.append(NSValue(point: at.point))
                angles.append(NSNumber(value: Double(at.angle)))
                times.append(NSNumber(value: Double(step) / Double(steps)))
            }
            let duration = CFTimeInterval(path.length / spec.speed)
            let begin = container.convertTime(CACurrentMediaTime(), from: nil)
            animatedFrom = begin
            for c in clusters {
                var start = (c.distance + spec.offset + self.carried + CGFloat(c.copy) * spacing).truncatingRemainder(dividingBy: path.length)
                if start < 0 { start += path.length }
                let move = CAKeyframeAnimation(keyPath: "position")
                move.values = points
                move.keyTimes = times
                move.calculationMode = .linear
                let turn = CAKeyframeAnimation(keyPath: "transform.rotation.z")
                turn.values = angles
                turn.keyTimes = times
                turn.calculationMode = .linear
                for a in [move, turn] {
                    a.duration = duration
                    a.repeatCount = .infinity
                    a.beginTime = begin
                    a.timeOffset = CFTimeInterval(start / spec.speed)
                    a.isRemovedOnCompletion = false
                }
                c.layer.add(move, forKey: TextPathLetters.animationKey)
                c.layer.add(turn, forKey: TextPathLetters.animationKey + ".rotation")
            }
        }
        CATransaction.commit()
    }

    func remove() {
        container.removeFromSuperlayer()
    }
}

final class TextStream {
    private static let opaque = CGColor(gray: 0, alpha: 1)
    private let cover = CALayer()
    private let solid = CALayer()
    private weak var host: CALayer?
    private var outgoing: CALayer?
    private var start: CGFloat = 0

    var visiblePrefix: CGFloat {
        solid.presentation().map { TextStreamPlan.visiblePrefix(shown: $0.bounds.width, outset: TextLayer.outset) } ?? start
    }

    static func supports(_ box: TextBox) -> Bool {
        box.lines.count <= 1 && box.key.host == nil && box.emojis.isEmpty
            && box.images.isEmpty && box.spoilers.isEmpty && box.quotes.isEmpty
    }

    static func sharedPrefix(_ old: TextBox, _ new: TextBox, aligned: Bool) -> Int {
        guard aligned, ![old, new].contains(where: { $0.lines.first?.containsRightToLeft == true }) else { return 0 }
        return LoomStreamedText.sharedPrefix(old.string as String, new.string as String)
    }

    static func advance(in box: TextBox, to prefix: Int, bounds: CGRect, inset: Insets, align: Align) -> CGFloat {
        guard prefix > 0, let line = box.lines.first, let origin = box.origins.first else { return -TextLayer.outset.width }
        let x = TextLayer.origin(box, bounds: bounds, inset: inset, align: align).x + origin.x
        return TextStreamPlan.advance(line: x, caret: line.caret(at: prefix).primary, width: bounds.width)
    }

    static func outgoing(_ image: CGImage, in frame: CGRect, prefix: CGFloat, scale: CGFloat) -> CALayer {
        let ghost = CALayer()
        ghost.frame = frame
        ghost.contents = image
        ghost.contentsScale = scale
        ghost.contentsGravity = .center
        ghost.opacity = 0
        ghost.name = "loom.stream.outgoing"
        let suffix = CALayer()
        suffix.backgroundColor = opaque
        suffix.frame = TextStreamPlan.suffix(of: frame.size, from: prefix, outset: TextLayer.outset)
        ghost.mask = suffix
        return ghost
    }

    func run(on host: CALayer, in parent: CALayer, outgoing: CALayer?, start: CGFloat, interrupted: Bool, completion: @escaping () -> Void) {
        self.host = host
        self.outgoing = outgoing
        self.start = start
        let plan = TextStreamPlan(size: host.bounds.size, outset: TextLayer.outset, start: start, interrupted: interrupted)
        let curve = CAMediaTimingFunction(controlPoints: 0.3, 0.1, 0.4, 1)
        let edge = CAGradientLayer()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cover.name = "loom.stream.cover"
        cover.frame = plan.cover
        solid.anchorPoint = .zero
        solid.frame = plan.solid
        solid.backgroundColor = Self.opaque
        edge.anchorPoint = .zero
        edge.frame = plan.edge
        edge.colors = [Self.opaque, CGColor(gray: 0, alpha: 0)]
        edge.startPoint = CGPoint(x: 0, y: 0.5)
        edge.endPoint = CGPoint(x: 1, y: 0.5)
        cover.addSublayer(solid)
        cover.addSublayer(edge)
        host.mask = cover
        if let outgoing {
            parent.insertSublayer(outgoing, below: host)
            let leave = CABasicAnimation(keyPath: "opacity")
            leave.fromValue = 1
            leave.toValue = 0
            leave.duration = TextStreamPlan.fadeOut
            leave.timingFunction = CAMediaTimingFunction(name: .easeOut)
            outgoing.add(leave, forKey: "loom.stream.leave")
        }
        let begin = host.convertTime(CACurrentMediaTime() + plan.wait, from: nil)
        let grow = CABasicAnimation(keyPath: "bounds.size.width")
        grow.fromValue = plan.from
        grow.toValue = plan.to
        grow.duration = plan.duration
        grow.beginTime = begin
        grow.fillMode = .backwards
        grow.timingFunction = curve
        let slide = grow.copy() as! CABasicAnimation
        slide.keyPath = "position.x"
        if !interrupted {
            let show = CABasicAnimation(keyPath: "opacity")
            show.fromValue = 0
            show.toValue = 1
            show.duration = TextStreamPlan.fadeIn
            show.beginTime = begin
            show.fillMode = .backwards
            edge.add(show, forKey: "loom.stream.show")
        }
        CATransaction.setCompletionBlock { [weak self] in
            self?.finish()
            completion()
        }
        solid.add(grow, forKey: "loom.stream.grow")
        edge.add(slide, forKey: "loom.stream.slide")
        CATransaction.commit()
    }

    func finish() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if host?.mask === cover { host?.mask = nil }
        outgoing?.removeFromSuperlayer()
        outgoing = nil
        CATransaction.commit()
    }
}
