import XCTest
@testable import LoomCompiler
@testable import LoomCore

final class AsyncRuntimeTests: XCTestCase {
    private final class ProbeDelegate: LoomRuntimeDelegate {
        var emitted: [(String, [Value], Bool)] = []
        var flushRequests = 0
        func loomRuntimeNeedsFlush(_ runtime: LoomRuntime) { flushRequests += 1 }
        func loomRuntime(_ runtime: LoomRuntime, emitted name: String, args: [Value]) {
            emitted.append((name, args, Thread.isMainThread))
        }
    }

    private func makeLibraries(
        onFetch: @escaping ([Value], LoomCall) -> Void = { _, _ in },
        onSend: @escaping ([Value], LoomCall) -> Void = { _, _ in },
        onConfirm: @escaping ([Value], LoomCall) -> Void = { _, _ in }
    ) -> LoomLibraries {
        let api = LoomLibrary(name: "api", summary: "Test async library.", functions: [
            LoomFunction("fetch", ["id"], kind: .async, access: .public, summary: "Async fetch."),
            LoomFunction("send", ["amount"], kind: .async, access: .user, summary: "Async send."),
            LoomFunction("confirm", ["title", "text"], kind: .async, access: .user, summary: "Async confirm."),
            LoomFunction("missing", [], kind: .async, access: .public, summary: "Unimplemented async."),
        ])
        let libs = LoomLibraries.standard.merged(with: LoomLibraries([api]))
        libs.implementAsync("api.fetch", onFetch)
        libs.implementAsync("api.send", onSend)
        libs.implementAsync("api.confirm", onConfirm)
        return libs
    }

    private func spin(_ seconds: TimeInterval = 0.05, until condition: () -> Bool = { false }) {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
    }

    private func element(_ rt: LoomRuntime, id: String) -> Element? {
        var found: Element?
        func visit(_ e: Element) {
            if e.style.id == id { found = e }
            for c in e.children { visit(c) }
        }
        visit(rt.root)
        return found
    }

    private func tap(_ rt: LoomRuntime, id: String) throws {
        let e = try XCTUnwrap(element(rt, id: id), "no element \(id)")
        rt.perform(action: try XCTUnwrap(e.style.onTap), on: e)
    }

    func testPlainFunctionsOfLetsAndReturnsMayAwait() throws {
        let libs = makeLibraries(
            onFetch: { args, call in call.reply(.string("user \(args[0].text)")) },
            onConfirm: { args, call in call.reply(.bool(args[0] == "Delete?")) }
        )
        let doc = try Document(data: LoomCompiler.compile("""
        import api
        state out = []
        func user(id) {
            let answer = await api.fetch(id)
            return answer
        }
        func again(id) { return await api.fetch(id) }
        func confirmed(title) {
            if await api.confirm(title, "") { return "yes" } else { return "no" }
        }
        func caption(id) {
            let shown = "<\\(await user(id))>"
            return shown
        }
        func double(n) {
            let twice = n * 2
            return twice
        }
        on go() { out = [await user(1), await again(2), await confirmed("Delete?"), await confirmed("Leave?"), await caption(double(2))] }
        Text(str(double(4)))
        """, libraries: libs, trust: .user).encoded())
        let runtime = LoomRuntime(document: doc, libraries: libs, trust: .user)
        XCTAssertEqual(runtime.root.style.text, "8")
        XCTAssertTrue(runtime.handle("go"))
        spin(2) { runtime.value(of: "out") != .list([]) }
        XCTAssertEqual(runtime.value(of: "out"), .list(["user 1", "user 2", "yes", "no", "<user 4>"]))
    }

    func testBasicSequentialAwaitAndLocalsPreserved() throws {
        var pending: [(Value, LoomCall)] = []
        let libs = makeLibraries(
            onFetch: { args, call in pending.append((args[0], call)) },
            onConfirm: { args, call in pending.append((args[0], call)) }
        )
        let doc = try Document(data: LoomCompiler.compile("""
        import api
        state items = ["alpha", "beta"]
        state out = ""
        VStack {
            for item, idx in items {
                Button(item) {
                    let captured = item
                    var sum = idx * 10
                    let ok = await api.confirm("Go", captured)
                    if ok {
                        let a = await api.fetch(sum + 1)
                        sum += a
                        let b = await api.fetch(sum + 2)
                        out = "\\(captured):\\(idx):\\(sum):\\(b)"
                    }
                }.id("row_\\(idx)")
            }
        }
        """, libraries: libs, trust: .app).encoded())
        let rt = LoomRuntime(document: doc, libraries: libs, trust: .app)
        _ = rt.flush()

        try tap(rt, id: "row_1")
        XCTAssertEqual(rt.pendingAwaitCount, 1)
        XCTAssertEqual(pending.count, 1)
        pending.removeFirst().1.reply(.bool(true))
        spin(0.5) { pending.count == 1 }
        XCTAssertEqual(pending[0].0, .int(11))

        pending.removeFirst().1.reply(.int(5))
        spin(0.5) { pending.count == 1 }
        XCTAssertEqual(pending[0].0, .int(17))

        pending.removeFirst().1.reply(.int(99))
        spin(0.5) { rt.pendingAwaitCount == 0 && rt.value(of: "out") != .string("") }
        XCTAssertEqual(rt.value(of: "out"), .string("beta:1:15:99"))
    }

    func testTypedLocalsAroundAwaitInModuleComponentUseModuleTypes() throws {
        var pending: [LoomCall] = []
        let libs = makeLibraries(onFetch: { _, call in pending.append(call) })
        let doc = try LoomCompiler.compile("""
        import api
        import ui from "./ui.loom"
        state chosen = ""
        VStack { ui.Picker(selected: $chosen) }
        """, libraries: libs, trust: .app, modules: { path, _ in
            LoomModuleSource(id: path, text: """
            import api
            export type Pick { label: string }
            component Picker(selected) {
                Button("pick") {
                    let next: Pick = await api.fetch(1)
                    let shown: Pick = ["label": next.label + "!"]
                    selected = shown.label
                }.id("pick")
            }
            """)
        })
        let rt = LoomRuntime(document: doc, libraries: libs, trust: .app)
        _ = rt.flush()
        try tap(rt, id: "pick")
        try XCTUnwrap(pending.first).reply(.record(["label": "A"]))
        spin(0.5) { rt.value(of: "chosen") == .string("A!") }
        XCTAssertEqual(rt.value(of: "chosen"), .string("A!"))
    }

