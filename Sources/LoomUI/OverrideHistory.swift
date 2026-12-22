import Foundation
import LoomCore

public struct LoomOverrideHistory: Equatable {
    public struct Version: Equatable {
        public var version: Int
        public var request: String
        public var date: Date
        public var summary: String
        public var source: String
        public var base: LoomOverrideBase?
        public var baseSource: String
        public var diff: String

        public init(version: Int, request: String, date: Date, summary: String, source: String, base: LoomOverrideBase? = nil, baseSource: String = "", diff: String = "") {
            self.version = version
            self.request = LoomOverrideRecord.bounded(request, LoomOverrideRecord.maxRequest)
            self.date = date
            self.summary = LoomOverrideRecord.bounded(summary, LoomOverrideHistory.maxSummary)
            self.source = source
            self.base = base
            self.baseSource = baseSource
            self.diff = diff
        }
    }

    public enum Move: Equatable {
        case undo(Int)
        case redo(Int)
        case goto(Int)
    }

    public static let format = "loom-override-history-v1"
    public static let fileExtension = "history"
    public static let componentsID = "components"
    public static let maxVersions = 50
    public static let maxBytes = 16 << 20
    public static let maxSummary = 200

    public var id: String
    public var current: Int
    public var created: Date
    public var versions: [Version]

    public init(id: String, current: Int = 0, created: Date, versions: [Version] = []) {
        self.id = id
        self.current = current
        self.created = created
        self.versions = versions
    }

    public static func isValidID(_ id: String) -> Bool {
        id == componentsID || LoomScreenResolver.isValidScreenId(id)
    }

    public var numbers: [Int] { [0] + versions.map { $0.version } }

    public var count: Int { versions.count + 1 }

    private var index: Int { numbers.firstIndex(of: current) ?? 0 }

    public var canUndo: Bool { current != 0 }

    public var canRedo: Bool { index < numbers.count - 1 }

    public func version(_ number: Int) -> Version? {
        versions.first { $0.version == number }
    }

    public func target(_ move: Move) throws -> Int {
        let numbers = self.numbers
        switch move {
        case let .undo(steps):
            guard canUndo else { throw LoomOverrideError("\(id) is already the original version; nothing to undo") }
            return numbers[max(0, index - max(1, steps))]
        case let .redo(steps):
            guard canRedo else { throw LoomOverrideError("\(id) is already the newest version; nothing to redo") }
            return numbers[index + max(1, min(steps, numbers.count - 1 - index))]
        case let .goto(number):
            guard numbers.contains(number) else {
                throw LoomOverrideError("\(id) has no version \(number); versions: \(numbers.map(String.init).joined(separator: ", "))")
            }
            return number
        }
    }

    public mutating func append(request: String, summary: String, source: String, date: Date, base: LoomOverrideBase?, baseSource: String, diff: String) {
        versions.removeAll { $0.version > current }
        let number = (versions.last?.version ?? 0) + 1
        versions.append(Version(version: number, request: request, date: date, summary: summary, source: source, base: base, baseSource: baseSource, diff: diff))
        current = number
        if versions.count > LoomOverrideHistory.maxVersions {
            versions.removeFirst(versions.count - LoomOverrideHistory.maxVersions)
        }
    }

    public func requests(upTo number: Int) -> String {
        versions.filter { $0.version <= number }.reduce("") { LoomOverrideRecord.joinRequests($0, $1.request) }
    }

    private static func stamp(_ date: Date) -> NSNumber {
        NSNumber(value: (date.timeIntervalSince1970 * 1000).rounded() / 1000)
    }

