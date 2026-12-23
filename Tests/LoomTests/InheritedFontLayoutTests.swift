import Foundation
import LoomCompiler
import LoomCore
import XCTest

final class InheritedFontLayoutTests: XCTestCase {
    private final class Measurer: TextMeasurer {
        func measureText(_ element: Element, maxWidth: CGFloat) -> CGSize { .zero }
        func imageSize(_ element: Element) -> CGSize { .zero }
        func measureControl(_ element: Element, maxWidth: CGFloat) -> CGSize? {
            guard element.kind == .segments else { return nil }
            return CGSize(width: (element.effectiveFont.size ?? 10) * 10, height: 40)
        }
    }

    func testSegmentsAreMeasuredAgainWhenTheFontAroundThemChanges() throws {
        let document = try LoomCompiler.compile("""
        state large = false
        VStack { HStack { Segments(titles: ["One", "Two"], selected: 0) } }.font(size: large ? 20 : 12)
        """)
        let session = LoomLayoutSession(document: document, measurer: Measurer())
        func width() -> CGFloat? {
            var found: CGFloat?
            session.layout(in: CGSize(width: 400, height: 100)).forEachDescendant { if $0.kind == .segments { found = $0.frame.width } }
            return found
        }
        XCTAssertEqual(width(), 120)
        session.runtime.set("large", .bool(true))
        XCTAssertEqual(width(), 200)
    }
}
