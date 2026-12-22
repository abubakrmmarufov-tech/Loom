import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI
@testable import LoomTools

final class OverrideVersioningTests: XCTestCase {
    let key = Data((0..<32).map { UInt8($0 &* 5 &+ 1) })
    var build = "100"
    var abi = String(repeating: "a", count: 64)
    var revision: Int64 = 0
    var served: [String: String] = [:]
    var bases: [String: String] = [:]

    let v1 = """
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
        abi = String(repeating: "a", count: 64)
        revision = 0
        served = [:]
        bases = ["s": v1]
        LoomScreenResolver.versioning = LoomOverrideVersioning(flavour: "beta", build: "100", abi: abi, revision: { [unowned self] in self.revision }, screen: { [unowned self] in self.served[$0] ?? "" })
        refreshVersioning()
    }

    override func tearDown() {
        LoomScreenResolver.versioning = nil
        LoomScreenResolver.lockedScreen = nil
        super.tearDown()
    }

    func refreshVersioning() {
        LoomScreenResolver.versioning = LoomOverrideVersioning(flavour: "beta", build: build, abi: abi, revision: { [unowned self] in self.revision }, screen: { [unowned self] in self.served[$0] ?? "" })
    }

    func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("loom-versions-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func resolver(_ dir: URL) -> LoomScreenResolver {
        let signer = LoomOverrideSigner { [key] in key }
        return LoomScreenResolver(directory: dir, prelude: nil, signer: signer, requireSignatures: true)
    }

    func reconciler(_ resolver: LoomScreenResolver) -> LoomOverrideReconciler {
        LoomOverrideReconciler(resolver: resolver, baseSource: { [unowned self] in self.bases[$0] }, bundledDocument: { [unowned self] id in
            self.bases[id].flatMap { try? LoomCompiler.compile($0) }
        })
    }

    func bundled(_ id: String = "s") throws -> Document { try LoomCompiler.compile(bases[id] ?? v1) }

    func shown(_ resolver: LoomScreenResolver, _ id: String = "s") throws -> Bool {
        if case .override = resolver.resolve(id: id, bundled: try bundled(id)).1 { return true }
        return false
    }

    func mine(_ base: String) -> String { base.replacingOccurrences(of: "Text(\"title\")", with: "Text(\"my title\")") }

    func testRecordIsSignedAndBoundToItsCopy() throws {
        let dir = tempDir()
        let resolver = resolver(dir)
        try resolver.writeOverride(id: "s", source: mine(v1), request: "rename the title", baseSource: v1)
        let record = try XCTUnwrap(resolver.record(id: "s"))
        XCTAssertEqual(record.state, .current)
        XCTAssertEqual(record.request, "rename the title")
        XCTAssertEqual(record.base, LoomOverrideBase(flavour: "beta", build: "100", revision: 0, abi: abi, screen: ""))
        XCTAssertEqual(record.baseSource, LoomOverrideRecord.sha256(v1))
        XCTAssertEqual(LoomTextMerge.reverse(record.diff, appliedTo: mine(v1)), v1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: LoomScreenResolver.signatureURL(resolver.recordURL(id: "s")).path))
        XCTAssertTrue(try shown(resolver))

        try resolver.writeOverride(id: "s", source: mine(v1), request: "make the toggle bigger", baseSource: v1)
        XCTAssertEqual(resolver.record(id: "s")?.request, "rename the title\nmake the toggle bigger")
        XCTAssertEqual(resolver.record(id: "s")?.created, record.created)

        let url = resolver.recordURL(id: "s")
        var tampered = try record.encoded()
        tampered.append(32)
        try tampered.write(to: url)
        XCTAssertNil(resolver.record(id: "s"))
        XCTAssertFalse(try shown(resolver))
        try (mine(v1) + "\n").write(to: dir.appendingPathComponent("s.loom"), atomically: true, encoding: .utf8)
        XCTAssertFalse(try shown(resolver), "a copy that doesn't match its record is never shown")

        try resolver.writeOverride(id: "s", source: mine(v1), baseSource: v1)
        try FileManager.default.copyItem(at: dir.appendingPathComponent("s.loom"), to: dir.appendingPathComponent("t.loom"))
        try FileManager.default.copyItem(at: dir.appendingPathComponent("s.loom.sig"), to: dir.appendingPathComponent("t.loom.sig"))
        try FileManager.default.copyItem(at: url, to: resolver.recordURL(id: "t"))
        try FileManager.default.copyItem(at: LoomScreenResolver.signatureURL(url), to: LoomScreenResolver.signatureURL(resolver.recordURL(id: "t")))
        XCTAssertNil(resolver.record(id: "t"), "a record moved to another screen does not verify")

        try resolver.removeOverride(id: "s")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: LoomScreenResolver.signatureURL(url).path))
    }

    func testSignatureSidecarWithANonASCIICharacterIsRejected() {
        let sidecar = Data((String(repeating: "0", count: 62) + "é\n").utf8)
        XCTAssertNil(LoomOverrideSigner.decode(sidecar))
        XCTAssertEqual(LoomOverrideSigner { [key] in key }.verify(fileName: "s.loom", data: Data(), sidecar: sidecar), .mismatch)
    }

    func testWatcherMapsRecordFilesToTheirScreen() {
        XCTAssertEqual(LoomOverrideWatcher.screenId(ofFile: "main.split.loom.record"), "main.split")
        XCTAssertEqual(LoomOverrideWatcher.screenId(ofFile: "main.split.loom.record.sig"), "main.split")
        XCTAssertEqual(LoomOverrideWatcher.screenId(ofFile: "main.split.loom"), "main.split")
        XCTAssertNil(LoomOverrideWatcher.screenId(ofFile: "main.split.record"))
    }

    func testNeverShowsAChangeWhoseBaseChanged() throws {
        let dir = tempDir()
        let resolver = resolver(dir)
        try resolver.writeOverride(id: "s", source: mine(v1), baseSource: v1)
        XCTAssertTrue(try shown(resolver))
        build = "101"
        refreshVersioning()
        let origin = resolver.resolve(id: "s", bundled: try bundled()).1
        guard case let .rejectedOverride(_, why) = origin else { return XCTFail("a stale copy was shown") }
        XCTAssertTrue(why.contains("beta 100"), why)
        XCTAssertTrue(LoomScreenResolver.isOutdated(origin), "hosts switch to the new screen for an outdated copy")
        XCTAssertFalse(LoomScreenResolver.isOutdated(.rejectedOverride(URL(fileURLWithPath: "/x"), "signature does not match")))
        build = "100"
        refreshVersioning()
        served["s"] = String(repeating: "c", count: 64)
        revision = 7
        XCTAssertFalse(try shown(resolver), "a channel revision that changed the screen hides the stale copy")
        served["s"] = nil
        XCTAssertTrue(try shown(resolver), "a revision that didn't touch the screen keeps it")
        abi = String(repeating: "b", count: 64)
        refreshVersioning()
        XCTAssertFalse(try shown(resolver), "an ABI change hides the copy until it is checked again")
    }

    func testUnknownBaseIsHiddenAndQueued() throws {
        let dir = tempDir()
        let resolver = resolver(dir)
        let versioning = LoomScreenResolver.versioning
        LoomScreenResolver.versioning = nil
        try resolver.writeOverride(id: "s", source: mine(v1))
        LoomScreenResolver.versioning = versioning
        XCTAssertNil(resolver.record(id: "s"))
        guard case let .rejectedOverride(_, why) = resolver.resolve(id: "s", bundled: try bundled()).1 else { return XCTFail("an override without a record was shown") }
        XCTAssertTrue(why.contains("unknown"), why)
        let reconciler = reconciler(resolver)
        guard case .pending = reconciler.reconcile(id: "s") else { return XCTFail("an unknown base must queue a redo") }
        let record = try XCTUnwrap(resolver.record(id: "s"))
        XCTAssertEqual(record.state, .pending)
        XCTAssertNil(record.base)
        XCTAssertEqual(reconciler.pending().map { $0.id }, ["s"])
        XCTAssertFalse(try shown(resolver))
    }

    func testCleanMergeIsReapplied() throws {
        let dir = tempDir()
        let resolver = resolver(dir)
        try resolver.writeOverride(id: "s", source: mine(v1), request: "rename the title", baseSource: v1)
        let reconciler = reconciler(resolver)
        XCTAssertEqual(reconciler.reconcile(id: "s"), .current)
        XCTAssertTrue(reconciler.staleIDs().isEmpty)
        let v2 = v1.replacingOccurrences(of: "Text(\"five\")", with: "Text(\"five, fixed\")")
        bases["s"] = v2
        build = "101"
        refreshVersioning()
        XCTAssertFalse(try shown(resolver))
        XCTAssertEqual(reconciler.staleIDs(), ["s"])
        XCTAssertEqual(reconciler.reconcile(), ["s": .reapplied])
        XCTAssertTrue(reconciler.staleIDs().isEmpty)
        let merged = try XCTUnwrap(reconciler.previousSource(id: "s"))
        XCTAssertEqual(merged, mine(v2))
        let record = try XCTUnwrap(resolver.record(id: "s"))
        XCTAssertEqual(record.state, .reapplied)
        XCTAssertEqual(record.base?.build, "101")
        XCTAssertEqual(record.request, "rename the title")
        XCTAssertEqual(record.baseSource, LoomOverrideRecord.sha256(v2))
        XCTAssertTrue(try shown(resolver))
        XCTAssertEqual(reconciler.reconcile(id: "s"), .current)
    }

    func testUnchangedSourceFollowsABuildOrABIChange() throws {
        let dir = tempDir()
        let resolver = resolver(dir)
        try resolver.writeOverride(id: "s", source: mine(v1), baseSource: v1)
        abi = String(repeating: "d", count: 64)
        build = "102"
        refreshVersioning()
        let reconciler = reconciler(resolver)
        XCTAssertEqual(reconciler.reconcile(id: "s"), .reapplied)
        XCTAssertEqual(resolver.record(id: "s")?.base?.abi, abi)
        XCTAssertTrue(try shown(resolver))
    }

    func testABIChangeThatBreaksTheChangeQueuesARedo() throws {
        let dir = tempDir()
        let resolver = resolver(dir)
        let ours = v1.replacingOccurrences(of: "Text(\"title\")", with: "Text(\"title \\(on)\")")
        try resolver.writeOverride(id: "s", source: ours, baseSource: v1)
        let v2 = v1.replacingOccurrences(of: "state on = false", with: "state on = false\nstate count = 0")
        bases["s"] = v2
        abi = String(repeating: "e", count: 64)
        refreshVersioning()
        let reconciler = reconciler(resolver)
        XCTAssertEqual(reconciler.reconcile(id: "s"), .reapplied, "a new state slot merges cleanly")
        XCTAssertTrue(reconciler.previousSource(id: "s")?.contains("state count = 0") == true)

        bases["s"] = v2.replacingOccurrences(of: "state on = false", with: "state enabled = false").replacingOccurrences(of: "Toggle(value: on)", with: "Toggle(value: enabled)")
        abi = String(repeating: "f", count: 64)
        refreshVersioning()
        guard case let .pending(reason) = reconciler.reconcile(id: "s") else { return XCTFail("a merge that no longer compiles must not be shown") }
        XCTAssertTrue(reason.contains("fails the checks"), reason)
        XCTAssertFalse(try shown(resolver))
    }

    func testConflictQueuesARedoAndTheRedoCompletesIt() throws {
        let dir = tempDir()
        let resolver = resolver(dir)
        try resolver.writeOverride(id: "s", source: mine(v1), request: "rename the title", baseSource: v1)
        let v2 = v1.replacingOccurrences(of: "Text(\"title\")", with: "Text(\"Title\")")
        bases["s"] = v2
        build = "101"
        refreshVersioning()
        let reconciler = reconciler(resolver)
        guard case let .pending(reason) = reconciler.reconcile(id: "s") else { return XCTFail("a conflict must queue a redo") }
        XCTAssertTrue(reason.contains("conflicts"), reason)
        XCTAssertFalse(try shown(resolver))
        XCTAssertEqual(reconciler.reconcile(id: "s"), .pending(reason))
        let queued = reconciler.pending()
        XCTAssertEqual(queued.map { $0.id }, ["s"])
        XCTAssertEqual(queued.first?.request, "rename the title")
        XCTAssertEqual(queued.first?.base?.build, "100")

        reconciler.markRedoRequested(id: "s")
        XCTAssertEqual(resolver.record(id: "s")?.attempts, 1)
        XCTAssertNotNil(resolver.record(id: "s")?.redoRequested)

        try reconciler.markFailed(id: "s", reason: "could not find the title")
        XCTAssertEqual(resolver.record(id: "s")?.state, .failed)
        XCTAssertEqual(reconciler.reconcile(id: "s"), .failed("could not find the title"))
        XCTAssertTrue(reconciler.pending().isEmpty)
        try reconciler.retry(id: "s")
        XCTAssertEqual(reconciler.pending().map { $0.id }, ["s"])

        let redone = v2.replacingOccurrences(of: "Text(\"Title\")", with: "Text(\"my title\")")
        try resolver.writeOverride(id: "s", source: redone, request: "rename the title", baseSource: v2)
        let record = try XCTUnwrap(resolver.record(id: "s"))
        XCTAssertEqual(record.state, .current)
        XCTAssertEqual(record.attempts, 0)
        XCTAssertEqual(record.request, "rename the title")
        XCTAssertEqual(record.base?.build, "101")
        XCTAssertTrue(try shown(resolver))
        XCTAssertTrue(reconciler.pending().isEmpty)
    }

    func testMissingNewSourceKeepsTheNewScreen() throws {
        let dir = tempDir()
        let resolver = resolver(dir)
        try resolver.writeOverride(id: "s", source: mine(v1), baseSource: v1)
        served["s"] = String(repeating: "9", count: 64)
        revision = 12
        bases["s"] = nil
        let reconciler = reconciler(resolver)
        guard case let .pending(reason) = reconciler.reconcile(id: "s") else { return XCTFail() }
        XCTAssertTrue(reason.contains("not available"), reason)
        XCTAssertFalse(try shown(resolver))
        served["s"] = nil
        bases["s"] = v1
        XCTAssertEqual(reconciler.reconcile(id: "s"), .reapplied, "when the old screen returns, the change comes back")
        XCTAssertTrue(try shown(resolver))
    }

    func testLockedScreensStayLocked() throws {
        let dir = tempDir()
        let resolver = resolver(dir)
        bases["auth.phone"] = v1
        try resolver.writeOverride(id: "auth.phone", source: mine(v1), baseSource: v1)
        LoomScreenResolver.lockedScreen = { $0.hasPrefix("auth.") }
        build = "101"
        refreshVersioning()
        let reconciler = reconciler(resolver)
        XCTAssertEqual(reconciler.reconcile(id: "auth.phone"), .skipped("locked screen"))
        XCTAssertEqual(resolver.resolve(id: "auth.phone", bundled: try bundled("auth.phone")).1, .bundled)
    }

    func testAgentWriteReloadsWithBaselineImportsAndHonoursSignedSibling() throws {
        let dir = tempDir()
        let screens = tempDir()
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: screens)
        }
        let base = screens.appendingPathComponent("s.loom")
        let part = "import \"./label.loom\"\ncomponent Row { Text(label) }"
        let label = "let label = \"Baseline\""
        let source = "import \"./parts.loom\"\nstate count = 0\nRow()"
        try source.write(to: base, atomically: true, encoding: .utf8)
        try part.write(to: screens.appendingPathComponent("parts.loom"), atomically: true, encoding: .utf8)
        try label.write(to: screens.appendingPathComponent("label.loom"), atomically: true, encoding: .utf8)
        func host() -> LoomDirectoryHost {
            LoomDirectoryHost(bundled: { ["s": base] }, overrides: dir, renderDirectory: dir, prelude: nil,
                              context: { LoomUIContext(theme: .light, localize: { $0 }) },
                              signer: LoomOverrideSigner { [key] in key }, requireSignatures: true)
        }
        let edited = source.replacingOccurrences(of: "count = 0", with: "count = 1")
        let written = LoomAgentTools(host: host()).call("loom_write_screen", ["id": "s", "source": edited])
        XCTAssertEqual(written["ok"] as? Bool, true, "\(written)")
        let fresh = host()
        let bundled = try XCTUnwrap(fresh.bundledDocument(of: "s"))
        let origin = LoomScreenOrigin.override(dir.appendingPathComponent("s.loom"))
        XCTAssertEqual(fresh.resolver.resolve(id: "s", bundled: bundled).1, origin)
        let sibling = dir.appendingPathComponent("label.loom")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sibling.path))
        let custom = Data("let label = \"Custom\"".utf8)
        try custom.write(to: sibling)
        guard case .rejectedOverride = fresh.resolver.resolve(id: "s", bundled: bundled).1 else {
            return XCTFail("an unsigned override module must fail validation")
        }
        let signature = try XCTUnwrap(fresh.resolver.signer?.signature(fileName: "label.loom", data: custom))
        try LoomOverrideSigner.encode(signature).write(to: LoomScreenResolver.signatureURL(sibling))
        let result = fresh.resolver.resolve(id: "s", bundled: bundled)
        XCTAssertEqual(result.1, origin)
        XCTAssertTrue(result.0.encoded().range(of: Data("Custom".utf8)) != nil)
    }

    func testLargeOverrideRecordsAndMergesAcrossBuildAndRevision() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let resolver = resolver(dir)
        let padding = (0 ..< 2200).map { "// original line \($0)" }.joined(separator: "\n")
        let base = v1 + "\n" + padding
        let ours = base.replacingOccurrences(of: "// original line", with: "// customized line")
        try resolver.writeOverride(id: "s", source: ours, baseSource: base)
        let record = try XCTUnwrap(resolver.record(id: "s"))
        XCTAssertFalse(record.diff.isEmpty)
        XCTAssertEqual(LoomTextMerge.reverse(record.diff, appliedTo: ours).map(LoomOverrideRecord.sha256), LoomOverrideRecord.sha256(base))
        build = "101"
        revision = 2
        served["s"] = "new-screen"
        bases["s"] = mine(base)
        refreshVersioning()
        XCTAssertEqual(reconciler(resolver).reconcile(id: "s"), .reapplied)
        XCTAssertEqual(resolver.activeOverrideSource(id: "s").map(LoomOverrideRecord.sha256), LoomOverrideRecord.sha256(mine(ours)))
    }

    func testLargeEscapedDiffRoundTripsWithinTheSignedRecordLimit() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let resolver = resolver(dir)
        let base = "//" + String(repeating: "\"", count: 850_000) + "\nText(\"old\")"
        let ours = "//" + String(repeating: "\\", count: 850_000) + "\nText(\"old\")"
        try resolver.writeOverride(id: "s", source: ours, baseSource: base)
        let record = try XCTUnwrap(resolver.record(id: "s"))
        XCTAssertEqual(LoomTextMerge.reverse(record.diff, appliedTo: ours).map(LoomOverrideRecord.sha256), LoomOverrideRecord.sha256(base))
    }

    func testLegacyPendingRecordRecoversWhenNewBuildHasTheSameBaseSource() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let resolver = resolver(dir)
        try resolver.writeOverride(id: "s", source: mine(v1), baseSource: v1)
        var record = try XCTUnwrap(resolver.record(id: "s"))
        record.diff = ""
        record.state = .pending
        try resolver.writeRecord(record)
        build = "101"
        refreshVersioning()
        XCTAssertEqual(reconciler(resolver).reconcile(id: "s"), .reapplied)
        XCTAssertEqual(resolver.activeOverrideSource(id: "s"), mine(v1))
        XCTAssertFalse(try XCTUnwrap(resolver.record(id: "s")).diff.isEmpty)
    }

    func testAgentToolsRecordTheRequestAndReportVersions() throws {
        let dir = tempDir()
        let screens = tempDir()
        let base = screens.appendingPathComponent("s.loom")
        try v1.write(to: base, atomically: true, encoding: .utf8)
        let host = LoomDirectoryHost(bundled: { ["s": base] }, overrides: dir, renderDirectory: tempDir(), prelude: nil,
                                     context: { LoomUIContext(theme: .light, localize: { $0 }) }, signer: LoomOverrideSigner { [key] in key }, requireSignatures: true)
        let tools = LoomAgentTools(host: host)
        let written = tools.call("loom_write_screen", ["id": "s", "source": mine(v1), "request": "rename the title"])
        XCTAssertEqual(written["version"] as? Int, 1, "\(written)")
        let report = tools.call("loom_version", [:])
        XCTAssertEqual(report["flavour"] as? String, "beta")
        XCTAssertEqual(report["build"] as? String, "100")
        let changes = try XCTUnwrap(report["changes"] as? [[String: Any]])
        XCTAssertEqual(changes.first?["state"] as? String, "current")
        XCTAssertEqual(changes.first?["request"] as? String, "rename the title")
        XCTAssertEqual(changes.first?["shown"] as? Bool, true)
        XCTAssertEqual(tools.call("loom_read_screen", ["id": "s"])["source"] as? String, mine(v1))

        let v2 = v1.replacingOccurrences(of: "Text(\"title\")", with: "Text(\"Title\")")
        try v2.write(to: base, atomically: true, encoding: .utf8)
        build = "101"
        refreshVersioning()
        XCTAssertEqual(tools.call("loom_read_screen", ["id": "s"])["source"] as? String, v2, "a stale change is not what the agent reads")
        guard case .pending = host.reconciler.reconcile(id: "s") else { return XCTFail() }
        XCTAssertEqual(host.screens().first?.origin, "bundled, change waiting to be redone")
        let pending = try XCTUnwrap(tools.call("loom_pending_changes", [:])["changes"] as? [[String: Any]])
        XCTAssertEqual(pending.first?["id"] as? String, "s")
        XCTAssertEqual(pending.first?["request"] as? String, "rename the title")
        XCTAssertTrue((pending.first?["diff"] as? String)?.contains("+    Text(\"my title\")") == true)
        let failed = try XCTUnwrap(tools.call("loom_pending_changes", ["failed": "s", "reason": "no title"])["changes"] as? [[String: Any]])
        XCTAssertEqual(failed.first?["state"] as? String, "failed")
    }
}

final class TextMergeTests: XCTestCase {
    func testDiffRoundTripsOnRandomEdits() {
        var generator = OverrideMergeRandom(seed: 42)
        let words = ["a", "b", "c", "d", "", "    x", "Text(\"y\")", "}"]
        for _ in 0 ..< 300 {
            let count = Int(generator.next() % 40)
            var old = (0 ..< count).map { _ in words[Int(generator.next() % UInt64(words.count))] }
            var new = old
            for _ in 0 ..< Int(generator.next() % 6) {
                let operation = generator.next() % 3
                let index = new.isEmpty ? 0 : Int(generator.next() % UInt64(new.count))
                switch operation {
                case 0: new.insert(words[Int(generator.next() % UInt64(words.count))], at: min(index, new.count))
                case 1: if !new.isEmpty { new.remove(at: index) }
                default: if !new.isEmpty { new[index] = words[Int(generator.next() % UInt64(words.count))] }
                }
            }
            if generator.next() % 2 == 0 { old.append("") }
            let a = old.joined(separator: "\n")
            let b = new.joined(separator: "\n")
            guard let diff = LoomTextMerge.unifiedDiff(from: a, to: b, name: "x.loom") else { return XCTFail("no diff") }
            XCTAssertEqual(LoomTextMerge.reverse(diff, appliedTo: b), a, diff)
            XCTAssertEqual(LoomTextMerge.merge(base: a, ours: b, theirs: a), .merged(b))
            XCTAssertEqual(LoomTextMerge.merge(base: a, ours: a, theirs: b), .merged(b))
            XCTAssertEqual(LoomTextMerge.merge(base: a, ours: b, theirs: b), .merged(b))
        }
    }

    func testMergeKeepsBothSidesOrReportsAConflict() {
        let base = (1 ... 20).map { "line \($0)" }.joined(separator: "\n")
        let ours = base.replacingOccurrences(of: "line 3\n", with: "line three\n")
        let theirs = base.replacingOccurrences(of: "line 15\n", with: "line fifteen\nline 15b\n")
        let expected = ours.replacingOccurrences(of: "line 15\n", with: "line fifteen\nline 15b\n")
        XCTAssertEqual(LoomTextMerge.merge(base: base, ours: ours, theirs: theirs), .merged(expected))
        let clash = base.replacingOccurrences(of: "line 3\n", with: "line III\n")
        XCTAssertEqual(LoomTextMerge.merge(base: base, ours: ours, theirs: clash), .conflict(1))
        let adjacent = base.replacingOccurrences(of: "line 4\n", with: "line four\n")
        XCTAssertEqual(LoomTextMerge.merge(base: base, ours: ours, theirs: adjacent), .conflict(1), "touching changes are a conflict, like git")
    }

    func testReverseRefusesADiffForAnotherText() {
        let diff = LoomTextMerge.unifiedDiff(from: "a\nb\nc", to: "a\nB\nc", name: "x")!
        XCTAssertNil(LoomTextMerge.reverse(diff, appliedTo: "a\nC\nc"))
        XCTAssertNil(LoomTextMerge.reverse("@@ -1,2 +1,1 @@\n x\n", appliedTo: "x"))
    }

    func testLargeRewritesAreTooDifferent() {
        let a = (0 ..< 3000).map { "a\($0)" }.joined(separator: "\n")
        let b = (0 ..< 3000).map { "b\($0)" }.joined(separator: "\n")
        XCTAssertEqual(LoomTextMerge.merge(base: a, ours: b, theirs: a.replacingOccurrences(of: "a1\n", with: "x\n")), .tooDifferent)
    }
}

private struct OverrideMergeRandom {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
