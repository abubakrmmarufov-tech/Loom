import AppKit
import XCTest
import LoomCore
import LoomCompiler
@testable import LoomUI

final class ReorderActivityTests: XCTestCase {
    private func view() throws -> LoomView {
        let source = """
        state rows = ["a", "b", "c"]
        VStack(spacing: 0) {
            for row in rows key row {
                Rect().frame(height: 40).fillWidth().background(.accent).id(row)
            }.onMove { emit("move", from, to) }
        }
        """
        let view = LoomView(document: try LoomCompiler.compile(source), frame: CGRect(x: 0, y: 0, width: 200, height: 120), trust: .app)
        view.updateNow()
        return view
    }

    func testIdlePendingCancelAndUnclaimedRelease() throws {
        let view = try view()
        XCTAssertFalse(view.isReordering)
        view.reorderMouseDown(CGPoint(x: 20, y: 20))
        XCTAssertTrue(view.isReordering)
        XCTAssertFalse(view.reorderMouseUp())
        XCTAssertFalse(view.isReordering)
        view.reorderMouseDown(CGPoint(x: 20, y: 20))
        XCTAssertTrue(view.isReordering)
        view.cancelReorder(revert: true)
        XCTAssertFalse(view.isReordering)
    }

    func testActiveAndLandingRemainOwnedUntilCompletion() throws {
        let view = try view()
        view.reorderMouseDown(CGPoint(x: 20, y: 20))
        XCTAssertTrue(view.reorderMouseDragged(CGPoint(x: 20, y: 70)))
        XCTAssertTrue(view.isReordering)
        XCTAssertTrue(view.reorderMouseDragged(CGPoint(x: 20, y: 85)))
        XCTAssertTrue(view.reorderMouseUp())
        XCTAssertTrue(view.isReordering)
        XCTAssertTrue(view.reorder?.landing == true)
        view.cancelReorder(revert: false)
        XCTAssertFalse(view.isReordering)
    }

    func testContextRefreshRevertsAHeldDragAndCommitsAReleasedDrop() throws {
        let view = try view()
        var events: [String] = []
        view.onEmit = { name, args in events.append(name + ":" + args.map { $0.text }.joined(separator: ",")) }
        var found: Element?
        view.runtime.root.forEachDescendant { if found == nil, $0.kind == .forEach { found = $0 } }
        let list = try XCTUnwrap(found)
        let context = LoomUIContext(theme: .dark, localize: { $0 })
        view.reorderMouseDown(CGPoint(x: 20, y: 20))
        XCTAssertTrue(view.reorderMouseDragged(CGPoint(x: 20, y: 70)))
        XCTAssertTrue(view.reorderMouseDragged(CGPoint(x: 20, y: 85)))
        view.update(context: context)
        XCTAssertFalse(view.isReordering)
        XCTAssertEqual(list.children.map { $0.key.text }, ["a", "b", "c"])
        XCTAssertEqual(events, [])
        view.updateNow()
        view.reorderMouseDown(CGPoint(x: 20, y: 20))
        XCTAssertTrue(view.reorderMouseDragged(CGPoint(x: 20, y: 70)))
        XCTAssertTrue(view.reorderMouseDragged(CGPoint(x: 20, y: 85)))
        XCTAssertTrue(view.reorderMouseUp())
        view.update(context: context)
        XCTAssertFalse(view.isReordering)
        XCTAssertEqual(events, ["move:0,2"])
    }

    func testBecomingBusyCancelsAStartedDrag() throws {
        let source = """
        state rows = ["a", "b", "c"]
        state pending = false
        VStack(spacing: 0) {
            for row in rows key row {
                Rect().frame(height: 40).fillWidth().background(.accent).id(row)
            }.onMove { emit("move", from, to) }
        }.busy(pending)
        """
        let view = LoomView(document: try LoomCompiler.compile(source), frame: CGRect(x: 0, y: 0, width: 200, height: 120), trust: .app)
        view.updateNow()
        var events: [String] = []
        view.onEmit = { name, _ in events.append(name) }
        for dragging in [false, true] {
            view.runtime.set("pending", .bool(false))
            view.updateNow()
            view.reorderMouseDown(CGPoint(x: 20, y: 20))
            if dragging { XCTAssertTrue(view.reorderMouseDragged(CGPoint(x: 20, y: 70))) }
            view.runtime.set("pending", .bool(true))
            view.updateNow()
            XCTAssertFalse(view.isReordering)
            XCTAssertFalse(view.reorderMouseUp())
        }
        XCTAssertEqual(events, [])
    }

    func testARowThatShowsNothingDoesNotStopADrag() throws {
        let source = """
        state rows = ["a", "x", "b", "c"]
        VStack(spacing: 0) {
            for row in rows key row {
                if row != "x" { Rect().frame(height: 40).fillWidth().background(.accent).id(row) }
            }.onMove { emit("move", from, to) }
        }
        """
        let view = LoomView(document: try LoomCompiler.compile(source), frame: CGRect(x: 0, y: 0, width: 200, height: 120), trust: .app)
        view.updateNow()
        var events: [String] = []
        view.onEmit = { name, args in events.append(name + ":" + args.map { $0.text }.joined(separator: ",")) }
        view.reorderMouseDown(CGPoint(x: 20, y: 20))
        XCTAssertTrue(view.reorderMouseDragged(CGPoint(x: 20, y: 70)))
        XCTAssertTrue(view.reorderMouseDragged(CGPoint(x: 20, y: 100)))
        XCTAssertTrue(view.reorderMouseUp())
        view.update(context: LoomUIContext(theme: .dark, localize: { $0 }))
        XCTAssertEqual(events, ["move:0,3"])
    }

    func testRemovingActiveRowClearsActivity() throws {
        let view = try view()
        view.reorderMouseDown(CGPoint(x: 20, y: 20))
        XCTAssertTrue(view.reorderMouseDragged(CGPoint(x: 20, y: 70)))
        XCTAssertTrue(view.isReordering)
        view.runtime.set("rows", .list([.string("z")]))
        view.updateNow()
        XCTAssertFalse(view.isReordering)
    }

    func testInsertingARowAboveADraggedRowCancelsTheDrag() throws {
        let view = try view()
        var events: [String] = []
        view.onEmit = { name, args in events.append(name + ":" + args.map { $0.text }.joined(separator: ",")) }
        view.reorderMouseDown(CGPoint(x: 20, y: 20))
        XCTAssertTrue(view.reorderMouseDragged(CGPoint(x: 20, y: 70)))
        XCTAssertTrue(view.reorderMouseDragged(CGPoint(x: 20, y: 65)))
        view.runtime.set("rows", .list([.string("x"), .string("a"), .string("b"), .string("c")]))
        view.updateNow()
        XCTAssertFalse(view.isReordering)
        XCTAssertFalse(view.reorderMouseUp())
        XCTAssertEqual(events, [])
    }

    func testNativeLandingCompletionClearsActivity() throws {
        let view = try view()
        view.reorderMouseDown(CGPoint(x: 20, y: 20))
        XCTAssertTrue(view.reorderMouseDragged(CGPoint(x: 20, y: 70)))
        XCTAssertTrue(view.reorderMouseDragged(CGPoint(x: 20, y: 85)))
        XCTAssertTrue(view.reorderMouseUp())
        XCTAssertTrue(view.isReordering)
        let ended = expectation(description: "native landing completed")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            CATransaction.flush()
            ended.fulfill()
        }
        wait(for: [ended], timeout: 3)
        XCTAssertFalse(view.isReordering)
    }
}
