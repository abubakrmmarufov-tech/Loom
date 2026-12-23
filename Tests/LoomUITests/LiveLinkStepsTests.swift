import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

@MainActor final class LiveLinkStepsTests: XCTestCase {
    private struct Frame {
        var timestamp: Double
        var target: Double
        var refresh = 0.00625
    }

    private struct Tally {
        var frames = 0
        var boundary = 0
        var linkMatches = 0
        var targetMatches = 0
        var boundaryTargetMatches = 0
    }

    private let frames = LoomScreenFrames.shared
    private var host = 0.0
    private var log: [Frame] = []
    private var saved: (Bool, () -> Bool, Bool, () -> CFTimeInterval) = (false, { false }, true, CACurrentMediaTime)

    override func setUp() async throws {
        saved = (LoomMetalGlass.enabled, LoomMetalGlass.reduceTransparency, frames.isForeground, frames.hostTime)
        LoomMetalGlass.enabled = true
        LoomMetalGlass.reduceTransparency = { false }
        frames.isForeground = false
        frames.hostTime = { [unowned self] in self.host }
        log = []
    }

    override func tearDown() async throws {
        LoomMetalGlass.enabled = saved.0
        LoomMetalGlass.reduceTransparency = saved.1
        frames.hostTime = saved.3
        frames.isForeground = saved.2
    }