    func testAwaitedLibraryCallsUseTheImportsOfTheirOwnModule() throws {
        func document(root: String, module: String) throws -> Document {
            try LoomCompiler.compile("""
            \(root)
            import ui from "./ui.loom"
            state chosen = ""
            VStack { ui.Picker(selected: $chosen) }
            """, libraries: makeLibraries(onFetch: { _, _ in }), trust: .app, modules: { path, _ in
                LoomModuleSource(id: path, text: """
                \(module)
                component Picker(selected) {
                    Button("pick") {
                        let next = await api.fetch(1)
                        await api.fetch(2)
                        selected = next
                    }.id("pick")
                }
                """)
            })
        }
        XCTAssertNoThrow(try document(root: "", module: "import api"))
        XCTAssertThrowsError(try document(root: "import api", module: "")) {
            XCTAssertTrue("\($0)".contains("add `import api`"), "\($0)")
        }
    }

    func testTimerCancellationInvalidatesTicksBeforeCallingClock() throws {
        let doc = try LoomCompiler.compile("""
        state count = 0
        on start() { every(1) { count += 1 } }
        Text("ok")
        """)
        let rt = LoomRuntime(document: doc, trust: .app)
        var ticks: [() -> Void] = []
        rt.actionTimerClock = { [weak rt] _, _, fire in
            ticks.append(fire)
            let restart = ticks.count == 1
            return {
                fire()
                if restart { rt?.handle("start") }
            }
        }
        XCTAssertTrue(rt.handle("start"))
        rt.cancelScheduledActions()
        XCTAssertEqual(rt.value(of: "count"), .int(0))
        XCTAssertEqual(ticks.count, 2)
        for tick in ticks { tick() }
        XCTAssertEqual(rt.value(of: "count"), .int(1))
        rt.cancelScheduledActions()
        XCTAssertEqual(rt.value(of: "count"), .int(1))
    }

    func testTimersInsideAsyncAndExclusiveHandlers() throws {
        final class Entry {
            let fire: () -> Void
            var cancelled = false
            init(fire: @escaping () -> Void) { self.fire = fire }
        }
        var entries: [Entry] = []
        LoomActionTimers.scheduleFactory = { _, _, fire in
            let entry = Entry(fire: fire)
            entries.append(entry)
            return { entry.cancelled = true }
        }
        defer { LoomActionTimers.scheduleFactory = nil }
        var pending: LoomCall?
        let libs = makeLibraries(onFetch: { _, call in pending = call })
        let doc = try LoomCompiler.compile("""
        import api
        state count = 0
        on go() {
            let base = await api.fetch(0)
            let clock = every(0.02) { count += 1000 }
            clock.cancel()
            after(0.02) { count += base }
        }
        exclusive on once(amount) {
            var local = amount
            let timer = after(0.02) { count += local }
            local = 999
        }
        Text("ok")
        """, libraries: libs)
        let rt = LoomRuntime(document: try Document(data: doc.encoded()), libraries: libs, trust: .app)
        XCTAssertTrue(rt.handle("go"))
        try XCTUnwrap(pending).reply(.int(5))
        spin(5) { entries.count >= 2 }
        XCTAssertTrue(rt.handle("once", [.int(30)]))
        XCTAssertEqual(entries.count, 3)
        for entry in entries where !entry.cancelled { entry.fire() }
        XCTAssertEqual(rt.value(of: "count"), .int(35))
        XCTAssertThrowsError(try LoomCompiler.compile("""
        import api
        on go() { after(1) { await api.fetch(1) } }
        Text("ok")
        """, libraries: libs))
    }

    func testTimerBodyLocalsAfterLoopsAndActionCalls() throws {
        let doc = try LoomCompiler.compile("""
        state total = 0
        state afterLoop = 0
        state afterCall = 0
        state nested = 0
        func add(amount) {
            let next = total + amount
            total = next
        }
        on loop() {
            for value in [3, 4] { total += value }
            after(1) {
                let next = total + 1
                afterLoop = next
            }
        }
        on call() {
            add(5)
            let timer = after(1) {
                let next = total + 1
                afterCall = next
                after(1) {
                    let last = next + 1
                    nested = last
                }
            }
        }
        Text("ok")
        """)
        let rt = LoomRuntime(document: try Document(data: doc.encoded()), trust: .app)
        var ticks: [() -> Void] = []
        rt.actionTimerClock = { _, _, fire in
            ticks.append(fire)
            return {}
        }
        XCTAssertTrue(rt.handle("loop"))
        try XCTUnwrap(ticks.popLast())()
        XCTAssertEqual(rt.value(of: "afterLoop"), .int(8))
        XCTAssertTrue(rt.handle("call"))
        try XCTUnwrap(ticks.popLast())()
        XCTAssertEqual(rt.value(of: "afterCall"), .int(13))
        try XCTUnwrap(ticks.popLast())()
        XCTAssertEqual(rt.value(of: "nested"), .int(14))
        XCTAssertNoThrow(try LoomCompiler.compile("""
        import "./ui.loom"
        Tap(items: [1])
        """, modules: { path, _ in
            LoomModuleSource(id: path, text: """
            import haptic
            export component Tap(items) {
                Button("tap") {
                    for item in items { emit("item", item) }
                    after(1) { haptic.tap("generic") }
                }
            }
            """)
        }))
    }

    func testTimerBodiesCanCallActionFunctionsAndLoop() throws {
        let doc = try LoomCompiler.compile("""
        state hits = 0
        state total = 0
        func bump() { hits += 1 }
        on start() {
            let base = 10
            after(1) { bump(); total += base }
            debounce("search", 1) { bump() }
            var runs = 0
            throttle("save", 1) { runs += 1; bump() }
            total = runs
            after(1) { for value in [3, 4] { total += value + base } }
        }
        Text("ok")
        """)
        let rt = LoomRuntime(document: try Document(data: doc.encoded()), trust: .app)
        var ticks: [() -> Void] = []
        rt.actionTimerClock = { _, _, fire in
            ticks.append(fire)
            return {}
        }
        XCTAssertTrue(rt.handle("start"))
        XCTAssertEqual(rt.value(of: "hits"), .int(1))
        for tick in ticks { tick() }
        XCTAssertEqual(rt.value(of: "hits"), .int(3))
        XCTAssertEqual(rt.value(of: "total"), .int(38))
        let libs = makeLibraries()
        XCTAssertThrowsError(try LoomCompiler.compile("""
        import api
        func refresh() { await api.fetch(1) }
        on go() { after(1) { refresh() } }
        Text("ok")
        """, libraries: libs)) {
            XCTAssertTrue("\($0)".contains("await is not allowed in a timer"), "\($0)")
        }
    }

