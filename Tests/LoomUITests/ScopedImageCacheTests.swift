import AppKit
import XCTest
@testable import LoomUI

private final class CacheClock {
    var now: CFAbsoluteTime = 1000
}

private func pixels(_ image: CGImage) -> Data {
    (image.dataProvider?.data as Data?) ?? Data()
}

private func filledImage(side: Int, seed: UInt8) -> CGImage {
    let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    for y in 0..<side {
        let shade = CGFloat((Int(seed) * 37 + y * 11) % 255) / 255
        context.setFillColor(red: shade, green: 1 - shade, blue: CGFloat(seed) / 255, alpha: 1)
        context.fill(CGRect(x: 0, y: y, width: side, height: 1))
    }
    return context.makeImage()!
}

private func footprintBytes() -> Int? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/footprint")
    let report = FileManager.default.temporaryDirectory.appendingPathComponent("loom-footprint-\(getpid()).json")
    process.arguments = ["-j", report.path, "\(getpid())"]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return nil }
    process.waitUntilExit()
    defer { try? FileManager.default.removeItem(at: report) }
    guard let data = try? Data(contentsOf: report), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let processes = json["processes"] as? [[String: Any]], let footprint = processes.first?["footprint"] as? Int else { return nil }
    return footprint
}

final class ScopedImageCacheTests: XCTestCase {
    private func makeCache(_ clock: CacheClock, countLimit: Int = 100, byteLimit: Int = 64 << 20, idleTimeout: TimeInterval = 600, grace: TimeInterval = 15, volatileAfter: TimeInterval = 30) -> LoomScopedImageCache {
        LoomScopedImageCache(countLimit: countLimit, byteLimit: byteLimit, idleTimeout: idleTimeout, closedScopeGrace: grace, volatileAfter: volatileAfter, sweepInterval: 3600, clock: { clock.now })
    }

    private func insert(_ cache: LoomScopedImageCache, key: Int, side: Int = 128) -> Data {
        let image = filledImage(side: side, seed: UInt8(key % 250))
        let bytes = pixels(image)
        cache.setImage(image, sampleBuffer: nil, forKey: key)
        return bytes
    }

    func testLimitsEvictTheLeastRecentlyUsed() {
        let clock = CacheClock()
        let cache = makeCache(clock, countLimit: 3)
        for key in 0..<3 {
            _ = insert(cache, key: key, side: 8)
            clock.now += 1
        }
        _ = cache.image(forKey: 0)
        clock.now += 1
        _ = insert(cache, key: 3, side: 8)
        XCTAssertNotNil(cache.image(forKey: 0))
        XCTAssertNil(cache.image(forKey: 1))
        XCTAssertEqual(cache.count, 3)
    }

    func testIdleEntriesExpireAndReadsKeepThemAlive() {
        let clock = CacheClock()
        let cache = makeCache(clock, idleTimeout: 60, volatileAfter: .infinity)
        _ = insert(cache, key: 1, side: 8)
        _ = insert(cache, key: 2, side: 8)
        clock.now += 40
        _ = cache.image(forKey: 1)
        clock.now += 30
        cache.sweep()
        XCTAssertNotNil(cache.image(forKey: 1))
        XCTAssertNil(cache.image(forKey: 2))
    }

    func testRemoveUnusedReleasesAnImageStoredUnderTwoKeys() {
        let cache = makeCache(CacheClock())
        var held: CGImage? = filledImage(side: 8, seed: 1)
        cache.setImage(held!, sampleBuffer: nil, forKey: 1)
        cache.setImage(held!, sampleBuffer: nil, forKey: 2)
        _ = cache.removeUnused()
        XCTAssertEqual(cache.count, 2)
        held = nil
        _ = cache.removeUnused()
        XCTAssertEqual(cache.count, 0)
    }

    func testIdleSolelyOwnedEntryGoesVolatileAndComesBackIdentical() {
        let clock = CacheClock()
        let cache = makeCache(clock)
        let original = insert(cache, key: 1)
        clock.now += 31
        cache.sweep()
        XCTAssertTrue(cache.isVolatile(forKey: 1))
        XCTAssertEqual(cache.residentCost, 0)
        let restored = cache.image(forKey: 1)
        XCTAssertNotNil(restored)
        XCTAssertFalse(cache.isVolatile(forKey: 1))
        XCTAssertEqual(pixels(restored!.0), original)
        XCTAssertEqual(cache.residentCost, original.count)
    }

    func testImageHeldElsewhereStaysResident() {
        let clock = CacheClock()
        let cache = makeCache(clock)
        _ = insert(cache, key: 1)
        let held = cache.image(forKey: 1)
        clock.now += 31
        cache.sweep()
        XCTAssertFalse(cache.isVolatile(forKey: 1))
        withExtendedLifetime(held) {}
    }

