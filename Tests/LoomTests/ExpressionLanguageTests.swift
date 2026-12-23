import XCTest
@testable import LoomCompiler
@testable import LoomCore

final class ExpressionLanguageTests: XCTestCase {
    func testFixedPreservesIntegerDigitsBeyondDoublePrecision() {
        let expression = Expr(code: [.slot(0), .slot(1), .call(.fixed, 2)])
        for integer in [Int.min, -9_007_199_254_740_993, 9_007_199_254_740_993, Int.max] {
            for (digits, suffix) in [(-1, ""), (0, ""), (2, ".00"), (11, ".0000000000")] {
                let output = VM.eval(expression, slots: [.int(integer), .int(digits)], locals: [], env: nil)
                XCTAssertEqual(output, .string(String(integer) + suffix))
            }
        }
        XCTAssertEqual(VM.eval(expression, slots: [.double(1.75), .int(1)], locals: [], env: nil), .string("1.8"))
    }

    func testBinaryOperatorsKeepPrecedenceAndStopAtOtherSymbols() throws {
        let levels: [[(String, BinaryOp)]] = [
            [("??", .coalesce)], [("||", .or)], [("&&", .and)],
            [("==", .eq), ("!=", .ne)], [("<", .lt), ("<=", .le), (">", .gt), (">=", .ge)],
            [("+", .add), ("-", .sub)], [("*", .mul), ("/", .div), ("%", .mod)]
        ]
        for (leftLevel, left) in levels.enumerated() {
            for (rightLevel, right) in levels.enumerated() {
                for (first, a) in left {
                    for (second, b) in right {
                        let source = "x \(first) y \(second) z"
                        var lexer = Lexer(source)
                        var parser = Parser(try lexer.tokens())
                        let expression = try parser.expr()
                        if leftLevel >= rightLevel {
                            guard case let .binary(outer, .binary(inner, _, _), _) = expression else { return XCTFail(source) }
                            XCTAssertEqual([inner, outer], [a, b], source)
                        } else {
                            guard case let .binary(outer, _, .binary(inner, _, _)) = expression else { return XCTFail(source) }
                            XCTAssertEqual([outer, inner], [a, b], source)
                        }
                        XCTAssertEqual(parser.tok.kind, .eof, source)
                    }
                }
            }
        }
        for symbol in ["=", "=>", "!", "?", "->", "+=", "-=", "*=", ",", ":", ")", "]", "}", "..."] {
            var lexer = Lexer("1 \(symbol) y")
            var parser = Parser(try lexer.tokens())
            _ = try parser.binary(0)
            XCTAssertEqual(parser.tok.kind, .symbol(symbol), symbol)
        }
    }

    func testArgumentListsPreserveLabelsAndTrailingCommas() throws {
        var lexer = Lexer("Panel(1, next: { },).size(width: 2, height: 3,).show().hide")
        var parser = Parser(try lexer.tokens())
        guard case let .call(_, args, _, _, modifiers, _) = try parser.view() else { return XCTFail() }
        XCTAssertEqual(args.map(\.label), [nil, "next"])
        guard case .action = args.last?.value else { return XCTFail() }
        XCTAssertEqual(modifiers.map { $0.args.map(\.label) }, [["width", "height"], [], []])
        XCTAssertEqual(parser.tok.kind, .eof)
    }

    func testColorRejectsDuplicateLabelsIncludingAlphaAlias() throws {
        for (source, key) in [("color(light: 1, light: 2)", "light"),
                              ("colour(alpha: 1, opacity: 2)", "opacity"),
                              ("color(opacity: 1, alpha: 2)", "opacity")] {
            var lexer = Lexer(source)
            var parser = Parser(try lexer.tokens())
            XCTAssertThrowsError(try parser.expr(), source) { error in
                XCTAssertEqual((error as? CompileError)?.message, "duplicate color() argument \(key):", source)
            }
        }
        var lexer = Lexer("colour(dark: 2, light: 1, alpha: 3)")
        var parser = Parser(try lexer.tokens())
        guard case let .call("colour", args, _) = try parser.expr() else { return XCTFail() }
        XCTAssertEqual(args.count, 3)
        guard case .literal(.int(1)) = args.first, case .literal(.int(3)) = args.last else { return XCTFail() }
    }

    func testCallsOutsideColorExpressionsKeepSourceOrder() throws {
        for prefix in ["color", "await color", "await palette.color"] {
            var lexer = Lexer("\(prefix)(dark: 1, light: 2,)")
            var parser = Parser(try lexer.tokens())
            let args: [ExprAST]
            switch try parser.statement() {
            case let .callAction(_, values, _), let .awaitStmt(_, values, _, _): args = values
            default: return XCTFail(prefix)
            }
            XCTAssertEqual(args.count, 2, prefix)
            guard case .literal(.int(1)) = args.first, case .literal(.int(2)) = args.last else { return XCTFail(prefix) }
            XCTAssertEqual(parser.tok.kind, .eof, prefix)
        }
    }

