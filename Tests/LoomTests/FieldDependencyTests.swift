import XCTest
@testable import LoomCompiler
@testable import LoomCore

final class FieldDependencyTests: XCTestCase {
    private let source = """
    state data = ["rows": [], "separator": "separator", "width": 380]
    state other = 0

    func ink(kind) = kind + "." + data.separator

    VStack(spacing: 0) {
        for r in data.rows key r.id {
            ZStack(alignment: .topLeading) {
                Text(r.value).frame(width: 300, height: r.height).id("text:" + r.id)
                Rect().background(data.separator).frame(width: max(0, data.width - 28), height: 1).id("line:" + r.id)
                Text(ink(r.id)).id("ink:" + r.id)
            }.frame(height: r.height).fillWidth()
        }
        Text("\\(other)").id("other")
    }.fillWidth()
    """

    private func record(_ count: Int, changed: Int = -1, value: String = "changed", width: Double = 380, separator: String = "separator") -> Value {
        let rows: [Value] = (0..<count).map { i in
            .record(["id": .string("r\(i)"), "value": .string(i == changed ? value : "row \(i)"), "height": .double(i == changed ? 70 : 50)])
        }
        return .record(["rows": .list(rows), "separator": .string(separator), "width": .double(width)])
    }

    private func runtime(_ count: Int) throws -> LoomRuntime {
        let doc = try Document(data: LoomCompiler.compile(source).encoded())
        let rt = LoomRuntime(document: doc, initialState: ["data": record(count)])
        _ = rt.flush()
        return rt
    }

    private func element(_ rt: LoomRuntime, _ id: String) -> Element? {
        var found: Element?
        rt.root.forEachDescendant { if $0.style.id == id { found = $0 } }
        return found
    }

    func testLinkLeavesIndependentExpressionsAloneAndFindsALastCaller() {
        let leaves = (0..<96).map { Expr(code: [.slot(Int32($0)), .field("value")]) }
        var expressions: [Expr] = []
        Expr.link(&expressions)
        XCTAssertTrue(expressions.isEmpty)
        expressions = leaves
        Expr.link(&expressions)
        XCTAssertEqual(expressions, leaves)
        expressions.append(Expr(code: [.apply(95, 0), .apply(0, 0), .binary(.add)]))
        Expr.link(&expressions)
        XCTAssertEqual(expressions.dropLast(), leaves[...])
        XCTAssertEqual(expressions.last?.fieldDeps, [SlotField(slot: 95, name: "value"), SlotField(slot: 0, name: "value")])
    }

    func testSharedCallersKeepSeparateCaptureBoundsAndFieldOrderAfterDecode() throws {
        let document = Document(
            state: (0..<70).map { StateSlot(name: "s\($0)", initial: .null) },
            exprs: [
                Expr(code: [.slot(0), .each(.map, 4, 2)]),
                Expr(code: [.slot(1), .each(.map, 4, 3)]),
                Expr(code: [.apply(4, 0), .apply(3, 0), .binary(.add)]),
                Expr(code: [.slot(67), .field("title"), .local(2), .binary(.add)]),
                Expr(code: [.slot(8), .field("values"), .each(.map, 3, 4)]),
                Expr(code: [.apply(3, 0), .apply(4, 0), .binary(.add)])
            ],
            nodes: [Node(kind: .spacer)]
        )
        let decoded = try Document(data: document.encoded())
        XCTAssertEqual(document, decoded)
        var expressions = decoded.exprs
        XCTAssertEqual(expressions.map(\.usesLocals), [false, true, false, true, true, false])
        XCTAssertEqual(expressions[0].wholeDeps, SlotSet(0))
        XCTAssertEqual(expressions[1].wholeDeps, SlotSet(1))
        let values = SlotField(slot: 8, name: "values")
        let title = SlotField(slot: 67, name: "title")
        XCTAssertEqual(expressions[0].fieldDeps, [values, title])
        XCTAssertEqual(expressions[1].fieldDeps, [values, title])
        XCTAssertEqual(expressions[2].fieldDeps, [values, title])
        XCTAssertEqual(expressions[5].fieldDeps, [title, values])
        Expr.link(&expressions)
        XCTAssertEqual(expressions, decoded.exprs)
    }

