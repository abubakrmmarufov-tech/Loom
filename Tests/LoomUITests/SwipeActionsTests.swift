import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class SwipeActionsTests: XCTestCase {
    static let source = """
    state items = []
    ScrollView {
        List(spacing: 0) {
            for item in items key item.id {
                Rect().fill(.card).frame(height: 62).fillWidth()
                    .reveal(leading: [["id": "read", "title": "Read", "color": "#8e8e93"]], trailing: [["id": "pin", "title": "Pin", "color": "#34c759"], ["id": "delete", "title": "Delete", "color": "#ff3b30", "destructive": true], ["id": "archive", "title": "Archive", "color": "#8e8e93", "fill": true]], surface: "#e5e5ea") { emit("reveal", item.id, action) }
            }
        }
    }
    """

    func make(source: String = SwipeActionsTests.source, media: LoomNativeControlFactory? = nil) throws -> (LoomView, NSWindow, Box) {
        let doc = try Document(data: LoomCompiler.compile(source).encoded())
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 400, height: 600))
        view.media = media
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.runtime.set("items", .list((0..<20).map { .record(["id": .int($0)]) }))
        view.updateNow()
        let box = Box()
        view.onEmit = { [weak box] name, args in box?.events.append((name, args)) }
        return (view, window, box)
    }

    final class Box { var events: [(String, [Value])] = [] }

    private final class NativeMedia: LoomNativeControl {
        let view = NSView()

        func update(_ element: Element, theme: LoomTheme, animated: Bool) {}
    }

    static func waitForSimulation() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }

    func row(_ view: LoomView, _ i: Int) -> CALayer? {
        view.runtime.lazyForEaches.first?.lazyRows?[i]?.children.first?.renderObject as? CALayer
    }

    func testCompilesToRevealProps() throws {
        let doc = try Document(data: LoomCompiler.compile(Self.source).encoded())
        let props = doc.nodes.flatMap { $0.props.map(\.key) }
        XCTAssertTrue(props.contains(.reveal))
        XCTAssertTrue(props.contains(.onReveal))
        XCTAssertThrowsError(try LoomCompiler.compile("Rect().reveal(sideways: []) { }"))
    }

    func testDragOffsetsFollowMotionAndSettleIsKeyframed() throws {
        let (view, window, _) = try make()
        defer { window.close() }
        let layer = try XCTUnwrap(row(view, 1))
        XCTAssertTrue(view.beginReveal(at: CGPoint(x: 200, y: 62 + 30), direction: -1))
        let s = try XCTUnwrap(view.revealSession)
        XCTAssertEqual(s.options.map(\.id), ["pin", "delete", "archive"])
        view.updateReveal(translation: -60, velocity: 0)
        XCTAssertEqual(layer.transform.m41, -60, accuracy: 0.001)
        XCTAssertEqual(s.container.bounds.width, 60, accuracy: 0.001)
        XCTAssertTrue(s.container.superlayer === layer)
        XCTAssertEqual(layer.convert(s.container.position, to: layer.superlayer).x, 340, accuracy: 0.001)
        XCTAssertNil(layer.animation(forKey: "loom.reveal.transform"))
        view.updateReveal(translation: -150, velocity: 0)
        view.endReveal(translation: -150, velocity: 0)
        XCTAssertNil(layer.animation(forKey: "loom.reveal.transform"), "the settle is simulated once per run loop pass, after the input handlers")
        XCTAssertEqual(layer.transform.m41, -150, accuracy: 0.001)
        Self.waitForSimulation()
        XCTAssertNotNil(layer.animation(forKey: "loom.reveal.transform"), "settle runs as a keyframe animation")
        let open = s.motion.parameters.openDistance
        XCTAssertGreaterThan(open, 60)
        XCTAssertEqual(layer.transform.m41, -CGFloat((open * 2).rounded() / 2), accuracy: 0.001, "the model is the rest state")
        let a = try XCTUnwrap(layer.animation(forKey: "loom.reveal.transform") as? CAKeyframeAnimation)
        XCTAssertGreaterThan(a.duration, 0.3)
        XCTAssertEqual(a.keyPath, "transform.translation.x", "a translation-only track animates one number")
        XCTAssertEqual((a.values?.first as? NSNumber)?.doubleValue ?? 0, -150, accuracy: 0.001)
    }

    func testAnimatedIconsStopWhenTheirButtonsGoAway() throws {
        let source = """
        state items = []
        state actions = [["id": "pin", "title": "Pin"]]
        ScrollView {
            List(spacing: 0) {
                for item in items key item.id {
                    Rect().frame(height: 62).fillWidth().reveal(trailing: actions) { }
                }
            }
        }
        """
        final class Playback { var playing = false }
        for replaced in [false, true] {
            let (view, window, _) = try make(source: source)
            defer { window.close() }
            var icons: [Playback] = []
            view.makeRevealIcon = { _, _, side, _ in
                let playback = Playback()
                icons.append(playback)
                return LoomRevealIcon(layer: CALayer(), size: CGSize(width: side, height: side), verticalOffset: 0) { playback.playing = $0 }
            }
            XCTAssertTrue(view.beginReveal(at: CGPoint(x: 200, y: 30), direction: -1))
            view.updateReveal(translation: -80, velocity: 0)
            view.endReveal(translation: -80, velocity: 0)
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            let first = try XCTUnwrap(icons.first)
            XCTAssertTrue(first.playing)
            if replaced {
                view.runtime.set("actions", .list([.record(["id": .string("pin"), "title": .string("Unpin")])]))
                view.updateNow()
                XCTAssertEqual(icons.count, 2)
            } else {
                view.finishAllReveals()
            }
            XCTAssertFalse(first.playing)
        }
    }

    func testNativeMediaTracksSwipeAcrossRenderAndSettle() throws {
        let source = """
        state items = []
        state dimmed = false
        ScrollView {
            List(spacing: 0) {
                for item in items key item.id {
                    ZStack(alignment: .topLeading) {
                        Media("sample").frame(width: 30, height: 30).margin(leading: 120)
                            .id("media." + str(item.id)).opacity(dimmed ? 0.5 : 1)
                    }.frame(height: 62).fillWidth()
                        .reveal(trailing: [["id": "pin", "title": "Pin"]], trailingInset: 1, surface: "#e5e5ea") { }
                }
            }
        }
        """
        let (view, window, _) = try make(source: source, media: { _, _ in NativeMedia() })
        defer { window.close() }
        view.hostedViewsFollowScroll = true
        view.updateNow()
        let element = try XCTUnwrap(view.element(id: "media.1"))
        let native = try XCTUnwrap(view.nativeView(for: element))
        let rowLayer = try XCTUnwrap(row(view, 1))
        let baselineX = native.frame.minX

        XCTAssertTrue(view.beginReveal(at: CGPoint(x: 200, y: 92), direction: -1))
        let session = try XCTUnwrap(view.revealSession)
        XCTAssertTrue(session.surface?.superlayer === rowLayer)
        XCTAssertEqual(session.size.width, rowLayer.bounds.width - 1)

        view.updateReveal(translation: -41, velocity: 0)
        XCTAssertEqual(native.frame.minX, baselineX - 41)
        view.runtime.set("dimmed", .bool(true))
        view.updateNow()
        XCTAssertEqual(native.frame.minX, baselineX - 41)

        view.endReveal(translation: -41, velocity: 0)
        Self.waitForSimulation()
        let nativeSettle = try XCTUnwrap(native.layer?.animation(forKey: "loom.reveal.nativePosition") as? CAKeyframeAnimation)
        let rowSettle = try XCTUnwrap(rowLayer.animation(forKey: "loom.reveal.transform") as? CAKeyframeAnimation)
        XCTAssertEqual(nativeSettle.duration, rowSettle.duration)
        XCTAssertEqual(nativeSettle.keyTimes, rowSettle.keyTimes)
        XCTAssertEqual(native.frame.minX, baselineX + rowLayer.transform.m41)
        XCTAssertEqual((nativeSettle.values?.first as? NSNumber)?.doubleValue ?? 0, -41 - rowLayer.transform.m41)

        view.closeReveal(animated: false)
        XCTAssertEqual(native.frame.minX, baselineX)
        XCTAssertNil(native.layer?.animation(forKey: "loom.reveal.nativePosition"))
    }

    func testSurfaceOfAFlattenedRowSitsBelowTheRowAndFollowsIt() throws {
        let source = """
        state items = []
        ScrollView {
            List(spacing: 0) {
                for item in items key item.id {
                    ZStack(alignment: .topLeading) {
                        Text("Channel " + str(item.id)).margin(leading: 70, top: 10)
                    }.frame(height: 62).fillWidth()
                        .reveal(trailing: [["id": "pin", "title": "Pin"]], trailingInset: 1, surface: "#e5e5ea") { }
                }
            }
        }
        """
        let (view, window, _) = try make(source: source)
        defer { window.close() }
        let rowLayer = try XCTUnwrap(row(view, 1))
        XCTAssertTrue(rowLayer is FlatLayer)
        XCTAssertFalse(rowLayer.masksToBounds)
        let parent = try XCTUnwrap(rowLayer.superlayer)

        XCTAssertTrue(view.beginReveal(at: CGPoint(x: 200, y: 92), direction: -1))
        let session = try XCTUnwrap(view.revealSession)
        XCTAssertTrue(session.container.superlayer === rowLayer)
        view.updateReveal(translation: -41, velocity: 0)
        let surface = try XCTUnwrap(session.surface)
        XCTAssertTrue(surface.superlayer === parent)
        let surfaceIndex = try XCTUnwrap(parent.sublayers?.firstIndex(of: surface))
        let rowIndex = try XCTUnwrap(parent.sublayers?.firstIndex(of: rowLayer))
        XCTAssertLessThan(surfaceIndex, rowIndex)
        XCTAssertEqual(surface.position.x, session.rowOrigin.x + 3, accuracy: 0.001)
        XCTAssertEqual(surface.position.y, session.rowOrigin.y + 3, accuracy: 0.001)
        XCTAssertEqual(rowLayer.transform.m41, -41, accuracy: 0.001)
        XCTAssertEqual(surface.transform.m41, rowLayer.transform.m41, accuracy: 0.001)

        view.endReveal(translation: -41, velocity: 0)
        Self.waitForSimulation()
        XCTAssertNotEqual(rowLayer.transform.m41, 0)
        XCTAssertEqual(surface.transform.m41, rowLayer.transform.m41, accuracy: 0.001)

        view.closeReveal(animated: false)
        XCTAssertNil(surface.superlayer)
        XCTAssertEqual(rowLayer.transform.m41, 0)
    }

    func testOpenSwipeRefreshesActionVariantsAndResetsOnAChangedStructure() throws {
        let source = """
        state items = []
        state actions = []
        state disabled = false
        ScrollView {
            List(spacing: 0) {
                for item in items key item.id {
                    Rect().frame(height: 62).fillWidth().disabled(disabled).reveal(trailing: actions) { }
                }
            }
        }
        """
        let (view, window, _) = try make(source: source)
        defer { window.close() }
        func updateAction(_ id: String, title: String, group: String, destructive: Bool = false) {
            view.runtime.set("actions", .list([.record([
                "id": .string(id), "title": .string(title), "animationGroup": .string(group),
                "destructive": .bool(destructive),
            ])]))
            view.updateNow()
        }
        updateAction("pin", title: "Pin", group: "pin")
        XCTAssertTrue(view.beginReveal(at: CGPoint(x: 200, y: 30), direction: -1))
        view.updateReveal(translation: -44, velocity: 0)
        view.endReveal(translation: -44, velocity: 0)
        let session = try XCTUnwrap(view.revealSession)
        XCTAssertTrue(view.isRevealOpen)

        updateAction("unpin", title: "Unpin this conversation", group: "pin")
        XCTAssertTrue(view.revealSession === session)
        XCTAssertTrue(view.isRevealOpen)
        XCTAssertEqual(session.buttons.first?.option.id, "unpin")
        XCTAssertEqual(session.motion.body.target, session.motion.parameters.openDistance)

        updateAction("delete", title: "Delete", group: "delete", destructive: true)
        XCTAssertNil(view.revealSession)
        XCTAssertNil(session.container.superlayer)

        XCTAssertTrue(view.beginReveal(at: CGPoint(x: 200, y: 30), direction: -1))
        view.runtime.set("disabled", .bool(true))
        view.updateNow()
        XCTAssertNil(view.revealSession)
        XCTAssertFalse(view.beginReveal(at: CGPoint(x: 200, y: 30), direction: -1))
    }

    func testRubberBandBeyondConfirmationAndCommit() throws {
        let (view, window, box) = try make()
        defer { window.close() }
        XCTAssertTrue(view.beginReveal(at: CGPoint(x: 200, y: 30), direction: -1))
        let s = try XCTUnwrap(view.revealSession)
        let c = s.motion.parameters.confirmationDistance
        view.updateReveal(translation: -CGFloat(c - 10), velocity: 0)
        XCTAssertFalse(s.motion.isArmed)
        view.updateReveal(translation: -CGFloat(c + 100), velocity: 0)
        XCTAssertTrue(s.motion.isArmed)
        XCTAssertLessThan(s.motion.body.target, c + 100 + s.motion.parameters.armedDistance - c, "rubber band")
        view.endReveal(translation: -CGFloat(c + 100), velocity: 0)
        XCTAssertEqual(box.events.first?.0, "reveal")
        XCTAssertEqual(box.events.first?.1.last, .string("archive"))
        XCTAssertEqual(s.motion.state, .filling, "the archive action fills")
    }

    func testTapOnButtonAndCloseFreesLayers() throws {
        let (view, window, box) = try make()
        defer { window.close() }
        XCTAssertTrue(view.beginReveal(at: CGPoint(x: 200, y: 30), direction: -1))
        view.updateReveal(translation: -150, velocity: 0)
        view.endReveal(translation: -150, velocity: 0)
        let s = try XCTUnwrap(view.revealSession)
        Self.waitForSimulation()
        s.catchUp(to: CACurrentMediaTime() + 5)
        view.settleReveal(s, s.time)
        let pin = s.buttons[0]
        XCTAssertGreaterThan(pin.slot.opacity, 0.1)
        let p = view.content.convert(CGPoint(x: pin.slot.frame.midX, y: pin.slot.frame.midY), from: s.container)
        XCTAssertTrue(view.revealMouseDown(p))
        XCTAssertTrue(view.revealMouseUp(p))
        XCTAssertEqual(box.events.first?.1.last, .string("pin"))
        weak let container = s.container
        Self.waitForSimulation()
        s.catchUp(to: CACurrentMediaTime() + 5)
        view.settleReveal(s, s.time)
        XCTAssertNil(view.revealSession)
        XCTAssertNil(container?.superlayer)
    }

    func testSwipeSessionIsFreedWithTheView() throws {
        weak var weakView: LoomView?
        weak var weakSession: LoomSwipeSession?
        try autoreleasepool {
            let (view, window, _) = try make()
            XCTAssertTrue(view.beginReveal(at: CGPoint(x: 200, y: 30), direction: -1))
            view.updateReveal(translation: -100, velocity: 0)
            view.endReveal(translation: -100, velocity: 400)
            Self.waitForSimulation()
            weakSession = view.revealSession
            weakView = view
            window.contentView = nil
            window.close()
        }
        let deadline = Date().addingTimeInterval(5)
        while (weakView != nil || weakSession != nil) && Date() < deadline {
            autoreleasepool { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        }
        XCTAssertNil(weakView, "LoomView with an open swipe leaked")
        XCTAssertNil(weakSession, "swipe session leaked")
    }

    func testSimulationCostIsSmall() throws {
        let (view, window, _) = try make()
        defer { window.close() }
        XCTAssertTrue(view.beginReveal(at: CGPoint(x: 200, y: 30), direction: -1))
        let t0 = CACurrentMediaTime()
        for i in 0..<100 { view.updateReveal(translation: -CGFloat(i * 3), velocity: 0) }
        let perEvent = (CACurrentMediaTime() - t0) / 100
        let t1 = CACurrentMediaTime()
        view.endReveal(translation: -300, velocity: 0)
        let settle = CACurrentMediaTime() - t1
        let t2 = CACurrentMediaTime()
        Self.waitForSimulation()
        print("swipe: deferred simulation \(String(format: "%.3f", (CACurrentMediaTime() - t2) * 1000)) ms")
        print("swipe: per drag event \(String(format: "%.3f", perEvent * 1000)) ms, settle \(String(format: "%.3f", settle * 1000)) ms")
        XCTAssertLessThan(settle, 0.05)
    }

    func testStreamingDragSetsPropertiesAndKeyframesOnlyWhenInputPauses() throws {
        let (view, window, _) = try make()
        defer { window.close() }
        XCTAssertTrue(view.beginReveal(at: CGPoint(x: 200, y: 30), direction: -1))
        let s = try XCTUnwrap(view.revealSession)
        func reveal() -> [CAAnimation] { s.buttons.flatMap { b in [b.slot, b.background, b.title, b.icon].compactMap { l in l.animationKeys()?.filter { $0.hasPrefix("loom.reveal.") }.compactMap { l.animation(forKey: $0) } } }.flatMap { $0 } }
        for i in 1...12 {
            view.updateReveal(translation: -CGFloat(i * 10), velocity: 0)
            XCTAssertTrue(reveal().isEmpty, "no keyframes while events stream")
            XCTAssertTrue(s.idlePending)
        }
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline, s.rest == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        XCTAssertNotNil(s.rest, "a pause hands the remaining motion to Core Animation")
        let animated = s.buttons.compactMap { $0.slot.animation(forKey: "loom.reveal.opacity") as? CAKeyframeAnimation }
        XCTAssertFalse(animated.isEmpty, "the buttons' springs run after the pause")
        for a in animated {
            XCTAssertEqual(a.values?.count, a.keyTimes?.count)
            XCTAssertLessThan(a.values?.count ?? 0, Int(a.duration * LoomSwipeSession.frameRate) + 1, "keyframes are decimated")
        }
        XCTAssertTrue(s.rest?.motion.isAtRest ?? false, "a pause simulates to rest")
        view.updateReveal(translation: -130, velocity: 0)
        XCTAssertTrue(reveal().isEmpty, "the next event takes the layers back from the keyframes")
        XCTAssertEqual(s.motion.state, .dragging)
    }

    func testStartingAnotherRowClosesTheOpenOneAnimated() throws {
        let (view, window, _) = try make()
        defer { window.close() }
        XCTAssertTrue(view.beginReveal(at: CGPoint(x: 200, y: 30), direction: -1))
        view.updateReveal(translation: -150, velocity: 0)
        view.endReveal(translation: -150, velocity: 0)
        let first = try XCTUnwrap(view.revealSession)
        Self.waitForSimulation()
        first.catchUp(to: CACurrentMediaTime() + 5)
        view.settleReveal(first, first.time)
        XCTAssertTrue(first.motion.isAtRest)
        let firstRow = try XCTUnwrap(first.row)
        XCTAssertTrue(view.beginReveal(at: CGPoint(x: 200, y: 62 + 30), direction: -1))
        let second = try XCTUnwrap(view.revealSession)
        XCTAssertFalse(first === second)
        XCTAssertEqual(view.closingReveals.count, 1)
        XCTAssertNotNil(first.container.superlayer, "the open row closes with its animation instead of being removed")
        XCTAssertEqual(first.motion.body.target, 0)
        Self.waitForSimulation()
        let close = try XCTUnwrap(firstRow.animation(forKey: "loom.reveal.transform") as? CAKeyframeAnimation)
        XCTAssertGreaterThan(close.duration, 0.3)
        XCTAssertEqual(firstRow.transform.m41, 0, accuracy: 0.001, "the model is the closed state")
        XCTAssertTrue(view.beginReveal(at: CGPoint(x: 200, y: 30), direction: -1), "swiping the closing row again takes it back")
        XCTAssertTrue(view.revealSession === first)
        XCTAssertEqual(view.closingReveals.count, 1)
        XCTAssertTrue(view.closingReveals.first === second)
        second.catchUp(to: CACurrentMediaTime() + 5)
        view.settleReveal(second, second.time)
        XCTAssertTrue(view.closingReveals.isEmpty, "a closed row is removed")
        XCTAssertNil(second.container.superlayer)
    }
}
