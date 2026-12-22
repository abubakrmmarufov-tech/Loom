import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI
@testable import LoomTools

final class UserPreludeTests: XCTestCase {
    final class Counter {
        private let lock = NSLock()
        private var main = 0
        private var background = 0
        func record() {
            lock.lock()
            if Thread.isMainThread { main += 1 } else { background += 1 }
            lock.unlock()
        }
        var counts: (main: Int, background: Int) {
            lock.lock()
            defer { lock.unlock() }
            return (main, background)
        }
    }

    let key = Data((0..<32).map { UInt8(truncatingIfNeeded: $0 &* 11 &+ 5) })
    let prelude = """
    let pageInset = 20
    let rowInset = 14
    component Inset() { VStack(spacing: 0) { content }.padding(h: pageInset) }
    """
    var sources: [String: String] = [:]
    var servedSources: [String: String] = [:]
    var served: [String: String] = [:]
    var unavailable = false
    var providerCalls = 0
    var directory: URL!
    var cacheDirectory: URL!
    var savedCompile: ((String, String?, LoomLibraries?, LoomTrust) throws -> (document: Document, sourceMap: [Int32: Range<Int>]))!
    var savedCompileWithModules: ((String, String?, LoomLibraries?, LoomTrust, LoomModuleResolver?, String?) throws -> (document: Document, sourceMap: [Int32: Range<Int>]))?
    let counter = Counter()

    override func setUp() {
        super.setUp()
        sources = [
            "settings.main": "state on = false\nText(pageInset)",
            "settings.rows": "state query = \"\"\nInset { Text(rowInset) }",
            "settings.locked": "Text(pageInset)",
            "pay.sheet": "meta sensitive = true\nText(pageInset)",
            "player": "import host\nstate on = false\nText(pageInset).onTap { host.logout() }",
        ]
        servedSources = sources
        served = [:]
        unavailable = false
        providerCalls = 0
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("loom-user-prelude-\(UUID().uuidString)")
        directory = root.appendingPathComponent("overrides")
        cacheDirectory = root.appendingPathComponent("cache")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        savedCompile = LoomCompilation.compile
        savedCompileWithModules = LoomCompilation.compileWithModules
        let counter = self.counter
        LoomCompilation.compile = { source, prelude, libraries, trust in
            counter.record()
            return try LoomCompilation.inProcess(source, prelude: prelude, libraries: libraries, trust: trust)
        }
        LoomCompilation.compileWithModules = { source, prelude, libraries, trust, modules, sourceID in
            counter.record()
            return try LoomCompilation.inProcess(source, prelude: prelude, libraries: libraries, trust: trust, modules: modules, sourceID: sourceID)
        }
        LoomScreenResolver.lockedScreen = { $0 == "settings.locked" }
    }

    override func tearDown() {
        LoomOverrideWatcher.shared(directory).stop()
        LoomCompilation.compile = savedCompile
        LoomCompilation.compileWithModules = savedCompileWithModules
        LoomScreenResolver.lockedScreen = nil
        try? FileManager.default.removeItem(at: directory.deletingLastPathComponent())
        super.tearDown()
    }

    func resolver(_ store: LoomUserPrelude? = nil) -> LoomScreenResolver {
        var resolver = LoomScreenResolver(directory: directory, prelude: prelude, signer: LoomOverrideSigner { [key] in key }, requireSignatures: true)
        resolver.libraries = OverrideAccessTests.libraries()
        resolver.grantsAppAccess = true
        resolver.userPrelude = store
        return resolver
    }

    func bundled(_ id: String) throws -> Document {
        try LoomCompiler.compile(servedSources[id] ?? "Text(\"missing\")", prelude: prelude, libraries: OverrideAccessTests.libraries(), trust: .app)
    }

    func screens() -> [LoomUserPrelude.Screen]? {
        providerCalls += 1
        guard !unavailable else { return nil }
        return sources.keys.sorted().map { id in
            LoomUserPrelude.Screen(id: id, servedKey: served[id] ?? "", source: { [weak self] in self?.sources[id].map { Data($0.utf8) } })
        }
    }

    func install(_ store: LoomUserPrelude, abi: String = "abi-1", cache: Bool = true) -> LoomScreenResolver {
        let resolver = resolver(store)
        let folder: URL? = cache ? cacheDirectory : nil
        store.install(resolver: resolver, abi: abi, cacheDirectory: folder, servedKey: { [weak self] in self?.served[$0] ?? "" }, screens: { [weak self] completion in completion(self?.screens()) })
        XCTAssertTrue(store.waitUntilIdle())
        return resolver
    }

