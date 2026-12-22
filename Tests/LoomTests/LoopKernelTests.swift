import XCTest
@testable import LoomCompiler
@testable import LoomCore

final class LoopKernelTests: XCTestCase {
    static let source = """
    state ents = map(range(30), i => ["x": i * 1.5, "y": i, "vx": i % 3 - 1, "vy": 0.5, "tag": "e" + str(i)])
    state grid = map(range(12), i => i)
    state mixed = [1, 2.5, "s", nil, true, [1, 2], ["k": 1], -0.0, ["x": 1, "y": 2]]
    state recs = map(range(8), i => ["x": i])
    state out = 0
    state total = 0
    state tags = [1, 2.5, "s", nil, true, [1, 2], 3, "t", 4.5, -1, 7, 8]
    on w1(dt) { for i in range(count(ents)) { let e = ents[i]; ents[i] = ["x": e.x + e.vx * dt, "y": e.y + e.vy, "vx": e.vx, "vy": e.vy, "tag": e.tag] } }
    on w2(dt) { for i in range(count(ents)) { ents[i].x = ents[i].x + ents[i].vx * dt; if ents[i].x > 20 { ents[i].vx = -1 } else { if ents[i].x < 0 { ents[i].vx = 1 } } } }
    on w3(dt) { var s = 0; for e, i in ents { s += e.x * i; grid[i % 12] = grid[i % 12] + 1 }; total = s }
    on w4(dt) { for i in range(12) { grid[i] = grid[i] * 2 % 1000 + dt } }
    on w5(dt) { for i in range(-2, 15) { recs[i] = ["x": i, "n": [i, i + 1]] } }
    on w6(dt) { for i in range(count(mixed)) { mixed[i] = mixed[i] + 1 } }
    on w7(dt) { for i in range(10) { recs[i % 8].y = i * dt; recs[i % 8].x = recs[i % 8].x + 1 } }
    on w8(dt) { for i in range(5) { recs[i * 0.5] = ["x": i]; recs["a"] = 1 } }
    on w9(n) { var k = 0; for i in range(n) { k += 1; grid[i % 12] = k }; out = k }
    on w10(dt) { for e in ents { for j in range(3) { grid[j] = grid[j] + e.vx } } }
    on w11(dt) { for i in range(count(ents)) { if i % 2 == 0 { let t = ents[i].tag; ents[i].tag = t + "!" } else { ents[i] = ents[(i + 1) % count(ents)] } } }
    on w12(dt) { for i in range(8) { recs[i] = recs[i].x > 3 ? nil : ["x": recs[i].x * 2] } }
    on w13(dt) { for i in range(count(tags)) { grid[i % 12] = grid[i % 12] + 1; recs[i % 8] = ["x": tags[i] * 2 + 1] } }
    on w14(dt) { var best = -1; var at = 0; for e, i in ents { if e.y > best { best = e.y; at = i } }; out = [best, at] }
    on w16(dt) { var k = 0; for i in range(count(ents)) { let e = ents[i]; ents[i] = ["x": e.x + dt, "y": e.y, "vx": e.vx, "vy": e.vy, "tag": e.tag]; k = k + tags[i % 12] }; total = k }
    on w17(dt) { var s = 0; for i in range(count(ents)) { let e = ents[i]; ents[i] = ["x": e.x + dt, "y": e.y, "vx": e.vx, "vy": e.vy, "tag": e.tag]; if i % 2 == 0 { s = s + e.x } else { recs[i % 8] = ["x": e.y, "e": e.tag] } }; total = s }
    on w15(dt) { for i in range(count(recs)) { recs[i].x = recs[i].x ?? 0; recs[i].n = [recs[i].x, dt] } }
    state items = [["k": 1, "s": "a"], ["k": 2.5, "s": "b"], ["k": "z", "s": "c"], ["k": 4, "s": "d"]]
    state nums = map(range(20), i => i * 0.5)
    on m1(dt) { ents = map(ents, e => ["x": e.x + e.vx * dt, "y": e.y, "vx": e.vx, "vy": e.vy, "tag": e.tag]) }
    on m2(dt) { nums = map(nums, g => g * 2 % 7 + dt) }
    on m3(dt) { recs = map(recs, r => (r.x ?? 0) > 3 ? ["x": (r.x ?? 0) - 1] : ["x": (r.x ?? 0) + 1, "z": 1]) }
    on m4(dt) { items = map(items, it => ["k": it.k + 1, "s": it.s]) }
    on m5(dt) { nums = map(nums, g => g + count(nums) * 0) }
    on m6(dt) { ents = map(ents, e => ["x": e.x, "y": e.y, "vx": e.vx, "vy": e.vy, "tag": e.tag]) }
    VStack { Text("loops") }
    """

    func same(_ a: Value, _ b: Value) -> Bool {
        switch (a, b) {
        case let (.double(x), .double(y)): return x == y || (x.isNaN && y.isNaN)
        case let (.list(x), .list(y)): return x.count == y.count && zip(x, y).allSatisfy { same($0, $1) }
        case let (.record(x), .record(y)): return x.keys == y.keys && zip(x.values, y.values).allSatisfy { same($0, $1) }
        default: return a == b
        }
    }

    func runtimes(_ source: String) throws -> (LoomRuntime, LoomRuntime) {
        let doc = try LoomCompiler.compile(source)
        let fast = LoomRuntime(document: doc, trust: .app)
        let slow = LoomRuntime(document: doc, trust: .app)
        slow.compiledTiers = false
        _ = fast.flush()
        _ = slow.flush()
        return (fast, slow)
    }

