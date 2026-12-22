import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

private class LibraryControl: LoomNativeControl {
    let view = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
    var hitPolicy: LoomNativeHitPolicy
    init(_ policy: LoomNativeHitPolicy = .none) {
        hitPolicy = policy
        view.wantsLayer = true
    }
    func update(_ element: Element, theme: LoomTheme, animated: Bool) {}
}

private final class LibraryPlayer: LibraryControl, LoomNativePlaybackControl {
    var playable: [Bool] = []
    let playsInBackgroundWindow = true
    func setPlayable(_ playable: Bool) { self.playable.append(playable) }
}

final class NativeContainerTests: XCTestCase {
    private let source = """
    state mirrored = false
    state big = false
    state taps = 0
    ZStack(alignment: .topLeading) {
        Rect().frame(width: 300, height: 200).onTap { taps += 1 }
        Media("video").frame(width: big ? 240 : 190, height: 106).scaleX(mirrored ? -1 : 1).cornerRadius(big ? 20 : 12, curve: "continuous")
            .transition("fade|fade").animation(mass: 3, stiffness: 1000, damping: 500, springDuration: 0.5, duration: 0.2).offset(x: 20, y: 10).id("video")
    }.frame(width: 300, height: 200)
    """

    private func stage(_ control: LoomNativeControl) throws -> (LoomView, LoomNativeContainer) {
        let container = LoomNativeContainer.wrapping(control)
        let view = LoomView(document: try Document(data: LoomCompiler.compile(source).encoded()), frame: NSRect(x: 0, y: 0, width: 300, height: 200), trust: .app, rendersInitially: false)
        view.media = { _, _ in container }
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        addTeardownBlock { window.close() }
        view.updateNow()
        return (view, container)
    }

    private func set(_ view: LoomView, _ name: String, _ value: Value) {
        view.runtime.set(name, value)
        view.updateNow()
    }

    func testSlotFadesFollowTheDocumentAndLeaveChildSizingToTheHost() throws {
        final class Slot: LoomNativeSlot {
            let view = LibraryControl().view
        }
        let slot = Slot()
        let child = LibraryControl().view
        slot.view.autoresizesSubviews = false
        slot.view.addSubview(child)
        let document = try LoomCompiler.compile("""
        state stops = [0.25, 0.75]
        Media("slot").frame(width: 160, height: 120).cornerRadius(14, curve: "continuous")
            .mask(stops == nil ? nil : ["verticalFade": stops, "duration": 0.2, "curve": "easeOut"]).id("slot")
        """)
        let view = LoomView(document: document, frame: CGRect(x: 0, y: 0, width: 160, height: 120), trust: .app, rendersInitially: false)
        view.media = { _, _ in slot }
        view.updateNow()
        let mask = try XCTUnwrap(child.layer?.mask as? CAGradientLayer)
        XCTAssertEqual(slot.view.layer?.cornerRadius, 14)
        if #available(macOS 10.15, *) { XCTAssertEqual(slot.view.layer?.cornerCurve, .continuous) }
        XCTAssertEqual(child.frame.width, 300)
        XCTAssertEqual(mask.locations, [0, 0.25, 0.75, 1])
        child.frame.size = CGSize(width: 100, height: 100)
        slot.applySlot(try XCTUnwrap(view.element(id: "slot")))
        XCTAssertEqual(mask.frame, child.bounds)
        set(view, "stops", .list([.double(0.5), .double(0.25)]))
        XCTAssertEqual(mask.locations, [0, 0.5, 0.5, 1])
        XCTAssertEqual(mask.animation(forKey: "locations")?.duration, 0.2)
        set(view, "stops", .null)
        XCTAssertNil(child.layer?.mask)
        let existing = CALayer()
        child.layer?.mask = existing
        slot.applySlot(try XCTUnwrap(view.element(id: "slot")))
        XCTAssertTrue(child.layer?.mask === existing)
    }

