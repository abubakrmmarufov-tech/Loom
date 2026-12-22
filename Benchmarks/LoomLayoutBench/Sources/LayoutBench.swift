import AppKit
import LoomBenchScenes
import LoomBenchSupport
import LoomCore
@_spi(LoomBench) @_spi(LoomTools) import LoomUI

public final class LayoutBench {
    public struct Options {
        public var runs = 5
        public var warmsUp = true
        public var frames = 240
        public var paced = true
        public var snapshots: URL?

        public init() {}
    }

    public static var isOptimized: Bool { !_isDebugAssertConfiguration() }
    public static var usesMirror: Bool { LoomBenchDriver.gpuiAvailable }
    private let options: Options
    private let activity = LoomBenchCounters.holdFullSpeed()

    public init(_ options: Options) {
        self.options = options
        NSApplication.shared.setActivationPolicy(.accessory)
        LoomView.framesIgnoreOcclusion = true
        LoomView.frameRateMode = .native
        LoomView.benchFrameRate = Stage.framesPerSecond
        LoomShaders.ignoresVisibility = true
        HostImages.prepare()
        StickerPlayer.prepare()
        CommitMeter.shared.install()
        MainLoop.shared.install()
    }

    public func measure(_ scenario: Scenario) throws -> ScenarioResult {
        let document = try scenario.document()
        let counted = options.warmsUp ? autoreleasepool { run(scenario, document, probes: true) } : nil
        if let folder = options.snapshots {
            for dark in [false, true] { _ = autoreleasepool { run(scenario, document, snapshots: folder, dark: dark) } }
        }
        let runs = (0..<max(1, options.runs)).map { _ in autoreleasepool { run(scenario, document, probes: !options.warmsUp) } }
        return ScenarioResult(runs, counted: counted ?? runs[0])
    }

    public func loop(_ scenario: Scenario, seconds: Double) throws {
        let document = try scenario.document()
        let end = CACurrentMediaTime() + seconds
        while CACurrentMediaTime() < end { _ = autoreleasepool { run(scenario, document) } }
    }

    private func run(_ scenario: Scenario, _ document: Document, probes: Bool = false, snapshots: URL? = nil, dark: Bool = false) -> RunRecord {
        CommitMeter.shared.probes = probes
        LoomCaches.purge()
        let replay = snapshots != nil
        if replay { SnapshotReplay.begin(UInt64(scenario.seed)) }
        defer { if replay { SnapshotReplay.end() } }
        var start = CACurrentMediaTime()
        let stage = Stage(document: document, scenario: scenario, start: start)
        if replay { stage.replayTick = 0 }
        if dark { stage.switchTheme(dark: true) }
        defer {
            stage.close()
            _ = MainLoop.shared.run(until: CACurrentMediaTime() + 0.05)
        }
        for _ in 0..<(options.paced ? 24 : 6) {
            start += Stage.period
            stage.advance(to: start)
            CATransaction.flush()
            _ = stage.presentMirror()
            _ = MainLoop.shared.run(until: options.paced ? max(start, CACurrentMediaTime() + Stage.period / 2) : 0)
        }
        stage.view.waitForBackgroundWork()
        _ = MainLoop.shared.run(until: CACurrentMediaTime() + 0.02)

        let gpu = options.paced && !probes ? GPUClock.milliseconds() : nil
        _ = stage.takeEncodingTimes()
        let recorder = Recorder(stage.view)
        let meter = ProcessMeter()
        var samples: [FrameSample] = []
        samples.reserveCapacity(options.frames)
        var deadline = CACurrentMediaTime()
        var origin = max(start, deadline)
        for frame in 0..<options.frames {
            deadline = max(deadline, CACurrentMediaTime()) + Stage.period
            samples.append(measureFrame(stage, scenario, frame, target: origin + Double(frame + 1) * Stage.period, deadline: options.paced ? deadline : 0, recorder))
            if let snapshots, (frame + 1) % 60 == 0 {
                origin += settle(stage, from: origin + Double(frame + 1) * Stage.period)
                snapshot(stage, "\(scenario.name)-\(frame + 1)-\(dark ? "night" : "day")", to: snapshots)
            }
            if frame % 30 == 15 { recorder.countLayers(of: stage.window) }
        }
        var counters = recorder.finish(frames: options.frames)
        meter.finish(frames: options.frames, into: &counters)
        if let gpu { counters.gpu = max(0, GPUClock.milliseconds() - gpu) / Double(options.frames) }
        let encodingTimes = stage.takeEncodingTimes()
        if probes, options.paced { counters.idleSubmissions = idleSubmissions(stage, from: origin + Double(options.frames) * Stage.period) }
        let settled = counters.idleSubmissions < 0 ? nil : still(stage)
        return RunRecord(frames: samples, counters: counters, encodingTimes: encodingTimes, still: settled)
    }

