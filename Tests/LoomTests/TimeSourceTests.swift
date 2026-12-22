import XCTest
@testable import LoomCore
import LoomCompiler

private final class ManualClock {
    final class Entry {
        let intervalMs: Double
        let aligned: Bool
        let fire: () -> Bool
        var cancelled = false
        init(intervalMs: Double, aligned: Bool, fire: @escaping () -> Bool) {
            self.intervalMs = intervalMs
            self.aligned = aligned
            self.fire = fire
        }
    }

    var entries: [Entry] = []

    func make(_ intervalMs: Double, _ aligned: Bool, _ fire: @escaping () -> Bool) -> () -> Void {
        let entry = Entry(intervalMs: intervalMs, aligned: aligned, fire: fire)
        entries.append(entry)
        return { entry.cancelled = true }
    }

    func tickUnaligned() {
        for entry in entries where !entry.cancelled && !entry.aligned {
            if !entry.fire() { entry.cancelled = true }
        }
    }
}

final class TimeSourceTests: XCTestCase {
    func testTickCountsToItsLimitAndStops() throws {
        let clock = ManualClock()
        LoomStandardLibrary.clockFactory = clock.make
        defer { LoomStandardLibrary.clockFactory = nil }
        let source = "import time\nstate t = -1 from time.tick(10, 3)\nstate now = 0 from time.now(1000)\nText(\"\\(t)\")"
        let doc = try LoomCompiler.compile(source, libraries: .standard, trust: .untrusted)
        var runtime: LoomRuntime? = LoomRuntime(document: doc, libraries: .standard, trust: .untrusted)
        runtime!.activateSources()
        XCTAssertEqual(runtime!.value(of: "t"), .int(0))
        let now = try XCTUnwrap(runtime!.value(of: "now")?.asDouble)
        XCTAssertEqual(now, Date().timeIntervalSince1970, accuracy: 2)
        for _ in 0..<3 { clock.tickUnaligned() }
        XCTAssertEqual(runtime!.value(of: "t"), .int(3))
        XCTAssertTrue(clock.entries.filter { !$0.aligned }.allSatisfy(\.cancelled))
        clock.tickUnaligned()
        XCTAssertEqual(runtime!.value(of: "t"), .int(3))
        weak let gone = runtime
        runtime = nil
        XCTAssertNil(gone)
        XCTAssertTrue(clock.entries.allSatisfy(\.cancelled))
    }

    #if canImport(Darwin)
    func testAlignedClockFiresWhenTheSystemClockChangesUntilCancelled() {
        var fired = 0
        let cancel = LoomStandardLibrary.clock(intervalMs: 3_600_000, aligned: true) {
            fired += 1
            return true
        }
        NotificationCenter.default.post(name: .NSSystemClockDidChange, object: nil)
        XCTAssertEqual(fired, 1)
        cancel()
        NotificationCenter.default.post(name: .NSSystemClockDidChange, object: nil)
        XCTAssertEqual(fired, 1)
    }
    #endif
}

final class SourceRestartTests: XCTestCase {
    final class Probe {
        var subscribed: [[Value]] = []
        var cancelled = 0
        var calls: [LoomCall] = []
        var emitters: [(Value) -> Void] = []
    }

    func libraries(_ probe: Probe) -> LoomLibraries {
        let l = LoomLibraries([LoomLibrary(name: "probe", summary: "test", functions: [
            LoomFunction("watch", ["a", "b"], optional: 1, kind: .source, summary: "test source"),
        ])])
        l.implementSource("probe.watch") { [unowned probe] args, call, emit in
            probe.subscribed.append(args)
            probe.calls.append(call)
            probe.emitters.append(emit)
            emit(.int(args.first?.asInt ?? -1))
            return { [weak probe] in probe?.cancelled += 1 }
        }
        return l.merged(with: .standard)
    }

    func runtime(_ source: String, _ probe: Probe) throws -> LoomRuntime {
        let libs = libraries(probe)
        let doc = try LoomCompiler.compile(source, libraries: libs, trust: .untrusted)
        let r = LoomRuntime(document: doc, libraries: libs, trust: .untrusted)
        r.activateSources()
        _ = r.flush()
        return r
    }

