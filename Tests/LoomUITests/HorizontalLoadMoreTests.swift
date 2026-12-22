import AppKit
import LoomCompiler
import LoomCore
import XCTest
@testable import LoomUI

final class HorizontalLoadMoreTests: XCTestCase {
    func testHorizontalScrollPagesAtItsOwnTrailingEnd() throws {
        let doc = try LoomCompiler.compile("""
        import scroll
        state loads = 0
        ScrollView {
            VStack(spacing: 0) {
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        Rect().fill("red").frame(width: 1000, height: 10)
                    }.loadMore(id: "items", threshold: 50)
                }.frame(width: 100, height: 10)
                Rect().fill("blue").frame(width: 100, height: 1000)
            }
        }.frame(width: 100, height: 60).id("page")
        on edge(name) { scroll.to("page", name, false) }
        on loadMore(id) { loads = loads + 1 }
        """)
        for rtl in [false, true] {
            let frame = NSRect(x: 0, y: 0, width: 100, height: 60)
            let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let view = LoomView(document: doc, frame: frame)
            if rtl { view.userInterfaceLayoutDirection = .rightToLeft }
            window.contentView = view
            view.updateNow()
            XCTAssertEqual(view.runtime.value(of: "loads"), .int(0), "at rest, rtl \(rtl)")

            view.handle("edge", [.string("bottom")])
            view.updateNow()
            XCTAssertEqual(view.runtime.value(of: "loads"), .int(0), "page at the bottom, rtl \(rtl)")

            view.handle("edge", [.string("top")])
            view.updateNow()
            let strip = try XCTUnwrap(view.horizontalScroll(at: CGPoint(x: 50, y: 5)))
            view.scroll(strip, byX: rtl ? -900 : 900)
            XCTAssertEqual(view.runtime.value(of: "loads"), .int(1), "strip at the trailing end, rtl \(rtl)")
        }
    }

    func testVerticalContentInsideAHorizontalScrollPagesWithThePage() throws {
        let doc = try LoomCompiler.compile("""
        import scroll
        state loads = 0
        ScrollView {
            ScrollView(.horizontal) {
                VStack(spacing: 0) {
                    Rect().fill("red").frame(width: 100, height: 1000)
                }.loadMore(id: "items", threshold: 50)
            }.frame(width: 100, height: 1000)
        }.frame(width: 100, height: 60).id("page")
        on edge(name) { scroll.to("page", name, false) }
        on loadMore(id) { loads = loads + 1 }
        """)
        let frame = NSRect(x: 0, y: 0, width: 100, height: 60)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = LoomView(document: doc, frame: frame)
        window.contentView = view
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "loads"), .int(0))

        view.handle("edge", [.string("bottom")])
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "loads"), .int(1))
    }
}
