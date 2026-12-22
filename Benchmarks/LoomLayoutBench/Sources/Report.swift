import Foundation

public struct Spread: Codable, Equatable {
    public let p50: Double
    public let p95: Double
    public let p99: Double
    public let max: Double

    init(_ values: [Double]) {
        p50 = Self.rounded(Statistics.percentile(values, 0.50))
        p95 = Self.rounded(Statistics.percentile(values, 0.95))
        p99 = Self.rounded(Statistics.percentile(values, 0.99))
        max = Self.rounded(values.max() ?? 0)
    }

    static func rounded(_ value: Double) -> Double { (value * 1000).rounded() / 1000 }
}

public struct ScenarioResult: Codable {
    public let frameMs: Spread
    public let cpuMs: Spread
    public let megaInstructions: Spread
    public let droppedFrames: Int
    public let framesOverBudget: Int
    public let updateMs: Spread
    public let layoutMs: Spread
    public let prepareMs: Spread
    public let commitMs: Spread
    public let runLoopMs: Spread
    public let mirrorMs: Spread
    public let submitMs: Spread
    public let commitsPerFrame: Double
    public let maxCommitsInFrame: Double
    public let layers: Double
    public let effectLayers: Double
    public let createdLayers: Double
    public let paintedLayers: Double
    public let rasterizedTexts: Double
    public let textLayouts: Double
    public let evaluations: Double
    public let measures: Double
    public let heapBlocksPerFrame: Spread
    public let heapKilobytesPerFrame: Spread
    public let peakMegabytes: Double
    public let grownMegabytes: Double
    public let gpuMsPerFrame: Double
    public let submissions: Double
    public let submissionsPerFrame: Double?
    public let maxSubmissionsInFrame: Double?
    public let idleSubmissionsPerFrame: Double?
    public let perRun: [RunSummary]?
    public let mirrorStages: MirrorStages?
    public let stillMirrorStages: MirrorStages?

    init(_ runs: [RunRecord], counted: RunRecord) {
        let frames = FrameSample.medians(runs.map(\.frames))
        let counters = RunCounters.medians(runs.map(\.counters))
        let budget = Stage.period * 1000
        frameMs = Spread(frames.map(\.frame))
        cpuMs = Spread(frames.map(\.cpu))
        megaInstructions = Spread(frames.map { $0.instructions / 1e6 })
        droppedFrames = frames.reduce(0) { $0 + Int($1.frame / budget) }
        framesOverBudget = frames.filter { $0.frame > budget }.count
        updateMs = Spread(frames.map(\.update))
        layoutMs = Spread(frames.map(\.layout))
        prepareMs = Spread(frames.map(\.prepare))
        commitMs = Spread(frames.map(\.commit))
        runLoopMs = Spread(frames.map(\.runLoop))
        mirrorMs = Spread(frames.map(\.mirror))
        submitMs = Spread(frames.map(\.submit))
        commitsPerFrame = Spread.rounded(Statistics.mean(counted.frames.map(\.commits)))
        maxCommitsInFrame = counted.frames.map(\.commits).max() ?? 0
        layers = counters.layers
        effectLayers = counters.effectLayers
        createdLayers = counters.createdLayers
        paintedLayers = counters.paintedLayers
        rasterizedTexts = counters.rasterizedTexts
        textLayouts = counters.textLayouts
        evaluations = counters.evaluations
        measures = counters.measures
        heapBlocksPerFrame = Spread(counted.frames.map(\.heapBlocks))
        heapKilobytesPerFrame = Spread(counted.frames.map { $0.heapBytes / 1024 })
        peakMegabytes = Spread.rounded(counters.peakMegabytes)
        grownMegabytes = Spread.rounded(counters.grownMegabytes)
        gpuMsPerFrame = Spread.rounded(counters.gpu)
        submissions = counters.submissions
        submissionsPerFrame = Spread.rounded(counted.counters.submissions / Double(max(1, counted.frames.count)))
        maxSubmissionsInFrame = counted.counters.maxSubmissions
        idleSubmissionsPerFrame = counted.counters.idleSubmissions < 0 ? nil : Spread.rounded(counted.counters.idleSubmissions)
        perRun = runs.map(RunSummary.init)
        let encodingTimes = runs.compactMap(\.encodingTimes)
        mirrorStages = LayoutBench.usesMirror ? MirrorStages(frames, runs: runs.count, encodingTimes: encodingTimes.isEmpty ? nil : encodingTimes.flatMap { $0 }) : nil
        stillMirrorStages = counted.still
    }
}

public struct Machine: Codable {
    public let model: String
    public let cores: Int
    public let system: String
    public let load: Double
    public let scale: Double
    public let optimized: Bool
}

public struct BenchReport: Codable {
    public var schema = 1
    public let backend: String
    public let commit: String
    public let machine: Machine
    public let framesPerSecond: Int
    public let runs: Int
    public let frames: Int
    public var scenarios: [String: ScenarioResult]