    private func measureFrame(_ stage: Stage, _ scenario: Scenario, _ frame: Int, target: CFTimeInterval, deadline: CFTimeInterval, _ recorder: Recorder) -> FrameSample {
        var sample = FrameSample()
        recorder.beginFrame()
        let commits = CommitMeter.shared.commits
        let committed = CommitMeter.shared.seconds
        let heap = CommitMeter.shared.probes ? Heap.now() : nil
        let cpu = Recorder.threadMilliseconds()
        let counters = LoomBenchCounters.counters()
        let began = CACurrentMediaTime()
        var metered = 0.0
        autoreleasepool {
            stage.moveClock(to: target)
            scenario.step(stage, frame)
            stage.advance(to: target)
            let updated = CACurrentMediaTime()
            if let heap {
                let grown = Heap.now()
                sample.heapBlocks = max(0, grown.blocks - heap.blocks)
                sample.heapBytes = max(0, grown.bytes - heap.bytes)
            }
            CommitMeter.shared.countImplicit()
            let committing = CACurrentMediaTime()
            metered = committing - updated
            CATransaction.flush()
            sample.commit = (CACurrentMediaTime() - committing) * 1000
            if let pass = stage.presentMirror() {
                sample.mirror = pass.walk + pass.encode
                sample.copying = pass.walk
                sample.recording = pass.encode
                sample.submit = pass.submit
                recorder.submitted(pass.submissions)
            }
        }
        sample.frame = (CACurrentMediaTime() - began - metered) * 1000
        sample.runLoop = MainLoop.shared.run(until: deadline)
        sample.frame += sample.runLoop
        if let counters, let end = LoomBenchCounters.counters() { sample.instructions = Double(end.instructions &- counters.instructions) }
        sample.cpu = Recorder.threadMilliseconds() - cpu
        sample.commit += (CommitMeter.shared.seconds - committed) * 1000
        sample.commits = Double(CommitMeter.shared.commits - commits)
        recorder.endFrame(&sample)
        return sample
    }

    private func idleSubmissions(_ stage: Stage, from time: CFTimeInterval) -> Double {
        let start = time + settle(stage, from: time)
        guard !stage.playsAtRest, let before = stage.presentMirror()?.submissions else { return -1 }
        var after = before
        for frame in 1...60 {
            stage.advance(to: start + Double(frame) * Stage.period)
            CATransaction.flush()
            after = stage.presentMirror()?.submissions ?? after
            _ = MainLoop.shared.run(until: 0)
        }
        return Double(after - before) / 60
    }

    private func still(_ stage: Stage) -> MirrorStages {
        let start = stage.now
        _ = stage.takeEncodingTimes()
        let samples = (1...options.frames).compactMap { frame -> FrameSample? in
            let deadline = CACurrentMediaTime() + Stage.period
            stage.advance(to: start + Double(frame) * Stage.period)
            CATransaction.flush()
            let pass = stage.presentMirror()
            _ = MainLoop.shared.run(until: deadline)
            return pass.map { FrameSample(copying: $0.walk, recording: $0.encode) }
        }
        return MirrorStages(samples, encodingTimes: stage.takeEncodingTimes())
    }