    func testPurgedEntryIsAMissAndCanBeRefilled() {
        let clock = CacheClock()
        let cache = makeCache(clock)
        _ = insert(cache, key: 1)
        clock.now += 31
        cache.sweep()
        cache.simulatePurge(forKey: 1)
        XCTAssertNil(cache.image(forKey: 1))
        XCTAssertEqual(cache.count, 0)
        let refilled = insert(cache, key: 1)
        XCTAssertEqual(cache.image(forKey: 1).map { pixels($0.0) }, refilled)
    }

    func testSmallEntriesShareRegionsAndComeBackIdentical() {
        let clock = CacheClock()
        let cache = makeCache(clock, countLimit: 10000)
        let originals = (0..<120).map { insert(cache, key: $0, side: 32) }
        clock.now += 31
        cache.sweep()
        XCTAssertEqual(cache.volatileCount, 120)
        XCTAssertLessThanOrEqual(cache.volatileRegionCount, 120 * 32 * 32 * 4 / LoomPurgeableImages.sharedRegionLimit + 1)
        for key in [0, 57, 119] {
            XCTAssertEqual(cache.image(forKey: key).map { pixels($0.0) }, originals[key])
        }
        cache.simulatePurge(forKey: 1)
        XCTAssertNil(cache.image(forKey: 1))
    }

    func testRemoveUnusedFreesSmallImagesAndParksLargeOnes() {
        let clock = CacheClock()
        let cache = makeCache(clock)
        _ = insert(cache, key: 1, side: 128)
        _ = insert(cache, key: 2, side: 8)
        let freed = cache.removeUnused()
        XCTAssertEqual(freed, 8 * 8 * 4)
        XCTAssertTrue(cache.isVolatile(forKey: 1))
        XCTAssertNil(cache.image(forKey: 2))
    }

    func testOddFormatsStayResident() {
        let clock = CacheClock()
        let cache = makeCache(clock)
        let gray = CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 128, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        cache.setImage(gray.makeImage()!, sampleBuffer: nil, forKey: 1)
        clock.now += 31
        cache.sweep()
        XCTAssertFalse(cache.isVolatile(forKey: 1))
        XCTAssertNotNil(cache.image(forKey: 1))
    }

    @MainActor func testClosedScreenReleasesItsImagesAfterTheGrace() {
        let clock = CacheClock()
        let cache = makeCache(clock, grace: 0, volatileAfter: .infinity)
        let image = filledImage(side: 8, seed: 3)
        cache.setImage(image, sampleBuffer: nil, forKey: 1)
        autoreleasepool {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            let scroll = NSScrollView(frame: window.contentView!.bounds)
            let row = NSView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
            scroll.documentView = row
            window.contentView!.addSubview(scroll)
            LoomScopedImageCache.noteDisplayed(image, in: row)
            XCTAssertNotNil(cache.image(forKey: 1))
            scroll.removeFromSuperview()
            window.close()
        }
        XCTAssertNil(cache.image(forKey: 1))
    }

    func testRemoveUnusedFromAllReachesEveryLiveCache() {
        let clock = CacheClock()
        let first = makeCache(clock)
        let second = makeCache(clock)
        _ = insert(first, key: 1, side: 8)
        _ = insert(second, key: 1, side: 8)
        XCTAssertGreaterThanOrEqual(LoomScopedImageCache.removeUnusedFromAll(), 2 * 8 * 8 * 4)
        XCTAssertEqual(first.count + second.count, 0)
    }

    func testConcurrentAccessKeepsPixelsIntact() {
        let clock = CacheClock()
        let cache = makeCache(clock, countLimit: 40, byteLimit: 64 * 64 * 4 * 32)
        let originals = (0..<64).map { pixels(filledImage(side: 64, seed: UInt8($0))) }
        DispatchQueue.concurrentPerform(iterations: 8) { worker in
            for step in 0..<400 {
                let key = (worker * 31 + step * 7) % 64
                switch step % 4 {
                case 0: cache.setImage(filledImage(side: 64, seed: UInt8(key)), sampleBuffer: nil, forKey: key)
                case 1: _ = cache.removeUnused()
                default:
                    if let image = cache.image(forKey: key) {
                        XCTAssertEqual(pixels(image.0), originals[key])
                    }
                }
            }
        }
    }
    func testParkedImagesStayOutOfTheFootprint() throws {
        let images = (0..<24).map { filledImage(side: 512, seed: UInt8($0)) }
        let bytes = images.count * 512 * 512 * 4
        let sources = images.map { ($0, pixels($0)) }
        guard let before = footprintBytes() else { throw XCTSkip("footprint is unavailable") }
        let stores = sources.compactMap { LoomPurgeableImages(copying: [$0]) }
        guard let after = footprintBytes() else { throw XCTSkip("footprint is unavailable") }
        XCTAssertEqual(stores.count, images.count)
        XCTAssertLessThan(after - before, bytes / 10, "parked copies of \(bytes >> 20) MB must not count")
        XCTAssertEqual(stores[3].makeImage().map(pixels), sources[3].1)
    }
}
