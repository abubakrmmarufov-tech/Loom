import AppKit
import CoreMedia

public final class LoomImageDisplayScope {
    public let id: Int

    fileprivate init(id: Int) {
        self.id = id
    }

    deinit {
        LoomScopedImageCache.scopeClosed(id)
    }
}

final class LoomPurgeableImages {
    struct Slice {
        let offset: Int
        let length: Int
        let width: Int
        let height: Int
        let bytesPerRow: Int
        let colorSpace: CGColorSpace
        let bitmapInfo: CGBitmapInfo
        let shouldInterpolate: Bool
        let intent: CGColorRenderingIntent
    }

    static let sharedRegionLimit = 256 * 1024
    private static let sliceAlignment = 64

    let slices: [Slice]
    let regionSize: Int
    private let storage: NSPurgeableData
    private let lock = NSLock()
    private var discarded = false

    static func canStore(_ image: CGImage) -> Bool {
        guard let colorSpace = image.colorSpace, colorSpace.model == .rgb, !CGColorSpaceUsesExtendedRange(colorSpace) else {
            return false
        }
        if #available(macOS 11.0, *), CGColorSpaceUsesITUR_2100TF(colorSpace) {
            return false
        }
        return image.bitsPerComponent == 8 && image.bitsPerPixel == 32 && image.decode == nil && !image.isMask && image.width > 0 && image.height > 0 && image.bytesPerRow >= image.width * 4
    }

    static func pixelData(_ image: CGImage) -> Data? {
        guard canStore(image), let data = image.dataProvider?.data as Data?, data.count >= image.bytesPerRow * image.height else {
            return nil
        }
        return data
    }

    convenience init?(copying image: CGImage) {
        guard let data = LoomPurgeableImages.pixelData(image) else {
            return nil
        }
        self.init(copying: [(image, data)])
    }

    init?(copying images: [(CGImage, Data)]) {
        guard !images.isEmpty else {
            return nil
        }
        let storage = NSPurgeableData()
        var slices: [Slice] = []
        for (image, data) in images {
            guard let colorSpace = image.colorSpace else {
                storage.endContentAccess()
                return nil
            }
            let length = image.bytesPerRow * image.height
            guard data.count >= length else {
                storage.endContentAccess()
                return nil
            }
            let offset = storage.length
            slices.append(Slice(offset: offset, length: length, width: image.width, height: image.height, bytesPerRow: image.bytesPerRow, colorSpace: colorSpace, bitmapInfo: image.bitmapInfo, shouldInterpolate: image.shouldInterpolate, intent: image.renderingIntent))
            storage.append(data.prefix(length))
            let padding = (LoomPurgeableImages.sliceAlignment - length % LoomPurgeableImages.sliceAlignment) % LoomPurgeableImages.sliceAlignment
            if padding > 0 {
                storage.increaseLength(by: padding)
            }
        }
        self.slices = slices
        self.regionSize = storage.length
        self.storage = storage
        storage.endContentAccess()
    }

    func makeImage(slice index: Int = 0) -> CGImage? {
        guard index >= 0, index < slices.count else {
            return nil
        }
        let slice = slices[index]
        lock.lock()
        guard !discarded, storage.beginContentAccess() else {
            discarded = true
            lock.unlock()
            return nil
        }
        let data = storage.subdata(with: NSRange(location: slice.offset, length: slice.length))
        storage.endContentAccess()
        lock.unlock()
        guard let provider = CGDataProvider(data: data as CFData) else {
            return nil
        }
        return CGImage(width: slice.width, height: slice.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: slice.bytesPerRow, space: slice.colorSpace, bitmapInfo: slice.bitmapInfo, provider: provider, decode: nil, shouldInterpolate: slice.shouldInterpolate, intent: slice.intent)
    }

    var isPurged: Bool {
        lock.lock()
        defer { lock.unlock() }
        if !discarded, storage.isContentDiscarded() {
            discarded = true
        }
        return discarded
    }

    func simulatePurge() {
        lock.lock()
        storage.discardContentIfPossible()
        lock.unlock()
    }
}