    func testMethodArgumentsRequireSeparators() throws {
        for source in ["x.clamp(1 2)", "x.clamp(low: 1 high: 2)"] {
            var lexer = Lexer(source)
            var parser = Parser(try lexer.tokens())
            XCTAssertThrowsError(try parser.expr(), source) { error in
                XCTAssertEqual((error as? CompileError)?.message, "expected ',' or ')'", source)
            }
        }
        var lexer = Lexer("x.clamp(low: 1, high: 2,)")
        var parser = Parser(try lexer.tokens())
        guard case let .call("clamp", args, _) = try parser.expr() else { return XCTFail() }
        XCTAssertEqual(args.count, 3)
        guard case .ident("x", _) = args.first else { return XCTFail() }
        XCTAssertEqual(parser.tok.kind, .eof)
    }

    func testArgumentListsRejectMissingSeparators() throws {
        for source in ["Panel(1 2)", "Panel().size(1 2)", "Panel(f(1 2))"] {
            var lexer = Lexer(source)
            var parser = Parser(try lexer.tokens())
            XCTAssertThrowsError(try parser.view(), source) { error in
                XCTAssertEqual((error as? CompileError)?.message, "expected ',' or ')'", source)
            }
        }
    }

    func testComponentLookupCapturesCallerLocalsButNotCallerParameters() throws {
        let source = """
        state title = "state"
        component Caption() { Text(title) }
        component SectionLabel(title) {
            VStack {
                Text(title)
                Caption()
                VStack {
                    let title = title + "/local"
                    Text(title)
                    Caption()
                }
            }
        }
        VStack { SectionLabel(title: title + "/parameter") }
        """
        let compiled = try LoomCompiler.compile(source)
        for document in [compiled, try roundTrip(compiled)] {
            let runtime = LoomRuntime(document: document)
            XCTAssertEqual(texts(runtime.root), ["state/parameter", "state", "state/parameter/local", "state/parameter/local"])
            runtime.set("title", .string("changed"))
            _ = runtime.flush()
            XCTAssertEqual(texts(runtime.root), ["changed/parameter", "changed", "changed/parameter/local", "changed/parameter/local"])
        }
    }

    func testMixedRecordAndListLiteralsRejectDroppedFields() throws {
        for source in ["[1, name: 2]", #"["name": 2, 1]"#, "[name: 2, 1, ...other]"] {
            var lexer = Lexer(source)
            var parser = Parser(try lexer.tokens())
            XCTAssertThrowsError(try parser.expr(), source) { error in
                XCTAssertEqual((error as? CompileError)?.message, "record fields cannot mix with list items", source)
            }
        }
        var lexer = Lexer("[[name: 2], [name: 3]]")
        var parser = Parser(try lexer.tokens())
        guard case let .list(items) = try parser.expr() else { return XCTFail() }
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(parser.tok.kind, .eof)
    }

