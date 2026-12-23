import Foundation
import LoomCore

protocol Blended: Equatable {
    func blended(_ to: Self, _ t: Double) -> Self
}

extension Double: Blended {
    func blended(_ to: Double, _ t: Double) -> Double { self + (to - self) * t }
}

extension CGPoint: Blended {
    func blended(_ to: CGPoint, _ t: Double) -> CGPoint { CGPoint(x: Double(x).blended(Double(to.x), t), y: Double(y).blended(Double(to.y), t)) }
}

extension CGSize: Blended {
    func blended(_ to: CGSize, _ t: Double) -> CGSize {
        CGSize(width: max(0, Double(width).blended(Double(to.width), t)), height: max(0, Double(height).blended(Double(to.height), t)))
    }
}

extension Insets: Blended {
    func blended(_ to: Insets, _ t: Double) -> Insets {
        func side(_ from: CGFloat, _ to: CGFloat) -> CGFloat { max(0, CGFloat(Double(from).blended(Double(to), t))) }
        return Insets(top: side(top, to.top), leading: side(leading, to.leading), bottom: side(bottom, to.bottom), trailing: side(trailing, to.trailing))
    }
}

extension Radii: Blended {
    func blended(_ to: Radii, _ t: Double) -> Radii {
        var out = Radii()
        out.tl = max(0, tl.blended(to.tl, t))
        out.tr = max(0, tr.blended(to.tr, t))
        out.br = max(0, br.blended(to.br, t))
        out.bl = max(0, bl.blended(to.bl, t))
        return out
    }
}

struct Turn: Blended {
    var sx = 1.0, sy = 1.0, angle = 0.0, x = 0.0, y = 0.0
    let anchor: CGPoint, inset: Insets

    init(_ e: Element) {
        let s = e.style
        sx = Double(s.scale * s.scaleX) * (s.flipsForRightToLeft ? -1 : 1)
        sy = Double(s.scale * s.scaleY)
        angle = Double(s.rotation)
        x = Double(s.offsetX)
        y = Double(s.offsetY)
        anchor = s.transformAnchor
        switch e.kind {
        case .divider, .image, .media, .segments, .spinner, .svg: inset = s.padding
        default: inset = Insets()
        }
    }

    func blended(_ to: Turn, _ t: Double) -> Turn {
        var out = to
        out.sx = sx.blended(to.sx, t)
        out.sy = sy.blended(to.sy, t)
        out.angle = angle + (to.angle - angle).remainder(dividingBy: 360) * t
        out.x = x.blended(to.x, t)
        out.y = y.blended(to.y, t)
        return out
    }

    func pose(_ frame: CGRect) -> Affine {
        let place = Affine.translation(Double(frame.minX), Double(frame.minY))
        guard sx != 1 || sy != 1 || angle != 0 || x != 0 || y != 0 else { return place }
        let w = Double(inset.leading + max(0, frame.width - inset.horizontal) * anchor.x)
        let h = Double(inset.top + max(0, frame.height - inset.vertical) * anchor.y)
        return Affine.translation(-w, -h).then(.rotation(angle * .pi / 180)).then(.scale(sx, sy)).then(.translation(w + x, h + y)).then(place)
    }
}

struct Tone: Blended {
    var color: ColorRef?
    var ink: Ink?
    var state = false

    static func == (a: Tone, b: Tone) -> Bool { a.color == b.color }

    func blended(_ to: Tone, _ t: Double) -> Tone {
        let from = ink ?? to.ink?.opaque(0), end = to.ink ?? ink?.opaque(0)
        guard var from, var end else { return to }
        if from.a == 0 { from = end.opaque(0) }
        if end.a == 0 { end = from.opaque(0) }
        return Tone(color: to.color, ink: from.mixed(end, max(0, min(1, t))), state: to.state)
    }
}

struct Track<Value: Blended> {
    private(set) var target: Value
    private var start: (value: Value, time: Double, curve: LoomCurve)?

    init(_ value: Value) { target = value }