    func testArgumentChangeResubscribesAndUnchangedDoesNot() throws {
        let probe = Probe()
        let r = try runtime("import probe\nstate run = 0\nstate n = 1\nstate other = 0\nstate v = 0 from probe.watch(run, n > 5)\nText(\"\\(v) \\(other)\")", probe)
        XCTAssertEqual(probe.subscribed, [[.int(0), .bool(false)]])
        XCTAssertEqual(r.value(of: "v"), .int(0))
        r.set("other", .int(7))
        _ = r.flush()
        r.set("n", .int(2))
        _ = r.flush()
        XCTAssertEqual(probe.subscribed.count, 1, "an unrelated slot or an argument whose value didn't change never resubscribes")
        XCTAssertEqual(probe.cancelled, 0)
        r.set("run", .int(1))
        _ = r.flush()
        XCTAssertEqual(probe.subscribed, [[.int(0), .bool(false)], [.int(1), .bool(false)]])
        XCTAssertEqual(probe.cancelled, 1)
        XCTAssertEqual(r.value(of: "v"), .int(1), "the new subscription's first value lands in the same flush")
        XCTAssertEqual(probe.calls.last?.previous, [.int(0), .bool(false)])
        XCTAssertEqual(probe.calls.last?.current, .int(0))
        r.set("n", .int(9))
        _ = r.flush()
        XCTAssertEqual(probe.subscribed.count, 3)
        XCTAssertEqual(probe.cancelled, 2)
        XCTAssertEqual(r.activeSubscriptions, 1)
        r.stopSources()
        XCTAssertEqual(probe.cancelled, 3)
        XCTAssertEqual(r.activeSubscriptions, 0)
    }

    func testConstantArgumentsNeverRecheck() throws {
        let probe = Probe()
        let r = try runtime("import probe\nstate x = 0\nstate v = 0 from probe.watch(3)\nText(\"\\(v) \\(x)\")", probe)
        let evaluations = r.stats.evaluations
        for i in 1...50 {
            r.set("x", .int(i))
            _ = r.flush()
        }
        XCTAssertEqual(probe.subscribed.count, 1)
        XCTAssertEqual(r.stats.evaluations - evaluations, 50, "only the Text re-evaluates; source arguments without slots are never re-read")
    }

    func testResubscribedRuntimeIsReleased() throws {
        let probe = Probe()
        var r: LoomRuntime? = try runtime("import probe\nimport time\nstate run = 0\nstate v = 0 from probe.watch(run)\nstate t = 0 from time.tick(33, 0, run)\nText(\"\\(v) \\(t)\")", probe)
        for i in 1...5 {
            r!.set("run", .int(i))
            _ = r!.flush()
        }
        XCTAssertEqual(probe.subscribed.count, 6)
        XCTAssertEqual(probe.cancelled, 5)
        weak let gone = r
        r = nil
        XCTAssertNil(gone)
        XCTAssertEqual(probe.cancelled, 6)
        probe.emitters.forEach { $0(.int(42)) }
    }

    func testTickRestartsPausesAndResumes() throws {
        let clock = ManualClock()
        LoomStandardLibrary.clockFactory = clock.make
        defer { LoomStandardLibrary.clockFactory = nil }
        let doc = try LoomCompiler.compile("import time\nstate run = 0\nstate on = true\nstate t = 0 from time.tick(33, 0, run, on)\nText(\"\\(t)\")", libraries: .standard, trust: .untrusted)
        let r = LoomRuntime(document: doc, libraries: .standard, trust: .untrusted)
        r.activateSources()
        for _ in 0..<3 { clock.tickUnaligned() }
        _ = r.flush()
        let ran = try XCTUnwrap(r.value(of: "t")?.asInt)
        XCTAssertGreaterThan(ran, 2)
        r.set("on", .bool(false))
        _ = r.flush()
        let paused = try XCTUnwrap(r.value(of: "t")?.asInt)
        XCTAssertGreaterThanOrEqual(paused, ran)
        XCTAssertTrue(clock.entries.allSatisfy(\.cancelled), "a paused tick has no timer")
        clock.tickUnaligned()
        _ = r.flush()
        XCTAssertEqual(r.value(of: "t"), .int(paused), "a paused tick has no timer")
        r.set("on", .bool(true))
        _ = r.flush()
        XCTAssertEqual(r.value(of: "t"), .int(paused), "resuming continues from the current count")
        clock.tickUnaligned()
        _ = r.flush()
        XCTAssertGreaterThan(r.value(of: "t")?.asInt ?? 0, paused)
        r.set("run", .int(1))
        _ = r.flush()
        XCTAssertEqual(r.value(of: "t"), .int(0), "a new restart value starts again from 0")
        r.set("on", .bool(false))
        r.set("run", .int(2))
        _ = r.flush()
        XCTAssertEqual(r.value(of: "t"), .int(0))
        r.stopSources()
        XCTAssertTrue(clock.entries.allSatisfy(\.cancelled))
    }

