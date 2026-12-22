import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class LazyAppearanceTests: XCTestCase {
    var windows: [NSWindow] = []

    override func tearDown() {
        windows.forEach { $0.contentView = nil; $0.close() }
        windows = []
    }

    private func makeView() throws -> LoomView {
        let doc = try Document(data: LoomCompiler.compile("""
        state items = range(0, 300)
        state appeared = []
        state disappeared = []
        state tick = 0
        ScrollView {
            LazyGrid(columns: 3, spacing: 2, cellHeight: 60) {
                for it in items key it {
                    Text("\\(it) \\(tick)").frame(height: 60)
                        .onAppear { appeared = appeared + [it] }
                        .onDisappear { disappeared = disappeared + [it] }
                        .id("tile-\\(it)")
                }
            }
        }.frame(width: 300, height: 300)
        """).encoded())
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 300, height: 300))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        view.updateNow()
        return view
    }

    private func ints(_ view: LoomView, _ name: String) -> [Int] {
        if case let .list(items)? = view.runtime.value(of: name) { return items.compactMap { $0.asInt } }
        return []
    }

    private func realizedKeys(_ view: LoomView) -> Set<Int> {
        guard let grid = view.runtime.lazyForEaches.first else { return [] }
        return Set(grid.children.compactMap { view.runtime.rowKey(of: $0)?.asInt })
    }

    func testEveryRealizedItemAppearsOnceAndNeverRealizedOnesDoNot() throws {
        let view = try makeView()
        let appeared = ints(view, "appeared")
        XCTAssertFalse(appeared.isEmpty)
        XCTAssertEqual(Set(appeared), realizedKeys(view))
        XCTAssertEqual(appeared.count, Set(appeared).count)
        XCTAssertFalse(appeared.contains(299))
        XCTAssertEqual(ints(view, "disappeared"), [])
    }

    func testRerenderingWithTheSameKeysFiresNothing() throws {
        let view = try makeView()
        let before = ints(view, "appeared")
        view.runtime.set("tick", .int(1))
        view.updateNow()
        view.runtime.set("tick", .int(2))
        view.updateNow()
        XCTAssertEqual(ints(view, "appeared"), before)
        XCTAssertEqual(ints(view, "disappeared"), [])
    }

    func testAnUnrealizedItemDisappearsAndAppearsAgainWhenRealized() throws {
        let view = try makeView()
        let grid = try XCTUnwrap(view.runtime.lazyForEaches.first)
        let count = ints(view, "appeared").count
        view.runtime.unrealize(grid, row: 0)
        view.flushLazyAppearances()
        XCTAssertEqual(ints(view, "disappeared"), [0])
        view.runtime.realize(grid, row: 0)
        view.flushLazyAppearances()
        XCTAssertEqual(ints(view, "appeared").count, count + 1)
        XCTAssertEqual(ints(view, "appeared").last, 0)
    }

    func testRemovedItemsDisappear() throws {
        let view = try makeView()
        view.runtime.set("items", .list((2..<300).map { .int($0) }))
        view.updateNow()
        XCTAssertEqual(Set(ints(view, "disappeared")), [0, 1])
        XCTAssertEqual(Set(ints(view, "appeared")), realizedKeys(view).union([0, 1]))
    }

    func testRowsSharingAKeyAppearOnce() throws {
        let doc = try Document(data: LoomCompiler.compile("""
        state items = [0, 0, 1, 2]
        state appeared = []
        state disappeared = []
        ScrollView {
            LazyVStack {
                for it in items key it {
                    Text("\\(it)").frame(height: 60)
                        .onAppear { appeared = appeared + [it] }
                        .onDisappear { disappeared = disappeared + [it] }
                }
            }
        }.frame(width: 300, height: 300)
        """).encoded())
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 300, height: 300))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        view.updateNow()
        XCTAssertEqual(ints(view, "appeared"), [0, 1, 2])
        view.runtime.set("items", .list([0, 0, 1].map { .int($0) }))
        view.updateNow()
        XCTAssertEqual(ints(view, "appeared"), [0, 1, 2])
        XCTAssertEqual(ints(view, "disappeared"), [2])
    }

    func testAConditionalViewInsideARealizedRowAppearsAndDisappearsWithIt() throws {
        let doc = try Document(data: LoomCompiler.compile("""
        state items = range(0, 2)
        state open = false
        state log = []
        ScrollView {
            LazyVStack {
                for it in items key it {
                    VStack {
                        if open { Text("details").onAppear { log = log + ["in"] }.onDisappear { log = log + ["out"] } }
                    }.frame(height: 60)
                }
            }
        }.frame(width: 300, height: 300)
        """).encoded())
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 300, height: 300))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        view.updateNow()
        func log() -> [String] { (view.runtime.value(of: "log")?.asList ?? []).map { $0.text } }
        XCTAssertEqual(log(), [])
        view.runtime.set("open", .bool(true))
        view.updateNow()
        XCTAssertEqual(log(), ["in", "in"])
        view.runtime.set("open", .bool(false))
        view.updateNow()
        XCTAssertEqual(log(), ["in", "in", "out", "out"])
    }
}

