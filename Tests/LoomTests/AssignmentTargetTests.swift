import XCTest
@testable import LoomCompiler
@testable import LoomCore

final class AssignmentTargetTests: XCTestCase {
    private func compileError(_ source: String) -> CompileError? {
        do {
            _ = try LoomCompiler.compile(source)
            return nil
        } catch {
            return error as? CompileError
        }
    }

    private func run(_ source: String, trust: LoomTrust = .app, handler: String = "go") throws -> LoomRuntime {
        let document = try LoomCompiler.compile(source, trust: trust)
        let bytes = document.encoded()
        XCTAssertEqual(try Document(data: bytes).encoded(), bytes)
        let runtime = LoomRuntime(document: try Document(data: bytes), trust: trust)
        XCTAssertTrue(runtime.handle(handler))
        return runtime
    }

    func testSyntaxErrorInActionFuncBodyNamesTheTargetGrammar() {
        let error = compileError("""
        state n = 0
        state items = [["id": 1, "n": 1]]
        func bump() {
            n += 1
            items[0].n == 1
        }
        Button("x") { bump() }
        """)
        XCTAssertEqual(error?.line, 5)
        XCTAssertEqual(error?.message, "expected =, +=, -=, *=, .toggle(), .append(value) or .remove(at: index) after items[…].n")
    }

    func testCompoundAndMutationCallsOnIndexedAndFieldTargets() throws {
        let runtime = try run("""
        state items = [["id": 1, "n": 1, "on": false, "tags": ["a"]], ["id": 2, "n": 5, "on": true, "tags": []]]
        state rec = ["on": false, "list": [1, 2], "total": 10]
        state grid = [[1, 2], [3]]
        on go() {
            items[0].n += 2
            items[0].n -= 1
            items[0].n *= 3
            items[1].on.toggle()
            items[0].on.toggle()
            items[0].tags.append("b")
            items[1].tags.append("x")
            items[0].tags.remove(at: 0)
            items[1].missing.append(7)
            rec.on.toggle()
            rec.total += 5
            rec.list.append(3)
            rec.list.remove(at: 0)
            grid[0].append(9)
            grid[1].remove(at: 0)
            items[0].tags.remove(at: 9)
        }
        Text("x")
        """)
        let items = runtime.value(of: "items")?.asList ?? []
        XCTAssertEqual(items[0].fields?["n"], .int(6))
        XCTAssertEqual(items[0].fields?["on"], .bool(true))
        XCTAssertEqual(items[0].fields?["tags"], .list([.string("b")]))
        XCTAssertEqual(items[1].fields?["on"], .bool(false))
        XCTAssertEqual(items[1].fields?["tags"], .list([.string("x")]))
        XCTAssertEqual(items[1].fields?["missing"], .list([.int(7)]))
        let rec = runtime.value(of: "rec")?.fields
        XCTAssertEqual(rec?["on"], .bool(true))
        XCTAssertEqual(rec?["total"], .int(15))
        XCTAssertEqual(rec?["list"], .list([.int(2), .int(3)]))
        XCTAssertEqual(runtime.value(of: "grid"), .list([.list([.int(1), .int(2), .int(9)]), .list([])]))
    }

    func testIndexedTargetsWorkInsideActionFuncsAtEveryTrust() throws {
        for trust in [LoomTrust.app, .user, .untrusted] {
            let runtime = try run("""
            state sections = [["id": "a", "on": true, "exceptions": [["id": 1]]]]
            func at(id) = findIndex(sections, s => s.id == id)
            func add(id, rec) {
                let i = at(id)
                sections[i].exceptions.append(rec)
                sections[i].on.toggle()
            }
            on go() { add("a", ["id": 2]) }
            Text("x")
            """, trust: trust)
            let section = runtime.value(of: "sections")?.asList?.first?.fields
            XCTAssertEqual(section?["on"], .bool(false), "\(trust)")
            XCTAssertEqual(section?["exceptions"]?.asList?.count, 2, "\(trust)")
        }
    }

    func testFieldOfARecordKeyChangesThatEntry() throws {
        let runtime = try run("""
        state rows = ["a": ["on": false, "n": 1], "b": ["on": false, "n": 5]]
        on go() {
            rows["a"].on.toggle()
            rows["b"].n += 2
        }
        Text("x")
        """)
        let rows = runtime.value(of: "rows")?.fields
        XCTAssertEqual(rows?.keys.sorted(), ["a", "b"])
        XCTAssertEqual(rows?["a"]?.fields?["on"], .bool(true))
        XCTAssertEqual(rows?["a"]?.fields?["n"], .int(1))
        XCTAssertEqual(rows?["b"]?.fields?["on"], .bool(false))
        XCTAssertEqual(rows?["b"]?.fields?["n"], .int(7))
    }