    func testTimerHandlesCanShadowTheirDelayAndKey() throws {
        let doc = try LoomCompiler.compile("""
        state count = 0
        exclusive on start(delay, key) {
            let delay = after(delay) { count += 1 }
            let key = debounce(key, 0.02) { count += 10 }
        }
        Text("ok")
        """)
        let rt = LoomRuntime(document: try Document(data: doc.encoded()), trust: .app)
        var ticks: [() -> Void] = []
        rt.actionTimerClock = { _, _, fire in
            ticks.append(fire)
            return {}
        }
        XCTAssertTrue(rt.handle("start", [.double(0.05), .string("save")]))
        XCTAssertEqual(ticks.count, 2)
        for tick in ticks { tick() }
        XCTAssertEqual(rt.value(of: "count"), .int(11))
    }

    func testCancellingSuspendedAwaitsPreservesRunningExclusiveHandler() throws {
        var calls: [LoomCall] = []
        let libs = makeLibraries(onFetch: { _, call in calls.append(call) })
        let doc = try LoomCompiler.compile("""
        import time
        import api
        exclusive on load() {
            time.cancelAwaits()
            let _ = await api.fetch(1)
        }
        Text("ok")
        """, libraries: libs, trust: .app)
        let rt = LoomRuntime(document: doc, libraries: libs, trust: .app)
        XCTAssertTrue(rt.handle("load"))
        XCTAssertTrue(rt.handle("load"))
        XCTAssertEqual(calls.count, 1)
        XCTAssertFalse(try XCTUnwrap(calls.first).isCancelled)
        rt.cancelPendingAwaits()
        XCTAssertTrue(try XCTUnwrap(calls.first).isCancelled)
        XCTAssertTrue(rt.handle("load"))
        XCTAssertEqual(calls.count, 2)
        rt.cancelPendingAwaits()
    }

    func testExclusiveBranchLocalsLeaveOuterSlotsIntact() throws {
        let doc = try LoomCompiler.compile("""
        state output = []
        exclusive on go(input) {
            var base = input
            if true {
                let branch = 11
                base += branch
            }
            withAnimation(0.1) {
                let animated = 22
                output.append(animated)
            }
            let after = 33
            output.append(base)
            output.append(after)
        }
        Text("ok")
        """)
        let action = doc.actions[Int(try XCTUnwrap(doc.handlers.first?.action))]
        XCTAssertTrue(action.ops.contains { if case .setLocal = $0 { return true }; return false })
        XCTAssertFalse(action.ops.contains { if case .bind = $0 { return true }; return false })
        let rt = LoomRuntime(document: try Document(data: doc.encoded()))
        XCTAssertTrue(rt.handle("go", [.int(1)]))
        XCTAssertEqual(rt.value(of: "output"), .list([.int(22), .int(12), .int(33)]))
    }

    func testDecodedUserContinuationStopsAt255Locals() throws {
        var calls = 0
        let libs = makeLibraries(onFetch: { _, call in
            calls += 1
            call.reply(.null)
        })
        let bind = ActionOp.bind(expr: 0)
        let suspend = ActionOp.awaitHost(function: 0, args: [0], timeout: -1, resultLocal: -1, resume: 1, catchLocal: -1, onError: -1)
        let doc = Document(state: [StateSlot(name: "reached", initial: .int(0))],
                           exprs: [Expr(code: [.push(.int(1))])],
                           actions: [
                               Action(ops: Array(repeating: bind, count: 254) + [suspend], exclusive: true),
                               Action(ops: [bind, .set(slot: 0, expr: 0), bind, suspend])
                           ],
                           nodes: [Node(kind: .text)], functions: ["api.fetch"],
                           handlers: [Handler(name: "go", parameters: 0, action: 0)])
        let rt = LoomRuntime(document: try Document(data: doc.encoded()), libraries: libs, trust: .user)
        for expected in 1...2 {
            XCTAssertTrue(rt.handle("go"))
            spin(0.5) { rt.pendingAwaitCount == 0 }
            XCTAssertEqual(calls, expected)
            XCTAssertEqual(rt.value(of: "reached"), .int(1))
            XCTAssertEqual(rt.pendingAwaitCount, 0)
        }
    }

    func testOperandsBeforeAwaitObserveEarlierState() throws {
        var pending: LoomCall?
        var arguments: [Value] = []
        let libs = makeLibraries(onFetch: { _, call in pending = call }, onConfirm: { args, call in
            arguments = args
            call.reply(.bool(true))
        })
        let doc = try LoomCompiler.compile("""
        import api
        state counter = 0
        state result = nil
        on binary() { result = counter + await api.fetch(0) }
        on list() { result = [counter, await api.fetch(0), counter] }
        on args() { result = await api.confirm(counter, await api.fetch(0)) }
        Text("ok")
        """, libraries: libs)
        let rt = LoomRuntime(document: try Document(data: doc.encoded()), libraries: libs, trust: .app)
        for handler in ["binary", "list", "args"] {
            pending = nil
            rt.set("counter", .int(10))
            XCTAssertTrue(rt.handle(handler))
            let call = try XCTUnwrap(pending)
            rt.set("counter", .int(40))
            call.reply(.int(2))
            spin(0.5) { rt.pendingAwaitCount == 0 }
            switch handler {
            case "binary": XCTAssertEqual(rt.value(of: "result"), .int(12))
            case "list": XCTAssertEqual(rt.value(of: "result"), .list([.int(10), .int(2), .int(40)]))
            default: XCTAssertEqual(arguments, [.int(10), .int(2)])
            }
        }
    }

