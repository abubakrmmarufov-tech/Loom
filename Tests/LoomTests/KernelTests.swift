import XCTest
@testable import LoomCompiler
@testable import LoomCore

final class KernelTests: XCTestCase {
    static let source = """
    import v from "loom:vec3"
    state ents = map(range(20), i => ["x": i % 4 * 2.5, "y": i, "vx": i % 3 - 1, "name": "e" + str(i), "p": [i, i * 0.5, 1]])
    state rocks = map(range(5), i => ["x": i * 3, "y": i % 2])
    state mixed = [1, 2.5, "s", nil, true, [1, 2], ["k": 1], -0.0]
    state tags = ["a": 1, "b": 2]
    state out = 0
    func sq(x) = x * x
    func hyp(a, b) {
        let s = sq(a) + sq(b)
        return sqrt(s)
    }
    func fact(n) = n <= 1 ? 1 : n * fact(n - 1)
    func pick(e) = e.x > 3 ? [e.x, e.y] : [0, e.y]
    func rec(e) = ["a": e.x + 1, "b": e.y, "a": 7]
    func shaped(e, k) {
        let q = k > 1 ? ["u": e.x, "w": k] : ["u": 0, "w": e.y]
        return q.u * 2 + q.w
    }
    on t1(a, b) { out = map(range(10), i => v.dot(v.norm(v.cross([i, a, 2], [b, i, 1])), v.add(v.scale([1, 2, 3], a), [i, 0, 1]))) }
    on t2(a, b) { out = map(ents, e => ["x": e.x + e.vx * a * 60, "y": e.y + b, "vx": e.vx]) }
    on t3(a, b) { out = map(ents, e => any(rocks, r => (e.x - r.x) * (e.x - r.x) + (e.y - r.y) * (e.y - r.y) < b)) }
    on t4(a, b) { out = [filter(ents, e => e.x > a), count(ents, e => e.vx == 0), first(ents, e => e.y == b), findIndex(ents, e => e.y > a)] }
    on t5(a, b) { out = [sum(ents, e => e.x), reduce(ents, 0, (s, e) => s + e.y * a), minBy(ents, e => e.x - a), maxBy(rocks, r => r.y), all(ents, e => e.y >= b)] }
    on t6(a, b) { out = [map(ents, e => e.name + str(a)), map(ents, e => e.p[0] + e.p[2] * a), map(ents, e => pick(e)), map(ents, e => rec(e).a + rec(e).b)] }
    on t7(a, b) { out = [map(range(a, b), i => fact(i)), map(range(b), i => hyp(i, a)), map(range(4), i => shaped(ents[i], a))] }
    on t8(a, b) { out = [map(mixed, m => m + a), map(mixed, m => m == a || m == "s"), map(mixed, m => m * b), map(mixed, m => -m), map(mixed, m => !m)] }
    on t9(a, b) { out = [map(ents, e => e.missing ?? a), sum(map(range(6), i => i / 2)), map(range(5), i => i % b), map(range(5), i => -i * a / (i - 2))] }
    on t10(a, b) { out = [map(range(4), i => [i, -i][i % 2]), map(ents, e => e.x > 2 && e.y < 10 ? "big" : "small"), map(range(3), i => map(range(3), j => i * j + a))] }
    on t11(a, b) { out = [count(ents, e => any(rocks, r => r.x == e.y)), map(range(3), i => min(i, a) + max(i, b) + abs(i - a) + floor(a / 3) + round(b * 1.5) + pow(i, 2) + atan2(i, b) + ceil(a))] }
    on t12(a, b) { out = [map(range(3), i => ["k": i, "a": a]).count, ents[0].x + ents[1].p[1], map(range(a), i => i < b ? i : b), map(ents, e => e.x >= a ? e.x <= b : e.x != b)] }
    on t13(a, b) { out = [map(range(3), i => sqrt(i - 1) ?? -1), map(range(3), i => sin(i * a) + cos(b) + tan(i)), map(tags, t => t.key + str(t.value)), map(range(3), i => i == 1 ? a : nil)] }
    on t14(a, b) { out = [reduce(range(5), [0, 0], (s, i) => [s[0] + i, s[1] + a]), reduce(range(5), a, (s, i) => s * 2 + i), map(range(a), i => [i, i * 2]).count] }
    on t15(a, b) { out = [map(ents, e => e.p), map(ents, e => [e.x, e.y]), map(range(3), i => ["v": [i, a], "w": b]), map(range(2), i => "\\(i):\\(a)")] }
    on t16(a, b) { out = [sum(range(a)), count(range(b)), map(range(3), i => i + 9223372036854775806), map(range(3), i => (i - 1) * -9223372036854775807)] }
    VStack { Text("kernel") }
    """