final class ViewAppearanceTests: XCTestCase {
    func testAConditionalViewAppearsAndDisappearsOncePerCreation() throws {
        let doc = try Document(data: LoomCompiler.compile("""
        state open = false
        state tick = 0
        state log = []
        VStack {
            Text("\\(tick)")
            if open { Text("details").onAppear { log = log + ["in"] }.onDisappear { log = log + ["out"] }.id("details") }
        }
        """).encoded())
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        view.updateNow()
        func log() -> [String] { (view.runtime.value(of: "log")?.asList ?? []).map { $0.text } }
        XCTAssertEqual(log(), [])
        view.runtime.set("open", .bool(true))
        view.updateNow()
        view.runtime.set("tick", .int(1))
        view.updateNow()
        XCTAssertEqual(log(), ["in"])
        view.runtime.set("open", .bool(false))
        view.updateNow()
        XCTAssertEqual(log(), ["in", "out"])
    }

    func testOnlyTheChosenViewThatFitsAlternativeAppears() throws {
        let doc = try Document(data: LoomCompiler.compile("""
        state log = []
        ViewThatFits {
            HStack { Text("wide").onAppear { log = log + ["wide in"] }.onDisappear { log = log + ["wide out"] } }.frame(minWidth: 500)
            Text("narrow").onAppear { log = log + ["narrow in"] }.onDisappear { log = log + ["narrow out"] }
        }
        """).encoded())
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        view.updateNow()
        func log() -> [String] { (view.runtime.value(of: "log")?.asList ?? []).map { $0.text } }
        XCTAssertEqual(log(), ["narrow in"])
        window.setContentSize(CGSize(width: 600, height: 200))
        view.updateNow()
        XCTAssertEqual(log(), ["narrow in", "narrow out", "wide in"])
    }

    func testHidingTheChosenViewThatFitsAlternativeShowsTheNextOne() throws {
        let doc = try Document(data: LoomCompiler.compile("""
        state skip = false
        state log = []
        ViewThatFits {
            Text("first").hidden(skip).onAppear { log = log + ["first in"] }.onDisappear { log = log + ["first out"] }
            Text("second").onAppear { log = log + ["second in"] }
        }
        """).encoded())
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.updateNow()
        func log() -> [String] { (view.runtime.value(of: "log")?.asList ?? []).map { $0.text } }
        XCTAssertEqual(log(), ["first in"])
        view.runtime.set("skip", .bool(true))
        view.updateNow()
        XCTAssertEqual(log(), ["first in", "first out", "second in"])
    }

    func testAppearanceHandlersAreFoundOncePerDocument() throws {
        let plain = try LoomCompiler.compile("state rows = []\nVStack { for r in rows key r { Text(\"\\(r)\") } }")
        XCTAssertEqual(plain.appearanceHandlerScans, 0)
        for _ in 0..<3 {
            let view = LoomView(document: plain, frame: NSRect(x: 0, y: 0, width: 200, height: 200))
            view.updateNow()
            XCTAssertNil(view.activeLazyAppearances)
        }
        XCTAssertEqual(plain.appearanceHandlerScans, 1)

        let watched = try LoomCompiler.compile("state log = []\nVStack { Text(\"a\").onAppear { log = log + [\"in\"] }.id(\"a\") }")
        for _ in 0..<2 {
            let view = LoomView(document: watched, frame: NSRect(x: 0, y: 0, width: 200, height: 200))
            view.updateNow()
            XCTAssertNotNil(view.activeLazyAppearances)
            XCTAssertEqual((view.runtime.value(of: "log")?.asList ?? []).map { $0.text }, ["in"])
        }
        XCTAssertEqual(watched.appearanceHandlerScans, 1)
    }
}