    func testAwaitedIndexRunsOnce() throws {
        var pending: [LoomCall] = []
        let libs = makeLibraries(onFetch: { _, call in pending.append(call) })
        let doc = try LoomCompiler.compile("""
        import api
        state rows = [["n": 1, "on": false, "tags": ["a"]], ["n": 5, "on": false, "tags": ["b", "c"]]]
        state counts = [1, 2]
        on compound() { rows[await api.fetch(0)].n += 1 }
        on interpolated() { rows["\\(await api.fetch(0))" == "1" ? 1 : 0].n += 1 }
        on toggle() { rows[await api.fetch(0)].on.toggle() }
        on append() { rows[await api.fetch(0)].tags.append("d") }
        on remove() { rows[await api.fetch(0)].tags.remove(at: 0) }
        on element() { counts[await api.fetch(0)] *= 10 }
        Text("ok")
        """, libraries: libs)
        let rt = LoomRuntime(document: try Document(data: doc.encoded()), libraries: libs, trust: .app)
        for handler in ["compound", "interpolated", "toggle", "append", "remove", "element"] {
            pending = []
            XCTAssertTrue(rt.handle(handler))
            try XCTUnwrap(pending.first).reply(.int(1))
            spin(0.5) { pending.count > 1 || rt.pendingAwaitCount == 0 }
            XCTAssertEqual(pending.count, 1, handler)
            rt.cancelPendingAwaits()
        }
        XCTAssertEqual(rt.value(of: "counts"), .list([.int(1), .int(20)]))
        XCTAssertEqual(rt.value(of: "rows"), .list([
            .record(["n": .int(1), "on": .bool(false), "tags": .list([.string("a")])]),
            .record(["n": .int(7), "on": .bool(true), "tags": .list([.string("c"), .string("d")])]),
        ]))
    }

    func testAwaitedChangesOfAFieldListKeepChangesMadeWhileWaiting() throws {
        var pending: LoomCall?
        let libs = makeLibraries(onFetch: { _, call in pending = call })
        let doc = try LoomCompiler.compile("""
        import api
        state plain = ["a", "b"]
        state note = ["tags": ["a", "b"]]
        state rows = [["tags": ["a", "b"]]]
        on append() { plain.append(await api.fetch(0)) }
        on appendField() { note.tags.append(await api.fetch(0)) }
        on appendRow() { rows[0].tags.append(await api.fetch(0)) }
        on remove() { plain.remove(at: await api.fetch(0)) }
        on removeField() { note.tags.remove(at: await api.fetch(0)) }
        on removeRow() { rows[0].tags.remove(at: await api.fetch(0)) }
        on meanwhile() { plain.append("new"); note.tags.append("new"); rows[0].tags.append("new") }
        Text("ok")
        """, libraries: libs)
        for (handlers, reply, expected) in [
            (["append", "appendField", "appendRow"], Value.string("late"), ["a", "b", "new", "late"]),
            (["remove", "removeField", "removeRow"], Value.int(0), ["b", "new"]),
        ] {
            for handler in handlers {
                let rt = LoomRuntime(document: try Document(data: doc.encoded()), libraries: libs, trust: .app)
                XCTAssertTrue(rt.handle(handler))
                XCTAssertTrue(rt.handle("meanwhile"))
                try XCTUnwrap(pending).reply(reply)
                spin(0.5) { rt.pendingAwaitCount == 0 }
                let list: Value?
                switch handler {
                case "append", "remove": list = rt.value(of: "plain")
                case "appendField", "removeField": list = rt.value(of: "note").map { VM.field($0, "tags") }
                default: list = rt.value(of: "rows").map { VM.field(VM.subscriptValue($0, .int(0)), "tags") }
                }
                XCTAssertEqual(list, .list(expected.map(Value.string)), handler)
            }
        }
    }

    func testAwaitedCompoundChangesKeepChangesMadeWhileWaiting() throws {
        var pending: [LoomCall] = []
        let libs = makeLibraries(onFetch: { _, call in pending.append(call) })
        let doc = try LoomCompiler.compile("""
        import api
        state total = 10
        state cart = ["total": 10]
        state rows = [["n": 10], ["n": 50]]
        state counts = [10, 50]
        state row = 0
        on slot() { total += await api.fetch(0) }
        on field() { cart.total += await api.fetch(0) }
        on rowField() { rows[row].n += await api.fetch(0) }
        on element() { counts[row] -= 0 - await api.fetch(0) }
        on local() { var sum = 10; sum += await api.fetch(0); total += sum - 10 }
        Text("ok")
        """, libraries: libs)
        for handler in ["slot", "field", "rowField", "element", "local"] {
            pending = []
            let rt = LoomRuntime(document: try Document(data: doc.encoded()), libraries: libs, trust: .app)
            XCTAssertTrue(rt.handle(handler))
            XCTAssertTrue(rt.handle(handler))
            rt.set("row", .int(1))
            XCTAssertEqual(pending.count, 2, handler)
            pending[1].reply(.int(5))
            pending[0].reply(.int(2))
            spin(0.5) { rt.pendingAwaitCount == 0 }
            switch handler {
            case "slot", "local": XCTAssertEqual(rt.value(of: "total"), .int(17), handler)
            case "field": XCTAssertEqual(rt.value(of: "cart"), .record(["total": .int(17)]))
            case "rowField": XCTAssertEqual(rt.value(of: "rows"), .list([.record(["n": .int(17)]), .record(["n": .int(50)])]))
            default: XCTAssertEqual(rt.value(of: "counts"), .list([.int(17), .int(50)]))
            }
        }
    }

    func testStateReadsAfterAwaitSeeCurrentState() throws {
        var call: LoomCall?
        let libs = makeLibraries(onFetch: { _, c in call = c })
        let doc = try LoomCompiler.compile("""
        import api
        state counter = 10
        state snapshot = ""
        on run() {
            let before = counter
            let delta = await api.fetch(1)
            snapshot = "\\(before)->\\(counter)+\\(delta)"
        }
        Text(snapshot)
        """, libraries: libs, trust: .app)
        let rt = LoomRuntime(document: doc, libraries: libs, trust: .app)
        XCTAssertTrue(rt.handle("run"))
        XCTAssertEqual(rt.pendingAwaitCount, 1)

        rt.set("counter", .int(42))
        call?.reply(.int(3))
        spin(0.5) { rt.pendingAwaitCount == 0 }
        XCTAssertEqual(rt.value(of: "snapshot"), .string("10->42+3"))
    }

