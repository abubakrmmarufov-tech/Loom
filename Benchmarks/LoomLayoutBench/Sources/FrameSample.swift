import Foundation

struct FrameSample {
    var frame = 0.0
    var cpu = 0.0
    var instructions = 0.0
    var update = 0.0
    var layout = 0.0
    var prepare = 0.0
    var commit = 0.0
    var mirror = 0.0
    var copying = 0.0
    var recording = 0.0
    var submit = 0.0
    var runLoop = 0.0
    var commits = 0.0
    var heapBlocks = 0.0
    var heapBytes = 0.0
    var footprint = 0.0

    static let fields: [WritableKeyPath<FrameSample, Double>] = [
        \.frame, \.cpu, \.instructions, \.update, \.layout, \.prepare, \.commit, \.mirror, \.copying, \.recording, \.submit, \.runLoop, \.commits, \.heapBlocks, \.heapBytes, \.footprint,
    ]

    static func medians(_ runs: [[FrameSample]]) -> [FrameSample] {
        guard let count = runs.map(\.count).min() else { return [] }
        return (0..<count).map { index in
            var merged = FrameSample()
            for field in fields { merged[keyPath: field] = Statistics.median(runs.map { $0[index][keyPath: field] }) }
            return merged
        }
    }
}

struct RunCounters {
    var evaluations = 0.0
    var measures = 0.0
    var textLayouts = 0.0
    var createdLayers = 0.0
    var paintedLayers = 0.0
    var rasterizedTexts = 0.0
    var layers = 0.0
    var effectLayers = 0.0
    var peakMegabytes = 0.0
    var grownMegabytes = 0.0
    var gpu = 0.0
    var submissions = 0.0
    var idleSubmissions = -1.0
    var maxSubmissions = 0.0
    var megaInstructions = 0.0
    var megaCycles = 0.0
    var millijoules = 0.0

    static let fields: [WritableKeyPath<RunCounters, Double>] = [
        \.evaluations, \.measures, \.textLayouts, \.createdLayers, \.paintedLayers, \.rasterizedTexts, \.layers, \.effectLayers, \.peakMegabytes, \.grownMegabytes, \.gpu, \.submissions,
        \.megaInstructions, \.megaCycles, \.millijoules,
    ]

    static func medians(_ runs: [RunCounters]) -> RunCounters {
        var merged = RunCounters()
        for field in fields { merged[keyPath: field] = Statistics.median(runs.map { $0[keyPath: field] }) }
        return merged
    }
}

public struct RunRecord {
    var frames: [FrameSample]
    var counters: RunCounters
    var encodingTimes: [Double]?
    var still: MirrorStages?
}

public enum Statistics {
    public static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let half = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[half] : (sorted[half - 1] + sorted[half]) / 2
    }

    public static func percentile(_ values: [Double], _ rank: Double) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted[min(sorted.count - 1, max(0, Int((Double(sorted.count) * rank).rounded(.up)) - 1))]
    }

    public static func mean(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count) }
}
