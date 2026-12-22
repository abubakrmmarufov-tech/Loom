import XCTest
import LoomCompiler
import LoomCore
import LoomGeometry

final class LazyRowRecycleTests: XCTestCase {
    private struct Snapshot: Equatable {
        var kind: NodeKind
        var key: Value
        var text: String
        var id: String
        var hidden: Bool
        var background: String
        var binding: Int32?
        var children: [Snapshot]
    }

    private func snapshot(_ e: Element) -> Snapshot {
        Snapshot(kind: e.kind, key: e.key, text: e.style.text, id: e.style.id, hidden: e.style.hidden,
                 background: String(describing: e.style.background), binding: e.style.binding, children: e.children.map(snapshot))
    }

    private func frames(_ e: Element) -> [CGRect] {
        var out = [e.frame]
        for child in e.children { out.append(contentsOf: frames(child)) }
        return out
    }

    private func runtime(_ source: String, state: [String: Value] = [:], trust: LoomTrust = .app) throws -> LoomRuntime {
        LoomRuntime(document: try LoomCompiler.compile(source), initialState: state, trust: trust)
    }

    private func list(_ rt: LoomRuntime) throws -> Element {
        try XCTUnwrap(rt.lazyForEaches.first)
    }

    private func realizeWindow(_ rt: LoomRuntime, _ list: Element, _ range: Range<Int>) {
        for i in range { _ = rt.realize(list, row: i) }
        _ = rt.flush()
    }

    private func layout(_ rt: LoomRuntime) {
        let engine = LayoutEngine(measurer: FixedMeasurer())
        engine.layout(rt.root, in: CGSize(width: 320, height: 480))
    }

    private func freshRow(_ source: String, state: [String: Value], row: Int) throws -> (Element, LoomRuntime) {
        let rt = try runtime(source, state: state)
        let list = try list(rt)
        let realized = try XCTUnwrap(rt.realize(list, row: row))
        _ = rt.flush()
        layout(rt)
        return (realized, rt)
    }

    func testReboundRowMatchesFreshRealizationAfterScroll() throws {
        let source = """
        state items = []
        ScrollView {
            List {
                for it in items key it.id {
                    HStack {
                        Text(it.name).id(str(it.id))
                        Text("\\(it.id)")
                    }
                }
            }
        }
        """
        let items = (0..<40).map { Value.record(["id": .int($0), "name": .string("n\($0)")]) }
        let rt = try runtime(source, state: ["items": .list(items)])
        let rows = try list(rt)
        realizeWindow(rt, rows, 0..<8)
        layout(rt)
        for i in 0..<8 { rt.unrealize(rows, row: i) }
        realizeWindow(rt, rows, 8..<16)
        layout(rt)
        let recycled = try XCTUnwrap(rows.lazyRows?[12] ?? nil)
        let (fresh, _) = try freshRow(source, state: ["items": .list(items)], row: 12)
        XCTAssertEqual(snapshot(recycled), snapshot(fresh))
        XCTAssertEqual(recycled.key, .int(12))
        XCTAssertEqual(frames(recycled).count, frames(fresh).count)
        XCTAssertEqual(recycled.children.first?.children.first?.style.text, "n12")
        XCTAssertEqual(recycled.children.first?.children.first?.style.id, "12")
    }

    func testConditionalBranchesMatchFreshTrees() throws {
        let source = """
        state items = []
        ScrollView {
            LazyGrid(columns: 2, spacing: 2) {
                for it in items key it.id {
                    if it.header { Text(it.title).id("h") }
                    else {
                        VStack {
                            Text(it.name)
                            if it.video { Text(it.duration).id("v") }
                            if it.picked { Rect().id("p") }
                        }
                    }
                }
            }
        }
        """
        var items: [Value] = []
        for i in 0..<30 {
            if i % 7 == 0 {
                items.append(.record(["id": .int(1000 + i), "header": .bool(true), "title": .string("H\(i)"), "name": .string(""), "video": .bool(false), "duration": .string(""), "picked": .bool(false)]))
            }
            items.append(.record(["id": .int(i), "header": .bool(false), "title": .string(""), "name": .string("t\(i)"), "video": .bool(i % 2 == 0), "duration": .string("0:\(10 + i)"), "picked": .bool(i % 3 == 0)]))
        }
        let rt = try runtime(source, state: ["items": .list(items)])
        let rows = try list(rt)
        realizeWindow(rt, rows, 0..<10)
        for i in 0..<10 { rt.unrealize(rows, row: i) }
        realizeWindow(rt, rows, 10..<20)
        layout(rt)
        for i in 10..<20 {
            let recycled = try XCTUnwrap(rows.lazyRows?[i] ?? nil)
            let (fresh, _) = try freshRow(source, state: ["items": .list(items)], row: i)
            XCTAssertEqual(snapshot(recycled), snapshot(fresh), "row \(i)")
        }
    }

