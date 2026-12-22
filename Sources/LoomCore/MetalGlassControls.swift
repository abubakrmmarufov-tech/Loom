import Foundation

public struct MetalGlassSpring: Hashable, Sendable {
    public var response: Double
    public var dampingFraction: Double

    public init(response: Double, dampingFraction: Double) {
        self.response = response
        self.dampingFraction = dampingFraction
    }

    public static let lift = MetalGlassSpring(response: 0.2377, dampingFraction: 1.050)
    public static let drop = MetalGlassSpring(response: 0.2378, dampingFraction: 1.049)
    public static let move = MetalGlassSpring(response: 0.3397, dampingFraction: 1.030)
    public static let flexPress = MetalGlassSpring(response: 0.235, dampingFraction: 0.644)
    public static let platterPress = MetalGlassSpring(response: 0.13, dampingFraction: 0.56)
    public static let platterRelease = MetalGlassSpring(response: 0.2365, dampingFraction: 0.575)
    public static let glowRelease = MetalGlassSpring(response: 0.50, dampingFraction: 0.98)

    public static func flex(width w: Double) -> MetalGlassSpring {
        MetalGlassSpring(response: 0.2436, dampingFraction: w <= 100 ? 0.6458 : min(0.6155, 0.5432 + 0.00295 * (w - 135.5)))
    }

    public func settleTime(d0: Double, v0: Double, eps: Double) -> Double {
        settleTime(eps: eps) { evaluate(d0: d0, v0: v0, tau: $0).d.magnitude }
    }

    public func settleTime(eps: Double, _ remaining: (Double) -> Double) -> Double {
        let dt = 0.0005
        var last = -1
        for i in 0...10000 where remaining(Double(i) * dt) >= eps { last = i }
        return Double(last + 1) * dt
    }

    public var omega0: Double { 2 * .pi / response }
    public var stiffness: Double { omega0 * omega0 }
    public var damping: Double { 2 * dampingFraction * omega0 }

    public func evaluate(d0: Double, v0: Double, tau: Double) -> (d: Double, v: Double) {
        let t = max(0, tau)
        let w0 = omega0, z = dampingFraction
        if z < 1 - 1e-9 {
            let wd = w0 * (1 - z * z).squareRoot()
            let b = (v0 + z * w0 * d0) / wd
            let e = exp(-z * w0 * t), c = cos(wd * t), s = sin(wd * t)
            let d = e * (d0 * c + b * s)
            let v = e * ((-z * w0) * (d0 * c + b * s) + (-d0 * wd * s + b * wd * c))
            return (d, v)
        }
        if abs(z - 1) <= 1e-9 {
            let e = exp(-w0 * t)
            let b = v0 + w0 * d0
            return (e * (d0 + b * t), e * (b - w0 * (d0 + b * t)))
        }
        let s = (z * z - 1).squareRoot()
        let r1 = -w0 * (z - s), r2 = -w0 * (z + s)
        let c2 = (v0 - r1 * d0) / (r2 - r1)
        let c1 = d0 - c2
        let e1 = exp(r1 * t), e2 = exp(r2 * t)
        return (c1 * e1 + c2 * e2, c1 * r1 * e1 + c2 * r2 * e2)
    }
}

public struct MetalGlassSpringValue: Hashable, Sendable {
    public private(set) var target: Double
    public private(set) var spring: MetalGlassSpring
    public internal(set) var startTime: Double
    var startValue: Double
    var startVelocity: Double
    var direct = false
    public internal(set) var quantum: Double = 0
    public internal(set) var endAge: Double = .infinity

    func settled(_ t: Double) -> Bool { endAge.isFinite && elapsed(t) >= endAge }

    func elapsed(_ t: Double) -> Double {
        let tau = t - startTime
        guard quantum > 0 else { return tau }
        return ((tau / quantum).rounded(.down) + 0.5) * quantum
    }

    public init(_ value: Double, spring: MetalGlassSpring = .drop) {
        target = value
        self.spring = spring
        startTime = 0
        startValue = value
        startVelocity = 0
    }

    public func value(at t: Double) -> Double {
        if direct || t <= startTime { return direct ? target : startValue }
        if settled(t) { return target }
        return target + spring.evaluate(d0: startValue - target, v0: startVelocity, tau: elapsed(t)).d
    }

    public func value(at t: Double, steps n: Int?) -> Double {
        guard let n, quantum > 0, !direct, t > startTime else { return value(at: t) }
        let e = (Double(n) + 0.5) * quantum
        if endAge.isFinite && e >= endAge { return target }
        return target + spring.evaluate(d0: startValue - target, v0: startVelocity, tau: e).d
    }

    public func rawValue(at t: Double, steps n: Int?) -> Double {
        guard let n, quantum > 0, !direct, t > startTime else { return rawValue(at: t) }
        return target + spring.evaluate(d0: startValue - target, v0: startVelocity, tau: (Double(n) + 0.5) * quantum).d
    }

    public func ended(at t: Double, steps n: Int?) -> Bool {
        guard let n, quantum > 0, !direct, t > startTime else { return ended(at: t) }
        return endAge.isFinite && (Double(n) + 0.5) * quantum >= endAge
    }

    public func rawValue(at t: Double) -> Double {
        if direct || t <= startTime { return direct ? target : startValue }
        return target + spring.evaluate(d0: startValue - target, v0: startVelocity, tau: elapsed(t)).d
    }

    public func ended(at t: Double) -> Bool { !direct && settled(t) }

    public func velocity(at t: Double) -> Double {
        if direct || t <= startTime { return startVelocity }
        if settled(t) { return 0 }
        return spring.evaluate(d0: startValue - target, v0: startVelocity, tau: elapsed(t)).v
    }

    public mutating func retarget(_ newTarget: Double, spring s: MetalGlassSpring, at t: Double, quantum q: Double = 0) {
        var x = value(at: t), v = velocity(at: t)
        if quantum > 0, !direct, t > startTime, !settled(t) {
            let e = spring.evaluate(d0: startValue - target, v0: startVelocity, tau: t - startTime)
            x = target + e.d
            v = e.v
        }
        target = newTarget
        spring = s
        startTime = t
        startValue = x
        startVelocity = v
        direct = false
        quantum = q
        endAge = .infinity
    }

    public mutating func end(after age: Double) { endAge = age }

    public func displacement(tau: Double) -> Double {
        direct ? 0 : spring.evaluate(d0: startValue - target, v0: startVelocity, tau: tau).d
    }

    public mutating func set(_ x: Double, velocity v: Double = 0, at t: Double) {
        target = x
        startValue = x
        startTime = t
        startVelocity = v
        direct = true
        endAge = .infinity
    }

