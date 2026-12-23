import Foundation
import XCTest
@testable import LoomCore

final class SpanBufferTests: XCTestCase {
    private struct Run: LoomTextSpan, Equatable {
        var text: String
        var marked = false
        var id: Int
    }

    func testStylingUsesTheSameUTF16BoundariesAsTextRuns() throws {
        let first = "a🙂", second = "אב🦊e\u{301}", source = first + second
        for start in 0 ... source.utf16.count {
            for end in start ... source.utf16.count {
                let range = NSRange(location: start, length: end - start)
                let edits = try XCTUnwrap(LoomTextEdits(source, marks: [(range, nil)]))
                var buffer = LoomSpanBuffer([Run(text: first, id: 1), Run(text: second, id: 2)])
                buffer.update(range) { $0.marked = true }
                XCTAssertEqual(Array(buffer.string.utf16), Array(source.utf16), "\(range)")
                XCTAssertEqual(buffer.length, source.utf16.count)
                let expected = edits.ranges[0].map { (source as NSString).substring(with: $0) } ?? ""
                XCTAssertEqual(buffer.spans.filter(\.marked).map(\.text).joined(), expected, "\(range)")
                XCTAssertEqual(buffer.spans.filter { $0.id == 1 }.map(\.text).joined(), first)
                XCTAssertEqual(buffer.spans.filter { $0.id == 2 }.map(\.text).joined(), second)
            }
        }
    }

    func testMissingAndOverflowingRangesNeverWrap() {
        var buffer = LoomSpanBuffer([Run(text: "xy", id: 1)])
        for range in [NSRange(location: NSNotFound, length: 1), NSRange(location: 2, length: Int.max),
                      NSRange(location: 1, length: 0), NSRange(location: 0, length: -1)] {
            buffer.update(range) { _ in XCTFail("Unexpected update for \(range)") }
        }
        buffer.update(NSRange(location: 1, length: Int.max)) { $0.marked = true }
        XCTAssertEqual(buffer.spans, [Run(text: "x", id: 1), Run(text: "y", marked: true, id: 1)])
    }

    func testLengthChangesDoNotShiftTheRestOfAnEdit() {
        var buffer = LoomSpanBuffer([Run(text: "abc", id: 1), Run(text: "def", id: 2)])
        buffer.update(NSRange(location: 1, length: 4)) { $0.text = $0.id == 1 ? "🙂ab" : "x" }
        XCTAssertEqual(buffer.string, "a🙂abxf")
        XCTAssertEqual(buffer.length, 7)
        buffer.updateAll { $0.text = $0.id == 1 ? "" : "🦊" }
        XCTAssertEqual(buffer.length, 4)
        buffer.append(LoomSpanBuffer([Run(text: "!", id: 3)]))
        buffer.update(NSRange(location: 4, length: 1)) { $0.text = "?" }
        XCTAssertEqual(buffer.string, "🦊🦊?")
        XCTAssertEqual(buffer.length, 5)
    }
}