    func testOrderedCallsIncludeLaterLeavesAndKeepFieldOrder() {
        var exprs = [
            Expr(code: [.slot(0), .field("tax"), .apply(2, 0), .binary(.add)]),
            Expr(code: [.slot(1), .field("amount"), .apply(0, 0), .binary(.add)]),
            Expr(code: [.slot(0), .field("amount"), .slot(0), .field("tax"), .binary(.add)])
        ]
        Expr.link(&exprs)
        XCTAssertEqual(exprs[1].fieldDeps, [
            SlotField(slot: 1, name: "amount"),
            SlotField(slot: 0, name: "tax"),
            SlotField(slot: 0, name: "amount")
        ])
        XCTAssertTrue(exprs[1].wholeDeps.isEmpty)
        let linked = exprs
        Expr.link(&exprs)
        XCTAssertEqual(exprs, linked)
    }

    func testForwardCallsPropagateFieldsAndCapturedLocalsAcrossPasses() {
        var exprs = [
            Expr(code: [.slot(0), .each(.map, 1, 1)]),
            Expr(code: [.slot(1), .each(.map, 2, 3)]),
            Expr(code: [.local(0), .slot(65), .field("price"), .binary(.add)])
        ]
        Expr.link(&exprs)
        XCTAssertTrue(exprs[0].usesLocals)
        XCTAssertTrue(exprs[0].wholeDeps.contains(1))
        XCTAssertTrue(exprs[0].deps.contains(65))
        XCTAssertEqual(exprs[0].fieldDeps, [SlotField(slot: 65, name: "price")])
    }

    func testMutualCallsPropagateFieldsAroundTheCycle() {
        var exprs = (0..<3).map { i in
            Expr(code: [.slot(Int32(i)), .field("value"), .apply(Int32((i + 1) % 3), 0), .binary(.add)])
        }
        Expr.link(&exprs)
        XCTAssertEqual(exprs.map { $0.fieldDeps.map(\.slot) }, [[0, 1, 2], [1, 2, 0], [2, 0, 1]])
    }

    func testOneRowChangeEvaluatesIndependentlyOfRowCount() throws {
        var costs: [Int] = []
        for count in [4, 40, 400] {
            let rt = try runtime(count)
            let before = rt.stats.evaluations
            rt.set("data", record(count, changed: count / 2))
            _ = rt.flush()
            costs.append(rt.stats.evaluations - before)
            XCTAssertEqual(element(rt, "text:r\(count / 2)")?.style.text, "changed")
            XCTAssertEqual(element(rt, "text:r0")?.style.text, "row 0")
        }
        XCTAssertLessThanOrEqual(costs[2] - costs[0], 400, "an unchanged row costs at most its key evaluation, not its slot readers (\(costs))")
        XCTAssertLessThan(costs[2], costs[0] + 2 * 396, "\(costs)")
    }

    func testRealizedRowsRegisterSelectorsWithTheirOwnLocals() throws {
        let doc = try LoomCompiler.compile("""
        state selected = "a"
        state ink = "accent"
        List {
            for name in ["a", "b", "c"] key name {
                Rect().id(name).hidden(selected == name).background(ink)
            }
        }
        """)
        let rt = LoomRuntime(document: doc)
        let list = try XCTUnwrap(rt.lazyForEaches.first)
        let a = try XCTUnwrap(rt.realize(list, row: 0)?.children.first)
        let b = try XCTUnwrap(rt.realize(list, row: 1)?.children.first)
        XCTAssertTrue(a.style.hidden)
        XCTAssertFalse(b.style.hidden)
        XCTAssertTrue(a.mayPaint && b.mayPaint)
        rt.set("selected", .string("b"))
        _ = rt.flush()
        XCTAssertFalse(a.style.hidden)
        XCTAssertTrue(b.style.hidden)
        let c = try XCTUnwrap(rt.realize(list, row: 2)?.children.first)
        XCTAssertFalse(c.style.hidden)
        rt.set("selected", .string("c"))
        _ = rt.flush()
        XCTAssertFalse(b.style.hidden)
        XCTAssertTrue(c.style.hidden)
    }