    func text(_ document: Document) -> String? {
        var found: String?
        LoomRuntime(document: document).root.forEachDescendant { if found == nil, $0.kind == .text { found = $0.style.text } }
        return found ?? LoomRuntime(document: document).root.style.text
    }

    func writeComponents(_ source: String) throws {
        try resolver().writeComponents(source)
    }

    func testAChangedModuleReplacesTheDecodedScreen() throws {
        try writeComponents("let pageInset = 30")
        let folder = directory.deletingLastPathComponent().appendingPathComponent("served")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let module = folder.appendingPathComponent("row.loom")
        try "component FeedRow() { Text(\"Old\") }".write(to: module, atomically: true, encoding: .utf8)
        let screen = "import \"./row.loom\"\nVStack {\n    FeedRow()\n    Text(pageInset)\n}"
        let sourceID = folder.standardizedFileURL.resolvingSymlinksInPath().appendingPathComponent("news.home.loom").path
        let modules = LoomModules.fileResolver(root: folder)
        let store = LoomUserPrelude()
        let resolver = resolver(store)
        let cache: URL = cacheDirectory
        store.install(resolver: resolver, abi: "abi-1", cacheDirectory: cache, servedKey: { _ in "" }, screens: { completion in
            completion([LoomUserPrelude.Screen(id: "news.home", sourceID: sourceID, modules: modules, source: { Data(screen.utf8) })])
        })
        XCTAssertTrue(store.waitUntilIdle())
        let bundled = try LoomCompilation.document(screen, prelude: prelude, libraries: OverrideAccessTests.libraries(), trust: .app, modules: modules, sourceID: sourceID)
        XCTAssertEqual(text(resolver.resolve(id: "news.home", bundled: bundled).0), "Old")

        try "component FeedRow() { Text(\"New\") }".write(to: module, atomically: true, encoding: .utf8)
        store.refresh()
        XCTAssertTrue(store.waitUntilIdle())
        XCTAssertEqual(text(resolver.resolve(id: "news.home", bundled: bundled).0), "New")
    }