    func testResumedActionRecordsHandledAndForwardedEvents() throws {
        try XCTSkipUnless(LoomDiagnostics.isAvailable)
        let libs = makeLibraries(onFetch: { _, call in call.reply(.int(7)) })
        let doc = try LoomCompiler.compile("""
        import api
        state count = 0
        on received(amount) { count = amount }
        on load() {
            let amount = await api.fetch(1)
            emit("received", amount)
            emit("forwarded", amount)
        }
        Text("ok")
        """, libraries: libs, trust: .app)
        let diagnostics = LoomDiagnostics()
        let rt = diagnostics.withRecording { LoomRuntime(document: doc, libraries: libs, trust: .app) }
        var entries: [LoomDiagnostics.Entry] = []
        diagnostics.onEntry = { entry in
            if entry.name == "received" || entry.name == "forwarded" { entries.append(entry) }
        }
        XCTAssertTrue(rt.handle("load"))
        spin(1) { rt.pendingAwaitCount == 0 }
        XCTAssertEqual(rt.value(of: "count"), .int(7))
        XCTAssertEqual(entries.map(\.kind), ["handled", "event"])
        XCTAssertEqual(entries.map(\.name), ["received", "forwarded"])
        for entry in entries { XCTAssertEqual(entry.arguments, [.int(7)]) }
    }

    func testOrderingOfMultipleAwaitsPreservedOnMainThread() throws {
        var calls: [Int: LoomCall] = [:]
        let libs = makeLibraries(onFetch: { args, call in
            if let k = args.first?.asInt { calls[k] = call }
        })
        let doc = try LoomCompiler.compile("""
        import api
        state order = []
        on run(id) {
            let v = await api.fetch(id)
            order.append(v)
        }
        Text("ok")
        """, libraries: libs, trust: .app)
        let rt = LoomRuntime(document: doc, libraries: libs, trust: .app)
        rt.handle("run", [.int(1)])
        rt.handle("run", [.int(2)])
        rt.handle("run", [.int(3)])
        XCTAssertEqual(rt.pendingAwaitCount, 3)

        calls[2]?.reply(.string("second"))
        calls[3]?.reply(.string("third"))
        calls[1]?.reply(.string("first"))
        spin(0.5) { rt.pendingAwaitCount == 0 }
        XCTAssertEqual(rt.value(of: "order"), .list([.string("second"), .string("third"), .string("first")]))
    }

    func testBackgroundQueueReplyResumesOnMainThread() throws {
        let delegate = ProbeDelegate()
        let libs = makeLibraries(onFetch: { args, call in
            DispatchQueue.global(qos: .userInitiated).async {
                call.reply(.string("bg-\(args[0].text)"))
            }
        })
        let doc = try LoomCompiler.compile("""
        import api
        state result = ""
        on go() {
            let v = await api.fetch("hello")
            result = v
            emit("done", v)
        }
        Text(result)
        """, libraries: libs, trust: .app)
        let rt = LoomRuntime(document: doc, libraries: libs, trust: .app)
        rt.delegate = delegate
        rt.handle("go")
        spin(1.0) { !delegate.emitted.isEmpty }
        XCTAssertEqual(rt.value(of: "result"), .string("bg-hello"))
        XCTAssertEqual(delegate.emitted.count, 1)
        XCTAssertEqual(delegate.emitted[0].0, "done")
        XCTAssertEqual(delegate.emitted[0].1, [.string("bg-hello")])
        XCTAssertTrue(delegate.emitted[0].2)
        XCTAssertGreaterThan(delegate.flushRequests, 0)
    }

    func testAwaitInsideIfElseAndNestedForLoops() throws {
        var calls: [(Value, LoomCall)] = []
        let libs = makeLibraries(onFetch: { args, call in
            calls.append((args[0], call))
            DispatchQueue.global().async {
                call.reply(.int((args[0].asInt ?? 0) * 10))
            }
        })
        let doc = try Document(data: LoomCompiler.compile("""
        import api
        state list = [1, 2, 3]
        state trace = []
        on go() {
            for x, i in list {
                if x == 2 {
                    list.append(99)
                    for y in [4, 5] {
                        let v = await api.fetch(x + y)
                        trace.append("nested:\\(i):\\(v)")
                    }
                } else {
                    let v = await api.fetch(x)
                    trace.append("flat:\\(i):\\(v)")
                }
            }
            trace.append("done")
        }
        Text("ok")
        """, libraries: libs, trust: .app).encoded())
        let rt = LoomRuntime(document: doc, libraries: libs, trust: .app)
        rt.handle("go")
        spin(1.0) { rt.value(of: "trace")?.asList?.last == .string("done") }
        XCTAssertEqual(
            rt.value(of: "trace"),
            .list([.string("flat:0:10"), .string("nested:1:60"), .string("nested:1:70"), .string("flat:2:30"), .string("done")])
        )
        XCTAssertEqual(rt.value(of: "list"), .list([.int(1), .int(2), .int(3), .int(99)]))
        XCTAssertEqual(calls.map(\.0), [.int(1), .int(6), .int(7), .int(3)])
    }

    func testTryCatchNestedAndUncaughtAbort() throws {
        let libs = makeLibraries(onFetch: { args, call in
            let n = args[0].asInt ?? 0
            if n < 0 {
                call.fail(.string("boom:\(n)"))
            } else {
                call.reply(.int(n * 2))
            }
        })
        let doc = try LoomCompiler.compile("""
        import api
        state log = []
        on runCaught() {
            try {
                let a = await api.fetch(3)
                log.append(a)
                try {
                    let b = await api.fetch(-1)
                    log.append(b)
                } catch e1 {
                    log.append("inner:" + str(e1))
                    let c = await api.fetch(-2)
                    log.append(c)
                }
                log.append("never")
            } catch e2 {
                log.append("outer:" + str(e2))
            }
            log.append("after")
        }
        on runUncaught() {
            let x = await api.fetch(-9)
            log.append("should-not-run:" + str(x))
        }
        Text("ok")
        """, libraries: libs, trust: .app)
        let rt = LoomRuntime(document: doc, libraries: libs, trust: .app)
        rt.handle("runCaught")
        spin(1.0) { rt.value(of: "log")?.asList?.last == .string("after") }
        XCTAssertEqual(
            rt.value(of: "log"),
            .list([.int(6), .string("inner:boom:-1"), .string("outer:boom:-2"), .string("after")])
        )
        rt.handle("runUncaught")
        spin(0.1)
        XCTAssertEqual(rt.pendingAwaitCount, 0)
        XCTAssertEqual(rt.value(of: "log")?.asList?.count, 4)
    }

