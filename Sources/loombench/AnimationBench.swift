import Foundation
import LoomCoreAnimation
import LoomCoreAnimationCA
import LoomUI

private enum Mode: String {
    case apple, loom, verify
}

private struct BenchmarkError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

@available(macOS 10.15, *)
private final class Scene {
    let surface: LoomAnimationSurface
    private let clock = LoomAnimationSurface.makeLayer()
    private let timeline: LoomAnimationTimeline?

    init(_ mode: Mode, layers: Int, surface: LoomAnimationSurface) {
        self.surface = surface
        let renderer = mode == .loom ? LoomQuartzRenderer() : nil
        timeline = renderer.map { LoomAnimationTimeline(render: $0.render) }
        LoomLayerTransaction.begin(animated: false)
        clock.frame = surface.root.bounds
        clock.speed = 0
        clock.timeOffset = 1
        surface.root.sublayers = [clock]
        let timing = LoomAnimationTiming(kind: .timing("linear"), duration: 1, delay: 0)
        let straight = LoomAnimationTiming(kind: .bezier(1.0 / 3, 1.0 / 3, 2.0 / 3, 2.0 / 3), duration: 1, delay: 0)
        var handles: [LoomAnimationLayer] = []
        for i in 0..<layers {
            let x = Double(8 + 40 * (i % 8))
            let y = Double(8 + 48 * (i / 8))
            let layer = LoomAnimationSurface.makeLayer()
            layer.anchorPoint = .zero
            layer.bounds = CGRect(x: 0, y: 0, width: 12, height: 12)
            layer.backgroundColor = CGColor(srgbRed: 0.2, green: 0.6, blue: 1, alpha: 1)
            clock.addSublayer(layer)
            if let timeline, let renderer {
                let handle = timeline.makeLayer(.init(positionX: x, positionY: y, opacity: 0.25))
                handles.append(handle)
                renderer.bind(handle, to: layer)
            } else {
                layer.position = CGPoint(x: x + 120, y: y)
                layer.opacity = 1
                for (key, from, to) in [("position.x", x, x + 120), ("opacity", 0.25, 1.0)] {
                    let animation = straight.animation(keyPath: key, from: from, to: to)
                    animation.beginTime = 1
                    layer.add(animation, forKey: key)
                }
            }
        }
        timeline?.commit(at: 0) { transaction in
            for handle in handles {
                transaction.set(handle, .positionX, to: handle.model.positionX + 120, timing: timing)
                transaction.set(handle, .opacity, to: 1, timing: timing)
            }
        }
        LoomLayerTransaction.commit()
        LoomLayerTransaction.flush()
    }

    func draw(_ time: Double) throws {
        LoomLayerTransaction.begin(animated: false)
        clock.timeOffset = 1 + time
        timeline?.advance(to: time)
        LoomLayerTransaction.commit()
        try surface.render()
    }
}

private func usage() throws -> (cpu: Double, peak: Int) {
    var sample = rusage()
    guard getrusage(RUSAGE_SELF, &sample) == 0 else { throw BenchmarkError("getrusage failed") }
    let seconds = sample.ru_utime.tv_sec + sample.ru_stime.tv_sec
    let micros = sample.ru_utime.tv_usec + sample.ru_stime.tv_usec
    return (Double(seconds) * 1_000_000 + Double(micros), Int(sample.ru_maxrss))
}

private func microseconds(since start: UInt64) -> Double {
    Double(DispatchTime.now().uptimeNanoseconds - start) / 1000
}

@available(macOS 10.15, *)
private func run(_ mode: Mode, layers: Int, fps: Int) throws -> [String: Any] {
    let surface = try LoomAnimationSurface(width: 512, height: 512)
    var result: [String: Any] = ["mode": mode.rawValue, "layers": layers, "fps": fps, "device": surface.deviceID]
    if mode == .verify {
        let apple = Scene(.apple, layers: layers, surface: surface)
        let loom = try Scene(.loom, layers: layers, surface: LoomAnimationSurface(width: 512, height: 512))
        guard apple.surface.deviceID == loom.surface.deviceID else {
            throw BenchmarkError("Metal device changed during verification")
        }
        var parity = ParityCheck()
        for frame in 0...fps {
            try autoreleasepool {
                let time = Double(frame) / Double(fps)
                try apple.draw(time)
                try loom.draw(time)
                try parity.compare(apple.surface.pixels(), loom.surface.pixels(), frame: frame, fps: fps, layers: layers)
            }
        }
        result["frames"] = fps + 1
        result["max_delta"] = parity.maxDelta
        result["differing_pixels"] = parity.differingPixels
        return result
    }

    try autoreleasepool {
        let warmup = Scene(mode, layers: layers, surface: surface)
        for frame in 0...fps {
            try autoreleasepool { try warmup.draw(Double(frame) / Double(fps)) }
        }
        surface.root.sublayers = nil
        LoomLayerTransaction.flush()
    }
    let setup = DispatchTime.now().uptimeNanoseconds
    let scene = Scene(mode, layers: layers, surface: surface)
    result["setup_us"] = microseconds(since: setup)
    let first = DispatchTime.now().uptimeNanoseconds
    try autoreleasepool { try scene.draw(0) }
    result["first_frame_us"] = microseconds(since: first)
    var samples: [Double] = []
    samples.reserveCapacity(fps)
    let before = try usage()
    let start = DispatchTime.now().uptimeNanoseconds
    for frame in 1...fps {
        let tick = DispatchTime.now().uptimeNanoseconds
        try autoreleasepool { try scene.draw(Double(frame) / Double(fps)) }
        samples.append(microseconds(since: tick))
    }
    let elapsed = microseconds(since: start)
    let after = try usage()
    samples.sort()
    result["frames"] = fps
    result["median_us"] = (samples[fps / 2 - 1] + samples[fps / 2]) / 2
    result["p95_us"] = samples[(fps * 95 + 99) / 100 - 1]
    result["wall_us_per_frame"] = elapsed / Double(fps)
    result["cpu_us_per_frame"] = (after.cpu - before.cpu) / Double(fps)
    result["peak_rss_bytes"] = after.peak
    return result
}

func animationBench(_ args: [String]) throws {
    guard #available(macOS 10.15, *) else { throw BenchmarkError("Requires macOS 10.15 or newer") }
    guard args.count == 3, let mode = Mode(rawValue: args[0]),
          let layers = Int(args[1]), [1, 64].contains(layers),
          let fps = Int(args[2]), [60, 120].contains(fps) else {
        throw BenchmarkError("Usage: loombench animation verify|apple|loom 1|64 60|120")
    }
    let result = try run(mode, layers: layers, fps: fps)
    print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self))
}
