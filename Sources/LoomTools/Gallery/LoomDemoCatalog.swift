import Foundation
import LoomAssetClient
import LoomAssetWire
import LoomCore
import LoomUI

public final class LoomDemoCatalog {
    public struct Snapshot {
        public let engine: [LoomGalleryPage]
        public let telegram: [LoomGalleryPage]

        public static let empty = Snapshot(engine: [], telegram: [])

        public var isEmpty: Bool { engine.isEmpty && telegram.isEmpty }
        public var counts: (engine: Int, telegram: Int) { (engine.count, telegram.count) }
    }

    public static let repository = "TelegramMessenger/Loom-demo"
    public static let branch = "main"
    public static let shared = LoomDemoCatalog()

    public static var parsesInServices = false
    public static var decodeImage: ((Data) -> LoomPixelImage?)?

    struct Manifest: Decodable {
        struct Page: Decodable {
            let id: String
            let section: String
            let title: String
            let summary: String
            let path: String
            let modules: [Module]?
            let images: [String: String]?
        }

        struct Module: Decodable {
            let `import`: String
            let file: String
        }

        let format: Int
        let pages: [Page]
    }

    private static let revisionFile = ".catalog-revision-v1"
    private static let revisionLength = 40
    private static let manifests = ["engine-manifest.json", "telegram-manifest.json"]
    private static let maximumManifestSize = 64 * 1024
    private static let maximumPages = 512
    private static let maximumModules = 64
    private static let maximumImages = 16
    private static let maximumFileSize = 2 * 1024 * 1024
    private static let maximumTotalSize = 64 * 1024 * 1024
    private static let maximumFiles = 512

    private let root: URL
    private let base: URL
    private let revisionEndpoint: URL?
    private let session: URLSession
    private let queue = DispatchQueue(label: "LoomDemoCatalog", qos: .utility)
    private let lock = NSLock()
    private var loaded: Snapshot?
    private var refreshing: [(Snapshot?) -> Void] = []
    private var progressHandlers: [(Int, Int) -> Void] = []
    private var cancelled = false

    public convenience init(root: URL? = nil, base: URL? = nil, session: URLSession = .shared) {
        let defaultBase = URL(string: "https://raw.githubusercontent.com/\(Self.repository)/\(Self.branch)/")!
        let revisionEndpoint = base == nil ? URL(string: "https://api.github.com/repos/\(Self.repository)/commits/\(Self.branch)") : nil
        self.init(root: root, base: base ?? defaultBase, session: session, revisionEndpoint: revisionEndpoint)
    }

    init(root: URL?, base: URL, session: URLSession, revisionEndpoint: URL?) {
        self.root = root ?? Self.defaultRoot
        self.base = base
        self.session = session
        self.revisionEndpoint = revisionEndpoint
    }