    static let arguments: [[Value]] = [
        [.int(2), .int(3)],
        [.double(0.5), .double(-1.25)],
        [.int(Int.max), .int(2)],
        [.null, .bool(true)],
        [.string("4"), .int(0)],
        [.double(.nan), .int(1)],
        [.list([.int(1)]), .record(["k": .int(1)])],
        [.int(-3), .double(7.5)],
        [.double(1.0 / 60), .int(400)],
    ]

    func same(_ a: Value, _ b: Value) -> Bool {
        switch (a, b) {
        case let (.double(x), .double(y)): return x == y || (x.isNaN && y.isNaN)
        case let (.list(x), .list(y)): return x.count == y.count && zip(x, y).allSatisfy { same($0, $1) }
        case let (.record(x), .record(y)): return x.keys == y.keys && zip(x.values, y.values).allSatisfy { same($0, $1) }
        default: return a == b
        }
    }

    func testMinAndMaxSkipNilInEitherPosition() throws {
        let doc = try LoomCompiler.compile("""
        state out = [min(nil, 2), min(2, nil), max(nil, 2), min([nil, 3, 2]), max([nil, 2, 3])]
        VStack { Text("x") }
        """)
        let rt = LoomRuntime(document: doc, trust: .app)
        _ = rt.flush()
        XCTAssertEqual(rt.value(of: "out"), .list([.int(2), .int(2), .int(2), .int(2), .int(3)]))
    }

    func compare(speculate: Bool) throws {
        let doc = try LoomCompiler.compile(KernelTests.source)
        let rt = LoomRuntime(document: doc, trust: .app)
        _ = rt.flush()
        var built = 0
        var ran = 0
        for i in doc.exprs.indices where doc.exprs[i].compiles {
            guard let k = Kernel.build(i, doc.exprs, speculate: speculate) else { continue }
            built += 1
            for args in KernelTests.arguments {
                let expected = VM.eval(doc.exprs[i], slots: rt.slots, locals: args, env: nil, program: doc.exprs)
                var steps = 0
                let got = k.run(rt.slots, ValueBuffer(args), nil, doc.exprs, &steps)
                guard let got else { continue }
                ran += 1
                XCTAssertTrue(same(got, expected), "expr \(i) args \(args): kernel \(got.text) vm \(expected.text)")
            }
        }
        XCTAssertGreaterThan(built, 16)
        XCTAssertGreaterThan(ran, built * 4)
    }

    func testKernelMatchesVM() throws {
        try compare(speculate: true)
    }

    func testPlainKernelMatchesVM() throws {
        try compare(speculate: false)
    }

    func testIntegerMembershipMatchesEqualityInShortLists() {
        let large = 9_007_199_254_740_993
        let lists: [[Value]] = [
            [], [.int(3), .int(Int.max)], [.string("3"), .bool(true), .null, .list([.int(3)])],
            [.double(-0.0), .double(3), .double(3.5), .double(Double(large)), .double(.nan), .double(.infinity)]
        ]
        for items in lists {
            for target in [0, 1, 3, large - 1, large, Int.max] {
                let expected = items.contains { VM.equal($0, .int(target)) }
                XCTAssertEqual(VM.contains(.list(items), .int(target)), .bool(expected))
            }
        }
    }

