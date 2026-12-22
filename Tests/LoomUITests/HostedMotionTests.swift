import AppKit
import LoomCore
@testable import LoomUI
import XCTest

final class HostedMotionTests: XCTestCase {
    override func setUp() {
        super.setUp()
        LoomLayerPresentation.evaluatesAnimations = true
    }

    override func tearDown() {
        LoomLayerPresentation.evaluatesAnimations = false
        super.tearDown()
    }

    func testHostedClipFollowsTheDocumentAndCancelsOnSnap() throws {
        let layer = CALayer()
        let corners: Value = ["topLeading": 10, "topTrailing": 10]
        let style: LoomRecord = ["corners": corners, "animation": ["duration": 0.18, "curve": "easeOut"]]
        let size = CGSize(width: 80, height: 30)
        LoomHostedKeyframes.clip(layer, size: size, style: style)
        let mask = try XCTUnwrap(layer.mask as? CAShapeLayer)
        XCTAssertNil(mask.animation(forKey: "path"))
        XCTAssertFalse(try XCTUnwrap(mask.path).contains(CGPoint(x: 1, y: 1)))
        XCTAssertTrue(try XCTUnwrap(mask.path).contains(CGPoint(x: 1, y: 29)))
        LoomHostedKeyframes.clip(layer, size: CGSize(width: 90, height: 30), style: style)
        XCTAssertEqual(mask.animation(forKey: "path")?.duration, 0.18)
        LoomHostedKeyframes.clip(layer, size: size, style: ["corners": corners])
        XCTAssertNil(mask.animation(forKey: "path"))
    }