    func value(at time: Double) -> Value {
        guard let start else { return target }
        return start.value.blended(target, start.curve.progress(at: time - start.time))
    }

    mutating func aim(_ value: Value, _ curve: LoomCurve?, at time: Double) -> Value {
        if let start, time - start.time >= start.curve.delay + start.curve.duration { self.start = nil }
        if value != target { start = curve.map { (value: self.value(at: time), time: time, curve: $0) } }
        target = value
        return self.value(at: time)
    }

    var running: Bool { start != nil }
}

extension Track where Value == CGPoint {
    mutating func carry(to point: CGPoint) {
        if let start {
            let value = CGPoint(x: start.value.x + point.x - target.x, y: start.value.y + point.y - target.y)
            self.start = (value, start.time, start.curve)
        }
        target = point
    }
}

struct Shown {
    var frame: CGRect
    var padding: Insets
    var opacity: Double
    var turn: Turn
    var radii: Radii
    var fill: Tone
    var border: Double
    var edge: Tone
}

private struct DesktopKeyframes {
    let source: LoomKeyframes
    let clock: LoomKeyframeClock
    let tracks: [String: LoomKeyframeTrack]

    init(_ k: LoomKeyframes, at now: Double) {
        source = k
        var start = (k.since ?? now) + k.delay
        if k.globalPhase && k.since == nil {
            let period = max(0.001, k.duration) * (k.autoreverse ? 2 : 1)
            start -= start.truncatingRemainder(dividingBy: period)
        }
        clock = LoomKeyframeClock(k, start: start)
        var channels: [String: LoomKeyframeTrack] = [:]
        for name in ["x", "y", "rotation", "scale", "scaleX", "scaleY", "opacity", "cornerRadius"] {
            if let values = k.values[name], !values.isEmpty {
                channels[name] = LoomKeyframeTrack(values, in: k, named: name)
            }
        }
        tracks = channels
    }

    func apply(_ e: Element, to look: inout Shown, at now: Double) -> Bool {
        let scrub = e.style.scrub.map { Double($0) }
        guard !tracks.isEmpty, let u = scrub ?? clock.progress(at: now) else { return false }
        func sample(_ name: String) -> Double? {
            guard let value = tracks[name]?.value(at: u), value.isFinite else { return nil }
            return value
        }
        if let value = sample("opacity") { look.opacity = min(1, max(0, value)) }
        if let value = sample("x") { look.turn.x = e.mirroredInParent ? -value : value }
        if let value = sample("y") { look.turn.y = value }
        if let value = sample("rotation") { look.turn.angle = value }
        let scale = sample("scale")
        if let value = sample("scaleX") ?? scale { look.turn.sx = e.style.flipsForRightToLeft ? -value : value }
        if let value = sample("scaleY") ?? scale { look.turn.sy = value }
        if let value = sample("cornerRadius") { look.radii = Radii(max(0, value)) }
        return scrub == nil
    }
}

final class Animations {
    private final class Motion {
        weak var element: Element?
        let link: ElementLink
        let host: ObjectIdentifier?
        var frames: DesktopKeyframes?
        var paint = 0
        var center: Track<CGPoint>, size: Track<CGSize>, padding: Track<Insets>, opacity: Track<Double>, turn: Track<Turn>
        var radii: Track<Radii>, fill: Track<Tone>, border: Track<Double>, edge: Track<Tone>

        init(_ e: Element, _ look: Shown) {
            element = e
            link = e.link
            host = e.layoutParent.map(ObjectIdentifier.init)
            center = Track(CGPoint(x: look.frame.midX, y: look.frame.midY))
            size = Track(look.frame.size)
            padding = Track(look.padding)
            opacity = Track(look.opacity)
            turn = Track(look.turn)
            radii = Track(look.radii)
            fill = Track(look.fill)
            border = Track(look.border)
            edge = Track(look.edge)
        }

        var running: Bool {
            center.running || size.running || padding.running || opacity.running || turn.running || radii.running || fill.running || border.running || edge.running
        }
    }