    func testMirroringKeepsTheFrameAndLeavesTheLibraryViewAlone() throws {
        let library = LibraryControl()
        let (view, container) = try stage(library)
        let layer = try XCTUnwrap(container.view.layer), inner = try XCTUnwrap(library.view.layer)
        let frame = CGRect(x: 20, y: 10, width: 190, height: 106)
        XCTAssertTrue(library.view.superview === container.view)
        XCTAssertEqual(container.view.frame, frame)
        XCTAssertTrue(CATransform3DIsIdentity(layer.sublayerTransform))
        set(view, "mirrored", .bool(true))
        XCTAssertEqual(container.view.frame, frame)
        XCTAssertEqual(library.view.frame, CGRect(x: 0, y: 0, width: 190, height: 106))
        view.window?.orderFrontRegardless()
        container.view.needsDisplay = true
        view.window?.displayIfNeeded()
        CATransaction.flush()
        XCTAssertTrue(inner.superlayer === layer, "the library's view draws inside the container")
        XCTAssertFalse(CATransform3DIsIdentity(layer.sublayerTransform), "AppKit's display keeps the mirror")
        let left = library.view.layer.map { $0.convert(CGPoint(x: 0, y: 53), to: layer.superlayer) }
        let plain = layer.convert(CGPoint(x: 190, y: 53), to: layer.superlayer)
        XCTAssertEqual(try XCTUnwrap(left).x, plain.x, accuracy: 0.001, "the left edge of the picture is drawn at the right edge")
        XCTAssertTrue(CATransform3DIsIdentity(inner.transform))
        XCTAssertTrue(CATransform3DIsIdentity(layer.transform))
        XCTAssertFalse(inner.masksToBounds)
        XCTAssertEqual(inner.cornerRadius, 0)
        set(view, "big", .bool(true))
        XCTAssertEqual(CGPoint(x: 0, y: 0).applying(CATransform3DGetAffineTransform(layer.sublayerTransform)).x, 240 * (1 - 2 * layer.anchorPoint.x), accuracy: 0.001)
        set(view, "mirrored", .bool(false))
        XCTAssertTrue(CATransform3DIsIdentity(layer.sublayerTransform))
        XCTAssertEqual(container.view.frame, CGRect(x: 20, y: 10, width: 240, height: 106))
    }

    func testCornersClipTheContainerAndMovesSpringBothViews() throws {
        let library = LibraryControl()
        let (view, container) = try stage(library)
        let layer = try XCTUnwrap(container.view.layer)
        XCTAssertEqual(layer.cornerRadius, 12)
        XCTAssertTrue(layer.masksToBounds)
        if #available(macOS 10.15, *) { XCTAssertEqual(layer.cornerCurve, .continuous) }
        set(view, "big", .bool(true))
        XCTAssertEqual(layer.cornerRadius, 20)
        for (layer, key) in [(layer, "bounds"), (layer, "cornerRadius"), (try XCTUnwrap(library.view.layer), "bounds")] {
            let spring = try XCTUnwrap(layer.animation(forKey: key) as? CASpringAnimation, key)
            XCTAssertEqual([spring.mass, spring.stiffness, spring.damping], [3, 1000, 500], key)
        }
    }

    func testMovingWithoutACurveCancelsTheRunningMove() throws {
        let library = LibraryControl()
        let (_, container) = try stage(library)
        let layer = try XCTUnwrap(container.view.layer)
        let inner = try XCTUnwrap(library.view.layer)
        container.move(to: CGRect(x: 40, y: 30, width: 100, height: 60), curve: LoomCurve(kind: .timing("easeInOut"), duration: 1, delay: 0))
        XCTAssertNotNil(layer.animation(forKey: "bounds"))
        XCTAssertNotNil(inner.animation(forKey: "bounds"))
        let target = CGRect(x: 5, y: 5, width: 80, height: 40)
        container.move(to: target, curve: nil)
        XCTAssertEqual(container.view.frame, target)
        for key in ["position", "bounds"] {
            XCTAssertNil(layer.animation(forKey: key), key)
            XCTAssertNil(inner.animation(forKey: key), key)
        }
    }

    func testNoHitAreaUnlessTheControlWantsOne() throws {
        for (policy, hits) in [(LoomNativeHitPolicy.none, false), (.view, true)] {
            let library = LibraryControl(policy)
            let (view, container) = try stage(library)
            let hit = view.hitTest(view.convert(CGPoint(x: 100, y: 60), to: view.superview))
            XCTAssertEqual(hit === view, !hits)
            XCTAssertEqual(container.view.hitTest(container.view.convert(CGPoint(x: 80, y: 50), to: container.view.superview)) != nil, hits)
        }
    }

    func testPlaybackReachesTheWrappedControl() throws {
        let plain = LoomNativeContainer.wrapping(LibraryControl())
        XCTAssertFalse(plain is LoomNativePlaybackControl)
        let player = LibraryPlayer()
        let playback = try XCTUnwrap(LoomNativeContainer.wrapping(player) as? LoomNativePlaybackControl)
        XCTAssertTrue(playback.playsInBackgroundWindow)
        playback.setPlayable(true)
        XCTAssertEqual(player.playable, [true])
    }
}
