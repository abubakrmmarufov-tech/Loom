import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI
@testable import LoomTools

final class OverrideHistoryTests: XCTestCase {
    let key = Data((0..<32).map { UInt8($0 &* 7 &+ 3) })
    var build = "100"
    let abi = String(repeating: "b", count: 64)
    var base = """
    state on = false
    VStack {
        Text("title")
        Text("one")
        Text("two")
        Text("three")
        Text("four")
        Text("five")
        Toggle(value: on)
    }
    """

    override func setUp() {
        super.setUp()
        LoomCompilation.useInProcessCompiler()
        build = "100"
        LoomScreenResolver.lockedScreen = nil
        LoomScreenResolver.versioning = nil
    }

    override func tearDown() {
        LoomScreenResolver.versioning = nil
        LoomScreenResolver.lockedScreen = nil
        super.tearDown()
    }

    func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("loom-history-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testPreviewWithoutScenarioActionsDeliversZeroDelayMocks() throws {
        let root = tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        base = "Text(\"a\")"
        let tools = LoomAgentTools(host: try host(root))
        var scenario = LoomScenario()
        scenario.libraries = ["time.now": .record(["value": 1, "publish": .list([.record(["value": 2])])])]
        let document = try LoomCompiler.compile("import time\nstate now = 0 from time.now(1)\nText(\"at \\(now)\").id(\"now\")", libraries: tools.host.overrideLibraries)
        let preview = try tools.preview(document, scenario, false)
        XCTAssertTrue("\(preview.rows)".contains("at 2"), "\(preview.rows)")
    }

    func testRedoByMoreStepsThanAnyHistoryStopsAtTheNewestVersion() throws {
        var history = LoomOverrideHistory(id: "s", created: Date())
        for source in ["Text(\"a\")", "Text(\"b\")"] {
            history.append(request: "", summary: "", source: source, date: Date(), base: nil, baseSource: "", diff: "")
        }
        history.current = 1
        XCTAssertEqual(try history.target(.redo(Int.max)), 2)
        XCTAssertEqual(try history.target(.undo(Int.max)), 0)
    }

    func testCompilerLocationsEnvelope() throws {
        let doc = try LoomCompiler.compile("component Badge() { Text(\"a\") }\nBadge()")
        let ranges = Data([0, 1, 2])
        let payload = try XCTUnwrap(doc.symbols).attaching(to: ranges)
        let decoded = try XCTUnwrap(LoomDebugSymbols.split(payload, nodes: doc.nodes.count))
        XCTAssertEqual(decoded.map, ranges)
        XCTAssertEqual(decoded.symbols?.calls, doc.symbols?.calls)
        XCTAssertNil(LoomDebugSymbols.split(payload.prefix(7), nodes: doc.nodes.count))
        XCTAssertNil(LoomDebugSymbols.split(payload, nodes: 0))
    }

    func testMockRecordingAndRedaction() throws {
        let root = tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        base = """
        state title = "Amélie"
        Text(title).id("name")
        """
        let tools = LoomAgentTools(host: try host(root))
        let started = tools.call("loom_record_start", ["screen": "s"])
        XCTAssertEqual(started["mode"] as? String, "mock", "\(started)")
        let replay = tools.call("loom_replay", ["screen": "s", "anonymize": true])
        XCTAssertEqual(replay["matched"] as? Bool, true, "\(replay)")
        XCTAssertEqual((replay["state"] as? [String: Any])?["title"] as? String, "xxxxxx")
        XCTAssertFalse(String(describing: replay).contains("Amélie"))
        XCTAssertNotNil(tools.call("loom_step", ["screen": "s", "direction": "back"])["error"])
        _ = tools.call("loom_record_stop", ["screen": "s", "discard": true])
        XCTAssertNotNil(tools.call("loom_replay", ["screen": "s"])["error"])
    }

    func testRecordingStopsOnDocumentReplacementEvenWithTheSameSlots() throws {
        let context = LoomUIContext(theme: .light, localize: { $0 })
        let original = try LoomCompiler.compile("state title = \"first\"\nText(title)")
        let replacement = try LoomCompiler.compile("state title = \"second\"\nText(title).id(\"next\")")
        let session = try LoomDeveloperSession(original, context: context, registry: LoomLibraries(), scenario: LoomScenario(),
                                               diagnostics: nil, recordCalls: false)
        let trace = try LoomRecording(document: original, context: context, registry: LoomLibraries(), trust: .app, scenario: LoomScenario(), seconds: 2, live: true)
        try trace.attach(session.view)
        XCTAssertTrue(try trace.replay(0)["complete"] as? Bool == true)
        session.view.reload(context: context, document: replacement)
        session.view.updateNow()
        XCTAssertEqual(trace.summary["recording"] as? Bool, false)
        XCTAssertThrowsError(try trace.replay(0))
    }

    func testRecordingRingAndReplay() throws {
        var now = 0.0
        let document = try LoomCompiler.compile("""
        state n = 1
        on advance() { n = n + 1 }
        Text(str(random(n, 100)))
        """)
        let trace = try LoomRecording(document: document, context: LoomUIContext(theme: .light, localize: { $0 }), registry: LoomLibraries(),
                                      trust: .app, scenario: LoomScenario(), seconds: 1, live: false, clock: { now })
        let session = try LoomDeveloperSession(document, context: LoomUIContext(theme: .light, localize: { $0 }), registry: LoomLibraries(),
                                               scenario: LoomScenario(), diagnostics: nil, recordCalls: false, trace: trace)
        for i in 1...3 {
            now = Double(i)
            session.view.runtime.handle("advance")
            session.view.updateNow()
        }
        XCTAssertEqual(trace.summary["frames"] as? Int, 2)
        let last = try trace.replay(1)
        XCTAssertEqual((last["state"] as? [String: Any])?["n"] as? Int, 4)
        XCTAssertTrue(String(describing: last["events"]).contains("seed"))
        XCTAssertTrue(String(describing: last["events"]).contains("input"))
        let prior = try trace.replay(direction: "back")
        XCTAssertEqual((prior["state"] as? [String: Any])?["n"] as? Int, 3)
        XCTAssertEqual(try trace.replay(direction: "forward")["matched"] as? Bool, true)
    }

