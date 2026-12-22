import Foundation
import LoomSIMD

public struct LoomCameraRig: Equatable {
    public var smoothing: Float = 0.15
    public var deadZone = SIMD3<Float>(repeating: 0)
    public var lookAhead = SIMD3<Float>(repeating: 0)
    public var lookAheadSmoothing: Float = 0.3
    public var boundsMin: SIMD3<Float>?
    public var boundsMax: SIMD3<Float>?
    public var viewHalf = SIMD3<Float>(repeating: 0)
    public var shakeAmplitude = SIMD3<Float>(8, 8, 0)
    public var shakeFrequency: Float = 18
    public var shakeDecay: Float = 1.6

    public private(set) var position = SIMD3<Float>(repeating: 0)
    public private(set) var previous = SIMD3<Float>(repeating: 0)
    public private(set) var shakeOffset = SIMD3<Float>(repeating: 0)
    public private(set) var previousShake = SIMD3<Float>(repeating: 0)
    public private(set) var trauma: Float = 0
    public private(set) var anchor = SIMD3<Float>(repeating: 0)
    public private(set) var lead = SIMD3<Float>(repeating: 0)
    public private(set) var started = false
    var shakeTime: Float = 0
    var phases = SIMD3<Float>(0.37, 1.91, 3.13)

    public init() {}

    public mutating func reset(to target: SIMD3<Float>) {
        anchor = target
        lead = .zero
        position = clamp(target)
        previous = position
        shakeOffset = .zero
        previousShake = .zero
        started = true
    }

    public mutating func aim(at target: SIMD3<Float>) {
        anchor = target
    }

    public mutating func fit(viewHalf: SIMD3<Float>) {
        self.viewHalf = viewHalf
        position = clamp(position)
        previous = clamp(previous)
    }

    public mutating func seed(_ value: UInt64) {
        var x = value &* 0x9E37_79B9_7F4A_7C15 | 1
        func next() -> Float {
            x ^= x << 13
            x ^= x >> 7
            x ^= x << 17
            return Float(x >> 40) / Float(1 << 24) * 6.283_185
        }
        phases = SIMD3(next(), next(), next())
    }

    public mutating func shake(_ amount: Float) {
        guard amount.isFinite else { return }
        trauma = min(1, max(trauma, 0) + max(0, amount))
    }

    public var settled: Bool {
        guard started else { return true }
        return trauma == 0 && shakeOffset == .zero && previousShake == .zero && simd_length_squared(goal - position) < 1e-6 && position == previous
    }

    public var goal: SIMD3<Float> { clamp(anchor + lead) }

    public mutating func step(target: SIMD3<Float>, velocity: SIMD3<Float>, dt: Float) {
        guard dt > 0, dt.isFinite else { return }
        if !started { reset(to: target) }
        previous = position
        previousShake = shakeOffset
        let wantLead = velocity * lookAhead
        if lookAheadSmoothing > 0 {
            lead += (wantLead - lead) * (1 - expf(-dt / lookAheadSmoothing))
        } else {
            lead = wantLead
        }
        let half = deadZone * 0.5
        let delta = target - anchor
        anchor.replace(with: target - simd_sign(delta) * half, where: simd_abs(delta) .> half)
        let want = goal
        if smoothing > 0 {
            let weight = 1 - expf(-dt / smoothing)
            position += (want - position) * weight
            if (weight > 0 && position == previous) || simd_length_squared(want - position) < 1e-8 {
                position = want
            }
        } else {
            position = want
        }
        position = clamp(position)
        stepShake(dt)
    }

    public mutating func stepShake(_ dt: Float) {
        guard trauma > 0 else {
            shakeOffset = .zero
            return
        }
        shakeTime += dt
        let power = trauma * trauma
        let t = shakeTime * shakeFrequency * 6.283_185
        let wave = SIMD3<Float>(
            sinf(t + phases.x) * 0.6 + sinf(t * 2.31 + phases.y) * 0.4,
            sinf(t * 1.13 + phases.y) * 0.6 + sinf(t * 2.73 + phases.z) * 0.4,
            sinf(t * 0.91 + phases.z) * 0.6 + sinf(t * 1.97 + phases.x) * 0.4)
        shakeOffset = shakeAmplitude * wave * power
        trauma = max(0, trauma - shakeDecay * dt)
        if trauma == 0 { shakeOffset = .zero }
    }

    public func clamp(_ p: SIMD3<Float>) -> SIMD3<Float> {
        guard let lo = boundsMin, let hi = boundsMax else { return p }
        let a = lo + viewHalf, b = hi - viewHalf
        let mid = (lo + hi) * 0.5
        let clamped = simd_clamp(p, simd_min(a, b), simd_max(a, b))
        return clamped.replacing(with: mid, where: a .> b)
    }

    public func interpolated(_ alpha: Float) -> SIMD3<Float> {
        let a = max(0, min(1, alpha))
        return previous + (position - previous) * a + previousShake + (shakeOffset - previousShake) * a
    }
}
