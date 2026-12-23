import LoomCompiler
import LoomCore
import LoomGeometry
@testable import LoomUI
import XCTest

final class HitOrderTests: XCTestCase {
    private final class Host: LoomHitPoseHost {
        static func localPose(_ e: Element) -> LoomTransform3D? { nil }
    }

    private final class Measurer: TextMeasurer {
        func measureText(_ element: Element, maxWidth: CGFloat) -> CGSize { CGSize(width: 40, height: 10) }
        func imageSize(_ element: Element) -> CGSize { .zero }
    }

    private struct Page {
        let runtime: LoomRuntime
        private let engine = LayoutEngine(measurer: Measurer())

        init(_ source: String, rightToLeft: Bool = false) throws {
            runtime = LoomRuntime(document: try LoomCompiler.compile(source), trust: .app)
            engine.rightToLeft = rightToLeft
            layout()
        }

        func layout() {
            _ = runtime.flush()
            engine.layout(runtime.root, in: CGSize(width: 200, height: 200))
        }

        func rows(_ indices: Range<Int>) throws -> Element {
            let list = try XCTUnwrap(runtime.lazyForEaches.first)
            for index in indices { runtime.realize(list, row: index) }
            layout()
            return list
        }

        func set(_ name: String, _ value: Value) {
            runtime.set(name, value)
            layout()
        }
    }

    private func assertWindows(_ list: Element, count: Int, file: StaticString = #filePath, line: UInt = #line, _ point: (CGFloat) -> CGPoint) throws {
        XCTAssertEqual(list.rowOffsets.count, count, file: file, line: line)
        let end = try XCTUnwrap(list.rowOffsets.last, file: file, line: line) + 60
        for step in stride(from: CGFloat(-30), through: end, by: 3.7) {
            let above = list.rowOffsets.filter { $0 <= step }.count
            XCTAssertEqual(Host.lazyHitWindow(list, point(step)), max(0, above - 2)..<min(count, above + 1), "\(step)", file: file, line: line)
        }
    }

    func testRowsNearThePointAreFoundInAListWithPadding() throws {
        let page = try Page("""
        ScrollView { List(spacing: 3) {
            for i in range(0, 30) key i { Rect().frame(width: 80, height: 10 + (i % 4) * 12) }
        }.padding(top: 25, leading: 7) }
        """)
        let list = try page.rows(0..<30)
        try assertWindows(list, count: 30) { CGPoint(x: 5, y: $0 + 25) }
        for row in list.children {
            let index = try XCTUnwrap(list.lazyRows?.firstIndex { $0 === row })
            let window = try XCTUnwrap(Host.lazyHitWindow(list, CGPoint(x: 10, y: row.layoutChildren[0].frame.midY)))
            XCTAssertTrue(window.contains(index), "\(index)")
        }
    }

    func testAStripCountsFromItsLeadingEdge() throws {
        let source = """
        ScrollView(.horizontal) { HList(spacing: 2) {
            for i in range(0, 20) key i { Rect().frame(width: 10 + (i % 3) * 20, height: 30) }
        }.padding(leading: 12, trailing: 40) }.frame(width: 200, height: 40)
        """
        for rightToLeft in [false, true] {
            let page = try Page(source, rightToLeft: rightToLeft)
            let list = try page.rows(0..<20)
            let width = try XCTUnwrap(list.layoutParent).frame.width
            XCTAssertGreaterThan(width, 500)
            try assertWindows(list, count: 20) { CGPoint(x: rightToLeft ? width - $0 - 12 : $0 + 12, y: 5) }
        }
    }

    func testAGridIsSearchedInWholeRows() throws {
        let page = try Page("ScrollView { LazyGrid(columns: 3, spacing: 4, rowSpacing: 6) { for i in range(0, 25) key i { Rect().frame(height: 20) } } }")
        let grid = try page.rows(0..<25)
        XCTAssertTrue(grid.isLazyGrid)
        XCTAssertEqual(Host.lazyHitWindow(grid, CGPoint(x: 5, y: -5)), 0..<1)
        XCTAssertEqual(Host.lazyHitWindow(grid, CGPoint(x: 5, y: 10)), 0..<4)
        XCTAssertEqual(Host.lazyHitWindow(grid, CGPoint(x: 5, y: 36)), 0..<7)
        XCTAssertEqual(Host.lazyHitWindow(grid, CGPoint(x: 5, y: 62)), 3..<10)
        XCTAssertEqual(Host.lazyHitWindow(grid, CGPoint(x: 5, y: 5000)), 21..<25)
    }

    func testAShortListIsSearchedAsAWhole() throws {
        let source = "ScrollView { List { for i in range(0, 30) key i { Rect().frame(height: 10) } } }"
        let page = try Page(source)
        XCTAssertNil(Host.lazyHitWindow(try page.rows(0..<8), CGPoint(x: 5, y: 5)))
        XCTAssertNotNil(Host.lazyHitWindow(try page.rows(0..<9), CGPoint(x: 5, y: 5)))
    }

    func testChildrenAreHitInTheOrderOfTheirDepth() throws {
        let page = try Page("""
        state back = 0
        state count = 4
        ZStack { for i in range(0, count) key i { Rect().id("r\\(i)").zIndex(i == 2 ? back : [3, 1, 0, 1, 1][i]) } }
        """)
        var order = LoomHitDepthOrder()
        func sorted() -> [String] {
            let children = page.runtime.root.layoutChildren
            let first = order.sorted(children).map(\.style.id)
            XCTAssertEqual(order.sorted(children).map(\.style.id), first)
            return first
        }
        XCTAssertEqual(sorted(), ["r2", "r1", "r3", "r0"])
        page.set("back", .int(2))
        XCTAssertEqual(sorted(), ["r1", "r3", "r2", "r0"])
        page.set("count", .int(5))
        XCTAssertEqual(sorted(), ["r1", "r3", "r4", "r2", "r0"])
        page.set("count", .int(1))
        XCTAssertEqual(sorted(), ["r0"])
        page.set("count", .int(0))
        XCTAssertEqual(sorted(), [])
    }

    func testChildrenInOrderStayAsTheyAre() throws {
        let page = try Page("""
        state front = 0
        ZStack { Rect().id("a").zIndex(front); Rect().id("b").zIndex(1); Rect().id("c").zIndex(1) }
        """)
        var order = LoomHitDepthOrder()
        XCTAssertEqual(order.sorted(page.runtime.root.children).map(\.style.id), ["a", "b", "c"])
        page.set("front", .int(2))
        XCTAssertEqual(order.sorted(page.runtime.root.children).map(\.style.id), ["b", "c", "a"])
        page.set("front", .int(0))
        XCTAssertEqual(order.sorted(page.runtime.root.children).map(\.style.id), ["a", "b", "c"])
    }
}
