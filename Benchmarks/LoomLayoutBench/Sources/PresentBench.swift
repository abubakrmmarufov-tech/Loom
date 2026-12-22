import AppKit
import LoomBenchScenes
import LoomCompiler
import LoomCore
@_spi(LoomBench) @_spi(LoomTools) import LoomUI

struct WheelStep {
    var delta = 0.0
    var phase: Int64 = 0
    var momentum: Int64 = 0
}

enum PresentFling: String {
    case inertia, touches

    var steps: [WheelStep] {
        self == .inertia ? Self.touch(moves: 10, peak: 90, coast: 156) : (0..<10).flatMap { _ in Self.touch(moves: 6, peak: 45, coast: 15) }
    }

    private static func touch(moves: Int, peak: Double, coast: Int) -> [WheelStep] {
        var steps = [WheelStep(phase: 128)]
        steps += (1...moves).map { WheelStep(delta: (peak * min(1, Double($0) / 4)).rounded(), phase: $0 == 1 ? 1 : 2) }
        steps.append(WheelStep(phase: 4))
        steps += (1...coast).map { WheelStep(delta: (peak * pow(0.984, Double($0))).rounded(), momentum: $0 == 1 ? 1 : $0 == coast ? 3 : 2) }
        return steps
    }
}

struct PresentRun: Codable {
    let screen: String
    let start: Double
    let end: Double
    let lateEvents: Int
    let travelled: Double
    let visible: Bool
    let presented: [Double]
}

struct PresentReport: Codable {
    let display: UInt32
    let builtIn: Bool
    let refreshRate: Int
    let lowPower: Bool
    let runs: [PresentRun]
}

private final class PresentLog {
    private let lock = NSLock()
    private var times: [Double] = []

    func add(_ time: Double) {
        lock.lock()
        times.append(time)
        lock.unlock()
    }

    func take() -> [Double] {
        lock.lock()
        defer { times = []; lock.unlock() }
        return times
    }
}

final class PresentBench {
    private static let screens = ["chat-fling-live": 1.0, "chatlist-live": -1]
    private let log = PresentLog()

    init() {
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        HostImages.prepare()
        StickerPlayer.prepare()
        LoomBenchDriver.onPresent = { [log] in log.add($0) }
    }

    func measure(_ fling: PresentFling, runs: Int) throws -> PresentReport {
        guard #available(macOS 12.0, *) else { throw LayoutBenchError.unavailable("the display refresh rate needs macOS 12") }
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let screen = NSScreen.screens.first(where: { ($0.deviceDescription[key] as? CGDirectDisplayID).map(CGDisplayIsBuiltin) == 1 }),
              let display = screen.deviceDescription[key] as? CGDirectDisplayID else { throw LayoutBenchError.unavailable("no built-in display is active") }
        guard screen.maximumFramesPerSecond == 120 else { throw LayoutBenchError.unavailable("the built-in display runs at \(screen.maximumFramesPerSecond) Hz, not 120") }
        FileHandle.standardError.write(Data("ready\n".utf8))
        _ = readLine()
        let records = try (0..<runs).flatMap { _ in try Self.screens.sorted { $0.key < $1.key }.map { try run($0.key, direction: $0.value, fling, on: screen) } }
        return PresentReport(display: display, builtIn: true, refreshRate: screen.maximumFramesPerSecond,
                             lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled, runs: records)
    }

    private func run(_ name: String, direction: Double, _ fling: PresentFling, on screen: NSScreen) throws -> PresentRun {
        let scenario = try Scenario.named(name)
        let document = try scenario.document()
        var data = SeededData(seed: scenario.seed)
        let area = screen.visibleFrame
        let size = CGSize(width: scenario.size.width, height: min(scenario.size.height, area.height - 40))
        let images = HostImages(), stickers = StickerPlayer()
        let window = NSWindow(contentRect: CGRect(x: area.midX - size.width / 2, y: area.minY + 20, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.level = .floating
        let view = LoomView(document: document, theme: .light, initialState: scenario.state(&data), frame: CGRect(origin: .zero, size: size), images: images,
                            layers: { stickers.layer(for: $0) }, trust: .app)
        stickers.attach(to: view)
        images.stickers = stickers
        window.contentView = view
        window.orderFrontRegardless()
        defer {
            window.contentView = nil
            window.close()
            pump(until: CACurrentMediaTime() + 0.05)
        }
        pump(until: CACurrentMediaTime() + 0.6)
        guard window.screen == screen else { throw LayoutBenchError.unavailable("the window is not on the built-in display") }
        let before = view.firstScroll()?.scrollOffset.y ?? 0
        _ = log.take()
        let steps = fling.steps
        let start = CACurrentMediaTime()
        var next = 0, late = 0
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        timer.schedule(deadline: .now(), repeating: Stage.period, leeway: .nanoseconds(0))
        timer.setEventHandler {
            let due = min(steps.count, Int((CACurrentMediaTime() - start) / Stage.period) + 1)
            late += max(0, due - next - 1)
            while next < due {
                self.send(steps[next], direction: direction, at: start + Double(next) * Stage.period, to: view)
                next += 1
            }
        }
        timer.resume()
        let end = start + Double(steps.count) * Stage.period
        pump(until: end)
        timer.cancel()
        let visible = window.occlusionState.contains(.visible)
        let travelled = abs((view.firstScroll()?.scrollOffset.y ?? 0) - before)
        pump(until: end + 0.15)
        return PresentRun(screen: name, start: start, end: end, lateEvents: late, travelled: travelled, visible: visible, presented: log.take())
    }

    private func send(_ step: WheelStep, direction: Double, at time: CFTimeInterval, to view: LoomView) {
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(step.delta * direction), wheel2: 0, wheel3: 0) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: step.phase)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: step.momentum)
        event.timestamp = CGEventTimestamp(time * 1e9)
        guard let wheel = NSEvent(cgEvent: event) else { return }
        view.scrollWheel(with: wheel, at: CGPoint(x: view.bounds.midX, y: view.bounds.midY))
    }

    private func pump(until deadline: CFTimeInterval) {
        while CACurrentMediaTime() < deadline {
            autoreleasepool {
                let date = Date(timeIntervalSinceNow: deadline - CACurrentMediaTime())
                if let event = NSApp.nextEvent(matching: .any, until: date, inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
            }
        }
    }
}
