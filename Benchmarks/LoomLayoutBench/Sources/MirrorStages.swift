import Foundation

public struct MirrorStages: Codable {
    public let copyingMicros: Spread
    public let recordingMicros: Spread
    public let encodingMicros: Spread?
    public let frames: Int
    public let encodedFrames: Int

    init(_ samples: [FrameSample], runs: Int = 1, encodingTimes: [Double]?) {
        frames = samples.count * runs
        encodedFrames = encodingTimes?.count ?? 0
        copyingMicros = Spread(samples.map { $0.copying * 1000 })
        recordingMicros = Spread(samples.map { $0.recording * 1000 })
        let undrawn = [Double](repeating: 0, count: max(0, frames - encodedFrames))
        encodingMicros = encodingTimes.map { times in Spread(times.map { $0 * 1000 } + undrawn) }
    }

    func lines(_ name: String) -> [String] {
        [("copying", copyingMicros), ("recording", recordingMicros), ("encoding", encodingMicros)].map { stage, spread in
            let label = "\(name) \(stage)".padding(toLength: 44, withPad: " ", startingAt: 0)
            guard let spread else { return label + " not reported: build the GPUI bundle again" }
            return label + String(format: "%8.1f %8.1f %8.1f", spread.p50, spread.p95, spread.p99) + (stage == "encoding" ? "  drew \(encodedFrames) of \(frames) frames" : "")
        }
    }
}

extension BenchReport {
    var mirrorStages: String {
        let header = "mirror stages, µs a frame".padding(toLength: 44, withPad: " ", startingAt: 0) + "     p50      p95      p99"
        return ([header] + scenarios.sorted { $0.key < $1.key }.flatMap { name, result in
            (result.mirrorStages?.lines(name + " scrolling") ?? []) + (result.stillMirrorStages?.lines(name + " still") ?? [])
        }).joined(separator: "\n")
    }
}