    private func settle(_ stage: Stage, from time: CFTimeInterval) -> CFTimeInterval {
        let frames = 3 * Stage.framesPerSecond
        for frame in 1...frames {
            stage.advance(to: time + Double(frame) * Stage.period)
            CATransaction.flush()
            _ = MainLoop.shared.run(until: 0)
        }
        let patience = CACurrentMediaTime() + 5
        repeat {
            stage.view.waitForBackgroundWork()
            _ = MainLoop.shared.run(until: CACurrentMediaTime() + 0.2)
        } while stage.loadsImages && CACurrentMediaTime() < patience
        stage.advance(to: time + Double(frames + 1) * Stage.period)
        return Double(frames + 1) * Stage.period
    }

    private func snapshot(_ stage: Stage, _ name: String, to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? stage.view.snapshotPNG(scale: 1)?.write(to: folder.appendingPathComponent(name + ".png"))
    }
}

struct Heap {
    let blocks: Double
    let bytes: Double

    static func now() -> Heap {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return Heap(blocks: Double(statistics.blocks_in_use), bytes: Double(statistics.size_in_use))
    }
}

final class Recorder {
    private let view: LoomView
    private let base: LoomMetrics
    private let baseCounters: LoomRenderCounters
    private let baseFootprint: Double
    private var idle: LoomMetrics
    private var update = 0.0
    private var layout = 0.0
    private var prepare = 0.0
    private var layerCounts: [(Double, Double)] = []
    private var peak = 0.0
    private var submissions = 0.0
    private var maxSubmissions = 0.0
    private var lastSubmission: Int?

    init(_ view: LoomView) {
        self.view = view
        base = view.metrics
        idle = view.metrics
        baseCounters = view.renderCounters
        baseFootprint = LoomBenchCounters.footprintKB() / 1024
        peak = baseFootprint
        view.onUpdate = { [weak self] metrics in
            guard let self else { return }
            self.update += metrics.lastFlush
            self.layout += metrics.lastLayout
            self.prepare += metrics.lastRender
        }
    }

    static func threadMilliseconds() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6 }

    func submitted(_ total: Int) {
        let count = Double(total - (lastSubmission ?? total - 1))
        lastSubmission = total
        submissions += count
        maxSubmissions = max(maxSubmissions, count)
    }

    func beginFrame() {
        update = 0
        layout = 0
        prepare = 0
        idle = view.metrics
    }

    func endFrame(_ sample: inout FrameSample) {
        let now = view.metrics
        sample.update = update + now.idleRealize - idle.idleRealize
        sample.layout = layout + now.idleLayout - idle.idleLayout
        sample.prepare = prepare + now.idleRender - idle.idleRender
        sample.footprint = LoomBenchCounters.footprintKB() / 1024
        peak = max(peak, sample.footprint)
    }

    func countLayers(of window: NSWindow) {
        guard let root = window.contentView?.layer else { return }
        var total = 0.0, effects = 0.0
        func visit(_ layer: CALayer) {
            total += 1
            let masked = layer.mask != nil || layer.filters?.isEmpty == false || layer.backgroundFilters?.isEmpty == false || layer.compositingFilter != nil
            if masked || (layer.shadowOpacity > 0 && layer.shadowPath == nil) || (layer.opacity < 1 && layer.sublayers?.isEmpty == false) { effects += 1 }
            layer.sublayers?.forEach(visit)
        }
        visit(root)
        layerCounts.append((total, effects))
    }

    func finish(frames: Int) -> RunCounters {
        view.onUpdate = nil
        let now = view.metrics, counters = view.renderCounters
        var result = RunCounters()
        result.evaluations = Double(view.runtime.stats.evaluations - base.evaluations)
        result.measures = Double(view.layoutEngine.measureCount - base.measures)
        result.textLayouts = Double(view.textSystem.layouts - base.textLayouts)
        result.createdLayers = Double(now.createdLayers - base.createdLayers)
        result.paintedLayers = Double(counters.painted - baseCounters.painted)
        result.rasterizedTexts = Double(counters.textRasterized - baseCounters.textRasterized)
        result.layers = layerCounts.map(\.0).max() ?? 0
        result.effectLayers = layerCounts.map(\.1).max() ?? 0
        result.peakMegabytes = peak
        result.grownMegabytes = max(0, peak - baseFootprint)
        result.submissions = submissions
        result.maxSubmissions = maxSubmissions
        return result
    }
}