    func testTemplateSwitchDoesNotLeakPreviousBranch() throws {
        let source = """
        state items = []
        ScrollView {
            List {
                for it in items key it.id {
                    if it.kind == "a" { Text(it.name).id("a") }
                    else { HStack { Text(it.name); Text("b").id("b") } }
                }
            }
        }
        """
        let items: [Value] = (0..<12).map { i in
            .record(["id": .int(i), "kind": .string(i < 6 ? "a" : "b"), "name": .string("n\(i)")])
        }
        let rt = try runtime(source, state: ["items": .list(items)])
        let rows = try list(rt)
        realizeWindow(rt, rows, 0..<4)
        let first = try XCTUnwrap(rows.lazyRows?[0] ?? nil)
        let (freshA, _) = try freshRow(source, state: ["items": .list(items)], row: 0)
        XCTAssertEqual(snapshot(first), snapshot(freshA))
        for i in 0..<4 { rt.unrealize(rows, row: i) }
        realizeWindow(rt, rows, 6..<10)
        let rebound = try XCTUnwrap(rows.lazyRows?[6] ?? nil)
        let (fresh, _) = try freshRow(source, state: ["items": .list(items)], row: 6)
        XCTAssertEqual(snapshot(rebound), snapshot(fresh))
        XCTAssertFalse(rebound.children.contains { $0.style.id == "a" })
    }

    func testNestedLoopsAndLetsMatchFreshRealization() throws {
        let source = """
        state items = []
        ScrollView {
            List {
                for it in items key it.id {
                    VStack {
                        let label = "\\(it.name)-\\(it.id)"
                        Text(label)
                        HStack {
                            for n in range(3) key n { Text("\\(it.id)-\\(n)") }
                        }
                    }
                }
            }
        }
        """
        let items = (0..<16).map { Value.record(["id": .int($0), "name": .string("r\($0)")]) }
        let rt = try runtime(source, state: ["items": .list(items)])
        let rows = try list(rt)
        realizeWindow(rt, rows, 0..<5)
        for i in 0..<5 { rt.unrealize(rows, row: i) }
        realizeWindow(rt, rows, 5..<10)
        layout(rt)
        for i in 5..<10 {
            let recycled = try XCTUnwrap(rows.lazyRows?[i] ?? nil)
            let (fresh, _) = try freshRow(source, state: ["items": .list(items)], row: i)
            XCTAssertEqual(snapshot(recycled), snapshot(fresh), "row \(i)")
            XCTAssertEqual(recycled.locals.last, .int(i))
        }
    }

    func testDynamicStateAndBindingsFollowTheReboundItem() throws {
        let source = """
        state items = []
        state selected = -1
        state name = "old"
        ScrollView {
            List {
                for it in items key it.id {
                    VStack {
                        Text(it.name).hidden(selected == it.id)
                        Text(name)
                        TextField($name)
                    }
                }
            }
        }
        """
        let items = (0..<10).map { Value.record(["id": .int($0), "name": .string("n\($0)")]) }
        let rt = try runtime(source, state: ["items": .list(items), "selected": .int(1), "name": .string("old")])
        let rows = try list(rt)
        realizeWindow(rt, rows, 0..<4)
        XCTAssertTrue(rows.lazyRows?[1]?.children.first?.children.first?.style.hidden ?? false)
        for i in 0..<4 { rt.unrealize(rows, row: i) }
        realizeWindow(rt, rows, 4..<8)
        let rebound = try XCTUnwrap(rows.lazyRows?[5] ?? nil)
        XCTAssertEqual(rebound.children.first?.children.first?.style.text, "n5")
        XCTAssertFalse(rebound.children.first?.children.first?.style.hidden ?? true)
        rt.set("selected", .int(5))
        rt.set("name", .string("new"))
        _ = rt.flush()
        XCTAssertTrue(rebound.children.first?.children.first?.style.hidden ?? false)
        XCTAssertEqual(rebound.children.first?.children.dropFirst().first?.style.text, "new")
        let field = try XCTUnwrap(rebound.children.first?.children.last)
        XCTAssertEqual(field.kind, .textField)
        XCTAssertNotNil(field.style.binding)
        let (fresh, freshRt) = try freshRow(source, state: ["items": .list(items), "selected": .int(5), "name": .string("new")], row: 5)
        XCTAssertEqual(snapshot(rebound), snapshot(fresh))
        XCTAssertEqual(freshRt.value(of: "name"), .string("new"))
    }