    func testCancellationOnCloseAndReplacementDropsLateReplies() throws {
        var held: [LoomCall] = []
        var cancelledIds: [UInt64] = []
        let libs = makeLibraries(onFetch: { _, call in
            call.onCancel { cancelledIds.append(call.id) }
            held.append(call)
        })
        let doc = try LoomCompiler.compile("""
        import api
        state value = "initial"
        on run() {
            try {
                value = await api.fetch(1)
            } catch err {
                value = "err:" + str(err)
            }
        }
        Text(value)
        """, libraries: libs, trust: .app)

        let rt1 = LoomRuntime(document: doc, libraries: libs, trust: .app)
        rt1.handle("run")
        XCTAssertEqual(rt1.pendingAwaitCount, 1)
        let firstCall = try XCTUnwrap(held.first)
        XCTAssertFalse(firstCall.isCancelled)

        rt1.cancelPendingAwaits()
        XCTAssertEqual(rt1.pendingAwaitCount, 0)
        XCTAssertTrue(firstCall.isCancelled)
        XCTAssertEqual(cancelledIds, [firstCall.id])

        firstCall.reply(.string("late"))
        firstCall.fail(.string("lateErr"))
        spin(0.05)
        XCTAssertEqual(rt1.value(of: "value"), .string("initial"))

        rt1.handle("run")
        XCTAssertEqual(rt1.pendingAwaitCount, 1)
        let secondCall = try XCTUnwrap(held.last)
        let rt2 = LoomRuntime(document: doc, libraries: libs, trust: .app)
        rt1.replacement = rt2
        XCTAssertEqual(rt1.pendingAwaitCount, 0)
        XCTAssertTrue(secondCall.isCancelled)
        secondCall.reply(.string("afterReplace"))
        spin(0.05)
        XCTAssertEqual(rt1.value(of: "value"), .string("initial"))
        XCTAssertEqual(rt2.value(of: "value"), .string("initial"))
    }

    func testTimeoutsPerCallDefaultAndNonPositive() throws {
        var heldCall: LoomCall?
        var cancelFired = false
        let libs = makeLibraries(onFetch: { _, call in
            call.onCancel { cancelFired = true }
            heldCall = call
        })
        let doc = try LoomCompiler.compile("""
        import api
        state status = ""
        on runPerCall() {
            try {
                let v = await(timeout: 0.04) api.fetch(1)
                status = "ok:" + str(v)
            } catch err {
                status = "err:" + str(err)
            }
        }
        on runDefault() {
            try {
                let v = await api.fetch(2)
                status = "ok:" + str(v)
            } catch err {
                status = "default:" + str(err)
            }
        }
        on runZero() {
            try {
                let v = await(timeout: 0) api.fetch(3)
                status = "ok:" + str(v)
            } catch err {
                status = "zero:" + str(err)
            }
        }
        Text(status)
        """, libraries: libs, trust: .app)

        let rt = LoomRuntime(document: doc, libraries: libs, trust: .app)
        rt.handle("runPerCall")
        XCTAssertEqual(rt.pendingAwaitCount, 1)
        spin(0.5) { rt.value(of: "status") == .string("err:timeout") }
        XCTAssertEqual(rt.value(of: "status"), .string("err:timeout"))
        XCTAssertEqual(rt.pendingAwaitCount, 0)
        XCTAssertTrue(cancelFired)
        XCTAssertTrue(heldCall?.isCancelled == true)

        heldCall?.reply(.string("tooLate"))
        spin(0.05)
        XCTAssertEqual(rt.value(of: "status"), .string("err:timeout"))

        rt.defaultAwaitTimeout = 0.04
        rt.handle("runDefault")
        spin(0.5) { rt.value(of: "status") == .string("default:timeout") }
        XCTAssertEqual(rt.value(of: "status"), .string("default:timeout"))

        rt.handle("runZero")
        XCTAssertEqual(rt.value(of: "status"), .string("zero:timeout"))
        XCTAssertEqual(rt.pendingAwaitCount, 0)
    }

    func testWaivedTimeoutWaitsAtAppTrustOnly() throws {
        var held: [LoomCall] = []
        let libs = makeLibraries(onFetch: { _, call in
            call.waiveTimeout()
            held.append(call)
        })
        let source = """
        import api
        state status = ""
        on go() {
            try {
                let v = await api.fetch(1)
                status = "ok:" + str(v)
            } catch err {
                status = "err:" + str(err)
            }
        }
        on both() {
            try {
                let v = await all(api.fetch(1), api.fetch(2))
                status = "all:" + str(v[0]) + str(v[1])
            } catch err {
                status = "err:" + str(err)
            }
        }
        Text(status)
        """
        let rt = LoomRuntime(document: try LoomCompiler.compile(source, libraries: libs, trust: .app), libraries: libs, trust: .app)
        rt.defaultAwaitTimeout = 0.04
        rt.handle("go")
        spin(0.2)
        XCTAssertEqual(rt.value(of: "status"), .string(""))
        XCTAssertEqual(rt.pendingAwaitCount, 1)
        held[0].reply(.string("late"))
        spin(0.2) { rt.value(of: "status") == .string("ok:late") }
        XCTAssertEqual(rt.value(of: "status"), .string("ok:late"))

        rt.handle("both")
        spin(0.2)
        XCTAssertEqual(rt.pendingAwaitCount, 2)
        held[1].reply(.string("a"))
        held[2].reply(.string("b"))
        spin(0.2) { rt.value(of: "status") == .string("all:ab") }
        XCTAssertEqual(rt.value(of: "status"), .string("all:ab"))

        let user = LoomRuntime(document: try LoomCompiler.compile(source, libraries: libs, trust: .user), libraries: libs, trust: .user)
        user.defaultAwaitTimeout = 0.04
        user.handle("go")
        spin(0.5) { user.value(of: "status") == .string("err:timeout") }
        XCTAssertEqual(user.value(of: "status"), .string("err:timeout"))
        XCTAssertTrue(held[3].isCancelled)
    }

