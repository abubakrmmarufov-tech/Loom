#if (DEBUG || LOOM_BENCH) && os(macOS)
import AppKit

@_spi(LoomBench) public struct LoomBenchMirrorPass {
    public let walk: Double
    public let encode: Double
    public let submit: Double
    public let visited: Int
    public let drawn: Int
    public let submissions: Int
}

@_spi(LoomBench) public final class LoomBenchDriver {
    private let view: LoomView
    private let clock: LoomFrameClock
    public static var onPresent: ((CFTimeInterval) -> Void)?

    public init(view: LoomView, framesPerSecond: Int, from start: CFTimeInterval) {
        self.view = view
        clock = view.frameClock ?? LoomFrameClock(view: view)
        view.frameClock = clock
        clock.drive(period: 1 / Double(max(1, framesPerSecond)), from: start)
        LoomGPUIHost.driven = true
    }

    public static var gpuiAvailable: Bool { LoomGPUIHost.enabled && LoomGPUIRenderer.shared != nil }

    public func advance(to target: CFTimeInterval) {
        clock.advanceManual(to: target)
    }

    public func presentMirror(at time: CFTimeInterval) -> LoomBenchMirrorPass? {
        guard let window = view.window, let surface = LoomGPUIHost.surface(for: window) else { return nil }
        surface.pass(at: time)
        guard surface.showsFrames else { return nil }
        let statistics = surface.statistics
        return LoomBenchMirrorPass(walk: statistics.walkSeconds * 1000, encode: statistics.uploadSeconds * 1000,
                                   submit: surface.submitSeconds * 1000, visited: statistics.visited, drawn: statistics.drawn,
                                   submissions: surface.submissions)
    }

    public func takeEncodingTimes() -> [Double]? { view.window.flatMap(LoomGPUIHost.surface)?.takeEncodingTimes() }
}
#endif