    private func selectorRuntime() throws -> LoomRuntime {
        let doc = try LoomCompiler.compile("""
        state selected = ""
        state rows = []
        List {
            for row in rows key row.id {
                Rect().hidden(selected == row.group)
            }
        }
        """)
        return LoomRuntime(document: doc, trust: .app)
    }

    private func selectorRow(_ id: Int, group: Value) -> Value {
        .record(["id": .int(id), "group": group])
    }

    func testRemovingLastRowReleasesSelectorKey() throws {
        let rt = try selectorRuntime()
        let list = try XCTUnwrap(rt.lazyForEaches.first)
        weak var released: LoomParsedSpans?
        do {
            let group = LoomParsedSpans(plain: "retired")
            released = group
            rt.set("rows", .list([selectorRow(1, group: .spans(group))]))
            _ = rt.flush()
            let rect = try XCTUnwrap(rt.realize(list, row: 0)?.children.first)
            XCTAssertEqual(rect.selectorKeys.count, 1)
        }
        rt.unrealize(list, row: 0)
        rt.set("rows", .list([]))
        _ = rt.flush()
        withExtendedLifetime(rt) { XCTAssertNil(released) }
    }

    func testRebindingRowReleasesPreviousSelectorKey() throws {
        let rt = try selectorRuntime()
        let list = try XCTUnwrap(rt.lazyForEaches.first)
        weak var released: LoomParsedSpans?
        do {
            let group = LoomParsedSpans(plain: "previous")
            released = group
            rt.set("rows", .list([selectorRow(1, group: .spans(group))]))
            _ = rt.flush()
        }
        let rect = try XCTUnwrap(rt.realize(list, row: 0)?.children.first)
        XCTAssertEqual(rect.selectorKeys.count, 1)
        rt.set("rows", .list([selectorRow(1, group: .string("current"))]))
        _ = rt.flush()
        XCTAssertTrue(rt.realize(list, row: 0)?.children.first === rect)
        XCTAssertNil(released)
        XCTAssertFalse(rect.style.hidden)
        rt.set("selected", .string("current"))
        _ = rt.flush()
        XCTAssertTrue(rect.style.hidden)
    }

    func testNaNSelectorDoesNotRetainRetiredRowOrPreventRebinding() throws {
        let rt = try selectorRuntime()
        let list = try XCTUnwrap(rt.lazyForEaches.first)
        rt.set("rows", .list([selectorRow(1, group: .double(.nan))]))
        _ = rt.flush()
        weak var retired = try XCTUnwrap(rt.realize(list, row: 0)?.children.first)
        rt.unrealize(list, row: 0)
        _ = rt.flush()
        XCTAssertNil(retired?.parent?.parent)
        XCTAssertTrue(retired?.selectorKeys.isEmpty ?? true)
        let rect = try XCTUnwrap(rt.realize(list, row: 0)?.children.first)
        XCTAssertFalse(rect.style.hidden)
        rt.set("rows", .list([selectorRow(1, group: .double(7))]))
        _ = rt.flush()
        rt.set("selected", .double(7))
        _ = rt.flush()
        XCTAssertTrue(rect.style.hidden)
    }