    private let nodes: Set<Int32>
    private var motions: [ObjectIdentifier: Motion] = [:]
    private var offsets: [ObjectIdentifier: CGPoint] = [:]
    private var lastOffsets: [ObjectIdentifier: CGPoint] = [:]
    private var paint = 0
    private var time = 0.0
    private var still = false
    private var tracking = false
    private var size = CGSize.zero
    var carried = false
    weak var reordered: Element?

    init(_ document: Document) {
        nodes = Set(document.nodes.indices.lazy.filter { document.nodes[$0].props.contains { $0.key == .animation || $0.key == .colorAnimation || $0.key == .keyframes } }.map(Int32.init))
    }

    func covers(_ e: Element) -> Bool { !nodes.isEmpty && nodes.contains(e.node) }

    func begin(at time: Double, size: CGSize, tracking: Bool) {
        guard !nodes.isEmpty else { return }
        if !motions.isEmpty { motions = motions.filter { $0.value.paint == paint } }
        paint += 1
        still = size != self.size
        self.tracking = tracking
        self.time = time
        self.size = size
        swap(&offsets, &lastOffsets)
        offsets.removeAll(keepingCapacity: true)
        carried = false
    }

    func moves(_ e: Element) -> Bool { motions[ObjectIdentifier(e)].map { $0.center.running || $0.size.running } ?? false }

    func scrolled(_ e: Element) -> Bool {
        guard !nodes.isEmpty else { return false }
        let id = ObjectIdentifier(e)
        offsets[id] = e.scrollOffset
        return lastOffsets[id].map { $0 != e.scrollOffset } ?? false
    }

    func shown(_ e: Element, _ look: Shown, reduced: Bool) -> (look: Shown, running: Bool) {
        let id = ObjectIdentifier(e), s = e.style
        func present(_ motion: Motion, _ model: Shown) -> (Shown, Bool) {
            guard !reduced, let k = s.keyframes else {
                motion.frames = nil
                return (model, motion.running)
            }
            if motion.frames?.source != k { motion.frames = DesktopKeyframes(k, at: time) }
            var output = model
            let playing = motion.frames?.apply(e, to: &output, at: time) == true
            return (output, playing || motion.running)
        }
        guard let motion = motions[id], motion.element === e, motion.link === e.link, motion.host == e.layoutParent.map(ObjectIdentifier.init) else {
            let made = Motion(e, look)
            made.paint = paint
            motions[id] = made
            return present(made, look)
        }
        motion.paint = paint
        let lands = still || tracking
        let curve = lands || s.animation <= 0 ? nil : s.animationCurve ?? LoomCurve(kind: .timing("default"), duration: s.animation, delay: 0)
        let recolor = lands ? nil : s.colorCurve ?? curve
        let center = CGPoint(x: look.frame.midX, y: look.frame.midY)
        let slides = reordered != nil && e.layoutParent === reordered
        if slides || carried && (e.layoutParentKind == .list || e.layoutParentKind == .hlist) { motion.center.carry(to: center) }
        let state = look.fill.state || motion.fill.target.state
        let hover = still || s.animation <= 0 ? nil : LoomCurve(kind: .timing("easeOut"), duration: s.animation, delay: 0)
        var out = look
        let size = motion.size.aim(look.frame.size, curve, at: time), middle = motion.center.aim(center, curve, at: time)
        if motion.size.running || motion.center.running {
            out.frame = CGRect(x: middle.x - size.width / 2, y: middle.y - size.height / 2, width: size.width, height: size.height)
        }
        out.padding = motion.padding.aim(look.padding, curve, at: time)
        out.opacity = max(0, min(1, motion.opacity.aim(look.opacity, curve, at: time)))
        out.turn = motion.turn.aim(look.turn, curve, at: time)
        out.radii = motion.radii.aim(look.radii, curve, at: time)
        out.fill = motion.fill.aim(look.fill, state ? hover : recolor, at: time)
        out.border = max(0, motion.border.aim(look.border, curve, at: time))
        out.edge = motion.edge.aim(look.edge, recolor, at: time)
        return present(motion, out)
    }
}