    func testHostedMediaAndGradientTracks() throws {
        let layer = CAGradientLayer()
        layer.colors = [CGColor(gray: 0, alpha: 1), CGColor(gray: 1, alpha: 1)]
        let spec: Value = ["duration": 0.9, "params": ["endX": [0, 1], "endY": [0, 2]], "gradientStops": [[0, 0], [0, 1]]]
        XCTAssertTrue(LoomHostedKeyframes.run(spec, on: layer, key: "r"))
        XCTAssertEqual(layer.endPoint, CGPoint(x: 1, y: 2))
        XCTAssertEqual(layer.locations, [0, 1])
        XCTAssertEqual(layer.animation(forKey: "r.gradientStops")?.duration, 0.9)
        LoomHostedKeyframes.transition(["transition": "fade", "duration": 0.25], on: layer, key: "fade")
        XCTAssertEqual((layer.animation(forKey: kCATransition) as? CATransition)?.type, .fade)
        let context = try XCTUnwrap(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let frames = try [XCTUnwrap(context.makeImage()), XCTUnwrap(context.makeImage())]
        LoomHostedKeyframes.sequence(["duration": 2, "repeat": true, "offset": 0.5], frames: frames, on: layer, key: "sprite")
        let animation = try XCTUnwrap(layer.animation(forKey: "sprite") as? CAKeyframeAnimation)
        XCTAssertEqual(animation.calculationMode, .discrete)
        XCTAssertEqual(animation.timeOffset, 0.5)
        XCTAssertEqual(animation.repeatCount, .infinity)
        LoomHostedKeyframes.sequence(["frame": 1], frames: frames, on: layer, key: "sprite")
        XCTAssertNil(layer.animation(forKey: "sprite"))
        XCTAssertTrue(layer.contents as AnyObject === frames[1])
    }

    func testAbsoluteHostedGeometryUsesLayerCoordinatesAndTheSameClock() throws {
        let layer = CALayer()
        let start = CACurrentMediaTime()
        let motion: Value = ["absolute": true, "since": .double(start), "duration": 0.3,
                             "x": [1, 2], "y": [3, 4], "width": [10, 20], "height": [14, 24],
                             "matrix": [[1, 0, 0, 1, 0, 0], [2, 0, 0, 2, 3, 4]], "opacity": [0, 1], "opacityCurve": "easeOut", "curves": ["easeIn"]]
        XCTAssertTrue(LoomHostedKeyframes.run(motion, on: layer, key: "test"))
        func track(_ name: String) throws -> CAKeyframeAnimation {
            let track = try XCTUnwrap(layer.animation(forKey: "test." + name) as? CAKeyframeAnimation)
            XCTAssertFalse(track.isAdditive)
            XCTAssertEqual(track.timingFunctions, [CAMediaTimingFunction(name: name == "opacity" ? .easeOut : .easeIn)])
            XCTAssertEqual(track.beginTime, start, accuracy: 0.0001)
            return track
        }
        XCTAssertEqual(try (track("position").values?.last as? NSValue)?.pointValue, CGPoint(x: 2, y: 4))
        XCTAssertEqual(try (track("bounds").values?.last as? NSValue)?.rectValue.size, CGSize(width: 20, height: 24))
        XCTAssertEqual(try (track("transform").values?.last as? NSValue)?.caTransform3DValue.m41, 3)
        XCTAssertEqual(try (track("opacity").values?.first as? NSNumber)?.doubleValue, 0)
    }

    func testGlideKeyframesInsertKinkCrossingsAndHoldWhereThePositionIsUndefined() {
        let clamp: (CGFloat) -> CGFloat? = { offset in min(100, max(0, offset)) }
        let path = LoomGlideFollow.keyframes(times: [0, 1, 2], offsets: [-50, 50, 150], kinks: [0, 100], base: 0, position: clamp)
        XCTAssertEqual(path.times, [0, 0.5, 1, 1.5, 2])
        XCTAssertEqual(path.values, [0, 0, 50, 100, 100])

        let shifted = LoomGlideFollow.keyframes(times: [0, 1], offsets: [0, 10], origin: 90, kinks: [100], base: 90, position: clamp)
        XCTAssertEqual(shifted.times, [0, 1])
        XCTAssertEqual(shifted.values, [0, 10])

        let held = LoomGlideFollow.keyframes(times: [0, 1, 2], offsets: [0, 10, 20], kinks: [], base: 5) { $0 == 10 ? nil : $0 }
        XCTAssertEqual(held.values, [-5, -5, 15])
    }

    func testFollowerInstallsKeepsShiftsAndStops() throws {
        let content = CALayer()
        let layer = CALayer()
        content.addSublayer(layer)
        let follower = LoomGlideFollower(key: "follow")
        XCTAssertEqual(follower.follow(layer, times: [10, 11], values: [0, 0.001], base: 0, content: content), .stopped)
        XCTAssertNil(layer.animation(forKey: "follow"))

        XCTAssertEqual(follower.follow(layer, times: [10, 10.5, 11], values: [0, 20, 40], base: 100, content: content), .installed)
        let glide = try XCTUnwrap(layer.animation(forKey: "follow") as? CAKeyframeAnimation)
        XCTAssertTrue(glide.isAdditive)
        XCTAssertEqual(glide.fillMode, .both)
        XCTAssertEqual(glide.beginTime, 10)
        XCTAssertEqual(glide.duration, 1)
        XCTAssertEqual(glide.keyTimes?.map(\.doubleValue), [0, 0.5, 1])
        XCTAssertEqual(follower.follow(layer, times: [10, 10.5, 11], values: [0, 20, 40], base: 100, content: content), .kept)

        XCTAssertEqual(follower.follow(layer, times: [10, 10.5, 11], values: [-10, 10, 30], base: 110, content: content), .shifted)
        let shift = try XCTUnwrap(layer.animation(forKey: "follow.shift") as? CABasicAnimation)
        XCTAssertEqual((shift.fromValue as? NSValue)?.pointValue, NSPoint(x: 0, y: -10))
        XCTAssertEqual(shift.beginTime, 10)

        XCTAssertEqual(follower.follow(layer, times: [10, 11], values: [0, 5], base: 0, content: content), .installed)
        XCTAssertNil(layer.animation(forKey: "follow.shift"))
        follower.stop(layer)
        XCTAssertNil(layer.animation(forKey: "follow"))
        XCTAssertTrue(follower.isEmpty)
    }

    func testHostedKeyframesRunADocumentTimelineOnAHostLayer() throws {
        let layer = CALayer()
        layer.bounds = CGRect(x: 0, y: 0, width: 36, height: 36)
        let spec: Value = ["y": [30, -4, 0], "times": [0, 0.4, 1], "duration": 0.2, "timelineCurve": "easeOut"]
        XCTAssertTrue(LoomHostedKeyframes.run(spec, on: layer, key: "move"))
        let move = try XCTUnwrap(layer.animation(forKey: "move") as? CAKeyframeAnimation)
        XCTAssertEqual(move.keyPath, "position")
        XCTAssertTrue(move.isAdditive)
        XCTAssertEqual(move.values?.compactMap { ($0 as? NSValue)?.pointValue.y }, [30, -4, 0])
        XCTAssertEqual(move.keyTimes?.map(\.doubleValue), [0, 0.4, 1])
        XCTAssertEqual(move.timingFunction, CAMediaTimingFunction(name: .easeOut))
        XCTAssertNil(move.timingFunctions)
        XCTAssertEqual(move.duration, 0.2)

        var completions = 0
        let held: Value = ["opacity": [0.8, 0], "duration": 0.2, "curve": "easeOut", "keep": true]
        XCTAssertTrue(LoomHostedKeyframes.run(held, on: layer, key: "opacity", completion: { completions += 1 }))
        let fade = try XCTUnwrap(layer.animation(forKey: "opacity") as? CAKeyframeAnimation)
        XCTAssertFalse(fade.isRemovedOnCompletion)
        XCTAssertEqual(fade.fillMode, .forwards)
        XCTAssertEqual(fade.timingFunctions, [CAMediaTimingFunction(name: .easeOut)])
        fade.delegate?.animationDidStop?(fade, finished: true)
        fade.delegate?.animationDidStop?(fade, finished: false)
        XCTAssertEqual(completions, 1)

        XCTAssertFalse(LoomHostedKeyframes.run(["opacity": [0, 1], "duration": 0], on: layer, key: "none"))
    }

    func testHostedStrokeMaskDrawsThePathAtTheLayerScaleAndKeepsAnOwnMask() throws {
        let brush: Value = ["strokeEnd": [0, 1], "delay": 0.4, "duration": 0.35, "curve": "easeIn",
                            "strokeMask": ["path": "M4 6 C18 2 32 9 46 5", "box": 50, "lineWidth": 18]]
        let layer = CALayer()
        layer.bounds = CGRect(x: 0, y: 0, width: 25, height: 25)
        XCTAssertTrue(LoomHostedKeyframes.run(brush, on: layer, key: "brush"))
        let mask = try XCTUnwrap(layer.mask as? CAShapeLayer)
        XCTAssertEqual(mask.lineWidth, 9, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(mask.path?.boundingBoxOfPath).maxX, 23, accuracy: 0.01)
        let stroke = try XCTUnwrap(mask.animation(forKey: "brush") as? CAKeyframeAnimation)
        XCTAssertEqual(stroke.keyPath, "strokeEnd")
        XCTAssertEqual(stroke.fillMode, .backwards)
        XCTAssertGreaterThan(stroke.beginTime, mask.convertTime(CACurrentMediaTime(), from: nil) + 0.3)

        let masked = CALayer()
        masked.bounds = layer.bounds
        let own = CALayer()
        masked.mask = own
        XCTAssertFalse(LoomHostedKeyframes.run(brush, on: masked, key: "brush"))
        XCTAssertTrue(masked.mask === own)
    }

    func testHostedStrokeRunsAgainWhileItsMaskIsStillOnTheLayer() throws {
        let brush: Value = ["strokeEnd": [0, 1], "duration": 0.35, "strokeMask": ["path": "M4 6 L46 6", "box": 50, "lineWidth": 18]]
        let layer = CALayer()
        layer.bounds = CGRect(x: 0, y: 0, width: 25, height: 25)
        XCTAssertTrue(LoomHostedKeyframes.run(brush, on: layer, key: "brush"))
        let first = try XCTUnwrap(layer.mask)
        XCTAssertTrue(LoomHostedKeyframes.run(brush, on: layer, key: "brush"))
        let second = try XCTUnwrap(layer.mask)
        XCTAssertFalse(second === first)
        XCTAssertNotNil(second.animation(forKey: "brush"))
    }

    func testPresentationEvaluatesUncommittedAndPausedAnimations() {
        let root = CALayer()
        root.frame = CGRect(x: 0, y: 0, width: 300, height: 300)
        let content = CALayer()
        content.frame = CGRect(x: 0, y: 0, width: 300, height: 300)
        root.addSublayer(content)
        let row = CALayer()
        row.frame = CGRect(x: 10, y: 100, width: 200, height: 40)
        content.addSublayer(row)

        let slide = LoomRowMotion.slide(from: CGPoint(x: 0, y: 30), duration: 0.2, timing: CAMediaTimingFunction(name: .easeOut))
        row.add(slide, forKey: "slide")
        XCTAssertEqual(LoomLayerPresentation.frame(of: row, in: root), CGRect(x: 10, y: 130, width: 200, height: 40))

        let glide = CABasicAnimation(keyPath: "position")
        glide.fromValue = NSValue(point: NSPoint(x: 0, y: -50))
        glide.toValue = NSValue(point: NSPoint(x: 0, y: -50))
        glide.isAdditive = true
        glide.duration = 10
        content.add(glide, forKey: "glide")
        XCTAssertEqual(LoomLayerPresentation.frame(of: row, in: root)?.minY, 80)
        XCTAssertEqual(LoomLayerPresentation.frame(of: row, in: root, through: content)?.minY, 130)

        let grow = CABasicAnimation(keyPath: "bounds")
        grow.fromValue = NSValue(rect: CGRect(x: 0, y: 0, width: 200, height: 40))
        grow.toValue = NSValue(rect: CGRect(x: 0, y: 0, width: 200, height: 80))
        let group = CAAnimationGroup()
        group.animations = [grow]
        group.duration = 0.2
        group.speed = 0
        group.timeOffset = 0.1
        group.fillMode = .both
        let mask = CALayer()
        mask.bounds = CGRect(x: 0, y: 0, width: 200, height: 80)
        mask.add(group, forKey: "clip")
        XCTAssertEqual(LoomLayerPresentation.shownBounds(of: mask)?.height ?? 0, 60, accuracy: 0.001)
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        mask.add(group, forKey: "clip")
        XCTAssertGreaterThan(LoomLayerPresentation.shownBounds(of: mask)?.height ?? 0, 60)
        XCTAssertLessThan(LoomLayerPresentation.shownBounds(of: mask)?.height ?? 0, 80)
    }
}
