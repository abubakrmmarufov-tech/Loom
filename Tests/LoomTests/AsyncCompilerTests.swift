import XCTest
@testable import LoomCompiler
@testable import LoomCore

final class AsyncCompilerTests: XCTestCase {
    private func testLibraries() -> LoomLibraries {
        let api = LoomLibrary(name: "api", summary: "Test async API.", functions: [
            LoomFunction("fetch", ["id"], kind: .async, access: .public, summary: "Fetch by id."),
            LoomFunction("send", ["amount"], kind: .async, access: .user, summary: "Send amount."),
            LoomFunction("secret", [], kind: .async, access: .app, summary: "App-only async."),
            LoomFunction("ping", [], kind: .action, access: .public, summary: "Sync action."),
            LoomFunction("calc", ["x"], kind: .pure, access: .public, summary: "Pure query."),
            LoomFunction("confirm", ["event", "title", "text"], kind: .action, access: .user, summary: "Legacy event confirm."),
            LoomFunction("confirm", ["title", "text"], kind: .async, access: .user, summary: "Async confirm."),
        ])
        let libs = LoomLibraries.standard.merged(with: LoomLibraries([api]))
        return libs
    }

    private func compile(_ source: String, trust: LoomTrust = .app) throws -> Document {
        try LoomCompiler.compile(source, libraries: testLibraries(), trust: trust)
    }

    private func assertCompileFails(_ source: String, trust: LoomTrust = .app, containing expected: String, file: StaticString = #filePath, line: UInt = #line) {
        do {
            _ = try compile(source, trust: trust)
            XCTFail("Expected compile error containing '\(expected)'", file: file, line: line)
        } catch let e as CompileError {
            XCTAssertTrue(e.message.contains(expected), "Expected '\(expected)' in '\(e.message)'", file: file, line: line)
        } catch {
            XCTFail("Unexpected error type: \(error)", file: file, line: line)
        }
    }

    private func allOps(in doc: Document) -> [ActionOp] {
        var out: [ActionOp] = []
        func collect(_ ops: [ActionOp]) {
            for op in ops {
                out.append(op)
                switch op {
                case let .animate(_, inner): collect(inner)
                case let .ifElse(_, t, o): collect(t); collect(o)
                default: break
                }
            }
        }
        for a in doc.actions { collect(a.ops) }
        return out
    }

    func testFieldAssignmentsUseTheTypeOfTheRecordTheyChange() throws {
        let declarations = """
        type Person { name: string }
        type Sound { volume: int }
        type Settings { sound: Sound, limits: [string: int] }
        state people: [string: Person] = [:]
        state scores: [string: int] = ["ann": 1]
        state settings: Settings = ["sound": ["volume": 1], "limits": ["day": 1]]

        """
        let doc = try LoomCompiler.compile(declarations + """
        on change() {
            people.ann = ["name": "Ann"]
            people["ann"].name = "Anna"
            scores.ann += 2
            settings["sound"].volume = 3
            settings["limits"].day = 4
        }
        Text("")
        """)
        let runtime = LoomRuntime(document: doc)
        XCTAssertTrue(runtime.handle("change"))
        XCTAssertEqual(runtime.value(of: "people"), .record(["ann": .record(["name": "Anna"])]))
        XCTAssertEqual(runtime.value(of: "scores"), .record(["ann": 3]))
        XCTAssertEqual(runtime.value(of: "settings"), .record(["sound": .record(["volume": 3]), "limits": .record(["day": 4])]))
        for (mutation, expected) in [
            ("people.ann = \"Ann\"", "expected Person, got string"),
            ("scores.ann = \"high\"", "expected int, got string"),
            ("settings[\"sound\"].volume = \"high\"", "expected int, got string"),
            ("settings[\"sound\"].sound = 1", "unknown field sound on Sound"),
            ("settings[\"voice\"].volume = 1", "use a declared field to update Settings")
        ] {
            assertCompileFails(declarations + "on change() { \(mutation) }\nText(\"\")", containing: expected)
        }
    }