    final class FrameHost: LoomRuntimeDelegate, LoomFrameDriver {
        var ticks: [(Double) -> Void] = []
        var maxFps: [Double] = []
        var cancelled = 0
        func loomRuntime(_ runtime: LoomRuntime, emitted name: String, args: [Value]) {}
        func loomRuntimeNeedsFlush(_ runtime: LoomRuntime) {}
        func loomFrames(maxFps: Double, _ tick: @escaping (Double) -> Void) -> () -> Void {
            self.maxFps.append(maxFps)
            ticks.append(tick)
            return { [weak self] in self?.cancelled += 1 }
        }
    }

    func testFrameSourceCountsVisibleTimeFromItsDriver() throws {
        let doc = try LoomCompiler.compile("import time\nstate run = 0\nstate on = true\nstate ms = 0 from time.frame(60, run, on)\nText(\"\\(ms)\")", libraries: .standard, trust: .untrusted)
        let host = FrameHost()
        let r = LoomRuntime(document: doc, libraries: .standard, trust: .untrusted)
        r.delegate = host
        r.activateSources()
        XCTAssertEqual(host.maxFps, [60])
        host.ticks[0](0)
        host.ticks[0](1.0 / 60)
        host.ticks[0](1.0 / 60)
        _ = r.flush()
        XCTAssertEqual(r.value(of: "ms"), .int(33))
        host.ticks[0](5)
        _ = r.flush()
        XCTAssertEqual(r.value(of: "ms"), .int(283), "a long gap counts as at most 250 ms")
        r.set("on", .bool(false))
        _ = r.flush()
        XCTAssertEqual(host.cancelled, 1)
        XCTAssertEqual(host.ticks.count, 1, "paused: no frame subscription")
        r.set("on", .bool(true))
        _ = r.flush()
        host.ticks[1](0.1)
        _ = r.flush()
        XCTAssertEqual(r.value(of: "ms"), .int(383))
        r.set("run", .int(1))
        _ = r.flush()
        XCTAssertEqual(r.value(of: "ms"), .int(0))
        XCTAssertEqual(host.cancelled, 2)
        r.stopSources()
        XCTAssertEqual(host.cancelled, 3)
    }

    func testExactFrameSourceKeepsFractionalMilliseconds() throws {
        let doc = try LoomCompiler.compile("import time\nstate ms = 0 from time.frame(0, 0, true, true)\nText(\"\\(ms)\")", libraries: .standard, trust: .untrusted)
        let host = FrameHost()
        let r = LoomRuntime(document: doc, libraries: .standard, trust: .untrusted)
        r.delegate = host
        r.activateSources()
        host.ticks[0](1.0 / 120)
        host.ticks[0](1.0 / 120)
        _ = r.flush()
        XCTAssertEqual(r.value(of: "ms")?.asDouble ?? 0, 2000.0 / 120, accuracy: 1e-9)
        r.stopSources()
    }

    func testFrameSourceWithoutDriverStaysIdle() throws {
        let doc = try LoomCompiler.compile("import time\nstate ms = 5 from time.frame()\nText(\"\\(ms)\")", libraries: .standard, trust: .untrusted)
        let r = LoomRuntime(document: doc, libraries: .standard, trust: .untrusted)
        r.activateSources()
        XCTAssertEqual(r.value(of: "ms"), .int(0))
        r.stopSources()
    }
}