public final class LoomScopedImageCache {
    private struct Entry {
        var image: CGImage?
        var store: LoomPurgeableImages?
        var storeSlice: Int = 0
        let sampleBuffer: CMSampleBuffer?
        let cost: Int
        let generation: Int
        var lastUsed: CFAbsoluteTime
        var scopes: Set<Int>
        var orphanedAt: CFAbsoluteTime?
        var volatileRejected: Bool = false
    }

    private struct VolatileCandidate {
        let key: Int
        let generation: Int
        let lastUsed: CFAbsoluteTime
        let image: CGImage
    }

    private struct PreparedStore {
        let key: Int
        let generation: Int
        let lastUsed: CFAbsoluteTime
        let store: LoomPurgeableImages
        let slice: Int
    }

    private final class WeakCache {
        weak var value: LoomScopedImageCache?
        init(_ value: LoomScopedImageCache) {
            self.value = value
        }
    }

    static let volatileMinimumCost = 8 * 1024

    public let countLimit: Int
    public let byteLimit: Int
    public let volatileByteLimit: Int
    public let idleTimeout: TimeInterval
    public let closedScopeGrace: TimeInterval
    public let volatileAfter: TimeInterval
    private let sweepInterval: TimeInterval
    private let clock: () -> CFAbsoluteTime

    private let lock = NSLock()
    private var entries: [Int: Entry] = [:]
    private var keysByImage: [ObjectIdentifier: [Int]] = [:]
    private var keysByScope: [Int: Set<Int>] = [:]
    private var totalCost: Int = 0
    private var volatileCost: Int = 0
    private var volatileEntryCount: Int = 0
    private var generation: Int = 0
    private var sweepTimer: DispatchSourceTimer?
    private var sweepScheduledAt: CFAbsoluteTime?
    private let sweepQueue = DispatchQueue(label: "loom.scopedImageCache.sweep", qos: .utility)

    public init(countLimit: Int, byteLimit: Int, volatileByteLimit: Int? = nil, idleTimeout: TimeInterval, closedScopeGrace: TimeInterval, volatileAfter: TimeInterval = .infinity, sweepInterval: TimeInterval = 60, clock: @escaping () -> CFAbsoluteTime = CFAbsoluteTimeGetCurrent) {
        self.countLimit = countLimit
        self.byteLimit = byteLimit
        self.volatileByteLimit = volatileByteLimit ?? (byteLimit > Int.max / 4 ? Int.max : byteLimit * 4)
        self.idleTimeout = idleTimeout
        self.closedScopeGrace = closedScopeGrace
        self.volatileAfter = volatileAfter
        self.sweepInterval = sweepInterval
        self.clock = clock
        LoomScopedImageCache.register(self)
    }

    deinit {
        sweepTimer?.cancel()
    }

    public func setImage(_ image: CGImage, sampleBuffer: CMSampleBuffer?, forKey key: Int) {
        let cost = image.bytesPerRow * image.height
        var released: [Entry] = []

        lock.lock()
        if let previous = removeEntry(key) {
            released.append(previous)
        }
        generation += 1
        entries[key] = Entry(image: image, store: nil, sampleBuffer: sampleBuffer, cost: cost, generation: generation, lastUsed: clock(), scopes: [], orphanedAt: nil)
        keysByImage[ObjectIdentifier(image), default: []].append(key)
        totalCost += cost
        released.append(contentsOf: evictIfNeeded())
        ensureSweepTimer(forDelay: min(idleTimeout, volatileAfter))
        lock.unlock()

        released.removeAll()
    }

    public func image(forKey key: Int) -> (CGImage, CMSampleBuffer?)? {
        var released: [Entry] = []
        lock.lock()
        guard let entry = entries[key] else {
            lock.unlock()
            return nil
        }
        if let image = entry.image {
            entries[key]?.lastUsed = clock()
            lock.unlock()
            return (image, entry.sampleBuffer)
        }
        if let store = entry.store, let image = store.makeImage(slice: entry.storeSlice) {
            entries[key]?.image = image
            entries[key]?.store = nil
            entries[key]?.storeSlice = 0
            entries[key]?.lastUsed = clock()
            volatileCost -= entry.cost
            volatileEntryCount -= 1
            totalCost += entry.cost
            keysByImage[ObjectIdentifier(image), default: []].append(key)
            released = evictIfNeeded()
            ensureSweepTimer(forDelay: min(idleTimeout, volatileAfter))
            lock.unlock()
            released.removeAll()
            return (image, entry.sampleBuffer)
        }
        if let removed = removeEntry(key) {
            released.append(removed)
        }
        if entries.isEmpty {
            stopSweepTimer()
        }
        lock.unlock()
        released.removeAll()
        return nil
    }

