import Foundation
import LoomCore

public final class LoomUserPrelude {
    public struct Screen {
        public let id: String
        public let servedKey: String
        public let sourceID: String?
        public let modules: LoomModuleResolver?
        public let source: () -> Data?

        public init(id: String, servedKey: String = "", sourceID: String? = nil, modules: LoomModuleResolver? = nil, source: @escaping () -> Data?) {
            self.id = id
            self.servedKey = servedKey
            self.sourceID = sourceID
            self.modules = modules
            self.source = source
        }
    }

    public enum Status: Equatable {
        case inactive
        case waiting(String)
        case applied
        case fallback(String)
    }

    public struct Summary: Equatable {
        public let screens: Int
        public let compiled: Int
        public let cached: Int
        public let failed: Int
        public let skipped: Int
        public let unaffected: Int
        public let seconds: Double
    }

    public struct Counters: Equatable {
        public var lookups: Int
        public var reads: Int
        public var verifications: Int
        public var decodes: Int
        public var contractChecks: Int
        public var prewarms: Int

        public init(lookups: Int = 0, reads: Int = 0, verifications: Int = 0, decodes: Int = 0, contractChecks: Int = 0, prewarms: Int = 0) {
            self.lookups = lookups
            self.reads = reads
            self.verifications = verifications
            self.decodes = decodes
            self.contractChecks = contractChecks
            self.prewarms = prewarms
        }
    }

    public static let waitingReason = "the user prelude hasn't compiled this screen yet"
    public static let changedReason = "the screen changed, so it is compiling again with the user prelude"
    public static let sourcesUnavailableReason = "the screen sources aren't available yet"
    public static let noSourceReason = "this screen has no source to compile"
    public static let missingReason = "the compiled copy is missing or was changed, so it is compiling again"
    public static let cacheExtension = "loomc"
    static let cacheVersion = 3
    static let maxCacheBytes = 16 << 20
    static let maxHeaderBytes = 256 << 10
    static let maxRetries = 3
    static let retainedCount = 16
    static let retainedBytes = 3 << 20
    static let decodedCostFactor = 2
    static let prewarmedChildren = 4
    static let workerStackSize = 16 << 20

    private enum Compiled: Equatable {
        case memory(Data)
        case file
        case failure(String)
        case served

        var isMemory: Bool {
            if case .memory = self { return true }
            return false
        }
    }

    private struct Entry: Equatable {
        let servedKey: String
        let key: String
        let compiled: Compiled
    }

    private struct Table {
        let key: String
        let url: URL
        var entries: [String: Entry]
        var ineligible: Set<String>
    }

    private final class Preparation {
        private let lock = NSLock()
        private var table: Table
        private var done = false
        private var completion: (() -> Void)?

        init(key: String, url: URL, seed: Table? = nil, completion: @escaping () -> Void) {
            table = seed ?? Table(key: key, url: url, entries: [:], ineligible: [])
            self.completion = completion
        }

        func record(_ id: String, _ entry: Entry) {
            lock.lock()
            table.entries[id] = entry
            table.ineligible.remove(id)
            lock.unlock()
        }

        func skip(_ id: String) {
            lock.lock()
            table.entries[id] = nil
            table.ineligible.insert(id)
            lock.unlock()
        }

        var result: Table {
            lock.lock()
            defer { lock.unlock() }
            return table
        }

        func finish() {
            lock.lock()
            let call = done ? nil : completion
            done = true
            completion = nil
            lock.unlock()
            if let call { DispatchQueue.main.async(execute: call) }
        }
    }

    private struct Host {
        let resolver: LoomScreenResolver
        let abi: () -> String
        let cacheDirectory: () -> URL?
        let servedKey: (String) -> String
        let screens: (@escaping ([Screen]?) -> Void) -> Void
    }

    private enum Outcome {
        case compiled
        case cached
        case failed
        case skipped
        case unaffected
        case transient(String)
        case stale
    }

    private struct Verdict {
        weak var bundled: AnyObject?
        let trust: LoomTrust
        let states: Int
        let refusesSensitive: Bool
        let checksSkin: Bool
        let problem: String?

        func matches(_ bundled: Document, trust: LoomTrust, refusesSensitive: Bool, checksSkin: Bool) -> Bool {
            self.bundled === bundled.identityToken && states == bundled.state.count && self.trust == trust &&
                self.refusesSensitive == refusesSensitive && self.checksSkin == checksSkin
        }
    }

    private final class Resolved {
        let key: String
        let document: Document
        let cost: Int
        var verdict: Verdict?

        init(key: String, document: Document, cost: Int) {
            self.key = key
            self.document = document
            self.cost = cost
        }
    }

    private struct SettledScan {
        weak var document: AnyObject?
        let epoch: Int
    }

    private final class ModuleRecorder {
        private let lock = NSLock()
        private var hashes: [String: String] = [:]

        func wrap(_ base: LoomModuleResolver?) -> LoomModuleResolver? {
            guard let base else { return nil }
            return { path, importer in
                let module = try base(path, importer)
                self.record(module)
                return module
            }
        }

        private func record(_ module: LoomModuleSource) {
            let hash = LoomOverrideRecord.sha256(module.text)
            lock.lock()
            hashes[module.id] = hash
            lock.unlock()
        }

        var recorded: [String: String] {
            lock.lock()
            defer { lock.unlock() }
            return hashes
        }
    }

    private final class WorkList {
        private let lock = NSLock()
        private var screens: [Screen]
        private var index = 0

        init(_ screens: [Screen]) {
            self.screens = screens
        }

        func next() -> Screen? {
            lock.lock()
            defer { lock.unlock() }
            guard index < screens.count else { return nil }
            index += 1
            return screens[index - 1]
        }
    }

    private static func run(_ screens: [Screen], name: String, priority: QualityOfService, concurrency: Int, cancelled: @escaping () -> Bool, process: @escaping (Screen) -> Void) {
        let work = WorkList(screens)
        let workers = DispatchGroup()
        for _ in 0..<min(max(1, concurrency), screens.count) {
            workers.enter()
            let worker = Thread {
                defer { workers.leave() }
                while !cancelled(), let screen = work.next() {
                    autoreleasepool { process(screen) }
                }
            }
            worker.name = "loom.user-prelude." + name
            worker.stackSize = workerStackSize
            worker.qualityOfService = priority
            worker.start()
        }
        workers.wait()
    }

    private final class WarmPass {
        let open: Set<String>
        private let lock = NSLock()
        private var texts: [ObjectIdentifier: String] = [:]
        private var moduleHashes: [String: String] = [:]

        init(open: Set<String>) {
            self.open = open
        }

        func text(_ prelude: LoomPreludeText) -> String {
            let id = ObjectIdentifier(prelude)
            lock.lock()
            if let known = texts[id] {
                lock.unlock()
                return known
            }
            lock.unlock()
            let made = prelude.text
            lock.lock()
            defer { lock.unlock() }
            if let known = texts[id] { return known }
            texts[id] = made
            return made
        }