    func testTypedStateMutationsAfterAwait() {
        for (mutation, expected) in [
            ("n = \"bad\"", "expected int, got string"),
            ("n += \"bad\"", "expected int, got string"),
            ("n.toggle()", "expected int, got bool"),
            ("numbers.append(\"bad\")", "expected int, got string"),
            ("numbers[0] = \"bad\"", "expected int, got string"),
            ("item.count = \"bad\"", "expected int, got string"),
            ("items[0].count = \"bad\"", "expected int, got string"),
            ("items[0].missing = 1", "unknown field missing on Item")
        ] {
            assertCompileFails("""
            import api
            type Item { count: int }
            state n: int = 0
            state numbers: [int] = [1]
            state item: Item = ["count": 1]
            state items: [Item] = []
            Button("Go") {
                await api.fetch(1)
                \(mutation)
            }
            """, containing: expected)
        }
    }

    func testTypedStateAssignmentWithAwait() throws {
        func source(_ fallback: String) -> String {
            """
            import api
            state n: int = 0
            Button("Go") {
                n = n == 0 ? await api.fetch(1) : \(fallback)
            }
            """
        }
        _ = try compile(source("1"))
        assertCompileFails(source("\"bad\""), containing: "expected int, got string")
    }

    func testTypedStateChecksLocalAfterAwait() {
        assertCompileFails("""
        import api
        state n: int = 0
        Button("Go") {
            let text: string = str(await api.fetch(1))
            n = text
        }
        """, containing: "expected int, got string")
    }

    func testAwaitedMutationKeepsRecordContext() throws {
        _ = try compile("""
        type Item { count: int }
        state items: [Item] = []
        async func get() { return 2 }
        Button("Go") { items = [["count": 1], ["count": await get()]] }
        """)
        assertCompileFails("""
        type Item { count: int }
        state item: Item? = nil
        state n: int = 0
        func make(v: int) -> Item = ["count": v]
        async func fresh() { return 1 }
        Button("Go") { n = (item ?? make(await fresh())).missing }
        """, containing: "unknown field missing on Item")
    }

    func testAnAwaitedRightOperandKeepsTheTypeOfTheWholeExpression() throws {
        func document(_ statement: String) throws -> Document {
            try compile("""
            type Item { name: string }
            type Folder { label: string }
            state cached: Item? = nil
            state folder: Folder? = nil
            state nick: string? = nil
            state retries: int = 0
            state ready: bool = true
            state title: string = ""
            func caption(text: string) -> string = "[" + text + "]"
            func make(name: string) -> Item = ["name": name]
            func show(item: Item) { title = item.name }
            async func load(value) { return value }
            on go() { \(statement) }
            Text(title)
            """)
        }
        for (statement, expected) in [
            ("show(cached ?? await load([\"name\": \"Loaded\"]))", "Loaded"),
            ("show(cached ?? make(await load(\"Loaded\")))", "Loaded"),
            ("title = caption(nick ?? await load(nil) ?? await load(\"Loaded\"))", "[Loaded]"),
            ("title = caption(retries || await load(\"Loaded\"))", "[Loaded]"),
            ("title = caption(ready && await load(\"Loaded\"))", "[Loaded]"),
            ("title = (folder ?? await load(make(\"Loaded\"))).name", "Loaded"),
        ] {
            let runtime = LoomRuntime(document: try document(statement))
            XCTAssertTrue(runtime.handle("go"), statement)
            _ = runtime.flush()
            XCTAssertEqual(runtime.root.style.text, expected, statement)
        }
        XCTAssertThrowsError(try document("title = caption(cached ?? make(await load(\"Loaded\")))")) { error in
            XCTAssertEqual((error as? CompileError)?.message, "expected string, got Item")
        }
    }

    func testAwaitedMutationUsesBoundStateType() throws {
        func source(_ value: String) -> String {
            """
            import api
            state value: int = 0
            state text: string = ""
            component Editor(value) {
                Button("Go") {
                    await api.fetch(1)
                    value = \(value)
                }
            }
            Editor(value: $text)
            """
        }
        _ = try compile(source("\"good\""))
        assertCompileFails(source("2"), containing: "expected string, got int")
    }

