import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class LazyHitTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() {
        windows.forEach { $0.close() }
        windows = []
        super.tearDown()
    }

    private func makeView(_ source: String) throws -> LoomView {
        let doc = try LoomCompiler.compile(source)
        let view = LoomView(document: try Document(data: doc.encoded()), frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        view.updateNow()
        return view
    }

    private func linearHit(_ e: Element, _ p: CGPoint, _ match: (Element) -> Bool) -> (Element, CGPoint)? {
        if e.style.hidden { return nil }
        if e.kind.isTransparent {
            let pin = e.isLazy ? e.pinnedRow : nil
            if let pin = pin, let r = linearHit(pin.row, CGPoint(x: p.x, y: p.y - pin.dy), match) { return r }
            for c in e.children.reversed() where c !== pin?.row { if let r = linearHit(c, p, match) { return r } }
            return nil
        }
        guard e.frame.contains(p) else { return nil }
        var local = CGPoint(x: p.x - e.frame.minX, y: p.y - e.frame.minY)
        if e.kind.isScroll { local.x += e.scrollOffset.x; local.y += e.scrollOffset.y }
        for c in e.children.reversed() { if let r = linearHit(c, local, match) { return r } }
        return match(e) ? (e, CGPoint(x: p.x - e.frame.minX, y: p.y - e.frame.minY)) : nil
    }

    private func compare(_ view: LoomView, width: CGFloat, height: CGFloat, file: StaticString = #filePath, line: UInt = #line) {
        let matches: [(Element) -> Bool] = [{ $0.style.onTap != nil }, { $0.kind == .text }, { _ in true }, { $0.kind == .rect }]
        var checked = 0
        for x in stride(from: CGFloat(0.5), to: width, by: 7.3) {
            for y in stride(from: CGFloat(0.5), to: height, by: 3.1) {
                let p = CGPoint(x: x, y: y)
                for m in matches {
                    let a = view.hit(view.runtime.root, p, m)
                    let b = linearHit(view.runtime.root, p, m)
                    XCTAssertTrue(a?.0 === b?.0 && a?.1 == b?.1, "hit differs at \(p)", file: file, line: line)
                    if b != nil { checked += 1 }
                }
                view.withPointerHits(at: p) {
                    for m in matches {
                        let a = view.hit(view.runtime.root, p, m)
                        let b = linearHit(view.runtime.root, p, m)
                        XCTAssertTrue(a?.0 === b?.0 && a?.1 == b?.1, "pointer hit differs at \(p)", file: file, line: line)
                    }
                }
            }
        }
        XCTAssertGreaterThan(checked, 100, file: file, line: line)
    }

    func testLazyListHitMatchesALinearScan() throws {
        let view = try makeView("""
        state n = 400
        ScrollView {
            List(spacing: 3) {
                for i in range(n) {
                    HStack(spacing: 6) {
                        Rect().frame(width: 20, height: 10 + (i % 5) * 9).fill(.accent)
                        Text("Row \\(i)")
                    }.padding(h: 8, v: 2).onTap { n = n }
                }
            }.padding(top: 13, bottom: 5)
        }
        """)
        let scroll = try XCTUnwrap(view.firstScroll())
        for dy in [0, 517, 2900, 40000, -1200] as [CGFloat] {
            view.scroll(scroll, by: dy)
            view.updateNow()
            compare(view, width: 400, height: 300)
        }
    }

    func testHorizontalLazyListHitMatchesALinearScan() throws {
        let view = try makeView("""
        state n = 300
        ScrollView(.horizontal) {
            List(.horizontal, spacing: 4) {
                for i in range(n) {
                    VStack { Rect().frame(width: 18 + (i % 4) * 11, height: 30).fill(.orange); Text("\\(i)") }.onTap { n = n }
                }
            }.padding(h: 9)
        }
        """)
        compare(view, width: 400, height: 300)
        if let strip = view.horizontalScroll(at: CGPoint(x: 100, y: 15)) {
            view.scroll(strip, byX: 900)
            view.updateNow()
            compare(view, width: 400, height: 300)
        }
    }

    func testRightToLeftHorizontalListDrawsAndHitsTheColumnsInView() throws {
        let view = try makeView("""
        state n = 60
        ScrollView(.horizontal) {
            List(.horizontal, spacing: 4) {
                for i in range(n) {
                    VStack { Rect().frame(width: 60, height: 30).fill(.orange); Text("\\(i)") }.onTap { n = n }
                }
            }.padding(h: 9)
        }
        """)
        view.userInterfaceLayoutDirection = .rightToLeft
        view.updateNow()
        let strip = try XCTUnwrap(view.horizontalScroll(at: CGPoint(x: 100, y: 15)))
        let rows = try XCTUnwrap(view.runtime.lazyForEaches.first)
        for _ in 0..<40 {
            view.scroll(strip, byX: -100)
            for row in rows.children {
                guard let column = row.layoutChildren.first else { continue }
                if column.frame.maxX > strip.scrollOffset.x, column.frame.minX < strip.scrollOffset.x + 400 {
                    XCTAssertTrue(column.rendered)
                }
            }
        }
        compare(view, width: 400, height: 300)
    }
}