    public func isSettled(at t: Double, eps: Double = 1e-3) -> Bool {
        if direct { return true }
        return abs(value(at: t) - target) < eps && abs(velocity(at: t)) < eps * 10
    }
}

public struct MetalGlassPress: Sendable {
    public var pressedScale: Double
    public var glowLevel: Double
    public var bigGlowLevel: Double
    public var glowBaseSize: Double = 90
    public var pressSpring: MetalGlassSpring
    public var releaseSpring: MetalGlassSpring
    public var pressLead: Double = 1.0 / 30
    public var frameGrid: MetalGlassSegmentedLens.FrameGrid?
    public static let clockStep = 1.0 / 300
    static let boundarySlack = 1.5e-7
    public var settleEpsilon: (d: Double, v: Double) = (0.0095, 0.08)
    public static let glowRise = MetalGlassSpring(response: 0.088, dampingFraction: 1.13)
    public static let glowRelease = MetalGlassSpring(response: 0.4894, dampingFraction: 1.0214)
    public static let glowReleaseGrowth = 3.0
    public static let glowFollow = MetalGlassSpring(response: 0.16, dampingFraction: 1.0)
    public static let presentationLeakAge = 0.1925
    static let dragGlowSpring = MetalGlassSpring(response: 0.48, dampingFraction: 1.0)

    public private(set) var scale = MetalGlassSpringValue(1)
    public private(set) var pressed = false
    var pressTime = -Double.infinity
    var releaseTime = -Double.infinity
    var shownFrom = -Double.infinity
    var clockOrigin = 0.0
    public var presentationLeaks = true
    var pressLeak = -Double.infinity
    var releaseLeak = -Double.infinity
    public private(set) var pointer = CGPoint.zero
    var pressPoint = CGPoint.zero
    var glowScale = MetalGlassSpringValue(1)
    var glowOp = MetalGlassSpringValue(1)
    var glowRiseValue = MetalGlassSpringValue(0)
    var bigOp = MetalGlassSpringValue(1)
    var glowX = MetalGlassSpringValue(0)
    var glowY = MetalGlassSpringValue(0)
    var dragGlow = false
    public var dragGlowDistance: Double = 26
    public var releaseCutoff: Double?
    public private(set) var droppedOnRelease = false
    public var nextPressUnanimated = false
    var pressedScaleSpring: MetalGlassSpringValue?
    private var provisional: Provisional?

    private struct Provisional: Sendable {
        var base: [MetalGlassPress]
        var events: [(kind: Int, point: CGPoint, time: Double)] = []
    }

    public mutating func follow(_ grid: MetalGlassSegmentedLens.FrameGrid) {
        frameGrid = grid
        guard grid.live, let p = provisional, let base = p.base.first else { return }
        self = base
        frameGrid = grid
        for e in p.events {
            switch e.kind {
            case 0: press(at: e.point, time: e.time)
            case 1: drag(to: e.point, time: e.time)
            default: endPress(at: e.point, time: e.time)
            }
        }
    }

    private mutating func note(_ kind: Int, at p: CGPoint, time t: Double, start: Double, before: MetalGlassPress) {
        if frameGrid?.delivered(start) == true {
            provisional = nil
            return
        }
        var pending = before.provisional ?? Provisional(base: [before])
        pending.events.append((kind, p, t))
        provisional = pending
    }

    public static func releaseCutoff(width w: Double) -> Double? { w > 225 ? 0.41 : nil }

    public init(pressedScale: Double, glowLevel: Double, bigGlowLevel: Double = 0,
                pressSpring: MetalGlassSpring = .flexPress, releaseSpring: MetalGlassSpring = .flexPress) {
        self.pressedScale = pressedScale
        self.glowLevel = glowLevel
        self.bigGlowLevel = bigGlowLevel
        self.pressSpring = pressSpring
        self.releaseSpring = releaseSpring
    }

    public init(width: Double, height: Double) {
        let g = MetalGlassPress.glowLevels(width: width)
        self.init(pressedScale: MetalGlassPress.pressedScale(width: width, height: height), glowLevel: g.little, bigGlowLevel: g.big,
                  pressSpring: .flex(width: width), releaseSpring: .flex(width: width))
        glowBaseSize = MetalGlassPress.glowSide(width: width, height: height)
    }

    public static func glowSide(width w: Double, height h: Double) -> Double { min(1.5 * min(w, h), 160) }

    public static func pressedScale(width w: Double, height h: Double) -> Double {
        if w <= 100 { return 1 + 2.5 / w }
        if h > 100 { return 1 + 2.04 / w }
        return 1 + 2.25 / w
    }

    public static func glowLevels(width w: Double) -> (little: Double, big: Double) {
        let little = min(0.2625, max(0.0375, 0.1132 + 0.00891 * (151.5 - w)))
        let big = min(0.75, max(0, 0.0797 + 0.009375 * (151.5 - w)))
        return (little, big)
    }

    public static let littleGlowMatrix: [Double] = [2.3229, -0.5962, -0.0600, 0, 0, -0.1772, 1.9040, -0.0602, 0, 0,
                                                    -0.1773, -0.5958, 2.4399, 0, 0, 0, 0, 0, 1, 0]
    public static let glowClamp: Double = 0

    public static let littleGlowMatrixDark: [Double] = [5.5748, -1.4308, -0.1440, 0, 0, -0.4252, 4.5696, -0.1444, 0, 0,
                                                        -0.4256, -1.4300, 5.8556, 0, 0, 0, 0, 0, 1, 0]

    public static func littleGlowMatrix(dark: Bool) -> [Double] { dark ? littleGlowMatrixDark : littleGlowMatrix }

    public static func lensSourceSize(lens: CGRect, scale: Double) -> CGSize {
        func up64(_ v: Double) -> Double { max(64, (v / 64).rounded(.up) * 64) }
        return CGSize(width: up64(Double(lens.width) * scale + 17), height: up64(Double(lens.height) * scale + 25))
    }

    public static func littleGlowShadow(side: Double) -> (sigma: Double, amplitude: Double) { (0.9404 * side / 2, 0.7823) }

    public static let bigGlowMatrix: [Double] = [1.1575, -0.1431, -0.0144, 0, 0.05, -0.0425, 1.057, -0.0145, 0, 0.05,
                                                 -0.0426, -0.143, 1.1856, 0, 0.05, 0, 0, 0, 1, 0]

    func leakFrame(after start: Double, from ref: Double) -> Double {
        let p = frameGrid?.period ?? 0.00625
        return ref + max(0, ((start + Self.presentationLeakAge - ref) / p - 1e-6).rounded(.up)) * p
    }