    func testBasicAwaitAndTimeoutCodegenAndRoundTrip() throws {
        let doc = try compile("""
        import api
        state status = ""
        Button("Go") {
            let ok = await api.confirm("Title", "Body")
            if ok {
                let r = await(timeout: 15) api.send(42)
                status = r.ok ? "sent" : r.error
            }
        }
        """)
        let data = doc.encoded()
        XCTAssertEqual(data[4], 7)
        let decoded = try Document(data: data)
        XCTAssertEqual(decoded, doc)
        XCTAssertEqual(decoded.encoded(), data)

        let awaits = allOps(in: doc).compactMap { op -> (Int32, Int, Int32, Int32, Int32)? in
            if case let .awaitHost(f, args, timeout, res, resume, _, _) = op {
                return (f, args.count, timeout, res, resume)
            }
            return nil
        }
        XCTAssertEqual(awaits.count, 2)
        XCTAssertEqual(doc.functions[Int(awaits[0].0)], "api.confirm")
        XCTAssertEqual(awaits[0].1, 2)
        XCTAssertEqual(awaits[0].2, -1)
        XCTAssertGreaterThanOrEqual(awaits[0].3, 0)
        XCTAssertGreaterThanOrEqual(awaits[0].4, 0)

        XCTAssertEqual(doc.functions[Int(awaits[1].0)], "api.send")
        XCTAssertEqual(awaits[1].1, 1)
        XCTAssertGreaterThanOrEqual(awaits[1].2, 0)
        XCTAssertGreaterThanOrEqual(awaits[1].3, 0)
        XCTAssertGreaterThanOrEqual(awaits[1].4, 0)
    }

    func testDualKindOverloadsCoexist() throws {
        let doc = try compile("""
        import api
        state status = ""
        on confirmed(ok) {
            status = ok ? "legacy" : "no"
        }
        VStack {
            Button("Legacy") {
                api.confirm("confirmed", "T", "B")
            }
            Button("Async") {
                let ok = await api.confirm("T", "B")
                status = ok ? "async" : "no"
            }
        }
        """)
        let ops = allOps(in: doc)
        XCTAssertTrue(ops.contains { if case .host = $0 { return true }; return false })
        XCTAssertTrue(ops.contains { if case .awaitHost = $0 { return true }; return false })
        let decoded = try Document(data: doc.encoded())
        XCTAssertEqual(decoded, doc)
    }

    func testSyncDocumentKeepsFormatVersionFour() throws {
        let doc = try compile("""
        import api
        state n = 0
        Button("Tap") {
            n += 1
            api.ping()
        }
        """)
        let data = doc.encoded()
        XCTAssertEqual(data[4], 4)
        XCTAssertFalse(doc.actions.contains { $0.isAsync || $0.usesV7 })
        XCTAssertEqual(try Document(data: data), doc)
    }

    func testLocalsPreservedAcrossAwaitsUseSetLocalNotBind() throws {
        let doc = try compile("""
        import api
        state out = ""
        Button("Go") {
            let prefix = "hi:"
            var acc = 1
            let a = await api.fetch(1)
            acc += a
            let b = await api.fetch(acc)
            out = prefix + str(acc + b)
        }
        """)
        let ops = allOps(in: doc)
        XCTAssertFalse(ops.contains { if case .bind = $0 { return true }; return false })
        let setLocals = ops.compactMap { op -> Int32? in
            if case let .setLocal(idx, _) = op { return idx }
            return nil
        }
        XCTAssertTrue(setLocals.contains(0))
        XCTAssertTrue(setLocals.contains(1))
        XCTAssertEqual(try Document(data: doc.encoded()), doc)
    }