    func testDoubleReplyIsIgnored() throws {
        var call: LoomCall?
        let libs = makeLibraries(onFetch: { _, c in call = c })
        let doc = try LoomCompiler.compile("""
        import api
        state hits = 0
        state last = ""
        on go() {
            try {
                let v = await api.fetch(1)
                hits += 1
                last = str(v)
            } catch err {
                hits += 100
                last = str(err)
            }
        }
        Text(last)
        """, libraries: libs, trust: .app)
        let rt = LoomRuntime(document: doc, libraries: libs, trust: .app)
        rt.handle("go")
        call?.reply(.string("first"))
        call?.reply(.string("second"))
        call?.fail(.string("lateError"))
        spin(0.1)
        XCTAssertEqual(rt.value(of: "hits"), .int(1))
        XCTAssertEqual(rt.value(of: "last"), .string("first"))
    }

    func testUserAndUntrustedLimitsEnforced() throws {
        var held: [LoomCall] = []
        let libs = makeLibraries(onFetch: { _, call in held.append(call) })
        let doc = try LoomCompiler.compile("""
        import api
        state errors = []
        on start(n) {
            try {
                let _ = await api.fetch(n)
            } catch err {
                errors.append(err)
            }
        }
        Text("ok")
        """, libraries: libs, trust: .untrusted)

        let untrusted = LoomRuntime(document: doc, libraries: libs, trust: .untrusted)
        for i in 0..<10 { untrusted.handle("start", [.int(i)]) }
        XCTAssertEqual(untrusted.pendingAwaitCount, LoomRuntimeLimits.maxPendingAwaits(for: .untrusted))
        XCTAssertEqual(untrusted.value(of: "errors"), .list([.string("limit"), .string("limit")]))
        untrusted.cancelPendingAwaits()

        let userPending = LoomRuntime(document: doc, libraries: libs, trust: .user)
        for i in 0..<34 { userPending.handle("start", [.int(i)]) }
        XCTAssertEqual(userPending.pendingAwaitCount, LoomRuntimeLimits.maxPendingAwaits(for: .user))
        XCTAssertEqual(userPending.value(of: "errors"), .list([.string("limit"), .string("limit")]))
        userPending.cancelPendingAwaits()

        let userRate = LoomRuntime(document: doc, libraries: libs, trust: .user)
        for i in 0..<45 {
            userRate.handle("start", [.int(i)])
            if userRate.pendingAwaitCount >= 20 { userRate.cancelPendingAwaits() }
        }
        let rateErrors = userRate.value(of: "errors")?.asList?.filter { $0 == .string("rate") } ?? []
        XCTAssertEqual(rateErrors.count, 5)
        userRate.cancelPendingAwaits()
    }

    func testExclusiveActionOfAScrolledAwayRowDoesNotBlockTheRowThatReplacesIt() throws {
        var fetched: [Value] = []
        let libs = makeLibraries(onFetch: { args, _ in fetched.append(args[0]) })
        let doc = try LoomCompiler.compile("""
        import api
        state items = [1, 2, 3]
        List { for item in items key item { Button("Open", exclusive: true) { await api.fetch(item) }.id("open-\\(item)") } }
        """, libraries: libs, trust: .app)
        let rt = LoomRuntime(document: doc, libraries: libs, trust: .app)
        defer { rt.cancelPendingAwaits() }
        let list = try XCTUnwrap(rt.lazyForEaches.first)
        XCTAssertNotNil(rt.realize(list, row: 0))
        try tap(rt, id: "open-1")
        try tap(rt, id: "open-1")
        XCTAssertEqual(fetched, [.int(1)])
        rt.unrealize(list, row: 0)
        XCTAssertNotNil(rt.realize(list, row: 2))
        try tap(rt, id: "open-3")
        try tap(rt, id: "open-3")
        XCTAssertEqual(fetched, [.int(1), .int(3)])
    }

    func testExclusiveReentrancyGuardAndReleaseOnAllExitPaths() throws {
        var calls: [LoomCall] = []
        let libs = makeLibraries(onFetch: { _, call in calls.append(call) })
        let doc = try LoomCompiler.compile("""
        import api
        state starts = 0
        state finishes = 0
        exclusive on guarded() {
            starts += 1
            let a = await api.fetch(1)
            let b = await api.fetch(a)
            finishes += b
        }
        on unguarded() {
            starts += 1
            let a = await api.fetch(2)
            finishes += a
        }
        VStack {
            Button("A", exclusive: true) {
                starts += 1
                let v = await api.fetch(10)
                finishes += v
            }.id("btnA")
            Button("B", exclusive: true) {
                starts += 1
                let v = await api.fetch(20)
                finishes += v
            }.id("btnB")
        }
        """, libraries: libs, trust: .app)
        let rt = LoomRuntime(document: doc, libraries: libs, trust: .app)
        _ = rt.flush()

        rt.handle("guarded")
        rt.handle("guarded")
        rt.handle("guarded")
        XCTAssertEqual(rt.value(of: "starts"), .int(1))
        XCTAssertEqual(calls.count, 1)

        calls.removeFirst().reply(.int(3))
        spin(0.5) { calls.count == 1 }
        rt.handle("guarded")
        XCTAssertEqual(rt.value(of: "starts"), .int(1))

        calls.removeFirst().reply(.int(7))
        spin(0.5) { rt.value(of: "finishes") == .int(7) }
        XCTAssertEqual(rt.pendingAwaitCount, 0)

        rt.handle("guarded")
        XCTAssertEqual(rt.value(of: "starts"), .int(2))
        calls.removeFirst().fail(.string("abort"))
        spin(0.1)
        XCTAssertEqual(rt.pendingAwaitCount, 0)

        rt.handle("guarded")
        XCTAssertEqual(rt.value(of: "starts"), .int(3))
        rt.cancelPendingAwaits()
        calls.removeAll()

        try tap(rt, id: "btnA")
        try tap(rt, id: "btnA")
        try tap(rt, id: "btnB")
        XCTAssertEqual(rt.value(of: "starts"), .int(5))
        XCTAssertEqual(calls.count, 2)
        rt.cancelPendingAwaits()
        calls.removeAll()

        rt.handle("unguarded")
        rt.handle("unguarded")
        XCTAssertEqual(rt.value(of: "starts"), .int(7))
        XCTAssertEqual(calls.count, 2)
        rt.cancelPendingAwaits()
    }