    private func recorded() throws -> [Frame] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/display-link-160hz.json")
        return try JSONDecoder().decode([[Double]].self, from: Data(contentsOf: url)).map { Frame(timestamp: $0[0], target: $0[1]) }
    }

    private func synthetic(from start: Double, rate: Double, count: Int, refresh: Double? = nil) -> [Frame] {
        let first = (start * 24e6).rounded()
        return (0..<count).map { i in
            let t = (first + (Double(i) * 24e6 / rate).rounded()) * (1 / 24e6)
            return Frame(timestamp: t, target: t + 1 / rate, refresh: refresh ?? 1 / rate)
        }
    }

    private func deliver(_ f: Frame) {
        host = f.timestamp + 0.00005
        log.append(f)
        frames.deliver(timestamp: f.timestamp, target: f.target, refresh: f.refresh)
    }

    private func updateFrame(after receipt: Double, _ n: Int) throws -> Frame {
        let vsync = try XCTUnwrap(log.last).refresh
        let first = try XCTUnwrap(log.first { $0.timestamp >= receipt - 0.001 && $0.target - $0.timestamp < 1.5 * $0.refresh })
        let wanted = first.target + Double(n) * vsync
        return try XCTUnwrap(log.first { $0.target > wanted - vsync / 2 })
    }

    private func steps(_ spring: MetalGlassSpring, remaining: Double) -> Int? {
        let misses = (0..<400).map { n in (n, abs(abs(spring.evaluate(d0: 1, v0: 0, tau: (Double(n) + 0.5) / 300).d) - remaining)) }.sorted { $0.1 < $1.1 }
        return misses[0].1 < 0.05 * misses[1].1 ? misses[0].0 : nil
    }

    private func score(_ observed: [(Frame, Double)], start: Frame, spring: MetalGlassSpring, line: UInt = #line) throws -> Tally {
        var tally = Tally()
        for (f, remaining) in observed where f.target > start.target && remaining > 1e-4 {
            let link = (f.timestamp - start.timestamp) * 300
            let got = try XCTUnwrap(steps(spring, remaining: remaining), "no step gives \(remaining)", line: line)
            let onLink = got == Int(link.rounded(.down)), onTarget = got == Int(((f.target - start.target) * 300).rounded(.down))
            let boundary = abs(link - link.rounded()) < 0.001
            tally.frames += 1
            tally.linkMatches += onLink ? 1 : 0
            tally.targetMatches += onTarget ? 1 : 0
            tally.boundary += boundary ? 1 : 0
            tally.boundaryTargetMatches += boundary && onTarget ? 1 : 0
            XCTAssertEqual(got, Int(link.rounded(.down)), "at +\(link) steps", line: line)
        }
        XCTAssertGreaterThan(tally.frames, 20, line: line)
        return tally
    }

    private func segments() throws -> (LoomGlassSegmentedControl, SegmentsLayer, LoomView, NSWindow) {
        let source = """
        ZStack(alignment: .topLeading) {
            Rect().fill("#FFFFFF").frame(width: 420, height: 160)
            Segments(titles: ["One", "Two", "Three"], selected: 0, glassSize: "xl").offset(x: 100, y: 40).id("seg")
        }.frame(width: 420, height: 160)
        """
        let (view, window) = try mount(source)
        let layer = try XCTUnwrap(view.element(id: "seg")?.renderObject as? SegmentsLayer)
        return (try XCTUnwrap(layer.native), layer, view, window)
    }

    private func mount(_ source: String) throws -> (LoomView, NSWindow) {
        guard LoomShaders.isAvailable, #available(macOS 10.14, *), LoomMetalGlassPipelines.shared != nil else { throw XCTSkip("Metal glass pipelines unavailable") }
        let view = LoomView(document: try LoomCompiler.compile(source), theme: LoomTheme.light, frame: NSRect(x: 0, y: 0, width: 420, height: 160))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.updateNow()
        return (view, window)
    }

    private func point(_ c: LoomGlassSegmentedControl, _ i: Int) -> CGPoint { CGPoint(x: c.layout.pillFrames[i].midX, y: 18) }

    private func play(_ c: LoomGlassSegmentedControl, _ list: ArraySlice<Frame>, read: (MetalGlassSegmentedLens.State) -> Double) -> [(Frame, Double)] {
        list.map { f in
            deliver(f)
            return (f, read(c.model.state(at: c.modelTime())))
        }
    }

    func testPressAndReleaseCountLinkStepsOnEveryPhase() throws {
        let recording = try recorded()
        var total = Tally()
        for phase in 0..<8 {
            let (c, seg, _, window) = try segments()
            defer { window.close() }
            log = []
            let k = 6 + phase
            recording[0...k].forEach(deliver)
            host = recording[k].timestamp + 0.0006
            let down = host
            seg.press(at: point(c, 1))
            let lift = play(c, recording[(k + 1)...(k + 180)]) { 1 - $0.p }
            host = recording[k + 180].timestamp + 0.0006
            let up = host
            XCTAssertEqual(seg.release(at: point(c, 1))?.index, 1)
            let drop = play(c, recording[(k + 181)...(k + 330)]) { $0.p }
            for t in [try score(lift, start: updateFrame(after: down, 2), spring: .move), try score(drop.filter { $0.1 < 1 }, start: updateFrame(after: up, 2), spring: .drop)] {
                total.frames += t.frames
                total.boundary += t.boundary
                total.linkMatches += t.linkMatches
                total.targetMatches += t.targetMatches
                total.boundaryTargetMatches += t.boundaryTargetMatches
            }
        }
        XCTAssertEqual(total.linkMatches, total.frames)
        XCTAssertGreaterThan(total.boundary, 40)
        XCTAssertLessThan(total.boundaryTargetMatches, total.boundary)
        print("live link steps: \(total)")
    }

    func testFirstPressAfterIdleStartsOnTheNewLinksFrames() throws {
        let recording = try recorded()
        for (gap, warmup) in [(5.0, 1), (7.3, 1), (31.0, 4)] {
            let (c, seg, _, window) = try segments()
            defer { window.close() }
            log = []
            let old = synthetic(from: recording[0].timestamp - gap - 0.0021, rate: 160, count: 12)
            old.forEach(deliver)
            log = []
            host = recording[0].timestamp - 0.004
            let down = host
            seg.press(at: point(c, 0))
            let lift = play(c, recording[(warmup - 1)..<(warmup + 150)]) { 1 - $0.p }
            let vsync = recording[0].target
            let start = try XCTUnwrap(log.first { $0.target > vsync + 2 * 0.00625 - 0.003 })
            XCTAssertGreaterThan(start.target, down)
            XCTAssertEqual(c.model.pressTxTime, start.target)
            _ = try score(lift, start: start, spring: .lift)
        }
    }

    func testFirstEventOfAProcessResolvesOnceALinkRuns() throws {
        let recording = try recorded()
        let lens = MetalGlassSegmentedLens(layout: LoomGlassSegmentedText.layout(["One", "Two"], size: .extraLarge))
        lens.mouseDown(x: 20, y: 18, time: recording[4].timestamp + 0.0006)
        var grid = MetalGlassSegmentedLens.FrameGrid(origin: recording[5].target, period: 0.00625)
        for f in recording[5...40] {
            grid.noteFrame(target: f.target, timestamp: f.timestamp, period: 0.00625)
            lens.frameGrid = grid
            _ = lens.state(at: f.target)
        }
        XCTAssertEqual(lens.pressTxTime, recording[6].target)
    }

    func testHoverAfterIdleShowsOnTheFirstNewFrame() throws {
        for phase in 0..<8 {
            let (c, _, _, window) = try segments()
            defer { window.close() }
            log = []
            let before = synthetic(from: 100, rate: 160, count: 20)
            before.forEach(deliver)
            let idle = before[19].timestamp + 1 + Double(phase) * 0.00078125
            host = idle - 0.003
            c.hover(at: point(c, 0))
            let shown = play(c, synthetic(from: idle, rate: 160, count: 6)[...]) { Double($0.pillLayers) }.map { $0.1 }
            XCTAssertEqual(shown, [2, 2, 2, 2, 2, 2], "phase \(phase)")
            host = log[log.count - 1].timestamp + 0.0006
            c.hover(at: nil)
            let gone = play(c, synthetic(from: idle + 6.0 / 160, rate: 160, count: 3)[...]) { Double($0.pillLayers) }.map { $0.1 }
            XCTAssertEqual(gone.last, 1)
        }
    }

    func testADragUpdatesTheStretchOncePerDeliveredFrame() throws {
        func widest(_ list: [Frame]) throws -> [Double] {
            let (c, seg, _, window) = try segments()
            defer { window.close() }
            log = []
            list[0..<10].forEach(deliver)
            seg.press(at: point(c, 0))
            list[10..<80].forEach(deliver)
            var out: [Double] = []
            for (i, f) in list[80...].enumerated() {
                if i < 20 { seg.drag(to: CGPoint(x: 24.5 + (f.timestamp - list[80].timestamp) * 600, y: 18)) }
                deliver(f)
                out.append(Double(c.model.state(at: c.modelTime()).lensScale.width))
            }
            return out
        }
        let all = synthetic(from: 200, rate: 160, count: 120)
        let full = try widest(all)
        XCTAssertGreaterThan(try XCTUnwrap(full.max()), 1.03)
        XCTAssertLessThan(try XCTUnwrap(full.min()), 0.98)
        var thinned = all
        thinned.remove(at: 90)
        XCTAssertNotEqual(try widest(thinned).last, full.last)
    }

    func testPressUnderAThrottledLinkUsesTheDisplaysPeriod() throws {
        let recording = try recorded()
        let (c, seg, _, window) = try segments()
        defer { window.close() }
        for i in stride(from: 0, through: 9, by: 3) {
            deliver(Frame(timestamp: recording[i].timestamp, target: recording[i + 2].target))
        }
        XCTAssertEqual(frames.vsyncPeriod, 0.00625)
        host = recording[9].timestamp + 0.0085
        seg.press(at: point(c, 1))
        let lift = play(c, recording[11...160]) { 1 - $0.p }
        XCTAssertEqual(c.model.pressTxTime, recording[13].target)
        _ = try score(lift, start: recording[13], spring: .move)
    }

    func testStepsStayOnTheLinkAcrossAPeriodChange() throws {
        for (before, after) in [(160.0, 60.0), (60, 160), (120, 60), (60, 120)] {
            let (c, seg, _, window) = try segments()
            defer { window.close() }
            log = []
            let first = synthetic(from: 628_300, rate: before, count: 14)
            first.forEach(deliver)
            host = first[13].timestamp + 0.0006
            let down = host
            seg.press(at: point(c, 2))
            var frames = synthetic(from: first[13].target, rate: before, count: 9)
            frames += synthetic(from: frames[8].target + 0.0013, rate: after, count: 90)
            let lift = play(c, frames[...]) { 1 - $0.p }
            XCTAssertEqual(self.frames.vsyncPeriod, 1 / after)
            let start = try XCTUnwrap(log.first { $0.timestamp >= down - 0.001 }).target + 2 / before
            let frame = try XCTUnwrap(log.first { abs($0.target - start) < 1e-4 })
            _ = try score(lift, start: frame, spring: .move)
        }
    }

    func testASkippedStartFrameMovesTheStartToTheNextCallback() throws {
        let recording = try recorded()
        let (c, seg, _, window) = try segments()
        defer { window.close() }
        recording[0...8].forEach(deliver)
        host = recording[8].timestamp + 0.0006
        seg.press(at: point(c, 1))
        let lift = play(c, recording[9...9] + recording[13...160]) { 1 - $0.p }
        XCTAssertEqual(c.model.pressTxTime, recording[13].target)
        _ = try score(lift, start: recording[13], spring: .move)
    }

    func testALostFrameAfterTheReleaseIsCountedOnce() throws {
        let recording = try recorded()
        for lost in [[], [202]] {
            let (c, seg, _, window) = try segments()
            defer { window.close() }
            log = []
            recording[0...8].forEach(deliver)
            host = recording[8].timestamp + 0.0006
            seg.press(at: point(c, 0))
            _ = play(c, recording[9...200]) { $0.p }
            host = recording[200].timestamp + 0.0015
            _ = seg.release(at: point(c, 0))
            let kept = (201...230).filter { !lost.contains($0) }
            let drop = play(c, kept.map { recording[$0] }[...]) { $0.p }
            let first = try XCTUnwrap(drop.first { $0.1 < 0.995 })
            XCTAssertEqual(first.0.target, recording[204].target, "lost \(lost)")
        }
    }

    func testCancelAndAnimatedSelectionStartOnFrames() throws {
        let recording = try recorded()
        let (c, seg, _, window) = try segments()
        defer { window.close() }
        recording[0...8].forEach(deliver)
        host = recording[8].timestamp + 0.0006
        seg.press(at: point(c, 0))
        _ = play(c, recording[9...170]) { $0.p }
        host = recording[170].timestamp + 0.003
        c.cancel()
        let drop = play(c, recording[171...300]) { $0.p }
        _ = try score(drop.filter { $0.1 < 1 }, start: recording[171], spring: .drop)
        host = recording[300].timestamp + 0.003
        let from = c.layout.pillFrames[0].minX, to = c.layout.pillFrames[2].minX
        c.select(2, animated: true)
        let slide = play(c, recording[301...400]) { Double((to - $0.rect.minX) / (to - from)) }
        _ = try score(slide.filter { $0.1 > 0.02 && $0.1 < 1 }, start: recording[302], spring: .move)
    }

    func testInteractivePressStepsOnTheDisplayedFrames() throws {
        let recording = try recorded()
        for idle in [false, true] {
            let (view, window) = try mount("""
            ZStack(alignment: .topLeading) {
                Rect().fill("#808080").frame(width: 420, height: 160)
                ZStack {}.frame(width: 200, height: 60).glass(radius: 30, interactive: true).onTap {}.offset(x: 100, y: 50).id("press")
            }.frame(width: 420, height: 160)
            """)
            defer { window.close() }
            let l = try XCTUnwrap(view.element(id: "press")?.renderObject as? LoomLayer)
            let m = try XCTUnwrap(l.surface?.metalGlass)
            if idle {
                synthetic(from: recording[8].timestamp - 9.0017, rate: 160, count: 4).forEach(deliver)
                host = recording[9].timestamp - 0.004
            } else {
                recording[0...8].forEach(deliver)
                host = recording[8].timestamp + 0.003
            }
            view.renderer.metalPress(l, local: CGPoint(x: 100, y: 30), tracking: true)
            let spring = MetalGlassSpring.flex(width: 200), depth = 2.25 / 200
            var checked = 0
            for i in 9...70 {
                deliver(recording[i])
                view.renderer.tickMetalPress(m, layer: l)
                let shown = recording[i + 1]
                guard shown.target > recording[11].target, let st = m.pressState else { continue }
                let n = Int(((shown.target - recording[10].target) * 300 + 0.001).rounded(.down)) + 10
                let expected = 1 + depth + spring.evaluate(d0: -depth, v0: 0, tau: (Double(n) + 0.5) / 300).d
                guard abs(st.scale - 1 - depth) > depth * 0.02 else { continue }
                XCTAssertEqual(st.scale, expected, accuracy: 1e-9, "idle \(idle) frame \(i)")
                checked += 1
            }
            XCTAssertGreaterThan(checked, 15)
        }
    }

    func testTheLensBehindPlainControlsCountsLinkSteps() throws {
        let recording = try recorded()
        for idle in [false, true] {
            let host = CALayer()
            let lens = LoomMetalLens(in: host)
            defer { lens.remove() }
            if idle {
                synthetic(from: recording[8].timestamp - 9.0017, rate: 160, count: 4).forEach(deliver)
                self.host = recording[9].timestamp - 0.004
            } else {
                recording[0...8].forEach(deliver)
                self.host = recording[8].timestamp + 0.003
            }
            let frame = CGRect(x: 10, y: 10, width: 60, height: 30)
            lens.update(frame: frame, progress: 0, scale: 2, restingTint: nil, animation: .immediate)
            lens.update(frame: frame, progress: 1, scale: 2, restingTint: nil, animation: .spring(duration: 0.3))
            var seen: [(Frame, Double)] = []
            for f in recording[9...150] {
                deliver(f)
                seen.append((f, 1 - Double(lens.progress)))
            }
            _ = try score(seen, start: recording[9], spring: .lift)
        }
    }

    func testTheTimerFallbackKeepsTheFixedLatencies() throws {
        let recording = try recorded()
        let (c, seg, _, window) = try segments()
        defer { window.close() }
        let lens = LoomMetalLens(in: CALayer())
        defer { lens.remove() }
        recording[0...8].forEach(deliver)
        host = recording[8].timestamp + 0.01
        frames.timerStep()
        XCTAssertNil(frames.frameGrid)
        XCTAssertEqual(c.modelTime(), host)
        XCTAssertNil(c.model.frameGrid)
        let down = host
        seg.press(at: point(c, 1))
        lens.update(frame: CGRect(x: 0, y: 0, width: 60, height: 30), progress: 0, scale: 2, restingTint: nil, animation: .immediate)
        lens.update(frame: CGRect(x: 0, y: 0, width: 60, height: 30), progress: 1, scale: 2, restingTint: nil, animation: .spring(duration: 0.3))
        var last: CGFloat = 0
        for i in 1...60 {
            host = down + Double(i) / 60
            frames.timerStep()
            XCTAssertGreaterThanOrEqual(lens.progress, last)
            last = lens.progress
        }
        XCTAssertEqual(c.model.pressTxTime, down + c.model.latency.press)
        XCTAssertEqual(c.model.state(at: c.modelTime()).p, 1, accuracy: 1e-3)
        XCTAssertEqual(last, 1, accuracy: 1e-3)
    }

    func testTheToolClockWinsOverTheScreenFrames() throws {
        let recording = try recorded()
        let (c, _, _, window) = try segments()
        defer { window.close() }
        recording[0...8].forEach(deliver)
        XCTAssertEqual(c.modelTime(), recording[8].target)
        LoomMetalGlass.clock = { 42 }
        defer { LoomMetalGlass.clock = nil }
        XCTAssertEqual(c.modelTime(), 42)
        XCTAssertEqual(c.input.receiptTime(), 42)
        XCTAssertNil(c.model.frameGrid)
    }

    func testARepeatedOrEarlierTargetReplacesTheHistoryAndItStaysBounded() {
        var grid = MetalGlassSegmentedLens.FrameGrid(origin: 1, period: 0.01)
        grid.noteFrame(target: 1.03, timestamp: 1, period: 0.01)
        grid.noteFrame(target: 1.03, timestamp: 1.02, period: 0.01)
        XCTAssertEqual(grid.linkTimes, [1.02])
        grid.noteFrame(target: 1.02, timestamp: 1.01, period: 0.01)
        XCTAssertEqual(grid.known, [1.02])
        for i in 0..<2000 { grid.noteFrame(target: 2 + Double(i) * 0.01, timestamp: 1.99 + Double(i) * 0.01, period: 0.01) }
        XCTAssertEqual(grid.known.count, 512)
        XCTAssertEqual(grid.linkTimes.count, 512)
    }
}