    func testAwaitInsideIfForAndNestedBlocks() throws {
        let doc = try compile("""
        import api
        state items = [1, 2, 3]
        state total = 0
        Button("Run") {
            for x, i in items {
                if x > 1 {
                    let v = await api.fetch(x + i)
                    for y in [10, 20] {
                        let w = await api.fetch(v + y)
                        total += w
                    }
                } else {
                    total += 1
                }
            }
        }
        """)
        let ops = allOps(in: doc)
        let awaitCount = ops.filter { if case .awaitHost = $0 { return true }; return false }.count
        let jumpCount = ops.filter { if case .jump = $0 { return true }; return false }.count
        XCTAssertEqual(awaitCount, 2)
        XCTAssertGreaterThanOrEqual(jumpCount, 4)
        XCTAssertEqual(try Document(data: doc.encoded()), doc)
    }

    func testTryCatchAndNestedTryCatch() throws {
        let doc = try compile("""
        import api
        state status = ""
        Button("Run") {
            try {
                let a = await api.fetch(1)
                try {
                    let b = await api.fetch(a)
                    status = str(b)
                } catch innerErr {
                    let fallback = await api.fetch(99)
                    status = "inner:" + str(innerErr) + ":" + str(fallback)
                }
            } catch outerErr {
                status = "outer:" + str(outerErr)
            }
        }
        """)
        let awaits = allOps(in: doc).compactMap { op -> (Int32, Int32, Int32)? in
            if case let .awaitHost(_, args, _, _, _, catchLocal, onError) = op {
                return (args.first ?? -1, catchLocal, onError)
            }
            return nil
        }
        XCTAssertEqual(awaits.count, 3)
        XCTAssertTrue(awaits.allSatisfy { $0.1 >= 0 && $0.2 >= 0 })
        let distinctCatchTargets = Set(awaits.map { $0.2 })
        XCTAssertEqual(distinctCatchTargets.count, 2)
        let fetchOneCatch = awaits.first { doc.exprs[Int($0.0)].code == [.push(.int(1))] }?.2
        let fetchFallbackCatch = awaits.first { doc.exprs[Int($0.0)].code == [.push(.int(99))] }?.2
        let fetchInnerCatch = awaits.first { doc.exprs[Int($0.0)].code != [.push(.int(1))] && doc.exprs[Int($0.0)].code != [.push(.int(99))] }?.2
        XCTAssertNotNil(fetchOneCatch)
        XCTAssertEqual(fetchOneCatch, fetchFallbackCatch)
        XCTAssertNotEqual(fetchOneCatch, fetchInnerCatch)
        XCTAssertEqual(try Document(data: doc.encoded()), doc)
    }

    func testUnnamedCatchAndWithAnimationAndExclusive() throws {
        let doc = try compile("""
        import api
        state n = 0
        exclusive on refresh(x) {
            withAnimation(0.3) {
                try {
                    n = await api.fetch(x)
                } catch {
                    n = -1
                }
            }
        }
        VStack {
            Button("A", exclusive: true) {
                await api.fetch(1)
            }
            Text("B").onTap(exclusive: true) {
                await api.fetch(2)
            }
            Text("C").reveal(trailing: "Del", exclusive: true) {
                await api.fetch(3)
            }
            for x in [1, 2] {
                Text("\\(x)")
            }.onMove(exclusive: true) {
                await api.fetch(from)
            }
        }
        """)
        let exclusiveCount = doc.actions.filter(\.exclusive).count
        XCTAssertEqual(exclusiveCount, 5)
        let animActions = doc.actions.filter { a in
            a.ops.contains { if case .animate(300, _) = $0 { return true }; return false }
        }
        XCTAssertGreaterThanOrEqual(animActions.count, 2)
        let decoded = try Document(data: doc.encoded())
        XCTAssertEqual(decoded, doc)
        XCTAssertEqual(decoded.actions.filter(\.exclusive).count, 5)
    }

    func testActionFunctionsAndPureFunctionsCoexist() throws {
        let doc = try compile("""
        import api
        import format
        state result = ""
        func double(x) = x * 2
        func clamped(x) { return min(x, 10) }
        func formatted(x) { format.number(x) }
        func bump(x) {
            result = formatted(clamped(double(x)))
        }
        async func loadPair(a, b) {
            let x = await api.fetch(a)
            if x == nil {
                return "empty"
            }
            let y = await api.fetch(b)
            return str(x) + "+" + str(y)
        }
        VStack {
            Text(formatted(clamped(double(3))))
            Button("Go") {
                bump(4)
                let pair = await loadPair(1, 2)
                result = pair
            }
        }
        """)
        let awaits = allOps(in: doc).filter { if case .awaitHost = $0 { return true }; return false }
        XCTAssertEqual(awaits.count, 2)
        XCTAssertEqual(try Document(data: doc.encoded()), doc)
    }

