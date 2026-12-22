import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI
@testable import LoomTools

final class ModuleOverrideTests: XCTestCase {
    let key = Data((0..<32).map { UInt8($0 &* 5 &+ 1) })
    let abi = String(repeating: "c", count: 64)

    let home = """
    import "./list.loom"
    state rows = ["Durov", "Telegram"]
    VStack {
        Text("News")
        for row in rows {
            FeedRow(name: row)
        }
    }
    """

    let list = """
    import "./post.loom"
    component FeedRow(name) {
        VStack {
            PostHeader(name: name)
            Text("body")
        }
    }
    """

    let post = """
    component PostHeader(name) {
        HStack {
            Text("AVATAR")
            Text(name)
        }
    }
    """

    let vault = """
    meta sensitive = true
    import "./vault.parts.loom"
    VStack {
        VaultRow()
    }
    """

    let vaultParts = """
    component VaultRow() {
        Text("secret")
    }
    """

    let locked = """
    import "./locked.parts.loom"
    VStack {
        LockedRow()
    }
    """

    let lockedParts = """
    component LockedRow() {
        Text("passcode")
    }
    """

    override func setUp() {
        super.setUp()
        LoomCompilation.useInProcessCompiler()
        LoomScreenResolver.lockedScreen = { $0 == "locked" }
        LoomScreenResolver.versioning = LoomOverrideVersioning(flavour: "beta", build: "100", abi: abi)
    }

    override func tearDown() {
        LoomScreenResolver.sources = nil
        LoomScreenResolver.lockedScreen = nil
        LoomScreenResolver.versioning = nil
        super.tearDown()
    }