    private static var defaultRoot: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("Loom Demos", isDirectory: true)
    }

    private var current: URL {
        if let override = ProcessInfo.processInfo.environment["LOOM_DEMOS_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return root.appendingPathComponent("current", isDirectory: true)
    }

    public func load(_ completion: @escaping (Snapshot) -> Void) {
        queue.async { [self] in
            lock.lock()
            let cached = loaded
            lock.unlock()
            let snapshot = cached ?? LoomDemoCatalog.read(current)
            lock.lock()
            loaded = snapshot
            lock.unlock()
            DispatchQueue.main.async { completion(snapshot) }
        }
    }

    public var updatedAt: Date? {
        let manifest = current.appendingPathComponent(LoomDemoCatalog.manifests[0])
        return (try? FileManager.default.attributesOfItem(atPath: manifest.path))?[.modificationDate] as? Date
    }

    public func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    public func refresh(progress: ((Int, Int) -> Void)? = nil, completion: @escaping (Snapshot?) -> Void) {
        lock.lock()
        refreshing.append(completion)
        if let progress { progressHandlers.append(progress) }
        let first = refreshing.count == 1
        if first { cancelled = false }
        lock.unlock()
        guard first else { return }
        queue.async { [self] in
            let snapshot = download() ? LoomDemoCatalog.read(current) : nil
            lock.lock()
            if let snapshot {
                loaded = snapshot
            }
            let waiting = refreshing
            refreshing = []
            progressHandlers = []
            lock.unlock()
            DispatchQueue.main.async {
                waiting.forEach { $0(snapshot) }
            }
        }
    }

    private func download() -> Bool {
        guard !isCancelled else { return false }
        let target = root.appendingPathComponent("current", isDirectory: true)
        let revision = remoteRevision()
        if let revision, canReuse(target, revision: revision) {
            return !isCancelled
        }
        guard !isCancelled else { return false }
        let source = revision.map { base.deletingLastPathComponent().appendingPathComponent($0, isDirectory: true) } ?? base
        let staging = root.appendingPathComponent("staging-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        var inventory = Data(revision?.utf8 ?? "".utf8)
        let complete = transferFiles(progress: report, fetch: { fetch($0, from: source, limit: $1) }) { path, data in
            if #available(macOS 10.15, *), revision != nil {
                inventory.append(contentsOf: LoomSHA256.digest(Array(data)))
            }
            return store(data, at: path, in: staging)
        }
        guard complete, !isCancelled else { return false }
        if revision != nil {
            try? inventory.write(to: staging.appendingPathComponent(Self.revisionFile), options: .atomic)
        }
        return install(staging, at: target)
    }

    private func remoteRevision() -> String? {
        guard #available(macOS 10.15, *), let revisionEndpoint,
              let data = fetch(revisionEndpoint, limit: Self.revisionLength, accept: "application/vnd.github.sha"),
              data.count == Self.revisionLength,
              data.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private func canReuse(_ target: URL, revision: String) -> Bool {
        guard #available(macOS 10.15, *) else { return false }
        let digestLength = LoomSHA256.digestLength
        let limit = Self.revisionLength + (Self.manifests.count + Self.maximumFiles) * digestLength
        guard let inventory = Self.bytes(target, Self.revisionFile, limit: limit),
              inventory.starts(with: revision.utf8) else { return false }
        var digests = inventory.dropFirst(Self.revisionLength)
        let matches = transferFiles(fetch: { Self.bytes(target, $0, limit: $1) }) { _, data in
            guard LoomSHA256.digest(Array(data)).elementsEqual(digests.prefix(digestLength)) else { return false }
            digests = digests.dropFirst(digestLength)
            return true
        }
        return matches && digests.isEmpty
    }

    private func transferFiles(
        progress: ((Int, Int) -> Void)? = nil,
        fetch: (String, Int) -> Data?,
        receive: (String, Data) -> Bool
    ) -> Bool {
        var files: Set<String> = []
        var total = 0
        for name in Self.manifests {
            guard !isCancelled, let data = fetch(name, Self.maximumManifestSize), let manifest = try? Self.manifest(data) else {
                return false
            }
            total += data.count
            guard receive(name, data) else { return false }
            for page in manifest.pages {
                files.insert(page.path)
                let folder = (page.path as NSString).deletingLastPathComponent
                for module in page.modules ?? [] {
                    files.insert(folder.isEmpty ? module.file : folder + "/" + module.file)
                }
                for path in (page.images ?? [:]).values {
                    files.insert(path)
                }
            }
        }
        guard files.count <= Self.maximumFiles, files.allSatisfy(Self.isSafe) else { return false }
        let ordered = files.sorted()
        progress?(0, ordered.count)
        for (index, path) in ordered.enumerated() {
            guard !isCancelled, let data = fetch(path, Self.maximumFileSize),
                  !data.isEmpty, data.count <= Self.maximumFileSize else { return false }
            total += data.count
            guard total <= Self.maximumTotalSize, receive(path, data) else { return false }
            progress?(index + 1, ordered.count)
        }
        return true
    }

    private func install(_ staging: URL, at target: URL) -> Bool {
        guard !isCancelled else { return false }
        let previous = root.appendingPathComponent("previous-\(UUID().uuidString)", isDirectory: true)
        let manager = FileManager.default
        if manager.fileExists(atPath: target.path) {
            guard (try? manager.moveItem(at: target, to: previous)) != nil else { return false }
        }
        guard (try? manager.moveItem(at: staging, to: target)) != nil else {
            try? manager.moveItem(at: previous, to: target)
            return false
        }
        try? manager.removeItem(at: previous)
        return true
    }

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    private func report(_ done: Int, _ total: Int) {
        lock.lock()
        let handlers = progressHandlers
        lock.unlock()
        guard !handlers.isEmpty else { return }
        DispatchQueue.main.async {
            handlers.forEach { $0(done, total) }
        }
    }

    private func fetch(_ path: String, from base: URL, limit: Int) -> Data? {
        guard LoomDemoCatalog.isSafe(path), let url = URL(string: path, relativeTo: base)?.absoluteURL,
              url.scheme == base.scheme, url.host == base.host, url.path.hasPrefix(base.path) else { return nil }
        return fetch(url, limit: limit)
    }

    private func fetch(_ url: URL, limit: Int, accept: String? = nil) -> Data? {
        let semaphore = DispatchSemaphore(value: 0)
        var result: Data?
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = "GET"
        if let accept { request.setValue(accept, forHTTPHeaderField: "Accept") }
        session.downloadTask(with: request) { file, response, _ in
            defer { semaphore.signal() }
            guard let file, (response as? HTTPURLResponse)?.statusCode == 200,
                  let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber,
                  size.intValue > 0, size.intValue <= limit else { return }
            result = try? Data(contentsOf: file)
        }.resume()
        semaphore.wait()
        return result.flatMap { $0.count <= limit ? $0 : nil }
    }

    private func store(_ data: Data, at path: String, in folder: URL) -> Bool {
        guard LoomDemoCatalog.isSafe(path) else { return false }
        let url = folder.appendingPathComponent(path)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    static func isSafe(_ path: String) -> Bool {
        guard !path.isEmpty, path.utf8.count <= 240 else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { part in
            !part.isEmpty && part != "." && part != ".." && !part.hasPrefix(".")
                && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-" || $0 == "+") }
        }
    }

    static func manifest(_ data: Data) throws -> Manifest {
        guard !data.isEmpty, data.count <= maximumManifestSize else { throw LoomToolError("the demo manifest is over \(maximumManifestSize) bytes") }
        let manifest: Manifest
        if parsesInServices {
            manifest = try LoomAssetMetadataDecoder.decode(Manifest.self, from: try LoomAssetClient.shared.value(data, operation: .json))
        } else {
            manifest = try JSONDecoder().decode(Manifest.self, from: data)
        }
        guard manifest.format == 1, manifest.pages.count <= maximumPages,
              manifest.pages.allSatisfy({ ($0.modules?.count ?? 0) <= maximumModules && ($0.images?.count ?? 0) <= maximumImages }) else {
            throw LoomToolError("unsupported demo manifest")
        }
        return manifest
    }

    static func read(_ folder: URL) -> Snapshot {
        Snapshot(engine: pages(folder, manifest: "engine-manifest.json"), telegram: pages(folder, manifest: "telegram-manifest.json"))
    }

    private static func pages(_ folder: URL, manifest name: String) -> [LoomGalleryPage] {
        guard let data = bytes(folder, name, limit: maximumManifestSize), let manifest = try? manifest(data) else {
            return []
        }
        return manifest.pages.compactMap { entry in
            guard isSafe(entry.path), let source = text(folder, entry.path) else { return nil }
            let directory = (entry.path as NSString).deletingLastPathComponent
            var modules: [String: String] = [:]
            for module in entry.modules ?? [] {
                let path = directory.isEmpty ? module.file : directory + "/" + module.file
                guard isSafe(path), let text = text(folder, path) else { return nil }
                modules[module.import] = text
            }
            var images: [String: LoomPixelImage] = [:]
            for (key, path) in entry.images ?? [:] {
                guard isSafe(path), let data = bytes(folder, path, limit: maximumFileSize), let image = image(data) else { continue }
                images[key] = image
            }
            return LoomGalleryPage(id: entry.id, section: entry.section, title: entry.title, summary: entry.summary, source: source, modules: modules, images: images, path: entry.path)
        }
    }

    private static func image(_ data: Data) -> LoomPixelImage? {
        if parsesInServices {
            return decodeImage?(data)
        }
        return LoomImage(data: data)?.cgImage
    }

    private static func bytes(_ folder: URL, _ path: String, limit: Int) -> Data? {
        let url = folder.appendingPathComponent(path)
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber, size.intValue <= limit else { return nil }
        return try? Data(contentsOf: url)
    }

    private static func text(_ folder: URL, _ path: String) -> String? {
        bytes(folder, path, limit: maximumFileSize).flatMap { String(data: $0, encoding: .utf8) }
    }
}
