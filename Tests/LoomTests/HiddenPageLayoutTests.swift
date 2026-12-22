import XCTest
@testable import LoomCompiler
@testable import LoomCore

final class HiddenPageLayoutTests: XCTestCase {
    typealias Fuzz = RelayoutFuzzTests

    private struct Side {
        let runtime: LoomRuntime
        let measurer = Fuzz.Measurer()
        let engine: LayoutEngine

        init(_ document: Document, holds: Bool = true, state: [String: Value] = [:]) {
            runtime = LoomRuntime(document: document, initialState: state)
            engine = LayoutEngine(measurer: measurer)
            engine.holdsHiddenPages = holds
        }

        func pager() -> Element? {
            func find(_ e: Element) -> Element? {
                if e.isPager { return e }
                for c in e.children { if let found = find(c) { return found } }
                return nil
            }
            return find(runtime.root)
        }

        func layout(_ size: CGSize) {
            _ = runtime.flush()
            engine.layout(runtime.root, in: size)
            Fuzz.settle(runtime.root)
        }

        func shownPages() -> Fuzz.Shot {
            var shot = Fuzz.Shot()
            guard let pager = pager() else { return shot }
            shot.frames.append(pager.frame)
            shot.content.append(pager.contentSize)
            for page in pager.layoutChildren where pager.pageAttached(page) { Fuzz.shot(page, &shot, measurer) }
            return shot
        }
    }

    private static func source(_ seed: UInt64, natural: Bool) -> String {
        let pages = (0..<3).map { page in
            Fuzz.FNode(.block, page == 1 ? "ScrollView" : "VStack(spacing: 4)", kids: [Fuzz.tree(seed: seed &* 3 &+ UInt64(page))])
        }
        let pager = Fuzz.FNode(.block, "Pager(selection: page)", mods: natural ? [] : [".grow()"], kids: pages)
        let column = Fuzz.FNode(.block, "VStack(spacing: 0)", kids: [Fuzz.FNode(.leaf, "Text(s0)"), pager])
        return "state page = 0\n" + Fuzz.source(natural ? Fuzz.FNode(.block, "ScrollView", kids: [column]) : column)
    }

    private static func run(_ seed: UInt64, natural: Bool, steps: Int, saved: inout Int) -> String? {
        let text = source(seed, natural: natural)
        guard let document = try? LoomCompiler.compile(text) else { return nil }
        let live = Side(document)
        let names = Fuzz.names()
        var state: [String: Value] = ["page": .int(0)]
        for name in names { state[name] = live.runtime.value(of: name) }
        let eager = Side(document, holds: false)
        var gen = Fuzz.Generator(state: 0x9a6e_0000_1234_5678 &+ seed &* 0x2545_f491_4f6c_dd1d)
        var size = CGSize(width: 320, height: 500)
        live.layout(size)
        eager.layout(size)
        for step in 0..<steps {
            switch gen.next(12) {
            case 0: size.width = gen.pick([90, 150, 233.5, 320, 500])
            case 1: size.height = gen.pick([260, 500, 800])
            case 2, 3:
                state["page"] = .int(gen.next(3))
            case 4:
                live.pager()?.pagerKeep = -1
                eager.pager()?.pagerKeep = -1
            case 5:
                let neighbor = gen.next(3)
                live.pager()?.pagerKeep = neighbor
                eager.pager()?.pagerKeep = neighbor
            default:
                let name = gen.pick(names)
                state[name] = Fuzz.randomValue(name, &gen)
            }
            for (name, value) in state where live.runtime.value(of: name) != value {
                live.runtime.set(name, value)
                eager.runtime.set(name, value)
            }
            live.layout(size)
            eager.layout(size)
            let fresh = Side(document, holds: false, state: state)
            fresh.pager()?.pagerKeep = live.pager()?.pagerKeep ?? -1
            fresh.layout(size)
            let expected = fresh.shownPages()
            guard live.shownPages() == expected || eager.shownPages() != expected else {
                return "seed \(seed) step \(step) size \(size): \(LayoutWorkFuzzTests.firstDifference(live.shownPages(), expected))\n\(text)"
            }
        }
        saved += eager.engine.measureCount - live.engine.measureCount
        return nil
    }

