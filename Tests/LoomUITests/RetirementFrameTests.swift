import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class RetirementFrameTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() {
        windows.forEach { $0.close() }
        windows = []
        CATransaction.flush()
        super.tearDown()
    }

    private func makeView(_ source: String, structural: Double = 0) throws -> LoomView {
        let view = LoomView(document: try LoomCompiler.compile(source), frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        view.structuralAnimation = structural
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        view.updateNow()
        CATransaction.flush()
        return view
    }

    private let cluster = """
    state items = ["a", "b", "c"]
    HStack(spacing: 0) {
        for b in items key b {
            ZStack { Rect().frame(width: 20, height: 20).fill(.accent) }.frame(width: 40, height: 40).transition("grow|shrink").animation(duration: 0.1, curve: "easeInOut").id(b)
        }
    }
    """

    private let rows = """
    state show = true
    VStack(spacing: 0) { Text("top"); if show { Rect().frame(width: 100, height: 40).fill(.accent).id("gone") }; Text("bottom") }
    """

    private func waitPastAnimations() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
    }

    func testExitingChildLeavesInsideTheNextFrameWhileFramesRun() throws {
        let view = try makeView(cluster)
        let a = try XCTUnwrap(view.element(id: "a")?.renderObject as? LoomLayer)
        let host = try XCTUnwrap(a.superlayer)
        LoomFrameCommit.beginFrames()
        defer { LoomFrameCommit.endFrames() }
        view.runtime.set("items", .list([.string("b"), .string("c")]))
        view.updateNow()
        CATransaction.flush()
        waitPastAnimations()
        XCTAssertTrue(a.superlayer === host, "the exited child left outside a frame")
        LoomFrameCommit.frame(bracket: true) {}
        XCTAssertNil(a.superlayer)
    }

    func testFadedRowLeavesInsideTheNextFrameWhileFramesRun() throws {
        let view = try makeView(rows, structural: 0.1)
        let gone = try XCTUnwrap(view.element(id: "gone")?.renderObject as? LoomLayer)
        let host = try XCTUnwrap(gone.superlayer)
        LoomFrameCommit.beginFrames()
        defer { LoomFrameCommit.endFrames() }
        view.runtime.set("show", .bool(false))
        view.updateNow()
        CATransaction.flush()
        waitPastAnimations()
        XCTAssertTrue(gone.superlayer === host, "the faded row left outside a frame")
        LoomFrameCommit.frame(bracket: true) {}
        XCTAssertNil(gone.superlayer)
    }

    func testRetiredLayersStillLeaveWithoutFrames() throws {
        let view = try makeView(cluster)
        let a = try XCTUnwrap(view.element(id: "a")?.renderObject as? LoomLayer)
        view.runtime.set("items", .list([.string("b"), .string("c")]))
        view.updateNow()
        CATransaction.flush()
        XCTAssertNotNil(a.superlayer)
        waitPastAnimations()
        XCTAssertNil(a.superlayer)
    }

    func testRetiredLayersLeaveWhenFramesStopBeforeTheirFrame() throws {
        let view = try makeView(cluster)
        let a = try XCTUnwrap(view.element(id: "a")?.renderObject as? LoomLayer)
        LoomFrameCommit.beginFrames()
        view.runtime.set("items", .list([.string("b"), .string("c")]))
        view.updateNow()
        CATransaction.flush()
        waitPastAnimations()
        XCTAssertNotNil(a.superlayer)
        LoomFrameCommit.endFrames()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        XCTAssertNil(a.superlayer)
    }
}
