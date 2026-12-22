import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

private final class CommitProbe {
    private let layer = CALayer()
    private var marks = 0

    func mark() {
        marks += 1
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.duration = 60
        layer.add(animation, forKey: "mark\(marks)")
    }

    var marked: Bool { marks > 0 }

    var pendingMarks: Int {
        (1 ... max(1, marks)).filter { key in
            guard let animation = layer.animation(forKey: "mark\(key)") else { return false }
            return animation.beginTime == 0
        }.count
    }

    var committedMarks: Int { marks - pendingMarks }
}

private final class ProbeRow: LoomNativeControl {
    let view = NSView()
    var onUpdate: (() -> Void)?
    var onRelease: (() -> Void)?

    func update(_ element: Element, theme: LoomTheme, animated: Bool) {
        onUpdate?()
    }

    deinit { onRelease?() }
}

final class ScrollFrameCommitTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() {
        windows.forEach { $0.close() }
        windows = []
        CATransaction.flush()
        super.tearDown()
    }

    private func makeView(rows: Int, make: @escaping () -> ProbeRow) throws -> (LoomView, Element) {
        let doc = try LoomCompiler.compile("""
        state rows = []
        state rowHeight = 50
        ScrollView {
            List(spacing: 0) {
                for r in rows key r { Media("row:\\(r)").frame(height: rowHeight).fillWidth().id("m\\(r)") }
            }
        }
        """)
        let view = LoomView(document: try Document(data: doc.encoded()), frame: NSRect(x: 0, y: 0, width: 300, height: 400))
        view.media = { _, _ in make() }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 400), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        view.runtime.set("rows", .list((1 ... rows).map { .int($0) }))
        view.updateNow()
        CATransaction.flush()
        let scroll = try XCTUnwrap(view.firstScroll())
        XCTAssertGreaterThan(scroll.contentSize.height, scroll.frame.height)
        return (view, scroll)
    }

    private func nativeCount(_ view: LoomView) -> Int {
        var count = 0
        view.runtime.root.forEachDescendant { e in
            if e.kind == .media, view.nativeView(for: e) != nil { count += 1 }
        }
        return count
    }

    func testProbeSeesAnOutermostExplicitTransactionCommit() {
        let probe = CommitProbe()
        CATransaction.flush()
        CATransaction.begin()
        probe.mark()
        CATransaction.commit()
        XCTAssertEqual(probe.committedMarks, 1)

        let joined = CommitProbe()
        CATransaction.flush()
        CATransaction.setValue(true, forKey: "loom.test.join")
        CATransaction.begin()
        joined.mark()
        CATransaction.commit()
        XCTAssertEqual(joined.pendingMarks, 1)
        CATransaction.flush()
        XCTAssertEqual(joined.committedMarks, 1)
    }

    func testJoiningFrameCommitsWithTheRunLoop() {
        let probe = CommitProbe()
        CATransaction.flush()
        LoomFrameCommit.frame(bracket: true) { probe.mark() }
        XCTAssertEqual(probe.pendingMarks, 1, "a bracketed frame committed on its own instead of with the run loop")
        CATransaction.flush()
        XCTAssertEqual(probe.committedMarks, 1)
    }

    func testUnbracketedFrameCommitsWithTheRunLoop() {
        let probe = CommitProbe()
        CATransaction.flush()
        LoomFrameCommit.frame {
            CATransaction.begin()
            probe.mark()
            CATransaction.commit()
        }
        XCTAssertEqual(probe.pendingMarks, 1, "a frame with nothing to drain committed its transaction on its own")
        CATransaction.flush()
        XCTAssertEqual(probe.committedMarks, 1)
    }

    func testJoiningFrameRunsDeferredWorkInTheRunLoopCommit() {
        let probe = CommitProbe()
        LoomFrameCommit.beginFrames()
        XCTAssertTrue(LoomFrameCommit.deferWork { probe.mark() })
        CATransaction.flush()
        LoomFrameCommit.frame { probe.mark() }
        LoomFrameCommit.endFrames()
        XCTAssertEqual(probe.pendingMarks, 2, "deferred frame work committed on its own instead of with the run loop")
        CATransaction.flush()
        XCTAssertEqual(probe.committedMarks, 2)
    }

    func testScaleAcrossWindowsJoinsOneRunLoopCommit() throws {
        let probe = CommitProbe()
        let controller = LoomWindowScale()
        let doc = try LoomCompiler.compile("Text(\"Hello\").fillWidth()")
        for _ in 0..<2 {
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            windows.append(window)
            controller.install(on: window, percent: 100) { _ in .zero }
            let root = try XCTUnwrap(window.contentView)
            let view = LoomView(document: doc, frame: root.bounds)
            view.autoresizingMask = [.width, .height]
            root.addSubview(view)
            controller.attach(view, to: window)
            view.updateNow()
            view.onFrameSizeChange = { _, _ in probe.mark() }
        }
        CATransaction.flush()
        controller.setPercent(200)
        XCTAssertEqual(probe.pendingMarks, 2)
        XCTAssertEqual(probe.committedMarks, 0)
        CATransaction.flush()
        XCTAssertEqual(probe.committedMarks, 2)
    }

    func testScrollWithHostedViewsCommitsOnceWithTheRunLoop() throws {
        let probe = CommitProbe()
        let (view, scroll) = try makeView(rows: 40) { ProbeRow() }
        XCTAssertGreaterThan(nativeCount(view), 0)
        view.onScroll = { _ in probe.mark() }
        for step in 1 ... 6 {
            CATransaction.flush()
            view.scroll(scroll, by: 37)
            XCTAssertEqual(probe.pendingMarks, 1, "scroll step \(step) with hosted views committed on its own")
            CATransaction.flush()
            XCTAssertEqual(probe.pendingMarks, 0)
        }
        XCTAssertEqual(probe.committedMarks, 6)
    }

    func testScrollFrameDrainingDeliveriesCommitsWithTheRunLoop() throws {
        let probe = CommitProbe()
        let doc = try LoomCompiler.compile("""
        state rows = []
        ScrollView {
            List(spacing: 0) {
                for r in rows key r { Text("Row \\(r)").frame(height: 50).fillWidth().id("t\\(r)") }
            }
        }
        """)
        let view = LoomView(document: try Document(data: doc.encoded()), frame: NSRect(x: 0, y: 0, width: 300, height: 400))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 400), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        view.runtime.set("rows", .list((1 ... 40).map { .int($0) }))
        view.updateNow()
        let scroll = try XCTUnwrap(view.firstScroll())
        XCTAssertEqual(nativeCount(view), 0)
        LoomView.beginFrameBatching()
        defer { LoomView.endFrameBatching() }
        for step in 1 ... 3 {
            CATransaction.flush()
            LoomFrameCommit.deliver { probe.mark() }
            view.scroll(scroll, by: 37)
            XCTAssertEqual(probe.pendingMarks, 1, "scroll step \(step) drained its deliveries in a commit of its own")
            CATransaction.flush()
            XCTAssertEqual(probe.pendingMarks, 0)
        }
        XCTAssertEqual(probe.committedMarks, 3)
    }

    func testPrefetchQueuedBeforeFramesStartWaitsForTheNextFrame() throws {
        let (view, _) = try makeView(rows: 400) { ProbeRow() }
        view.runtime.set("rowHeight", .int(40))
        view.updateNow()
        XCTAssertTrue(view.hasPendingPrefetch)
        let passes = view.metrics.idlePasses
        LoomFrameCommit.beginFrames()
        defer { LoomFrameCommit.endFrames() }
        RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        XCTAssertEqual(view.metrics.idlePasses, passes)
        LoomFrameCommit.frame {}
        XCTAssertEqual(view.metrics.idlePasses, passes + 1)
    }

    func testUpdateWithHostedViewsCommitsOnceWithTheRunLoop() throws {
        let probe = CommitProbe()
        var probing = false
        let (view, _) = try makeView(rows: 40) {
            let row = ProbeRow()
            row.onUpdate = { if probing { probe.mark() } }
            return row
        }
        XCTAssertGreaterThan(nativeCount(view), 0)
        CATransaction.flush()
        probing = true
        view.runtime.set("rowHeight", .int(60))
        view.updateNow()
        probing = false
        XCTAssertTrue(probe.marked, "no hosted view was updated")
        XCTAssertEqual(probe.committedMarks, 0, "an update with hosted views committed on its own")
        CATransaction.flush()
        XCTAssertEqual(probe.pendingMarks, 0)
    }

    func testRetiredControlsReleaseInsideTheNextScrollFrameCommit() throws {
        let probe = CommitProbe()
        var released = 0
        var releasing = false
        let (view, scroll) = try makeView(rows: 200) {
            let row = ProbeRow()
            row.onRelease = {
                released += 1
                if releasing { probe.mark() }
            }
            return row
        }
        LoomView.beginFrameBatching()
        defer { LoomView.endFrameBatching() }
        CATransaction.flush()
        view.scroll(scroll, by: 3000)
        CATransaction.flush()
        let releasedWhileScrolling = released
        XCTAssertEqual(probe.committedMarks, 0)
        releasing = true
        view.scroll(scroll, by: 37)
        releasing = false
        XCTAssertGreaterThan(released, releasedWhileScrolling, "rows that left the viewport were not released in the next scroll frame")
        XCTAssertTrue(probe.marked)
        XCTAssertEqual(probe.committedMarks, 0, "releasing retired controls committed on its own instead of with the scroll frame")
        CATransaction.flush()
        XCTAssertEqual(probe.pendingMarks, 0)
    }
}
