import Foundation
import LoomCompiler
import LoomCore
import XCTest

final class LazyRowWidthTests: XCTestCase {
    private final class Measurer: TextMeasurer {
        func measureText(_ element: Element, maxWidth: CGFloat) -> CGSize {
            let width = CGFloat(element.style.text.count) * 10, lines = maxWidth.isFinite ? max(1, (width / max(10, maxWidth)).rounded(.up)) : 1
            return CGSize(width: min(width, maxWidth), height: lines * 20)
        }

        func imageSize(_ element: Element) -> CGSize { .zero }
    }

    func testRowsBesideALongTextKeepTheHeightOfTheirWrappedText() throws {
        let document = try LoomCompiler.compile("""
        state notes = ["a long note that wraps", "short", "another long note that wraps"]
        HStack(alignment: .top) {
            List { for note, i in notes key i { Text(note) } }
            VStack { Text("a description that is as long as the notes") }
        }
        """)
        func rows(_ session: LoomLayoutSession) -> [ClosedRange<CGFloat>] {
            var found: [ClosedRange<CGFloat>] = []
            session.layout(in: CGSize(width: 300, height: 400)).children[0].forEachDescendant { if $0.kind == .text { found.append($0.frame.minY...$0.frame.maxY) } }
            return found
        }
        let session = LoomLayoutSession(document: document, measurer: Measurer(), visibleRowsOnly: true)
        XCTAssertEqual(rows(session), [0...40, 40...60, 60...100])
        session.runtime.set("notes", ["short", "a long note that wraps", "short"])
        XCTAssertEqual(rows(session), [0...20, 20...60, 60...80])
    }
}