    func testExistingTargetsKeepTheirOperations() throws {
        let document = try LoomCompiler.compile("""
        state n = 0
        state flag = false
        state list = [1]
        state items = [["n": 1]]
        state rec = ["a": 1]
        Button("x") {
            n = 1
            n += 1
            flag.toggle()
            list.append(2)
            list.remove(at: 0)
            list[0] = 5
            items[0].n = 2
            rec.a = 3
        }
        """)
        let ops = document.actions.flatMap(\.ops)
        XCTAssertTrue(ops.contains { if case .toggle = $0 { return true }; return false })
        XCTAssertTrue(ops.contains { if case .append = $0 { return true }; return false })
        XCTAssertTrue(ops.contains { if case .remove = $0 { return true }; return false })
        XCTAssertTrue(ops.contains { if case .setIndex = $0 { return true }; return false })
        XCTAssertEqual(ops.filter { if case .setField = $0 { return true }; return false }.count, 2)
    }

    func testTargetsDeeperThanOneIndexAndOneFieldNameTheGrammar() {
        let deep = compileError("state items = [[\"f\": [[\"g\": 1]]]]\nButton(\"x\") { items[0].f[0].g = 2 }")
        XCTAssertEqual(deep?.message.contains("an assignment target is name, name.field, name[i] or name[i].field"), true, deep?.message ?? "")
        let chain = compileError("state rec = [\"a\": [\"b\": 1]]\nButton(\"x\") { rec.a.b = 2 }")
        XCTAssertEqual(chain?.message.contains("assign the whole item"), true, chain?.message ?? "")
        let unknown = compileError("state items = [[\"tags\": []]]\nButton(\"x\") { items[0].tags.push(1) }")
        XCTAssertEqual(unknown?.message.hasPrefix("unknown mutation .push(): items[…].tags takes"), true, unknown?.message ?? "")
    }

    func testRemoveAt() throws {
        let runtime = try run("""
        state out = []
        on go() { out = [removeAt([1, 2, 3], 1), removeAt([1, 2], 5), removeAt([1, 2], -1), removeAt("ab", 0), [4, 5].removeAt(0)] }
        Text("x")
        """)
        XCTAssertEqual(runtime.value(of: "out"), .list([
            .list([.int(1), .int(3)]), .list([.int(1), .int(2)]), .list([.int(1), .int(2)]), .string("ab"), .list([.int(5)]),
        ]))
    }

    func testRemoveAcceptsVariableNamedAt() throws {
        let runtime = try run("""
        state items = ["a", "b", "c"]
        on go() {
            let at = 1
            items.remove(at)
        }
        Text("x")
        """)
        XCTAssertEqual(runtime.value(of: "items"), .list([.string("a"), .string("c")]))
    }

    func testCompoundAssignmentToLetReportsLetError() {
        XCTAssertThrowsError(try LoomCompiler.compile("""
        Button("Go") {
            let x = 1
            x += 2
        }
        """)) { error in
            XCTAssertTrue("\(error)".contains("x is a let; declare it with var to change it"), "\(error)")
        }
    }

    func testStateOperationsOnAVarShadowingStateAreRejected() {
        let changes = ["flag.toggle()", "items.append(1)", "items.remove(0)", "items[0] = 1", "rows[0].on = true"]
        for change in changes {
            for suspension in ["", "await time.sleep(1)\n"] {
                XCTAssertThrowsError(try LoomCompiler.compile("""
                import time
                state flag = false
                state items = [0]
                state rows = [["on": false]]
                Button("Go") {
                    var flag = false
                    var items = [2]
                    var rows = [["on": false]]
                    \(suspension)\(change)
                }
                """), change) { error in
                    XCTAssertTrue("\(error)".contains("is a local var here"), "\(error)")
                }
            }
        }
    }

    func testVariablesNamedLikeActionWordsCanBeChanged() throws {
        let runtime = try run("""
        state animate = false
        state emit = 1
        state send = [1, 2]
        state withAnimation = ["on": false]
        state try = 2
        on go() {
            animate.toggle()
            emit = 5
            send[0] += 3
            withAnimation.on = true
            try *= 4
        }
        Text("x")
        """)
        XCTAssertEqual(runtime.value(of: "animate"), .bool(true))
        XCTAssertEqual(runtime.value(of: "emit"), .int(5))
        XCTAssertEqual(runtime.value(of: "send"), .list([.int(4), .int(2)]))
        XCTAssertEqual(runtime.value(of: "withAnimation"), .record(["on": .bool(true)]))
        XCTAssertEqual(runtime.value(of: "try"), .int(8))
    }

    func testActionWordsStillRunAsActions() throws {
        let runtime = try run("""
        state animate = 0
        state failed = false
        on go() {
            animate(0.2) { animate += 1 }
            withAnimation { animate += 1 }
            try { animate += 1 } catch { failed = true }
            emit("done", animate)
        }
        Text("x")
        """)
        XCTAssertEqual(runtime.value(of: "animate"), .int(3))
        XCTAssertEqual(runtime.value(of: "failed"), .bool(false))
    }
}

private extension Value {
    var fields: LoomRecord? {
        if case let .record(r) = self { return r }
        return nil
    }
}