    func testRepeatedContainsPreservesEqualityAndWorkLimit() throws {
        let predicate = Expr(code: [.slot(1), .local(0), .call(.contains, 2)])
        let filter = Expr(code: [.slot(0), .each(.filter, 0, 0)])
        let program = [predicate, filter]
        let kernel = try XCTUnwrap(Kernel.build(1, program, speculate: false))
        let samples: [Value] = [.int(3), .double(3), .double(-0.0), .string("3"), .bool(true), .string("e\u{301}"),
                                .double(0.5), .double(Double(Int.max)), .int(Int.max), .list([.int(3)])]
        let rows = Array(repeating: samples, count: 5).flatMap { $0 }
        let padding = [Value](repeating: .int(42), count: 32)
        for keys in [[], samples, Array(padding.prefix(31)), padding,
                     padding + [.double(3), .int(0), .string("é"), .int(Int.max)],
                     padding + [.int(3), .double(0.5), .string("3")],
                     padding + [.list([.int(3)]), .bool(true)]] {
            let slots: [Value] = [.list(rows), .list(keys)]
            let expected = Value.list(rows.filter { row in keys.contains { VM.equal($0, row) } })
            var work = 0
            XCTAssertEqual(VM.eval(filter, slots: slots, locals: [], env: nil, program: program, work: &work), expected)
            var steps = 0
            XCTAssertEqual(kernel.run(slots, .empty, nil, program, &steps), expected)
        }

        let large: [Value] = [.list([Value](repeating: .int(42), count: 4_000)),
                              .list([Value](repeating: .int(42), count: 512))]
        var work = 0
        XCTAssertEqual(VM.eval(filter, slots: large, locals: [], env: nil, program: program, work: &work), .null)
        XCTAssertGreaterThan(work, VM.stepLimit)
        var steps = 0
        XCTAssertNil(kernel.run(large, .empty, nil, program, &steps))
        XCTAssertEqual(steps, 0)
    }

    func testKernelKeepsConstantsThatAreEqualButNotIdentical() throws {
        func exact(_ value: Value) -> [String] {
            switch value {
            case let .double(number): return [String(number.bitPattern, radix: 16)]
            case let .string(text): return [text.utf8.map { String($0, radix: 16) }.joined(separator: " ")]
            case let .list(items): return items.flatMap { exact($0) }
            default: return []
            }
        }
        let pairs: [(Value, Value)] = [(.string("\u{E9}"), .string("e\u{301}")), (.double(0), .double(-0.0))]
        for (first, second) in pairs {
            let choice = Expr(code: [.local(0), .jumpIfFalse(4), .push(first), .jump(5), .push(second)])
            let list = Expr(code: [.push(first), .push(second), .local(0), .makeList(3)])
            let program = [choice, list]
            for index in program.indices {
                for speculate in [true, false] {
                    let kernel = try XCTUnwrap(Kernel.build(index, program, speculate: speculate))
                    for flag in [true, false] {
                        let expected = index == 0 ? exact(flag ? first : second) : exact(first) + exact(second)
                        let interpreted = VM.eval(program[index], slots: [], locals: [.bool(flag)], env: nil, program: program)
                        XCTAssertEqual(exact(interpreted), expected)
                        var steps = 0
                        let result = try XCTUnwrap(kernel.run([], ValueBuffer([.bool(flag)]), nil, program, &steps))
                        XCTAssertEqual(exact(result), expected, "expr \(index) flag \(flag)")
                    }
                }
            }
        }
    }

