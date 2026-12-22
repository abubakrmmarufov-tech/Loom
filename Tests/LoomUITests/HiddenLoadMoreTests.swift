import AppKit
import LoomCompiler
import LoomCore
import XCTest
@testable import LoomUI

final class HiddenLoadMoreTests: XCTestCase {
    func testHiddenScrollDoesNotLoadPagesUntilItIsShown() throws {
        let doc = try LoomCompiler.compile("""
        state hidden = true
        state loading = false
        state revision = 0
        state loads = 0
        VStack {
            Text("Other content")
            VStack {
                ScrollView {
                    Text("Short result")
                }.frame(height: 120).loadMore(id: "items", threshold: 60, loading: loading, token: revision)
            }.hidden(hidden)
        }
        on loadMore(id) { if id == "items" { loads = loads + 1 } }
        """)
        let frame = NSRect(x: 0, y: 0, width: 300, height: 240)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = LoomView(document: doc, frame: frame)
        window.contentView = view
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "loads"), .int(0))

        view.runtime.set("hidden", .bool(false))
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "loads"), .int(1))

        view.runtime.set("hidden", .bool(true))
        view.runtime.set("loading", .bool(true))
        view.updateNow()
        view.runtime.set("loading", .bool(false))
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "loads"), .int(1))

        view.runtime.set("hidden", .bool(false))
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "loads"), .int(2))

        view.runtime.set("hidden", .bool(true))
        view.runtime.set("revision", .int(1))
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "loads"), .int(2))

        view.runtime.set("hidden", .bool(false))
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "loads"), .int(3))
    }

    func testListsWithoutIdsEachLoadOnce() throws {
        let doc = try LoomCompiler.compile("""
        state loads = 0
        VStack {
            ScrollView {
                Text("First")
            }.frame(height: 100).loadMore(token: 1)
            ScrollView {
                Text("Second")
            }.frame(height: 100).loadMore(token: 2)
        }
        on loadMore(id) { loads = loads + 1 }
        """)
        let frame = NSRect(x: 0, y: 0, width: 300, height: 240)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = LoomView(document: doc, frame: frame)
        window.contentView = view
        view.updateNow()
        view.checkLoadMore()
        view.checkLoadMore()
        XCTAssertEqual(view.runtime.value(of: "loads"), .int(2))
    }
}
