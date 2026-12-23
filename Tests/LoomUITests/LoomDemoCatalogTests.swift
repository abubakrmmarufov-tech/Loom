import XCTest
@testable import LoomTools

final class LoomDemoCatalogTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("LoomDemoCatalogTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("engine/hello"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("telegram/Pages"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func write(_ text: String, _ path: String) throws {
        try text.write(to: folder.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }

    private static let revision = String(repeating: "a", count: 40)
    private static let changedRevision = String(repeating: "b", count: 40)
    private static let engineManifest = #"{"format":1,"pages":[{"id":"second","section":"S","title":"T","summary":"","path":"engine/hello/hello.loom","modules":[{"import":"./parts.loom","file":"parts.loom"}]},{"id":"first","section":"S","title":"T","summary":"","path":"engine/hello/parts.loom"}]}"#

    private func catalog() -> LoomDemoCatalog {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CatalogURLProtocol.self]
        return LoomDemoCatalog(
            root: folder,
            base: URL(string: "https://demo.invalid/raw/main/")!,
            session: URLSession(configuration: config),
            revisionEndpoint: URL(string: "https://demo.invalid/revision")!
        )
    }

    private func prepareRemote(revision: String, source: String, status: Int = 200, beforeResponse: ((URLRequest) -> Void)? = nil) {
        CatalogURLProtocol.configure { request in
            beforeResponse?(request)
            let path = request.url!.path
            if path == "/revision" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/vnd.github.sha")
                return (200, Data(revision.utf8))
            }
            switch request.url!.lastPathComponent {
            case "engine-manifest.json":
                return (200, Data(Self.engineManifest.utf8))
            case "telegram-manifest.json":
                return (200, Data(#"{"format":1,"pages":[]}"#.utf8))
            case "hello.loom":
                return (status, Data(source.utf8))
            case "parts.loom":
                return (200, Data("component Part() { Text(\"Part\") }".utf8))
            default:
                return (404, Data())
            }
        }
    }

    private func refresh(_ catalog: LoomDemoCatalog) -> LoomDemoCatalog.Snapshot? {
        let finished = expectation(description: "catalog refresh")
        var result: LoomDemoCatalog.Snapshot?
        catalog.refresh {
            result = $0
            finished.fulfill()
        }
        wait(for: [finished], timeout: 5)
        return result
    }

    func testRefreshReusesVerifiedInstallationAfterReopeningAndInstallsSourceOnlyChange() throws {
        guard #available(macOS 10.15, *) else { throw XCTSkip("Revision hashing requires CryptoKit") }
        prepareRemote(revision: Self.revision, source: "Text(\"Old\")")
        let first = try XCTUnwrap(refresh(catalog()))
        XCTAssertEqual(first.engine.map(\.id), ["second", "first"])
        XCTAssertEqual(first.engine.first?.source, "Text(\"Old\")")
        XCTAssertEqual(CatalogURLProtocol.paths(), [
            "/revision", "/raw/\(Self.revision)/engine-manifest.json", "/raw/\(Self.revision)/telegram-manifest.json",
            "/raw/\(Self.revision)/engine/hello/hello.loom", "/raw/\(Self.revision)/engine/hello/parts.loom"
        ])

        let installedAt = Date(timeIntervalSince1970: 1_000_000)
        let manifest = folder.appendingPathComponent("current/engine-manifest.json")
        try FileManager.default.setAttributes([.modificationDate: installedAt], ofItemAtPath: manifest.path)
        prepareRemote(revision: Self.revision, source: "Text(\"Old\")")
        let reopened = catalog()
        let reused = try XCTUnwrap(refresh(reopened))
        XCTAssertEqual(reused.engine.map(\.id), first.engine.map(\.id))
        XCTAssertEqual(reused.engine.map(\.source), first.engine.map(\.source))
        XCTAssertEqual(reopened.updatedAt, installedAt)
        XCTAssertEqual(CatalogURLProtocol.paths(), ["/revision"])

        prepareRemote(revision: Self.changedRevision, source: "Text(\"New\")")
        let changed = try XCTUnwrap(refresh(catalog()))
        XCTAssertEqual(changed.engine.map(\.id), first.engine.map(\.id))
        XCTAssertEqual(changed.engine.first?.source, "Text(\"New\")")
        XCTAssertEqual(CatalogURLProtocol.paths().dropFirst().count, 4)
        XCTAssertTrue(CatalogURLProtocol.paths().dropFirst().allSatisfy { $0.hasPrefix("/raw/\(Self.changedRevision)/") })
    }

    func testRefreshRepairsCorruptAndMissingFiles() throws {
        guard #available(macOS 10.15, *) else { throw XCTSkip("Revision hashing requires CryptoKit") }
        let source = "Text(\"Old\")"
        prepareRemote(revision: Self.revision, source: source)
        XCTAssertNotNil(refresh(catalog()))
        try write("Text(\"Bad\")", "current/engine/hello/hello.loom")
        prepareRemote(revision: Self.revision, source: source)
        XCTAssertEqual(refresh(catalog())?.engine.first?.source, source)
        XCTAssertEqual(CatalogURLProtocol.paths().count, 5)

        try FileManager.default.removeItem(at: folder.appendingPathComponent("current/engine/hello/parts.loom"))
        prepareRemote(revision: Self.revision, source: source)
        XCTAssertNotNil(refresh(catalog())?.engine.first?.modules["./parts.loom"])
        XCTAssertEqual(CatalogURLProtocol.paths().count, 5)
    }

    func testFailedOrCancelledRefreshKeepsInstallationAndInvalidRevisionFallsBack() throws {
        guard #available(macOS 10.15, *) else { throw XCTSkip("Revision hashing requires CryptoKit") }
        let source = "Text(\"Old\")"
        prepareRemote(revision: Self.revision, source: source)
        let catalog = catalog()
        XCTAssertNotNil(refresh(catalog))

        prepareRemote(revision: Self.changedRevision, source: "Text(\"New\")", status: 503)
        XCTAssertNil(refresh(catalog))
        XCTAssertEqual(LoomDemoCatalog.read(folder.appendingPathComponent("current")).engine.first?.source, source)

        prepareRemote(revision: Self.changedRevision, source: "Text(\"New\")") { request in
            if request.url?.lastPathComponent == "parts.loom" { catalog.cancel() }
        }
        XCTAssertNil(refresh(catalog))
        XCTAssertEqual(LoomDemoCatalog.read(folder.appendingPathComponent("current")).engine.first?.source, source)

        prepareRemote(revision: "/", source: "Text(\"New\")")
        XCTAssertEqual(refresh(catalog)?.engine.first?.source, "Text(\"New\")")
        XCTAssertTrue(CatalogURLProtocol.paths().dropFirst().allSatisfy { $0.hasPrefix("/raw/main/") })
    }

    func testReadsEnginePagesWithModulesAndTelegramPages() throws {
        try write(#"{"format":1,"pages":[{"id":"hello","section":"Basics","title":"Hello","summary":"Greets","path":"engine/hello/hello.loom","modules":[{"import":"./parts.loom","file":"parts.loom"}]}]}"#, "engine-manifest.json")
        try write("import \"./parts.loom\"\nText(\"Hello\")\n", "engine/hello/hello.loom")
        try write("component Part() { Text(\"Part\") }\n", "engine/hello/parts.loom")
        try write(#"{"format":1,"pages":[{"id":"telegram-inbox","section":"Telegram","title":"Inbox","summary":"Unread","path":"telegram/Pages/telegram.inbox.loom"}]}"#, "telegram-manifest.json")
        try write("Text(\"Inbox\")\n", "telegram/Pages/telegram.inbox.loom")

        let snapshot = LoomDemoCatalog.read(folder)

        XCTAssertEqual(snapshot.engine.map(\.id), ["hello"])
        XCTAssertEqual(snapshot.engine.first?.section, "Basics")
        XCTAssertEqual(snapshot.engine.first?.modules["./parts.loom"], "component Part() { Text(\"Part\") }\n")
        XCTAssertEqual(snapshot.telegram.map(\.title), ["Inbox"])
    }

    func testAPageImageKeepsItsPixelsWhateverItsResolution() throws {
        let retina = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAYAAAAECAIAAAAiZtkUAAAACXBIWXMAABYlAAAWJQFJUiTwAAAAEUlEQVR42mP4z8CAhhjIFQIApNEX6Tiq+V8AAAAASUVORK5CYII="))
        try retina.write(to: folder.appendingPathComponent("engine/hello/icon.png"))
        try write("broken", "engine/hello/broken.png")
        try write(#"{"format":1,"pages":[{"id":"hello","section":"S","title":"T","summary":"","path":"engine/hello/hello.loom","images":{"icon":"engine/hello/icon.png","broken":"engine/hello/broken.png"}}]}"#, "engine-manifest.json")
        try write("Image(\"icon\")\n", "engine/hello/hello.loom")

        let images = try XCTUnwrap(LoomDemoCatalog.read(folder).engine.first?.images)

        XCTAssertEqual(images.mapValues { [$0.width, $0.height] }, ["icon": [6, 4]])
    }

    func testSkipsPagesWhoseFilesAreMissingOrOutsideTheFolder() throws {
        try write(#"{"format":1,"pages":[{"id":"missing","section":"S","title":"T","summary":"","path":"engine/missing/missing.loom"},{"id":"escape","section":"S","title":"T","summary":"","path":"../escape.loom"},{"id":"badmodule","section":"S","title":"T","summary":"","path":"engine/hello/hello.loom","modules":[{"import":"./x.loom","file":"../x.loom"}]}]}"#, "engine-manifest.json")
        try write("Text(\"Hello\")\n", "engine/hello/hello.loom")

        XCTAssertTrue(LoomDemoCatalog.read(folder).engine.isEmpty)
    }

    func testRejectsUnsupportedManifestFormats() throws {
        try write(#"{"format":2,"pages":[{"id":"hello","section":"S","title":"T","summary":"","path":"engine/hello/hello.loom"}]}"#, "engine-manifest.json")
        try write("Text(\"Hello\")\n", "engine/hello/hello.loom")

        XCTAssertTrue(LoomDemoCatalog.read(folder).engine.isEmpty)
    }

    func testPathSafety() {
        XCTAssertTrue(LoomDemoCatalog.isSafe("engine/layout/layout.loom"))
        XCTAssertFalse(LoomDemoCatalog.isSafe("/etc/passwd"))
        XCTAssertFalse(LoomDemoCatalog.isSafe("engine/../../secret"))
        XCTAssertFalse(LoomDemoCatalog.isSafe("engine//x.loom"))
        XCTAssertFalse(LoomDemoCatalog.isSafe("./x.loom"))
        XCTAssertFalse(LoomDemoCatalog.isSafe(""))
    }

    func testEmptyFolderGivesAnEmptySnapshot() {
        XCTAssertTrue(LoomDemoCatalog.read(folder).engine.isEmpty)
        XCTAssertTrue(LoomDemoCatalog.read(folder).telegram.isEmpty)
    }
}

private final class CatalogURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var requestedPaths: [String] = []
    private static var responder: ((URLRequest) -> (Int, Data))?

    static func configure(_ responder: @escaping (URLRequest) -> (Int, Data)) {
        lock.lock()
        requestedPaths = []
        self.responder = responder
        lock.unlock()
    }

    static func paths() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return requestedPaths
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "demo.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.requestedPaths.append(request.url!.path)
        let responder = Self.responder
        Self.lock.unlock()
        let (status, data) = responder?(request) ?? (404, Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
