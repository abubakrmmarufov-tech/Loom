@testable import LoomDesktop
import LoomCompiler
import XCTest

final class AppearanceTests: XCTestCase {
    private let size = CGSize(width: 200, height: 200)

    private func open(_ source: String) throws -> Screen {
        try Screen(document: LoomCompiler.compile(source), title: "", size: size, state: [:])
    }

    func testRootAppearsOnceAndCanCreateAnotherView() throws {
        let screen = try open("""
        state ready = false
        VStack {
            if ready { Text("Loaded").onAppear { emit("child") } }
        }.onAppear { emit("root"); ready = true }
        """)
        var events: [String] = []
        screen.emitted = { name, _ in events.append(name); return true }
        screen.frame(size, scale: 1, time: 0)
        XCTAssertEqual(events, ["root", "child"])
        screen.frame(size, scale: 1, time: 1)
        XCTAssertEqual(events, ["root", "child"])
    }

    func testRemovalRunsBeforeTheReplacementAppears() throws {
        let screen = try open("""
        state done = false
        VStack {
            if done { Text("Ready").onAppear { emit("in") } }
            else { Text("Loading").onDisappear { emit("out") } }
        }
        """)
        var events: [String] = []
        screen.emitted = { name, _ in events.append(name); return true }
        screen.frame(size, scale: 1, time: 0)
        XCTAssertTrue(events.isEmpty)
        screen.show(["done": .bool(true)])
        screen.frame(size, scale: 1, time: 1)
        screen.frame(size, scale: 1, time: 2)
        XCTAssertEqual(events, ["out", "in"])
    }

    func testResizingChangesTheVisibleAlternative() throws {
        let screen = try open("""
        ViewThatFits {
            HStack { Text("Large").onAppear { emit("large") } }.frame(minWidth: 400)
            Text("Small").onAppear { emit("small") }.onDisappear { emit("out") }
        }
        """)
        var events: [String] = []
        screen.emitted = { name, _ in events.append(name); return true }
        screen.frame(size, scale: 1, time: 0)
        XCTAssertEqual(events, ["small"])
        screen.frame(CGSize(width: 600, height: 200), scale: 1, time: 1)
        XCTAssertEqual(events, ["small", "out", "large"])
    }

    func testLazyRowsReportOnlyRemovedAndAddedKeys() throws {
        let screen = try open("""
        state items = [1, 2]
        ScrollView {
            LazyVStack {
                for it in items key it {
                    Text("Row").frame(height: 40)
                        .onAppear { emit("in", it) }
                        .onDisappear { emit("out", it) }
                }
            }.onAppear { emit("list") }
        }.frame(width: 200, height: 200)
        """)
        var events: [String] = []
        screen.emitted = { events.append($0 + ($1.first?.text ?? "")); return true }
        screen.frame(size, scale: 1, time: 0)
        XCTAssertEqual(events.sorted(), ["in1", "in2", "list"])
        events.removeAll()
        screen.show(["items": .list([.int(2), .int(1)])])
        screen.frame(size, scale: 1, time: 1)
        XCTAssertTrue(events.isEmpty)
        screen.show(["items": .list([.int(2), .int(3)])])
        screen.frame(size, scale: 1, time: 2)
        XCTAssertEqual(events, ["out1", "in3"])
    }
}
