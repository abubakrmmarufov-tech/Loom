import XCTest
@testable import LoomCore
@testable import LoomCompiler

final class StickyNeighbourTests: XCTestCase {
    private func cell(_ id: Int, day: String? = nil, head: Bool = false) -> Value {
        .record([
            "id": .int(id),
            "day": .string(day ?? "d\(id / 7)"),
            "head": .bool(head),
            "h": .int(id),
        ])
    }

    private func id(of item: Value) -> Int {
        if case let .record(record) = item, case let .int(id)? = record["id"] { return id }
        return -1
    }

    private func index(of id: Int, in items: [Value]) -> Int {
        items.firstIndex { self.id(of: $0) == id } ?? -1
    }

    private func runtime(_ source: String, items: [Value], extra: [String: Value] = [:]) throws -> (LoomRuntime, LayoutEngine) {
        var state = extra
        state["items"] = .list(items)
        let rt = LoomRuntime(document: try LoomCompiler.compile(source), initialState: state, trust: .app)
        _ = rt.flush()
        let engine = LayoutEngine(measurer: FixedMeasurer())
        engine.layout(rt.root, in: CGSize(width: 320, height: 480))
        return (rt, engine)
    }

    private func forEach(_ rt: LoomRuntime) throws -> Element { try XCTUnwrap(rt.lazyForEaches.first) }

    private func rebuild(_ source: String, items: [Value], extra: [String: Value] = [:]) throws -> Element {
        try forEach(runtime(source, items: items, extra: extra).0)
    }

    private func source(_ condition: String, sticky: String = "true") -> String {
        """
        state items = []
        state show = true
        state flag = false
        ScrollView {
            List(spacing: 0) {
                for item, i in items key item.id {
                    if \(condition) { Rect().frame(height: 24).sticky(\(sticky)) }
                    Rect().frame(height: 40)
                }
            }
        }
        """
    }

    private func assertMatchesRebuild(_ rt: LoomRuntime, source: String, items: [Value], extra: [String: Value] = [:], file: StaticString = #filePath, line: UInt = #line) throws {
        let live = try forEach(rt)
        let fresh = try rebuild(source, items: items, extra: extra)
        XCTAssertEqual(live.stickyRows, fresh.stickyRows, file: file, line: line)
        XCTAssertEqual(live.sectionRows, fresh.sectionRows, file: file, line: line)
        XCTAssertEqual(live.stickyFixed, fresh.stickyFixed, file: file, line: line)
    }

    func testNeighbourHeadersFollowOpsAndReplacement() throws {
        let conditions = [
            "i == 0 || item.day != items[i - 1].day",
            "item.day != items[i + 1].day",
            "items[i - 2].day == items[i + 1].day",
            "i == 0",
            "i == 3 || items[i - 1].head",
            "item.head || flag",
            "show && (i == 0 || item.h != items[i - 1].h)",
        ]
        for condition in conditions {
            let document = source(condition)
            var items = (0..<80).map { cell($0, head: $0 % 9 == 0) }
            let (rt, engine) = try runtime(document, items: items)
            func layout() {
                _ = rt.flush()
                engine.layout(rt.root, in: CGSize(width: 320, height: 480))
            }
            func apply(_ ops: [LoomListOp]) throws {
                XCTAssertTrue(rt.applyListOps("items", ops), condition)
                layout()
                XCTAssertEqual(rt.value(of: "items"), .list(items), condition)
                try assertMatchesRebuild(rt, source: document, items: items)
            }
            items.append(cell(80))
            try apply([.insert(at: items.count - 1, record: items[items.count - 1])])
            items.insert(cell(81, day: "start"), at: 0)
            try apply([.insert(at: 0, record: items[0])])
            items.insert(cell(82, day: "mid", head: true), at: 40)
            try apply([.insert(at: 40, record: items[40])])
            let start = index(of: 81, in: items)
            items.remove(at: start)
            try apply([.remove(key: .int(81), at: start)])
            let mid = index(of: 82, in: items)
            items.remove(at: mid)
            try apply([.remove(key: .int(82), at: mid)])
            let tail = index(of: 80, in: items)
            items.remove(at: tail)
            try apply([.remove(key: .int(80), at: tail)])
            let from = index(of: 10, in: items)
            let moved = items.remove(at: from)
            items.insert(moved, at: 50)
            try apply([.move(key: .int(10), to: 50, from: from)])
            let updated = index(of: 20, in: items)
            items[updated] = cell(20, day: "changed", head: true)
            try apply([.update(key: .int(20), record: items[updated], at: updated)])
            items.append(cell(90, day: "tail"))
            rt.set("items", .list(items))
            layout()
            try assertMatchesRebuild(rt, source: document, items: items)
            items.insert(cell(91, day: "replace-mid"), at: 12)
            items[13] = cell(id(of: items[13]), day: "shifted")
            rt.set("items", .list(items))
            layout()
            try assertMatchesRebuild(rt, source: document, items: items)
            rt.set("flag", .bool(true))
            layout()
            try assertMatchesRebuild(rt, source: document, items: items, extra: ["flag": .bool(true), "show": .bool(true)])
            rt.set("show", .bool(false))
            layout()
            try assertMatchesRebuild(rt, source: document, items: items, extra: ["flag": .bool(true), "show": .bool(false)])
        }
    }

