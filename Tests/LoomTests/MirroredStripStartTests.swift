import Foundation
import LoomCompiler
import LoomCore
import XCTest

final class MirroredStripStartTests: XCTestCase {
    private final class Measurer: TextMeasurer {
        func measureText(_ element: Element, maxWidth: CGFloat) -> CGSize { CGSize(width: min(maxWidth, CGFloat(element.style.text.count) * 10), height: 20) }
        func imageSize(_ element: Element) -> CGSize { .zero }
    }

    func testARightToLeftStripStartsAtItsFirstItemBesideAList() throws {
        let document = try LoomCompiler.compile("""
        HStack {
            List { for name in ["Ann", "Alexandra"] key name { Text(name) } }
            ScrollView(.horizontal) { List(.horizontal) { for i in range(9) key i { Rect().frame(width: 60, height: 40) } } }
        }
        """)
        for rightToLeft in [false, true] {
            let session = LoomLayoutSession(document: document, measurer: Measurer(), visibleRowsOnly: true)
            session.engine.rightToLeft = rightToLeft
            var strip: Element?
            session.layout(in: CGSize(width: 300, height: 100)).forEachDescendant { if $0.kind == .hscroll { strip = $0 } }
            let found = try XCTUnwrap(strip)
            XCTAssertEqual(found.scrollOffset.x, rightToLeft ? found.contentSize.width - found.frame.width : 0)
        }
    }
}
