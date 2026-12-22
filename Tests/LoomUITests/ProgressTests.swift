import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class ProgressTests: XCTestCase {
    func view(_ source: String) throws -> LoomView {
        let doc = try Document(data: LoomCompiler.compile(source).encoded())
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        view.updateNow()
        return view
    }

    func testSliderPlaybackIgnoresASeekOutsideTheIntegerRange() throws {
        let v = try view("""
        state seek = 1.0
        ZStack { Slider(0.5, lineWidth: 4).linear([:]).playback(["duration": 10, "seek": seek]).frame(width: 80, height: 20) }
        """)
        for seek in [1e300, -1e300, Double.infinity, Double.nan] {
            v.runtime.set("seek", .double(seek))
            v.updateNow()
            XCTAssertNil(LoomLinearOptions.playback(.record(["duration": .int(10), "seek": .double(seek)]))?.seek)
        }
        XCTAssertEqual(LoomLinearOptions.playback(.record(["duration": .int(10), "seek": .double(2.9)]))?.seek, 2)
    }

    func testRadialProgressSchedulesTransitionsOnCoreAnimation() throws {
        let v = try view("""
        state s = "remote"
        state p = 0
        ZStack { RadialProgress(s, progress: p).frame(width: 40, height: 40).background("#00000099").id("r") }
        """)
        let e = try XCTUnwrap(v.element(id: "r"))
        let l = try XCTUnwrap(e.renderObject as? RadialProgressLayer)
        XCTAssertEqual(l.model.state.glyph, .remote)
        XCTAssertNil(l.arc.animation(forKey: "rotation"))
        XCTAssertNotNil(l.body.contents)
        v.runtime.set("s", .string("fetching"))
        v.runtime.set("p", .double(0.3))
        v.updateNow()
        XCTAssertEqual(l.model.state.glyph, .fetching)
        let flow = try XCTUnwrap(l.model.flowTrack)
        XCTAssertEqual(l.horizon, flow.end + 0.3, accuracy: 0.0001)
        XCTAssertEqual(v.frameClock?.subscriberCount, 1)
        let start = l.body.part
        XCTAssertNotNil(l.body.contents)
        l.draw(at: flow.start + flow.duration / 2)
        XCTAssertNotEqual(l.body.part, start)
        XCTAssertTrue(l.body.drawn)
        l.draw(at: flow.start + flow.duration / 2 + 1.0 / 120)
        XCTAssertTrue(l.body.needsDisplay())
        l.tick(at: flow.start + flow.duration / 2 + 1.0 / 60)
        XCTAssertFalse(l.body.needsDisplay())
        XCTAssertFalse(l.arc.needsDisplay())
        XCTAssertTrue((l.animationKeys() ?? []).isEmpty)
        XCTAssertTrue((l.body.animationKeys() ?? []).isEmpty)
        let rotation = try XCTUnwrap(l.arc.animation(forKey: "rotation") as? CABasicAnimation)
        XCTAssertEqual(rotation.duration, 2, accuracy: 0.001)
        XCTAssertEqual(rotation.beginTime, flow.end, accuracy: 0.0001)
        XCTAssertEqual(rotation.repeatCount, .infinity)
        v.runtime.set("s", .string("success"))
        v.updateNow()
        XCTAssertNotNil(l.model.swapTrack)
        XCTAssertEqual(v.frameClock?.subscriberCount, 1)
        XCTAssertNil(l.arc.animation(forKey: "rotation"))
        l.tick(at: l.horizon)
        XCTAssertEqual(v.frameClock?.subscriberCount, 0)
        XCTAssertEqual(l.model.ring.alpha, 0)
    }

    func testRadialProgressRemovesItsFinishedRotationAtTheLastTick() throws {
        let v = try view("""
        state s = "fetching"
        state p = 0.5
        ZStack { RadialProgress(s, progress: p).frame(width: 40, height: 40).background("#00000099").id("r") }
        """)
        let l = try XCTUnwrap(v.element(id: "r")?.renderObject as? RadialProgressLayer)
        XCTAssertEqual((l.arc.animation(forKey: "rotation") as? CABasicAnimation)?.repeatCount, .infinity)
        v.runtime.set("s", .string("play"))
        v.updateNow()
        let fading = try XCTUnwrap(l.arc.animation(forKey: "rotation") as? CABasicAnimation)
        XCTAssertTrue(fading.repeatDuration.isFinite)
        l.tick(at: l.horizon)
        XCTAssertNil(l.arc.animation(forKey: "rotation"))
        XCTAssertNil(l.appliedRotation)
        XCTAssertEqual(v.frameClock?.subscriberCount ?? 0, 0)
        v.runtime.set("s", .string("fetching"))
        v.updateNow()
        XCTAssertNotNil(l.arc.animation(forKey: "rotation"))
    }

    func testRadialProgressRingFadesThroughOpacityWithoutRedrawing() throws {
        let v = try view("""
        state s = "fetching"
        state p = 0.5
        ZStack { RadialProgress(s, progress: p).frame(width: 40, height: 40).background("#00000099").id("r") }
        """)
        let l = try XCTUnwrap(v.element(id: "r")?.renderObject as? RadialProgressLayer)
        v.runtime.set("s", .string("play"))
        v.updateNow()
        let ring = try XCTUnwrap(l.model.ring.alphaTrack)
        let progress = try XCTUnwrap(l.model.ring.progressTrack)
        let fadeStart = max(ring.start + ring.delay, progress.start + progress.delay + progress.duration)
        let fadeEnd = ring.start + ring.delay + ring.duration
        l.draw(at: fadeStart + (fadeEnd - fadeStart) * 0.25)
        let part = l.arc.part
        XCTAssertEqual(part, .ring(RadialRingKey(alpha: 1, progress: 1)))
        let early = l.arc.opacity
        XCTAssertGreaterThan(early, 0)
        XCTAssertLessThan(early, 1)
        l.arc.displayIfNeeded()
        l.draw(at: fadeStart + (fadeEnd - fadeStart) * 0.75)
        XCTAssertEqual(l.arc.part, part)
        XCTAssertFalse(l.arc.needsDisplay())
        XCTAssertLessThan(l.arc.opacity, early)
        l.tick(at: l.horizon)
        XCTAssertEqual(l.arc.opacity, 1)
        XCTAssertNil(l.arc.contents)
    }

    func testRadialProgressFirstStateIsNotAnimatedAndRestingImagesAreShared() throws {
        let v = try view("""
        ZStack { RadialProgress("play").frame(width: 40, height: 40).background("#00000099").id("r"); RadialProgress("play").frame(width: 40, height: 40).background("#00000099").id("q") }
        """)
        let l = try XCTUnwrap(v.element(id: "r")?.renderObject as? RadialProgressLayer)
        let q = try XCTUnwrap(v.element(id: "q")?.renderObject as? RadialProgressLayer)
        XCTAssertNotNil(l.body.contents)
        XCTAssertTrue((l.body.contents as AnyObject) === (q.body.contents as AnyObject))
        XCTAssertNil(l.arc.contents)
        for layer in [l, l.body, l.arc, l.cut] { XCTAssertTrue((layer.animationKeys() ?? []).isEmpty) }
        XCTAssertEqual(v.frameClock?.subscriberCount ?? 0, 0)
    }

    func testRadialProgressAnimatedFalseAndForce() throws {
        let v = try view("""
        state s = "remote"
        state p = 0
        state a = false
        state f = false
        ZStack { RadialProgress(s, progress: p, animated: a, force: f, twist: false).frame(width: 40, height: 40).id("r") }
        """)
        let l = try XCTUnwrap(v.element(id: "r")?.renderObject as? RadialProgressLayer)
        v.runtime.set("s", .string("fetching"))
        v.runtime.set("p", .double(0.4))
        v.updateNow()
        XCTAssertNil(l.model.flowTrack)
        XCTAssertNil(l.model.swapTrack)
        XCTAssertNil(l.model.ring.alphaTrack)
        XCTAssertEqual(l.model.ring.alpha, 1)
        XCTAssertNotNil(l.model.ring.progressTrack)
        XCTAssertEqual(l.horizon, l.model.ring.progressTrack!.end, accuracy: 0.0001)
        XCTAssertEqual(l.model.ring.displayedProgress, 0, accuracy: 0.0001)
        guard case let .body(key, _, _)? = l.body.part else { return XCTFail("no body picture") }
        XCTAssertEqual(key.content, .glyph(.fetching))
        XCTAssertEqual(l.arc.part, .ring(RadialRingKey(alpha: 1, progress: 0)))
        v.runtime.set("a", .bool(true))
        v.runtime.set("f", .bool(true))
        v.runtime.set("p", .double(0.7))
        v.updateNow()
        XCTAssertNil(l.model.ring.progressTrack)
        XCTAssertEqual(l.model.ring.displayedProgress, 0.7, accuracy: 0.0001)
    }

    func testRadialProgressCanFinishRingFadeWhenProgressChanges() throws {
        let v = try view("""
        HStack {
            RadialProgress("remote", progress: 0.2).frame(width: 40, height: 40).id("default")
            RadialProgress("remote", progress: ["value": 0.2, "finishFadeOnUpdate": true]).frame(width: 40, height: 40).id("immediate")
        }
        """)
        let normal = try XCTUnwrap(v.element(id: "default")?.renderObject as? RadialProgressLayer)
        let immediate = try XCTUnwrap(v.element(id: "immediate")?.renderObject as? RadialProgressLayer)
        XCTAssertFalse(normal.model.finishRingFadeOnUpdate)
        XCTAssertTrue(immediate.model.finishRingFadeOnUpdate)
        for layer in [normal, immediate] {
            XCTAssertEqual(layer.model.state.progress, 0.2)
            layer.model.set(RadialState(glyph: .impossible, progress: 0.2, force: false), animated: true, at: 100, reduceMotion: false)
            XCTAssertNotNil(layer.model.ring.alphaTrack)
            layer.model.set(RadialState(glyph: .impossible, progress: 0.4, force: false), animated: true, at: 100.07, reduceMotion: false)
        }

        XCTAssertEqual(normal.model.ring.alpha, 0.683039068, accuracy: 0.000001)
        XCTAssertNotNil(normal.model.ring.alphaTrack)
        XCTAssertEqual(immediate.model.ring.alpha, 1)
        XCTAssertNil(immediate.model.ring.alphaTrack)
        XCTAssertEqual(immediate.model.ring.targetProgress, normal.model.ring.targetProgress)
        XCTAssertEqual(immediate.model.ring.displayedProgress, normal.model.ring.displayedProgress)
    }

    func testRadialProgressCanReplayAnIdenticalStatus() throws {
        let v = try view("""
        state glyph = "remote"
        state updateID = 0
        HStack {
            RadialProgress(glyph, progress: ["value": 0.4, "finishFadeOnUpdate": true]).frame(width: 40, height: 40).id("deduplicated")
            RadialProgress(glyph, progress: ["value": 0.4, "finishFadeOnUpdate": true, "updateID": updateID]).frame(width: 40, height: 40).id("replayed")
        }
        """)
        let deduplicated = try XCTUnwrap(v.element(id: "deduplicated")?.renderObject as? RadialProgressLayer)
        let replayed = try XCTUnwrap(v.element(id: "replayed")?.renderObject as? RadialProgressLayer)
        v.runtime.set("glyph", .string("impossible"))
        v.updateNow()
        XCTAssertNotNil(deduplicated.model.ring.alphaTrack)
        XCTAssertNotNil(replayed.model.ring.alphaTrack)
        v.runtime.set("updateID", .int(1))
        v.updateNow()
        XCTAssertNotNil(deduplicated.model.ring.alphaTrack)
        XCTAssertNil(replayed.model.ring.alphaTrack)
        XCTAssertEqual(replayed.model.ring.alpha, 1)
    }

    func testRadialProgressKeepsTurningAfterItsViewRejoinsTheWindow() throws {
        let v = try view("""
        ZStack { RadialProgress("fetching", progress: 0.3).frame(width: 40, height: 40).id("r") }
        """)
        let window = NSWindow(contentRect: v.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = v
        v.updateNow()
        let l = try XCTUnwrap(v.element(id: "r")?.renderObject as? RadialProgressLayer)
        let applied = try XCTUnwrap(l.arc.animation(forKey: "rotation") as? CABasicAnimation)
        window.contentView = nil
        l.arc.removeAnimation(forKey: "rotation")
        window.contentView = v
        let revived = try XCTUnwrap(l.arc.animation(forKey: "rotation") as? CABasicAnimation)
        XCTAssertEqual(revived.beginTime, applied.beginTime)
        window.contentView = nil
        window.close()
    }

    func testRadialProgressCutoutMasksTheDisc() throws {
        let v = try view("""
        state s = "fetching"
        ZStack { RadialProgress(s, progress: 0.4, cutout: true, badge: [24, 19, 22, 22]).frame(width: 40, height: 40).background("#ffffff").color("#2481cc").id("r") }
        """)
        let l = try XCTUnwrap(v.element(id: "r")?.renderObject as? RadialProgressLayer)
        XCTAssertTrue(l.body.mask === l.cut)
        XCTAssertNotNil(l.cut.contents)
        XCTAssertNil(l.arc.contents)
        XCTAssertNotNil(l.cut.animation(forKey: "rotation"))
        XCTAssertEqual(l.paint?.badge, CGRect(x: 24, y: 19, width: 22, height: 22))
        let ring = l.cut.part
        v.runtime.set("s", .string("play"))
        v.updateNow()
        XCTAssertTrue(l.body.mask === l.cut)
        l.draw(at: l.horizon)
        XCTAssertNotEqual(l.cut.part, ring)
        XCTAssertNil(l.body.mask)
    }

    func testInfiniteProgressIndefiniteAndDeterminate() throws {
        let v = try view("""
        state p = nil
        ZStack { InfiniteProgress(p, lineWidth: 2).frame(width: 30, height: 30).id("i") }
        """)
        let l = try XCTUnwrap(v.element(id: "i")?.renderObject as? InfiniteProgressLayer)
        XCTAssertNotNil(l.shape.animation(forKey: "progressIndefinite"))
        XCTAssertNotNil(l.shape.animation(forKey: "progressRotation"))
        v.runtime.set("p", .double(0.5))
        v.updateNow()
        XCTAssertNil(l.shape.animation(forKey: "progressIndefinite"))
        let a = try XCTUnwrap(l.shape.animation(forKey: "progressDeterminate") as? CABasicAnimation)
        XCTAssertEqual(a.duration, 0.2 + 0.45, accuracy: 0.001)
        XCTAssertEqual(l.shape.strokeEnd, 0.5)
    }

    func testLinearPlaybackResumesWhenTheViewReturnsToAWindow() throws {
        let v = try view("""
        ZStack { Slider(0.1, min: 0, max: 1, lineWidth: 4).linear(["round": true]).playback(["duration": 1000, "offset": 100]).frame(width: 200, height: 20).id("s") }
        """)
        let bar = try XCTUnwrap((v.element(id: "s")?.renderObject as? BarLayer)?.linear)
        let progress = try XCTUnwrap(bar.container.sublayers?.last)
        XCTAssertNotNil(progress.animation(forKey: LoomLinearBar.widthKey))
        progress.removeAllAnimations()
        let window = NSWindow(contentRect: v.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = v
        let a = try XCTUnwrap(progress.animation(forKey: LoomLinearBar.widthKey) as? CABasicAnimation)
        XCTAssertEqual(a.timeOffset, 100)
        XCTAssertGreaterThan(a.beginTime, 0)
        window.contentView = nil
        window.close()
    }

    func testProgressLayersAreReleased() throws {
        weak var weakView: LoomView?
        weak var weakLayer: RadialProgressLayer?
        try autoreleasepool {
            let v = try view("""
            state s = "fetching"
            ZStack { RadialProgress(s, progress: 0.4).frame(width: 40, height: 40).id("r"); InfiniteProgress().frame(width: 20, height: 20) }
            """)
            let window = NSWindow(contentRect: v.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = v
            weakLayer = v.element(id: "r")?.renderObject as? RadialProgressLayer
            v.runtime.set("s", .string("remote"))
            v.updateNow()
            weakView = v
            window.contentView = nil
            window.close()
        }
        let deadline = Date().addingTimeInterval(5)
        while weakView != nil && Date() < deadline {
            autoreleasepool { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        }
        XCTAssertNil(weakView)
        _ = weakLayer
    }
}
