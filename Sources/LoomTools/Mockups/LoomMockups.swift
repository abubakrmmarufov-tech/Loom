#if DEBUG
import Foundation
import LoomCore
import LoomUI

public enum LoomMockupPresentation: String, CaseIterable {
    case modal
    case page

    public static func resolve(flag: String?, meta: LoomRecord) -> LoomMockupPresentation {
        if let flag, let value = LoomMockupPresentation(rawValue: flag.lowercased()) { return value }
        switch meta["presentation"]?.asString?.lowercased() {
        case "modal": return .modal
        case "push", "page": return .page
        default: return .page
        }
    }

    public var screenPresentation: String {
        switch self {
        case .modal: return "modal"
        case .page: return "push"
        }
    }
}

public struct LoomMockup: Equatable {
    public let name: String
    public let source: URL
    public let data: URL?
}

public struct LoomMockupError: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

public enum LoomMockupLibrary {
    public static let declaration = LoomLibrary(name: "mock", summary: "Fake data and harmless actions for Debug mockups. Mockups never reach the account.", functions: [
        LoomFunction("state", ["name"], access: .public, summary: "The value under name in the mockup's <name>.json, or nil."),
        LoomFunction("toast", ["text"], kind: .action, access: .public, summary: "Shows text in a toast."),
        LoomFunction("log", ["text"], kind: .action, access: .public, summary: "Writes text to the app log."),
        LoomFunction("close", kind: .action, access: .public, summary: "Closes the mockup."),
    ])

    public static func registry(profile: LoomHostProfile = .current) -> LoomLibraries {
        let libraries = profile.libraries()
        libraries.declare(declaration)
        return libraries
    }

    public static func make(state: [String: Value], toast: @escaping (String) -> Void, log: @escaping (String) -> Void, close: @escaping () -> Void) -> LoomLibraries {
        let libraries = LoomLibraries([declaration])
        libraries.implement("mock.state") { args in
            guard let name = args.first?.asString else { return .null }
            return state[name] ?? .null
        }
        libraries.implementAction("mock.toast") { args, _ in toast(args.first?.text ?? "") }
        libraries.implementAction("mock.log") { args, _ in log(args.first?.text ?? "") }
        libraries.implementAction("mock.close") { _, _ in close() }
        return libraries
    }
}

public final class LoomMockupFolder {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory.standardizedFileURL
    }

    public convenience init(checkout root: URL) {
        self.init(directory: root.appendingPathComponent("mockups", isDirectory: true))
    }

    public static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 128 && !name.hasPrefix(".") && name.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" || $0 == "."
        }
    }

    public func list() -> [LoomMockup] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return files.filter { $0.pathExtension == "loom" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .filter(Self.isValidName)
            .sorted()
            .compactMap(mockup)
    }

    public func mockup(named name: String) -> LoomMockup? {
        guard Self.isValidName(name) else { return nil }
        let source = directory.appendingPathComponent(name + ".loom")
        guard FileManager.default.fileExists(atPath: source.path) else { return nil }
        let data = directory.appendingPathComponent(name + ".json")
        return LoomMockup(name: name, source: source, data: FileManager.default.fileExists(atPath: data.path) ? data : nil)
    }

    public func state(_ name: String) throws -> [String: Value] {
        guard let mockup = mockup(named: name) else { throw LoomMockupError("No mockup named \(name).") }
        guard let url = mockup.data else { return [:] }
        let text = try String(contentsOf: url, encoding: .utf8)
        guard case let .record(record)? = LoomJSON.parse(text) else { throw LoomMockupError("\(name).json must be a JSON object.") }
        return record.dictionary
    }

    public func compile(_ name: String, prelude: String) throws -> Document {
        guard let mockup = mockup(named: name) else { throw LoomMockupError("No mockup named \(name).") }
        let source = try String(contentsOf: mockup.source, encoding: .utf8)
        return try LoomCompilation.document(source, prelude: prelude, libraries: LoomMockupLibrary.registry(), trust: .app,
                                            modules: LoomModules.fileResolver(root: directory), sourceID: mockup.source.path)
    }

    public func stamps() -> [String: Date] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
        var result: [String: Date] = [:]
        for file in files {
            result[file.lastPathComponent] = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        }
        return result
    }

    public static func changedNames(from old: [String: Date], to new: [String: Date]) -> Set<String> {
        let all = Set(old.keys).union(new.keys)
        var names = Set<String>()
        for file in all where old[file] != new[file] {
            switch (file as NSString).pathExtension {
            case "loom", "json":
                names.insert((file as NSString).deletingPathExtension)
            default:
                names.formUnion(all.filter { $0.hasSuffix(".loom") }.map { ($0 as NSString).deletingPathExtension })
            }
        }
        return names
    }

    public final class Watch {
        private let timer: DispatchSourceTimer

        fileprivate init(_ timer: DispatchSourceTimer) {
            self.timer = timer
        }

        deinit { timer.cancel() }
    }

    public func watch(interval: DispatchTimeInterval = .milliseconds(120), _ handler: @escaping (Set<String>) -> Void) -> Watch {
        let queue = DispatchQueue(label: "loom.mockups", qos: .userInitiated)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        var last = stamps()
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(20))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let next = self.stamps()
            guard next != last else { return }
            let changed = Self.changedNames(from: last, to: next)
            last = next
            if !changed.isEmpty { DispatchQueue.main.async { handler(changed) } }
        }
        timer.resume()
        return Watch(timer)
    }
}

