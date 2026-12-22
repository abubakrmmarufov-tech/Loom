import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class HorizontalListTests: XCTestCase {
    static let source = """
    state items = []
    ScrollView(.horizontal) {
        List(.horizontal, spacing: 4) {
            for item in items key item.id {
                Rect().fill("#336699").frame(width: item.w).fillHeight()
            }
        }
    }.frame(width: 400, height: 80)
    """

    static func items(_ n: Int, width: (Int) -> Double = { _ in 60 }) -> Value {
        .list((0..<n).map { .record(["id": .int($0), "w": .double(width($0))]) })
    }

    func make(_ items: Value, rightToLeft: Bool = false) throws -> (LoomView, NSWindow) {
        let doc = try Document(data: LoomCompiler.compile(Self.source).encoded())
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 400, height: 80))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        if rightToLeft { view.userInterfaceLayoutDirection = .rightToLeft }
        view.runtime.set("items", items)
        view.updateNow()
        return (view, window)
    }

    func strip(_ view: LoomView) -> Element? {
        func find(_ e: Element) -> Element? {
            if e.kind == .hscroll { return e }
            for c in e.children { if let f = find(c) { return f } }
            return nil
        }
        return find(view.runtime.root)
    }

    func testCompilesToAHorizontalList() throws {
        let doc = try LoomCompiler.compile(Self.source)
        XCTAssertTrue(doc.nodes.contains { $0.kind == .hlist })
        XCTAssertFalse(doc.nodes.contains { $0.kind == .list })
        let lazy = try LoomCompiler.compile("ScrollView(.horizontal) { LazyHStack { for i in range(3) { Rect() } } }")
        XCTAssertTrue(lazy.nodes.contains { $0.kind == .hlist })
    }

    func testOnlyVisibleColumnsAreRealised() throws {
        let (view, window) = try make(Self.items(10_000))
        defer { window.close() }
        let fe = try XCTUnwrap(view.runtime.lazyForEaches.first)
        XCTAssertEqual(fe.rowCount, 10_000)
        XCTAssertLessThan(fe.children.count, 40)
        XCTAssertEqual(fe.rowOffsets[1], 64)
        let s = try XCTUnwrap(strip(view))
        XCTAssertEqual(s.contentSize.width, 10_000 * 64 - 4, accuracy: 0.5)
        let row = try XCTUnwrap(fe.lazyRows?[2])
        XCTAssertEqual(row.children.first?.frame, CGRect(x: 128, y: 0, width: 60, height: 80))
    }

    func testScrollingRealisesAndReleasesColumns() throws {
        let (view, window) = try make(Self.items(10_000))
        defer { window.close() }
        let fe = try XCTUnwrap(view.runtime.lazyForEaches.first)
        let s = try XCTUnwrap(strip(view))
        view.scroll(s, byX: 64 * 5_000)
        for _ in 0..<20 { view.scroll(s, byX: 1) }
        let deadline = Date().addingTimeInterval(5)
        while view.hasPendingPrefetch && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005))
        }
        XCTAssertFalse(view.hasPendingPrefetch)
        XCTAssertNotNil(fe.lazyRows?[5_002])
        XCTAssertNil(fe.lazyRows?[3])
        XCTAssertLessThan(fe.children.count, 60)
        let l = try XCTUnwrap(fe.lazyRows?[5_002]?.children.first?.renderObject as? CALayer)
        XCTAssertEqual(l.frame.minX, 64 * 5_002)
    }

    func testVariableWidthsAnchorTheScroll() throws {
        let (view, window) = try make(Self.items(2_000, width: { $0 % 3 == 0 ? 120 : 40 }))
        defer { window.close() }
        let fe = try XCTUnwrap(view.runtime.lazyForEaches.first)
        let s = try XCTUnwrap(strip(view))
        view.scroll(s, byX: 20_000)
        for _ in 0..<5 { view.scroll(s, byX: 1) }
        let first = try XCTUnwrap((0..<2_000).first { i in fe.lazyRows?[i] != nil && fe.rowOffsets[i] + (fe.lazyRows?[i]?.children.first?.frame.width ?? 0) > s.scrollOffset.x })
        XCTAssertNotNil(fe.lazyRows?[first])
        XCTAssertEqual(fe.lazyRows?[first]?.children.first?.frame.width, first % 3 == 0 ? 120 : 40)
    }

    func testRightToLeftColumnsStayInPlaceWhileWidthsAreMeasured() throws {
        let (view, window) = try make(Self.items(2_000, width: { $0 % 3 == 0 ? 120 : 40 }), rightToLeft: true)
        defer { window.close() }
        let fe = try XCTUnwrap(view.runtime.lazyForEaches.first)
        let s = try XCTUnwrap(strip(view))
        func frame(_ i: Int) -> CGRect? { fe.lazyRows?[i]?.children.first?.frame }
        func check(_ delta: CGFloat) throws {
            let i = try XCTUnwrap((0..<2_000).first { i in frame(i).map { (100..<250).contains($0.minX - s.scrollOffset.x) } == true })
            let before = try XCTUnwrap(frame(i)).minX - s.scrollOffset.x
            view.scroll(s, byX: delta)
            XCTAssertEqual(try XCTUnwrap(frame(i)).minX - s.scrollOffset.x, before - delta, accuracy: 0.5)
            for k in 0..<2_000 {
                guard let f = frame(k) else { continue }
                XCTAssertEqual(f.maxX, s.contentSize.width - fe.rowOffsets[k], accuracy: 0.5)
            }
        }
        for _ in 0..<10 { try check(-50) }
        view.scroll(s, byX: -20_000)
        view.scroll(s, byX: -1)
        for _ in 0..<20 { try check(50) }
    }

    func testAnimatedInsertSlidesColumns() throws {
        let (view, window) = try make(Self.items(20))
        defer { window.close() }
        view.structuralAnimation = 0.2
        let fe = try XCTUnwrap(view.runtime.lazyForEaches.first)
        guard case var .list(items) = Self.items(20) else { return XCTFail() }
        items.insert(.record(["id": .int(100), "w": .double(60)]), at: 1)
        view.runtime.set("items", .list(items))
        view.updateNow()
        let moved = try XCTUnwrap(fe.lazyRows?[2]?.children.first?.renderObject as? CALayer)
        XCTAssertEqual(moved.frame.minX, 128)
        XCTAssertNotNil(moved.animation(forKey: "position"))
        let inserted = try XCTUnwrap(fe.lazyRows?[1]?.children.first?.renderObject as? CALayer)
        XCTAssertNotNil(inserted.animation(forKey: "appear"))
    }
}