    func testToolRejectsBrokenArguments() throws {
        let root = tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let tools = LoomAgentTools(host: try host(root))
        for arguments in ["{\"id\": ", "[1]", ""] {
            XCTAssertTrue(tools.callJSON("loom_version", arguments).contains("\"ok\" : false"), arguments)
        }
        XCTAssertTrue(tools.callJSON("loom_version", "{}").contains("\"ok\" : true"))
    }

    func testStructuralEditing() throws {
        let source = """
        state title = "🍓"
        VStack(spacing: max(4, 8)) {
            Text(title).id("label").frame(width: 80).opacity(1)
            Text("title").id("other")
            Text(title == "" ? title : "none")
        }.id("group")
        """
        func change(_ op: String, _ fields: [String: String], element: String = "label") throws -> String {
            let result = try LoomElementSource.edit(source, fields.merging(["op": op, "element": element]) { $1 })
            _ = try LoomCompiler.compile(result)
            return result
        }
        XCTAssertTrue(try change("set", ["parameter": "0", "value": "\"hey\""]).contains("Text(\"hey\")"))
        XCTAssertTrue(try change("remove", ["parameter": "spacing"], element: "group").contains("VStack()"))
        XCTAssertTrue(try change("set", ["parameter": "spacing", "value": "2"], element: "group").contains("VStack(spacing: 2)"))
        XCTAssertTrue(try change("set", ["parameter": "height", "value": "30", "modifier": "frame"]).contains("width: 80, height: 30"))
        XCTAssertTrue(try change("addModifier", ["value": "padding(8)"]).contains(".opacity(1).padding(8)"))
        XCTAssertFalse(try change("removeModifier", ["modifier": "frame"]).contains(".frame"))
        XCTAssertTrue(try change("reorderModifier", ["modifier": "opacity", "index": "0"]).contains(".opacity(1).id("))
        XCTAssertTrue(try change("wrap", ["container": "HStack"]).contains("HStack {\n        Text(title)"))
        XCTAssertEqual(try LoomElementSource.edit("VStack { Text(\"hello\") }.id(\"group\")", ["op": "unwrap", "element": "group"]), "Text(\"hello\")")
        let moved = try change("move", ["before": "label"], element: "other")
        XCTAssertLessThan(try XCTUnwrap(moved.range(of: "other")).lowerBound, try XCTUnwrap(moved.range(of: "label")).lowerBound)
        let renamed = try change("rename", ["from": "title", "toName": "caption"])
        XCTAssertTrue(renamed.contains("Text(caption)"))
        XCTAssertTrue(renamed.contains("Text(\"title\")"))
        XCTAssertTrue(renamed.contains("Text(caption == \"\" ? caption : \"none\")"))
        XCTAssertTrue(try change("extract", ["component": "Heading"], element: "other").contains("component Heading()"))
        XCTAssertThrowsError(try change("set", ["parameter": "0", "value": "12) {"]))
        XCTAssertThrowsError(try change("move", ["destination": "label"], element: "group"))
        XCTAssertThrowsError(try change("wrap", ["container": "HStack"], element: "@Text"))
    }