    func testSelectorsMatchEqualIntAndDoubleValues() throws {
        let rt = try selectorRuntime()
        let list = try XCTUnwrap(rt.lazyForEaches.first)
        rt.set("rows", .list([selectorRow(1, group: .int(1)), selectorRow(2, group: .double(2))]))
        rt.set("selected", .double(1))
        _ = rt.flush()
        let intKeyed = try XCTUnwrap(rt.realize(list, row: 0)?.children.first)
        let doubleKeyed = try XCTUnwrap(rt.realize(list, row: 1)?.children.first)
        XCTAssertTrue(intKeyed.style.hidden)
        XCTAssertFalse(doubleKeyed.style.hidden)
        rt.set("selected", .int(2))
        _ = rt.flush()
        XCTAssertFalse(intKeyed.style.hidden)
        XCTAssertTrue(doubleKeyed.style.hidden)
        rt.set("selected", .double(1))
        _ = rt.flush()
        XCTAssertTrue(intKeyed.style.hidden)
        XCTAssertFalse(doubleKeyed.style.hidden)
    }

    func testEveryRowSelectorComparesIntsAndDoublesLikeVM() throws {
        let corpus: [Value] = [
            .int(0), .double(0), .double(-0.0),
            .int(1), .double(1), .double(1.5),
            .int(-2), .double(-2),
            .int(1 << 53), .double(Double(1 << 53)), .int((1 << 53) + 1),
            .int(Int.min), .double(Double(Int.min)),
            .int(Int.max), .double(Double(Int.max)),
            .double(.nan), .double(.infinity), .double(-.infinity),
        ]
        let selectors: [(expr: String, usesField: Bool, negated: Bool)] = [
            ("selected == item", false, false),
            ("item == selected", false, false),
            ("selected != item", false, true),
            ("item != selected", false, true),
            ("selected == row.group", true, false),
            ("row.group == selected", true, false),
            ("selected != row.group", true, true),
            ("row.group != selected", true, true),
        ]
        for lazy in [true, false] {
            for spec in selectors {
                let loop = spec.usesField
                    ? "for row in rows key row.id { Rect().hidden(\(spec.expr)) }"
                    : "for item, i in rows key i { Rect().hidden(\(spec.expr)) }"
                let container = lazy ? "List { \(loop) }" : "VStack { \(loop) }"
                let doc = try LoomCompiler.compile("""
                state selected = 0
                state rows = []
                \(container)
                """)
                let rt = LoomRuntime(document: doc, trust: .app)
                let rowsValue: [Value] = spec.usesField
                    ? corpus.enumerated().map { selectorRow($0.offset, group: $0.element) }
                    : corpus
                rt.set("rows", .list(rowsValue))
                rt.set("selected", .int(0))
                _ = rt.flush()
                let elements: [Element]
                if lazy {
                    let list = try XCTUnwrap(rt.lazyForEaches.first)
                    elements = try corpus.indices.map { try XCTUnwrap(rt.realize(list, row: $0)?.children.first) }
                } else {
                    var found: [Element] = []
                    rt.root.forEachDescendant { if $0.kind == .rect { found.append($0) } }
                    elements = found
                }
                XCTAssertEqual(elements.count, corpus.count, "\(spec.expr) lazy=\(lazy)")
                for (index, value) in corpus.enumerated() {
                    let isNaN: Bool
                    if case let .double(d) = value, d.isNaN { isNaN = true } else { isNaN = false }
                    XCTAssertEqual(elements[index].selectorKeys.count, isNaN ? 0 : 1, "\(spec.expr) lazy=\(lazy) row=\(index)")
                }
                for next in corpus {
                    rt.set("selected", next)
                    _ = rt.flush()
                    for (index, value) in corpus.enumerated() {
                        let equal = VM.equal(next, value)
                        let expected = spec.negated ? !equal : equal
                        XCTAssertEqual(elements[index].style.hidden, expected, "\(spec.expr) lazy=\(lazy) selected=\(next) row=\(value)")
                    }
                }
            }
        }
    }