    func testWithAnimationPreservedAcrossAwaitResume() throws {
        var call: LoomCall?
        let libs = makeLibraries(onFetch: { _, c in call = c })
        let doc = try LoomCompiler.compile("""
        import api
        state step = 0
        on go() {
            withAnimation(0.3) {
                step = 1
                let v = await api.fetch(1)
                step = v
            }
        }
        Text("\\(step)")
        """, libraries: libs, trust: .app)
        let rt = LoomRuntime(document: doc, libraries: libs, trust: .app)
        _ = rt.flush()
        rt.handle("go")
        let first = rt.flush()
        XCTAssertEqual(first.animation, 0.3, accuracy: 0.001)
        XCTAssertEqual(rt.value(of: "step"), .int(1))

        call?.reply(.int(2))
        spin(0.5) { rt.value(of: "step") == .int(2) }
        let resumed = rt.flush()
        XCTAssertEqual(resumed.animation, 0.3, accuracy: 0.001)
    }

    func testAsyncFuncHelpersAndShortCircuitOperators() throws {
        var called: [Int] = []
        let libs = makeLibraries(onFetch: { args, call in
            let n = args[0].asInt ?? 0
            called.append(n)
            call.reply(n == 0 ? .null : .int(n * 3))
        })
        let doc = try LoomCompiler.compile("""
        import api
        state out = nil
        async func load(x) {
            if x < 0 { return "neg" }
            let a = await api.fetch(x)
            return a ?? -1
        }
        on go() {
            let r1 = false && await api.fetch(100)
            let r2 = true || await api.fetch(200)
            let r3 = "present" ?? await api.fetch(300)
            let r4 = false ? await api.fetch(400) : await api.fetch(4)
            let r5 = await load(-5)
            let r6 = await load(5)
            let r7 = await load(0)
            out = [r1, r2, r3, r4, r5, r6, r7]
        }
        Text("ok")
        """, libraries: libs, trust: .app)
        let rt = LoomRuntime(document: doc, libraries: libs, trust: .app)
        rt.handle("go")
        spin(1.0) { rt.value(of: "out") != .null }
        XCTAssertEqual(called, [4, 5, 0])
        XCTAssertEqual(rt.value(of: "out"), .list([.bool(false), .bool(true), .string("present"), .int(12), .string("neg"), .int(15), .int(-1)]))
    }

    func testNoRuntimeLeakWithPendingAwaitsAndHeldCalls() throws {
        var heldCalls: [LoomCall] = []
        var cancelledCount = 0
        let libs = makeLibraries(onFetch: { _, call in
            call.onCancel { cancelledCount += 1 }
            heldCalls.append(call)
        })
        let doc = try LoomCompiler.compile("""
        import api
        state x = 0
        exclusive on go() {
            x = await api.fetch(1)
        }
        Text("\\(x)")
        """, libraries: libs, trust: .app)

        weak var weakRuntime: LoomRuntime?
        autoreleasepool {
            let rt = LoomRuntime(document: doc, libraries: libs, trust: .app)
            weakRuntime = rt
            rt.handle("go")
            XCTAssertEqual(rt.pendingAwaitCount, 1)
        }
        XCTAssertNil(weakRuntime, "LoomRuntime leaked with pending await")
        XCTAssertEqual(cancelledCount, 1)
        XCTAssertEqual(heldCalls.count, 1)
        XCTAssertTrue(heldCalls[0].isCancelled)
        heldCalls[0].reply(.int(999))
        spin(0.05)
    }

    func testTimeSleepCompletesAndCancels() throws {
        let doc = try LoomCompiler.compile("""
        import time
        state done = false
        state cancelled = false
        on fast() {
            let ok = await time.sleep(25)
            done = ok
        }
        on slow() {
            try {
                let _ = await(timeout: 0.03) time.sleep(5000)
            } catch err {
                cancelled = err == "timeout"
            }
        }
        Text("ok")
        """, libraries: .standard, trust: .untrusted)
        let rt = LoomRuntime(document: doc, libraries: .standard, trust: .untrusted)
        rt.handle("fast")
        spin(0.5) { rt.value(of: "done") == .bool(true) }
        XCTAssertEqual(rt.value(of: "done"), .bool(true))

        rt.handle("slow")
        spin(0.5) { rt.value(of: "cancelled") == .bool(true) }
        XCTAssertEqual(rt.value(of: "cancelled"), .bool(true))
        XCTAssertEqual(rt.pendingAwaitCount, 0)
    }

    func testHostInvokesAsyncFunctionsByNameUnderTheCallersTrust() {
        var calls: [[Value]] = []
        let libs = makeLibraries(onFetch: { args, call in
            calls.append(args)
            call.reply(.string("got \(args[0].text)"))
        }, onSend: { args, call in
            calls.append(args)
            call.reply(.null)
        })
        var results: [Result<Value, LoomCallError>] = []
        func call(_ trust: LoomTrust) -> LoomCall {
            LoomCall(trust: trust, token: LoomCallToken { results.append($0) }, send: { _, _ in })
        }

        XCTAssertNil(libs.invokeAsync("api.fetch", [.int(7)], call(.untrusted)))
        XCTAssertEqual(calls, [[.int(7)]])
        if case let .success(value) = results.last { XCTAssertEqual(value, .string("got 7")) } else { XCTFail("no reply") }

        XCTAssertEqual(libs.invokeAsync("api.send", [.int(1)], call(.untrusted)), "api.send needs user access; this screen is untrusted")
        XCTAssertNil(libs.invokeAsync("api.send", [.int(1)], call(.user)))
        XCTAssertEqual(libs.invokeAsync("api.nothing", [], call(.app)), "unknown function api.nothing")
        XCTAssertEqual(libs.invokeAsync("api.missing", [], call(.app)), "unimplemented")
        XCTAssertEqual(libs.invokeAsync("api.fetch", [], call(.app)), "api.fetch takes 1 arguments, not 0")
        XCTAssertEqual(libs.invokeAsync("format.number", [.int(1)], call(.app)), "unknown function format.number")
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(results.count, 2)
    }
}

#if !canImport(ObjectiveC)
func autoreleasepool<Result>(invoking body: () throws -> Result) rethrows -> Result {
    try body()
}
#endif