    func frameTarget(after t: Double, frames n: Int) -> Double {
        frameGrid?.target(after: t, frames: n) ?? (t + 0.00568 + Double(n) * 0.00625)
    }

    func endAge(_ s: MetalGlassSpring, d0: Double, v0: Double) -> Double {
        let a = max(abs(pressedScale - 1), 1e-9), q = Self.clockStep
        for k in 0...1200 {
            let e = s.evaluate(d0: d0, v0: v0, tau: Double(k) * q)
            if abs(e.d) / a < settleEpsilon.d && abs(e.v) / a < settleEpsilon.v { return Double(k) * q }
        }
        return .infinity
    }

    public mutating func press(at p: CGPoint, time t: Double) {
        let before = self
        defer { note(0, at: p, time: t, start: shownFrom, before: before) }
        pressed = true
        pressTime = t
        pointer = p
        pressPoint = p
        dragGlow = false
        glowX = MetalGlassSpringValue(p.x)
        glowY = MetalGlassSpringValue(p.y)
        let u1 = frameTarget(after: t, frames: 1)
        let t0 = max(u1 - pressLead, releaseTime.isFinite ? releaseTime : -Double.infinity)
        shownFrom = u1
        clockOrigin = t0
        pressLeak = leakFrame(after: t0, from: u1)
        releaseLeak = -Double.infinity
        let q = Self.clockStep
        scale.retarget(pressedScale, spring: pressSpring, at: t0, quantum: q)
        scale.end(after: endAge(pressSpring, d0: scale.startValue - pressedScale, v0: scale.startVelocity))
        pressedScaleSpring = nil
        glowScale = MetalGlassSpringValue(1)
        glowOp = MetalGlassSpringValue(1)
        bigOp = MetalGlassSpringValue(1)
        glowRiseValue = MetalGlassSpringValue(0)
        glowRiseValue.retarget(1, spring: Self.glowRise, at: t0, quantum: q)
        releaseTime = -Double.infinity
        if nextPressUnanimated {
            nextPressUnanimated = false
            scale = MetalGlassSpringValue(pressedScale)
            glowRiseValue = MetalGlassSpringValue(1)
            pressLeak = -Double.infinity
        }
    }

    public mutating func drag(to p: CGPoint, time t: Double) {
        provisional?.events.append((1, p, t))
        pointer = p
        if pressed {
            let q = Self.clockStep
            let tq = clockOrigin + ((t - clockOrigin) / q - 1e-6).rounded(.up) * q
            glowX.retarget(p.x, spring: Self.glowFollow, at: max(tq, glowX.startTime), quantum: q)
            glowY.retarget(p.y, spring: Self.glowFollow, at: max(tq, glowY.startTime), quantum: q)
        }
        if pressed && !dragGlow && hypot(p.x - pressPoint.x, p.y - pressPoint.y) >= dragGlowDistance {
            dragGlow = true
            glowScale.retarget(2, spring: Self.dragGlowSpring, at: t)
            glowOp.retarget(0.5, spring: Self.dragGlowSpring, at: t)
        }
    }

    public mutating func endPress(at p: CGPoint, time t: Double) {
        guard pressed else { return }
        let before = self
        pressed = false
        pointer = p
        droppedOnRelease = false
        if let c = releaseCutoff, t - pressTime >= c {
            provisional?.events.append((2, p, t))
            droppedOnRelease = true
            nextPressUnanimated = true
            scale = MetalGlassSpringValue(1)
            glowOp = MetalGlassSpringValue(0)
            bigOp = MetalGlassSpringValue(0)
            releaseTime = -Double.infinity
            pressedScaleSpring = nil
            return
        }
        let q = Self.clockStep
        let u0 = frameTarget(after: t, frames: 0)
        defer { note(2, at: p, time: t, start: u0, before: before) }
        let tr = clockOrigin + ((u0 - clockOrigin) / q - 1e-6).rounded(.up) * q
        releaseTime = tr
        releaseLeak = leakFrame(after: tr, from: u0)
        pressedScaleSpring = scale
        scale.retarget(1, spring: releaseSpring, at: tr, quantum: q)
        scale.end(after: endAge(releaseSpring, d0: scale.startValue - 1, v0: scale.startVelocity))
        glowScale.retarget(1 + Self.glowReleaseGrowth, spring: Self.glowRelease, at: tr, quantum: q)
        glowOp.retarget(0, spring: Self.glowRelease, at: tr, quantum: q)
        bigOp.retarget(0, spring: Self.glowRelease, at: tr, quantum: q)
    }

    public struct State: Equatable, Sendable {
        public var scale: Double
        public var glowCenter: CGPoint
        public var glowSize: Double
        public var glowBaseSize: Double = 90
        public var glowOpacity: Double
        public var bigGlowOpacity: Double
        public var active: Bool

        public init(scale: Double, glowCenter: CGPoint, glowSize: Double, glowOpacity: Double, bigGlowOpacity: Double, active: Bool) {
            self.scale = scale
            self.glowCenter = glowCenter
            self.glowSize = glowSize
            self.glowOpacity = glowOpacity
            self.bigGlowOpacity = bigGlowOpacity
            self.active = active
        }

        public static let rest = State(scale: 1, glowCenter: .zero, glowSize: 90, glowOpacity: 0, bigGlowOpacity: 0, active: false)
    }

    public func state(at t: Double) -> State {
        let c = frameGrid?.live == true ? t + Self.boundarySlack : t
        var op = 0.0, sz = glowBaseSize, big = 0.0
        let shown = t >= shownFrom - 1e-4
        if pressed || releaseTime.isFinite {
            let f = max(0, glowOp.value(at: c)) * min(1, max(0, glowRiseValue.value(at: c)))
            op = shown ? glowLevel * f : 0
            sz = glowBaseSize * glowScale.value(at: c)
            let rise = min(1, max(0, glowRiseValue.value(at: c)))
            big = shown ? bigGlowLevel * rise * min(1, max(0, bigOp.value(at: c))) : 0
        }
        var s = (pressed && !shown) ? 1 : scale.value(at: c)
        if !pressed, t < releaseTime, let ps = pressedScaleSpring { s = ps.value(at: c) }
        if presentationLeaks {
            let half = (frameGrid?.period ?? 0.00625) / 2
            if abs(t - pressLeak) < half && (pressed || t < releaseTime) { s = pressedScale }
            if abs(t - releaseLeak) < half && !pressed { s = 1 }
        }
        let active = pressed || abs(s - 1) > 1e-5 || op > 1e-4 || (releaseTime.isFinite && t < releaseTime)
        let gc = (pressed || releaseTime.isFinite) ? CGPoint(x: glowX.value(at: c), y: glowY.value(at: c)) : pointer
        var st = State(scale: s, glowCenter: gc, glowSize: sz, glowOpacity: op, bigGlowOpacity: big, active: active)
        st.glowBaseSize = glowBaseSize
        return st
    }
}