public final class LoomMockupImages: LoomImageSource {
    public static let prefix = "mockup:"
    private let folder: LoomMockupFolder
    public typealias Decode = (URL, @escaping (CGImage?, Bool) -> Void) -> LoomImageRequest

    private struct FileStamp: Equatable {
        private static let keys: Set<URLResourceKey> = [.fileResourceIdentifierKey, .generationIdentifierKey, .isRegularFileKey, .isSymbolicLinkKey]
        let identifier: AnyHashable
        let generation: AnyHashable

        init?(_ url: URL) {
            guard let values = try? url.resourceValues(forKeys: Self.keys), values.isRegularFile == true, values.isSymbolicLink != true,
                  let identifier = values.fileResourceIdentifier as? AnyHashable,
                  let generation = values.generationIdentifier as? AnyHashable else { return nil }
            self.identifier = identifier
            self.generation = generation
        }
    }

    private final class CachedImage {
        let stamp: FileStamp
        let image: CGImage

        init(stamp: FileStamp, image: CGImage) {
            self.stamp = stamp
            self.image = image
        }
    }

    private let fallback: LoomImageSource?
    private let decode: Decode?
    private let images = NSCache<NSString, CachedImage>()

    public init(folder: LoomMockupFolder, fallback: LoomImageSource?, decode: Decode? = nil) {
        self.folder = folder
        self.fallback = fallback
        self.decode = decode
        images.countLimit = 64
        images.totalCostLimit = 16 << 20
    }

    public func url(_ name: String) -> URL? {
        guard name.hasPrefix(Self.prefix) else { return nil }
        let file = String(name.dropFirst(Self.prefix.count))
        guard LoomMockupFolder.isValidName(file) else { return nil }
        let url = folder.directory.appendingPathComponent(file)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    public func handles(_ name: String) -> Bool {
        name.hasPrefix(Self.prefix) || fallback?.handles(name) == true
    }

    public func loadImage(_ name: String, size: CGSize, scale: CGFloat, update: @escaping (CGImage?, Bool) -> Void) -> LoomImageRequest? {
        guard name.hasPrefix(Self.prefix) else { return fallback?.loadImage(name, size: size, scale: scale, update: update) }
        guard let url = url(name) else { update(nil, false); return nil }
        if let decode { return decode(url, update) }
        let key = url.path as NSString
        let stamp = FileStamp(url)
        if let cached = images.object(forKey: key) {
            if cached.stamp == stamp {
                update(cached.image, false)
                return nil
            }
            images.removeObject(forKey: key)
        }
        let image = (try? Data(contentsOf: url)).flatMap { LoomImage(data: $0)?.cgImage }
        if let image, let stamp {
            let bytes = image.bytesPerRow.multipliedReportingOverflow(by: image.height)
            if !bytes.overflow, bytes.partialValue <= images.totalCostLimit {
                images.setObject(CachedImage(stamp: stamp, image: image), forKey: key, cost: bytes.partialValue)
            }
        }
        update(image, false)
        return nil
    }
}
#endif