    func makeHost() throws -> LoomDirectoryHost {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("loom-modules-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("NewsUI/Loom")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = ["news.home": home, "news.list": list, "news.post": post, "vault": vault, "vault.parts": vaultParts, "locked": locked, "locked.parts": lockedParts]
        var all: [String: URL] = [:]
        for (id, text) in files {
            let url = folder.appendingPathComponent(id + ".loom")
            try text.replacingOccurrences(of: "./list.loom", with: "./news.list.loom").replacingOccurrences(of: "./post.loom", with: "./news.post.loom")
                .write(to: url, atomically: true, encoding: .utf8)
            all[id] = url
        }
        let screens = all.filter { ["news.home", "vault", "locked"].contains($0.key) }
        let catalog = LoomSourceCatalog()
        catalog.update(screens: screens)
        LoomScreenResolver.sources = catalog
        return LoomDirectoryHost(bundled: { all }, overrides: root.appendingPathComponent("overrides"), renderDirectory: root.appendingPathComponent("renders"), prelude: nil,
                                 context: { LoomUIContext(theme: .light, localize: { $0 }) }, signer: LoomOverrideSigner { [key] in key }, requireSignatures: true)
    }

    func testAnUnavailableSourceIsReadAgainOnceItArrives() throws {
        _ = try makeHost()
        let url = try XCTUnwrap(LoomScreenResolver.sources?.url(of: "vault"))
        let catalog = LoomSourceCatalog()
        var ready = false
        catalog.update(screens: ["vault": url], validate: { _, _ in if !ready { throw LoomOverrideError("not yet") } })
        XCTAssertEqual(catalog.closure(of: "vault"), [])
        XCTAssertEqual(catalog.importers(of: "vault.parts"), [])
        XCTAssertNil(catalog.lockReason(of: "vault.parts"))
        ready = true
        XCTAssertEqual(catalog.closure(of: "vault"), ["vault.parts"])
        XCTAssertEqual(catalog.importers(of: "vault.parts"), ["vault"])
        XCTAssertNotNil(catalog.lockReason(of: "vault.parts"))
    }

    func shown(_ host: LoomDirectoryHost, _ id: String = "news.home") throws -> (document: Document, origin: LoomScreenOrigin, bundled: Document) {
        let bundled = try XCTUnwrap(host.bundledDocument(of: id))
        let (document, origin) = host.resolver.resolve(id: id, bundled: bundled)
        return (document, origin, bundled)
    }

    func edit(_ tools: LoomAgentTools, _ id: String, _ old: String, _ new: String) -> [String: Any] {
        tools.call("loom_edit_screen", ["id": id, "edits": [["old": old, "new": new]], "request": "remove the avatar"])
    }

    func testSourcesWithCRLFLineEndingsKeepTheirImportsAndSensitivity() {
        XCTAssertEqual(LoomSourceCatalog.localImports(in: "import \"./a.loom\"\r\nimport \"./b.loom\"\r\nText(\"x\")"), ["a", "b"])
        XCTAssertEqual(LoomSourceCatalog.localImports(in: "state x = 1\r\nimport \"./a.loom\""), ["a"])
        XCTAssertTrue(LoomSourceCatalog.isSensitive("import \"./a.loom\"\r\nmeta sensitive = true\r\nText(\"x\")"))
    }

    func testTheCatalogFindsModulesAndTheirImporters() throws {
        _ = try makeHost()
        let catalog = try XCTUnwrap(LoomScreenResolver.sources)
        XCTAssertEqual(catalog.moduleIDs, ["locked.parts", "news.list", "news.post", "vault.parts"])
        XCTAssertEqual(catalog.closure(of: "news.home"), ["news.list", "news.post"])
        XCTAssertEqual(catalog.importers(of: "news.post"), ["news.home"])
        XCTAssertEqual(LoomScreenResolver.moduleDependents(["news.post"], among: ["news.home", "vault"]), ["news.home"])
        XCTAssertEqual(LoomScreenResolver.moduleDependents(["news.home"], among: ["news.home", "vault"]), [])
        XCTAssertEqual(LoomSourceCatalog.localImports(in: "import parts from \"./parts.loom\"\nimport \"./a.loom\"\nimport ui\nimport \"./x/y.loom\"\nText(\"import \\\"./no.loom\\\"\")"), ["parts", "a"])
    }

    func testAnOverrideOfAScreenThatImportsABundledModuleCompiles() throws {
        let host = try makeHost()
        let tools = LoomAgentTools(host: host)
        let result = edit(tools, "news.home", "Text(\"News\")", "Text(\"Feed\")")
        XCTAssertNil(result["errors"], "\(result)")
        XCTAssertEqual(result["version"] as? Int, 1, "\(result)")
        let shown = try shown(host)
        guard case .override = shown.origin else { return XCTFail("\(shown.origin)") }
        XCTAssertNotEqual(shown.document, shown.bundled)
    }

    func testAModuleOverrideChangesTheImportingScreenAndUndoRestoresIt() throws {
        let host = try makeHost()
        let tools = LoomAgentTools(host: host)
        let listed = (tools.call("loom_list_screens", [:])["screens"] as? [[String: Any]]) ?? []
        let entry = try XCTUnwrap(listed.first { $0["id"] as? String == "news.post" })
        XCTAssertEqual(entry["kind"] as? String, "module")
        XCTAssertEqual(entry["importers"] as? [String], ["news.home"])
        XCTAssertNil(listed.first { $0["id"] as? String == "news.home" }?["kind"])
        let read = tools.call("loom_read_screen", ["id": "news.post"])
        XCTAssertEqual(read["kind"] as? String, "module")
        XCTAssertTrue((read["source"] as? String ?? "").contains("Text(\"AVATAR\")"))

        let before = try shown(host)
        XCTAssertEqual(before.origin, .bundled)
        let result = edit(tools, "news.post", "Text(\"AVATAR\")\n", "")
        XCTAssertNil(result["errors"], "\(result)")
        XCTAssertEqual(result["version"] as? Int, 1, "\(result)")
        XCTAssertEqual(result["canUndo"] as? Bool, true)
        let changed = try shown(host)
        guard case let .override(url) = changed.origin else { return XCTFail("\(changed.origin)") }
        XCTAssertEqual(url.lastPathComponent, "news.post.loom")
        XCTAssertNotEqual(changed.document, changed.bundled)
        let expected = try LoomCompilation.document(home.replacingOccurrences(of: "./list.loom", with: "./news.list.loom"), prelude: nil, libraries: nil, trust: .user, modules: { path, _ in
            let id = String(path.dropFirst(2).dropLast(5))
            let text = id == "news.post" ? self.post.replacingOccurrences(of: "Text(\"AVATAR\")\n", with: "") : self.list.replacingOccurrences(of: "./post.loom", with: "./news.post.loom")
            return LoomModuleSource(id: "/expected/" + id, text: text)
        }, sourceID: "/expected/news.home.loom")
        XCTAssertEqual(changed.document.nodes.count, expected.nodes.count, "the screen shows the edited module")

        let undone = tools.call("loom_undo", ["id": "news.post"])
        XCTAssertEqual(undone["version"] as? Int, 0, "\(undone)")
        let restored = try shown(host)
        XCTAssertEqual(restored.origin, .bundled)
        XCTAssertEqual(restored.document, restored.bundled)

        let redone = tools.call("loom_redo", ["id": "news.post"])
        XCTAssertEqual(redone["version"] as? Int, 1, "\(redone)")
        guard case .override = try shown(host).origin else { return XCTFail("redo shows the change again") }
        _ = tools.call("loom_goto", ["id": "news.post", "version": 0])
        XCTAssertEqual(try shown(host).origin, .bundled)
    }

    func testOverrideImportsUseActiveCatalogModulesAndRecoverTheCurrentBaseline() throws {
        let host = try makeHost()
        let resolver = host.resolver
        let baseline = "component PostHeader(name) { Text(name) }"
        LoomScreenResolver.versioning?.baselineModules = { _ in
            { _, _ in LoomModuleSource(id: "news.post.loom", text: baseline) }
        }
        let custom = "component PostHeader(name) { Text(\"Custom\") }"
        try resolver.writeOverride(id: "news.post", source: custom, baseSource: baseline)

        func importedText() throws -> String {
            let modules = try XCTUnwrap(resolver.overrideModuleResolver(for: "news.home"))
            return try modules("./news.post.loom", nil).text
        }

        XCTAssertEqual(try importedText(), custom)
        var record = try XCTUnwrap(resolver.record(id: "news.post"))
        record.state = .pending
        try resolver.writeRecord(record)
        XCTAssertEqual(try importedText(), baseline)
        let url = try XCTUnwrap(resolver.overrideURL(id: "news.post"))
        try FileManager.default.removeItem(at: LoomScreenResolver.signatureURL(url))
        XCTAssertThrowsError(try importedText())
    }

    func testAnUpdatedBundledModuleReachesAScreenWithAnotherModuleChanged() throws {
        let host = try makeHost()
        var resolver = host.resolver
        resolver.cache = LoomOverrideCompileCache()
        let result = edit(LoomAgentTools(host: host), "news.post", "Text(\"AVATAR\")\n", "")
        XCTAssertNil(result["errors"], "\(result)")
        let bundled = try XCTUnwrap(host.bundledDocument(of: "news.home"))
        let before = resolver.resolve(id: "news.home", bundled: bundled)
        let url = try XCTUnwrap(LoomScreenResolver.sources?.url(of: "news.list"))
        try list.replacingOccurrences(of: "./post.loom", with: "./news.post.loom")
            .replacingOccurrences(of: "Text(\"body\")", with: "Text(\"body\")\nText(\"footer\")")
            .write(to: url, atomically: true, encoding: .utf8)
        let after = resolver.resolve(id: "news.home", bundled: bundled)
        XCTAssertEqual(after.1, before.1)
        XCTAssertGreaterThan(after.0.nodes.count, before.0.nodes.count)
    }

    func testAModuleEditThatBreaksAnImporterIsRefused() throws {
        let host = try makeHost()
        let tools = LoomAgentTools(host: host)
        let result = edit(tools, "news.post", "component PostHeader(name)", "component Header(name)")
        let errors = try XCTUnwrap(result["errors"] as? [[String: Any]], "\(result)")
        XCTAssertTrue((errors.first?["message"] as? String ?? "").contains("news.home"), "\(errors)")
        XCTAssertEqual(try shown(host).origin, .bundled)
    }

    func testModulesInheritTheLockOfTheirScreens() throws {
        let host = try makeHost()
        let tools = LoomAgentTools(host: host)
        let lockedEdit = edit(tools, "locked.parts", "Text(\"passcode\")", "Text(\"pin\")")
        XCTAssertTrue("\(lockedEdit)".contains("locked"), "\(lockedEdit)")
        XCTAssertNil(lockedEdit["version"])
        let sensitiveEdit = edit(tools, "vault.parts", "Text(\"secret\")", "Text(\"open\")")
        XCTAssertTrue("\(sensitiveEdit)".contains("sensitive"), "\(sensitiveEdit)")
        XCTAssertNil(sensitiveEdit["version"])
        XCTAssertTrue(host.resolver.isLocked("locked.parts"))
        XCTAssertFalse(host.resolver.isLocked("news.post"))
        XCTAssertThrowsError(try host.resolver.writeOverride(id: "locked.parts", source: lockedParts))
    }

    func testAModuleChangeIsReappliedAfterAnAppUpdate() throws {
        let host = try makeHost()
        let tools = LoomAgentTools(host: host)
        let result = edit(tools, "news.post", "Text(\"AVATAR\")\n", "")
        XCTAssertEqual(result["version"] as? Int, 1, "\(result)")
        let url = try XCTUnwrap(LoomScreenResolver.sources?.url(of: "news.post"))
        try (post + "\ncomponent PostFooter() {\n    Text(\"footer\")\n}\n").write(to: url, atomically: true, encoding: .utf8)
        LoomScreenResolver.versioning = LoomOverrideVersioning(flavour: "beta", build: "101", abi: abi)
        XCTAssertEqual(try shown(host).origin, .bundled, "an outdated module change is not shown")
        XCTAssertEqual(host.reconciler.reconcile(id: "news.post"), .reapplied)
        guard case .override = try shown(host).origin else { return XCTFail("the reapplied module change is shown") }
        let merged = try XCTUnwrap(host.source(of: "news.post"))
        XCTAssertFalse(merged.contains("AVATAR"))
        XCTAssertTrue(merged.contains("PostFooter"))
    }
}
