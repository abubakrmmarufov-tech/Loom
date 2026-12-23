import Foundation

struct LoomPixelStepTrack: Equatable {
    static let maximumSteps = 4096

    let values: [Double]
    let times: [Double]

    init?(from: Double, to: Double, scale: Double, controls: @autoclosure () -> (Double, Double, Double, Double)) {
        let scale = max(1, scale)
        let start = (from * scale).rounded() / scale, end = (to * scale).rounded() / scale
        guard start != end, to != from else { return nil }
        let controls = controls()
        let step = (end > start ? 1 : -1) / scale
        let count = Int(((end - start) / step).rounded())
        guard count > 0, count <= Self.maximumSteps else { return nil }
        var values = [start], times = [0.0]
        for index in 1...count {
            let middle = start + step * (Double(index) - 0.5)
            let progress = min(1, max(0, (middle - from) / (to - from)))
            times.append(Self.time(forProgress: progress, controls))
            values.append(start + step * Double(index))
        }
        times.append(1)
        (self.values, self.times) = (values, times)
    }

    static func time(forProgress progress: Double, _ controls: (Double, Double, Double, Double)) -> Double {
        func bezier(_ u: Double, _ a: Double, _ b: Double) -> Double { 3 * a * u * (1 - u) * (1 - u) + 3 * b * u * u * (1 - u) + u * u * u }
        var low = 0.0, high = 1.0
        for _ in 0..<40 {
            let u = (low + high) / 2
            if bezier(u, controls.1, controls.3) < progress { low = u } else { high = u }
        }
        return bezier((low + high) / 2, controls.0, controls.2)
    }
}