    func testFlatAwaitSequenceHonorsGeneratedActionBudget() throws {
        func source(_ count: Int) -> String {
            let body = String(repeating: "await api.fetch(1)\n", count: count)
            return "import api\non go() {\n\(body)}\nText(\"ok\")"
        }

        let limit = 4096
        let doc = try compile(source(limit), trust: .user)
        var next = try XCTUnwrap(doc.handlers.first?.action)
        var visited = Set<Int32>()
        while next >= 0 {
            guard visited.insert(next).inserted, doc.actions.indices.contains(Int(next)),
                  doc.actions[Int(next)].ops.count == 1,
                  case let .awaitHost(_, _, _, _, resume, _, _) = doc.actions[Int(next)].ops[0] else {
                return XCTFail("expected one await per continuation")
            }
            next = resume
        }
        XCTAssertEqual(visited.count, limit)
        assertCompileFails(source(limit + 1), trust: .user, containing: "more than \(limit) generated actions")
    }

    func testTerminalHelperParameterInitializationRequiresV7() throws {
        let compiled = try compile("""
        state result = 0
        func save(value) { result = value }
        on go() { save(42) }
        Text("ok")
        """)
        let data = compiled.encoded()
        XCTAssertEqual(data[4], 7)
        let decoded = try Document(data: data)
        let runtime = LoomRuntime(document: decoded)
        XCTAssertTrue(runtime.handle("go"))
        XCTAssertEqual(runtime.value(of: "result"), .int(42))
    }

    func testSequentialHelpersDoNotConsumeNestingDepth() throws {
        let calls = String(repeating: "bump(1)\n", count: 33)
        let doc = try compile("""
        state total = 0
        func bump(amount) { total += amount }
        on go() { \(calls) }
        Text("ok")
        """)
        let runtime = LoomRuntime(document: try Document(data: doc.encoded()))
        XCTAssertTrue(runtime.handle("go"))
        XCTAssertEqual(runtime.value(of: "total"), .int(33))
        assertCompileFails("""
        async func recurse() { await recurse() }
        on go() { await recurse() }
        Text("ok")
        """, containing: "expands too deeply")
    }

    func testDocumentCachesAsyncFlagAcrossActionEditsAndDecode() throws {
        let libs = testLibraries()
        var doc = try compile("""
        import api
        on go() { api.ping() }
        Text("ok")
        """)
        XCTAssertEqual(Mirror(reflecting: doc).descendant("hasAsyncActions") as? Bool, false)
        XCTAssertTrue(libs.resolve(doc, trust: .user).asyncAllowed.isEmpty)
        let sync = doc
        let index = Int(try XCTUnwrap(doc.handlers.first?.action))
        doc.actions[index].ops = [.awaitHost(function: 0, args: [], timeout: -1, resultLocal: -1, resume: -1, catchLocal: -1, onError: -1)]
        doc.functions[0] = "api.secret"
        XCTAssertTrue(doc.hasAsyncActions)
        XCTAssertFalse(sync.hasAsyncActions)
        XCTAssertEqual(libs.resolve(doc, trust: .user).asyncAllowed, [false])
        XCTAssertTrue(try Document(data: doc.encoded()).hasAsyncActions)
        XCTAssertTrue(try XCTUnwrap(libs.violation(doc, trust: .user)).contains("needs app access"))
        doc.actions[index] = Action(ops: [])
        XCTAssertFalse(doc.hasAsyncActions)
        doc.actions[index].exclusive = true
        XCTAssertTrue(doc.hasAsyncActions)
        doc.actions.removeAll()
        XCTAssertFalse(doc.hasAsyncActions)
    }