    func testSelectorsUseReboundLocals() throws {
        let source = """
        state rows = []
        state selected = ""
        ScrollView {
            List {
                for row in rows key row.id {
                    Rect().hidden(selected == row.group).id(str(row.id))
                }
            }
        }
        """
        let items = (0..<8).map { Value.record(["id": .int($0), "group": .string("g\($0)")]) }
        let rt = try runtime(source, state: ["rows": .list(items), "selected": .string("g1")])
        let list = try list(rt)
        realizeWindow(rt, list, 0..<3)
        XCTAssertTrue(list.lazyRows?[1]?.children.first?.style.hidden ?? false)
        for i in 0..<3 { rt.unrealize(list, row: i) }
        realizeWindow(rt, list, 3..<6)
        rt.set("selected", .string("g4"))
        _ = rt.flush()
        XCTAssertTrue(list.lazyRows?[4]?.children.first?.style.hidden ?? false)
        XCTAssertFalse(list.lazyRows?[3]?.children.first?.style.hidden ?? true)
        XCTAssertEqual(list.lazyRows?[4]?.children.first?.style.id, "4")
    }

    func testFlingKeepsElementCountStableAndLayoutAgrees() throws {
        let source = """
        state items = []
        ScrollView {
            LazyGrid(columns: 4, spacing: 3) {
                for p in items key p.id { Rect().id(str(p.id)).frame(width: "100%").aspect(1) }
            }
        }
        """
        let items = (0..<400).map { Value.record(["id": .int($0)]) }
        let recycled = try runtime(source, state: ["items": .list(items)])
        let recycledList = try list(recycled)
        realizeWindow(recycled, recycledList, 0..<24)
        layout(recycled)
        let created = recycled.stats.elements
        for step in 0..<30 {
            for i in step..<(step + 4) { recycled.unrealize(recycledList, row: i) }
            realizeWindow(recycled, recycledList, (24 + step)..<(28 + step))
            layout(recycled)
        }
        XCTAssertEqual(recycled.stats.elements, created)
        let fresh = try runtime(source, state: ["items": .list(items)])
        let freshList = try list(fresh)
        realizeWindow(fresh, freshList, 34..<54)
        layout(fresh)
        layout(recycled)
        for i in 34..<54 {
            let a = try XCTUnwrap(recycledList.lazyRows?[i] ?? nil)
            let b = try XCTUnwrap(freshList.lazyRows?[i] ?? nil)
            XCTAssertEqual(snapshot(a), snapshot(b), "row \(i)")
            XCTAssertEqual(a.children.first?.frame.size, b.children.first?.frame.size)
            XCTAssertEqual(a.children.first?.style.id, "\(i)")
        }
    }

    func testReleaseTileFlingRealizationCost() throws {
        let source = """
        state items = []
        state picked = []
        ScrollView {
            LazyGrid(columns: 10, spacing: 2) {
                for it in items key it.id {
                    if it.header { Text(it.title).font(size: 14, weight: "semibold").padding(h: 12, v: 8).fillWidth() }
                    else {
                        ZStack(alignment: .bottomTrailing) {
                            ZStack {
                                Rect().fill(hsl(it.hue, 34, 76)).fillWidth().fillHeight()
                                Image(it.photo).fillWidth().fillHeight()
                            }
                            if it.video { Text(it.duration).font(size: 11, weight: "medium") }
                            if contains(picked, it.id) { Rect().fill("#00000040").fillWidth().fillHeight() }
                        }.frame(width: "100%").aspect(1)
                    }
                }
            }
        }
        """
        var items: [Value] = []
        for id in 1...4_000 {
            if id % 90 == 1 {
                items.append(.record(["id": .int(1_000_000 + id), "header": .bool(true), "title": .string("Day \(id)"), "photo": .string(""), "hue": .int(0), "video": .bool(false), "duration": .string("")]))
            }
            items.append(.record(["id": .int(id), "header": .bool(false), "title": .string(""), "photo": .string("photo:\(id % 400)"), "hue": .int(id % 360), "video": .bool(id % 4 == 0), "duration": .string("0:\(10 + id % 49)")]))
        }
        let rt = try runtime(source, state: ["items": .list(items), "picked": .list([])])
        let grid = try list(rt)
        realizeWindow(rt, grid, 0..<120)
        layout(rt)
        let created = rt.stats.elements
        var top = 0
        let start = DispatchTime.now()
        for _ in 0..<80 {
            for i in top..<(top + 10) { rt.unrealize(grid, row: i) }
            top += 10
            realizeWindow(rt, grid, (top + 110)..<(top + 120))
            layout(rt)
        }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6
        print(String(format: "tile-fling recycle steps=80 ms=%.2f newElements=%d live=%d", ms, rt.stats.elements - created, rt.liveElements))
        XCTAssertLessThan(rt.stats.elements - created, 400)
        XCTAssertEqual(grid.children.count, 120)
        let sample = try XCTUnwrap(grid.lazyRows?[top + 115] ?? nil)
        XCTAssertEqual(sample.locals.last, .int(top + 115))
    }
}
