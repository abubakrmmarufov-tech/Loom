import XCTest
@testable import LoomCore

final class MarkdownMarkerTests: XCTestCase {
    private let markers = ["*", "[", "`", "~~", "||", "\\"]

    private func assertScanCovers(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        if markers.contains(where: { text.contains($0) }) {
            XCTAssertTrue(LoomMarkdown.mayHoldMarkers(text, rich: true), text.debugDescription, file: file, line: line)
        }
        for bold in [false, true] {
            XCTAssertEqual(LoomMarkdown.needsParsing(text, bold: bold), text.utf8.contains(UInt8(ascii: "[")) || (bold && text.contains("**")), text.debugDescription, file: file, line: line)
        }
    }

    func testEveryScalarThatSearchesLikeAMarkerIsFound() {
        var alike: [UInt32] = []
        for value in UInt32(0x20)...0x2FFFF {
            guard let scalar = Unicode.Scalar(value) else { continue }
            let text = String(Character(scalar))
            let found = ["*", "[", "`", "~", "|", "\\"].contains { text.contains($0) }
            if found { alike.append(value) }
            if found != LoomMarkdown.mayHoldMarkers(text, rich: true) { XCTFail(String(value, radix: 16)) }
        }
        XCTAssertTrue(Set("*[`~|\\".unicodeScalars.map(\.value)).isSubset(of: alike))
    }

    func testTheScanNeverMissesWhatTheSearchFinds() {
        let pieces = markers + ["~", "|", "**", "](", "a", " ", "привет", "é", "e\u{301}", "\u{301}", "\u{1FEF}", "\u{1FEE}", "⭐", "👩‍👩‍👧‍👧", "\u{FE0F}", "\u{20E3}", "שלום", "\r\n", "＊", "ὯὯ", "\u{0}"]
        var state: UInt64 = 9
        func next(_ limit: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(limit))
        }
        for _ in 0..<20_000 { assertScanCovers((0..<next(7)).map { _ in pieces[next(pieces.count)] }.joined()) }
    }

    func testSpansWithoutMarkersKeepTheirRunsAndMarkedOnesAreParsed() {
        func spans(_ texts: String...) -> Value { .list(texts.map { .record(["text": .string($0), "weight": .string("medium")]) }) }
        let plain = spans("One ~ two | three ", "привет ⭐ e\u{301}")
        XCTAssertEqual(LoomSpans.parse(plain, markdown: LoomRichMarkdown.mode, boldInk: nil), LoomSpans.parse(plain))
        let marked = LoomSpans.parse(spans("Plain ", "a **bold** word", " and `code`"), markdown: LoomRichMarkdown.mode, boldInk: nil)
        XCTAssertEqual(marked.string, "Plain a bold word and code")
        XCTAssertTrue(marked.runs.contains { $0.code })
        XCTAssertEqual(LoomSpans.parse(spans("a **b** ", "[c](d)"), markdown: LoomMarkdown.linksOnly, boldInk: nil).string, "a **b** c")
    }

    func testMarkersInsideCodeAndLinksDoNotCloseOuterFormatting() {
        for marker in ["*", "**", "~~", "||"] {
            let code = LoomRichMarkdown.parse("a \(marker)b `\(marker)` c")
            XCTAssertEqual(code.string, "a \(marker)b \(marker) c")
            XCTAssertEqual(code.runs.filter(\.code).map(\.range), [NSRange(location: 4 + marker.count, length: marker.count)])
            XCTAssertTrue(code.runs.allSatisfy { $0.weight == nil && !$0.italic && !$0.strike && !$0.spoiler }, marker)

            let link = LoomRichMarkdown.parse("a \(marker)b [c](u/\(marker)) d")
            XCTAssertEqual(link.string, "a \(marker)b c d")
            XCTAssertEqual(link.links.map(\.target), ["u/\(marker)"])
            XCTAssertTrue(link.runs.allSatisfy { $0.weight == nil && !$0.italic && !$0.strike && !$0.spoiler }, marker)

            let closed = LoomRichMarkdown.parse("\(marker)b `\(marker)` [c](u/\(marker)) d\(marker) e")
            XCTAssertEqual(closed.string, "b \(marker) c d e")
            let styled = closed.runs.filter { $0.weight == "bold" || $0.italic || $0.strike || $0.spoiler }
            XCTAssertEqual(styled.map(\.length).reduce(0, +), 6 + marker.count)
            XCTAssertEqual(styled.first?.location, 0)
        }
    }

    func testUnmatchedBracketsKeepLaterSpoilersHidden() {
        for marker in ["[", "[a](", "`", "]", ")"] {
            for count in [1, 9, 2_000] {
                let rich = LoomRichMarkdown.parse(String(repeating: marker, count: count) + " nobody saw this ending coming at all: ||secret||")
                let units = Array(rich.string.utf16)
                let hidden = rich.runs.filter(\.spoiler).map { String(decoding: units[$0.location..<($0.location + $0.length)], as: UTF16.self) }
                XCTAssertEqual(hidden, ["secret"], "\(count) of \(marker)")
            }
        }
    }
}