    func testShortCircuitAwaitLowersToBranches() throws {
        let doc = try compile("""
        import api
        state cond = false
        state out = nil
        Button("Go") {
            let a = cond && await api.fetch(1)
            let b = cond || await api.fetch(2)
            let c = out ?? await api.fetch(3)
            let d = cond ? await api.fetch(4) : await api.fetch(5)
            out = [a, b, c, d]
        }
        """)
        let ops = allOps(in: doc)
        let ifCount = ops.filter { if case .ifElse = $0 { return true }; return false }.count
        let awaitCount = ops.filter { if case .awaitHost = $0 { return true }; return false }.count
        XCTAssertEqual(ifCount, 4)
        XCTAssertEqual(awaitCount, 5)
        XCTAssertEqual(try Document(data: doc.encoded()), doc)
    }

    func testCompileErrorsForAwaitOutsideActions() {
        assertCompileFails("""
        import api
        Text(await api.fetch(1))
        """, containing: "await is only allowed inside actions")

        assertCompileFails("""
        import api
        Text("hi").opacity(await api.fetch(1))
        """, containing: "await is only allowed inside actions")

        assertCompileFails("""
        import api
        if await api.fetch(1) { Text("a") }
        """, containing: "await is only allowed inside actions")

        assertCompileFails("""
        import api
        for x in await api.fetch(1) { Text("\\(x)") }
        """, containing: "await is only allowed inside actions")

        assertCompileFails("""
        import api
        VStack {
            let x = await api.fetch(1)
            Text("\\(x)")
        }
        """, containing: "await is only allowed inside actions")

        assertCompileFails("""
        import api
        state x = await api.fetch(1)
        Text("\\(x)")
        """, containing: "await is only allowed inside actions")

        assertCompileFails("""
        import api
        meta title = await api.fetch(1)
        Text("hi")
        """, containing: "await is only allowed inside actions")

        assertCompileFails("""
        import api
        func bad() = await api.fetch(1)
        Text("\\(bad())")
        """, containing: "await is only allowed inside actions")

        assertCompileFails("""
        import api
        func bad() { return await api.fetch(1) }
        Text("\\(bad())")
        """, containing: "bad is an action function; call it inside an action")

        assertCompileFails("""
        import api
        state xs = [1, 2]
        Button("Go") {
            let ys = map(xs, x => await api.fetch(x))
            xs = ys
        }
        """, containing: "await is not allowed inside a lambda")
    }

    func testCompileErrorsForMisuseOfAsyncFunctionsAndModifiers() {
        assertCompileFails("""
        import api
        Button("Go") {
            await api.ping()
        }
        """, containing: "is not async; remove `await`")

        assertCompileFails("""
        import api
        Button("Go") {
            await api.calc(1)
        }
        """, containing: "is not async; remove `await`")

        assertCompileFails("""
        import api
        Button("Go") {
            api.fetch(1)
        }
        """, containing: "is async; call it with `await`")

        assertCompileFails("""
        import api
        Text("\\(api.fetch(1))")
        """, containing: "is async; call it with `await` inside an action")

        assertCompileFails("""
        import api
        Button("Go") {
            await api.fetch(1, 2)
        }
        """, containing: "takes 1 arguments")

        assertCompileFails("""
        import api
        Button("Go") {
            await api.secret()
        }
        """, trust: .user, containing: "needs app access")

        assertCompileFails("""
        Button("Go") {
            await api.fetch(1)
        }
        """, containing: "add `import api`")

        assertCompileFails("""
        import api
        async func f() { await api.fetch(1) }
        Text("\\(f())")
        """, containing: "is async; call it with `await` inside an action")

        assertCompileFails("""
        import api
        async func f() { await api.fetch(1) }
        Button("Go") { f() }
        """, containing: "is async; call it with `await`")

        assertCompileFails("""
        import api
        async func f() { await api.fetch(1) }
        Button("Go") { await(timeout: 5) f() }
        """, containing: "timeout: applies to library async functions")

        assertCompileFails("""
        import api
        Button("Go") {
            let x = await api.fetch(1)
            x = 2
        }
        """, containing: "is a let; declare it with var")

        assertCompileFails("""
        import api
        Button("Go") {
            return 1
        }
        """, containing: "only functions can return a value")

        assertCompileFails("""
        import api
        state e = true
        Button("Go", exclusive: e) {
            await api.fetch(1)
        }
        """, containing: "exclusive: must be a constant Bool")

        assertCompileFails("""
        import api
        async func loop() {
            await loop()
        }
        Button("Go") { await loop() }
        """, containing: "expands too deeply")
    }