public enum MetalGlassSegmentSize: String, CaseIterable, Sendable {
    case extraLarge = "xl", large, regular

    public init?(name: String) {
        switch name.lowercased() {
        case "xl", "extralarge", "x-large", "unified": self = .extraLarge
        case "l", "large", "expanded": self = .large
        case "r", "regular", "compact", "unifiedcompact": self = .regular
        default: return nil
        }
    }

    public var height: Double { switch self { case .extraLarge: 36; case .large: 28; case .regular: 24 } }
    public var pillInset: Double { switch self { case .extraLarge: 4; case .large: 2; case .regular: 2 } }
    public var labelPadding: Double { switch self { case .extraLarge: 7; case .large: 6; case .regular: 5 } }
    public var pillGap: Double { 5 }
    public var pillHeight: Double { height - 2 * pillInset }
    public var liftOutsetX: Double { switch self { case .extraLarge: 10; case .large: 8; case .regular: 7 } }
    public var liftOutsetY: Double { (pillHeight * 1.5 + 2 - pillHeight) / 2 }
    public var displacementHeight: Double { 0.75 * height }
}

public struct MetalGlassSegmentedLayout: Equatable, Sendable {
    public var size: MetalGlassSegmentSize
    public var labels: [String]
    public var textWidths: [Double]
    public var advances: [Double]
    public var pillFrames: [CGRect]
    public var controlSize: CGSize

    public static let fontSize = 13.0

    public init(labels: [String], advances: [Double], size: MetalGlassSegmentSize) {
        self.size = size
        self.labels = labels
        self.advances = advances
        textWidths = advances.map { ($0 * 2).rounded(.up) / 2 + 2 }
        var x = size.pillInset
        var frames: [CGRect] = []
        for w in textWidths {
            let pw = max(size.pillHeight, w + 2 * size.labelPadding)
            frames.append(CGRect(x: x, y: size.pillInset, width: pw, height: size.pillHeight))
            x += pw + size.pillGap
        }
        pillFrames = frames
        controlSize = CGSize(width: frames.isEmpty ? 2 * size.pillInset : x - size.pillGap + size.pillInset, height: size.height)
    }

    public var count: Int { labels.count }

    public func pressedFrame(_ i: Int, selected: Int) -> CGRect {
        var r = pillFrames[i]
        guard i != selected else { return r }
        var l = r.minX, rr = r.maxX
        if size != .extraLarge {
            if i == 0 { l += 1 } else if selected == 0 { l -= 1 }
            return CGRect(x: l, y: r.minY, width: rr - l, height: r.height)
        }
        if i == 0 { l -= 1 } else if selected == 0 { l += 1 }
        if i == count - 1 { rr += 2 } else if selected == count - 1 { rr -= 2 }
        r.origin.x = l
        r.size.width = rr - l
        return r
    }

    public func lifted(_ r: CGRect) -> CGRect {
        r.insetBy(dx: -size.liftOutsetX, dy: -size.liftOutsetY)
    }

    public func segment(atX x: Double) -> Int {
        var best = 0, bd = Double.infinity
        for (i, f) in pillFrames.enumerated() {
            let d = x < f.minX ? f.minX - x : (x > f.maxX ? x - f.maxX : 0)
            if d < bd {
                bd = d
                best = i
            }
        }
        return best
    }

    public func cloneAnchor(_ i: Int) -> CGPoint {
        CGPoint(x: slotFrame(i).midX, y: size.height / 2)
    }

    public func slotFrame(_ i: Int) -> CGRect {
        let x0 = i == 0 ? 0 : pillFrames[i - 1].maxX + 2
        let x1 = i == count - 1 ? controlSize.width : pillFrames[i].maxX + 2
        return CGRect(x: x0, y: 0, width: x1 - x0, height: size == .regular ? 25 : size.height)
    }

    public func labelTextBox(_ i: Int) -> CGRect {
        let f = pillFrames[i]
        let w = textWidths[i]
        let x = f.minX + ((f.width - w) / 2 * 2).rounded() / 2
        let top = ((size.height - 13) / 2).rounded(.up)
        return CGRect(x: x, y: top, width: w, height: 13)
    }
}

public final class MetalGlassSegmentedLens {
    public struct Latency: Sendable {
        public var press = 0.01819
        public var releaseInFlight = 0.00568
        public var releaseSettled = 0.01818
        public var releaseSettledOther = 0.02443
        public var releaseAfterDrag = 0.024
        public var drag = 0.0011
        public var animatedSelection = 0.0143
        public var animatedSelectionFrames = 1
        public var selectionJump = 0.0095
        public var settleAge = 0.36
        public var pressFrames = 2
        public var releaseInFlightFrames = 0
        public var releaseIdleFrames = 1
        public var releaseRunningFrames = 2
        public var releaseAfterDragFrames = 2
        public var releaseStallFrames = 1
        public var pressSettleEpsilon = 6.1e-4
        public var pressAnimationEndLift = 0.6037
        public var pressAnimationEndMove = 0.7853
        public var pressAnimationEndWideMove = 1.1
        public var wideWidthChange = 40.0
        public init() {}
    }

    public struct FrameGrid: Sendable, Equatable {
        public var origin: Double
        public var period: Double
        public var callbackWindow = 0.001
        public var startOffset = 0.0
        public var known: [Double] = []

        public init(origin: Double, period: Double) {
            self.origin = origin
            self.period = period
        }

        public init?(targets: [Double]) {
            let ts = targets.sorted()
            guard ts.count >= 2 else { return nil }
            var ds = zip(ts.dropFirst(), ts).map { $0 - $1 }.filter { $0 > 1e-4 }.sorted()
            guard !ds.isEmpty else { return nil }
            let med = ds[ds.count / 2]
            ds = ds.filter { abs($0 - med) < 0.25 * med }
            var p = ds.reduce(0, +) / Double(max(ds.count, 1))
            let k = ts.map { (($0 - ts[0]) / p).rounded() }
            let n = Double(ts.count), sk = k.reduce(0, +), st = ts.reduce(0, +)
            let skk = k.reduce(0) { $0 + $1 * $1 }, skt = zip(k, ts).reduce(0) { $0 + $1.0 * $1.1 }
            let den = n * skk - sk * sk
            if den > 0 { p = (n * skt - sk * st) / den }
            origin = (st - p * sk) / n
            period = p
            known = ts
        }

        public var linkTimes: [Double] = []