        func moduleHash(_ path: String) -> String? {
            lock.lock()
            if let known = moduleHashes[path] {
                lock.unlock()
                return known
            }
            lock.unlock()
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
            let made = LoomOverrideRecord.sha256(data)
            lock.lock()
            moduleHashes[path] = made
            lock.unlock()
            return made
        }
    }

    private final class Tally {
        private let lock = NSLock()
        private(set) var compiled = 0
        private(set) var cached = 0
        private(set) var failed = 0
        private(set) var skipped = 0
        private(set) var unaffected = 0
        private(set) var transient: Set<String> = []

        func add(_ outcome: Outcome) {
            lock.lock()
            defer { lock.unlock() }
            switch outcome {
            case .compiled: compiled += 1
            case .cached: cached += 1
            case .failed: failed += 1
            case .skipped: skipped += 1
            case .unaffected: unaffected += 1
            case let .transient(id): transient.insert(id)
            case .stale: break
            }
        }
    }

    public var maxConcurrent = 2
    public var restoresStaleLaunchIndex = false
    public var retryDelay: TimeInterval = 10
    public var onWarm: ((Summary) -> Void)?
    var deliver: ((Set<String>) -> Void)?
    var subscribedIDs: (() -> Set<String>)?

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "loom.user-prelude", qos: .utility)
    private var host: Host?
    private var components: URL?
    private var preludeKey: String?
    private var sourcesUnavailable = false
    private var generation = 0
    private var entries: [String: Entry] = [:]
    private var recentSkinKeys: [(String, Set<String>)] = []
    private var stashed: [Table] = []
    private var staged: (table: Table?, documents: [String: Resolved])?
    public var stashedCount = 3
    private var ineligible: Set<String> = []
    private var rewarming: Set<String> = []
    private var retries = 0
    private var compileCount = 0
    private var sourceRequestCount = 0
    private var pending = 0
    private var counts = Counters()
    private var resolved: [String: Resolved] = [:]
    private var resolvedOrder: [String] = []
    private var resolvedCost = 0
    private var prewarming: Set<String> = []
    private var prewarmEpoch = 0
    private var settledScans: [String: SettledScan] = [:]
    private var childScans = 0
    var retainedCount = LoomUserPrelude.retainedCount
    var retainedBytes = LoomUserPrelude.retainedBytes
    private let sessionSigner: LoomOverrideSigner
    private var cacheSigner: LoomOverrideSigner?
    private var environment: (abi: String, cacheDirectory: URL?)?
    private var analyses: [(key: String, changes: LoomPreludeChanges)] = []
    private var storedLaunchIndex: Data?

    private static let instancesLock = NSLock()
    private static let instances = NSHashTable<LoomUserPrelude>.weakObjects()

    public init() {
        let key = Data((0..<LoomOverrideSigner.keyLength).map { _ in UInt8.random(in: 0...255) })
        sessionSigner = LoomOverrideSigner { key }
        Self.instancesLock.lock()
        Self.instances.add(self)
        Self.instancesLock.unlock()
    }

    static func purgeRetained() {
        instancesLock.lock()
        let all = instances.allObjects
        instancesLock.unlock()
        for prelude in all { prelude.locked { prelude.dropAllRetained() } }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    public var compiles: Int { locked { compileCount } }

    public var sourceRequests: Int { locked { sourceRequestCount } }

    public var counters: Counters { locked { counts } }

    private func count(_ change: (inout Counters) -> Void) {
        locked { change(&counts) }
    }

    public var isActive: Bool { locked { components != nil } }

    public var isInstalled: Bool { locked { host != nil } }

    var retainedScreens: Int {
        locked { entries.count + ineligible.count + rewarming.count }
    }

    var retainedDocuments: (count: Int, cost: Int) {
        locked { (resolved.count, resolvedCost) }
    }

    var childScanCount: Int {
        locked { childScans }
    }

    public func install(resolver: LoomScreenResolver, abi: @escaping @autoclosure () -> String, cacheDirectory: @escaping @autoclosure () -> URL?, servedKey: @escaping (String) -> String, screens: @escaping (@escaping ([Screen]?) -> Void) -> Void, warm: Bool = true) {
        locked {
            host = Host(resolver: resolver, abi: abi, cacheDirectory: cacheDirectory, servedKey: servedKey, screens: screens)
            cacheSigner = nil
            environment = nil
        }
        if warm {
            refresh()
        } else {
            restoreLaunchIndex()
        }
    }

    public var isPrimed: Bool { locked { components != nil && !entries.isEmpty } }

    private func activeComponents(_ host: Host) -> (url: URL, text: LoomPreludeText, key: String, skin: LoomScreenResolver.Skin?)? {
        if let components = host.resolver.userComponents() {
            let text = LoomPreludeText(components.prelude)
            return (components.url, text, text.digest(after: ""), nil)
        }
        if let skin = LoomScreenResolver.activeSkin?(), let text = skin.preludeText {
            return (skin.source, text, text.digest(after: "skin-v2\n"), skin)
        }
        return nil
    }

    public func refresh(ids: Set<String>? = nil) {
        if let ids {
            guard !ids.isEmpty else { return }
            locked { pending += 1 }
            queue.async { [weak self] in self?.begin(ids, generation: nil) }
            return
        }
        let generation: Int = locked {
            pending += 1
            self.generation += 1
            return self.generation
        }
        queue.async { [weak self] in self?.begin(nil, generation: generation) }
    }

    public func waitUntilIdle(timeout: TimeInterval = 30) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while locked({ pending }) > 0 {
            guard Date() < deadline else { return false }
            if Thread.isMainThread {
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            } else {
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
        return true
    }

    private func finish() {
        locked { pending -= 1 }
    }

    public func status(id: String) -> Status {
        lock.lock()
        guard components != nil, let host, !ineligible.contains(id) else {
            lock.unlock()
            return .inactive
        }
        let entry = entries[id]
        let unavailable = sourcesUnavailable
        let url = components
        lock.unlock()
        if refusal(id: id, bundled: nil, resolver: host.resolver, source: url) != nil { return .inactive }
        guard let entry else { return .waiting(unavailable ? Self.sourcesUnavailableReason : Self.waitingReason) }
        guard entry.servedKey == host.servedKey(id) else { return .waiting(Self.changedReason) }
        if case let .failure(reason) = entry.compiled { return .fallback(reason) }
        return .applied
    }

    #if DEBUG
    fileprivate func lookupIssue(_ id: String, resolver: LoomScreenResolver, source: URL) -> (String, String)? {
        locked {
            guard let host, components == source else { return ("not warmed", "inactive skin prelude") }
            guard resolver.documentTrust == host.resolver.documentTrust, resolver.refusesSensitive == host.resolver.refusesSensitive else { return ("refusal", "resolver trust mismatch") }
            if entries[id]?.compiled == .served { return ("unchanged", "same as bundled") }
            return nil
        }
    }
    #endif

    static func libraries(for id: String, skin: LoomScreenResolver.Skin?, resolver: LoomScreenResolver) -> LoomLibraries {
        skin?.keepsSensitiveActions(id) == true ? resolver.libraries : resolver.overrideLibraries
    }

    private func skin(from source: URL?) -> LoomScreenResolver.Skin? {
        guard let source, let skin = LoomScreenResolver.activeSkin?(), skin.source == source else { return nil }
        return skin
    }

    private func refusal(id: String, bundled: Document?, resolver: LoomScreenResolver, source: URL?) -> String? {
        if let skin = skin(from: source) { return resolver.skinRefusal(id: id, bundled: bundled, skin: skin) }
        return resolver.changeRefusal(id: id, bundled: bundled)
    }

    func lookup(id: String, bundled: Document, resolver: LoomScreenResolver) -> (Document, LoomScreenOrigin)? {
        lock.lock()
        guard let url = components, let host else {
            lock.unlock()
            return nil
        }
        counts.lookups += 1
        let entry = entries[id]
        let unavailable = sourcesUnavailable
        lock.unlock()
        guard resolver.documentTrust == host.resolver.documentTrust, resolver.refusesSensitive == host.resolver.refusesSensitive else { return nil }
        defer { prewarmChildren(of: bundled, opening: id, host: host) }
        guard refusal(id: id, bundled: bundled, resolver: resolver, source: url) == nil else {
            if entry != nil { forget(id) }
            return nil
        }
        guard let entry else {
            return (bundled, .userPreludeFallback(url, unavailable ? Self.sourcesUnavailableReason : Self.waitingReason))
        }
        guard entry.servedKey == host.servedKey(id) else {
            rewarm(id)
            return (bundled, .userPreludeFallback(url, Self.changedReason))
        }
        if case let .failure(reason) = entry.compiled {
            return (bundled, .userPreludeFallback(url, reason))
        }
        if case .served = entry.compiled { return nil }
        guard let memo = retained(id: id, entry: entry, host: host) else {
            rewarm(id)
            return (bundled, .userPreludeFallback(url, Self.missingReason))
        }
        let trust = resolver.documentTrust
        let active = skin(from: url)
        let refusesSensitive = resolver.refusesSensitive && active?.official != true
        let checksSkin = active != nil
        if let verdict = locked({ memo.verdict }), verdict.matches(bundled, trust: trust, refusesSensitive: refusesSensitive, checksSkin: checksSkin) {
            return verdict.problem.map { (bundled, .userPreludeFallback(url, $0)) } ?? (memo.document, .userPrelude(url))
        }
        count { $0.contractChecks += 1 }
        let document = memo.document
        var problem = Self.libraries(for: id, skin: active, resolver: resolver).violation(document, trust: trust) ?? LoomScreenResolver.contractViolation(document, against: bundled)
        if problem == nil, active?.official == true, document.functions != bundled.functions {
            let added = document.functions.filter { !bundled.functions.contains($0) }
            problem = resolver.libraries.refusingSensitive().violation(functionNames: added, trust: trust)
        }
        if problem == nil, checksSkin, !LoomScreenContract(bundled).accepts(LoomScreenContract(document)) {
            problem = "screen contract changed"
        }
        let verdict = Verdict(bundled: bundled.identityToken, trust: trust, states: bundled.state.count, refusesSensitive: refusesSensitive, checksSkin: checksSkin, problem: problem)
        locked { memo.verdict = verdict }
        return problem.map { (bundled, .userPreludeFallback(url, $0)) } ?? (document, .userPrelude(url))
    }

    private enum Use {
        case open
        case prewarm(evicting: Bool)

        var isPrewarm: Bool {
            if case .prewarm = self { return true }
            return false
        }
    }

    private func retained(id: String, entry: Entry, host: Host, use: Use = .open) -> Resolved? {
        let hit: Resolved? = locked {
            if let memo = staged?.documents[id], memo.key == entry.key { return memo }
            guard let memo = resolved[id], memo.key == entry.key else { return nil }
            if !use.isPrewarm, let index = resolvedOrder.lastIndex(of: id), index != resolvedOrder.count - 1 {
                resolvedOrder.remove(at: index)
                resolvedOrder.append(id)
            }
            return memo
        }
        if let hit { return hit }
        guard let (document, bytes) = document(for: entry, id: id, host: host, counting: !use.isPrewarm) else { return nil }
        let memo = Resolved(key: entry.key, document: document, cost: bytes * Self.decodedCostFactor)
        return locked {
            guard entries[id] == entry else { return memo }
            if let existing = resolved[id], existing.key == entry.key { return existing }
            if case .prewarm(evicting: false) = use, resolvedOrder.count >= retainedCount || resolvedCost + memo.cost > retainedBytes { return memo }
            dropRetained(id)
            guard memo.cost <= retainedBytes, retainedCount > 0 else { return memo }
            resolved[id] = memo
            resolvedOrder.append(id)
            resolvedCost += memo.cost
            while resolvedOrder.count > retainedCount || resolvedCost > retainedBytes, let oldest = resolvedOrder.first, oldest != id {
                dropRetained(oldest)
            }
            return memo
        }
    }

    private func prewarmChildren(of document: Document, opening id: String, host: Host) {
        let token = document.identityToken
        let settled: Bool = locked {
            guard components != nil, let scan = settledScans[id] else { return components == nil }
            return scan.epoch == prewarmEpoch && scan.document === token
        }
        guard !settled else { return }
        let literals = Self.screenLiterals(in: document)
        let wanted: [String] = locked {
            guard components != nil else { return [] }
            childScans += 1
            var picked: [String] = []
            for child in literals where child != id && !prewarming.contains(child) && picked.count < Self.prewarmedChildren {
                guard let entry = entries[child], entry.compiled == .file || entry.compiled.isMemory, resolved[child]?.key != entry.key else { continue }
                picked.append(child)
            }
            guard !picked.isEmpty, resolvedOrder.count + picked.count <= retainedCount else {
                settledScans[id] = SettledScan(document: token, epoch: prewarmEpoch)
                return []
            }
            prewarming.formUnion(picked)
            return picked
        }
        guard !wanted.isEmpty else { return }
        locked { pending += 1 }
        queue.async { [weak self] in
            guard let self else { return }
            for child in wanted { self.prewarm(child, host: host) }
            self.finish()
        }
    }

    private func prewarm(_ id: String, host: Host) {
        defer { locked { _ = prewarming.remove(id) } }
        guard let entry = locked({ entries[id] }) else { return }
        autoreleasepool { _ = retained(id: id, entry: entry, host: host, use: .prewarm(evicting: false)) }
    }

    static func screenLiterals(in document: Document) -> [String] {
        document.memoized("userPreludeScreenLiterals") {
            var seen: Set<String> = []
            var found: [String] = []
            func note(_ text: String) {
                guard found.count < 64, text.utf8.count <= 96, text.utf8.contains(UInt8(ascii: ".")),
                      LoomScreenResolver.isValidScreenId(text), seen.insert(text).inserted else { return }
                found.append(text)
            }
            func note(_ value: Value, depth: Int = 0) {
                switch value {
                case let .string(text):
                    note(text)
                case let .list(items) where depth < 4:
                    for item in items { note(item, depth: depth + 1) }
                case let .record(record) where depth < 4:
                    for key in record.keys { note(key) }
                    for item in record.values { note(item, depth: depth + 1) }
                default:
                    break
                }
            }
            for expr in document.exprs {
                for instr in expr.code {
                    switch instr {
                    case let .push(value): note(value)
                    case let .makeRecord(literal): for key in literal.keys { note(key) }
                    default: break
                    }
                }
            }
            for slot in document.state { note(slot.initial) }
            for node in document.nodes {
                for prop in node.props {
                    if case let .constant(value) = prop.value { note(value) }
                }
            }
            return found
        }
    }

    private func dropRetained(_ id: String) {
        guard let memo = resolved.removeValue(forKey: id) else { return }
        resolvedCost -= memo.cost
        resolvedOrder.removeAll { $0 == id }
        prewarmEpoch &+= 1
    }

    private func dropAllRetained() {
        resolved = [:]
        resolvedOrder = []
        resolvedCost = 0
        settledScans = [:]
        prewarmEpoch &+= 1
    }

    public func componentsChanged() {
        lock.lock()
        guard let host else {
            lock.unlock()
            return
        }
        stashCurrent()
        generation += 1
        let changing = generation
        entries = [:]
        ineligible = []
        rewarming = []
        retries = 0
        preludeKey = nil
        dropAllRetained()
        let wasActive = components != nil
        if let url = host.resolver.componentsURL, FileManager.default.fileExists(atPath: url.path) {
            components = url
        } else {
            components = nil
        }
        lock.unlock()
        let user = activeComponents(host)
        let released: Bool = locked {
            if generation == changing, let user, let table = takeStashed(key: user.key, url: user.url) {
                restore(table)
            }
            return wasActive && components == nil
        }
        if released { relieveAllocator() }
        refresh()
    }

    private func stashCurrent() {
        guard let url = components, let key = preludeKey, !entries.isEmpty || !ineligible.isEmpty else { return }
        stash(Table(key: key, url: url, entries: entries, ineligible: ineligible))
    }

    private func stash(_ table: Table) {
        stashed.removeAll { $0.key == table.key && $0.url == table.url }
        guard stashedCount > 0, !table.entries.isEmpty || !table.ineligible.isEmpty else { return }
        stashed.insert(table, at: 0)
        if stashed.count > stashedCount { stashed.removeLast(stashed.count - stashedCount) }
    }

    private func takeStashed(key: String, url: URL) -> Table? {
        if let table = staged?.table, table.key == key, table.url == url {
            stashed.removeAll { $0.key == key && $0.url == url }
            return table
        }
        guard let index = stashed.firstIndex(where: { $0.key == key && $0.url == url }) else { return nil }
        return stashed.remove(at: index)
    }

    private func restore(_ table: Table) {
        components = table.url
        preludeKey = table.key
        entries = table.entries
        ineligible = table.ineligible
        prewarmEpoch &+= 1
    }

    var stashedKeys: [String] { locked { stashed.map(\.key) } }

    public func isPrepared(_ skin: LoomScreenResolver.Skin) -> Bool {
        guard let text = skin.preludeText else { return true }
        let key = text.digest(after: "skin-v2\n")
        let open = subscribedIDs?() ?? []
        return missing(open, in: locked { known(key: key, url: skin.source) }).isEmpty
    }

    private func known(key: String, url: URL) -> Table? {
        if preludeKey == key, components == url { return Table(key: key, url: url, entries: entries, ineligible: ineligible) }
        return stashed.first { $0.key == key && $0.url == url }
    }

    private func missing(_ open: Set<String>, in table: Table?) -> Set<String> {
        guard let table else { return open }
        let host = locked { self.host }
        return open.filter { id in
            guard let entry = table.entries[id] else { return !table.ineligible.contains(id) }
            return entry.servedKey != host?.servedKey(id)
        }
    }

    public func prepareSwitch(_ skin: LoomScreenResolver.Skin, cancelled: @escaping () -> Bool, completion: @escaping (Bool) -> Void) {
        guard !cancelled() else { return }
        guard let host = locked({ self.host }), let text = skin.preludeText, host.resolver.userComponents() == nil else {
            return DispatchQueue.main.async { completion(true) }
        }
        let key = text.digest(after: "skin-v2\n")
        let open = subscribedIDs?() ?? []
        prepare(skin, within: nil, cancelled: cancelled) { [self] in
            guard !cancelled() else { return }
            let table = locked { known(key: key, url: skin.source) }
            guard missing(open, in: table).isEmpty else { return completion(false) }
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                var decoded = [String: Resolved]()
                for id in open {
                    guard !cancelled() else { return }
                    guard let entry = table?.entries[id], entry.compiled == .file || entry.compiled.isMemory else { continue }
                    if let (doc, bytes) = document(for: entry, id: id, host: host, counting: false) {
                        decoded[id] = Resolved(key: entry.key, document: doc, cost: bytes * Self.decodedCostFactor)
                    } else {
                        locked { stashed.removeAll { $0.key == key && $0.url == skin.source } }
                        return DispatchQueue.main.async { completion(false) }
                    }
                }
                DispatchQueue.main.async { [self, decoded] in
                    guard !cancelled() else { return }
                    let latest = subscribedIDs?() ?? []
                    guard latest.isSubset(of: open), missing(latest, in: table).isEmpty else {
                        return prepareSwitch(skin, cancelled: cancelled, completion: completion)
                    }
                    locked { staged = (table, decoded) }
                    completion(true)
                    locked { staged = nil }
                }
            }
        }
    }

    public func prepare(_ skin: LoomScreenResolver.Skin, within timeout: TimeInterval?, priority: QualityOfService = .userInitiated, cancelled: @escaping () -> Bool = { false }, completion: @escaping () -> Void) {
        guard let host = locked({ self.host }), let text = skin.preludeText, host.resolver.userComponents() == nil else {
            DispatchQueue.main.async(execute: completion)
            return
        }
        let key = text.digest(after: "skin-v2\n")
        let open = subscribedIDs?() ?? []
        let seed = locked { known(key: key, url: skin.source) }
        let wanted = missing(open, in: seed)
        guard !wanted.isEmpty else {
            DispatchQueue.main.async(execute: completion)
            return
        }
        let preparation = Preparation(key: key, url: skin.source, seed: seed, completion: completion)
        if let timeout {
            DispatchQueue.global(qos: priority == .utility ? .utility : .userInitiated).asyncAfter(deadline: .now() + timeout) { preparation.finish() }
        }
        locked { pending += 1 }
        host.screens { [weak self] list in
            guard let self else { return preparation.finish() }
            DispatchQueue.global(qos: priority == .utility ? .utility : .userInitiated).async {
                defer {
                    preparation.finish()
                    self.finish()
                }
                guard let list else { return }
                let screens = list.filter { wanted.contains($0.id) }
                for id in wanted.subtracting(screens.map(\.id)) { preparation.skip(id) }
                let pass = WarmPass(open: [])
                if let directory = self.resolved(host).cacheDirectory { try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
                Self.run(screens, name: "prepare", priority: priority, concurrency: self.maxPreparing, cancelled: cancelled) { screen in
                    _ = self.process(screen, skin: skin, prelude: text, preludeKey: key, generation: 0, host: host, pass: pass, into: preparation)
                }
                let table = preparation.result
                let merged: Set<String> = self.locked {
                    guard self.preludeKey == key, self.components == skin.source else {
                        if let current = self.stashed.first(where: { $0.key == key && $0.url == skin.source }) {
                            var combined = current
                            for id in wanted {
                                if let entry = table.entries[id] {
                                    combined.entries[id] = entry
                                    combined.ineligible.remove(id)
                                } else if table.ineligible.contains(id) {
                                    combined.entries[id] = nil
                                    combined.ineligible.insert(id)
                                }
                            }
                            self.stash(combined)
                        } else {
                            self.stash(table)
                        }
                        return []
                    }
                    var added = Set<String>()
                    for (id, entry) in table.entries where self.entries[id] == nil && !self.ineligible.contains(id) {
                        self.entries[id] = entry
                        added.insert(id)
                    }
                    return added
                }
                if !merged.isEmpty { self.deliver?(merged) }
            }
        }
    }

    public var maxPreparing = 4

    private func isCurrent(_ generation: Int) -> Bool {
        locked { self.generation == generation }
    }

    func refuse(_ id: String) {
        lock.lock()
        let known = components != nil && entries[id] != nil
        lock.unlock()
        if known { forget(id) }
    }

    private func forget(_ id: String) {
        locked {
            dropRetained(id)
            entries[id] = nil
            rewarming.remove(id)
            ineligible.insert(id)
        }
    }

    private func rewarm(_ id: String) {
        let first: Bool = locked { rewarming.insert(id).inserted }
        if first { refresh(ids: [id]) }
    }

    private func begin(_ requested: Set<String>?, generation requestedGeneration: Int?) {
        guard let host = locked({ self.host }) else { return finish() }
        if let requestedGeneration, !isCurrent(requestedGeneration) { return finish() }
        guard let user = activeComponents(host) else {
            deactivate()
            return finish()
        }
        let key = user.key
        var ids = requested
        var restored: Set<String> = []
        let generation: Int = locked {
            if preludeKey != key || components != user.url {
                if requestedGeneration == nil { self.generation += 1 }
                stashCurrent()
                entries = [:]
                ineligible = []
                rewarming = []
                retries = 0
                dropAllRetained()
                preludeKey = key
                components = user.url
                ids = nil
                if let table = takeStashed(key: key, url: user.url) {
                    restore(table)
                    restored = Set(table.entries.keys)
                }
            }
            sourceRequestCount += 1
            return self.generation
        }
        if !restored.isEmpty { deliver?(restored) }
        let started = Date()
        host.screens { [weak self] list in
            guard let self else { return }
            self.queue.async {
                self.warm(list, skin: user.skin, ids: ids, prelude: user.text, preludeKey: key, generation: generation, host: host, started: started)
            }
        }
    }

    private func deactivate() {
        let previous: Set<String> = locked {
            let wasActive = components != nil
            let ids = Set(entries.keys)
            stashCurrent()
            components = nil
            preludeKey = nil
            entries = [:]
            ineligible = []
            rewarming = []
            retries = 0
            generation += 1
            dropAllRetained()
            return wasActive ? ids : []
        }
        if !previous.isEmpty {
            deliver?(previous)
            relieveAllocator()
        }
    }

    private func relieveAllocator() {
        DispatchQueue.main.async { LoomCaches.relieveAllocatorSoon(after: 1) }
    }

    private func warm(_ list: [Screen]?, skin: LoomScreenResolver.Skin?, ids: Set<String>?, prelude: LoomPreludeText, preludeKey: String, generation: Int, host: Host, started: Date) {
        guard isCurrent(generation) else { return finish() }
        guard let list else {
            locked { sourcesUnavailable = true }
            return finish()
        }
        locked { sourcesUnavailable = false }
        let open = subscribedIDs?() ?? []
        let wanted = list.filter { ids?.contains($0.id) ?? true }
        let pass = WarmPass(open: open)
        if let directory = resolved(host).cacheDirectory { try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let tally = Tally()
        func run(_ screens: [Screen], priority: QualityOfService, concurrency: Int) {
            Self.run(screens, name: "compile", priority: priority, concurrency: concurrency, cancelled: { !self.isCurrent(generation) }) { screen in
                tally.add(self.process(screen, skin: skin, prelude: prelude, preludeKey: preludeKey, generation: generation, host: host, pass: pass))
            }
        }
        func advance(_ remaining: ArraySlice<Screen>) {
            if !remaining.isEmpty, self.isCurrent(generation) {
                let batch = remaining.prefix(8)
                run(Array(batch), priority: .background, concurrency: 1)
                return self.queue.async { advance(remaining.dropFirst(batch.count)) }
            }
            defer { self.finish() }
            skin?.preludeText?.pack()
            skin?.protectedPreludeText?.pack()
            guard self.isCurrent(generation) else { return }
            self.completeWarm(tally, count: wanted.count, host: host, full: ids == nil, started: started)
        }
        run(wanted.filter { open.contains($0.id) }, priority: .utility, concurrency: maxConcurrent)
        advance(wanted.filter { !open.contains($0.id) }[...])
    }

    private func completeWarm(_ tally: Tally, count: Int, host: Host, full: Bool, started: Date) {
        if full { prune(host) }
        storeLaunchIndex(host)
        if !tally.transient.isEmpty {
            let again: Bool = locked {
                guard retries < Self.maxRetries else { return false }
                retries += 1
                return true
            }
            if again {
                let transient = tally.transient
                locked { pending += 1 }
                queue.asyncAfter(deadline: .now() + retryDelay) { [weak self] in self?.begin(transient, generation: nil) }
            }
        }
        onWarm?(Summary(screens: count, compiled: tally.compiled, cached: tally.cached, failed: tally.failed, skipped: tally.skipped, unaffected: tally.unaffected, seconds: Date().timeIntervalSince(started)))
        if tally.compiled + tally.cached + tally.unaffected > 0 { relieveAllocator() }
    }

    private func process(_ screen: Screen, skin: LoomScreenResolver.Skin?, prelude: LoomPreludeText, preludeKey: String, generation: Int, host: Host, pass: WarmPass, into preparation: Preparation? = nil) -> Outcome {
        guard preparation != nil || isCurrent(generation) else { return .stale }
        let resolver = host.resolver
        guard LoomScreenResolver.isValidScreenId(screen.id) else { return skip(screen.id, generation: generation, into: preparation) }
        var prelude = prelude
        var preludeKey = preludeKey
        if let skin {
            guard resolver.skinRefusal(id: screen.id, bundled: nil, skin: skin) == nil,
                  let chosen = skin.preludeText(for: screen.id) else { return skip(screen.id, generation: generation, into: preparation) }
            if chosen.protected, chosen.text !== prelude {
                preludeKey = chosen.text.digest(after: "skin-protected\n" + preludeKey + "\n")
                prelude = chosen.text
            }
        } else if resolver.isLocked(screen.id) {
            return skip(screen.id, generation: generation, into: preparation)
        }
        guard let data = screen.source() else {
            record(screen, key: "", .failure(Self.noSourceReason), generation: generation, into: preparation)
            return .failed
        }
        if let text = try? LoomFile.source(data, fileName: screen.id + ".loom") {
            if skin != nil, text.contains("sensitive"), LoomSourceCatalog.isSensitive(text) {
                return skip(screen.id, generation: generation, into: preparation)
            }
            if let base = resolver.prelude, !LoomCompilation.mayImportModules(text),
               !changes(base: base, key: preludeKey, prelude: { pass.text(prelude) }).affects(text) {
                record(screen, key: "", .served, generation: generation, into: preparation)
                return .unaffected
            }
        }
        let keepsSensitive = skin?.keepsSensitiveActions(screen.id) == true
        let key = cacheKey(id: screen.id, source: data, preludeKey: preludeKey, host: host, keepsSensitive: keepsSensitive)
        if let cached = loadCached(key: key, id: screen.id, host: host, pass: pass) {
            record(screen, key: key, cached, generation: generation, prewarm: pass.open.contains(screen.id) ? host : nil, into: preparation)
            return .cached
        }
        guard preparation != nil || isCurrent(generation) else { return .stale }
        let recorder = ModuleRecorder()
        let compiled: Compiled
        do {
            let source = try LoomFile.source(data, fileName: screen.id + ".loom")
            let libraries = Self.libraries(for: screen.id, skin: skin, resolver: resolver)
            let trust = resolver.documentTrust
            let bytes = try LoomCompilation.encoded(source, prelude: pass.text(prelude), libraries: libraries, trust: trust, modules: recorder.wrap(screen.modules), sourceID: screen.sourceID)
            let summary = try Document.summary(of: bytes, limits: .bundled)
            if let problem = libraries.violation(functionNames: summary.functions, trust: trust) {
                compiled = .failure(problem)
            } else if skin != nil, let base = resolver.prelude,
                      (try? LoomCompilation.encoded(source, prelude: base, libraries: libraries, trust: trust, modules: screen.modules, sourceID: screen.sourceID)) == bytes {
                compiled = .served
            } else {
                compiled = .memory(bytes)
            }
        } catch let failure as LoomCompilation.Failure where failure.transient {
            locked { compileCount += 1 }
            return .transient(screen.id)
        } catch {
            compiled = .failure("\(error)")
        }
        locked { compileCount += 1 }
        let stored = store(compiled, key: key, id: screen.id, modules: recorder.recorded, host: host)
        record(screen, key: key, stored, rebuilt: !recorder.recorded.isEmpty, generation: generation, prewarm: pass.open.contains(screen.id) ? host : nil, into: preparation)
        if case .failure = stored { return .failed }
        return .compiled
    }

    private func changes(base: String, key: String, prelude: () -> String) -> LoomPreludeChanges {
        if let known = locked({ analyses.first { $0.key == key }?.changes }) { return known }
        let made = LoomPreludeChanges(base: base, prelude: prelude())
        locked {
            analyses.removeAll { $0.key == key }
            analyses.insert((key, made), at: 0)
            if analyses.count > 2 { analyses.removeLast() }
        }
        return made
    }

    private func skip(_ id: String, generation: Int, into preparation: Preparation?) -> Outcome {
        if let preparation {
            preparation.skip(id)
            return .skipped
        }
        let removed: Bool = locked {
            guard self.generation == generation else { return false }
            ineligible.insert(id)
            rewarming.remove(id)
            dropRetained(id)
            return entries.removeValue(forKey: id) != nil
        }
        if removed { deliver?([id]) }
        return .skipped
    }

    private func record(_ screen: Screen, key: String, _ compiled: Compiled, rebuilt: Bool = false, generation: Int, prewarm host: Host? = nil, into preparation: Preparation? = nil) {
        let entry = Entry(servedKey: screen.servedKey, key: key, compiled: compiled)
        if let preparation {
            preparation.record(screen.id, entry)
            return
        }
        let changed: Bool = locked {
            guard self.generation == generation, components != nil else { return false }
            rewarming.remove(screen.id)
            ineligible.remove(screen.id)
            guard rebuilt || entries[screen.id] != entry else { return false }
            entries[screen.id] = entry
            prewarmEpoch &+= 1
            if rebuilt || resolved[screen.id]?.key != key { dropRetained(screen.id) }
            return true
        }
        guard changed else { return }
        if let host, compiled == .file || compiled.isMemory {
            _ = retained(id: screen.id, entry: entry, host: host, use: .prewarm(evicting: true))
        }
        deliver?([screen.id])
    }

    private func cacheKey(id: String, source: Data, preludeKey: String, host: Host, keepsSensitive: Bool = false) -> String {
        let resolver = host.resolver
        let sensitive = resolver.refusesSensitive && !keepsSensitive ? "refuses sensitive" : "allows sensitive"
        let parts = ["loom-user-prelude-v\(Self.cacheVersion)", resolved(host).abi, "trust \(resolver.documentTrust.rawValue)", sensitive, id, preludeKey, LoomOverrideRecord.sha256(source)]
        return LoomOverrideRecord.sha256(parts.joined(separator: "\n"))
    }

    private func resolved(_ host: Host) -> (abi: String, cacheDirectory: URL?) {
        if let known = locked({ environment }) { return known }
        let made = (abi: host.abi(), cacheDirectory: host.cacheDirectory())
        locked { environment = made }
        return made
    }

    private func signer(_ host: Host) -> LoomOverrideSigner {
        if let chosen = locked({ cacheSigner }) { return chosen }
        let chosen = host.resolver.signer.flatMap { $0.signature(fileName: Self.cacheExtension, data: Data()) == nil ? nil : $0 } ?? sessionSigner
        locked { cacheSigner = chosen }
        return chosen
    }

    private func cacheURL(key: String, host: Host) -> URL? {
        resolved(host).cacheDirectory?.appendingPathComponent(key + "." + Self.cacheExtension)
    }

    private func store(_ compiled: Compiled, key: String, id: String, modules: [String: String], host: Host) -> Compiled {
        guard let url = cacheURL(key: key, host: host) else { return compiled }
        let signer = signer(host)
        var header: [String: Any] = ["v": Self.cacheVersion, "id": id, "key": key, "modules": modules]
        let body: Data
        switch compiled {
        case let .memory(data):
            body = data
            header["body"] = LoomOverrideRecord.sha256(data)
            header["bytes"] = data.count
        case let .failure(reason):
            header["failure"] = reason
            body = Data()
        case .served:
            header["unchanged"] = true
            body = Data()
        case .file:
            return compiled
        }
        guard let json = try? JSONSerialization.data(withJSONObject: header, options: [.sortedKeys]) else { return compiled }
        var payload = Data(capacity: 4 + json.count + body.count)
        payload.append(Self.lengthPrefix(json.count))
        payload.append(json)
        payload.append(body)
        guard payload.count <= Self.maxCacheBytes, json.count <= Self.maxHeaderBytes, let signature = signer.signature(fileName: url.lastPathComponent, data: json) else { return compiled }
        do {
            try payload.write(to: url, options: .atomic)
            try LoomOverrideSigner.encode(signature).write(to: LoomScreenResolver.signatureURL(url), options: .atomic)
        } catch {
            return compiled
        }
        if case .memory = compiled { return .file }
        return compiled
    }

    private func loadCached(key: String, id: String, host: Host, pass: WarmPass) -> Compiled? {
        guard let url = cacheURL(key: key, host: host) else { return nil }
        guard let header = Self.readHeader(url, signer: signer(host)), Self.describes(header, id: id, key: key) else { return nil }
        let modules = header["modules"] as? [String: String] ?? [:]
        for (path, hash) in modules {
            guard pass.moduleHash(path) == hash else { return nil }
        }
        if let failure = header["failure"] as? String { return .failure(failure) }
        if header["unchanged"] as? Bool == true { return .served }
        return .file
    }

    private static func describes(_ header: [String: Any], id: String, key: String) -> Bool {
        header["v"] as? Int == cacheVersion && header["id"] as? String == id && header["key"] as? String == key
    }

    private func document(for entry: Entry, id: String, host: Host, counting: Bool) -> (Document, Int)? {
        let data: Data
        switch entry.compiled {
        case let .memory(bytes):
            data = bytes
        case .file:
            if counting {
                count {
                    $0.reads += 1
                    $0.verifications += 1
                }
            }
            guard let url = cacheURL(key: entry.key, host: host) else { return nil }
            guard let (header, body) = Self.readCache(url, signer: signer(host)), Self.describes(header, id: id, key: entry.key), Self.hasBody(header) else {
                Self.discard(url)
                return nil
            }
            data = body
        case .failure, .served:
            return nil
        }
        count {
            if counting { $0.decodes += 1 } else { $0.prewarms += 1 }
        }
        guard let document = try? Document(data: data, limits: .bundled) else {
            if entry.compiled == .file, let url = cacheURL(key: entry.key, host: host) { Self.discard(url) }
            return nil
        }
        return (document, data.count)
    }

    private static func discard(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: LoomScreenResolver.signatureURL(url))
    }

    private func prune(_ host: Host) {
        guard let directory = resolved(host).cacheDirectory else { return }
        let skin = LoomScreenResolver.activeSkin?()
        let active = locked { (components, preludeKey, Set(entries.values.map { $0.key }), stashed.map { Set($0.entries.values.map(\.key)) }) }
        var keep = active.2
        if let skin, skin.source == active.0, let key = active.1 {
            recentSkinKeys.removeAll { $0.0 == key }
            recentSkinKeys.insert((key, keep), at: 0)
            recentSkinKeys = Array(recentSkinKeys.prefix(3))
        }
        var budget = 32 << 20
        for keys in active.3 + recentSkinKeys.map(\.1) {
            for key in keys where !keep.contains(key) {
                let file = directory.appendingPathComponent(key + "." + Self.cacheExtension)
                guard let info = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
                      info.isRegularFile == true, info.isSymbolicLink != true,
                      let size = info.fileSize, size > 0, size <= budget else { continue }
                keep.insert(key)
                budget -= size
            }
        }
        let suffix = "." + Self.cacheExtension
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] {
            let base = name.hasSuffix(".sig") ? String(name.dropLast(4)) : name
            guard base.hasSuffix(suffix) else { continue }
            if !keep.contains(String(base.dropLast(suffix.count))) {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
        }
    }

    static let launchIndexName = "launch.index"

    private func launchIndexHeader(_ host: Host) -> [String: Any] {
        let resolver = host.resolver
        return ["v": Self.cacheVersion, "abi": resolved(host).abi, "trust": Int(resolver.documentTrust.rawValue), "sensitive": resolver.refusesSensitive]
    }

    private func storeLaunchIndex(_ host: Host) {
        guard let directory = resolved(host).cacheDirectory else { return }
        let snapshot: (url: URL, key: String, entries: [String: [String]], ineligible: [String])? = locked {
            guard let components, let preludeKey else { return nil }
            var listed: [String: [String]] = [:]
            for (id, entry) in entries {
                switch entry.compiled {
                case .file where !entry.key.isEmpty: listed[id] = ["file", entry.servedKey, entry.key]
                case .served: listed[id] = ["served", entry.servedKey, entry.key]
                case let .failure(reason) where !entry.key.isEmpty: listed[id] = ["failure", entry.servedKey, entry.key, reason]
                case .memory, .file, .failure: break
                }
            }
            return (components, preludeKey, listed, ineligible.sorted())
        }
        guard let snapshot, !snapshot.entries.isEmpty else { return }
        var header = launchIndexHeader(host)
        header["prelude"] = snapshot.key
        header["components"] = snapshot.url.path
        header["entries"] = snapshot.entries
        header["ineligible"] = snapshot.ineligible
        header["bytes"] = 0
        header["body"] = LoomOverrideRecord.sha256(Data())
        guard let json = try? JSONSerialization.data(withJSONObject: header, options: [.sortedKeys]) else { return }
        let payload = Self.lengthPrefix(json.count) + json
        guard json.count <= Self.maxHeaderBytes, locked({ storedLaunchIndex != payload }) else { return }
        let url = directory.appendingPathComponent(Self.launchIndexName)
        guard let signature = signer(host).signature(fileName: url.lastPathComponent, data: json) else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try payload.write(to: url, options: .atomic)
            try LoomOverrideSigner.encode(signature).write(to: LoomScreenResolver.signatureURL(url), options: .atomic)
            locked { storedLaunchIndex = payload }
        } catch {
            return
        }
    }

    private func restoreLaunchIndex() {
        guard let host = locked({ self.host }), locked({ components == nil }),
              let user = activeComponents(host), let directory = resolved(host).cacheDirectory else { return }
        let url = directory.appendingPathComponent(Self.launchIndexName)
        guard let header = Self.readHeader(url, signer: signer(host)) else { return }
        let expected = launchIndexHeader(host)
        let sameBuild = header["abi"] as? String == expected["abi"] as? String
        guard header["v"] as? Int == expected["v"] as? Int, sameBuild || restoresStaleLaunchIndex,
              header["trust"] as? Int == expected["trust"] as? Int, header["sensitive"] as? Bool == expected["sensitive"] as? Bool,
              header["prelude"] as? String == user.key, header["components"] as? String == user.url.path,
              let listed = header["entries"] as? [String: [String]] else { return }
        var restored: [String: Entry] = [:]
        for (id, fields) in listed where (3...4).contains(fields.count) && LoomScreenResolver.isValidScreenId(id) {
            switch (fields[0], fields.count) {
            case ("file", 3) where !fields[2].isEmpty && cacheURL(key: fields[2], host: host) != nil:
                restored[id] = Entry(servedKey: fields[1], key: fields[2], compiled: .file)
            case ("served", 3):
                restored[id] = Entry(servedKey: fields[1], key: fields[2], compiled: .served)
            case ("failure", 4) where !fields[2].isEmpty:
                restored[id] = Entry(servedKey: fields[1], key: fields[2], compiled: .failure(fields[3]))
            default:
                continue
            }
        }
        let skipped = Set((header["ineligible"] as? [String] ?? []).filter(LoomScreenResolver.isValidScreenId))
        let stored = (try? JSONSerialization.data(withJSONObject: header, options: [.sortedKeys])).map { Self.lengthPrefix($0.count) + $0 }
        locked {
            guard components == nil else { return }
            components = user.url
            preludeKey = user.key
            entries = restored
            ineligible = skipped
            prewarmEpoch &+= 1
            storedLaunchIndex = stored
        }
    }

    static func lengthPrefix(_ length: Int) -> Data {
        Data([UInt8((length >> 24) & 0xff), UInt8((length >> 16) & 0xff), UInt8((length >> 8) & 0xff), UInt8(length & 0xff)])
    }

    static func readHeader(_ url: URL, signer: LoomOverrideSigner) -> [String: Any]? {
        guard let size = cacheFileSize(url), let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { handle.closeFile() }
        guard let prefix = read(handle, count: 4), let length = headerLength(prefix, fileSize: size),
              let json = read(handle, count: length) else { return nil }
        return verifiedHeader(json, url: url, fileSize: size, signer: signer)
    }

    static func readCache(_ url: URL, signer: LoomOverrideSigner) -> (header: [String: Any], body: Data)? {
        guard let size = cacheFileSize(url), let payload = try? Data(contentsOf: url), payload.count == size,
              let length = headerLength(payload.prefix(4), fileSize: size) else { return nil }
        let start = payload.startIndex + 4
        guard let header = verifiedHeader(payload.subdata(in: start..<(start + length)), url: url, fileSize: size, signer: signer) else { return nil }
        let body = payload.subdata(in: (start + length)..<payload.endIndex)
        if hasBody(header) {
            guard header["body"] as? String == LoomOverrideRecord.sha256(body) else { return nil }
        }
        return (header, body)
    }

    private static func hasBody(_ header: [String: Any]) -> Bool {
        header["failure"] == nil && header["unchanged"] == nil
    }

    private static func cacheFileSize(_ url: URL) -> Int? {
        guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), info.isRegularFile == true,
              let size = info.fileSize, size >= 4, size <= maxCacheBytes else { return nil }
        return size
    }

    private static func headerLength(_ prefix: Data, fileSize: Int) -> Int? {
        let bytes = Array(prefix)
        guard bytes.count == 4 else { return nil }
        let length = Int(bytes[0]) << 24 | Int(bytes[1]) << 16 | Int(bytes[2]) << 8 | Int(bytes[3])
        guard length > 0, length <= maxHeaderBytes, length <= fileSize - 4 else { return nil }
        return length
    }

    private static func verifiedHeader(_ json: Data, url: URL, fileSize: Int, signer: LoomOverrideSigner) -> [String: Any]? {
        guard let sidecar = try? Data(contentsOf: LoomScreenResolver.signatureURL(url)),
              signer.verify(fileName: url.lastPathComponent, data: json, sidecar: sidecar) == .signed,
              let header = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return nil }
        let bodyBytes = hasBody(header) ? header["bytes"] as? Int : 0
        guard let bodyBytes, 4 + json.count + bodyBytes == fileSize else { return nil }
        return header
    }

    private static func read(_ handle: FileHandle, count: Int) -> Data? {
        let data: Data?
        if #available(macOS 10.15.4, *) {
            data = try? handle.read(upToCount: count)
        } else {
            data = handle.readData(ofLength: count)
        }
        guard let data, data.count == count else { return nil }
        return data
    }
}