    func testRenameRefusesOnlyInterpolationsThatUseTheState() throws {
        func rename(_ text: String) throws -> String {
            try LoomElementSource.edit("state n = 1\nstate name = \"a\"\nText(\(text))", ["op": "rename", "from": "n", "toName": "total"])
        }
        XCTAssertTrue(try rename(#""n: \(name) \(format(n: name)) \(name.n)""#).contains("state total = 1"))
        XCTAssertThrowsError(try rename(#""\(n)""#))
        XCTAssertThrowsError(try rename(#""\(name) \(format("\(n + 1)"))""#))
    }

    func testStructuralRenameKeepsCallsOfAFunctionWithTheStateName() throws {
        let source = "state items = [1, 2]\nstate count = 0\nText(str(count(items) + count)).id(\"label\")\nText(\"\\(count(items))\")"
        let result = try LoomElementSource.edit(source, ["op": "rename", "from": "count", "toName": "total"])
        XCTAssertTrue(result.contains("state total = 0"), result)
        XCTAssertTrue(result.contains("str(count(items) + total)"), result)
        XCTAssertTrue(result.contains("\"\\(count(items))\""), result)
        _ = try LoomCompiler.compile(result)
    }

    func testStructuralRenameKeepsOptionalFieldNames() throws {
        let source = "state name = \"a\"\nstate user = [name: \"b\"]\nText(user?.name ?? name).id(\"label\")"
        let result = try LoomElementSource.edit(source, ["op": "rename", "element": "label", "from": "name", "toName": "caption"])
        XCTAssertTrue(result.contains("Text(user?.name ?? caption)"), result)
    }

    func testStructuralEditingKeepsMultilineStrings() throws {
        let literal = "\"\"\"\n    first\nsecond\n    \"\"\""
        let source = "VStack {\n    HStack {\n        Text(\(literal)).id(\"text\")\n    }.id(\"row\")\n    Text(\"other\").id(\"other\")\n}"
        for fields in [["op": "wrap", "element": "text", "container": "ZStack"], ["op": "unwrap", "element": "row"],
                       ["op": "move", "element": "text", "before": "row"], ["op": "extract", "element": "text", "component": "Note"]] {
            let result = try LoomElementSource.edit(source, fields)
            _ = try LoomCompiler.compile(result)
            XCTAssertTrue(result.contains(literal), result)
        }
    }

    func testAutonomousLayoutTask() throws {
        let root = tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        base = #"VStack(spacing: 3) { Text("Skin name").frame(width: 12).lineLimit(1).id("title") }"#
        let tools = LoomAgentTools(host: try host(root))
        var args: [String: Any] = ["screen": "s", "goal": "fix spacing", "budget": 2]
        args["variants"] = [["edits": [["op": "set", "element": "@VStack", "parameter": "spacing", "value": "bad()"]]]]
        args["budget"] = 1
        XCTAssertEqual(tools.call("loom_task", args)["stop"] as? String, "budget")
        XCTAssertEqual(try tools.host.history(id: "s").current, 0)
        args["budget"] = 3
        let reply = tools.call("loom_task", args)
        XCTAssertEqual(reply["stop"] as? String, "success", "\(reply)")
        XCTAssertEqual((reply["transcript"] as? [[String: Any]])?.count, 2)
        XCTAssertEqual(try tools.host.history(id: "s").current, 1)
        args["variants"] = nil
        XCTAssertEqual(tools.call("loom_task", args)["stop"] as? String, "satisfied")
        args["goal"] = "fix truncation"
        args["dry_run"] = true
        let trial = tools.call("loom_task", args)
        XCTAssertEqual(trial["stop"] as? String, "success", "\(trial)")
        XCTAssertEqual(try tools.host.history(id: "s").current, 1)
        args["dry_run"] = false
        args["tokens"] = 256
        args["variants"] = [["edits": [["op": "replace", "element": "title", "value": String(repeating: "a", count: 600)]]]]
        XCTAssertEqual(tools.call("loom_task", args)["stop"] as? String, "tokens")
        XCTAssertEqual(try tools.host.history(id: "s").current, 1)
    }

    func testExactEditsChooseACompleteCallAfterUnicode() throws {
        let source = #"HStack { Text("🦆") Text("before") }"#
        var matched = false
        let previous = LoomCompilation.editSource
        defer { LoomCompilation.editSource = previous }
        LoomCompilation.editSource = { source, fields in
            let result = try LoomElementSource.edit(source, fields)
            matched = fields["op"] == "replace"
            return result
        }
        let changed = try LoomAgentTools.apply([["old": #"Text("before")"#, "new": #"Text("after")"#]], to: source)
        XCTAssertTrue(matched)
        XCTAssertEqual(changed, #"HStack { Text("🦆") Text("after") }"#)
        XCTAssertEqual(try LoomAgentTools.apply([["old": "after", "new": "before"]], to: changed), source)
    }

    func testStructuralTransaction() throws {
        let root = tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        base = "Text(\"old\").id(\"title\")"
        let tools = LoomAgentTools(host: try host(root))
        var edit = ["op": "set", "element": "title", "parameter": "0", "value": "undefined()"]
        XCTAssertNil(tools.call("loom_ast", ["id": "s", "edits": [edit]])["version"])
        XCTAssertEqual(tools.host.source(of: "s"), base)
        edit["value"] = "\"new\""
        let reply = tools.call("loom_ast", ["id": "s", "edits": [edit]])
        XCTAssertNotNil(reply["version"], "\(reply)")
        XCTAssertTrue(tools.host.source(of: "s")?.contains("new") == true)
    }

    func testPreviewSheetIsolatedVariants() throws {
        let root = tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        base = "Text(\"first\").id(\"label\")"
        let tools = LoomAgentTools(host: try host(root))
        let variants: [[String: Any]] = [
            ["theme": "both", "width": 320, "height": 68],
            ["scale": 2, "width": 400, "height": 68, "edits": [["op": "set", "element": "label", "parameter": "0", "value": "\"second\""]]]
        ]
        let result = tools.call("loom_previews", ["screen": "s", "variants": variants])
        let reports = try XCTUnwrap(result["variants"] as? [[String: Any]], "\(result.keys)")
        XCTAssertEqual(reports.count, 3)
        XCTAssertTrue(String(describing: reports[2]["changes"]).contains("second"))
        let image = try XCTUnwrap((result["images"] as? [[String: String]])?.first?["base64"])
        XCTAssertTrue(image.hasPrefix("iVBOR"))
        XCTAssertEqual(tools.host.source(of: "s"), base)
        XCTAssertNotNil(tools.call("loom_previews", ["screen": "s", "variants": [["scale": 99]]])["error"])
    }

    func testPreviewSheetKeepsScenarioTheme() throws {
        let root = tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("s.loom")
        try Data(#"{"scenarios": {"dark": {"theme": "dark"}}}"#.utf8).write(to: root.appendingPathComponent("s.mock.json"))
        let variants: [[String: Any]] = [
            ["scenario": "dark", "skin": "all"],
            ["scenario": "dark", "theme": "light"],
            ["scenario": "dark", "theme": "both"],
            [:]
        ]
        let candidates = try LoomPreviewSheet.candidates(variants, source: base, file: file, skins: ["custom"])
        XCTAssertEqual(candidates.map(\.scenario.theme), ["dark", "dark", "light", "light", "dark", "light"])
        XCTAssertEqual(candidates.map(\.label), [
            "builtin · dark", "custom · dark", "builtin · light", "builtin · light", "builtin · dark", "builtin · light"
        ])
        XCTAssertThrowsError(try LoomPreviewSheet.candidates([["theme": "sepia"]], source: base, file: file, skins: []))
    }

    func testContractProbesCatchLostActionsAndBounds() throws {
        let item = LoomComponentContract(name: "Probe", family: "test", version: 1, summary: "", parameters: ["h = 32"], events: ["open": [0]], ids: ["press"], roles: ["button"], sizes: ["press": ["height": "h"]], sample: "")
        func run(_ body: String) throws -> [String: Any] {
            try LoomContractTests.run(["Probe": item], prelude: "component Probe(h = 32) { " + body + " }")
        }
        let valid = try run(#"Text("Open").frame(height: h).id("press").accessibility(role: "button").onTap { emit("open") }"#)
        XCTAssertEqual(valid["passed"] as? Bool, true, "\(valid)")
        let broken = try run(#"Text("Open").frame(height: 10).id("press")"#)
        XCTAssertEqual(broken["passed"] as? Bool, false)
        let failures = String(describing: broken["failures"])
        XCTAssertTrue(failures.contains("event missing"), failures)
        XCTAssertTrue(failures.contains("missing role"), failures)
        XCTAssertTrue(failures.contains("measured"), failures)
        XCTAssertEqual(try run(#"Text("Open")"#)["passed"] as? Bool, false)
    }

    func testFocusedGraph() throws {
        let root = tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        base = """
        state active = false
        on flip() { active = !active }
        component Badge() { Text("hello") }
        Badge()
        """
        let tools = LoomAgentTools(host: try host(root, extra: ["another": "Text(\"Badge()\")"]), contracts: ["Badge"])
        let result = tools.call("loom_graph", ["query": "s"])
        XCTAssertEqual(result["contracts"] as? [String], ["Badge"], "\(result)")
        XCTAssertEqual(result["writes"] as? [String], ["active"])
        let users = tools.call("loom_graph", ["query": "Badge"])
        XCTAssertEqual((users["users"] as? [[String: Any]])?.compactMap { $0["screen"] as? String }, ["s"])
    }

    func testBudgetAndEditGate() throws {
        let root = tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let tools = LoomAgentTools(host: try host(root))
        let sidecar = root.appendingPathComponent("screens/s.budget.json")
        try #"{"firstFrameMs":0}"#.write(to: sidecar, atomically: true, encoding: .utf8)
        let result = tools.call("loom_budget", ["screen": "s"])
        XCTAssertEqual(result["passed"] as? Bool, false, "\(result)")
        XCTAssertEqual((result["measured"] as? [String: Double])?.count, 6)
        let edit = tools.call("loom_edit_screen", ["id": "s", "edits": [["old": "title", "new": "Title"]]])
        XCTAssertEqual(edit["installed"] as? Bool, false)
        XCTAssertEqual(try tools.host.history(id: "s").current, 0)
        try #"{"unknown":0}"#.write(to: sidecar, atomically: true, encoding: .utf8)
        XCTAssertEqual(tools.call("loom_budget", ["screen": "s"])["ok"] as? Bool, false)
    }

    func testDraftMovesOnlyCommitAfterSuccessfulWrite() throws {
        let cache = LoomDraftHistory()
        let file = tempDir().appendingPathComponent("draft.tgskin")
        let a = Data("a".utf8), b = Data("b".utf8)
        let params = ["component": "Label"]
        XCTAssertThrowsError(try cache.save(file, original: a, candidate: b, method: "skin_override", params: params) { throw LoomToolError("disk") })
        XCTAssertEqual(cache.report(file, original: a)["current"] as? Int, 0)
        _ = try cache.save(file, original: a, candidate: b, method: "skin_override", params: params) {}
        var focused = ""
        XCTAssertEqual(try cache.restore(file, original: b, method: "skin_undo", params: [:], probe: { focused = $0 + "." + $1 }), a)
        XCTAssertEqual(focused, "component.Label")
        XCTAssertThrowsError(try cache.save(file, original: b, candidate: b, method: "skin_undo", params: [:]) {})
        _ = try cache.save(file, original: b, candidate: a, method: "skin_undo", params: [:]) {}
        XCTAssertEqual(try cache.restore(file, original: a, method: "skin_redo", params: [:]), b)
        XCTAssertThrowsError(try cache.restore(file, original: Data("external".utf8), method: "skin_goto", params: ["version": "1"]))
        cache.remove(file)
        XCTAssertThrowsError(try cache.restore(file, original: a, method: "skin_redo", params: [:]))
    }

    func testSkinSamplesRejectNewTruncation() throws {
        let contract = LoomComponentContract(name: "Title", family: "test", version: 1, summary: "", parameters: [], events: [:], ids: [], roles: [], sample: "")
        let source = try LoomComponentContracts.probe(contract).0
        let samples = try [180, 12].map { width -> (Document, (LoomTheme) -> LoomUIContext) in
            let doc = try LoomCompiler.compile(source, prelude: "component Title() { VStack { Text(\"Skin name\").lineLimit(1).frame(width: \(width)) } }")
            return (doc, { LoomUIContext(theme: $0, localize: { $0 }) })
        }
        let result = try LoomPreviewCheck.compareSamples(samples, themes: [("Day", .light), ("Night", .dark)])
        XCTAssertEqual(result["passed"] as? Bool, false)
    }

    func testRejectedTransactionDoesNotConsumeHistory() throws {
        let root = tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        base = #"VStack { Text("Skin name").frame(width: 150).lineLimit(1).id("title") }"#
        let tools = LoomAgentTools(host: try host(root))
        let result = tools.call("loom_edit_screen", ["id": "s", "edits": [["old": "150", "new": "12"]]])
        XCTAssertEqual(result["installed"] as? Bool, false, "\(result)")
        XCTAssertEqual((result["transaction"] as? [String: Any])?["passed"] as? Bool, false)
        XCTAssertEqual(tools.host.source(of: "s"), base)
        XCTAssertEqual(try tools.host.history(id: "s").current, 0)
        try #"test "fixed" { expect(element("title").frame.width == 150) }"#.write(to: root.appendingPathComponent("screens/s.test.loom"), atomically: true, encoding: .utf8)
        let failed = tools.call("loom_edit_screen", ["id": "s", "edits": [["old": "150", "new": "160"]]])
        XCTAssertEqual((failed["transaction"] as? [String: Any])?["tests"] as? Int, 1, "\(failed)")
        XCTAssertEqual(tools.host.source(of: "s"), base)
    }

    func testLayoutRules() throws {
        let rows: [[String: Any]] = [
            ["kind": "vstack", "depth": 0, "frame": [0, 0, 100, 80], "layout": ["align": "leading", "spacing": 13] as [String: Any], "visible": true],
            ["kind": "text", "depth": 1, "frame": [1, 5, 50, 14], "style": ["foreground": "#999999FF"], "measurement": ["truncated": true], "visible": true],
            ["kind": "text", "depth": 1, "frame": [7, 8, 50, 18], "visible": true, "tappable": true, "clippedBy": ["mask"]]
        ]
        let index = LoomElementIndex(rows)
        let area = CGRect(x: 5, y: 0, width: 90, height: 80)
        let issues = index.validate(safeArea: area)
        XCTAssertEqual(Set(issues.compactMap { $0["rule"] as? String }), ["spacing", "overlap", "alignment", "contrast", "target", "truncation", "clipping", "overflow"])
        XCTAssertFalse(index.validate(safeArea: area, dark: true).contains { $0["rule"] as? String == "contrast" })
        XCTAssertEqual(try index.query("overlaps")["count"] as? Int, 2)
    }

    func testSemanticSelectors() throws {
        let root = tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        base = #"VStack { Text("Clip me").color(.accent).lineLimit(1).frame(width: 18).id("title"); Text("other") }"#
        let tools = LoomAgentTools(host: try host(root))
        for selector in ["kind=text and truncated", "ancestor=vstack and width < 24 and id=title", "color=#2481cc and text~clip", "state.disabled=false and id=title"] {
            let result = tools.call("loom_query", ["screen": "s", "selector": selector])
            XCTAssertEqual(result["count"] as? Int, 1, "\(selector) \(result)")
        }
        XCTAssertThrowsError(try LoomElementIndex([]).query("unknown"))
    }

    func testVisualHistory() throws {
        let root = tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        base = #"VStack { Text("🎨").color(.secondary).frame(width: 80).id("title") }"#
        let tools = LoomAgentTools(host: try host(root))
        let edited = tools.call("loom_edit_screen", ["id": "s", "edits": [["old": "80", "new": "90"], ["old": "secondary", "new": "accent"]]])
        let change = try XCTUnwrap((edited["changes"] as? [[String: Any]])?.first, "\(edited)")
        XCTAssertNotNil(change["resized"])
        XCTAssertNotNil(change["recolored"])
        let diff = tools.call("loom_diff", ["id": "s", "version": 0, "points": 10, "color": 255])
        XCTAssertEqual((diff["changes"] as? [[String: Any]])?.count, 0, "\(diff)")
        let restore = tools.call("loom_goto", ["id": "s", "version": 0, "element": "title", "property": "frame"])
        XCTAssertEqual(tools.host.source(of: "s"), base.replacingOccurrences(of: "secondary", with: "accent"), "\(restore)")
    }

    func testVisualDiffAcceptsAFractionalPointsTolerance() throws {
        let root = tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        base = #"VStack { Text("a").frame(width: 80).id("title") }"#
        let tools = LoomAgentTools(host: try host(root))
        _ = tools.call("loom_edit_screen", ["id": "s", "edits": [["old": "80", "new": "81"]]])
        let strict = tools.call("loom_diff", ["id": "s", "version": 0, "points": 0.5])
        XCTAssertNotEqual((strict["changes"] as? [[String: Any]])?.count, 0, "\(strict)")
        let loose = tools.call("loom_diff", ["id": "s", "version": 0, "points": 1.5])
        XCTAssertEqual((loose["changes"] as? [[String: Any]])?.count, 0, "\(loose)")
    }

    func testSemanticTree() throws {
        let root = tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        base = #"VStack(spacing: 7) { Text("A long line of text").color(.secondary).lineLimit(1).frame(width: 30).id("title"); Text("next") }"#
        let tools = LoomAgentTools(host: try host(root))
        func inspect(_ question: String) throws -> [String: Any] {
            let reply = tools.call("loom_why", ["screen": "s", "element": "title", "question": question])
            let rows = try XCTUnwrap(reply["elements"] as? [[String: Any]], "\(reply)")
            XCTAssertEqual(rows.count, 1)
            return try XCTUnwrap(rows.first)
        }
        let text = try inspect("why truncated")
        XCTAssertEqual((text["measurement"] as? [String: Any])?["truncated"] as? Bool, true)
        XCTAssertTrue((text["source"] as? String)?.contains("s.loom") == true, "\(text)")
        XCTAssertNotNil(try inspect("why here")["layout"])
        XCTAssertTrue((try inspect("why this color")["why"] as? String)?.contains("secondary") == true)
    }

    func track() {
        LoomScreenResolver.versioning = LoomOverrideVersioning(flavour: "beta", build: build, abi: abi)
    }

    func host(_ root: URL, extra: [String: String] = [:]) throws -> LoomDirectoryHost {
        let screens = root.appendingPathComponent("screens")
        try FileManager.default.createDirectory(at: screens, withIntermediateDirectories: true)
        var bundled: [String: URL] = [:]
        for (id, text) in ["s": base].merging(extra, uniquingKeysWith: { _, new in new }) {
            let url = screens.appendingPathComponent(id + ".loom")
            try text.write(to: url, atomically: true, encoding: .utf8)
            bundled[id] = url
        }
        return LoomDirectoryHost(bundled: { bundled }, overrides: root.appendingPathComponent("overrides"), renderDirectory: root.appendingPathComponent("renders"), prelude: nil,
                                 context: { LoomUIContext(theme: .light, localize: { $0 }) }, signer: LoomOverrideSigner { [key] in key }, requireSignatures: true)
    }

    func edit(_ tools: LoomAgentTools, _ old: String, _ new: String, _ request: String, id: String = "s") -> [String: Any] {
        tools.call("loom_edit_screen", ["id": id, "edits": [["old": old, "new": new]], "request": request])
    }

    func shown(_ host: LoomDirectoryHost, _ id: String = "s") throws -> String? {
        let bundled = try XCTUnwrap(host.bundledDocument(of: id))
        guard case let .override(url) = host.resolver.resolve(id: id, bundled: bundled).1 else { return nil }
        return try String(contentsOf: url, encoding: .utf8)
    }

    func testUndoRedoAndOriginalWalkTheVersions() throws {
        let host = try host(tempDir())
        let tools = LoomAgentTools(host: host)
        let first = edit(tools, "Text(\"title\")", "Text(\"Big title\")", "make the title bigger")
        XCTAssertEqual(first["version"] as? Int, 1, "\(first)")
        XCTAssertEqual(first["versions"] as? Int, 2)
        XCTAssertEqual(first["canUndo"] as? Bool, true)
        XCTAssertEqual(first["canRedo"] as? Bool, false)
        let second = edit(tools, "Text(\"one\")", "Text(\"uno\")", "translate one")
        XCTAssertEqual(second["version"] as? Int, 2, "\(second)")
        XCTAssertEqual(second["versions"] as? Int, 3)
        XCTAssertTrue(try shown(host)?.contains("Text(\"uno\")") == true)

        let undo = tools.call("loom_undo", ["id": "s"])
        XCTAssertEqual(undo["version"] as? Int, 1, "\(undo)")
        XCTAssertEqual(undo["canRedo"] as? Bool, true)
        XCTAssertTrue((undo["diff"] as? String)?.contains("-    Text(\"uno\")") == true, "\(undo)")
        let afterUndo = try XCTUnwrap(try shown(host))
        XCTAssertTrue(afterUndo.contains("Text(\"Big title\")") && afterUndo.contains("Text(\"one\")"), afterUndo)
        XCTAssertEqual(host.resolver.signature(of: host.resolver.overrideURL(id: "s")!), .signed)

        let redo = tools.call("loom_redo", ["id": "s"])
        XCTAssertEqual(redo["version"] as? Int, 2, "\(redo)")
        XCTAssertEqual(redo["canRedo"] as? Bool, false)
        XCTAssertTrue(try shown(host)?.contains("Text(\"uno\")") == true)

        let original = tools.call("loom_revert_screen", ["id": "s"])
        XCTAssertEqual(original["version"] as? Int, 0, "\(original)")
        XCTAssertEqual(original["canUndo"] as? Bool, false)
        XCTAssertEqual(original["canRedo"] as? Bool, true)
        XCTAssertNil(try shown(host))
        XCTAssertNil(host.resolver.overrideURL(id: "s"))
        XCTAssertEqual(tools.call("loom_undo", ["id": "s"])["ok"] as? Bool, false)

        let back = tools.call("loom_redo", ["id": "s", "steps": 2])
        XCTAssertEqual(back["version"] as? Int, 2, "\(back)")
        XCTAssertTrue(try shown(host)?.contains("Text(\"uno\")") == true)

        let jump = tools.call("loom_goto", ["id": "s", "version": 1])
        XCTAssertEqual(jump["version"] as? Int, 1, "\(jump)")
        XCTAssertEqual(tools.call("loom_goto", ["id": "s", "version": 9])["ok"] as? Bool, false)

        let history = tools.call("loom_history", ["id": "s"])
        XCTAssertEqual(history["current"] as? Int, 1)
        let versions = try XCTUnwrap(history["versions"] as? [[String: Any]])
        XCTAssertEqual(versions.map { $0["version"] as? Int }, [0, 1, 2])
        XCTAssertEqual(versions.map { $0["request"] as? String }, ["", "make the title bigger", "translate one"])
        XCTAssertEqual(versions[1]["summary"] as? String, "Changed 1 line")
    }

    func testRevertRemovesAnOverrideWrittenOutsideTheHistory() throws {
        let host = try host(tempDir())
        let tools = LoomAgentTools(host: host)
        _ = edit(tools, "Text(\"one\")", "Text(\"1\")", "a")
        XCTAssertEqual(tools.call("loom_revert_screen", ["id": "s"])["version"] as? Int, 0)
        try host.resolver.writeOverride(id: "s", source: base.replacingOccurrences(of: "one", with: "uno"))

        let reverted = tools.call("loom_revert_screen", ["id": "s"])
        XCTAssertTrue((reverted["diff"] as? String)?.contains("uno") == true, "\(reverted)")
        XCTAssertNil(host.resolver.overrideURL(id: "s"))
    }

    func testNewChangeAfterUndoDropsTheRedoBranch() throws {
        let host = try host(tempDir())
        let tools = LoomAgentTools(host: host)
        _ = edit(tools, "Text(\"one\")", "Text(\"1\")", "a")
        _ = edit(tools, "Text(\"two\")", "Text(\"2\")", "b")
        _ = edit(tools, "Text(\"three\")", "Text(\"3\")", "c")
        XCTAssertEqual(tools.call("loom_undo", ["id": "s", "steps": 2])["version"] as? Int, 1)
        let branch = edit(tools, "Text(\"four\")", "Text(\"4\")", "d")
        XCTAssertEqual(branch["version"] as? Int, 2, "\(branch)")
        XCTAssertEqual(branch["versions"] as? Int, 3)
        XCTAssertEqual(branch["canRedo"] as? Bool, false)
        let source = try XCTUnwrap(try shown(host))
        XCTAssertTrue(source.contains("Text(\"1\")") && source.contains("Text(\"4\")") && !source.contains("Text(\"2\")"), source)
        let history = try host.history(id: "s")
        XCTAssertEqual(history.versions.map { $0.request }, ["a", "d"])
        XCTAssertEqual(history.requests(upTo: 2), "a\nd")
    }

    func testHistoryKeepsTheLastFiftyVersions() throws {
        base = #"Text("v0")"#
        let host = try host(tempDir())
        let tools = LoomAgentTools(host: host)
        for index in 1...55 {
            let result = edit(tools, "v\(index - 1)", "v\(index)", "set \(index)")
            XCTAssertEqual(result["version"] as? Int, index, "\(result)")
        }
        let history = try host.history(id: "s")
        XCTAssertEqual(history.versions.count, LoomOverrideHistory.maxVersions)
        XCTAssertEqual(history.versions.first?.version, 6)
        XCTAssertEqual(history.count, 51)
        XCTAssertEqual(tools.call("loom_undo", ["id": "s", "steps": 100])["version"] as? Int, 0)
        XCTAssertEqual(tools.call("loom_redo", ["id": "s"])["version"] as? Int, 6)
        XCTAssertTrue(try shown(host)?.contains("Text(\"v6\")") == true)
    }

    func testTamperedHistoryIsRefusedButOriginalStillWorks() throws {
        let host = try host(tempDir())
        let tools = LoomAgentTools(host: host)
        _ = edit(tools, "Text(\"one\")", "Text(\"1\")", "a")
        _ = edit(tools, "Text(\"two\")", "Text(\"2\")", "b")
        let url = try XCTUnwrap(host.historyStore.url(id: "s"))
        XCTAssertEqual(host.resolver.signature(of: url), .signed)
        let copied = try XCTUnwrap(host.historyStore.url(id: "other"))
        try FileManager.default.copyItem(at: url, to: copied)
        try FileManager.default.copyItem(at: LoomScreenResolver.signatureURL(url), to: LoomScreenResolver.signatureURL(copied))
        XCTAssertThrowsError(try host.historyStore.load(id: "other"))
        let text = try String(contentsOf: url, encoding: .utf8)
        try text.replacingOccurrences(of: "Text(\\\"1\\\")", with: "Text(\\\"injected\\\")").write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(host.resolver.signature(of: url), .mismatch)
        XCTAssertThrowsError(try host.historyStore.load(id: "s"))
        let undo = tools.call("loom_undo", ["id": "s"])
        XCTAssertEqual(undo["ok"] as? Bool, false, "\(undo)")
        XCTAssertTrue((undo["error"] as? String)?.contains("signature") == true, "\(undo)")
        XCTAssertFalse(try shown(host)?.contains("injected") == true)

        try FileManager.default.removeItem(at: LoomScreenResolver.signatureURL(url))
        XCTAssertThrowsError(try host.historyStore.load(id: "s"))

        let original = tools.call("loom_revert_screen", ["id": "s"])
        XCTAssertEqual(original["version"] as? Int, 0, "\(original)")
        XCTAssertNil(try shown(host))
        XCTAssertEqual(try host.history(id: "s").versions.count, 0)
    }

    func testRestoreGoesThroughTheSignedWritePathWithItsRecord() throws {
        track()
        let host = try host(tempDir())
        let tools = LoomAgentTools(host: host)
        _ = edit(tools, "Text(\"one\")", "Text(\"1\")", "first wish")
        _ = edit(tools, "Text(\"two\")", "Text(\"2\")", "second wish")
        XCTAssertEqual(host.resolver.record(id: "s")?.request, "first wish\nsecond wish")
        XCTAssertEqual(tools.call("loom_undo", ["id": "s"])["version"] as? Int, 1)
        let url = try XCTUnwrap(host.resolver.overrideURL(id: "s"))
        XCTAssertEqual(host.resolver.signature(of: url), .signed)
        let record = try XCTUnwrap(host.resolver.record(id: "s"))
        XCTAssertEqual(record.request, "first wish")
        XCTAssertEqual(record.state, .current)
        XCTAssertEqual(record.source, LoomOverrideRecord.sha256(try Data(contentsOf: url)))
        XCTAssertNil(host.resolver.versionProblem(id: "s", data: try Data(contentsOf: url)))
        XCTAssertTrue(try shown(host)?.contains("Text(\"1\")") == true)

        XCTAssertEqual(tools.call("loom_goto", ["id": "s", "version": 0])["version"] as? Int, 0)
        XCTAssertNil(host.resolver.record(id: "s"))
        XCTAssertEqual(tools.call("loom_redo", ["id": "s"])["version"] as? Int, 1)
        XCTAssertEqual(host.resolver.record(id: "s")?.request, "first wish")
    }

    func testReapplyAfterABaseChangeKeepsTheCurrentVersion() throws {
        track()
        let root = tempDir()
        var host = try self.host(root)
        let tools = LoomAgentTools(host: host)
        _ = edit(tools, "Text(\"one\")", "Text(\"1\")", "a")
        _ = edit(tools, "Text(\"two\")", "Text(\"2\")", "b")

        base = base.replacingOccurrences(of: "Text(\"five\")", with: "Text(\"five\")\n    Text(\"six\")")
        build = "101"
        track()
        host = try self.host(root)
        XCTAssertNil(try shown(host))
        XCTAssertEqual(host.reconciler.reconcile(id: "s"), .reapplied)
        let reapplied = try XCTUnwrap(try shown(host))
        XCTAssertTrue(reapplied.contains("Text(\"2\")") && reapplied.contains("Text(\"six\")"), reapplied)
        XCTAssertEqual(try host.history(id: "s").current, 2)

        let tools2 = LoomAgentTools(host: host)
        let undo = tools2.call("loom_undo", ["id": "s"])
        XCTAssertEqual(undo["version"] as? Int, 1, "\(undo)")
        let older = try XCTUnwrap(try shown(host))
        XCTAssertTrue(older.contains("Text(\"1\")") && older.contains("Text(\"two\")") && older.contains("Text(\"six\")"), older)
        XCTAssertEqual(tools2.call("loom_redo", ["id": "s"])["version"] as? Int, 2)
        let newer = try XCTUnwrap(try shown(host))
        XCTAssertTrue(newer.contains("Text(\"2\")") && newer.contains("Text(\"six\")"), newer)
    }

    func testResultsMatchTheContractShapes() throws {
        let host = try host(tempDir())
        let tools = LoomAgentTools(host: host)
        let move: Set<String> = ["diff", "version", "versions", "canUndo", "canRedo"]
        func keys(_ result: [String: Any]) -> Set<String> { Set(result.keys).subtracting(["ok"]) }
        func check(_ result: [String: Any], _ label: String) {
            XCTAssertEqual(result["ok"] as? Bool, true, "\(label): \(result)")
            XCTAssertEqual(keys(result), ["edit", "write"].contains(label) ? move.union(["changes", "transaction"]) : move, label)
            XCTAssertNotNil(result["diff"] as? String, label)
            XCTAssertNotNil(result["version"] as? Int, label)
            XCTAssertNotNil(result["versions"] as? Int, label)
            XCTAssertNotNil(result["canUndo"] as? Bool, label)
            XCTAssertNotNil(result["canRedo"] as? Bool, label)
        }
        check(edit(tools, "Text(\"one\")", "Text(\"1\")", "a"), "edit")
        check(tools.call("loom_write_screen", ["id": "s", "source": base.replacingOccurrences(of: "Text(\"two\")", with: "Text(\"2\")"), "request": "b"]), "write")
        check(tools.call("loom_undo", ["id": "s"]), "undo")
        check(tools.call("loom_redo", ["id": "s", "steps": 1]), "redo")
        check(tools.call("loom_goto", ["id": "s", "version": 1]), "goto")
        check(tools.call("loom_revert_screen", ["id": "s"]), "revert")
        check(tools.call("loom_write_components", ["source": "component Badge(n) { Text(\"#\\(n)\") }", "request": "a badge"]), "components")
        check(tools.call("loom_revert_components", [:]), "revert components")
        check(tools.call("loom_redo", ["id": "components"]), "redo components")
        let history = tools.call("loom_history", ["id": "s"])
        XCTAssertEqual(keys(history), ["current", "versions"])
        for entry in try XCTUnwrap(history["versions"] as? [[String: Any]]) {
            XCTAssertEqual(Set(entry.keys), ["version", "request", "date", "summary"])
            XCTAssertNotNil(entry["date"] as? String)
        }
        let json = tools.callJSON("loom_undo", "{\"id\": \"components\"}")
        let decoded = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual(keys(decoded), move, json)
        let dry = tools.call("loom_edit_screen", ["id": "s", "edits": [["old": "Text(\"three\")", "new": "Text(\"3\")"]], "dry_run": true])
        XCTAssertEqual(dry["installed"] as? Bool, false)
    }

    func testComponentsKeepTheirOwnHistory() throws {
        let host = try host(tempDir())
        let tools = LoomAgentTools(host: host)
        let first = tools.call("loom_write_components", ["source": "component Badge(n) { Text(\"#\\(n)\") }", "request": "a badge"])
        XCTAssertEqual(first["version"] as? Int, 1, "\(first)")
        let second = tools.call("loom_write_components", ["source": "component Badge(n) { Text(\"No. \\(n)\") }", "request": "longer badge"])
        XCTAssertEqual(second["version"] as? Int, 2, "\(second)")
        XCTAssertTrue(host.components().contains("No. "))
        XCTAssertEqual(tools.call("loom_undo", ["id": "components"])["version"] as? Int, 1)
        XCTAssertTrue(host.components().contains("#"))
        XCTAssertEqual(host.resolver.signature(of: host.resolver.componentsURL!), .signed)
        XCTAssertEqual(tools.call("loom_goto", ["id": "components", "version": 0])["version"] as? Int, 0)
        XCTAssertEqual(host.components(), "")
        XCTAssertEqual(tools.call("loom_redo", ["id": "components"])["version"] as? Int, 1)
        XCTAssertTrue(host.components().contains("#"))
        XCTAssertEqual(tools.call("loom_history", ["id": "components"])["current"] as? Int, 1)
    }

    func testAnEarlierOverrideBecomesTheFirstVersion() throws {
        let host = try host(tempDir())
        try host.resolver.writeOverride(id: "s", source: base.replacingOccurrences(of: "Text(\"one\")", with: "Text(\"earlier\")"), request: "earlier wish")
        let tools = LoomAgentTools(host: host)
        let history = tools.call("loom_history", ["id": "s"])
        XCTAssertEqual(history["current"] as? Int, 1, "\(history)")
        let next = edit(tools, "Text(\"two\")", "Text(\"2\")", "new wish")
        XCTAssertEqual(next["version"] as? Int, 2, "\(next)")
        XCTAssertEqual(tools.call("loom_undo", ["id": "s"])["version"] as? Int, 1)
        XCTAssertTrue(try shown(host)?.contains("Text(\"earlier\")") == true)
    }

    func testLockedAndSensitiveScreensRefuseHistoryMoves() throws {
        let sensitive = "meta sensitive = true\nstate on = false\nText(\"secret\")"
        let host = try host(tempDir(), extra: ["auth.code": base, "pay": sensitive])
        LoomScreenResolver.lockedScreen = { $0.hasPrefix("auth.") }
        let tools = LoomAgentTools(host: host)
        for name in ["loom_undo", "loom_redo", "loom_history"] {
            let locked = tools.call(name, ["id": "auth.code"])
            XCTAssertEqual(locked["ok"] as? Bool, false, "\(name): \(locked)")
            let refused = tools.call(name, ["id": "pay"])
            XCTAssertEqual(refused["ok"] as? Bool, false, "\(name): \(refused)")
        }
        XCTAssertEqual(tools.call("loom_goto", ["id": "pay", "version": 0])["ok"] as? Bool, false)
        let write = tools.call("loom_write_screen", ["id": "pay", "source": sensitive + "\nText(\"x\")"])
        XCTAssertEqual(write["ok"] as? Bool, false, "\(write)")
    }
}