    func testBinaryDecoderRejectsMalformedV7Payloads() throws {
        let doc = try compile("""
        import api
        state n = 0
        Button("Go", exclusive: true) {
            n = await api.fetch(1)
        }
        """)
        let valid = doc.encoded()
        XCTAssertEqual(valid[4], 7)

        var downgraded = valid
        downgraded[4] = 6
        XCTAssertThrowsError(try Document(data: downgraded))

        let badJump = Document(
            title: "",
            state: [],
            exprs: [],
            actions: [Action(ops: [.jump(action: 5)])],
            nodes: [Node(kind: .text)],
            root: 0
        )
        XCTAssertThrowsError(try Document(data: badJump.encoded()))

        let badAwaitResume = Document(
            title: "",
            state: [],
            exprs: [],
            actions: [Action(ops: [.awaitHost(function: 0, args: [], timeout: -1, resultLocal: -1, resume: 9, catchLocal: -1, onError: -1)])],
            nodes: [Node(kind: .text)],
            root: 0,
            functions: ["api.fetch"]
        )
        XCTAssertThrowsError(try Document(data: badAwaitResume.encoded()))

        let badAwaitError = Document(
            title: "",
            state: [],
            exprs: [],
            actions: [Action(ops: [.awaitHost(function: 0, args: [], timeout: -1, resultLocal: -1, resume: -1, catchLocal: -1, onError: 9)])],
            nodes: [Node(kind: .text)],
            root: 0,
            functions: ["api.fetch"]
        )
        XCTAssertThrowsError(try Document(data: badAwaitError.encoded()))

        let badLocal = Document(
            title: "",
            state: [],
            exprs: [],
            actions: [Action(ops: [.awaitHost(function: 0, args: [], timeout: -1, resultLocal: 300, resume: -1, catchLocal: -1, onError: -1)])],
            nodes: [Node(kind: .text)],
            root: 0,
            functions: ["api.fetch"]
        )
        XCTAssertThrowsError(try Document(data: badLocal.encoded()))
    }

    func testArgumentsBeforeAnAwaitAreCheckedLikeOtherArguments() throws {
        func document(_ call: String) throws -> Document {
            try compile("""
            type Item { name: string }
            enum Tab { all, unread }
            state ready: bool = false
            state title: string = ""
            func add(item: Item, note: string) { title = item.name + note }
            func pick(tab: Tab, note: string) { title = tab + note }
            func list(tabs: [Tab], note: string) { title = join(tabs, ",") + note }
            func label(item: Item, note: string) -> string = item.name + note
            async func load() { return "!" }
            on go() { \(call) }
            Text(title)
            """)
        }
        for (call, expected) in [
            ("add([\"name\": \"Ada\"], await load())", "Ada!"),
            ("title = label([\"name\": \"Ada\"], await load())", "Ada!"),
            ("pick(ready ? .all : .unread, await load())", "unread!"),
            ("list([.all, .unread], await load())", "all,unread!"),
        ] {
            let runtime = LoomRuntime(document: try document(call))
            XCTAssertTrue(runtime.handle("go"), call)
            _ = runtime.flush()
            XCTAssertEqual(runtime.root.style.text, expected, call)
        }
        for (call, message) in [
            ("add([\"nme\": \"Ada\"], await load())", "unknown field nme on Item"),
            ("add([\"name\": 5], await load())", "expected string, got int"),
            ("pick(ready ? .all : .unred, await load())", "unknown case unred on Tab"),
        ] {
            XCTAssertThrowsError(try document(call), call) { error in
                XCTAssertEqual((error as? CompileError)?.message, message, call)
            }
        }
    }
}