    func testIndexModuloHeadersStayIdenticalAfterStructuralEdits() throws {
        let document = source("i % 3 == 0 && item.h % 2 == 0")
        var items = (0..<40).map { cell($0) }
        let (rt, engine) = try runtime(document, items: items)
        func layout() {
            _ = rt.flush()
            engine.layout(rt.root, in: CGSize(width: 320, height: 480))
        }
        items.insert(cell(40), at: 0)
        XCTAssertTrue(rt.applyListOps("items", [.insert(at: 0, record: items[0])]))
        layout()
        try assertMatchesRebuild(rt, source: document, items: items)
        let removed = index(of: 10, in: items)
        items.remove(at: removed)
        XCTAssertTrue(rt.applyListOps("items", [.remove(key: .int(10), at: removed)]))
        layout()
        try assertMatchesRebuild(rt, source: document, items: items)
        let from = index(of: 5, in: items)
        let moved = items.remove(at: from)
        items.insert(moved, at: 20)
        rt.set("items", .list(items))
        layout()
        try assertMatchesRebuild(rt, source: document, items: items)
    }

    func testEmptyAndSingleRowListsKeepHeaders() throws {
        let document = source("i == 0 || item.day != items[i - 1].day")
        let (empty, engine) = try runtime(document, items: [])
        XCTAssertEqual(try forEach(empty).stickyRows, [])
        var items = [cell(0, day: "only")]
        empty.set("items", .list(items))
        _ = empty.flush()
        engine.layout(empty.root, in: CGSize(width: 320, height: 480))
        try assertMatchesRebuild(empty, source: document, items: items)
        XCTAssertTrue(empty.applyListOps("items", [.insert(at: 1, record: cell(1, day: "only"))]))
        items.append(cell(1, day: "only"))
        _ = empty.flush()
        engine.layout(empty.root, in: CGSize(width: 320, height: 480))
        try assertMatchesRebuild(empty, source: document, items: items)
        XCTAssertTrue(empty.applyListOps("items", [.remove(key: .int(0), at: 0)]))
        items.removeFirst()
        _ = empty.flush()
        engine.layout(empty.root, in: CGSize(width: 320, height: 480))
        try assertMatchesRebuild(empty, source: document, items: items)
        XCTAssertTrue(empty.applyListOps("items", [.remove(key: .int(1), at: 0)]))
        items.removeFirst()
        _ = empty.flush()
        engine.layout(empty.root, in: CGSize(width: 320, height: 480))
        XCTAssertEqual(try forEach(empty).stickyRows, [])
    }

    func testLargeNeighbourListEvaluatesOnlyEditedRows() throws {
        let document = source("i == 0 || item.day != items[i - 1].day")
        var items = (0..<10_000).map { cell($0) }
        let (rt, engine) = try runtime(document, items: items)
        func layout() {
            _ = rt.flush()
            engine.layout(rt.root, in: CGSize(width: 320, height: 480))
        }
        var before = rt.stats.evaluations
        items.append(cell(10_000))
        XCTAssertTrue(rt.applyListOps("items", [.insert(at: 10_000, record: items[10_000])]))
        layout()
        XCTAssertLessThan(rt.stats.evaluations - before, 40)
        try assertMatchesRebuild(rt, source: document, items: items)

        before = rt.stats.evaluations
        items.insert(cell(10_001, day: "head"), at: 0)
        XCTAssertTrue(rt.applyListOps("items", [.insert(at: 0, record: items[0])]))
        layout()
        XCTAssertLessThan(rt.stats.evaluations - before, 40)
        try assertMatchesRebuild(rt, source: document, items: items)

        before = rt.stats.evaluations
        items.insert(cell(10_002, day: "mid"), at: 4_000)
        rt.set("items", .list(items))
        layout()
        XCTAssertLessThan(rt.stats.evaluations - before, 80)
        try assertMatchesRebuild(rt, source: document, items: items)

        before = rt.stats.evaluations
        items.remove(at: 4_000)
        rt.set("items", .list(items))
        layout()
        XCTAssertLessThan(rt.stats.evaluations - before, 80)
        try assertMatchesRebuild(rt, source: document, items: items)
    }

    func testArbitraryOffsetAndExternalStateMatchFullRebuild() throws {
        let document = source("items[i - 4].head || items[i + 3].day == item.day || flag")
        var items = (0..<60).map { cell($0, head: $0 % 11 == 0) }
        let (rt, engine) = try runtime(document, items: items)
        func layout() {
            _ = rt.flush()
            engine.layout(rt.root, in: CGSize(width: 320, height: 480))
        }
        items.insert(cell(60, day: "d1", head: true), at: 8)
        XCTAssertTrue(rt.applyListOps("items", [.insert(at: 8, record: items[8])]))
        layout()
        try assertMatchesRebuild(rt, source: document, items: items)
        rt.set("flag", .bool(true))
        layout()
        try assertMatchesRebuild(rt, source: document, items: items, extra: ["flag": .bool(true)])
        items[2] = cell(2, day: "zz", head: true)
        rt.set("items", .list(items))
        layout()
        try assertMatchesRebuild(rt, source: document, items: items, extra: ["flag": .bool(true)])
    }
}