        func knownIndex(_ x: Double) -> Int? {
            let tol = min(5e-4, period / 4)
            var lo = 0, hi = known.count
            while lo < hi {
                let m = (lo + hi) / 2
                if known[m] < x - tol { lo = m + 1 } else { hi = m }
            }
            return lo < known.count && abs(known[lo] - x) < tol ? lo : nil
        }

        public func linkSteps(from a: Double, to b: Double, rate: Double) -> Int? {
            guard linkTimes.count == known.count, let ia = knownIndex(a), let ib = knownIndex(b) else { return nil }
            return Int(((linkTimes[ib] - linkTimes[ia]) * rate).rounded(.down))
        }

        public private(set) var live = false

        public func frame(after t: Double) -> Double {
            var lo = 0, hi = known.count
            while lo < hi {
                let m = (lo + hi) / 2
                if known[m] <= t + 1e-6 { lo = m + 1 } else { hi = m }
            }
            if lo < known.count, lo > 0 || known[lo] - t < 1.5 * period { return known[lo] }
            if live { return .infinity }
            if let last = known.last, lo == known.count, abs(last - t) < 1e-6 { return t + period }
            return origin + (((t + 1e-6 - origin) / period).rounded(.down) + 1) * period
        }

        public func frame(before t: Double) -> Double {
            var lo = 0, hi = known.count
            while lo < hi {
                let m = (lo + hi) / 2
                if known[m] <= t { lo = m + 1 } else { hi = m }
            }
            if lo > 0, lo < known.count || t - known[lo - 1] < period { return known[lo - 1] }
            return origin + ((t - origin) / period).rounded(.down) * period
        }

        public mutating func noteFrame(target: Double, timestamp: Double, period p: Double? = nil, limit: Int = 512) {
            if linkTimes.count != known.count {
                known = []
                linkTimes = []
            }
            live = true
            if let p, p > 0 {
                origin = target
                period = p
            }
            while let last = known.last, target <= last + 1e-6 {
                known.removeLast()
                linkTimes.removeLast()
            }
            known.append(target)
            linkTimes.append(timestamp)
            if known.count > limit {
                known.removeFirst(known.count - limit)
                linkTimes.removeFirst(linkTimes.count - limit)
            }
        }

        public func target(after t: Double, frames n: Int) -> Double {
            let j = ((t - callbackWindow - origin) / period).rounded(.up) + 1
            var t0 = origin + (j + Double(n)) * period
            if !known.isEmpty {
                var lo = 0, hi = known.count
                while lo < hi {
                    let m = (lo + hi) / 2
                    if known[m] < t0 { lo = m + 1 } else { hi = m }
                }
                let predicted = t0
                for i in [lo - 1, lo] where i >= 0 && i < known.count && abs(known[i] - t0) < period / 2 { t0 = known[i] }
                if live, t0 == predicted, lo < known.count { t0 = known[lo] }
            }
            return t0 + startOffset
        }

        public func deliveredTarget(after t: Double, frames n: Int) -> Double {
            let u0 = origin + (((t - callbackWindow - origin) / period).rounded(.up) + 1) * period
            var lo = 0, hi = known.count
            while lo < hi {
                let m = (lo + hi) / 2
                if known[m] < u0 - period / 4 { lo = m + 1 } else { hi = m }
            }
            guard lo < known.count, known[lo] - u0 < period / 2 else { return target(after: t, frames: n) }
            if lo + n < known.count { return known[lo + n] + startOffset }
            return known[known.count - 1] + Double(lo + n - known.count + 1) * period + startOffset
        }

        public func delivered(_ target: Double) -> Bool {
            guard live, let last = known.last else { return false }
            return target <= last + 1e-6
        }

        public func lastTarget(notAfter t: Double) -> Double? {
            var lo = 0, hi = known.count
            while lo < hi {
                let m = (lo + hi) / 2
                if known[m] <= t { lo = m + 1 } else { hi = m }
            }
            return lo > 0 ? known[lo - 1] : nil
        }
    }

    public var frameGrid: FrameGrid? {
        didSet {
            guard let g = frameGrid, g.live else { return }
            platter.follow(g)
            for i in hoverChanges.indices { hoverChanges[i].t = hoverTime(hoverChanges[i].receipt) }
            guard pending.contains(where: { $0.frame != nil }) else { return }
            for i in pending.indices {
                if let f = pending[i].frame { pending[i].t = startTarget(g, after: f.receipt, frames: f.count, stall: f.stall) + f.offset }
            }
            sortPending()
        }
    }

    struct FrameStart {
        var receipt: Double
        var count: Int
        var offset = 0.0
        var stall = 0
    }

    func sortPending() {
        pending.sort { $0.t != $1.t ? $0.t < $1.t : $0.seq < $1.seq }
    }

    func dragStart(_ t: Double) -> Double {
        guard let g = frameGrid, g.live else { return t }
        return g.lastTarget(notAfter: t) ?? t
    }

    public var countsDeliveredFrames = true

    func startTarget(_ g: FrameGrid, after t: Double, frames n: Int, stall: Int = 0) -> Double {
        let shown = g.target(after: t, frames: n + stall)
        return countsDeliveredFrames ? max(shown, g.deliveredTarget(after: t, frames: n)) : shown
    }

    func transactionTime(_ t: Double, frames n: Int, stall: Int = 0, fallback: Double) -> Double {
        frameGrid.map { startTarget($0, after: t, frames: n, stall: stall) } ?? (t + fallback)
    }

    public struct State: Sendable {
        public var rect: CGRect
        public var p: Double
        public var lifted: Bool
        public var labelScale: Double { 1 + 0.1 * p }
        public var selected: Int
        public var platter: MetalGlassPress.State
        public var animating: Bool
        public var pillLayers = 1
        public var clonesGrouped = false
        public var lensScale = CGSize(width: 1, height: 1)

        public init(rect: CGRect, p: Double, lifted: Bool, selected: Int, platter: MetalGlassPress.State, animating: Bool) {
            self.rect = rect
            self.p = p
            self.lifted = lifted
            self.selected = selected
            self.platter = platter
            self.animating = animating
        }
    }

    public private(set) var layout: MetalGlassSegmentedLayout
    public private(set) var selected: Int
    public var latency = Latency()
    public var clockQuantum = 1.0 / 300
    public var onSelectionChange: ((Int) -> Void)?