    func testWithoutComponentsNothingIsReadOrCompiledAndResolveIsUnchanged() throws {
        let store = LoomUserPrelude()
        let resolver = install(store)
        store.refresh()
        XCTAssertTrue(store.waitUntilIdle())
        XCTAssertFalse(store.isActive)
        XCTAssertEqual(providerCalls, 0, "no screen source is read without a user prelude")
        XCTAssertEqual(store.sourceRequests, 0)
        XCTAssertEqual(store.compiles, 0)
        XCTAssertEqual(counter.counts.main + counter.counts.background, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cacheDirectory.path), "nothing is written to the cache")
        var evaluated = 0
        let lazy = LoomUserPrelude()
        lazy.install(resolver: self.resolver(lazy), abi: { evaluated += 1; return "abi" }(), cacheDirectory: { evaluated += 1; return nil }(), servedKey: { _ in "" }, screens: { _ in evaluated += 1 })
        XCTAssertTrue(lazy.waitUntilIdle())
        XCTAssertEqual(evaluated, 0, "the host's ABI, cache folder and screen list are never asked for")
        for id in ["settings.main", "settings.rows", "player"] {
            let bundled = try bundled(id)
            let (document, origin) = resolver.resolve(id: id, bundled: bundled)
            XCTAssertEqual(origin, .bundled)
            XCTAssertEqual(document, bundled)
            XCTAssertEqual(store.status(id: id), .inactive)
        }
        let plain = self.resolver()
        let bundled = try bundled("settings.main")
        XCTAssertEqual(resolver.resolve(id: "settings.main", bundled: bundled).0, plain.resolve(id: "settings.main", bundled: bundled).0)
    }

    func testSkinPreludeExcludesLockedAndSensitiveDocumentsFromCache() throws {
        let store = LoomUserPrelude()
        let skin = LoomScreenResolver.Skin(prelude: prelude.replacingOccurrences(of: "20", with: "33"),
                                           source: directory.appendingPathComponent("layout.tgskin"),
                                           isLocked: { $0 == "player" }, replacement: { _ in nil }, failed: { _ in false })
        LoomScreenResolver.activeSkin = { skin }
        defer { LoomScreenResolver.activeSkin = nil }
        let resolver = install(store)
        XCTAssertEqual(store.compiles, 2)
        XCTAssertEqual(counter.counts.background, 4, "each screen the skin may change also compiles with the base prelude to see whether it does")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cacheDirectory.path).filter { $0.hasSuffix(".loomc") }.count, 2)
        for id in ["settings.locked", "pay.sheet", "player"] {
            XCTAssertEqual(store.status(id: id), .inactive, id)
            let original = try bundled(id)
            let (document, origin) = resolver.resolve(id: id, bundled: original)
            XCTAssertEqual(origin, .bundled, id)
            XCTAssertEqual(document, original, id)
        }
        XCTAssertEqual(text(resolver.resolve(id: "settings.main", bundled: try bundled("settings.main")).0), "33")
    }

    func testOnlyScreensThatUseWhatTheSkinChangesRecompile() throws {
        let store = LoomUserPrelude()
        var summary: LoomUserPrelude.Summary?
        store.onWarm = { summary = $0 }
        let skin = LoomScreenResolver.Skin(prelude: prelude + "\ncomponent Inset() { VStack(spacing: 0) { content }.padding(h: 3) }",
                                           source: directory.appendingPathComponent("rows.tgskin"),
                                           isLocked: { _ in false }, replacement: { _ in nil }, failed: { _ in false })
        LoomScreenResolver.activeSkin = { skin }
        defer { LoomScreenResolver.activeSkin = nil }
        let resolver = install(store)
        XCTAssertEqual(store.compiles, 1)
        XCTAssertEqual(summary?.unaffected, 2)
        for id in ["settings.main", "player"] {
            let original = try bundled(id)
            let (document, origin) = resolver.resolve(id: id, bundled: original)
            XCTAssertEqual(origin, .bundled, id)
            XCTAssertEqual(document, original, id)
            XCTAssertEqual(store.status(id: id), .applied, id)
        }
        let rows = try bundled("settings.rows")
        let (recompiled, origin) = resolver.resolve(id: "settings.rows", bundled: rows)
        XCTAssertEqual(origin, .userPrelude(skin.source))
        XCTAssertNotEqual(recompiled, rows)
        XCTAssertEqual(store.status(id: "pay.sheet"), .inactive)
    }

    func testProtectedScreensTakeOnlyTheProtectedPreludeOfAnOfficialSkin() throws {
        sources["alerts.modal"] = "Text(pageInset)"
        servedSources = sources
        let official = LoomScreenResolver.Skin(prelude: prelude.replacingOccurrences(of: "20", with: "33"),
                                               protectedPrelude: prelude.replacingOccurrences(of: "20", with: "44"),
                                               source: directory.appendingPathComponent("desk.tgskin"),
                                               isLocked: { _ in false }, isProtected: { $0.hasPrefix("alerts.") },
                                               replacement: { _ in nil }, failed: { _ in false })
        LoomScreenResolver.activeSkin = { official }
        defer { LoomScreenResolver.activeSkin = nil }
        let resolver = install(LoomUserPrelude())
        XCTAssertEqual(text(resolver.resolve(id: "alerts.modal", bundled: try bundled("alerts.modal")).0), "44")
        XCTAssertEqual(text(resolver.resolve(id: "settings.main", bundled: try bundled("settings.main")).0), "33")
        let locked = resolver.resolve(id: "settings.locked", bundled: try bundled("settings.locked"))
        XCTAssertEqual(text(locked.0), "44", "a locked screen takes the official skin's protected components, like a protected one")
        XCTAssertEqual(locked.1, .userPrelude(official.source))
        XCTAssertEqual(resolver.resolve(id: "pay.sheet", bundled: try bundled("pay.sheet")).1, .bundled, "a sensitive screen never takes a skin")

        let community = LoomScreenResolver.Skin(prelude: prelude.replacingOccurrences(of: "20", with: "33"),
                                                source: directory.appendingPathComponent("user.tgskin"),
                                                isLocked: { _ in false }, isProtected: { $0.hasPrefix("alerts.") },
                                                replacement: { _ in nil }, failed: { _ in false })
        LoomScreenResolver.activeSkin = { community }
        let store = LoomUserPrelude()
        let plain = install(store)
        for id in ["alerts.modal", "settings.locked"] {
            XCTAssertEqual(store.status(id: id), .inactive, id)
            let original = try bundled(id)
            XCTAssertEqual(plain.resolve(id: id, bundled: original).0, original, id)
        }

        try writeComponents("let pageInset = 40")
        LoomScreenResolver.activeSkin = { official }
        let users = LoomUserPrelude()
        let withComponents = install(users)
        let original = try bundled("settings.locked")
        XCTAssertEqual(withComponents.resolve(id: "settings.locked", bundled: original).0, original, "user components never reach a locked screen, whatever the skin")
        XCTAssertEqual(users.status(id: "settings.locked"), .inactive)
    }

    func testSkinLayoutCannotInjectExpressionsIntoAnAppDocument() throws {
        let original = "component Tile() { Text(1) }"
        for body in ["Text(secret)", "Text(1).onTap { host.logout() }", "VStack { BuiltIn() }.padding(h: secret)",
                     "VStack { BuiltIn() }.padding(h: host.read())", "VStack { BuiltIn() }.opacity(0)",
                     "VStack { BuiltIn() }.padding(h: 61)", "slot action(1)", "BuiltIn() } on load() { host.logout()"] {
            XCTAssertThrowsError(try LoomComponentLayout.replacement("component Tile() { \(body) }", for: original), body)
        }
        let layout = try LoomComponentLayout.replacement("component Tile() { VStack { BuiltIn() }.padding(h: 2) } // host.logout()", for: original)
        XCTAssertFalse(layout.contains("host"))
        let result = try LoomCompiler.compile("import host\nstate secret = 42\nTile()", prelude: layout, libraries: OverrideAccessTests.libraries(), trust: .app)
        XCTAssertTrue(result.functions.isEmpty)
        XCTAssertEqual(text(result), "1")
    }

    func testSkinSwitchCachesEachPreludeAndPreservesUserOverrides() throws {
        let store = LoomUserPrelude()
        let resolver = install(store)
        let source = directory.appendingPathComponent("test.tgskin")
        let baseline = try bundled("settings.main")
        defer { LoomScreenResolver.activeSkin = nil }
        func apply(_ inset: Int) {
            let text = prelude.replacingOccurrences(of: "pageInset = 20", with: "pageInset = \(inset)")
            LoomScreenResolver.activeSkin = {
                LoomScreenResolver.Skin(prelude: text, source: source, isLocked: { $0 == "player" }, replacement: { _ in nil }, failed: { _ in false })
            }
            store.componentsChanged()
            XCTAssertTrue(store.waitUntilIdle())
        }
        apply(23)
        XCTAssertEqual(text(resolver.resolve(id: "settings.main", bundled: baseline).0), "23")
        for id in ["settings.locked", "pay.sheet", "player"] {
            XCTAssertEqual(resolver.resolve(id: id, bundled: try bundled(id)).1, .bundled)
        }
        apply(16)
        XCTAssertEqual(text(resolver.resolve(id: "settings.main", bundled: baseline).0), "16")
        let count = store.compiles
        apply(23)
        XCTAssertEqual(store.compiles, count)
        XCTAssertEqual(text(resolver.resolve(id: "settings.main", bundled: baseline).0), "23")
        try writeComponents("let pageInset = 35")
        store.componentsChanged()
        XCTAssertTrue(store.waitUntilIdle())
        XCTAssertEqual(text(resolver.resolve(id: "settings.main", bundled: baseline).0), "35")
        try FileManager.default.removeItem(at: directory.appendingPathComponent("components.loom"))
        LoomScreenResolver.activeSkin = nil
        store.componentsChanged()
        XCTAssertTrue(store.waitUntilIdle())
        XCTAssertEqual(resolver.resolve(id: "settings.main", bundled: baseline).0, baseline)
        XCTAssertFalse(store.isActive)
    }

    func testAConstantOverrideRecompilesTheScreenWithTheNewValue() throws {
        try writeComponents("let pageInset = 40")
        let store = LoomUserPrelude()
        let resolver = install(store)
        let components = directory.appendingPathComponent("components.loom")
        let bundled = try bundled("settings.main")
        XCTAssertEqual(text(bundled), "20")
        let (document, origin) = resolver.resolve(id: "settings.main", bundled: bundled)
        XCTAssertEqual(origin, .userPrelude(components))
        XCTAssertEqual(text(document), "40")
        XCTAssertEqual(store.status(id: "settings.main"), .applied)

        let rows = try self.bundled("settings.rows")
        let (recompiledRows, rowsOrigin) = resolver.resolve(id: "settings.rows", bundled: rows)
        XCTAssertEqual(rowsOrigin, .userPrelude(components))
        XCTAssertEqual(text(recompiledRows), "14", "an untouched constant keeps its value")
        XCTAssertNotEqual(recompiledRows, rows, "the prelude component Inset now pads by 40")
        XCTAssertTrue(origin.isUserChange)
    }

    func testLockedAndSensitiveScreensAreUnchanged() throws {
        try writeComponents("let pageInset = 40")
        let store = LoomUserPrelude()
        let resolver = install(store)
        for id in ["settings.locked", "pay.sheet"] {
            let bundled = try bundled(id)
            let (document, origin) = resolver.resolve(id: id, bundled: bundled)
            XCTAssertEqual(origin, .bundled, id)
            XCTAssertEqual(document, bundled, id)
            XCTAssertEqual(text(document), "20", id)
            XCTAssertEqual(store.status(id: id), .inactive, id)
        }
        XCTAssertEqual(store.compiles, 4, "the three eligible screens and the sensitive one compile; locked screens never do, and the resolver refuses the sensitive one when it is shown")
    }

    func testFailuresShowTheServedScreenWithTheReason() throws {
        sources["settings.rows"] = "state query = \"\"\nInset { Text(rowInset) "
        try writeComponents("let pageInset = 40")
        let store = LoomUserPrelude()
        let resolver = install(store)
        let components = directory.appendingPathComponent("components.loom")

        let player = try bundled("player")
        let (shown, origin) = resolver.resolve(id: "player", bundled: player)
        XCTAssertEqual(shown, player)
        guard case let .userPreludeFallback(url, reason) = origin else { return XCTFail("\(origin)") }
        XCTAssertEqual(url, components)
        XCTAssertTrue(reason.contains("host.logout"), reason)
        XCTAssertEqual(store.status(id: "player"), .fallback(reason))

        let rows = try bundled("settings.rows")
        guard case let .userPreludeFallback(_, broken) = resolver.resolve(id: "settings.rows", bundled: rows).1 else { return XCTFail() }
        XCTAssertFalse(broken.isEmpty)
        XCTAssertEqual(resolver.resolve(id: "settings.rows", bundled: rows).0, rows)

        sources["settings.main"] = nil
        let main = try bundled("settings.main")
        let missingSource = LoomUserPrelude()
        let other = install(missingSource, cache: false)
        XCTAssertEqual(other.resolve(id: "settings.main", bundled: main).1, .userPreludeFallback(components, LoomUserPrelude.waitingReason), "a screen the host lists no source for keeps waiting")

        unavailable = true
        let noSources = LoomUserPrelude()
        let third = install(noSources, cache: false)
        XCTAssertEqual(third.resolve(id: "settings.rows", bundled: rows).1, .userPreludeFallback(components, LoomUserPrelude.sourcesUnavailableReason))
    }

    func testABrokenContractIsCaughtWhenTheScreenIsShown() throws {
        sources["settings.rows"] = "Inset { Text(rowInset) }"
        try writeComponents("let pageInset = 40")
        let store = LoomUserPrelude()
        let resolver = install(store)
        let rows = try bundled("settings.rows")
        let (document, origin) = resolver.resolve(id: "settings.rows", bundled: rows)
        XCTAssertEqual(document, rows)
        XCTAssertEqual(origin, .userPreludeFallback(directory.appendingPathComponent("components.loom"), "missing state: query"))
    }

    func testAMissingSourceFallsBackWithTheReason() throws {
        try writeComponents("let pageInset = 40")
        let store = LoomUserPrelude()
        let resolver = resolver(store)
        store.install(resolver: resolver, abi: "abi-1", cacheDirectory: nil, servedKey: { _ in "" }, screens: { completion in
            completion([LoomUserPrelude.Screen(id: "settings.main", source: { nil })])
        })
        XCTAssertTrue(store.waitUntilIdle())
        let bundled = try bundled("settings.main")
        let (document, origin) = resolver.resolve(id: "settings.main", bundled: bundled)
        XCTAssertEqual(document, bundled)
        XCTAssertEqual(origin, .userPreludeFallback(directory.appendingPathComponent("components.loom"), LoomUserPrelude.noSourceReason))
    }

    func testAnOverrideStillWinsOverTheRecompiledScreen() throws {
        try writeComponents("let pageInset = 40")
        let store = LoomUserPrelude()
        let resolver = install(store)
        try resolver.writeOverride(id: "settings.main", source: "state on = false\nText(\"mine \\(pageInset)\")")
        let (document, origin) = resolver.resolve(id: "settings.main", bundled: try bundled("settings.main"))
        XCTAssertEqual(origin, .override(directory.appendingPathComponent("settings.main.loom")))
        XCTAssertEqual(text(document), "mine 40", "the override compiles with the user prelude too")
        try resolver.removeOverride(id: "settings.main")
        XCTAssertEqual(resolver.resolve(id: "settings.main", bundled: try bundled("settings.main")).1, .userPrelude(directory.appendingPathComponent("components.loom")))
    }

    func testTheCacheSurvivesARestartAndFollowsThePreludeAndTheSource() throws {
        try writeComponents("let pageInset = 40")
        let first = LoomUserPrelude()
        _ = install(first)
        XCTAssertEqual(first.compiles, 4)

        let restarted = LoomUserPrelude()
        let resolver = install(restarted)
        XCTAssertEqual(restarted.compiles, 0, "a restart reuses the signed compiled copies")
        let (document, origin) = resolver.resolve(id: "settings.main", bundled: try bundled("settings.main"))
        XCTAssertEqual(origin, .userPrelude(directory.appendingPathComponent("components.loom")))
        XCTAssertEqual(text(document), "40")
        XCTAssertEqual(restarted.status(id: "player"), first.status(id: "player"), "remembered failures are cached too")

        try writeComponents("let pageInset = 30")
        restarted.componentsChanged()
        XCTAssertTrue(restarted.waitUntilIdle())
        XCTAssertEqual(restarted.compiles, 4, "a new prelude compiles every eligible screen again")
        XCTAssertEqual(text(resolver.resolve(id: "settings.main", bundled: try bundled("settings.main")).0), "30")

        sources["settings.main"] = "state on = false\nText(pageInset + 1)"
        restarted.refresh()
        XCTAssertTrue(restarted.waitUntilIdle())
        XCTAssertEqual(restarted.compiles, 5, "a changed source compiles only that screen")
        XCTAssertEqual(text(resolver.resolve(id: "settings.main", bundled: try bundled("settings.main")).0), "31")

        let newBuild = LoomUserPrelude()
        _ = install(newBuild, abi: "abi-2")
        XCTAssertEqual(newBuild.compiles, 4, "another ABI never reuses compiled copies")
        let names = try FileManager.default.contentsOfDirectory(atPath: cacheDirectory.path).filter { $0.hasSuffix(".loomc") }
        XCTAssertEqual(names.count, 4, "a full warm-up removes copies nothing refers to")
    }

    func testATamperedCacheEntryIsNeverLoaded() throws {
        try writeComponents("let pageInset = 40")
        _ = install(LoomUserPrelude())
        for name in try FileManager.default.contentsOfDirectory(atPath: cacheDirectory.path) where name.hasSuffix(".loomc") {
            let url = cacheDirectory.appendingPathComponent(name)
            var data = try Data(contentsOf: url)
            data.append(0)
            try data.write(to: url)
        }
        let restarted = LoomUserPrelude()
        let resolver = install(restarted)
        XCTAssertEqual(restarted.compiles, 4, "a changed copy fails its signature and compiles again")
        XCTAssertEqual(text(resolver.resolve(id: "settings.main", bundled: try bundled("settings.main")).0), "40")
    }

    func testASignedCopyThatNoLongerDecodesIsCompiledAgain() throws {
        try writeComponents("let pageInset = 40")
        let store = LoomUserPrelude()
        let resolver = install(store)
        for name in try FileManager.default.contentsOfDirectory(atPath: cacheDirectory.path) where name.hasSuffix(".loomc") {
            let url = cacheDirectory.appendingPathComponent(name)
            let data = try Data(contentsOf: url)
            let bytes = Array(data.prefix(4))
            let length = Int(bytes[0]) << 24 | Int(bytes[1]) << 16 | Int(bytes[2]) << 8 | Int(bytes[3])
            let stale = data.prefix(4 + length) + Data("not a document".utf8)
            try stale.write(to: url)
            try LoomOverrideSigner.encode(LoomOverrideSigner.mac(key: key, fileName: name, data: stale)).write(to: LoomScreenResolver.signatureURL(url))
        }
        let bundled = try bundled("settings.main")
        XCTAssertEqual(resolver.resolve(id: "settings.main", bundled: bundled).1, .userPreludeFallback(directory.appendingPathComponent("components.loom"), LoomUserPrelude.missingReason))
        XCTAssertTrue(store.waitUntilIdle())
        let (document, origin) = resolver.resolve(id: "settings.main", bundled: bundled)
        XCTAssertEqual(origin, .userPrelude(directory.appendingPathComponent("components.loom")), "a copy the engine can't read any more is dropped and compiled again")
        XCTAssertEqual(text(document), "40")
        XCTAssertEqual(store.compiles, 5)
    }

    func testWithoutAnInstallKeyCopiesAreSignedForThisSessionOnly() throws {
        try LoomScreenResolver(directory: directory, prelude: prelude).writeComponents("let pageInset = 40")
        func keyless(_ store: LoomUserPrelude) -> LoomScreenResolver {
            var resolver = LoomScreenResolver(directory: directory, prelude: prelude, signer: LoomOverrideSigner { nil })
            resolver.libraries = OverrideAccessTests.libraries()
            resolver.grantsAppAccess = true
            resolver.userPrelude = store
            let folder = cacheDirectory
            store.install(resolver: resolver, abi: "abi-1", cacheDirectory: folder, servedKey: { _ in "" }, screens: { [weak self] completion in completion(self?.screens()) })
            XCTAssertTrue(store.waitUntilIdle())
            return resolver
        }
        let store = LoomUserPrelude()
        let resolver = keyless(store)
        let (document, origin) = resolver.resolve(id: "settings.main", bundled: try bundled("settings.main"))
        XCTAssertEqual(origin, .userPrelude(directory.appendingPathComponent("components.loom")))
        XCTAssertEqual(text(document), "40")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cacheDirectory.path).filter { $0.hasSuffix(".loomc") }.count, 4, "compiled copies stay on disk, not in memory")
        let restarted = LoomUserPrelude()
        _ = keyless(restarted)
        XCTAssertEqual(restarted.compiles, 4, "another session can't verify them, so it compiles again")
    }

    func testTheWarmUpReadsOnlyTheHeaderAndInternsNoShapes() throws {
        let source = "import host\nstate data = [\"zzUserPreludeA\": 1, \"zzUserPreludeB\": 2]\nText(\"\\(data.zzUserPreludeA)\").onTap { host.logout() }"
        var bytes = [UInt8](try LoomCompiler.compile(source, libraries: OverrideAccessTests.libraries(), trust: .app).encoded())
        let from = Array("zzUserPrelude".utf8), to = Array("zyUserPrelude".utf8)
        var index = 0
        while index + from.count <= bytes.count {
            if Array(bytes[index..<index + from.count]) == from { bytes.replaceSubrange(index..<index + from.count, with: to) }
            index += 1
        }
        let data = Data(bytes)
        let before = LoomShape.of(sorted: ["zzProbeBefore"]).id
        let summary = try Document.summary(of: data, limits: .bundled)
        XCTAssertEqual(LoomShape.of(sorted: ["zzProbeAfter"]).id, before + 1, "reading the header interns none of the document's record shapes")
        let decoded = try Document(data: data, limits: .bundled)
        XCTAssertEqual(LoomShape.of(sorted: ["zzProbeLast"]).id, before + 3, "a full decode interns them")
        XCTAssertEqual(summary.state, decoded.state.map { $0.name })
        XCTAssertEqual(summary.functions, decoded.functions)
        XCTAssertEqual(summary.title, decoded.title)
        let libraries = OverrideAccessTests.libraries().refusingSensitive()
        XCTAssertEqual(libraries.violation(functionNames: summary.functions, trust: .app), libraries.violation(decoded, trust: .app))
        XCTAssertNotNil(libraries.violation(functionNames: summary.functions, trust: .app))
    }

    func testResolveNeverCompilesOnTheCallingThread() throws {
        try writeComponents("let pageInset = 40")
        let store = LoomUserPrelude()
        let resolver = resolver(store)
        let bundled = try bundled("settings.main")
        let gate = DispatchSemaphore(value: 0)
        let folder = cacheDirectory
        store.install(resolver: resolver, abi: "abi-1", cacheDirectory: folder, servedKey: { [weak self] in self?.served[$0] ?? "" }, screens: { [weak self] completion in
            let list = self?.screens()
            DispatchQueue.global().async {
                gate.wait()
                completion(list)
            }
        })
        let components = directory.appendingPathComponent("components.loom")
        let deadline = Date().addingTimeInterval(5)
        while !store.isActive && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        for _ in 0..<3 {
            XCTAssertEqual(resolver.resolve(id: "settings.main", bundled: bundled).1, .userPreludeFallback(components, LoomUserPrelude.waitingReason), "until it is warm, the served screen shows")
        }
        XCTAssertEqual(counter.counts.main, 0)
        gate.signal()
        XCTAssertTrue(store.waitUntilIdle())
        for _ in 0..<3 {
            XCTAssertEqual(resolver.resolve(id: "settings.main", bundled: bundled).1, .userPrelude(components))
        }
        XCTAssertEqual(counter.counts.main, 0, "resolve only decodes the compiled copy")
        XCTAssertEqual(counter.counts.background, 4)
    }

    func testAServedScreenChangeCompilesThatScreenAgain() throws {
        try writeComponents("let pageInset = 40")
        let store = LoomUserPrelude()
        let resolver = install(store)
        served["settings.main"] = "update-1"
        sources["settings.main"] = "state on = false\nText(pageInset * 2)"
        let bundled = try bundled("settings.main")
        XCTAssertEqual(resolver.resolve(id: "settings.main", bundled: bundled).1, .userPreludeFallback(directory.appendingPathComponent("components.loom"), LoomUserPrelude.changedReason))
        XCTAssertTrue(store.waitUntilIdle())
        let (document, origin) = resolver.resolve(id: "settings.main", bundled: bundled)
        XCTAssertEqual(origin, .userPrelude(directory.appendingPathComponent("components.loom")))
        XCTAssertEqual(text(document), "80")
        XCTAssertEqual(store.compiles, 5)
    }

    func testOpenScreensFollowTheComponentsFileThroughTheWatcher() throws {
        let watcher = LoomOverrideWatcher.shared(directory)
        watcher.coalescing = 10
        let resolver = install(watcher.userPrelude)
        watcher.start { resolver.warm(id: $0) }
        _ = watcher.scans
        let bundled = try bundled("settings.main")
        let lock = NSLock()
        var origins: [LoomScreenOrigin] = []
        let subscription = watcher.subscribe(id: "settings.main") {
            let origin = resolver.resolve(id: "settings.main", bundled: bundled).1
            lock.lock()
            origins.append(origin)
            lock.unlock()
        }
        let components = directory.appendingPathComponent("components.loom")
        func settle() -> [LoomScreenOrigin] {
            watcher.flush()
            XCTAssertTrue(watcher.userPrelude.waitUntilIdle())
            watcher.flush()
            lock.lock()
            defer { lock.unlock() }
            return origins
        }
        try writeComponents("let pageInset = 40")
        let afterWrite = settle()
        XCTAssertEqual(afterWrite.first, .userPreludeFallback(components, LoomUserPrelude.waitingReason), "the screen shows its served document until it is warm")
        XCTAssertEqual(afterWrite.last, .userPrelude(components), "then it reloads with the recompiled document")
        XCTAssertEqual(text(resolver.resolve(id: "settings.main", bundled: bundled).0), "40")
        XCTAssertEqual(watcher.userPrelude.retainedScreens, 5, "three compiled screens and two ineligible ones")

        try FileManager.default.removeItem(at: components)
        try? FileManager.default.removeItem(at: LoomScreenResolver.signatureURL(components))
        let afterRemove = settle()
        XCTAssertEqual(afterRemove.last, .bundled, "removing the file brings the served screen back")
        XCTAssertFalse(watcher.userPrelude.isActive)
        XCTAssertEqual(watcher.userPrelude.retainedScreens, 0, "removing the file drops the whole index")
        XCTAssertEqual(resolver.resolve(id: "settings.main", bundled: bundled).0, bundled)
        withExtendedLifetime(subscription) {}
    }

    func testAgentToolsWriteDryRunAndRevertTheComponents() throws {
        let renders = directory.deletingLastPathComponent().appendingPathComponent("renders")
        let host = LoomDirectoryHost(bundled: { [:] }, overrides: directory, renderDirectory: renders, prelude: prelude, context: { LoomUIContext(theme: .light, localize: { $0 }) }, signer: LoomOverrideSigner { [key] in key }, requireSignatures: true, grantsAppAccess: true)
        let tools = LoomAgentTools(host: host)
        let read = tools.call("loom_read_components", [:])
        XCTAssertEqual(read["constants"] as? [[String: String]], [["name": "pageInset", "value": "20"], ["name": "rowInset", "value": "14"]])
        let dry = tools.call("loom_write_components", ["source": "let pageInset = 24", "dry_run": true])
        XCTAssertEqual(dry["written"] as? Bool, false)
        XCTAssertEqual(dry["constants"] as? [String], ["pageInset"])
        XCTAssertTrue((dry["diff"] as? String)?.contains("+let pageInset = 24") == true, "\(dry)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("components.loom").path))
        XCTAssertEqual(tools.call("loom_write_components", ["source": "let pageInset = 24"])["ok"] as? Bool, true)
        XCTAssertEqual(host.resolver.signature(of: directory.appendingPathComponent("components.loom")), .signed)
        XCTAssertEqual(tools.call("loom_read_components", [:])["constants"] as? [[String: String]], [["name": "pageInset", "value": "20", "user": "24"], ["name": "rowInset", "value": "14"]])
        XCTAssertEqual(tools.call("loom_write_components", ["source": "let pageInset = "])["ok"] as? Bool, false)
        let reverted = tools.call("loom_revert_components", [:])
        XCTAssertEqual(reverted["version"] as? Int, 0, "\(reverted)")
        XCTAssertEqual(reverted["canRedo"] as? Bool, true, "\(reverted)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("components.loom").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("components.loom.sig").path))
        XCTAssertEqual(tools.call("loom_redo", ["id": "components"])["version"] as? Int, 1)
        XCTAssertEqual(host.components(), "let pageInset = 24")
    }
}