    func testHoldingHiddenPagesNeverChangesAShownPageOfARandomPager() {
        let seeds = Int(ProcessInfo.processInfo.environment["HIDDEN_PAGE_FUZZ_SEEDS"] ?? "") ?? 120
        var saved = 0
        for natural in [false, true] {
            var failures = 0
            for seed in 0..<UInt64(seeds) {
                if let failure = HiddenPageLayoutTests.run(seed, natural: natural, steps: 60, saved: &saved) {
                    failures += 1
                    if failures <= 2 { XCTFail(failure) }
                }
            }
            XCTAssertEqual(failures, 0, "natural height \(natural)")
        }
        XCTAssertGreaterThan(saved, 0)
    }

    private static let rows = """
    state page = 0
    state first = "short"
    state second = "short"
    Pager(selection: page) {
        ScrollView { VStack(spacing: 0) { HStack { Text(first) }; HStack { Text("below the first") } } }.id("one")
        ScrollView { VStack(spacing: 0) { HStack { Text(second) }; HStack { Text("below the second") } } }.id("two")
        ScrollView { VStack(spacing: 0) { HStack { Text(second) } } }.id("three")
    }
    """

    private let long = "one two three four five six seven eight nine ten eleven twelve"

    private func texts(_ page: Element) -> [Element] {
        var out: [Element] = []
        page.forEachDescendant { if $0.kind == .text { out.append($0) } }
        return out
    }

    func testAChangeOnAHiddenPageIsMeasuredOnceWhenThePageShows() throws {
        let side = Side(try LoomCompiler.compile(Self.rows))
        let size = CGSize(width: 120, height: 200)
        side.layout(size)
        let pager = try XCTUnwrap(side.pager())
        let two = pager.layoutChildren[1]
        let before = two.contentSize.height
        let calls = side.measurer.calls
        for i in 0..<20 {
            side.runtime.set("second", .string(long + " \(i)"))
            side.layout(size)
        }
        XCTAssertEqual(side.measurer.calls, calls)
        XCTAssertEqual(side.runtime.root.heldLayouts.count, 2)
        XCTAssertEqual(two.contentSize.height, before)
        side.runtime.set("page", .int(1))
        side.layout(size)
        XCTAssertGreaterThan(two.contentSize.height, before)
        XCTAssertEqual(texts(two)[1].layoutParent?.frame.minY, texts(two)[0].layoutParent?.frame.maxY)
        XCTAssertFalse(texts(two)[0].layoutParent?.layoutHeld ?? true)
        side.runtime.set("second", .string("short"))
        side.layout(size)
        XCTAssertEqual(two.contentSize.height, before)
    }

    func testAChangeArrivingWithTheSelectionLaysOutTheLeavingPage() throws {
        let side = Side(try LoomCompiler.compile(Self.rows))
        let size = CGSize(width: 120, height: 200)
        side.layout(size)
        let one = try XCTUnwrap(side.pager()).layoutChildren[0]
        let before = one.contentSize.height
        side.runtime.set("first", .string(long))
        side.runtime.set("page", .int(1))
        side.layout(size)
        XCTAssertGreaterThan(one.contentSize.height, before)
    }

    func testRemovedRowsDoNotStayHeld() throws {
        let side = Side(try LoomCompiler.compile("""
        state page = 0
        state shown = true
        state label = "short"
        Pager(selection: page) {
            Text("one")
            VStack(spacing: 0) { if shown { HStack { Text(label) } }; Text("end") }
        }
        """))
        let size = CGSize(width: 120, height: 200)
        side.layout(size)
        weak var row: Element?
        try autoreleasepool {
            let page = try XCTUnwrap(side.pager()).layoutChildren[1]
            row = page.layoutChildren[0]
            side.runtime.set("label", .string(long))
            side.layout(size)
            XCTAssertEqual(side.runtime.root.heldLayouts.count, 1)
        }
        side.runtime.set("shown", .bool(false))
        side.layout(size)
        side.runtime.set("page", .int(1))
        side.layout(size)
        XCTAssertTrue(side.runtime.root.heldLayouts.isEmpty)
        XCTAssertNil(row)
        XCTAssertEqual(try XCTUnwrap(side.pager()).layoutChildren[1].layoutChildren.count, 1)
    }
}