    var x: MetalGlassSpringValue, w: MetalGlassSpringValue, h: MetalGlassSpringValue, p: MetalGlassSpringValue
    var cy: Double
    var platter: MetalGlassPress
    var pending: [(t: Double, seq: Int, frame: FrameStart?, apply: (MetalGlassSegmentedLens, Double) -> Void)] = []
    var seq = 0
    public private(set) var pressing = false
    public private(set) var releasedSelection: Int?
    var pressSeg = 0
    var pressX = 0.0
    var pressTxTime = -Double.infinity
    var pressSpring = MetalGlassSpring.lift
    var dragging = false
    var dragOffset = 0.0
    var morphed = false
    var trackWidth = 0.0
    var lastDrag: (t: Double, c: Double)?
    var pillDoubled: Bool { pressDoubled || pillStuck || (hoverSeg != nil && hoverSeg == selected) }
    var pressDoubled = false
    var pillStuck = false
    var hoverSeg: Int?
    var hoverTarget: Int?
    var hoverChanges: [(t: Double, receipt: Double, seg: Int?)] = []
    public var hoverFrames = 1
    public var pillStaysAfterFlexDrop = true
    var clonesGrouped = false
    var stretch = MetalGlassLensStretch()
    public var stretchEnabled = true
    public var stretchLaw: MetalGlassLensStretchLaw {
        get { stretch.law }
        set { stretch.law = newValue }
    }
    public var hidStallRepeat = true
    var stallTargets: [Double] = []
    public var settleEpsilon = 0.265
    public var sizeSettleEpsilon: Double?
    public var liftSettleEpsilon = 0.28

    var pressSlot = CGRect(x: 0, y: 0, width: 1, height: 1)

    func stepStretch(to t: Double) {
        stretch.step(to: t, grid: frameGrid) { s in self.x.direct ? self.x.value(at: s) : nil }
    }

    func startStretch(at t: Double) {
        guard stretchEnabled, !stretch.active else { return }
        stretch.start(at: t, position: x.value(at: t), slot: pressSlot, grid: frameGrid)
    }

    public init(layout: MetalGlassSegmentedLayout, selected: Int = 0) {
        self.layout = layout
        let s = max(0, min(selected, layout.count - 1))
        self.selected = s
        let r = layout.pillFrames.isEmpty ? .zero : layout.pillFrames[s]
        x = MetalGlassSpringValue(r.minX)
        w = MetalGlassSpringValue(r.width)
        h = MetalGlassSpringValue(r.height)
        p = MetalGlassSpringValue(0)
        cy = r.midY
        platter = MetalGlassSegmentedLens.makePlatter(layout)
    }

    static func makePlatter(_ l: MetalGlassSegmentedLayout) -> MetalGlassPress {
        let w = l.controlSize.width
        let gw = MetalGlassPress.glowLevels(width: w)
        var platter = MetalGlassPress(pressedScale: MetalGlassPress.pressedScale(width: w, height: l.size.height),
                                      glowLevel: gw.little, bigGlowLevel: gw.big, pressSpring: .flex(width: w), releaseSpring: .flex(width: w))
        platter.glowBaseSize = min(90, 1.5 * l.size.height)
        platter.releaseCutoff = MetalGlassPress.releaseCutoff(width: w)
        return platter
    }

    public var platterPressLead: Double {
        get { platter.pressLead }
        set { platter.pressLead = newValue }
    }

    public var platterPresentationLead: Double { frameGrid?.period ?? 1.0 / 160 }

    func schedule(_ t: Double, frame: FrameStart? = nil, _ f: @escaping (MetalGlassSegmentedLens, Double) -> Void) {
        seq += 1
        pending.append((t, seq, frame, f))
        sortPending()
    }

    @discardableResult
    public func pointerMoved(x px: Double, time t: Double) -> Bool {
        advance(to: t)
        return setHover(layout.count > 0 && px >= 0 && px <= layout.controlSize.width ? layout.segment(atX: px) : nil, time: t)
    }

    @discardableResult
    public func pointerExited(time t: Double) -> Bool {
        advance(to: t)
        return setHover(nil, time: t)
    }

    func setHover(_ seg: Int?, time t: Double) -> Bool {
        guard seg != hoverTarget else { return false }
        hoverTarget = seg
        hoverChanges.append((hoverTime(t), t, seg))
        return true
    }

    func hoverTime(_ t: Double) -> Double {
        max(t, frameGrid.map { $0.target(after: t, frames: hoverFrames) - $0.period - 1e-4 } ?? (t + Double(hoverFrames) / 160))
    }

    func advance(to t: Double) {
        while let first = hoverChanges.first, first.t <= t {
            hoverChanges.removeFirst()
            hoverSeg = first.seg
        }
        while let first = pending.first, first.t <= t {
            pending.removeFirst()
            stepStretch(to: first.t)
            first.apply(self, first.t)
        }
    }

    func retargetRect(_ r: CGRect, spring s: MetalGlassSpring, at t: Double) {
        x.retarget(r.minX, spring: s, at: t, quantum: clockQuantum)
        w.retarget(r.width, spring: s, at: t, quantum: clockQuantum)
        h.retarget(r.height, spring: s, at: t, quantum: clockQuantum)
        guard settleEpsilon > 0 else { return }
        let xs = x, ws = w, hs = h
        let ex = s != .move ? liftSettleEpsilon : settleEpsilon
        x.end(after: s.settleTime(eps: ex) { abs(xs.displacement(tau: $0)) })
        let size = s.settleTime(eps: sizeSettleEpsilon ?? 2 * ex) { max(abs(ws.displacement(tau: $0)), abs(hs.displacement(tau: $0))) }
        w.end(after: size)
        h.end(after: size)
    }

    public func mouseDown(x px: Double, y py: Double = 0, time t: Double) {
        advance(to: t)
        guard layout.count > 0 else { return }
        let seg = layout.segment(atX: px)
        pressing = true
        pressSeg = seg
        pressX = px
        dragging = false
        morphed = false
        lastDrag = nil
        clonesGrouped = false
        stretch.stop()
        platter.frameGrid = frameGrid
        platter.press(at: CGPoint(x: px, y: py), time: t)
        let sel = selected
        let target = layout.lifted(layout.pressedFrame(seg, selected: sel))
        let spring: MetalGlassSpring = seg == sel ? .lift : .move
        trackWidth = target.width
        pressSlot = layout.slotFrame(seg).offsetBy(dx: -target.minX, dy: 0)
        if seg == sel {
            let tr = frameGrid.map { $0.target(after: t, frames: 0) - $0.period } ?? (t - 0.0006)
            let offset = -(frameGrid?.period ?? 0) - 1e-4
            schedule(tr - 1e-4, frame: FrameStart(receipt: t, count: 0, offset: offset)) { m, _ in m.pressDoubled = true }
        }
        pressSpring = spring
        schedule(transactionTime(t, frames: latency.pressFrames, fallback: latency.press), frame: FrameStart(receipt: t, count: latency.pressFrames)) { m, ts in
            m.retargetRect(target, spring: spring, at: ts)
            m.p.retarget(1, spring: spring, at: ts, quantum: m.clockQuantum)
            m.pressTxTime = ts
        }
    }

