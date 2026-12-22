import AppKit
import Metal
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@_spi(LoomTools) @testable import LoomUI

final class MetalGlassTextureCacheTests: XCTestCase {
    private func run(_ cache: inout LoomTextureCache<String>) {
        cache.complete(cache.submit())
    }

    func testEvictsTheLeastRecentlyUsedFirst() {
        var cache = LoomTextureCache<String>(floor: 30)
        for key in ["a", "b", "c"] { XCTAssertEqual(cache.insert(key, key, bytes: 10), []) }
        run(&cache)
        cache.beginPass()
        XCTAssertEqual(cache.value("a"), "a")
        run(&cache)
        cache.beginPass()
        XCTAssertEqual(cache.insert("d", "d", bytes: 10), ["b"])
        XCTAssertEqual(cache.bytes, 30)
    }

    func testKeepsWhatAnUnfinishedSubmissionUses() {
        var cache = LoomTextureCache<String>(floor: 10)
        _ = cache.insert("a", "a", bytes: 10)
        let first = cache.submit()
        cache.beginPass()
        cache.beginPass()
        _ = cache.insert("b", "b", bytes: 1)
        let second = cache.submit()
        _ = cache.insert("c", "c", bytes: 100)
        XCTAssertEqual(cache.count, 3)
        XCTAssertEqual(cache.removeIdle(), [])
        cache.complete(second)
        XCTAssertEqual(cache.removeIdle(), [])
        cache.complete(first)
        XCTAssertEqual(cache.removeIdle().sorted(), ["a", "b"])
        XCTAssertEqual(cache.value("c"), "c")
    }

    func testKeepsWhatABufferStillBeingEncodedUses() {
        var cache = LoomTextureCache<String>(floor: 10)
        let held = cache.submit()
        _ = cache.insert("a", "a", bytes: 10)
        cache.complete(cache.submit())
        cache.beginPass()
        cache.beginPass()
        XCTAssertEqual(cache.insert("b", "b", bytes: 10), [])
        XCTAssertEqual(cache.removeIdle(), [])
        cache.complete(held)
        XCTAssertEqual(cache.removeIdle(), ["a"])
    }

    func testBudgetFollowsWhatAPassUses() {
        var cache = LoomTextureCache<String>(floor: 10)
        for frame in 0..<4 {
            cache.beginPass()
            for i in 0..<20 {
                if cache.value("\(i)") == nil {
                    XCTAssertEqual(frame, 0)
                    XCTAssertEqual(cache.insert("\(i)", "\(i)", bytes: 10), [])
                }
                run(&cache)
            }
        }
        XCTAssertEqual(cache.bytes, 200)
        XCTAssertEqual(cache.budget, 400)
    }

    func testAChangingSizeStaysWithinTheBudget() {
        var cache = LoomTextureCache<String>(floor: 100)
        var evicted = 0
        for size in 0..<1000 {
            cache.beginPass()
            evicted += cache.insert("\(size)", "\(size)", bytes: 30).count
            run(&cache)
            XCTAssertLessThanOrEqual(cache.bytes, cache.budget)
        }
        XCTAssertEqual(evicted, 997)
        cache.beginPass()
        cache.beginPass()
        XCTAssertEqual(cache.removeIdle().count, 3)
        XCTAssertEqual(cache.bytes, 0)
    }

    func testGlassLooksTheSameAfterItsTexturesAreReleased() throws {
        guard LoomShaders.isAvailable, #available(macOS 10.14, *), let pipelines = LoomMetalGlassPipelines.shared else { throw XCTSkip("Metal glass pipelines unavailable") }
        let saved = (LoomMetalGlass.enabled, LoomMetalGlass.reduceTransparency, LoomMetalGlass.stills)
        LoomMetalGlass.enabled = true
        LoomMetalGlass.reduceTransparency = { false }
        LoomMetalGlass.stills = false
        defer { (LoomMetalGlass.enabled, LoomMetalGlass.reduceTransparency, LoomMetalGlass.stills) = saved }
        let source = """
        ZStack(alignment: .topLeading) {
            HStack(spacing: 0) { for i in range(20) key i { Rect().fill(i % 2 == 0 ? "#1E6FD9" : "#F2B705").frame(width: 20, height: 300) } }
            ZStack {}.frame(width: 160, height: 100).glass(radius: 20).offset(x: 60, y: 60).id("a")
            ZStack {}.frame(width: 160, height: 100).glass(radius: 20).offset(x: 130, y: 110).id("b")
        }.frame(width: 400, height: 300)
        """
        let document = try Document(data: LoomCompiler.compile(source).encoded())
        let view = LoomView(document: document, theme: LoomTheme.light, frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        view.updateNow()
        var found: [LoomMetalGlassGroup] = []
        view.runtime.root.forEachDescendant { element in
            if let group = (element.renderObject as? LoomLayer)?.surface?.metalGlass?.group { found.append(group) }
        }
        XCTAssertEqual(found.count, 2)
        func pictures() throws -> [Data] {
            for group in found { group.dirty = true }
            view.renderer.drawMetalGlass(still: false)
            for _ in 0..<200 where found.contains(where: { $0.inFlight > 0 }) { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            return try found.map { try XCTUnwrap(LoomShaders.readBack(try XCTUnwrap($0.latest?.texture))?.dataProvider?.data) as Data }
        }
        _ = try pictures()
        let before = try pictures()
        pipelines.releaseIdle()
        XCTAssertEqual(pipelines.textures.count, 0)
        XCTAssertEqual(try pictures(), before)
    }

    func testAnIdlePipelineReleasesItsTexturesByItself() throws {
        guard LoomShaders.isAvailable, #available(macOS 10.14, *), let pipelines = LoomMetalGlassPipelines.shared else { throw XCTSkip("Metal glass pipelines unavailable") }
        let saved = LoomMetalGlassPipelines.idleRelease
        LoomMetalGlassPipelines.idleRelease = 0.1
        defer { LoomMetalGlassPipelines.idleRelease = saved }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: saved + 0.5))
        pipelines.purge()
        XCTAssertNotNil(pipelines.cached("test", 64, 64, .bgra8Unorm))
        pipelines.submit(try XCTUnwrap(pipelines.queue.makeCommandBuffer()))
        XCTAssertEqual(pipelines.textures.count, 1)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))
        XCTAssertEqual(pipelines.textures.count, 0)
    }

    func testReleasedTexturesAreMadeAgain() throws {
        guard LoomShaders.isAvailable, #available(macOS 10.14, *), let pipelines = LoomMetalGlassPipelines.shared else { throw XCTSkip("Metal glass pipelines unavailable") }
        pipelines.purge()
        for width in 0..<300 {
            pipelines.beginPass()
            XCTAssertNotNil(pipelines.cached("test", 400 + width, 300, .bgra8Unorm))
            let commands = try XCTUnwrap(pipelines.queue.makeCommandBuffer())
            pipelines.finish(commands)
        }
        XCTAssertLessThanOrEqual(pipelines.textures.bytes, pipelines.textures.budget)
        XCTAssertLessThan(pipelines.textures.count, 60)
        pipelines.releaseIdle()
        XCTAssertEqual(pipelines.textures.count, 0)
        XCTAssertNotNil(pipelines.cached("test", 400, 300, .bgra8Unorm))
        pipelines.purge()
    }
}
