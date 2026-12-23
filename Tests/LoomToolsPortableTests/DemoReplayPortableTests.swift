import Foundation
import LoomCompiler
import LoomCore
@testable import LoomTools
import XCTest

final class DemoReplayPortableTests: XCTestCase {
    func testCoalescingPreservesDirectionTargetsAndStepOrder() {
        var log = DemoReplayLog()
        XCTAssertFalse(log.append(.tap("before")))
        log.start(state: [:], scrollStarts: [:])
        XCTAssertTrue(log.recording)
        XCTAssertTrue(log.append(.scroll("one", 1)))
        XCTAssertTrue(log.append(.scroll("one", 2)))
        XCTAssertTrue(log.append(.scroll("one", -3)))
        XCTAssertTrue(log.append(.scroll("two", -4)))
        XCTAssertTrue(log.append(.set("a", .int(1))))
        XCTAssertTrue(log.append(.set("a", .int(2))))
        XCTAssertTrue(log.append(.set("b", .int(3))))
        XCTAssertTrue(log.append(.tap("button")))
        XCTAssertTrue(log.append(.set("b", .int(4))))
        XCTAssertEqual(log.steps.map(\.code), [
            #"scroll(3.0, id: "one")"#, #"scroll(-3.0, id: "one")"#, #"scroll(-4.0, id: "two")"#,
            "set(a: 2)", "set(b: 3)", #"tap("button")"#, "set(b: 4)"
        ])
    }

    func testRecordingLimitStopAndRestartKeepExistingSemantics() {
        var log = DemoReplayLog()
        log.start(state: ["n": .int(0)], scrollStarts: [:])
        for index in 0..<499 { XCTAssertTrue(log.append(.tap(String(index)))) }
        XCTAssertTrue(log.append(.scroll("list", 1)))
        XCTAssertEqual(log.steps.count, 500)
        XCTAssertFalse(log.append(.scroll("list", 2)))
        XCTAssertEqual(log.steps.last?.code, #"scroll(1.0, id: "list")"#)
        var stops = 0
        log.stop { stops += 1; return ["n": .int(5)] }
        log.stop { stops += 1; return ["n": .int(9)] }
        XCTAssertEqual(stops, 1)
        XCTAssertEqual(log.endingState, ["n": .int(5)])
        XCTAssertFalse(log.recording)
        XCTAssertFalse(log.append(.key("escape")))
        log.start(state: ["n": .int(8)], scrollStarts: ["x": CGPoint(x: 2, y: 0)])
        XCTAssertTrue(log.recording)
        XCTAssertTrue(log.steps.isEmpty)
        XCTAssertNil(log.test)
        XCTAssertEqual(log.startingState, ["n": .int(8)])
        XCTAssertEqual(log.endingState, log.startingState)
        log.stop { nil }
        XCTAssertEqual(log.endingState, log.startingState)
    }

    func testExportIsDeterministicAndEscapesStepValues() {
        var log = DemoReplayLog()
        log.start(state: ["z": .int(2), "a": .bool(false)], scrollStarts: [
            "vertical": CGPoint(x: 0, y: 42), "horizontal": CGPoint(x: 17, y: 0)
        ])
        log.append(.tap("button\"quoted"))
        log.append(.set("a", .bool(true)))
        log.append(.key("cmd+return"))
        log.stop { ["a": .bool(true), "z": .int(2), "added": .int(99)] }
        XCTAssertEqual(log.test, #"""
        test "Recorded Demo interactions" {
            set(a: false, z: 2)
            scroll(to: 17.0, id: "horizontal")
            scroll(to: 42.0, id: "vertical")
            tap("button\"quoted")
            set(a: true)
            key("cmd+return")
            expect(a == true)
        }
        """# + "\n")
    }

    func testExportedRecordKeysAreEscaped() throws {
        var log = DemoReplayLog()
        log.start(state: [:], scrollStarts: [:])
        log.append(.set("votes", .record([#"say "yes""#: .int(1)])))
        let code = try XCTUnwrap(log.steps.first?.code)
        XCTAssertEqual(code, #"set(votes: ["say \"yes\"": 1])"#)
        XCTAssertNoThrow(try LoomFixtureBlock.parse("test \"t\" { \(code) }", keyword: "test"))
    }

    func testRecordedValuesAreSourceTheCompilerReads() throws {
        let values: [Value] = [
            .double(0.3 - 0.1 - 0.1 - 0.1), .double(-0.00005), .double(12.5), .double(1e16), .double(-1.7976931348623157e308), .double(5e-324),
            .string("\"\u{FE0F}\\(name)\r\n\t😀"), .list([.record([String: Value]()), .int(.max)])
        ]
        for value in values {
            var log = DemoReplayLog()
            log.start(state: ["value": .null], scrollStarts: [:])
            log.append(.set("value", value))
            log.append(.scroll("list", 0.00001))
            log.stop { ["value": value] }
            let steps = try LoomFixtureBlock.parse(try XCTUnwrap(log.test), keyword: "test").first?.steps ?? []
            XCTAssertEqual(steps.map(\.name), ["set", "set", "scroll", "expect"])
            XCTAssertEqual(try steps[1].arguments[0].expression.constant(), value)
            XCTAssertEqual(try steps[2].arguments[0].expression.constant(), .double(0.00001))
        }
    }

    func testRuntimeSnapshotExcludesSecretTaintedSourceAndLargeSlots() throws {
        let feed = LoomLibrary(name: "feed", summary: "", functions: [
            LoomFunction("watch", ["query"], kind: .source, access: .public, summary: "")
        ])
        let libraries = LoomLibraries([feed])
        let document = try LoomCompiler.compile("""
        import feed
        state secret = "test-secret"
        state mirrored = ""
        state nested = []
        state large = ""
        state shown = "visible"
        state watched = "" from feed.watch("item")
        VStack {
            TextField("Password", text: $secret).secure()
            Text(shown)
        }
        """, libraries: libraries)
        let runtime = LoomRuntime(document: document, initialState: [
            "mirrored": .string("prefix test-secret"),
            "nested": .list([.record(["key": .string("test-secret")])]),
            "large": .string(String(repeating: "x", count: 4096))
        ], libraries: libraries)
        _ = runtime.root
        XCTAssertTrue(runtime.secretSlotNames.contains("secret"))
        let before = DemoReplayLog.state(runtime)
        XCTAssertEqual(before, ["shown": .string("visible")])
        var log = DemoReplayLog()
        log.start(state: before, scrollStarts: [:])
        log.append(.tap("public-button"))
        runtime.set("shown", .string("changed"))
        log.stop { DemoReplayLog.state(runtime) }
        XCTAssertEqual(log.endingState, ["shown": .string("changed")])
        let exported = try XCTUnwrap(log.test)
        XCTAssertTrue(exported.contains(#"expect(shown == "changed")"#))
        for forbidden in ["secret", "mirrored", "nested", "large", "watched"] {
            XCTAssertFalse(exported.contains(forbidden), forbidden)
        }
    }
}