    func testContainsHandlesChangingKeysWithinFilter() throws {
        let predicate = Expr(code: [.local(0), .push(.int(7)), .call(.contains, 2)])
        let filter = Expr(code: [.slot(0), .each(.filter, 0, 0)])
        let program = [predicate, filter]
        let kernel = try XCTUnwrap(Kernel.build(1, program, speculate: false))
        let keys = [Value](repeating: .int(4), count: 31)
        let hit = Value.list(keys + [.double(7)])
        let miss = Value.list(keys + [.int(8)])
        let rows = [Value](repeating: hit, count: 32) + [miss, hit, miss]
        let slots: [Value] = [.list(rows)]
        let expected = Value.list([Value](repeating: hit, count: 33))
        var work = 0
        XCTAssertEqual(VM.eval(filter, slots: slots, locals: [], env: nil, program: program, work: &work), expected)
        var steps = 0
        XCTAssertEqual(kernel.run(slots, .empty, nil, program, &steps), expected)
    }

    func testScalarMathLocalsAndBoxingStayInTheFastLoop() throws {
        let doc = try LoomCompiler.compile("""
        state out = 0
        on t(a, b) { out = sin(a) * cos(b) + tan(a / 4) + pow(a, 2) + floor(b) + ceil(a) + round(a * b) + atan2(a, b) + (a > b ? a : -b) }
        VStack { Text("math") }
        """)
        let i = try XCTUnwrap(doc.exprs.indices.max { doc.exprs[$0].code.count < doc.exprs[$1].code.count })
        let k = try XCTUnwrap(Kernel.build(i, doc.exprs))
        for args in [[Value.double(1.25), .double(-0.5)], [.int(3), .int(2)], [.double(0.1), .int(7)]] {
            let before = k.slowSteps
            var steps = 0
            let got = try XCTUnwrap(k.run([], ValueBuffer(args), nil, doc.exprs, &steps))
            XCTAssertTrue(same(got, VM.eval(doc.exprs[i], slots: [], locals: args, env: nil, program: doc.exprs)))
            XCTAssertEqual(k.slowSteps, before, "args \(args)")
        }
    }

    func testKernelStepLimitFallsBack() throws {
        let doc = try LoomCompiler.compile("""
        state out = 0
        on t(n) { out = sum(map(range(n), i => i * 2)) }
        VStack { Text("limit") }
        """)
        let i = try XCTUnwrap(doc.exprs.indices.first { doc.exprs[$0].calls })
        let k = try XCTUnwrap(Kernel.build(i, doc.exprs))
        var steps = 0
        XCTAssertEqual(k.run([], ValueBuffer([Value.int(10)]), nil, doc.exprs, &steps), .int(90))
        steps = 0
        XCTAssertNil(k.run([], ValueBuffer([Value.int(90_000)]), nil, doc.exprs, &steps))
        XCTAssertEqual(VM.eval(doc.exprs[i], slots: [], locals: [.int(90_000)], env: nil, program: doc.exprs), .null)
    }

    func testRuntimeUsesKernelForHotHandlers() throws {
        let doc = try LoomCompiler.compile("""
        state ents = map(range(50), i => ["x": i, "v": i % 3])
        state total = 0
        on frame(dt) {
            ents = map(ents, e => ["x": e.x + e.v * dt, "v": e.v])
            total = sum(ents, e => e.x)
        }
        VStack { Text("\\(total)") }
        """)
        let rt = LoomRuntime(document: doc, trust: .app)
        _ = rt.flush()
        for _ in 0..<40 { rt.handle("frame", [.double(0.5)]) }
        let ents = try XCTUnwrap(rt.value(of: "ents")?.asList)
        XCTAssertEqual(ents[4], .record(["x": .double(4 + 40 * 0.5), "v": .int(1)]))
        XCTAssertEqual(ents[3], .record(["x": .double(3), "v": .int(0)]))
        let expected = (0..<50).reduce(0.0) { (total: Double, index: Int) -> Double in
            total + Double(index) + Double(index % 3) * 20
        }
        XCTAssertEqual(rt.value(of: "total")?.asDouble, expected)
    }
}
