#if (DEBUG || LOOM_BENCH) && os(macOS)
import Foundation

struct GPUIFrameLog {
    static let enabled = ProcessInfo.processInfo.environment["LOOM_GPUI_STATS"] == "1"
    private static let interval = 240
    private var frames = 0
    private var walk = 0.0
    private var encode = 0.0
    private var submit = 0.0
    private var visited = 0
    private var bytes = 0
    private var before = GPUIMirrorResources.Work()
    private var renderer: [Double] = []

    mutating func add(_ statistics: GPUIMirror.Statistics, _ resources: GPUIMirrorResources, submit seconds: Double, bytes count: Int, surface: NSNumber?) {
        frames += 1
        walk += statistics.walkSeconds
        encode += statistics.uploadSeconds
        submit += seconds
        visited += statistics.visited
        bytes += count
        guard frames == Self.interval else { return }
        let work = resources.work, sums = self
        let drawn = surface.flatMap { LoomGPUIRenderer.call(["statistics", $0]) as? [Double] } ?? []
        self = GPUIFrameLog()
        before = work
        renderer = drawn
        guard drawn.count == 11 else { return }
        let old = sums.before, past = sums.renderer.count == drawn.count ? sums.renderer : drawn.map { _ in 0 }
        let total = Double(Self.interval)
        let readback = work.readbacks.seconds - old.readbacks.seconds, conversion = work.conversions.seconds - old.conversions.seconds
        func per(_ seconds: Double) -> Double { seconds * 1000 / total }
        func gone(_ index: Int) -> Double { (drawn[index] - past[index]) / total }
        let phases: [(String, Double)] = [
            ("traverse", per(sums.walk - readback)), ("readback", per(readback)), ("convert", per(conversion)), ("encode", per(sums.encode - conversion)), ("bridge", per(sums.submit)),
            ("upload", gone(1)), ("paint", gone(2)), ("draw", gone(3)), ("wait", gone(4)), ("gpu", gone(5)),
        ]
        let counts: [(String, Int)] = [
            ("visited", sums.visited / Self.interval), ("frame bytes", sums.bytes / Self.interval),
            ("readbacks", work.readbacks.count - old.readbacks.count), ("readback bytes", work.readbacks.bytes - old.readbacks.bytes),
            ("conversions", work.conversions.count - old.conversions.count), ("converted bytes", work.conversions.bytes - old.conversions.bytes),
            ("uploads", Int(drawn[6] - past[6])), ("uploaded bytes", Int(drawn[7] - past[7])),
        ]
        let memory = zip(["atlas", "layers", "spare"], drawn[8...]).map { String(format: "%@ %.1f", $0, $1) }
        NSLog("Loom GPUI ms per frame: %@ | %@ | MB: %@", phases.map { String(format: "%@ %.3f", $0.0, $0.1) }.joined(separator: ", "),
              counts.map { "\($0.0) \($0.1)" }.joined(separator: ", "), memory.joined(separator: ", "))
        let pictures = resources.fallbacks.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }
        let refusals = GPUIText.refused.sorted { $0.value > $1.value }.map { "\($0.key.rawValue) \($0.value)" }
        NSLog("Loom GPUI pictures since start: %@ | rows as scenes %d with %d pictures | texts as glyphs %d, refused: %@", pictures.joined(separator: ", "), GPUIFlatScene.made, GPUIFlatScene.pictures, GPUIText.made, refusals.joined(separator: ", "))
    }
}
#endif