    public func removeImage(forKey key: Int) {
        lock.lock()
        let removed = removeEntry(key)
        if entries.isEmpty {
            stopSweepTimer()
        }
        lock.unlock()
        _ = removed
    }

    public func removeAll() {
        lock.lock()
        let removed = entries
        entries.removeAll()
        keysByImage.removeAll()
        keysByScope.removeAll()
        totalCost = 0
        volatileCost = 0
        volatileEntryCount = 0
        stopSweepTimer()
        lock.unlock()
        _ = removed
    }

    @discardableResult
    public func removeUnused() -> Int {
        var released: [Entry] = []
        var candidates: [VolatileCandidate] = []
        var bytes = 0
        lock.lock()
        var unused: [Int] = []
        for key in entries.keys where isSolelyOwned(key) {
            guard let entry = entries[key], let image = entry.image else {
                continue
            }
            if entry.cost >= LoomScopedImageCache.volatileMinimumCost, parksWhenIdle(entry, image) {
                candidates.append(VolatileCandidate(key: key, generation: entry.generation, lastUsed: entry.lastUsed, image: image))
            } else {
                unused.append(key)
            }
        }
        for key in unused {
            if let entry = removeEntry(key) {
                bytes += entry.cost
                released.append(entry)
            }
        }
        if entries.isEmpty {
            stopSweepTimer()
        } else if candidates.isEmpty {
            rescheduleSweepTimer(now: clock())
        }
        lock.unlock()
        released.removeAll()
        if !candidates.isEmpty {
            makeVolatile(&candidates)
        }
        return bytes
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    var cost: Int {
        lock.lock()
        defer { lock.unlock() }
        return totalCost + volatileCost
    }

    var residentCost: Int {
        lock.lock()
        defer { lock.unlock() }
        return totalCost
    }

    var volatileCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.values.filter { $0.image == nil }.count
    }