    public func mouseDragged(x px: Double, y py: Double = 0, time t: Double) {
        advance(to: t)
        guard pressing else { return }
        if hoverTarget != nil { pointerMoved(x: px, time: t) }
        platter.drag(to: CGPoint(x: px, y: py), time: t)
        let cw = layout.controlSize.width
        if !dragging {
            dragging = true
            let lens = layout.lifted(layout.pressedFrame(pressSeg, selected: selected))
            dragOffset = lens.midX - pressX
        }
        let ts = t + latency.drag
        let tw = trackWidth
        schedule(ts) { m, _ in m.clonesGrouped = true }
        if px > cw + 10 || px < -10 {
            if !morphed {
                morphed = true
                let end = px > cw ? layout.count - 1 : 0
                let target = layout.lifted(layout.pressedFrame(end, selected: selected))
                schedule(ts) { m, tt in
                    m.startStretch(at: tt)
                    m.retargetRect(target, spring: .move, at: m.dragStart(tt))
                }
            }
            return
        }
        let wasMorphed = morphed
        morphed = false
        var c = (px * 2).rounded() / 2 + dragOffset
        let lo = layout.lifted(layout.pressedFrame(0, selected: selected)).minX
        let hi = layout.lifted(layout.pressedFrame(layout.count - 1, selected: selected)).maxX
        let cmin = lo + tw / 2, cmax = max(cmin, hi - tw / 2)
        c = min(max(c, cmin), cmax)
        let v: Double
        if let ld = lastDrag, t > ld.t { v = (c - ld.c) / (t - ld.t) } else { v = 0 }
        lastDrag = (t, c)
        let cc = c
        schedule(ts) { m, tt in
            if wasMorphed { m.w.retarget(tw, spring: .move, at: m.dragStart(tt), quantum: m.clockQuantum) }
            let wn = m.w.value(at: tt)
            m.startStretch(at: tt)
            m.x.set(cc - wn / 2, velocity: v, at: tt)
        }
    }

    public func mouseUp(x px: Double, y py: Double = 0, time t: Double) {
        advance(to: t)
        guard pressing else { return }
        if hoverTarget != nil { pointerMoved(x: px, time: t) }
        pressing = false
        platter.frameGrid = frameGrid
        platter.endPress(at: CGPoint(x: px, y: py), time: t)
        let flexDropped = platter.droppedOnRelease && pillStaysAfterFlexDrop && hoverTarget != nil
        let newSel: Int
        let spring: MetalGlassSpring
        let txAt: Double
        let frames: Int
        var stall = latency.releaseStallFrames
        var inFlight = false
        let wasDragging = dragging
        defer {
            if let g = frameGrid, hidStallRepeat {
                stallTargets.removeAll { $0 < t - 1 }
                if inFlight || wasDragging { stallTargets.append(g.target(after: t, frames: 2)) }
                else { stallTargets += [g.target(after: t, frames: 1), g.target(after: t, frames: 2)] }
            }
        }
        if dragging {
            let c = x.value(at: t) + w.value(at: t) / 2
            newSel = morphed ? (px > layout.controlSize.width ? layout.count - 1 : 0) : layout.segment(atX: c)
            spring = .move
            frames = latency.releaseAfterDragFrames
            txAt = transactionTime(t, frames: frames, stall: stall, fallback: latency.releaseAfterDrag)
        } else {
            newSel = pressSeg
            spring = .drop
            let age = t - (pending.isEmpty ? pressTxTime : transactionTime(t, frames: latency.pressFrames, fallback: latency.press))
            let pEnd = pressSpring.settleTime(d0: -1, v0: 0, eps: latency.pressSettleEpsilon)
            let wide = abs(layout.pillFrames[pressSeg].width - layout.pillFrames[selected].width) > latency.wideWidthChange
            let animEnd = pressSpring == .lift ? latency.pressAnimationEndLift : (wide ? latency.pressAnimationEndWideMove : latency.pressAnimationEndMove)
            if age < pEnd {
                inFlight = true
                frames = latency.releaseInFlightFrames
                stall = 0
                txAt = transactionTime(t, frames: frames, fallback: latency.releaseInFlight)
            } else if age < animEnd {
                frames = latency.releaseRunningFrames
                txAt = transactionTime(t, frames: frames, stall: stall, fallback: latency.releaseSettledOther)
            } else {
                frames = latency.releaseIdleFrames
                txAt = transactionTime(t, frames: frames, stall: stall, fallback: latency.releaseSettled)
            }
        }
        let target = layout.pillFrames[newSel]
        releasedSelection = newSel
        schedule(txAt, frame: FrameStart(receipt: t, count: frames, stall: stall)) { m, ts in
            m.pending.removeAll()
            if m.x.direct {
                let xv = m.x.value(at: ts)
                m.x = MetalGlassSpringValue(xv)
                m.x.set(xv, velocity: 0, at: ts)
                m.x.direct = false
            }
            m.pressDoubled = false
            m.pillStuck = flexDropped
            m.stretch.release(at: ts, spring: .move, quantum: m.clockQuantum, grid: m.frameGrid)
            m.retargetRect(target, spring: spring, at: ts)
            m.p.retarget(0, spring: spring, at: ts, quantum: m.clockQuantum)
            if m.selected != newSel {
                m.selected = newSel
                m.onSelectionChange?(newSel)
            }
        }
        dragging = false
        morphed = false
    }

    public func cancel(time t: Double) {
        advance(to: t)
        guard pressing else { return }
        pressing = false
        dragging = false
        morphed = false
        platter.frameGrid = frameGrid
        platter.endPress(at: platter.pointer, time: t)
        let target = layout.pillFrames[selected]
        let frames = latency.releaseInFlightFrames
        schedule(transactionTime(t, frames: frames, fallback: latency.releaseInFlight), frame: FrameStart(receipt: t, count: frames)) { m, ts in
            m.pending.removeAll()
            m.pressDoubled = false
            m.x.direct = false
            m.retargetRect(target, spring: .drop, at: ts)
            m.p.retarget(0, spring: .drop, at: ts, quantum: m.clockQuantum)
        }
    }

    public func setSelected(_ i: Int, animated: Bool, time t: Double, frames: Int? = nil) {
        advance(to: t)
        guard i >= 0, i < layout.count else { return }
        selected = i
        let r = layout.pillFrames[i]
        if animated {
            let fallback = latency.animatedSelection
            let start = frames.map { transactionTime(t, frames: $0, fallback: fallback) } ?? (t + fallback)
            schedule(start, frame: frames.map { FrameStart(receipt: t, count: $0) }) { m, ts in m.retargetRect(r, spring: .move, at: ts) }
        } else {
            schedule(t + latency.selectionJump) { m, _ in
                m.x = MetalGlassSpringValue(r.minX)
                m.w = MetalGlassSpringValue(r.width)
                m.h = MetalGlassSpringValue(r.height)
            }
        }
    }

