import Foundation


enum Spec {
    static let rate = 22050, frames = 44100, frequency = 441
    static let tolerance = 1e-7
}


func oracle(_ frames: Int, _ rate: Int) -> [Float] {
    let pi = Double(bitPattern: 0x400921FB54442D18)
    return (0..<frames).map { index -> Float in
        let radians = Double(index + index) * pi
        let scaled = radians * Double(Spec.frequency)
        let narrowed = Float(sin(scaled / Double(rate)))
        return narrowed / 2
    }
}


func endpointVariant(_ frames: Int, _ rate: Int) -> [Float] {
    (0..<frames).map { index -> Float in
        let phase = Double(index) * 2 * Double.pi * 441 / Double(rate - 1)
        return Float(sin(phase)) * 0.5
    }
}


func drift(_ s: [Float], _ reference: [Float]) -> [Int] {
    reference.indices.filter { s[$0].bitPattern != reference[$0].bitPattern }
}


func passesLooseChecks(_ s: [Float]) -> Bool {
    let limit = Float(0.05 * 48000 / Double(Spec.rate))
    var crossings = 0
    var jump: Float = 0
    for index in s.indices {
        let previous = s[(index + s.count - 1) % s.count]
        jump = max(jump, abs(s[index] - previous))
        if index >= Spec.rate && previous < 0 && s[index] >= 0 { crossings += 1 }
    }
    return abs(crossings - Spec.frequency) <= 2 && jump < limit
}


func matchesIdeal(_ s: [Float]) -> Bool {
    s.indices.allSatisfy { index -> Bool in
        let cycle = Double(index * Spec.frequency % Spec.rate) / Double(Spec.rate)
        let ideal: Double = sin(cycle * 2 * Double.pi) / 2
        return abs(Double(s[index]) - ideal) <= Spec.tolerance
    }
}


func isLoopContinuous(_ s: [Float]) -> Bool {
    let step: Double = 2 * Double.pi * Double(Spec.frequency) / Double(Spec.rate)
    let gain: Double = 2 * cos(step)
    return s.indices.allSatisfy { index -> Bool in
        let before = Double(s[(index + s.count - 1) % s.count])
        let after = Double(s[(index + 1) % s.count])
        let predicted = gain * Double(s[index]) - before
        return abs(after - predicted) <= Spec.tolerance
    }
}


let reference = oracle(Spec.frames, Spec.rate)
let actual = candidate(Spec.frames, Spec.rate)
guard actual.count == Spec.frames else { print("FAIL count \(actual.count)"); exit(1) }
let drifted = drift(actual, reference)
let broken = endpointVariant(Spec.frames, Spec.rate)
let checks: [(String, Bool)] = [
    ("oracle matches ideal 441 Hz", matchesIdeal(reference)),
    ("oracle is continuous across the loop", isLoopContinuous(reference)),
    ("candidate bits equal oracle", drifted.isEmpty),
    ("candidate matches ideal 441 Hz", matchesIdeal(actual)),
    ("candidate is continuous across the loop", isLoopContinuous(actual)),
    ("candidate passes loose checks", passesLooseChecks(actual)),
    ("variant passes loose checks", passesLooseChecks(broken)),
    ("variant rejected by bits", !drift(broken, reference).isEmpty),
    ("variant rejected by ideal", !matchesIdeal(broken)),
    ("variant rejected by loop continuity", !isLoopContinuous(broken)),
]
for (name, ok) in checks { print(ok ? "PASS" : "FAIL", name) }
print("SUMMARY samples=\(actual.count) drifted=\(drifted.count) first=\(drifted.first ?? -1)")
exit(checks.allSatisfy { $0.1 } ? 0 : 1)