    public init(backend: String, commit: String, machine: Machine, runs: Int, frames: Int, scenarios: [String: ScenarioResult] = [:]) {
        self.backend = backend
        self.commit = commit
        self.machine = machine
        framesPerSecond = Stage.framesPerSecond
        self.runs = runs
        self.frames = frames
        self.scenarios = scenarios
    }

    public static func load(_ url: URL) throws -> BenchReport { try JSONDecoder().decode(BenchReport.self, from: Data(contentsOf: url)) }

    public func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try (encoder.encode(self) + Data("\n".utf8)).write(to: url, options: .atomic)
    }

    public static let header = "scenario                   p50    p95    p99    max  drop | update layout prepar commit rnloop mirror submit (p95) | Minstr p95 | commits layers  peakMB"

    public static func line(_ name: String, _ r: ScenarioResult) -> String {
        let label = name.padding(toLength: 22, withPad: " ", startingAt: 0)
        return label + String(format: " %6.2f %6.2f %6.2f %6.2f %5d | %6.2f %6.2f %6.2f %6.2f %6.2f %6.2f %6.2f       | %10.1f | %7.2f %6.0f %7.0f",
                              r.frameMs.p50, r.frameMs.p95, r.frameMs.p99, r.frameMs.max, r.droppedFrames, r.updateMs.p95, r.layoutMs.p95, r.prepareMs.p95,
                              r.commitMs.p95, r.runLoopMs.p95, r.mirrorMs.p95, r.submitMs.p95, r.megaInstructions.p95, r.commitsPerFrame, r.layers, r.peakMegabytes)
    }

    private static let ceilings: [(name: String, slack: Double, timed: Bool, read: (ScenarioResult) -> Double)] = [
        ("commits per frame", 1, false, { $0.commitsPerFrame }), ("commits in one frame", 4, false, { $0.maxCommitsInFrame }), ("layers", 100, false, { $0.layers }),
        ("effect layers", 20, false, { $0.effectLayers }), ("created layers", 300, false, { $0.createdLayers }), ("painted layers", 500, false, { $0.paintedLayers }),
        ("rasterized texts", 200, false, { $0.rasterizedTexts }), ("text layouts", 300, false, { $0.textLayouts }), ("evaluations", 5000, false, { $0.evaluations }),
        ("measures", 2000, false, { $0.measures }), ("p50 million instructions", 5, true, { $0.megaInstructions.p50 }), ("p95 million instructions", 10, true, { $0.megaInstructions.p95 }),
        ("p95 CPU ms", 4, true, { $0.cpuMs.p95 }), ("peak MB", 100, true, { $0.peakMegabytes }),
    ]

    public func excesses(over base: BenchReport) -> [String] {
        guard base.backend == backend, base.frames == frames else { return ["the reports differ in backend or frame count"] }
        let timed = machine.optimized && base.machine.optimized
        return scenarios.keys.sorted().flatMap { name -> [String] in
            guard let result = scenarios[name] else { return [] }
            guard let expected = base.scenarios[name] else { return ["\(name) has no baseline"] }
            return Self.ceilings.compactMap { ceiling in
                let limit = ceiling.read(expected) * 2 + ceiling.slack, value = ceiling.read(result)
                guard timed || !ceiling.timed, value > limit else { return nil }
                return "\(name): \(ceiling.name) \(Spread.rounded(value)) exceeds \(Spread.rounded(limit))"
            }
        }
    }

    public func comparison(with base: BenchReport) -> String {
        guard base.backend == backend else { return "the base report was measured on \(base.backend), this one on \(backend)" }
        let metrics: [(String, (ScenarioResult) -> Double)] = [
            ("p50", { $0.frameMs.p50 }), ("p95", { $0.frameMs.p95 }), ("p99", { $0.frameMs.p99 }), ("max", { $0.frameMs.max }), ("dropped", { Double($0.droppedFrames) }),
            ("Minstr p50", { $0.megaInstructions.p50 }), ("Minstr p95", { $0.megaInstructions.p95 }), ("commits", { $0.commitsPerFrame }), ("layers", { $0.layers }), ("peak MB", { $0.peakMegabytes }),
        ]
        var lines: [String] = []
        for name in scenarios.keys.sorted() {
            guard let after = scenarios[name], let before = base.scenarios[name] else { continue }
            lines.append(name)
            for (label, read) in metrics {
                let old = read(before), new = read(after)
                let change = old == 0 ? (new == 0 ? 0 : 100) : (new - old) / old * 100
                let mark = change > 10 ? "  worse" : change < -10 ? "  better" : ""
                lines.append("  " + label.padding(toLength: 11, withPad: " ", startingAt: 0) + String(format: "%10.2f -> %10.2f  %+7.1f%%", old, new, change) + mark)
            }
        }
        return lines.joined(separator: "\n")
    }
}