    func testSharedSelectorKeepsRemainingRowAndRegistersReturningRow() throws {
        let rt = try selectorRuntime()
        let list = try XCTUnwrap(rt.lazyForEaches.first)
        let group = Value.string("shared")
        rt.set("rows", .list([selectorRow(1, group: group), selectorRow(2, group: group)]))
        _ = rt.flush()
        XCTAssertNotNil(rt.realize(list, row: 0))
        let second = try XCTUnwrap(rt.realize(list, row: 1)?.children.first)
        rt.unrealize(list, row: 0)
        rt.set("selected", group)
        _ = rt.flush()
        XCTAssertTrue(second.style.hidden)
        rt.unrealize(list, row: 1)
        let first = try XCTUnwrap(rt.realize(list, row: 0)?.children.first)
        XCTAssertTrue(first.style.hidden)
        rt.set("selected", .string("other"))
        _ = rt.flush()
        XCTAssertFalse(first.style.hidden)
    }

    func testUnchangedFieldsSkipTheirReaders() throws {
        let rt = try runtime(40)
        let before = rt.stats.evaluations
        rt.set("data", record(40, width: 300))
        _ = rt.flush()
        let widthOnly = rt.stats.evaluations - before
        XCTAssertEqual(widthOnly, 40, "only the 40 separators read data.width; the rows list and the separator colour readers stay")
        XCTAssertEqual(element(rt, "line:r7")?.style.width, 272)
        XCTAssertEqual(element(rt, "ink:r7")?.style.text, "r7.separator")
    }

    func testFieldsReadThroughFunctionsUpdate() throws {
        let rt = try runtime(4)
        rt.set("data", record(4, separator: "border"))
        _ = rt.flush()
        XCTAssertEqual(element(rt, "ink:r2")?.style.text, "r2.border")
        XCTAssertEqual(element(rt, "line:r2")?.style.width, 352)
    }

    func testFieldsMergeAcrossSetsBeforeAFlush() throws {
        let rt = try runtime(4)
        rt.set("data", record(4, width: 200))
        rt.set("data", record(4, changed: 1, width: 200, separator: "border"))
        _ = rt.flush()
        XCTAssertEqual(element(rt, "line:r0")?.style.width, 172)
        XCTAssertEqual(element(rt, "ink:r0")?.style.text, "r0.border")
        XCTAssertEqual(element(rt, "text:r1")?.style.text, "changed")
    }

    func testWholeSlotReplacementStillUpdates() throws {
        let rt = try runtime(4)
        rt.set("data", .record(["rows": .list([]), "width": .double(100)]))
        _ = rt.flush()
        XCTAssertNil(element(rt, "line:r0"))
        rt.set("data", record(2, separator: "x"))
        _ = rt.flush()
        XCTAssertEqual(element(rt, "ink:r1")?.style.text, "r1.x")
        XCTAssertFalse(rt.set(slot: try XCTUnwrap(rt.document.slot(named: "data")), record(2, separator: "x")), "an equal record is no change")
    }

    func testOtherSlotsAreUnaffected() throws {
        let rt = try runtime(40)
        let before = rt.stats.evaluations
        rt.set("other", .int(5))
        _ = rt.flush()
        XCTAssertEqual(rt.stats.evaluations - before, 1)
        XCTAssertEqual(element(rt, "other")?.style.text, "5")
    }

    private let letSource = """
    state model = ["title": "a", "subtitle": "b", "count": 1]

    func caption(v) = "n=" + v

    VStack {
        let title = model.title
        let caption = caption(model.subtitle)
        let both = model.title + "/" + model.subtitle
        Text(title).id("title")
        Text(caption).id("caption")
        Text(both).id("both")
        Text("\\(model.count)").id("count")
    }
    """

    private func letRuntime() throws -> LoomRuntime {
        let doc = try Document(data: LoomCompiler.compile(letSource).encoded())
        let rt = LoomRuntime(document: doc)
        _ = rt.flush()
        return rt
    }

