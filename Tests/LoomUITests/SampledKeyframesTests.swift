import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@_spi(LoomTools) @testable import LoomUI

@MainActor
final class SampledKeyframesTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() {
        windows.forEach { $0.close() }
        windows = []
        TextLayer.reducesMotion = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        super.tearDown()
    }

    private func make(_ source: String, trust: LoomTrust = .app) throws -> (LoomView, LoomTestAnimationClock) {
        let doc = try Document(data: LoomCompiler.compile(source).encoded())
        let view = LoomView(document: doc, theme: .light, frame: NSRect(x: 0, y: 0, width: 300, height: 120), trust: trust, rendersInitially: false)
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        view.adoptBacking(of: window)
        window.contentView = view
        windows.append(window)
        let clock = try XCTUnwrap(LoomTestAnimationClock(view: view, framesPerSecond: 100))
        view.updateNow()
        return (view, clock)
    }

    private func layer(_ view: LoomView, _ id: String) throws -> LoomLayer {
        try XCTUnwrap(view.element(id: id)?.renderObject as? LoomLayer)
    }

    private func pair(_ tracks: String, sampled: Bool = true) -> String {
        """
        ZStack(alignment: .topLeading) {
            Text("").font(size: 20).frame(width: 40, height: 30).offset(x: 10, y: 20).opacity(0).keyframes(\(tracks), sampled: \(sampled)).id("s")
            Text("").font(size: 20).frame(width: 40, height: 30).offset(x: 10, y: 20).opacity(0).keyframes(\(tracks)).id("c")
        }
        """
    }

    private let rain = "text: [\"\", \"A\", \"B\", \"B\", \"C\", \"\"], y: [20, 4, 9, 30, 12, 20], opacity: [0, 0.2, 1, 0.6, 0.3, 0], times: [0, 0.1, 0.3, 0.55, 0.8, 1], duration: 0.5, curve: \"linear\", since: 1"

    func testSampledTracksShowWhatCoreAnimationShowsWithoutAnimations() throws {
        let (view, clock) = try make(pair(rain))
        let sampled = try layer(view, "s"), animated = try layer(view, "c")
        XCTAssertFalse(sampled.animationKeys()?.contains { $0.hasPrefix("loom.kf.") } ?? false)
        XCTAssertNotNil(animated.animation(forKey: "loom.kf.y"))
        for frame in 1 ... 60 {
            clock.advance()
            let shown = try XCTUnwrap(animated.presentation())
            XCTAssertEqual(sampled.opacity, shown.opacity, accuracy: 1e-5, "opacity at \(frame)")
            let y = (sampled.value(forKeyPath: "transform.translation.y") as? NSNumber)?.doubleValue ?? .nan
            let expected = (shown.value(forKeyPath: "transform.translation.y") as? NSNumber)?.doubleValue ?? .nan
            XCTAssertEqual(y, expected, accuracy: 1e-4, "y at \(frame)")
            if frame < 50 { XCTAssertTrue((sampled.contents as AnyObject?) === (shown.contents as AnyObject?), "frame at \(frame)") }
        }
        XCTAssertNil(sampled.sampledTrack)
        XCTAssertEqual(sampled.opacity, 0)
        XCTAssertEqual((sampled.value(forKeyPath: "transform.translation.y") as? NSNumber)?.doubleValue ?? 0, 20, accuracy: 1e-9)
        XCTAssertEqual(view.renderer.sampled.count, 0)
        XCTAssertFalse(view.renderer.sampled.running)
    }

    func testRetimingASampledTrackRestartsItFromTheNewClock() throws {
        let source = """
        state d = 2
        on cut { d = 0.2 }
        ZStack(alignment: .topLeading) {
            Rect().frame(width: 10, height: 10).opacity(0).keyframes(opacity: [0, 1], duration: d, curve: "linear", since: 1, sampled: true).id("s")
            Rect().frame(width: 10, height: 10).opacity(0).keyframes(opacity: [0, 1], duration: d, curve: "linear", since: 1).id("c")
        }
        """
        let (view, clock) = try make(source)
        for _ in 0 ..< 10 { clock.advance() }
        let sampled = try layer(view, "s"), animated = try layer(view, "c")
        XCTAssertEqual(sampled.opacity, animated.presentation()?.opacity ?? -1, accuracy: 1e-5)
        XCTAssertTrue(view.handle("cut"))
        view.updateNow()
        for _ in 0 ..< 10 {
            clock.advance()
            XCTAssertEqual(sampled.opacity, animated.presentation()?.opacity ?? -1, accuracy: 1e-5)
        }
        for _ in 0 ..< 20 { clock.advance() }
        XCTAssertEqual(view.renderer.sampled.count, 0)
    }

    func testDocumentsWithoutSampledTracksNeverSubscribe() throws {
        let (view, clock) = try make(pair(rain, sampled: false))
        for _ in 0 ..< 5 { clock.advance() }
        XCTAssertEqual(view.renderer.sampled.count, 0)
        XCTAssertFalse(view.renderer.sampled.running)
        XCTAssertNotNil(try layer(view, "s").animation(forKey: "loom.kf.y"))
    }

    func testUntrustedViewsKeepCoreAnimationBecauseTheirFramesAreCapped() throws {
        let (view, _) = try make(pair(rain), trust: .untrusted)
        XCTAssertNotNil(try layer(view, "s").animation(forKey: "loom.kf.y"))
        XCTAssertEqual(view.renderer.sampled.count, 0)
    }

    func testReduceMotionLeavesTheTextToItsModelAndSamplesTheRest() throws {
        TextLayer.reducesMotion = { true }
        let (view, clock) = try make(pair(rain))
        let sampled = try layer(view, "s")
        for _ in 0 ..< 20 {
            clock.advance()
            XCTAssertFalse((sampled as? TextLayer)?.sampledContents ?? true)
        }
        XCTAssertNil(sampled.animation(forKey: "loom.kf.text"))
    }

    func testARepaintDuringTheTrackKeepsTheSampledValues() throws {
        let source = """
        state tint = "red"
        on paint { tint = "blue" }
        ZStack(alignment: .topLeading) {
            Rect().fill(tint).frame(width: 10, height: 10).opacity(0).keyframes(opacity: [0, 1], duration: 1, curve: "linear", since: 1, sampled: true).id("s")
        }
        """
        let (view, clock) = try make(source)
        for _ in 0 ..< 30 { clock.advance() }
        let sampled = try layer(view, "s")
        let before = sampled.opacity
        XCTAssertGreaterThan(before, 0.2)
        XCTAssertTrue(view.handle("paint"))
        view.updateNow()
        XCTAssertEqual(sampled.opacity, before, accuracy: 1e-5)
    }

    func testSoftwareSnapshotsKeepTheCoreAnimationPath() throws {
        try LoomView.withSoftwareSnapshot {
            let (view, _) = try make(pair(rain))
            XCTAssertNotNil(try layer(view, "s").animation(forKey: "loom.kf.y"))
            XCTAssertEqual(view.renderer.sampled.count, 0)
        }
    }
    func testKeyframesThatShareTheirFirstTimeStartAtTheLastOfThem() throws {
        let source = """
        ZStack(alignment: .topLeading) {
            Rect().frame(width: 10, height: 10).opacity(0).keyframes(opacity: [0, 0, 1, 1], times: [0, 0, 0, 1], duration: 1, curve: "linear", since: 1, sampled: true).id("s")
            Rect().frame(width: 10, height: 10).opacity(0).keyframes(opacity: [0, 0, 1, 1], times: [0, 0, 0, 1], duration: 1, curve: "linear", since: 1).id("c")
        }
        """
        let (view, clock) = try make(source)
        let sampled = try layer(view, "s"), animated = try layer(view, "c")
        XCTAssertEqual(sampled.opacity, animated.presentation()?.opacity ?? -1, accuracy: 1e-5)
        clock.advance()
        XCTAssertEqual(sampled.opacity, animated.presentation()?.opacity ?? -1, accuracy: 1e-5)
    }
    private static func unsmooth(_ y: Double) -> Double {
        if y <= 0 { return 0 }
        if y >= 1 { return 1 }
        let k = 1 - 2 * y
        return 0.5 - sin(atan2(k, (1 - k * k).squareRoot()) / 3)
    }

    func testATimelineRemapsItsSampledDescendantsWithoutTouchingTheirKeyframes() throws {
        let keys = [0, 0.1, 0.3, 0.45, 0.7, 1.0]
        let mapped = keys.map { Self.unsmooth(($0 * 2 - 0.5) / 1.5) }
        let numbers: ([Double]) -> String = { "[" + $0.map { String($0) }.joined(separator: ", ") + "]" }
        let source = """
        state cut = false
        on finish { cut = true }
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                Rect().frame(width: 10, height: 10).opacity(0).keyframes(opacity: [0, 0.3, 1, 0.2, 0.9, 1], y: [0, 4, 8, 2, 6, 0], times: \(numbers(keys)), duration: 2, curve: "linear", since: 1, sampled: true).id("s")
            }.frame(width: 100, height: 100).keyframes(sampled: true, timeline: cut ? ["since": 1, "from": 0.5, "to": 2, "duration": 0.2, "curve": [0.333333, 0, 0.666667, 1]] : ["since": 1, "from": 0, "to": 2, "duration": 2]).id("clock")
            if !cut {
                Rect().frame(width: 10, height: 10).opacity(0).keyframes(opacity: [0, 0.3, 1, 0.2, 0.9, 1], y: [0, 4, 8, 2, 6, 0], times: \(numbers(keys)), duration: 2, curve: "linear", since: 1).id("c")
            } else {
                Rect().frame(width: 10, height: 10).opacity(0).keyframes(opacity: [0, 0.3, 1, 0.2, 0.9, 1], y: [0, 4, 8, 2, 6, 0], times: \(numbers(mapped)), duration: 0.2, curve: "linear", since: 1).id("f")
            }
        }
        """
        let (view, clock) = try make(source)
        let sampled = try layer(view, "s")
        for frame in 1 ... 40 {
            clock.advance()
            let shown = try XCTUnwrap(try layer(view, "c").presentation())
            XCTAssertEqual(sampled.opacity, shown.opacity, accuracy: 1e-5, "running \(frame)")
        }
        let keyframes = sampled.keyframes
        XCTAssertTrue(view.handle("finish"))
        view.updateNow()
        XCTAssertEqual(sampled.keyframes, keyframes)
        let reference = try layer(view, "f")
        XCTAssertEqual(sampled.opacity, 0.3, accuracy: 1e-5, "the cut shows the last key at or before the cut at once")
        for frame in 1 ... 25 {
            clock.advance()
            if sampled.sampledTrack == nil { break }
            let shown = try XCTUnwrap(reference.presentation())
            XCTAssertEqual(sampled.opacity, shown.opacity, accuracy: 1e-5, "finishing \(frame)")
            let y = (sampled.value(forKeyPath: "transform.translation.y") as? NSNumber)?.doubleValue ?? .nan
            XCTAssertEqual(y, (shown.value(forKeyPath: "transform.translation.y") as? NSNumber)?.doubleValue ?? .nan, accuracy: 1e-4, "finishing y \(frame)")
        }
        for _ in 0 ..< 30 { clock.advance() }
        XCTAssertEqual(view.renderer.sampled.count, 0)
        XCTAssertEqual(sampled.opacity, 0)
    }
    func testCopiesDrawWhatSeparateCopyElementsDrew() throws {
        let keys = [0, 0.2, 0.5, 0.8, 1.0], ys = [10.0, 4, 6, 9, 10], spacing = [0.0, 6, 4, 2, 0], counts = [0.0, 4, 3, 2, 0], alpha = [0.0, 1, 0.8, 0.5, 0]
        let weights: [[Double]] = [[0.8], [0.8], [0.8, 0], [0.8, 0.9, 0], [0.8, 1.1, 0.3, 0]]
        let texts = "[\"\", \"A\", \"B\", \"C\", \"\"]"
        let list: ([Double]) -> String = { "[" + $0.map { String($0) }.joined(separator: ", ") + "]" }
        func copy(_ i: Int) -> (y: [Double], opacity: [Double]) {
            (keys.indices.map { j in
                let n = Int(counts[j])
                return ys[j] - (n > 1 ? spacing[j] * min(1, Double(i) / Double(n - 1)) : 0)
            }, keys.indices.map { j in
                let n = Int(counts[j])
                return n > i && n < weights.count && i < weights[n].count ? alpha[j] * weights[n][i] : 0
            })
        }
        let references = (1 ... 2).map { i in
            "Text(\"\").font(size: 20).color(.secondary).frame(width: 40, height: 30).offset(y: 10).opacity(0).keyframes(text: \(texts), y: \(list(copy(i).y)), opacity: \(list(copy(i).opacity)), times: \(list(keys)), duration: 1, curve: \"linear\", since: 1, sampled: true).id(\"c\(i)\")"
        }.joined(separator: "\n")
        let source = """
        ZStack(alignment: .topLeading) {
            Text("").font(size: 20).frame(width: 40, height: 30).offset(y: 10).opacity(0).keyframes(text: \(texts), y: \(list(ys)), opacity: \(list(alpha.map { $0 * 0.8 })), times: \(list(keys)), duration: 1, curve: "linear", since: 1, sampled: true,
                copies: ["count": 3, "spacing": \(list(spacing)), "counts": \(list(counts)), "alpha": \(list(alpha)), "weights": [[0.8], [0.8], [0.8, 0], [0.8, 0.9, 0], [0.8, 1.1, 0.3, 0]], "color": "secondary"]).id("g")
            Text("").font(size: 20).frame(width: 40, height: 30).offset(y: 10).opacity(0).keyframes(text: \(texts), y: \(list(ys)), opacity: \(list(alpha.map { $0 * 0.8 })), times: \(list(keys)), duration: 1, curve: "linear", since: 1, sampled: true).id("c0")
            \(references)
        }
        """
        let (view, clock) = try make(source)
        let group = try layer(view, "g")
        let parts = try XCTUnwrap(group.sublayers?.filter { !($0 is LoomLayer) })
        XCTAssertEqual(parts.count, 3)
        func translation(_ l: CALayer) -> Double { (l.value(forKeyPath: "transform.translation.y") as? NSNumber)?.doubleValue ?? .nan }
        for frame in 1 ... 95 {
            clock.advance()
            for i in 0 ... 2 {
                let reference = try layer(view, "c\(i)")
                XCTAssertEqual(parts[i].opacity, reference.opacity, accuracy: 1e-5, "opacity \(i) at \(frame)")
                XCTAssertEqual(translation(group) + translation(parts[i]), translation(reference), accuracy: 1e-6, "y \(i) at \(frame)")
                XCTAssertTrue((parts[i].contents as AnyObject?) === (reference.contents as AnyObject?), "frame \(i) at \(frame)")
            }
        }
        for _ in 0 ..< 10 { clock.advance() }
        XCTAssertNil(group.sampledTrack)
        XCTAssertTrue(parts.allSatisfy { $0.superlayer == nil })
        XCTAssertEqual(group.opacity, 0)
    }
    func testAFallSourceExpandsIntoTheTracksItsParametersDescribe() throws {
        func record(_ d: [String: Value]) -> Value { .record(LoomRecord(d)) }
        func numbers(_ v: [Double]) -> Value { .list(v.map { .double($0) }) }
        for (start, fall, travel, line) in [(0.31, 0.42, 30.77, 15.38), (0.29, 0.34, 24.2, 0.0), (0.5, 0.3, 46.1, 15.38)] {
            let cut = start + fall * 0.55, end = start + fall * 0.72
            func grid(_ from: Double, _ to: Double) -> [Double] {
                let first = (from / 0.015).rounded(.down)
                let count = Int(max(0, (to / 0.015).rounded(.up) - first - 1))
                let inner: [Double] = (0 ..< count).map { (index: Int) -> Double in (first + 1 + Double(index)) * 0.015 }
                return [from] + inner + [to]
            }
            let times = grid(start, cut - 0.000001) + grid(cut + 0.000001, end)
            let firstTick = (start / 0.045 + 0.0001).rounded(.down)
            let glyphs = (0 ..< 12).map { String(UnicodeScalar(UInt8(65 + $0))) }
            let source = record([
                "spans": .list([numbers([start, cut - 0.000001]), numbers([cut + 0.000001, end])]), "step": .double(0.015), "start": .double(start), "duration": .double(fall),
                "travel": .double(travel), "limit": .double(13.8), "line": .double(line), "scale": .double(0.04), "enter": .double(0.4), "head": .double(0.8),
                "path": numbers([1.9, 0.9]), "speed": numbers([5.7, 1.8]), "above": .double(1), "first": .double(2), "per": .double(1.2), "most": .double(14),
                "tick": .double(0.045), "firstTick": .double(firstTick), "glyphs": .list(glyphs.map { .string($0) }), "length": .double(2.1), "base": .double(7),
            ])
            let k = try XCTUnwrap(LoomKeyframes.parse(record(["fall": source, "duration": .double(2.1), "copies": record(["weights": .list([.list([.double(0.8)])]), "color": .string("secondary")])])))
            var ys: [Double] = [], alphas: [Double] = [], lengths: [Double] = [], counts: [Double] = [], texts: [String] = []
            for t in times {
                let u = (t - start) / fall
                let path = 1 + 1.9 * (u - 1) * (u - 1) * (u - 1) + 0.9 * (u - 1) * (u - 1)
                let length = min(max(5.7 * (u - 1) * (u - 1) + 1.8 * (u - 1), 0) * travel / fall * 0.04, 13.8)
                let enter = line > 0 ? min(max(travel * path / line, 0), 1) : min(max(u, 0) / 0.4, 1)
                ys.append(travel * (path - 1))
                alphas.append(line > 0 ? enter * enter : enter)
                lengths.append(length)
                counts.append(length > 1 ? min(2 + (length / 1.2).rounded(.down), 14) : 1)
                let tick = Int((t / 0.045 + 0.0001).rounded(.down) - firstTick)
                texts.append(tick >= 0 && tick < glyphs.count ? glyphs[tick] : "")
            }
            XCTAssertEqual(k.values["y"], [ys[0] + 7] + ys.map { $0 + 7 } + [7, 7])
            XCTAssertEqual(k.values["opacity"], [0] + alphas.map { $0 * 0.8 } + [0, 0])
            XCTAssertEqual(k.lists["text"], [.string("")] + texts.map { .string($0) } + [.string(""), .string("")])
            let moments = times.map { min(1, max(0, $0 / 2.1)) }
            XCTAssertEqual(k.times, [0] + moments + [moments[moments.count - 1], 1])
            let copies = try XCTUnwrap(k.copies)
            XCTAssertEqual(copies.count, Int(max(1, (counts.max() ?? 1) - 1)))
            XCTAssertEqual(copies.spacing, [lengths[0]] + lengths + [0, 0])
            XCTAssertEqual(copies.counts, [counts[0]] + counts + [0, 0])
            XCTAssertEqual(copies.alpha, [0] + alphas + [0, 0])
        }
    }
}
