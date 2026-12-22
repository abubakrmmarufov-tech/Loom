import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class WindowTransitionTests: XCTestCase {
    var windows: [NSWindow] = []

    override func tearDown() {
        windows.forEach { $0.contentView = nil; $0.close() }
        windows = []
        LoomOverlayWindow.reducesMotion = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    }

    static func fixture() throws -> Document {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/window-transition.loom")
        return try LoomCompiler.compile(String(contentsOf: url, encoding: .utf8))
    }

    struct Setup {
        let overlay: CGRect
        let source: CGRect
        let frame: CGRect
        let content: CGRect
        let opening: Bool

        func local(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX - overlay.minX, y: overlay.maxY - rect.maxY, width: rect.width, height: rect.height)
        }

        func localBottomLeft(_ rect: CGRect) -> CGRect {
            rect.offsetBy(dx: -overlay.minX, dy: -overlay.minY)
        }

        func flip(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX, y: overlay.height - rect.maxY, width: rect.width, height: rect.height)
        }

        var oracle: CallWindowTransitionOracle {
            let contentFrame = CGRect(x: content.minX - frame.minX, y: content.minY - frame.minY, width: content.width, height: content.height)
            let s = localBottomLeft(source), f = localBottomLeft(frame)
            return CallWindowTransitionOracle(from: opening ? s : f, to: opening ? f : s, frameSize: frame.size, contentFrame: contentFrame, cornerRadius: 10, opening: opening)
        }

        var state: [String: Value] {
            func list(_ r: CGRect) -> Value { .list([.double(Double(r.minX)), .double(Double(r.minY)), .double(Double(r.width)), .double(Double(r.height))]) }
            return ["opening": .bool(opening), "source": list(local(source)), "frame": list(local(frame)), "content": list(local(content)), "cornerRadius": .double(10), "snapshot": .bool(true)]
        }
    }

    func testAnOverlayTakesKeyOnlyWhenAsked() throws {
        let frame = CGRect(x: 0, y: 0, width: 200, height: 200)
        let quiet = LoomOverlayWindow(document: try Self.fixture(), screenFrame: frame)
        let opening = LoomOverlayWindow(document: try Self.fixture(), screenFrame: frame)
        windows += [quiet.window, opening.window]
        quiet.show(above: nil)
        opening.show(above: nil, takesKey: true)
        XCTAssertFalse(quiet.window.canBecomeKey)
        XCTAssertTrue(opening.window.canBecomeKey)
    }

    static let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    static func setup(opening: Bool, titlebar: CGFloat = 0) -> Setup {
        let source = CGRect(x: 120, y: 640, width: 36, height: 36)
        let frame = CGRect(x: 520, y: 140, width: 400, height: 600)
        let content = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height - titlebar)
        let overlay = LoomOverlayWindow.screenFrame(spanning: [source, frame], margin: 100, screens: [screen])!
        return Setup(overlay: overlay, source: source, frame: frame, content: content, opening: opening)
    }

    func testTheOverlayFrameNeedsOneScreenHoldingBothCentres() {
        let screens = [CGRect(x: 0, y: 0, width: 1440, height: 900), CGRect(x: 1440, y: 0, width: 1920, height: 1080)]
        XCTAssertEqual(LoomOverlayWindow.screenFrame(spanning: [CGRect(x: 120, y: 640, width: 36, height: 36), CGRect(x: 520, y: 140, width: 400, height: 600)], margin: 100, screens: screens),
                       CGRect(x: 20, y: 40, width: 1000, height: 800))
        XCTAssertEqual(LoomOverlayWindow.screenFrame(spanning: [CGRect(x: 1300, y: 800, width: 100, height: 80)], margin: 100, screens: screens), CGRect(x: 1200, y: 700, width: 240, height: 200))
        XCTAssertNil(LoomOverlayWindow.screenFrame(spanning: [CGRect(x: 120, y: 640, width: 36, height: 36), CGRect(x: 1600, y: 100, width: 400, height: 600)], margin: 100, screens: screens))
        XCTAssertNil(LoomOverlayWindow.commonScreen([], screens: screens))
    }

    func testTheDocumentReproducesEverySampledFrameOfTheCallWindowTransition() throws {
        for opening in [true, false] {
            for titlebar: CGFloat in [0, 28] {
                let setup = Self.setup(opening: opening, titlebar: titlebar)
                let oracle = setup.oracle
                let view = LoomView(document: try Self.fixture(), initialState: setup.state, frame: CGRect(origin: .zero, size: setup.overlay.size), trust: .user)
                view.updateNow()
                func element(_ id: String) throws -> (CGRect, LoomKeyframes) {
                    let e = try XCTUnwrap(view.element(id: id), id)
                    return (view.rect(of: e), try XCTUnwrap(e.style.keyframes, id))
                }
                let (bubbleBase, bubble) = try element("bubble")
                let (_, shadow) = try element("shadow")
                let (contentBase, content) = try element("content")
                let (snapshotBase, snapshot) = try element("snapshot")
                let (_, source) = try element("sourceControl")
                XCTAssertEqual(bubble.duration, oracle.duration, accuracy: 1e-12)
                XCTAssertEqual(bubble.values["x"]?.count, oracle.frames.count)
                XCTAssertEqual(source.duration, oracle.sourceDuration, accuracy: 1e-12)
                XCTAssertGreaterThan(oracle.frames.count, 40)
                let mx = content.values["maskX"]?.first ?? 0, my = content.values["maskY"]?.first ?? 0
                for (i, f) in oracle.frames.enumerated() {
                    let expected = setup.flip(f.bubble)
                    let v = { (k: LoomKeyframes, track: String) in CGFloat(k.values[track]![i]) }
                    let w = v(bubble, "width"), h = v(bubble, "height")
                    let rect = CGRect(x: bubbleBase.midX + v(bubble, "x") - w / 2, y: bubbleBase.midY + v(bubble, "y") - h / 2, width: w, height: h)
                    for (a, b) in [(rect.minX, expected.minX), (rect.minY, expected.minY), (rect.width, expected.width), (rect.height, expected.height)] { XCTAssertEqual(a, b, accuracy: 0.2, "bubble \(i)") }
                    XCTAssertEqual(v(shadow, "width"), w)
                    XCTAssertEqual(v(shadow, "x"), v(bubble, "x"))
                    XCTAssertEqual(v(bubble, "cornerRadius"), f.radius, accuracy: 0.002)
                    XCTAssertEqual(v(bubble, "opacity"), f.bubbleAlpha, accuracy: 0.002)
                    XCTAssertEqual(v(shadow, "shadowOpacity"), f.shadowOpacity, accuracy: 0.002)
                    let s = v(content, "scale")
                    let center = CGPoint(x: contentBase.midX + v(content, "x"), y: contentBase.midY + v(content, "y"))
                    let visible = CGRect(x: center.x - contentBase.width * s / 2, y: center.y - contentBase.height * s / 2, width: contentBase.width * s, height: contentBase.height * s)
                    let expectedContent = setup.flip(f.content)
                    for (a, b) in [(visible.minX, expectedContent.minX), (visible.minY, expectedContent.minY), (visible.width, expectedContent.width), (visible.height, expectedContent.height)] { XCTAssertEqual(a, b, accuracy: 0.2, "content \(i)") }
                    XCTAssertEqual(v(content, "opacity"), f.bubbleAlpha, accuracy: 0.002)
                    let maskCenter = CGPoint(x: center.x + CGFloat(mx) * s, y: center.y + CGFloat(my) * s)
                    XCTAssertEqual(maskCenter.x, expected.midX, accuracy: 0.2)
                    XCTAssertEqual(maskCenter.y, expected.midY, accuracy: 0.2)
                    XCTAssertEqual(v(content, "maskWidth") * s, expected.width, accuracy: 0.2)
                    XCTAssertEqual(v(content, "maskHeight") * s, expected.height, accuracy: 0.2)
                    XCTAssertEqual(v(content, "maskRadius") * s, f.radius, accuracy: 0.2)
                    let snap = setup.flip(f.snapshot)
                    let snapScale = v(snapshot, "scale")
                    XCTAssertEqual(snapshotBase.midX + v(snapshot, "x"), snap.midX, accuracy: 0.2)
                    XCTAssertEqual(snapshotBase.midY + v(snapshot, "y"), snap.midY, accuracy: 0.2)
                    XCTAssertEqual(snapshotBase.width * snapScale, snap.width, accuracy: 0.2)
                    XCTAssertEqual(snapshotBase.height * snapScale, snap.height, accuracy: 0.2)
                    XCTAssertEqual(v(snapshot, "opacity"), f.snapshotAlpha, accuracy: 0.002)
                }
                let scales = try XCTUnwrap(source.values["scale"])
                XCTAssertEqual(scales.count, oracle.sourceScales.count)
                for (a, b) in zip(scales, oracle.sourceScales) { XCTAssertEqual(a, Double(b), accuracy: 0.002) }
                if opening {
                    let fades = try XCTUnwrap(source.values["opacity"])
                    for (a, b) in zip(fades, oracle.sourceOpacities) { XCTAssertEqual(a, Double(b), accuracy: 0.002) }
                } else {
                    XCTAssertNil(source.values["opacity"])
                }
            }
        }
    }

    #if DEBUG || LOOM_TEST_CLOCK
    @MainActor func testTheLiveContentAndTheBubbleFollowTheSampledCurveBetweenSamples() throws {
        try sampleLiveContent(opening: true)
        try sampleLiveContent(opening: false)
    }

    @MainActor func sampleLiveContent(opening: Bool) throws {
        let setup = Self.setup(opening: opening, titlebar: 28)
        let oracle = setup.oracle
        let view = LoomView(document: try Self.fixture(), initialState: setup.state, frame: CGRect(origin: .zero, size: setup.overlay.size), trust: .user, rendersInitially: false)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: setup.overlay.size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        windows.append(window)
        window.contentView = view
        let clock = try XCTUnwrap(LoomTestAnimationClock(view: view, framesPerSecond: 240))
        let contentRect = try XCTUnwrap(view.element(id: "content").map { view.rect(of: $0) })
        let live = NSView(frame: contentRect)
        live.wantsLayer = true
        view.addSubview(live)
        window.orderFront(nil)
        window.displayIfNeeded()
        CATransaction.flush()
        var finished = false
        XCTAssertTrue(view.mirrorKeyframes(of: "content", onto: live, holdsLastFrame: true) { finished = true })
        CATransaction.flush()
        let liveLayer = try XCTUnwrap(live.layer)
        let upward = liveLayer.convert(CGPoint(x: 0, y: 1), to: liveLayer.superlayer).y < liveLayer.convert(CGPoint.zero, to: liveLayer.superlayer).y
        let bubbleLayer = try XCTUnwrap(view.element(id: "bubble")?.renderObject as? CALayer)
        let shadowLayer = try XCTUnwrap(view.element(id: "shadow")?.renderObject as? CALayer)
        let root = try XCTUnwrap(view.layer)
        let count = oracle.frames.count
        func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
        func expected(_ time: Double, _ pick: (CallWindowTransitionOracle.Frame) -> CGRect) -> CGRect {
            let position = min(Double(count - 1), time / oracle.duration * Double(count - 1))
            let i = min(count - 2, Int(position)), t = CGFloat(position - Double(i))
            let a = setup.flip(pick(oracle.frames[i])), b = setup.flip(pick(oracle.frames[i + 1]))
            return CGRect(x: lerp(a.minX, b.minX, t), y: lerp(a.minY, b.minY, t), width: lerp(a.width, b.width, t), height: lerp(a.height, b.height, t))
        }
        var checked = 0
        while clock.time < oracle.duration - 1e-9 {
            let time = clock.time
            let rootPresentation = root.presentation() ?? root
            let bubble = try XCTUnwrap(bubbleLayer.presentation())
            let bubbleFrame = bubble.convert(bubble.bounds, to: rootPresentation)
            let want = expected(time, { $0.bubble })
            for (a, b) in [(bubbleFrame.minX, want.minX), (bubbleFrame.minY, want.minY), (bubbleFrame.width, want.width), (bubbleFrame.height, want.height)] { XCTAssertEqual(a, b, accuracy: 0.2, "bubble at \(time)") }
            let shadow = try XCTUnwrap(shadowLayer.presentation())
            let shadowPath = try XCTUnwrap(shadow.shadowPath).boundingBox
            XCTAssertEqual(shadowPath.width, bubbleFrame.width, accuracy: 0.2, "shadow path at \(time)")
            XCTAssertEqual(shadowPath.height, bubbleFrame.height, accuracy: 0.2)
            let contentLayer = try XCTUnwrap(live.layer?.presentation())
            let contentFrame = contentLayer.frame
            let wantContent = expected(time, { $0.content })
            for (a, b) in [(contentFrame.minX, wantContent.minX), (contentFrame.minY, wantContent.minY), (contentFrame.width, wantContent.width), (contentFrame.height, wantContent.height)] { XCTAssertEqual(a, b, accuracy: 0.2, "content at \(time)") }
            XCTAssertEqual(CGFloat(contentLayer.opacity), CGFloat(bubble.opacity), accuracy: 0.002)
            let mask = try XCTUnwrap(live.layer?.mask?.presentation())
            let scale = contentFrame.width / contentRect.width
            let maskFrame = mask.frame
            let maskTop = upward ? contentRect.height - maskFrame.maxY : maskFrame.minY
            let maskVisible = CGRect(x: contentFrame.minX + maskFrame.minX * scale, y: contentFrame.minY + maskTop * scale, width: maskFrame.width * scale, height: maskFrame.height * scale)
            for (a, b) in [(maskVisible.minX, want.minX), (maskVisible.minY, want.minY), (maskVisible.width, want.width), (maskVisible.height, want.height)] { XCTAssertEqual(a, b, accuracy: 0.2, "mask at \(time)") }
            XCTAssertEqual(mask.cornerRadius * scale, bubble.cornerRadius, accuracy: 0.5)
            checked += 1
            clock.advance()
        }
        XCTAssertGreaterThanOrEqual(checked, 2 * (count - 2))
        for _ in 0..<3 { clock.advance() }
        let held = try XCTUnwrap(live.layer?.presentation())
        let end = setup.flip(try XCTUnwrap(oracle.frames.last).content)
        for (a, b) in [(held.frame.minX, end.minX), (held.frame.minY, end.minY), (held.frame.width, end.width), (held.frame.height, end.height)] { XCTAssertEqual(a, b, accuracy: 0.2, "held content") }
        XCTAssertEqual(CGFloat(held.opacity), try XCTUnwrap(oracle.frames.last).bubbleAlpha, accuracy: 0.002)
        let shadowEnd = try XCTUnwrap(shadowLayer.presentation())
        XCTAssertEqual(CGFloat(shadowEnd.shadowOpacity), try XCTUnwrap(oracle.frames.last).shadowOpacity, accuracy: 0.002)
        XCTAssertEqual(shadowLayer.backgroundColor?.alpha ?? 0, 0)
        XCTAssertEqual(shadowLayer.shadowOffset, CGSize(width: 0, height: 18))
        if #available(macOS 10.15, *) { XCTAssertEqual(live.layer?.mask?.cornerCurve, .continuous) }
        view.stopMirroringKeyframes(onto: live)
        XCTAssertNil(live.layer?.mask)
        XCTAssertNil(live.layer?.animation(forKey: "loom.mirror.transform"))
    }
    #endif

    func testTheSourceControlInAnotherWindowIsDrivenAndRestored() throws {
        let setup = Self.setup(opening: true)
        let overlay = LoomOverlayWindow(document: try Self.fixture(), screenFrame: setup.overlay, initialState: setup.state)
        windows.append(overlay.window)
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        windows.append(other)
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        other.contentView = root
        let button = NSView(frame: NSRect(x: 20, y: 30, width: 40, height: 20))
        button.wantsLayer = true
        button.layer?.opacity = 0.8
        root.addSubview(button)
        overlay.view.updateNow()
        overlay.mirror("sourceControl", onto: button)
        let layer = try XCTUnwrap(button.layer)
        let transform = try XCTUnwrap(layer.animation(forKey: "loom.mirror.transform") as? CAKeyframeAnimation)
        let opacity = try XCTUnwrap(layer.animation(forKey: "loom.mirror.opacity") as? CAKeyframeAnimation)
        let oracle = setup.oracle
        XCTAssertEqual(transform.values?.count, oracle.sourceScales.count)
        XCTAssertEqual(transform.duration, oracle.sourceDuration, accuracy: 1e-9)
        let first = try XCTUnwrap(transform.values?.first as? NSValue).caTransform3DValue
        let centre = CGPoint(x: 20, y: 10)
        let mapped = CGPoint(x: first.m11 * 0 + first.m41, y: first.m22 * 0 + first.m42)
        XCTAssertEqual(first.m11, 0.6, accuracy: 1e-9)
        XCTAssertEqual(mapped.x, centre.x * 0.4, accuracy: 1e-9)
        XCTAssertEqual(mapped.y, centre.y * 0.4, accuracy: 1e-9)
        let opacities = try XCTUnwrap(opacity.values as? [NSNumber]).map { $0.doubleValue }
        XCTAssertEqual(opacities.first ?? -1, 0, accuracy: 1e-9)
        for (a, b) in zip(opacities, oracle.sourceOpacities) { XCTAssertEqual(a, Double(b) * 0.8, accuracy: 0.002) }
        XCTAssertEqual(layer.opacity, 0.8)
        overlay.finish()
        XCTAssertNotNil(layer.animation(forKey: "loom.mirror.transform"))
        XCTAssertFalse(overlay.window.isVisible)
        overlay.mirror("sourceControl", onto: button)
        overlay.close()
        XCTAssertNil(layer.animation(forKey: "loom.mirror.transform"))
        XCTAssertNil(layer.animation(forKey: "loom.mirror.opacity"))
        XCTAssertTrue(CATransform3DIsIdentity(layer.transform))
    }

    func testTheBorrowedContentFollowsTheDocumentAndReturnsToItsWindow() throws {
        let setup = Self.setup(opening: true)
        let overlay = LoomOverlayWindow(document: try Self.fixture(), screenFrame: setup.overlay, initialState: setup.state)
        windows.append(overlay.window)
        let callWindow = NSWindow(contentRect: setup.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        callWindow.isReleasedWhenClosed = false
        windows.append(callWindow)
        let content = NSView(frame: NSRect(origin: .zero, size: setup.frame.size))
        XCTAssertFalse(overlay.window.canBecomeKey)
        overlay.borrow(content, into: "content")
        XCTAssertTrue(content.superview === overlay.view)
        XCTAssertFalse(content.layer?.animation(forKey: "loom.mirror.transform")?.isRemovedOnCompletion ?? true)
        XCTAssertEqual(content.frame, setup.local(setup.content))
        XCTAssertNotNil(content.layer?.animation(forKey: "loom.mirror.transform"))
        XCTAssertEqual(content.layer?.mask?.name, "loom.mirror.mask")
        overlay.giveBack(content, to: callWindow)
        XCTAssertTrue(callWindow.contentView === content)
        XCTAssertNil(content.layer?.mask)
        XCTAssertNil(content.layer?.animation(forKey: "loom.mirror.transform"))
        overlay.close()
        XCTAssertTrue(callWindow.contentView === content)

        let closing = LoomOverlayWindow(document: try Self.fixture(), screenFrame: setup.overlay, initialState: Self.setup(opening: false).state)
        windows.append(closing.window)
        closing.borrow(content, into: "content")
        XCTAssertTrue(content.superview === closing.view)
        XCTAssertFalse(callWindow.contentView === content)
        closing.release(content)
        XCTAssertNil(content.superview)
        closing.close()
        XCTAssertNil(content.superview)
    }

    func testTheMirrorReportsTheEndOfItsRun() throws {
        let view = LoomView(document: try LoomCompiler.compile("""
        Rect().frame(width: 20, height: 20).keyframes(opacity: [0, 1], duration: 0.05).id("a")
        """), frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 40, height: 40), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        windows.append(window)
        window.contentView = view
        window.orderFront(nil)
        view.updateNow()
        let target = NSView(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
        view.addSubview(target)
        let done = expectation(description: "end")
        view.mirrorKeyframes(of: "a", onto: target) { done.fulfill() }
        wait(for: [done], timeout: 2)
        XCTAssertFalse(view.mirrorKeyframes(of: "missing", onto: target))
    }

    func testTheMirrorCopiesCornerRadiusAndStopsIt() throws {
        let view = LoomView(document: try LoomCompiler.compile("""
        Rect().frame(width: 20, height: 20).keyframes(cornerRadius: [12, 0], duration: 0.05, curve: "easeOut").id("a")
        """), frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 40, height: 40), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        windows.append(window)
        window.contentView = view
        window.orderFront(nil)
        view.updateNow()
        let layer = CALayer()
        layer.frame = CGRect(x: 0, y: 0, width: 20, height: 20)
        try XCTUnwrap(view.layer).addSublayer(layer)
        XCTAssertTrue(view.mirrorKeyframes(of: "a", onto: layer))
        let radius = try XCTUnwrap(layer.animation(forKey: "loom.mirror.cornerRadius") as? CAKeyframeAnimation)
        XCTAssertEqual(radius.values?.compactMap { ($0 as? NSNumber)?.doubleValue }, [12, 0])
        XCTAssertNil(layer.animation(forKey: "loom.mirror.transform"))
        view.stopMirroringKeyframes(onto: layer)
        XCTAssertNil(layer.animation(forKey: "loom.mirror.cornerRadius"))
    }

    func testTheMirrorPlaysOnALayerAndKeepsItWhenAViewStops() throws {
        let view = LoomView(document: try LoomCompiler.compile("""
        Rect().frame(width: 20, height: 20).keyframes(x: [10, 0], y: [5, 0], scaleX: [2, 1], scaleY: [0.5, 1], duration: 0.05).id("a")
        """), frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 40, height: 40), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        windows.append(window)
        window.contentView = view
        window.orderFront(nil)
        view.updateNow()
        let root = try XCTUnwrap(view.layer)
        let layer = CALayer(), upward = CALayer(), other = NSView(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
        for target in [layer, upward] {
            target.frame = CGRect(x: 0, y: 0, width: 20, height: 20)
            root.addSublayer(target)
        }
        view.addSubview(other)
        XCTAssertTrue(view.mirrorKeyframes(of: "a", onto: layer))
        XCTAssertTrue(view.mirrorKeyframes(of: "a", onto: upward, flipped: false))
        XCTAssertTrue(view.mirrorKeyframes(of: "a", onto: other))
        let first = try XCTUnwrap((layer.animation(forKey: "loom.mirror.transform") as? CAKeyframeAnimation)?.values?.first as? NSValue).caTransform3DValue
        XCTAssertEqual(first.m11, 2, accuracy: 1e-9)
        XCTAssertEqual(first.m22, 0.5, accuracy: 1e-9)
        XCTAssertEqual(first.m41, 10, accuracy: 1e-9)
        XCTAssertEqual(first.m42, 5, accuracy: 1e-9)
        let mirrored = try XCTUnwrap((upward.animation(forKey: "loom.mirror.transform") as? CAKeyframeAnimation)?.values?.first as? NSValue).caTransform3DValue
        XCTAssertEqual(mirrored.m42, -5, accuracy: 1e-9)
        view.stopMirroringKeyframes(onto: other)
        XCTAssertEqual(view.keyframeMirrors.count, 2)
        view.stopMirroringKeyframes(onto: upward)
        XCTAssertNil(upward.animation(forKey: "loom.mirror.transform"))
        XCTAssertNotNil(layer.animation(forKey: "loom.mirror.transform"))
        XCTAssertFalse(view.mirrorKeyframes(of: "missing", onto: layer))
        XCTAssertNil(layer.animation(forKey: "loom.mirror.transform"))
    }

    func testReduceMotionPopsTheWindowWithoutScaling() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        windows.append(window)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        content.wantsLayer = true
        window.contentView = content
        LoomOverlayWindow.reducesMotion = { true }
        LoomWindowPop.show(window, content: content)
        XCTAssertNil(content.layer?.animation(forKey: LoomWindowPop.key))
        XCTAssertTrue(window.isVisible)
        window.orderOut(nil)
        LoomOverlayWindow.reducesMotion = { false }
        LoomWindowPop.show(window, content: content)
        let pop = try XCTUnwrap(content.layer?.animation(forKey: LoomWindowPop.key) as? CABasicAnimation)
        XCTAssertEqual(try XCTUnwrap(pop.fromValue as? NSValue).caTransform3DValue.m11, 1.04, accuracy: 1e-9)
        XCTAssertEqual(pop.duration, 0.3)
    }

    func testShowingDuringAHideKeepsTheWindowOnScreen() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        windows.append(window)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        content.wantsLayer = true
        window.contentView = content
        window.orderFront(nil)
        let done = expectation(description: "hide finished")
        LoomWindowPop.hide(window, content: content, duration: 0.05) { done.fulfill() }
        LoomWindowPop.show(window, content: content, fade: 0.01, scaleDuration: 0.01)
        wait(for: [done], timeout: 2)
        XCTAssertTrue(window.isVisible)
    }

    func testBeforeNextWaitRunsOnceAfterTheCurrentTurn() {
        var runs = 0
        LoomOverlayWindow.beforeNextWait { runs += 1 }
        XCTAssertEqual(runs, 0)
        let done = expectation(description: "ran")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { done.fulfill() }
        wait(for: [done], timeout: 2)
        XCTAssertEqual(runs, 1)
    }

    func testHidingPopsTheWindowOutAndRestoresItsAlpha() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        windows.append(window)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        content.wantsLayer = true
        window.contentView = content
        window.orderFront(nil)
        LoomOverlayWindow.reducesMotion = { false }
        let close = window.standardWindowButton(.closeButton)
        LoomWindowPop.fadeInTitlebar(of: window, duration: 0.01)
        let done = expectation(description: "hidden")
        LoomWindowPop.hide(window, content: content, duration: 0.05) { done.fulfill() }
        XCTAssertNotNil(content.layer?.animation(forKey: LoomWindowPop.key))
        wait(for: [done], timeout: 2)
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(window.alphaValue, 1)
        XCTAssertNil(content.layer?.animation(forKey: LoomWindowPop.key))
        XCTAssertEqual(close?.alphaValue ?? 1, 1)
    }
}