    private static func date(_ value: Any?) -> Date? {
        (value as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
    }

    public var json: [String: Any] {
        [
            "format": LoomOverrideHistory.format,
            "id": id,
            "current": current,
            "created": LoomOverrideHistory.stamp(created),
            "versions": versions.map { version -> [String: Any] in
                var object: [String: Any] = [
                    "version": version.version,
                    "request": version.request,
                    "date": LoomOverrideHistory.stamp(version.date),
                    "summary": version.summary,
                    "source": version.source,
                    "baseSource": version.baseSource,
                    "diff": version.diff,
                ]
                object["base"] = version.base?.json
                return object
            },
        ]
    }

    public func encoded() throws -> Data {
        var trimmed = self
        while true {
            let data = try JSONSerialization.data(withJSONObject: trimmed.json, options: [.sortedKeys])
            if data.count <= LoomOverrideHistory.maxBytes { return data }
            guard let oldest = trimmed.versions.first, oldest.version != trimmed.current else {
                throw LoomOverrideError("the change history is over \(LoomOverrideHistory.maxBytes) bytes")
            }
            trimmed.versions.removeFirst()
        }
    }

    public init(data: Data) throws {
        guard data.count <= LoomOverrideHistory.maxBytes,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              object["format"] as? String == LoomOverrideHistory.format,
              let id = object["id"] as? String, LoomOverrideHistory.isValidID(id),
              let current = (object["current"] as? NSNumber)?.intValue,
              let created = LoomOverrideHistory.date(object["created"]),
              let list = object["versions"] as? [[String: Any]], list.count <= LoomOverrideHistory.maxVersions else {
            throw LoomOverrideError("not a Loom change history")
        }
        var versions: [Version] = []
        for entry in list {
            guard let number = (entry["version"] as? NSNumber)?.intValue, number > (versions.last?.version ?? 0),
                  let request = entry["request"] as? String, let date = LoomOverrideHistory.date(entry["date"]),
                  let summary = entry["summary"] as? String, let source = entry["source"] as? String,
                  source.utf8.count <= LoomRuntimeLimits.sourceBytes else {
                throw LoomOverrideError("not a Loom change history")
            }
            versions.append(Version(version: number, request: request, date: date, summary: summary, source: source,
                                    base: entry["base"].flatMap { LoomOverrideBase(json: $0) },
                                    baseSource: entry["baseSource"] as? String ?? "", diff: entry["diff"] as? String ?? ""))
        }
        self.init(id: id, current: current, created: created, versions: versions)
        guard numbers.contains(current) else { throw LoomOverrideError("not a Loom change history") }
    }

    private static let reportDateFormatter = ISO8601DateFormatter()
    private static let reportDateLock = NSLock()

    public static func reportDate(_ date: Date) -> String {
        reportDateLock.lock()
        defer { reportDateLock.unlock() }
        return reportDateFormatter.string(from: date)
    }

    public static let originalSummary = "Original"

    public var report: [String: Any] {
        let original: [String: Any] = ["version": 0, "request": "", "date": LoomOverrideHistory.reportDate(created), "summary": LoomOverrideHistory.originalSummary]
        let changes = versions.map { version -> [String: Any] in
            ["version": version.version, "request": version.request, "date": LoomOverrideHistory.reportDate(version.date), "summary": version.summary]
        }
        return ["current": current, "versions": [original] + changes]
    }

    public var cursor: [String: Any] {
        ["version": current, "versions": count, "canUndo": canUndo, "canRedo": canRedo]
    }

    public static func summary(from old: String, to new: String) -> String {
        guard let changes = LoomTextMerge.changes(from: old, to: new) else { return "Rewrote the screen" }
        let removed = changes.reduce(0) { $0 + $1.oldEnd - $1.oldStart }
        let added = changes.reduce(0) { $0 + $1.newEnd - $1.newStart }
        let changed = max(removed, added)
        guard changed > 0 else { return "No changes" }
        return changed == 1 ? "Changed 1 line" : "Changed \(changed) lines"
    }
}

public struct LoomOverrideHistoryStore {
    public let resolver: LoomScreenResolver
    public var now: () -> Date = Date.init

    public init(resolver: LoomScreenResolver) {
        self.resolver = resolver
    }

    public func url(id: String) -> URL? {
        guard let directory = resolver.directory, LoomOverrideHistory.isValidID(id) else { return nil }
        return directory.appendingPathComponent("\(id).loom.\(LoomOverrideHistory.fileExtension)")
    }