    func testLetBindingsSkipUnchangedFields() throws {
        let rt = try letRuntime()
        var before = rt.stats.evaluations
        rt.set("model", .record(["title": .string("a"), "subtitle": .string("b"), "count": .int(2)]))
        _ = rt.flush()
        XCTAssertEqual(rt.stats.evaluations - before, 1, "only the count text reads model.count; the let bindings read other fields")
        XCTAssertEqual(element(rt, "count")?.style.text, "2")
        before = rt.stats.evaluations
        rt.set("model", .record(["title": .string("A"), "subtitle": .string("b"), "count": .int(2)]))
        _ = rt.flush()
        XCTAssertEqual(element(rt, "title")?.style.text, "A")
        XCTAssertEqual(element(rt, "both")?.style.text, "A/b")
        XCTAssertEqual(element(rt, "caption")?.style.text, "n=b")
        rt.set("model", .record(["title": .string("A"), "subtitle": .string("c"), "count": .int(2)]))
        _ = rt.flush()
        XCTAssertEqual(element(rt, "caption")?.style.text, "n=c", "a field read through a function updates its let")
        XCTAssertEqual(element(rt, "both")?.style.text, "A/c")
        XCTAssertEqual(element(rt, "title")?.style.text, "A")
    }

    func testLetBindingsFollowFieldsMergedBeforeAFlush() throws {
        let rt = try letRuntime()
        rt.set("model", .record(["title": .string("x"), "subtitle": .string("b"), "count": .int(1)]))
        rt.set("model", .record(["title": .string("x"), "subtitle": .string("y"), "count": .int(1)]))
        _ = rt.flush()
        XCTAssertEqual(element(rt, "title")?.style.text, "x")
        XCTAssertEqual(element(rt, "caption")?.style.text, "n=y")
        rt.set("model", .record(["title": .string("z")]))
        _ = rt.flush()
        XCTAssertEqual(element(rt, "title")?.style.text, "z")
        XCTAssertEqual(element(rt, "both")?.style.text, "z/")
    }

    func testTogglingRepeatedDetailsAddsAndDropsTheirDependencies() throws {
        let doc = try LoomCompiler.compile("""
        state expanded = false
        state unit = "kg"
        VStack {
            for i in range(80) {
                if expanded { Text(str(i) + unit) }
            }
        }
        """)
        let rt = LoomRuntime(document: try Document(data: doc.encoded()))
        _ = rt.flush()
        let list = try XCTUnwrap(rt.root.children.first)
        XCTAssertEqual(list.children.count, 80)
        let collapsed = list.subtreeDeps
        XCTAssertEqual(list.subtreeUsesLocals, list.usesLocals)
        rt.set("expanded", .bool(true))
        _ = rt.flush()
        XCTAssertNotEqual(list.subtreeDeps, collapsed)
        XCTAssertTrue(list.subtreeUsesLocals)
        rt.set("unit", .string("g"))
        _ = rt.flush()
        let labels = list.children.compactMap { $0.children.first?.children.first?.style.text }
        XCTAssertEqual(labels, (0..<80).map { "\($0)g" })
        rt.set("expanded", .bool(false))
        _ = rt.flush()
        XCTAssertEqual(list.subtreeDeps, collapsed)
        XCTAssertEqual(list.subtreeUsesLocals, list.usesLocals)
    }

    func testSwitchingRowTemplatesKeepsAStateReadUniqueToOneRow() throws {
        let doc = try LoomCompiler.compile("""
        state expanded = false
        state unit = "kg"
        state alternate = "lb"
        VStack {
            for i in range(80) {
                if expanded { Text(unit) }
            }
            for i in range(80) {
                if expanded {
                    if i == 37 { Text(alternate).id("middle") } else { Text(unit) }
                }
            }
        }
        """)
        let rt = LoomRuntime(document: try Document(data: doc.encoded()))
        _ = rt.flush()
        rt.set("expanded", .bool(true))
        _ = rt.flush()
        XCTAssertEqual(element(rt, "middle")?.style.text, "lb")
        rt.set("alternate", .string("oz"))
        _ = rt.flush()
        XCTAssertEqual(element(rt, "middle")?.style.text, "oz")
    }
}