    var volatileRegionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return Set(entries.values.compactMap { $0.image == nil ? $0.store.map(ObjectIdentifier.init) : nil }).count
    }

    func isVolatile(forKey key: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return entries[key]?.image == nil && entries[key]?.store != nil
    }

    func simulatePurge(forKey key: Int) {
        lock.lock()
        let store = entries[key]?.store
        lock.unlock()
        store?.simulatePurge()
    }

    private func parksWhenIdle(_ entry: Entry, _ image: CGImage) -> Bool {
        return volatileAfter.isFinite && entry.sampleBuffer == nil && !entry.volatileRejected && LoomPurgeableImages.canStore(image)
    }

    func sweep() {
        let now = clock()
        var released: [Entry] = []
        var candidates: [VolatileCandidate] = []

        lock.lock()
        if let scheduled = sweepScheduledAt, scheduled <= CFAbsoluteTimeGetCurrent() {
            sweepScheduledAt = nil
        }
        let expired = entries.compactMap { key, entry -> Int? in
            if now - entry.lastUsed >= idleTimeout {
                return key
            }
            if let orphanedAt = entry.orphanedAt, now - orphanedAt >= closedScopeGrace {
                return key
            }
            if entry.image == nil, entry.store?.isPurged != false {
                return key
            }
            return nil
        }
        for key in expired {
            if let entry = removeEntry(key) {
                released.append(entry)
            }
        }
        if volatileAfter.isFinite {
            for key in entries.keys where isSolelyOwned(key) {
                guard let entry = entries[key], let image = entry.image, now - entry.lastUsed >= volatileAfter, parksWhenIdle(entry, image) else {
                    continue
                }
                candidates.append(VolatileCandidate(key: key, generation: entry.generation, lastUsed: entry.lastUsed, image: image))
            }
        }
        if entries.isEmpty {
            stopSweepTimer()
        } else if candidates.isEmpty {
            rescheduleSweepTimer(now: now)
        }
        lock.unlock()

        released.removeAll()
        if !candidates.isEmpty {
            makeVolatile(&candidates)
        }
    }

    private func makeVolatile(_ candidates: inout [VolatileCandidate]) {
        var prepared: [PreparedStore] = []
        var rejected: [(key: Int, generation: Int)] = []
        var small: [(candidate: VolatileCandidate, data: Data)] = []
        for candidate in candidates {
            guard let data = LoomPurgeableImages.pixelData(candidate.image) else {
                rejected.append((candidate.key, candidate.generation))
                continue
            }
            if candidate.image.bytesPerRow * candidate.image.height < LoomScopedImageCache.volatileMinimumCost {
                small.append((candidate, data))
            } else if let store = LoomPurgeableImages(copying: [(candidate.image, data)]) {
                prepared.append(PreparedStore(key: candidate.key, generation: candidate.generation, lastUsed: candidate.lastUsed, store: store, slice: 0))
            } else {
                rejected.append((candidate.key, candidate.generation))
            }
        }
        candidates.removeAll()
        var batch: [(candidate: VolatileCandidate, data: Data)] = []
        var batchBytes = 0
        func flush() {
            guard !batch.isEmpty else { return }
            if let store = LoomPurgeableImages(copying: batch.map { ($0.candidate.image, $0.data) }) {
                for (index, item) in batch.enumerated() {
                    prepared.append(PreparedStore(key: item.candidate.key, generation: item.candidate.generation, lastUsed: item.candidate.lastUsed, store: store, slice: index))
                }
            } else {
                rejected.append(contentsOf: batch.map { ($0.candidate.key, $0.candidate.generation) })
            }
            batch.removeAll()
            batchBytes = 0
        }
        for item in small {
            let length = item.candidate.image.bytesPerRow * item.candidate.image.height
            if batchBytes + length > LoomPurgeableImages.sharedRegionLimit {
                flush()
            }
            batch.append(item)
            batchBytes += length
        }
        flush()
        small.removeAll()

        var dropped: [CGImage] = []
        lock.lock()
        for item in rejected where entries[item.key]?.generation == item.generation {
            entries[item.key]?.volatileRejected = true
        }
        for item in prepared {
            guard entries[item.key]?.generation == item.generation, entries[item.key]?.lastUsed == item.lastUsed, isSolelyOwned(item.key), let entry = entries[item.key], let image = entry.image else {
                continue
            }
            entries[item.key]?.image = nil
            entries[item.key]?.store = item.store
            entries[item.key]?.storeSlice = item.slice
            totalCost -= entry.cost
            volatileCost += entry.cost
            volatileEntryCount += 1
            forget(image, key: item.key)
            dropped.append(image)
        }
        let evicted = evictIfNeeded()
        rescheduleSweepTimer(now: clock())
        lock.unlock()

        withExtendedLifetime(evicted) {}
        dropped.removeAll()
        prepared.removeAll()
    }

    private func isSolelyOwned(_ key: Int) -> Bool {
        let shares = entries[key]?.image.flatMap { keysByImage[ObjectIdentifier($0)]?.count } ?? 1
        return LoomScopedImageCache.imageRetainCount(entries, key) <= LoomScopedImageCache.soleOwnerRetainCount + shares - 1
    }

    @inline(never)
    private static func imageRetainCount(_ entries: [Int: Entry], _ key: Int) -> Int {
        guard let image = entries[key]?.image else {
            return Int.max
        }
        return CFGetRetainCount(image)
    }

    private static let soleOwnerRetainCount: Int = {
        let entries = probeEntries()
        return entries.isEmpty ? 0 : imageRetainCount(entries, 0)
    }()

    @inline(never)
    private static func probeEntries() -> [Int: Entry] {
        guard let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue), let image = context.makeImage() else {
            return [:]
        }
        return [0: Entry(image: image, store: nil, sampleBuffer: nil, cost: 0, generation: 0, lastUsed: 0, scopes: [], orphanedAt: nil)]
    }

    private func contains(_ image: CGImage) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return keysByImage[ObjectIdentifier(image)] != nil
    }

    private func attach(_ image: CGImage, to scope: Int) {
        lock.lock()
        if let keys = keysByImage[ObjectIdentifier(image)] {
            let now = clock()
            for key in keys where entries[key] != nil {
                entries[key]?.lastUsed = now
                entries[key]?.orphanedAt = nil
                if entries[key]?.scopes.insert(scope).inserted == true {
                    keysByScope[scope, default: []].insert(key)
                }
            }
        }
        lock.unlock()
    }

    private func closeScope(_ scope: Int) {
        var released: [Entry] = []
        var orphaned = false

        lock.lock()
        if let keys = keysByScope.removeValue(forKey: scope) {
            let now = clock()
            for key in keys {
                guard entries[key]?.scopes.remove(scope) != nil, entries[key]?.scopes.isEmpty == true else {
                    continue
                }
                if closedScopeGrace <= 0 {
                    if let entry = removeEntry(key) {
                        released.append(entry)
                    }
                } else {
                    entries[key]?.orphanedAt = now
                    orphaned = true
                }
            }
        }
        if entries.isEmpty {
            stopSweepTimer()
        }
        lock.unlock()

        if orphaned {
            sweepQueue.asyncAfter(deadline: .now() + closedScopeGrace) { [weak self] in
                self?.sweep()
            }
        }
        released.removeAll()
    }

    private func removeEntry(_ key: Int) -> Entry? {
        guard let entry = entries.removeValue(forKey: key) else {
            return nil
        }
        if let image = entry.image {
            totalCost -= entry.cost
            forget(image, key: key)
        } else {
            volatileCost -= entry.cost
            volatileEntryCount -= 1
        }
        for scope in entry.scopes {
            keysByScope[scope]?.remove(key)
            if keysByScope[scope]?.isEmpty == true {
                keysByScope.removeValue(forKey: scope)
            }
        }
        return entry
    }

    private func forget(_ image: CGImage, key: Int) {
        let imageId = ObjectIdentifier(image)
        if var keys = keysByImage[imageId] {
            keys.removeAll(where: { $0 == key })
            keysByImage[imageId] = keys.isEmpty ? nil : keys
        }
    }

    private var isOverLimit: Bool {
        return entries.count - volatileEntryCount > countLimit || totalCost > byteLimit || volatileCost > volatileByteLimit
    }

    private func isEvictable(_ entry: Entry) -> Bool {
        if entry.image == nil {
            return volatileCost > volatileByteLimit
        }
        return entries.count - volatileEntryCount > countLimit || totalCost > byteLimit
    }

    private func evictIfNeeded() -> [Entry] {
        guard isOverLimit else {
            return []
        }
        let evictsFirst: ((key: Int, value: Entry), (key: Int, value: Entry)) -> Bool = { lhs, rhs in
            let lhsOrphaned = lhs.value.orphanedAt != nil
            let rhsOrphaned = rhs.value.orphanedAt != nil
            if lhsOrphaned != rhsOrphaned {
                return lhsOrphaned
            }
            return lhs.value.lastUsed < rhs.value.lastUsed
        }
        var released: [Entry] = []
        var first: (key: Int, value: Entry)?
        for candidate in entries where isEvictable(candidate.value) {
            if let current = first, !evictsFirst(candidate, current) {
                continue
            }
            first = candidate
        }
        if let first, let entry = removeEntry(first.key) {
            released.append(entry)
        }
        guard isOverLimit else {
            return released
        }
        for (key, entry) in entries.sorted(by: evictsFirst) {
            if !isOverLimit {
                break
            }
            if isEvictable(entry), let removed = removeEntry(key) {
                released.append(removed)
            }
        }
        return released
    }

    private func nextSweepDelay(now: CFAbsoluteTime) -> TimeInterval? {
        guard !entries.isEmpty else {
            return nil
        }
        var earliest = TimeInterval.infinity
        for entry in entries.values {
            earliest = min(earliest, (entry.lastUsed + idleTimeout) - now)
            if let orphanedAt = entry.orphanedAt {
                earliest = min(earliest, (orphanedAt + closedScopeGrace) - now)
            }
            if entry.image == nil, entry.store?.isPurged != false {
                earliest = 0
            } else if let image = entry.image, parksWhenIdle(entry, image) {
                earliest = min(earliest, (entry.lastUsed + volatileAfter) - now)
            }
        }
        guard earliest.isFinite else {
            return nil
        }
        return max(sweepInterval, max(0, earliest))
    }

    private func ensureSweepTimer(forDelay candidateDelay: TimeInterval) {
        guard !entries.isEmpty else {
            stopSweepTimer()
            return
        }
        guard candidateDelay.isFinite else {
            return
        }
        let delay = max(sweepInterval, max(0, candidateDelay))
        let targetWall = CFAbsoluteTimeGetCurrent() + delay
        if sweepTimer != nil, let scheduled = sweepScheduledAt, scheduled <= targetWall + 0.05 {
            return
        }
        armSweepTimer(delay: delay, targetWall: targetWall)
    }

    private func rescheduleSweepTimer(now: CFAbsoluteTime) {
        guard let delay = nextSweepDelay(now: now) else {
            stopSweepTimer()
            return
        }
        armSweepTimer(delay: delay, targetWall: CFAbsoluteTimeGetCurrent() + delay)
    }

    private func armSweepTimer(delay: TimeInterval, targetWall: CFAbsoluteTime) {
        let timer: DispatchSourceTimer
        if let existing = sweepTimer {
            timer = existing
        } else {
            let created = DispatchSource.makeTimerSource(queue: sweepQueue)
            created.setEventHandler { [weak self] in
                self?.sweep()
            }
            created.resume()
            sweepTimer = created
            timer = created
        }
        timer.schedule(deadline: .now() + delay, leeway: .milliseconds(Int(min(delay, 60) * 100)))
        sweepScheduledAt = targetWall
    }

    private func stopSweepTimer() {
        sweepTimer?.cancel()
        sweepTimer = nil
        sweepScheduledAt = nil
    }
}