    public func setLayout(_ l: MetalGlassSegmentedLayout, selected s: Int? = nil) {
        layout = l
        selected = max(0, min(s ?? selected, l.count - 1))
        let r = l.pillFrames.isEmpty ? .zero : l.pillFrames[selected]
        x = MetalGlassSpringValue(r.minX)
        w = MetalGlassSpringValue(r.width)
        h = MetalGlassSpringValue(r.height)
        p = MetalGlassSpringValue(0)
        cy = r.midY
        pending.removeAll()
        pressing = false
        dragging = false
        morphed = false
        pressDoubled = false
        pillStuck = false
        hoverSeg = nil
        hoverTarget = nil
        hoverChanges.removeAll()
        stretch.stop()
        let lead = platter.pressLead
        platter = MetalGlassSegmentedLens.makePlatter(l)
        platter.pressLead = lead
    }

    public func state(at t: Double) -> State {
        var st = liveState(at: t)
        if let g = frameGrid, stallTargets.contains(where: { abs($0 - g.period - t) < g.period / 2 }) {
            st.platter = platter.state(at: t + platterPresentationLead - g.period)
        }
        return st
    }

    func liveState(at t: Double) -> State {
        advance(to: t)
        stepStretch(to: t)
        let rate = clockQuantum > 0 ? (1 / clockQuantum).rounded() : 0
        let n = { (s: MetalGlassSpringValue) -> Int? in rate > 0 ? self.frameGrid?.linkSteps(from: s.startTime, to: t, rate: rate) : nil }
        var xv = x.value(at: t, steps: n(x)), wv = w.value(at: t, steps: n(w)), hv = h.value(at: t, steps: n(h))
        let pRaw = p.value(at: t, steps: n(p))
        let pv = min(1, max(0, pRaw))
        let dropping = p.target == 0
        if settleEpsilon == 0 && dropping && pRaw < 0.052 && !pressing {
            let dx = abs(xv - x.target), dw = abs(wv - w.target), dh = abs(hv - h.target)
            if max(dx, dw, dh) < 0.62 {
                xv = x.target
                wv = w.target
                hv = h.target
            }
        }
        let lifted = pressing || !pending.isEmpty || !dropping || pRaw >= 6e-4
        let yh = settleEpsilon > 0 && !h.direct ? (x.ended(at: t, steps: n(x)) ? h.target : h.rawValue(at: t, steps: n(h))) : hv
        var rect = CGRect(x: xv, y: cy - yh / 2, width: wv, height: hv)
        var lensScale = CGSize(width: 1, height: 1)
        let now = lifted && stretch.active ? stretch.values(at: t, grid: frameGrid, steps: frameGrid?.live == true ? n : nil) : (delta: 0, offset: 0)
        if !lifted { stretch.stop() }
        let stretched = now.delta != 0 || now.offset != 0
        if stretched, wv > 1 {
            let sx = 1 + now.delta / stretch.slot.width, sy = 1 - now.delta / stretch.slot.height
            rect = CGRect(x: xv - now.offset, y: cy - hv * sy / 2, width: wv * sx, height: hv * sy)
            lensScale = CGSize(width: sx, height: sy)
        }
        let pl = platter.state(at: t + platterPresentationLead)
        let moving = !pending.isEmpty || !hoverChanges.isEmpty || pressing || stretched || !(x.isSettled(at: t) && w.isSettled(at: t) && h.isSettled(at: t)) || pRaw >= 6e-4 || pl.active
        var st = State(rect: rect, p: lifted ? pv : 0, lifted: lifted, selected: selected, platter: pl, animating: moving)
        st.pillLayers = pillDoubled ? 2 : 1
        if !lifted { clonesGrouped = false }
        st.clonesGrouped = lifted && clonesGrouped
        st.lensScale = lensScale
        return st
    }
}

public enum MetalGlassTintRule {
    public static let lumaWeights: [Double] = [0.2126, 0.7152, 0.0722]
    public static let nonKeyMatrix: [Double] = [0.763779998, 0.214508116, 0.021711912,
                                                0.063790202, 0.914557517, 0.021652289,
                                                0.06374377, 0.214596272, 0.721660018]
    public static let achromaticChroma = 3.5e-4

    public static func matrix(color: [Double], dark: Bool, clear: Bool, keyWindow: Bool = true) -> [Double] {
        let c = Array(color.prefix(3)), alpha = color.count > 3 ? color[3] : 1
        var m = [Double](repeating: 0, count: 20)
        m[18] = alpha
        guard c.count == 3 else { return m }
        if !keyWindow && !clear {
            for i in 0..<3 {
                for j in 0..<3 { m[i * 5 + j] = nonKeyMatrix[i * 3 + j] }
                m[i * 5 + 4] = dark ? 0.1 : -0.1
            }
            return m
        }
        let mx = c.max() ?? 0, mn = c.min() ?? 0, l = (mx + mn) / 2
        if mx - mn < achromaticChroma {
            let s = 0.3125 / (1 + 0.05 * l * (1 - l))
            for i in 0..<3 {
                m[i * 5 + i] = s
                m[i * 5 + 4] = s * (3.8 * l - 0.8)
            }
            return m
        }
        let d = min(l, 1 - l), sat = d > 0 ? (mx - mn) / (2 * d) : 0
        let u = c.map { ($0 - l) * 2 / (mx - mn) }
        func hsl(_ lv: Double, _ sv: Double) -> [Double] { u.map { min(1, max(0, lv + sv * min(lv, 1 - lv) * $0)) } }
        let (ya, a, yb, b): (Double, [Double], Double, [Double]) = (dark && !clear)
            ? (0.15, c, 0.75, hsl(1.1 * l, 0.95 * sat))
            : (0.15, hsl(0.6 * l, 1.2 * sat), 1, c)
        for i in 0..<3 {
            let k = (b[i] - a[i]) / (yb - ya)
            for j in 0..<3 { m[i * 5 + j] = k * lumaWeights[j] }
            m[i * 5 + 4] = a[i] - ya * k
        }
        return m
    }

    public static func tint(color: [Double], dark: Bool, clear: Bool = false, keyWindow: Bool = true) -> MetalGlassTint {
        MetalGlassTint(matrix: matrix(color: color, dark: dark, clear: clear, keyWindow: keyWindow),
                       clamp: 1.2, distances: [-1, 0, 10], alphas: [1, 1, 0], fillOffset: dark ? 0 : -0.5)
    }
}