    func testInlineRecordAndListParametersRespectShadowingAndCallerLocals() throws {
        let source = #"""
        state value = 3
        func pair(record) = record.left + record.right
        func headValue(items) = items[0]
        component Sample(record, items) {
            VStack {
                Text(str(pair(record)))
                Text(str(headValue(items)))
                VStack {
                    let record = ["left": value, "right": 10]
                    let items = [value + 1]
                    Text(str(pair(record)))
                    Text(str(headValue(items)))
                    Text(str(pair(outer)))
                }
            }
        }
        VStack {
            let outer = ["left": value, "right": 100]
            Sample(record: ["left": 1, "right": value], items: [value * 2])
        }
        """#
        let document = try LoomCompiler.compile(source)
        let runtime = LoomRuntime(document: try roundTrip(document))
        XCTAssertEqual(texts(runtime.root), ["4", "6", "13", "4", "103"])
        runtime.set("value", .int(5))
        _ = runtime.flush()
        XCTAssertEqual(texts(runtime.root), ["6", "10", "15", "6", "105"])
    }

    func testInterpolationRegistersEnvironmentSlots() throws {
        let source = #"Text("\(env.rtl ? 1 : 0)/\(env.reduceMotion ? 1 : 0)/\(env.rtl ? 1 : 0)")"#
        let document = try LoomCompiler.compile(source)
        XCTAssertNotNil(document.slot(named: "env.rtl"))
        XCTAssertNotNil(document.slot(named: "env.reduceMotion"))
        XCTAssertNil(document.slot(named: "env.reduceTransparency"))
        let runtime = LoomRuntime(document: document)
        XCTAssertEqual(texts(runtime.root), ["0/0/0"])
        runtime.set("env.rtl", .bool(true))
        _ = runtime.flush()
        XCTAssertEqual(texts(runtime.root), ["1/0/1"])
    }

    func testInlineEstimateCountsEachArgumentAndSubstitutedField() throws {
        var lexer = Lexer(#"label([value, value], ["title": "item \(value)"])"#)
        var parser = Parser(try lexer.tokens())
        let expression = try parser.expr()
        let generator = Codegen(file: FileAST(), includesSourceMap: false)
        XCTAssertEqual(generator.nodeCount(expression, nil), 8)
        let scope = Scope(parent: nil)
        scope.params["value"] = (.binary(.add, .literal(.int(1)), .literal(.int(2))), Scope(parent: nil))
        XCTAssertEqual(generator.nodeCount(expression, scope), 14)
    }

    func testSharedAndRecursiveInlineEstimatesKeepRuntimeValues() throws {
        let source = #"""
        state input = 3
        func seed(x) = x * 2
        func coarse(x) = seed(x) + seed(x)
        func fine(x) = coarse(x) + coarse(x)
        func tree(n) = n <= 0 ? 1 : tree(n - 1) + tree(n - 1)
        VStack { Text(str(fine(input))); Text(str(coarse(input))); Text(str(tree(input))) }
        """#
        let mapped = try LoomCompiler.compileWithSourceMap(source)
        let simple = try LoomCompiler.compile(source)
        XCTAssertEqual(mapped.document.encoded(), simple.encoded())
        let runtime = LoomRuntime(document: simple)
        XCTAssertEqual(runtime.root.children.map(\.style.text), ["24", "12", "8"])
        runtime.set("input", .int(4))
        _ = runtime.flush()
        XCTAssertEqual(runtime.root.children.map(\.style.text), ["32", "16", "16"])
    }

    func texts(_ e: Element) -> [String] {
        var out: [String] = []
        if e.kind == .text { out.append(e.style.text) }
        for c in e.children { out += texts(c) }
        return out
    }

    func elements(_ e: Element, _ kind: NodeKind) -> [Element] {
        var out: [Element] = []
        if e.kind == kind { out.append(e) }
        for c in e.children { out += elements(c, kind) }
        return out
    }

    func tap(_ rt: LoomRuntime, _ id: String) throws {
        var found: Element?
        func visit(_ e: Element) { if e.style.id == id { found = e }; e.children.forEach(visit) }
        visit(rt.root)
        let e = try XCTUnwrap(found, "no element \(id)")
        rt.perform(action: try XCTUnwrap(e.style.onTap), on: e)
        _ = rt.flush()
    }

    func roundTrip(_ doc: Document) throws -> Document {
        let back = try Document(data: doc.encoded())
        XCTAssertEqual(back, doc)
        return back
    }

    func testViewLetIsEvaluatedOnceAndShared() throws {
        let doc = try LoomCompiler.compile("""
        state m = 2
        state pick = 0
        VStack {
            let lead = m * 100 + 7
            let twice = lead * 2
            for c in range(3) key c {
                let k = lead + c
                Text("\\(k)/\\(twice)").background(k == pick ? .accent : .clear)
            }
        }
        """)
        let rt = LoomRuntime(document: try roundTrip(doc))
        _ = rt.flush()
        XCTAssertEqual(texts(rt.root), ["207/414", "208/414", "209/414"])
        XCTAssertEqual(elements(rt.root, .bind).count, 4)
        let leadUses = doc.exprs.filter { $0.code.contains(.push(.int(100))) }
        XCTAssertEqual(leadUses.count, 1)

        let before = rt.stats.evaluations
        rt.set("pick", .int(208))
        _ = rt.flush()
        XCTAssertLessThanOrEqual(rt.stats.evaluations - before, 3)

        rt.set("m", .int(3))
        _ = rt.flush()
        XCTAssertEqual(texts(rt.root), ["307/614", "308/614", "309/614"])
    }

    func testPureFuncLetsLiveInFrameSlots() throws {
        let doc = try LoomCompiler.compile("""
        state n = 3
        func spread(x: int, k: int) -> [int] {
            let a = x * 2
            let b = a + k
            let a2 = b - 1
            return map(range(x), i => i + a + b + a2)
        }
        func fact(x: int) -> int {
            let below = x - 1
            let rest = x <= 1 ? 1 : fact(below)
            return x * rest
        }
        VStack { Text("\\(spread(n, 10))|\\(fact(n + 2))") }
        """)
        XCTAssertTrue(doc.exprs.contains { $0.code.first == .frame(5) })
        XCTAssertTrue(doc.exprs.contains { $0.code.first == .frame(3) })
        let rt = LoomRuntime(document: try roundTrip(doc))
        _ = rt.flush()
        XCTAssertEqual(texts(rt.root), ["[37, 38, 39]|120"])
        rt.set("n", .int(1))
        _ = rt.flush()
        XCTAssertEqual(texts(rt.root), ["[25]|6"])
    }

    func testConstantLetFoldsAway() throws {
        let doc = try LoomCompiler.compile("""
        state x = 1
        component Cell(w) {
            let half = w / 2
            let label = "w\\(half)"
            Text(label).frame(width: half)
        }
        VStack { Cell(w: 40).id("cell") }
        """)
        XCTAssertFalse(doc.nodes.contains { $0.kind == .bind })
        let rt = LoomRuntime(document: doc)
        XCTAssertEqual(texts(rt.root), ["w20"])
        var cell: Element?
        func visit(_ e: Element) { if e.style.id == "cell" { cell = e }; e.children.forEach(visit) }
        visit(rt.root)
        XCTAssertEqual(cell?.kind, .text)
    }

    func testModifiersOnAComponentLandBelowItsLets() throws {
        let doc = try LoomCompiler.compile("""
        state n = 3
        component Badge(v) {
            let s = v * 2
            Text("\\(s)")
        }
        VStack { Badge(v: n).id("badge") }
        """)
        let rt = LoomRuntime(document: doc)
        var badge: Element?
        func visit(_ e: Element) { if e.style.id == "badge" { badge = e }; e.children.forEach(visit) }
        visit(rt.root)
        XCTAssertEqual(badge?.kind, .text)
        XCTAssertEqual(badge?.style.text, "6")
        XCTAssertEqual(badge?.parent?.kind, .bind)
    }

    func testLetsInsideRowsFollowReorderedItems() throws {
        let doc = try LoomCompiler.compile("""
        state items = [["id": 1, "n": 10], ["id": 2, "n": 20]]
        VStack {
            for it in items key it.id {
                let doubled = it.n * 2
                Text("\\(it.id):\\(doubled)")
            }
        }
        """)
        let rt = LoomRuntime(document: doc)
        XCTAssertEqual(texts(rt.root), ["1:20", "2:40"])
        rt.set("items", .list([.record(["id": 2, "n": 21]), .record(["id": 1, "n": 10]), .record(["id": 3, "n": 5])]))
        _ = rt.flush()
        XCTAssertEqual(texts(rt.root), ["2:42", "1:20", "3:10"])
    }

    func testNestedRowsSeeTheirOuterItemChange() throws {
        let doc = try LoomCompiler.compile("""
        state items = [["id": 1, "x": "a"]]
        VStack {
            for it in items key it.id {
                for b in range(2) key b { Text("\\(it.x)\\(b)") }
            }
        }
        """)
        let rt = LoomRuntime(document: doc)
        XCTAssertEqual(texts(rt.root), ["a0", "a1"])
        rt.set("items", .list([.record(["id": 1, "x": "z"])]))
        _ = rt.flush()
        XCTAssertEqual(texts(rt.root), ["z0", "z1"])
    }

    func testLetInsideConditionalBranch() throws {
        let doc = try LoomCompiler.compile("""
        state on = false
        state v = 4
        VStack {
            if on {
                let sq = v * v
                Text("sq \\(sq)")
            } else {
                Text("off")
            }
        }
        """)
        let rt = LoomRuntime(document: doc)
        XCTAssertEqual(texts(rt.root), ["off"])
        rt.set("on", .bool(true))
        _ = rt.flush()
        XCTAssertEqual(texts(rt.root), ["sq 16"])
        rt.set("v", .int(5))
        _ = rt.flush()
        XCTAssertEqual(texts(rt.root), ["sq 25"])
    }

    func testActionLocals() throws {
        let doc = try LoomCompiler.compile("""
        state total = 0
        state log = ""
        on add(a, b) {
            let s = a + b
            var t = s * 10
            if s > 2 {
                let bonus = 1
                t += bonus
            }
            t = t + 1
            total = t
        }
        VStack {
            Text("go").id("go").onTap {
                var n = 2
                n *= 3
                if n > 5 { let w = "big"; log = w + str(n) } else { log = "small" }
                emit("add", n, 1)
            }
        }
        """)
        let rt = LoomRuntime(document: try roundTrip(doc))
        try tap(rt, "go")
        XCTAssertEqual(rt.value(of: "log"), .string("big6"))
        XCTAssertEqual(rt.value(of: "total"), .int(72))
    }

    func testAssigningALetIsACompileError() {
        XCTAssertThrowsError(try LoomCompiler.compile("""
        state x = 0
        Text("a").onTap { let y = 1; y = 2 }
        """))
    }

    func testTopLevelLetIsStillState() throws {
        let doc = try LoomCompiler.compile("""
        let count = 3
        Text("\\(count)")
        """)
        XCTAssertEqual(doc.state.map(\.name), ["count"])
    }

    func testUserFunctionsAreCompiledOnceAndCalled() throws {
        let doc = try LoomCompiler.compile("""
        state y = 2026
        state m = 1
        state names = ["Jan", "Feb", "Mar"]
        func leap(y) = (y % 4 == 0 && y % 100 != 0) || y % 400 == 0
        func days(y, m) = [31, leap(y) ? 29 : 28, 31][m]
        func label(m) { return names[m] + "!" }
        func fact(n) = n <= 1 ? 1 : n * fact(n - 1)
        VStack {
            Text("\\(label(m)) \\(days(y, m))")
            Text("\\(fact(5)) \\(days(2024, 1))")
        }
        """)
        let calls = doc.exprs.flatMap(\.code).filter { if case .apply = $0 { return true } else { return false } }
        XCTAssertGreaterThan(calls.count, 0)
        let rt = LoomRuntime(document: try roundTrip(doc))
        XCTAssertEqual(texts(rt.root), ["Feb! 28", "120 29"])
        rt.set("y", .int(2028))
        _ = rt.flush()
        XCTAssertEqual(texts(rt.root), ["Feb! 29", "120 29"])
        rt.set("names", .list(["a", "b", "c"]))
        _ = rt.flush()
        XCTAssertEqual(texts(rt.root), ["b! 29", "120 29"])
    }

    func testConstantCallsFoldAtCompileTime() throws {
        let doc = try LoomCompiler.compile("""
        func sq(x) = x * x
        state area = sq(12)
        Text("\\(sq(3))").frame(width: sq(4))
        """)
        XCTAssertEqual(doc.state.first?.initial, .int(144))
        XCTAssertFalse(doc.nodes.flatMap(\.props).contains { if case .expr = $0.value { return true } else { return false } })
    }

    func testMutuallyRecursiveFunctionsThatReadStateAreNotFolded() throws {
        let doc = try LoomCompiler.compile("""
        state base = 7
        func even(n) = n > 0 ? odd(n - 1) : base
        func odd(n) = n > 0 ? even(n - 1) : 100
        VStack {
            Text("\\(even(1))")
            Text("\\(odd(1))")
        }
        """)
        let rt = LoomRuntime(document: doc)
        XCTAssertEqual(texts(rt.root), ["100", "7"])
        rt.set("base", .int(9))
        _ = rt.flush()
        XCTAssertEqual(texts(rt.root), ["100", "9"])
    }

    func testFunctionErrors() {
        XCTAssertThrowsError(try LoomCompiler.compile("func sum(a) = a\nText(\"\")"))
        XCTAssertThrowsError(try LoomCompiler.compile("func f(a) = a\nText(\"\\(f(1, 2))\")"))
        XCTAssertThrowsError(try LoomCompiler.compile("func f(a) = a\nfunc f(b) = b\nText(\"\")"))
        XCTAssertThrowsError(try LoomCompiler.compile("func f(a) = zzz\nText(\"\")"))
    }

    func testRunawayCallsStopAtTheLimits() throws {
        let doc = try LoomCompiler.compile("""
        state n = 1000000
        state s = "abcdefgh"
        func forever(n) = forever(n + 1)
        func grow(s, n) = n == 0 ? s : grow(s + s, n - 1)
        func wide(n) = n == 0 ? 1 : wide(n - 1) + wide(n - 1)
        VStack {
            Text("[\\(forever(n))]")
            Text("[\\(count(grow(s, 31)))]")
            Text("[\\(wide(30))]")
            Text("[\\(count(grow(s, 3)))]")
        }
        """)
        let start = Date()
        let rt = LoomRuntime(document: doc)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertEqual(texts(rt.root), ["[]", "[0]", "", "[64]"])
    }

    func testMalformedCallsInBinariesAreRejectedOrHarmless() throws {
        var doc = Document(state: [StateSlot(name: "x", initial: 1)], exprs: [Expr(code: [.slot(0), .apply(0, 1)])], nodes: [Node(kind: .text, props: [Prop(.text, .expr(0))])])
        XCTAssertTrue(doc.exprs[0].deps.contains(0))
        let rt = LoomRuntime(document: try Document(data: doc.encoded()))
        XCTAssertEqual(rt.root.style.text, "")
        doc.exprs = [Expr(code: [.apply(7, 0)])]
        var bytes = [UInt8](doc.encoded())
        XCTAssertThrowsError(try Document(data: Data(bytes)))
        bytes.removeAll()
    }

    func testCollectionLambdas() throws {
        let doc = try LoomCompiler.compile("""
        state lines = [["name": "b", "price": 2, "q": 3], ["name": "a", "price": 5, "q": 0], ["name": "c", "price": 1.5, "q": 2]]
        state limit = 1
        VStack {
            Text(str(sum(lines, l => l.price * l.q)))
            Text(join(map(filter(lines, l => l.q > limit), l => l.name), ","))
            Text(join(map(sortBy(lines, l => l.price), "name"), ""))
            Text("\\(any(lines, l => l.q == 0)) \\(all(lines, l => l.price > 1)) \\(count(lines, l => l.q > 0))")
            Text("\\(first(lines, l => l.price > 1.8).name) \\(findIndex(lines, l => l.name == "c")) \\(findIndex(lines, l => false))")
            Text("\\(minBy(lines, l => l.price).name) \\(maxBy(lines, l => l.price).name)")
            Text(str(reduce(lines, 100, (acc, l) => acc - l.q)))
            Text(join(map(lines, (l, i) => "\\(i)\\(l.name)"), " "))
            Text(join(lines.map(l => l.q * 2), "+"))
            Text(str(map([1, 2, 3], x => x * 10)))
            Text(join(map(keys(["x": 1, "y": 2]), k => upper(k)), ""))
            Text(join(map(["x": 1, "y": 2], e => "\\(e.key)=\\(e.value)"), ","))
        }
        """)
        let rt = LoomRuntime(document: try roundTrip(doc))
        XCTAssertEqual(texts(rt.root), ["9", "b,c", "cba", "true true 2", "b 2 -1", "c a", "95", "0b 1a 2c", "6+0+4", "[10, 20, 30]", "XY", "x=1,y=2"])
        rt.set("limit", .int(2))
        _ = rt.flush()
        XCTAssertEqual(texts(rt.root)[1], "b")
    }

    func testIntegerLiteralsKeepDigitsBeyondDoublePrecision() throws {
        let doc = try LoomCompiler.compile("""
        let sticker = 5368324170671202286
        VStack {
            Text("\\(sticker)")
            Text(sticker == 5368324170671202287 ? "same" : "different")
            Text(str(9000000000000001))
            Text(str(9_000_000_000_000_001))
        }
        """)
        XCTAssertEqual(texts(LoomRuntime(document: try roundTrip(doc)).root), ["5368324170671202286", "different", "9000000000000001", "9000000000000001"])
    }

    func testMinimumIntegerLiteralFormatsExactly() throws {
        let doc = try LoomCompiler.compile(#"Text(formatUnits(-9223372036854775808, 0, 0, 0, ".", ",") ?? "nil")"#)
        XCTAssertEqual(texts(LoomRuntime(document: try roundTrip(doc)).root), ["-9,223,372,036,854,775,808"])
    }

    func testMinimumIntegerLiteralPreservesNumericBoundariesAndOperators() throws {
        let cases: [(String, Value)] = [
            ("-9223372036854775808", .int(.min)),
            ("- 0009223372036854775808", .int(.min)),
            ("-9_223_372_036_854_775_808", .int(.min)),
            ("-9223372036854775807", .int(Int.min + 1)),
            ("-9223372036854775809", .double(Double(Int.min))),
            ("9223372036854775807", .int(.max)),
            ("9223372036854775808", .double(-Double(Int.min))),
            ("9223372036854775809", .double(-Double(Int.min))),
            ("-9223372036854775808.0", .double(Double(Int.min))),
            ("-9223372036854775808.5", .double(Double(Int.min))),
            ("--9223372036854775808", .double(-Double(Int.min))),
            ("---9223372036854775808", .double(Double(Int.min))),
            ("0 - 9223372036854775808", .double(Double(Int.min))),
            ("-1 - -9223372036854775808", .int(.max)),
            ("-(9223372036854775808)", .double(Double(Int.min)))
        ]
        for (expression, expected) in cases {
            let doc = try LoomCompiler.compile("state value = \(expression)\nText(\"\")")
            XCTAssertEqual(LoomRuntime(document: doc).value(of: "value"), expected, expression)
        }
        XCTAssertThrowsError(try LoomCompiler.compile(#"Text(str(-9223372036854775808e0))"#))

        var lexer = Lexer("-9223372036854775808.fixed(0)")
        var parser = Parser(try lexer.tokens())
        guard case let .unary(.neg, .call("fixed", args, _)) = try parser.expr(), args.count == 2,
              case .literal(.double) = args[0], case .literal(.int(0)) = args[1] else { return XCTFail() }
        XCTAssertEqual(parser.tok.kind, .eof)
    }

    func testMinByAndMaxByIgnoreItemsWithoutKeys() throws {
        let doc = try LoomCompiler.compile("""
        state empty = [["id": 1], ["id": 2]]
        state mixed = [["id": 1], ["id": 2, "readAt": 5], ["id": 3, "readAt": 2]]
        VStack {
            Text("\\(maxBy(empty, m => m.readAt)?.id ?? "none") \\(minBy(empty, m => m.readAt)?.id ?? "none")")
            Text("\\(maxBy(mixed, m => m.readAt)?.id ?? "none") \\(minBy(mixed, m => m.readAt)?.id ?? "none")")
        }
        """)
        XCTAssertEqual(texts(LoomRuntime(document: try roundTrip(doc)).root), ["none none", "2 3"])
    }

    func testLambdasOverTypedDictionariesReceiveEntries() throws {
        let doc = try LoomCompiler.compile("""
        type Ticket { label: string, votes: int }
        state tickets: [string: Ticket] = ["a": ["label": "Review", "votes": 1], "b": ["label": "Ship", "votes": 4]]
        VStack {
            Text(join(map(tickets, e => "\\(e.key)=\\(e.value.label)"), ","))
            Text(join(map(filter(tickets, e => e.value.votes > 2), e => e.value.label), ","))
            Text(first(tickets, e => e.value.votes == 4).key)
            Text(maxBy(tickets, e => e.value.votes).value.label)
            Text(tickets["a"].label)
        }
        """)
        XCTAssertEqual(texts(LoomRuntime(document: try roundTrip(doc)).root), ["a=Review,b=Ship", "Ship", "b", "Ship", "Review"])
        XCTAssertThrowsError(try LoomCompiler.compile("""
        type Ticket { label: string }
        state tickets: [string: Ticket] = [:]
        Text(tickets["a"].title)
        """))
        XCTAssertThrowsError(try LoomCompiler.compile("""
        type Ticket { label: string }
        state tickets: [Ticket] = []
        Text(join(map(tickets, t => t.title), ","))
        """))
    }

    func testCollectionFunctionsOverTypedRecordsReturnLists() throws {
        let doc = try LoomCompiler.compile("""
        type Votes { yes: int, no: int, blank: int? }
        state votes: Votes = ["yes": 3, "no": 5]
        func ranking(answers: record) -> [record] = sortBy(answers, e => -e.value)
        func chosen(answers: Votes) -> [record] = filter(answers, e => e.value > 3)
        VStack {
            let ranked = sortBy(votes, e => -e.value)
            Text("\\(ranked.count) \\(ranked[0].key) \\(ranked.first.value)")
            Text(join(map(ranking(votes), e => e.key), ","))
            Text(join(map(chosen(votes), e => e.key), ","))
        }
        """)
        XCTAssertEqual(texts(LoomRuntime(document: try roundTrip(doc)).root), ["2 no 5", "no,yes", "no"])
        XCTAssertThrowsError(try LoomCompiler.compile("""
        type Votes { yes: int }
        state polls: [Votes] = [["yes": 1]]
        Text(sortBy(polls, p => p.yes)[0].no)
        """)) { XCTAssertEqual(($0 as? CompileError)?.message, "unknown field no on Votes") }
    }

    func testSpreadsOfTypedRecordsKeepTheFieldsTheyAdd() throws {
        let doc = try LoomCompiler.compile("""
        type Message { id: int, text: string }
        state messages: [Message] = [["id": 1, "text": "Hi"], ["id": 2, "text": "Yo"]]
        state selected = 2
        VStack {
            for message in slice(messages, 0, 2) key message.id {
                let row = [...message, "selected": message.id == selected]
                Text(row.text + (row.selected ? " on" : " off"))
            }
            Text(mergeRecord(messages[0], ["draft": "later"]).draft)
        }
        """)
        XCTAssertEqual(texts(LoomRuntime(document: try roundTrip(doc)).root), ["Hi off", "Yo on", "later"])
        XCTAssertThrowsError(try LoomCompiler.compile("""
        type Message { id: int, text: string }
        state message: Message = ["id": 1, "text": "Hi"]
        VStack {
            let edited = [...message, "text": "Hello"]
            Text(edited.body)
        }
        """)) { error in
            XCTAssertTrue(String(describing: error).contains("unknown field body on Message"), "\(error)")
        }
    }

    func testLambdasCaptureRowLocalsAndReactToThem() throws {
        let doc = try LoomCompiler.compile("""
        state groups = [["id": 1, "min": 2], ["id": 2, "min": 5]]
        state values = [1, 3, 6, 9]
        VStack {
            for g in groups key g.id {
                let over = filter(values, v => v >= g.min)
                Text("\\(g.id): \\(join(over, ","))")
            }
        }
        """)
        let rt = LoomRuntime(document: doc)
        XCTAssertEqual(texts(rt.root), ["1: 3,6,9", "2: 6,9"])
        rt.set("groups", .list([.record(["id": 1, "min": 7]), .record(["id": 2, "min": 5])]))
        _ = rt.flush()
        XCTAssertEqual(texts(rt.root), ["1: 9", "2: 6,9"])
        rt.set("values", .list([5, 8]))
        _ = rt.flush()
        XCTAssertEqual(texts(rt.root), ["1: 8", "2: 5,8"])
    }

    func testConstantLambdasFold() throws {
        let doc = try LoomCompiler.compile("""
        state squares = map(range(5), x => x * x)
        Text(str(sum(range(4), x => x * 2)))
        """)
        XCTAssertEqual(doc.state.first?.initial, .list([0, 1, 4, 9, 16]))
        XCTAssertEqual(doc.nodes.first?.prop(.text), .constant("12"))
    }

    func testIndexAssignment() throws {
        let doc = try LoomCompiler.compile("""
        state cells = ["", "", ""]
        state counts = ["a": 1]
        Text("go").id("go").onTap { cells[1] = "X"; cells[9] = "Y"; counts["b"] = 2; counts["a"] = counts["a"] + 1 }
        """)
        let rt = LoomRuntime(document: try roundTrip(doc))
        try tap(rt, "go")
        XCTAssertEqual(rt.value(of: "cells"), .list(["", "X", ""]))
        XCTAssertEqual(rt.value(of: "counts"), .record(["a": 2, "b": 2]))
    }

    func testLambdaErrors() {
        XCTAssertThrowsError(try LoomCompiler.compile("Text(str(x => x))"))
        XCTAssertThrowsError(try LoomCompiler.compile("Text(str(map([1], (a, b, c) => a)))"))
        XCTAssertThrowsError(try LoomCompiler.compile("Text(str(map([1])))"))
        XCTAssertThrowsError(try LoomCompiler.compile("func map(x) = x\nText(\"\")"))
    }

    func testRunawayLambdasStopAtTheLimits() throws {
        let doc = try LoomCompiler.compile("""
        state n = 100000
        VStack {
            Text("[\\(count(map(range(n), x => range(n))))]")
            Text("[\\(reduce(range(64), "ab", (acc, x) => acc + acc))]")
            Text("[\\(sum(range(n), x => sum(range(n), y => 1)))]")
            Text("[\\(sum(range(100), x => x))]")
        }
        """)
        let start = Date()
        let rt = LoomRuntime(document: doc)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertEqual(texts(rt.root), ["", "[]", "", "[4950]"])
    }

    func testStringAndMathBuiltins() throws {
        let doc = try LoomCompiler.compile("""
        state s = "héllo world"
        state seed = 7
        VStack {
            Text(substring(s, 1, 5) + "|" + substring(s, 6) + "|" + s.substring(20))
            Text(padStart(str(7), 3, "0") + " " + padEnd("ab", 5, "-.") + "|" + padStart("long", 2))
            Text("\\(fixed(sin(0), 1)) \\(fixed(cos(0), 1)) \\(pow(2, 10)) \\(pow(2, 0.5) > 1.41) \\(sqrt(16)) \\(sqrt(-1) == nil) \\(fixed(atan2(1, 1) * 4, 4))")
            Text("\\(random(seed) == random(seed)) \\(random(seed) != random(seed + 1)) \\(random(seed) >= 0 && random(seed) < 1) \\(all(range(200), i => random(i, 6) >= 0 && random(i, 6) < 6))")
        }
        """)
        let rt = LoomRuntime(document: doc)
        XCTAssertEqual(texts(rt.root), ["éllo|world|", "007 ab-.-|long", "0.0 1.0 1024 true 4 true 3.1416", "true true true true"])
        XCTAssertEqual(VM.eval(Expr(code: [.push("x"), .push(.int(VM.stringLimit * 4)), .call(.padStart, 2)]), slots: [], locals: [], env: nil).text.utf8.count, VM.stringLimit)
    }

    func testOldBinariesStillDecode() throws {
        let doc = try LoomCompiler.compile("""
        state x = 1
        VStack { Text("\\(x)").onTap { x += 1 } }
        """)
        XCTAssertFalse(doc.nodes.contains { $0.kind == .bind })
        XCTAssertEqual(try Document(data: doc.encoded()), doc)
        XCTAssertEqual(doc.encoded()[4], 4)
    }
}