    func assertSame(_ fast: LoomRuntime, _ slow: LoomRuntime, _ label: String) {
        XCTAssertEqual(fast.slots.count, slow.slots.count)
        for (n, (x, y)) in zip(fast.slots, slow.slots).enumerated() {
            XCTAssertTrue(same(x, y), "\(label) slot \(n): kernel \(x.text) interpreter \(y.text)")
        }
    }

    func testLoopKernelsMatchInterpreter() throws {
        let (fast, slow) = try runtimes(LoopKernelTests.source)
        let handlers: [(String, [Value])] = [
            ("w1", [.double(0.25)]), ("w2", [.double(0.5)]), ("w3", [.int(1)]), ("w4", [.double(0.5)]), ("w5", [.int(0)]),
            ("w6", [.int(0)]), ("w7", [.double(0.5)]), ("w8", [.int(0)]), ("w9", [.int(50)]), ("w10", [.int(0)]),
            ("w11", [.int(0)]), ("w12", [.int(0)]), ("w13", [.int(0)]), ("w14", [.int(0)]), ("w15", [.double(1.5)]), ("w16", [.double(0.75)]), ("w17", [.double(0.5)]),
            ("m1", [.double(0.5)]), ("m2", [.double(0.25)]), ("m3", [.int(0)]), ("m4", [.int(0)]), ("m5", [.int(0)]), ("m6", [.int(0)]),
        ]
        for round in 0..<30 {
            for (name, args) in handlers {
                fast.handle(name, args)
                slow.handle(name, args)
                assertSame(fast, slow, "\(name) round \(round)")
                _ = fast.flush()
                _ = slow.flush()
            }
        }
        XCTAssertGreaterThanOrEqual(fast.loopKernels.count, 8)
        XCTAssertGreaterThanOrEqual(fast.inPlaceKernels.count, 3)
        XCTAssertTrue(slow.loopKernels.isEmpty)
    }

    func testLoopKernelKeepsOuterLocalsReadAfterTheLoop() throws {
        let (fast, slow) = try runtimes("""
        state ents = map(range(4), i => ["x": i])
        state last = ["x": 0]
        on step() {
            var seen = ["x": 0]
            for i in range(count(ents)) {
                seen = ents[i]
                ents[i] = ["x": ents[i].x + 1]
            }
            last = seen
        }
        Text("\\(last.x)")
        """)
        for round in 0..<8 {
            fast.handle("step", [])
            slow.handle("step", [])
            assertSame(fast, slow, "round \(round)")
        }
        XCTAssertFalse(fast.loopKernels.isEmpty)
    }

    func testLoopKernelStopsAtTheActionStepLimit() throws {
        let (fast, slow) = try runtimes(LoopKernelTests.source)
        for n in [20, 20, 20, 20, 20, 30_000, 12_000, 13_000, 30_000] {
            fast.handle("w9", [.int(n)])
            slow.handle("w9", [.int(n)])
            assertSame(fast, slow, "w9 \(n)")
            _ = fast.flush()
            _ = slow.flush()
        }
        XCTAssertFalse(fast.loopKernels.isEmpty)
    }

    final class Flushes: LoomRuntimeDelegate {
        var count = 0
        func loomRuntime(_ runtime: LoomRuntime, emitted name: String, args: [Value]) {}
        func loomRuntimeNeedsFlush(_ runtime: LoomRuntime) { count += 1 }
        func loomRuntimeWillScheduleActions(_ runtime: LoomRuntime) {}
    }

    func testLoopKernelEditsAreFlushed() throws {
        let doc = try LoomCompiler.compile("""
        state ents = map(range(40), i => ["x": i, "v": 1])
        on step(dt) { for i in range(count(ents)) { ents[i].x = ents[i].x + ents[i].v * dt } }
        on same(dt) { for i in range(count(ents)) { ents[i].v = 1 } }
        VStack { Text("\\(ents[3].x)") }
        """)
        let rt = LoomRuntime(document: doc, trust: .app)
        let flushes = Flushes()
        rt.delegate = flushes
        _ = rt.flush()
        for n in 1...5 {
            rt.handle("step", [.int(1)])
            XCTAssertEqual(flushes.count, n)
            _ = rt.flush()
        }
        XCTAssertFalse(rt.loopKernels.isEmpty)
        rt.handle("same", [.int(0)])
        rt.handle("same", [.int(0)])
        XCTAssertEqual(flushes.count, 5)
        XCTAssertEqual(rt.loopKernels.count, 2)
        XCTAssertEqual(rt.value(of: "ents")?.asList?[3], .record(["x": .int(8), "v": .int(1)]))
    }

    func testLoopKernelFallbackKeepsConditionallyAssignedLocals() throws {
        let (fast, slow) = try runtimes("""
        state items = map(range(40), i => ["id": i, "pinned": i == 30, "title": "t"])
        state out = []
        on run(target) { var hit = -1; var name = nil; for m, i in items { if m.id == target { hit = i }; if m.pinned { name = m.title } }; out = [hit, name] }
        VStack { Text("loops") }
        """)
        fast.handle("run", [.int(20)])
        slow.handle("run", [.int(20)])
        assertSame(fast, slow, "run")
        XCTAssertFalse(fast.loopKernels.isEmpty)
        XCTAssertEqual(fast.value(of: "out")?.asList?.first, .int(20))
    }
}
