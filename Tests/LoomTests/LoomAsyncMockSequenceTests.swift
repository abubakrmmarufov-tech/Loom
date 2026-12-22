#if canImport(AppKit)
import Foundation
import LoomTools
import XCTest

final class LoomAsyncMockSequenceTests: XCTestCase {
    func testAsyncMocksRouteEachSequenceEntryToReplyOrCatch() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("loom-async-mocks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        try """
        import api
        state status = "initial"
        on refresh() {
            try {
                let reply = await api.fetch()
                status = "reply: " + str(reply)
            } catch cause {
                status = "error: " + str(cause)
            }
        }
        Text(status).id("status")
        """.write(to: folder.appendingPathComponent("status.loom"), atomically: true, encoding: .utf8)
        try """
        test "recovers after the second request fails" {
            handle("refresh")
            advance(0)
            expect(element("status").text == "reply: loaded")
            handle("refresh")
            advance(0)
            expect(element("status").text == "error: offline")
            handle("refresh")
            advance(0)
            expect(element("status").text == "reply: recovered")
            expectCall("api.fetch", count: 3)
        }
        test "a standalone error still fails the request" {
            scenario("offline")
            handle("refresh")
            advance(0)
            expect(element("status").text == "error: offline")
        }
        test "an error key in a reply value is data" {
            scenario("record-value")
            handle("refresh")
            advance(0)
            expect(element("status").text == "reply: {error: display}")
        }
        """.write(to: folder.appendingPathComponent("status.test.loom"), atomically: true, encoding: .utf8)
        try """
        {
          "libraries": {"api.fetch": {"sequence": [{"value": "loaded"}, {"error": "offline"}, {"value": "recovered"}]}},
          "scenarios": {
            "offline": {"libraries": {"api.fetch": {"error": "offline"}}},
            "record-value": {"libraries": {"api.fetch": {"sequence": [{"value": {"error": "display"}}]}}}
          }
        }
        """.write(to: folder.appendingPathComponent("status.mock.json"), atomically: true, encoding: .utf8)
        try """
        {
          "name": "api", "summary": "Test API",
          "functions": [{"name": "api.fetch", "parameters": [], "optional": 0, "kind": "async", "access": "public", "summary": "Fetch status"}]
        }
        """.write(to: folder.appendingPathComponent("api.json"), atomically: true, encoding: .utf8)

        let command = LoomDeveloperCommand(currentDirectory: folder)
        let result = command.run(["test", "status.loom", "--library", "api.json"])
        XCTAssertTrue(result.ok, result.message)
        XCTAssertEqual(result.payload["passed"] as? Int, 3, result.message)
    }

    func testAsyncTwinOfAnActionTakesTheScenarioMock() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("loom-async-twin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        try """
        import api
        state picked = "none"
        on open() {
            let value = await api.pick(["a", "b"])
            picked = value ?? "closed"
        }
        Text(picked).id("picked")
        """.write(to: folder.appendingPathComponent("picker.loom"), atomically: true, encoding: .utf8)
        try """
        test "the awaited twin answers from the mock" {
            handle("open")
            advance(0)
            expect(element("picked").text == "b")
            expectCall("api.pick", args: [["a", "b"]], count: 1)
        }
        test "a nil answer resumes the await" {
            scenario("closed")
            handle("open")
            advance(0)
            expect(element("picked").text == "closed")
        }
        """.write(to: folder.appendingPathComponent("picker.test.loom"), atomically: true, encoding: .utf8)
        try """
        {
          "libraries": {"api.pick": {"value": "b"}},
          "scenarios": {"closed": {"libraries": {"api.pick": {"value": null}}}}
        }
        """.write(to: folder.appendingPathComponent("picker.mock.json"), atomically: true, encoding: .utf8)
        try """
        {
          "name": "api", "summary": "Test API",
          "functions": [
            {"name": "api.pick", "parameters": ["event", "items"], "optional": 0, "kind": "action", "access": "public", "summary": "Pick and run a handler"},
            {"name": "api.pick", "parameters": ["items"], "optional": 0, "kind": "async", "access": "public", "summary": "Pick and resolve"}
          ]
        }
        """.write(to: folder.appendingPathComponent("api.json"), atomically: true, encoding: .utf8)

        let command = LoomDeveloperCommand(currentDirectory: folder)
        let result = command.run(["test", "picker.loom", "--library", "api.json"])
        XCTAssertTrue(result.ok, result.message)
        XCTAssertEqual(result.payload["passed"] as? Int, 2, result.message)
    }

    func testAwaitedSleepRunsOnTheTestClock() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("loom-async-sleep-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        try """
        import time
        state status = "idle"
        on save() {
            status = "saved"
            await time.sleep(500)
            status = "idle"
        }
        Text(status).id("status")
        """.write(to: folder.appendingPathComponent("toast.loom"), atomically: true, encoding: .utf8)
        try """
        test "the message hides after half a second" {
            handle("save")
            advance(499)
            expect(element("status").text == "saved")
            advance(1)
            expect(element("status").text == "idle")
            expectCall("time.sleep", args: [500])
        }
        """.write(to: folder.appendingPathComponent("toast.test.loom"), atomically: true, encoding: .utf8)

        let result = LoomDeveloperCommand(currentDirectory: folder).run(["test", "toast.loom"])
        XCTAssertTrue(result.ok, result.message)
        XCTAssertEqual(result.payload["passed"] as? Int, 1, result.message)
    }
}
#endif