#if DEBUG
extension LoomScreenResolver {
    public func skinStatus(id: String, document: Document, origin: LoomScreenOrigin) -> [String: String] {
        guard let skin = Self.activeSkin?() else { return ["status": "inactive"] }
        func report(_ status: String, _ reason: String = "") -> [String: String] {
            var result = ["id": skin.source.deletingPathExtension().lastPathComponent, "status": status]
            if !reason.isEmpty { result["reason"] = reason }
            return result
        }
        switch origin {
        case .skin: return report("applied", "replacement")
        case .userPrelude(skin.source): return report("applied")
        case .userPrelude, .override: return report("fallback", "local override")
        case let .rejectedOverride(_, reason): return report("refusal", reason)
        case let .userPreludeFallback(_, reason):
            if [LoomUserPrelude.waitingReason, LoomUserPrelude.changedReason, LoomUserPrelude.missingReason, LoomUserPrelude.sourcesUnavailableReason].contains(reason) {
                return report("not warmed", reason)
            }
            if case .fallback(reason) = userPrelude?.status(id: id) { return report("failure", reason) }
            return report("fallback", reason)
        case .bundled:
            if let reason = skinRefusal(id: id, bundled: document, skin: skin) { return report(skin.failed(id) ? "failure" : "refusal", reason) }
            if !skin.takesOnlyProtectedComponents(id), skin.replacement(id) != nil { return report("fallback", "replacement contract changed") }
            guard let userPrelude else { return report("not warmed", "no prelude worker") }
            if let issue = userPrelude.lookupIssue(id, resolver: self, source: skin.source) { return report(issue.0, issue.1) }
            return report("not warmed", "no skinned document mounted")
        }
    }
}
#endif
