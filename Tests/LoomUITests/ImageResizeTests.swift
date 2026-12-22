import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class ImageResizeTests: XCTestCase {
    private var now: CFTimeInterval = 100

    private let source = """
    state columns = 4
    state renamed = -1
    ScrollView {
        LazyGrid(columns: columns, spacing: 0, rowSpacing: 0) {
            for i in range(400) key i {
                Image(i == renamed ? "peer:renamed" : "peer:\\(i)").frame(width: 400 / columns, height: 400 / columns).id("tile\\(i)")
            }
        }
    }.id("scroll")
    """

    private func grid(_ images: LoomImageSource) throws -> LoomView {
        try make(source, NSRect(x: 0, y: 0, width: 400, height: 400), images)
    }

    private func make(_ source: String, _ frame: NSRect, _ images: LoomImageSource) throws -> LoomView {
        let view = LoomView(document: try LoomCompiler.compile(source), frame: frame, images: images)
        view.renderer.imageResizeClock = { [unowned self] in now }
        view.updateNow()
        prefetch(view)
        return view
    }

    private func prefetch(_ view: LoomView) {
        let deadline = Date(timeIntervalSinceNow: 5)
        while view.hasPendingPrefetch, Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005)) }
        XCTAssertFalse(view.hasPendingPrefetch)
    }

    private func setColumns(_ columns: Int, _ view: LoomView) {
        view.runtime.set("columns", .int(columns))
        view.updateNow()
        prefetch(view)
    }

    private func layer(_ index: Int, _ view: LoomView) -> ImageLayer? {
        view.element(id: "tile\(index)")?.renderObject as? ImageLayer
    }

    private func created(_ view: LoomView) -> [Int] { (0..<400).filter { layer($0, view) != nil } }

    private func isNear(_ index: Int, columns: Int, offset: CGFloat = 0, margin: CGFloat = 200) -> Bool {
        let side = 400 / CGFloat(columns)
        let top = CGFloat(index / columns) * side
        return top < offset + 400 + margin && top + side > offset - margin
    }

    private func names(_ images: FakeImageSource) -> [String] { images.loads.map(\.name).sorted() }

    private func names(_ tiles: [Int]) -> [String] { tiles.map { "peer:\($0)" }.sorted() }

    private func passThePause(_ view: LoomView) {
        now += Renderer.imageResizePause
        view.renderer.updatePostponedImages()
    }

    func testTilesAwayFromTheScreenKeepTheirPictureUntilTheGridStopsResizing() throws {
        let images = FakeImageSource()
        let view = try grid(images)
        let before = Set(created(view))
        images.loads = []
        setColumns(2, view)
        let tiles = created(view)
        let waiting = tiles.filter { !isNear($0, columns: 2, margin: before.contains($0) ? 0 : 200) }
        XCTAssertTrue(waiting.contains { isNear($0, columns: 2) })
        XCTAssertTrue(waiting.contains { !isNear($0, columns: 2) })
        XCTAssertEqual(names(images), names(tiles.filter { !waiting.contains($0) }))
        for index in waiting where before.contains(index) {
            XCTAssertTrue(layer(index, view)?.contents as AnyObject? === FakeImageSource.image("peer:\(index)"), "tile \(index)")
        }

        passThePause(view)
        XCTAssertEqual(names(images), names(tiles))
        XCTAssertTrue(images.loads.allSatisfy { $0.size == CGSize(width: 200, height: 200) })
    }

    private func gridWithTilesThatStayAway(_ images: FakeImageSource) throws -> (view: LoomView, away: [Int]) {
        let view = try grid(images)
        setColumns(6, view)
        passThePause(view)
        let away = created(view).filter { !isNear($0, columns: 6) && !isNear($0, columns: 5) && $0 < 60 }
        XCTAssertFalse(away.isEmpty)
        images.loads = []
        return (view, away)
    }

    func testAPassingSizeIsNeverAskedForAwayFromTheScreen() throws {
        let images = FakeImageSource()
        let (view, away) = try gridWithTilesThatStayAway(images)
        for columns in [5, 6, 5] { setColumns(columns, view) }
        XCTAssertTrue(Set(names(images)).isDisjoint(with: names(away)))
        passThePause(view)
        for index in away { XCTAssertEqual(images.loads.filter { $0.name == "peer:\(index)" }.map(\.size.width), [80]) }
    }

    func testATileThatReturnsToItsSizeKeepsItsPicture() throws {
        let images = FakeImageSource()
        let (view, away) = try gridWithTilesThatStayAway(images)
        setColumns(5, view)
        setColumns(6, view)
        passThePause(view)
        XCTAssertTrue(Set(names(images)).isDisjoint(with: names(away)))
        for index in away { XCTAssertTrue(layer(index, view)?.contents as AnyObject? === FakeImageSource.image("peer:\(index)")) }
    }

    func testScrollingToATileLoadsItsNewSizeAtOnce() throws {
        let images = FakeImageSource()
        let view = try grid(images)
        setColumns(2, view)
        let index = try XCTUnwrap(created(view).last { !isNear($0, columns: 2) })
        images.loads = []
        let scroll = try XCTUnwrap(view.element(id: "scroll"))
        view.scroll(scroll, by: CGFloat(index / 2) * 200)
        let load = try XCTUnwrap(images.loads.first { $0.name == "peer:\(index)" })
        XCTAssertEqual(load.size.width, 200)
        XCTAssertTrue(images.loads.allSatisfy { load in (0..<400).contains { load.name == "peer:\($0)" && isNear($0, columns: 2, offset: scroll.scrollOffset.y) } })
    }

    func testAScrollThatRendersNothingLoadsTheNewSizeAtOnce() throws {
        let images = FakeImageSource()
        let view = try make("""
        state side = 40
        ScrollView {
            LazyVStack(spacing: 0) {
                for i in range(200) key i { HStack { Image("peer:\\(i)").frame(width: side, height: 40).id("tile\\(i)") }.frame(height: 50) }
            }
        }.id("scroll")
        """, NSRect(x: 0, y: 0, width: 400, height: 400), images)
        view.runtime.set("side", .int(80))
        view.updateNow()
        prefetch(view)
        let waiting = created(view).filter { index in !images.loads.contains { $0.name == "peer:\(index)" && $0.size.width == 80 } }
        XCTAssertEqual(waiting, created(view).filter { $0 * 50 + 5 >= 400 })
        XCTAssertGreaterThan(waiting.count, 2)
        let scroll = try XCTUnwrap(view.element(id: "scroll"))
        let renders = (view.renderer.renders, view.renderer.scopedRenders)
        images.loads = []
        view.scroll(scroll, by: 60)
        XCTAssertEqual(view.renderer.renders, renders.0)
        XCTAssertEqual(view.renderer.scopedRenders, renders.1)
        XCTAssertEqual(names(images), names(Array(waiting.prefix(2))))
        XCTAssertTrue(images.loads.allSatisfy { $0.size.width == 80 })
    }

    func testWaitingPicturesLoadByThemselvesAndStayBehindTheVisibleOnes() throws {
        let images = PrioritySource()
        let view = try grid(images)
        view.renderer.imageResizeClock = CACurrentMediaTime
        images.visible = [:]
        setColumns(2, view)
        let far = created(view).filter { !isNear($0, columns: 2) }
        XCTAssertFalse(far.isEmpty)
        let deadline = Date(timeIntervalSinceNow: 5)
        while !far.allSatisfy({ images.visible["peer:\($0)"] != nil }), Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        XCTAssertEqual(far.map { images.visible["peer:\($0)"] }, far.map { _ in false })
        XCTAssertEqual(images.visible["peer:0"], true)
    }

    private final class PrioritySource: LoomImageSource {
        var visible: [String: Bool] = [:]

        func handles(_ name: String) -> Bool { name.hasPrefix("peer:") }

        func loadImage(_ name: String, size: CGSize, scale: CGFloat, update: @escaping (CGImage?, Bool) -> Void) -> LoomImageRequest? {
            LoomImageRequest(priority: { [weak self] in
                self?.visible[name] = $0
                return true
            }, cancel: {})
        }
    }

    func testAnotherPictureIsAskedForAtOnce() throws {
        let images = FakeImageSource()
        let view = try grid(images)
        setColumns(2, view)
        let index = try XCTUnwrap(created(view).last { !isNear($0, columns: 2) })
        images.loads = []
        view.runtime.set("renamed", .int(index))
        view.updateNow()
        XCTAssertEqual(names(images), ["peer:renamed"])
        passThePause(view)
        XCTAssertEqual(images.loads.filter { $0.name == "peer:renamed" }.count, 1)
    }

    func testARecreatedTileAwayFromTheScreenShowsItsOldPictureWhileItWaits() throws {
        let images = FakeImageSource()
        let view = try make("""
        state large = false
        VStack(spacing: 0) {
            Rect().frame(width: 100, height: 800)
            if large {
                Image("peer:1").frame(width: 80, height: 80).id("picture")
            } else {
                ZStack { Image("peer:1").frame(width: 40, height: 40).id("picture") }
            }
        }
        """, NSRect(x: 0, y: 0, width: 100, height: 100), images)
        XCTAssertEqual(images.loads.map(\.size.width), [40])
        view.runtime.set("large", .bool(true))
        view.updateNow()
        let picture = try XCTUnwrap(view.element(id: "picture")?.renderObject as? ImageLayer)
        XCTAssertTrue(picture.contents as AnyObject? === FakeImageSource.image("peer:1"))
        XCTAssertEqual(images.loads.map(\.size.width), [40])
        passThePause(view)
        XCTAssertEqual(images.loads.map(\.size.width), [40, 80])
        XCTAssertTrue(picture.contents as AnyObject? === FakeImageSource.image("peer:1"))
    }

    func testRowsCreatedWhileTheGridResizesWaitForTheScreen() throws {
        let images = FakeImageSource()
        let view = try grid(images)
        setColumns(8, view)
        setColumns(9, view)
        images.loads = []
        let before = Set(created(view))
        setColumns(10, view)
        let fresh = created(view).filter { !before.contains($0) && !isNear($0, columns: 10) }
        XCTAssertFalse(fresh.isEmpty)
        XCTAssertTrue(Set(names(images)).isDisjoint(with: names(fresh)))
        passThePause(view)
        for index in fresh { XCTAssertEqual(images.loads.filter { $0.name == "peer:\(index)" }.map(\.size.width), [40]) }
    }

    func testAPictureThatResizesOnTheScreenDoesNotHoldBackNewRows() throws {
        let images = FakeImageSource()
        let view = try make("""
        state side = 100
        state shows = false
        VStack(spacing: 0) {
            Image("peer:header").frame(width: side, height: side)
            Rect().frame(width: 100, height: 900)
            if shows { Image("peer:row").frame(width: 40, height: 40) }
        }
        """, NSRect(x: 0, y: 0, width: 200, height: 200), images)
        view.runtime.set("side", .int(90))
        view.updateNow()
        XCTAssertEqual(images.loads.map(\.size.width), [100, 90])
        view.runtime.set("side", .int(80))
        view.runtime.set("shows", .bool(true))
        view.updateNow()
        XCTAssertEqual(names(images), ["peer:header", "peer:header", "peer:header", "peer:row"])
    }

    func testAGridThatDoesNotResizeLoadsNewRowsAtOnce() throws {
        let images = FakeImageSource()
        let view = try grid(images)
        XCTAssertEqual(names(images), names(created(view)))
        images.loads = []
        let scroll = try XCTUnwrap(view.element(id: "scroll"))
        let before = Set(created(view))
        view.scroll(scroll, by: 900)
        let fresh = created(view).filter { !before.contains($0) }
        XCTAssertFalse(fresh.isEmpty)
        XCTAssertTrue(Set(names(images)).isSuperset(of: names(fresh)))
    }
}