extension LoomScopedImageCache {
    private static let registryLock = NSLock()
    private static var registry: [WeakCache] = []
    private static var nextScopeId: Int = 0
    private static var scopeKey: UInt8 = 0

    private static func register(_ cache: LoomScopedImageCache) {
        registryLock.lock()
        registry.removeAll(where: { $0.value == nil })
        registry.append(WeakCache(cache))
        registryLock.unlock()
    }

    private static var liveCaches: [LoomScopedImageCache] {
        registryLock.lock()
        defer { registryLock.unlock() }
        return registry.compactMap { $0.value }
    }

    @discardableResult
    public static func removeUnusedFromAll() -> Int {
        return liveCaches.reduce(0) { $0 + $1.removeUnused() }
    }

    public static func noteDisplayed(_ image: CGImage, in host: LoomHost) {
        let holders = liveCaches.filter { $0.contains(image) }
        guard !holders.isEmpty, let view = host as? NSView, let scope = displayScope(for: view) else {
            return
        }
        for cache in holders {
            cache.attach(image, to: scope.id)
        }
    }

    static func displayScope(for view: NSView) -> LoomImageDisplayScope? {
        guard let window = view.window else {
            return nil
        }
        var anchor: AnyObject = window
        var current: NSView? = view
        while let candidate = current {
            if candidate is NSScrollView {
                anchor = candidate
            }
            current = candidate.superview
        }
        if let scope = objc_getAssociatedObject(anchor, &scopeKey) as? LoomImageDisplayScope {
            return scope
        }
        registryLock.lock()
        nextScopeId += 1
        let scope = LoomImageDisplayScope(id: nextScopeId)
        registryLock.unlock()
        objc_setAssociatedObject(anchor, &scopeKey, scope, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return scope
    }

    fileprivate static func scopeClosed(_ scope: Int) {
        for cache in liveCaches {
            cache.closeScope(scope)
        }
    }
}
