import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class TextCacheLRUTests: XCTestCase {
    func key(_ text: String, size: CGFloat = 13, weight: String? = nil) -> TextKey {
        TextKey(text: text, font: FontSpec(size: size, weight: weight), lineLimit: 0, align: .start, strike: false, underline: false)
    }

    func layoutsFor(_ ts: TextSystem, _ k: TextKey) -> Int {
        let before = ts.layouts
        _ = ts.box(for: k)
        return ts.layouts - before
    }

    func testPrepareShapesOnlyWidthsNotCoveredByTheNaturalBox() throws {
        let ts = TextSystem(theme: .light)
        ts.sharedBoxes = nil
        var label = key("")
        label.spans = .list([
            .record(["text": .string("Several "), "color": .string("accent")]),
            .record(["text": .string("words on one line")]),
        ])
        ts.prepare([(label, [500, 300, 60])])
        XCTAssertEqual(ts.layouts, 2)
        let natural = try XCTUnwrap(ts.cachedBox(label, width: .greatestFiniteMagnitude))
        XCTAssertTrue(ts.cachedBox(label, width: 300) === natural)
        let narrow = try XCTUnwrap(ts.cachedBox(label, width: 60))
        XCTAssertGreaterThan(narrow.lines.count, 1)
    }

    func testEvictsTheLeastRecentlyUsedKey() {
        let ts = TextSystem(theme: .light)
        ts.sharedBoxes = nil
        ts.cacheLimit = 3
        for t in ["a", "b", "c"] { XCTAssertEqual(layoutsFor(ts, key(t)), 1) }
        XCTAssertEqual(layoutsFor(ts, key("a")), 0)
        XCTAssertEqual(layoutsFor(ts, key("d")), 1)
        XCTAssertEqual(ts.evictions, 1)
        XCTAssertEqual(layoutsFor(ts, key("a")), 0, "a was used after b, so b went first")
        XCTAssertEqual(layoutsFor(ts, key("c")), 0)
        XCTAssertEqual(layoutsFor(ts, key("d")), 0)
        XCTAssertEqual(layoutsFor(ts, key("b")), 1)
        XCTAssertEqual(ts.evictions, 2)
        XCTAssertEqual(layoutsFor(ts, key("a")), 1, "a was the oldest when b came back")
    }

    func testKeysThatHashAlikeStayDistinct() {
        let ts = TextSystem(theme: .light)
        let regular = ts.box(for: key("Same"))
        let bold = ts.box(for: key("Same", weight: "bold"))
        XCTAssertFalse(regular === bold)
        XCTAssertTrue(ts.box(for: key("Same")) === regular)
        XCTAssertTrue(ts.box(for: key("Same", weight: "bold")) === bold)
    }

    func testSlotsAreReusedAfterEviction() {
        let ts = TextSystem(theme: .light)
        ts.sharedBoxes = nil
        ts.cacheLimit = 8
        for i in 0..<2000 { _ = ts.box(for: key("t\(i)")) }
        XCTAssertEqual(ts.evictions, 1992)
        for i in 1992..<2000 { XCTAssertEqual(layoutsFor(ts, key("t\(i)")), 0) }
        ts.reset()
        XCTAssertEqual(layoutsFor(ts, key("t1999")), 1)
    }

    func testCountersWhileWarmingTextOnAnotherThread() {
        let ts = TextSystem(theme: .light)
        ts.sharedBoxes = nil
        let limit = 4
        ts.cacheLimit = limit
        let keys = (0..<128).map { key("warm \($0)") }
        let start = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            start.wait()
            ts.warm(keys)
            done.signal()
        }
        start.signal()

        var previous = [0, 0, 0]
        for _ in keys {
            let counts = [ts.layouts, ts.warmed, ts.evictions]
            XCTAssertTrue(zip(previous, counts).allSatisfy { $0.0 <= $0.1 })
            previous = counts
        }

        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(ts.layouts, keys.count)
        XCTAssertEqual(ts.warmed, keys.count)
        XCTAssertEqual(ts.evictions, keys.count - limit)
    }

    func testPaintOnlyKeyChangeKeepsTheWrappedBox() throws {
        let source = """
        state done = false
        state n = 0
        VStack(spacing: 2, alignment: .leading) {
            Text("\\(n) left").id("count")
            for i in range(20) key i { Text("Buy milk, bread and a few other things number \\(i)").strikethrough(done).frame(width: 90).id("t\\(i)") }
        }
        """
        let doc = try Document(data: LoomCompiler.compile(source).encoded())
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 320, height: 900))
        view.updateNow()
        view.runtime.set("done", .bool(true))
        view.runtime.set("n", .int(3))
        view.updateNow()
        var checked = 0
        view.runtime.root.forEachDescendant { e in
            guard e.style.id.hasPrefix("t"), let b = e.textLayout as? TextBox else { return }
            checked += 1
            XCTAssertLessThanOrEqual(b.size.width, e.frame.width + 0.5, e.style.id)
        }
        XCTAssertEqual(checked, 20)
    }

    func testContainerTransitionFindsItsOwnerAfterAChildSwap() throws {
        let source = """
        state page = 0
        ZStack {
            ZStack {
                if page == 0 { Rect().frame(width: 40, height: 40).fill(.accent) } else { Circle().frame(width: 40, height: 40).fill(.green) }
            }.background(.surface).contentTransition("pushFromLeft").id("box")
        }.clip()
        """
        let doc = try Document(data: LoomCompiler.compile(source).encoded())
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        view.updateNow()
        view.runtime.set("page", .int(1))
        view.updateNow()
        let layer = try XCTUnwrap(view.element(id: "box")?.renderObject as? CALayer)
        XCTAssertNotNil(layer.animation(forKey: kCATransition))
    }

    func testAHashedKeyMatchesAFreshOneAndForgetsItsHashWhenTheContentChanges() {
        let composed = key("Caf\u{E9}"), decomposed = key("Cafe\u{301}")
        XCTAssertEqual(composed.hashingContentOnce(), decomposed)
        XCTAssertEqual(composed.hashingContentOnce().hashValue, decomposed.hashValue)
        XCTAssertEqual(composed.hashingContentOnce().hashingContentOnce().hashValue, composed.hashValue)

        var changed = composed.hashingContentOnce()
        changed.text = "Tea"
        XCTAssertNil(changed.contentHash.value)
        XCTAssertEqual(changed.hashingContentOnce(), key("Tea"))
        XCTAssertEqual(changed.hashingContentOnce().hashValue, key("Tea").hashValue)

        changed = changed.hashingContentOnce()
        changed.spans = .list([.record(["text": "Tea"])])
        XCTAssertNil(changed.contentHash.value)
        XCTAssertNotEqual(changed, key("Tea"))
        XCTAssertEqual(changed.hashingContentOnce().hashValue, changed.hashValue)
    }
}