    public func load(id: String) throws -> LoomOverrideHistory? {
        guard let url = url(id: id) else { throw LoomOverrideError("bad screen id") }
        guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]) else { return nil }
        guard info.isRegularFile == true, let size = info.fileSize, size <= LoomOverrideHistory.maxBytes else {
            throw LoomOverrideError("the change history of \(id) is not a regular file of at most \(LoomOverrideHistory.maxBytes) bytes")
        }
        let data = try Data(contentsOf: url)
        switch resolver.signature(of: url, data: data) {
        case .signed:
            break
        case .mismatch:
            throw LoomOverrideError("the change history of \(id) failed its signature check")
        case .unsigned, .noKey:
            if resolver.requireSignatures { throw LoomOverrideError("the change history of \(id) is not signed") }
        }
        let history = try LoomOverrideHistory(data: data)
        guard history.id == id else { throw LoomOverrideError("the change history belongs to another screen") }
        return history
    }

    public func history(id: String) throws -> LoomOverrideHistory {
        if let stored = try load(id: id) { return stored }
        return seeded(id: id)
    }

    public func prepare(id: String) -> LoomOverrideHistory {
        (try? history(id: id)) ?? seeded(id: id)
    }

    func seeded(id: String) -> LoomOverrideHistory {
        let date = now()
        var history = LoomOverrideHistory(id: id, created: date)
        guard let source = shownSource(id: id) else { return history }
        let record = id == LoomOverrideHistory.componentsID ? nil : resolver.record(id: id)
        history.versions = [LoomOverrideHistory.Version(version: 1, request: record?.request ?? "", date: record?.updated ?? date, summary: "Earlier change",
                                                         source: source, base: record?.base, baseSource: record?.baseSource ?? "", diff: record?.diff ?? "")]
        history.current = 1
        history.created = min(date, record?.created ?? date)
        return history
    }

    public func shownSource(id: String) -> String? {
        let url: URL?
        if id == LoomOverrideHistory.componentsID {
            url = resolver.componentsURL
        } else {
            url = resolver.overrideURL(id: id)
        }
        guard let url, url.pathExtension == "loom", let data = try? resolver.readSource(url), resolver.rejection(of: url, data: data) == nil else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func save(_ history: LoomOverrideHistory) throws {
        guard let directory = resolver.directory, let url = url(id: history.id) else { throw LoomOverrideError("no override folder") }
        let data = try history.encoded()
        let signature = resolver.signer?.signature(fileName: url.lastPathComponent, data: data)
        if signature == nil && resolver.requireSignatures { throw LoomOverrideError("no signing key") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        let sidecar = LoomScreenResolver.signatureURL(url)
        if let signature {
            try LoomOverrideSigner.encode(signature).write(to: sidecar, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: sidecar)
        }
    }

    @discardableResult
    public func installed(_ prior: LoomOverrideHistory, source: String, request: String, summary: String, baseSource: String?) throws -> LoomOverrideHistory {
        var history = prior
        let isScreen = history.id != LoomOverrideHistory.componentsID
        let base = isScreen ? resolver.currentBase(id: history.id) : nil
        let diff = isScreen ? baseSource.flatMap { LoomTextMerge.unifiedDiff(from: $0, to: source, name: history.id + ".loom") } ?? "" : ""
        history.append(request: request, summary: summary, source: source, date: now(), base: base,
                       baseSource: isScreen ? baseSource.map { LoomOverrideRecord.sha256($0) } ?? "" : "", diff: diff)
        try save(history)
        return history
    }

    public func restore(id: String, to number: Int, baseSource: String?, validate: (String) -> String?) throws -> LoomOverrideHistory {
        var history = try history(id: id)
        if number == 0 { try removeShown(id: id) }
        guard number != history.current else { return history }
        if number != 0 {
            guard let version = history.version(number) else { throw LoomOverrideError("\(id) has no version \(number)") }
            let candidate = try rebased(version, id: id, baseSource: baseSource)
            if let problem = validate(candidate) { throw LoomOverrideError("version \(number) of \(id) no longer fits the screen: \(problem)") }
            if id == LoomOverrideHistory.componentsID {
                try resolver.writeComponents(candidate)
            } else {
                try resolver.writeOverride(id: id, source: candidate, baseSource: baseSource, state: .current)
                if resolver.tracksVersions, var record = resolver.record(id: id) {
                    record.request = LoomOverrideRecord.bounded(history.requests(upTo: number), LoomOverrideRecord.maxRequest)
                    try resolver.writeRecord(record)
                }
            }
        }
        history.current = number
        try save(history)
        return history
    }

    public func removeShown(id: String) throws {
        guard id == LoomOverrideHistory.componentsID else { return try resolver.removeOverride(id: id) }
        try resolver.removeComponents()
    }

    func rebased(_ version: LoomOverrideHistory.Version, id: String, baseSource: String?) throws -> String {
        guard id != LoomOverrideHistory.componentsID, let current = resolver.currentBase(id: id), let base = version.base,
              !base.isSameScreen(as: current) else { return version.source }
        guard let newBase = baseSource else { throw LoomOverrideError("the current source of \(id) isn't available, so version \(version.version) can't be moved onto it") }
        if version.baseSource == LoomOverrideRecord.sha256(newBase) { return version.source }
        guard !version.baseSource.isEmpty, let oldBase = LoomTextMerge.reverse(version.diff, appliedTo: version.source),
              LoomOverrideRecord.sha256(oldBase) == version.baseSource else {
            throw LoomOverrideError("version \(version.version) of \(id) was made for an earlier screen whose source is unknown")
        }
        switch LoomTextMerge.merge(base: oldBase, ours: version.source, theirs: newBase) {
        case let .merged(merged):
            return merged
        case let .conflict(count):
            throw LoomOverrideError("version \(version.version) of \(id) conflicts with \(count == 1 ? "1 part" : "\(count) parts") of the updated screen")
        case .tooDifferent:
            throw LoomOverrideError("the updated \(id) is too different to move version \(version.version) onto it")
        }
    }
}
