import AppKit
import XCTest
@testable import LoomCore
@testable import LoomUI

final class StreamingRasterTests: XCTestCase {
    private typealias Span = (text: String, style: [String: Value])
    private let color = CGColor(srgbRed: 0.1, green: 0.2, blue: 0.3, alpha: 1)
    private var shown: CGImage?
    private let word: Span = ("Some longer text привет 日本語 مرحبا gjpqy ", [:])

    private func box(_ system: TextSystem, _ spans: [Span], width: CGFloat = 340) throws -> TextBox {
        system.sharedBoxes = nil
        var key = TextKey(text: "", font: FontSpec(size: 14), lineLimit: 0, align: .start, strike: false, underline: false)
        key.markdown = "rich"
        key.spans = .list(spans.map { .record($0.style.merging(["text": .string($0.text)]) { $1 }) })
        return try XCTUnwrap(system.layout(key, width: width, generation: nil))
    }

    private func plan(_ box: TextBox, color: CGColor? = nil, scale: CGFloat = 2, align: Align = .start) -> TextRasterizer.Plan {
        let size = CGSize(width: 360, height: box.size.height + 12)
        return TextRasterizer.plan(box, color: color ?? self.color, size: size, scale: scale, inset: Insets(top: 6, leading: 10, bottom: 6, trailing: 10), align: align, space: LoomRasterSpace.sRGB)
    }

    private func pixels(_ image: CGImage) throws -> [UInt8] {
        let row = image.width * 4
        let data = try XCTUnwrap(image.dataProvider?.data) as Data
        return (0..<image.height).flatMap { data[($0 * image.bytesPerRow)..<($0 * image.bytesPerRow + row)] }
    }

    private func check(_ streamed: StreamedText, _ box: TextBox, _ plan: TextRasterizer.Plan) throws {
        let kept = try XCTUnwrap(streamed.draw(box, plan))
        let full = try XCTUnwrap(TextRasterizer.raster(plan, box: box, color: plan.key.color, scale: plan.key.scale))
        XCTAssertEqual(kept.width, full.width)
        XCTAssertEqual(kept.height, full.height)
        XCTAssertTrue(try pixels(kept) == pixels(full))
        shown = kept
    }

    func testGrowingAnswerMatchesFullDrawing() throws {
        let styles: [[String: Value]] = [
            [:], ["weight": .string("bold")], ["code": .bool(true), "background": .string("#8040c080")], ["strike": .bool(true)],
            ["background": .string("#20a0ff60"), "block": .bool(true)], ["color": .string("#d02040")], ["background": .string("#30d06080"), "pill": .bool(true)]
        ]
        for (scale, align) in [(CGFloat(1), Align.start), (2, .start), (2, .center), (2, .end)] {
            let system = TextSystem(theme: .light)
            let body = [Span](repeating: word, count: 24) + styles.map { ("inline words that can wrap ", $0) } + [Span](repeating: word, count: 8)
            var spans = body
            var last = try box(system, spans)
            let streamed = StreamedText()
            try check(streamed, last, plan(last, scale: scale, align: align))
            var kept = 0
            for step in 0..<40 {
                spans.append((step % 5 == 4 ? "👍🏽 e\u{301}\u{302}\u{303} " : "next words ", styles[step % styles.count]))
                let next = try box(system, spans)
                if next.size.height == last.size.height, next.unchangedHeight(since: last) != nil { kept += 1 }
                try check(streamed, next, plan(next, scale: scale, align: align))
                last = next
            }
            XCTAssertGreaterThan(kept, 10)
        }
    }

    func testHeightChangesMatchFullDrawingInBothDirections() throws {
        let system = TextSystem(theme: .light)
        let body = (0..<30).map { i -> Span in
            i.isMultiple(of: 3) ? (word.text, ["background": .string("#3060aa80")]) : word
        }
        let short = try box(system, body)
        let tall = try box(system, body + [Span](repeating: word, count: 5))
        XCTAssertGreaterThan(tall.size.height, short.size.height)
        XCTAssertNotNil(tall.unchangedHeight(since: short))
        XCTAssertNotNil(short.unchangedHeight(since: tall))
        for scale: CGFloat in [1, 1.5, 2] {
            let streamed = StreamedText()
            for next in [short, tall, short] { try check(streamed, next, plan(next, scale: scale)) }
        }
    }

    private func checkEdit(_ tails: [[Span]], keeps: Bool) throws {
        let system = TextSystem(theme: .light)
        let boxes = try tails.map { try box(system, [Span](repeating: word, count: 30) + $0) }
        XCTAssertTrue(boxes[1].continues(boxes[0]))
        XCTAssertEqual(boxes[0].size.height, boxes[1].size.height)
        XCTAssertEqual(boxes[1].unchangedHeight(since: boxes[0]) != nil, keeps)
        let streamed = StreamedText()
        for box in boxes + boxes.reversed() { try check(streamed, box, plan(box)) }
    }

    func testAChangedFillIsDrawnAgainOverTheLinesItCovers() throws {
        let marked: [String: Value] = ["background": .string("#20a0ff60"), "block": .bool(true)]
        let text = "marked words over a few lines of the answer that wrap more than once in this width "
        try checkEdit([[(text, marked), ("and more words", [:])], [(text, marked), ("and more words", marked)]], keeps: true)
        let rest = [Span](repeating: word, count: 12) + [("last words", marked)]
        try checkEdit([[("inline words ", [:])] + rest, [("inline words ", marked)] + rest], keeps: true)
        let filling = String(repeating: "i ", count: 60)
        for count in 12...24 {
            let block: Span = (String(repeating: "markings ", count: count), marked)
            try checkEdit([[block, (filling, [:])], [block, (filling, marked)]], keeps: true)
        }
    }

    func testTallMarksAboveTheKeptEdgeDrawEverything() throws {
        let text = "some more words that go to the next line of the text a"
        try checkEdit([[(text, [:])], [(text + String(repeating: "\u{30D}", count: 40), [:])]], keeps: false)
    }

    func testAnotherColorScaleOrPaletteDrawsEverything() throws {
        let system = TextSystem(theme: .light)
        let code: Span = ("inline code ", ["code": .bool(true), "background": .string("text@0.15")])
        let body = [Span](repeating: word, count: 15) + [code] + [Span](repeating: word, count: 15)
        let first = try box(system, body + [("end", [:])]), second = try box(system, body + [("next", [:])])
        let streamed = StreamedText()
        let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        try check(streamed, first, plan(first))
        try check(streamed, second, plan(second, color: red))
        try check(streamed, first, plan(first))
        try check(streamed, second, plan(second, scale: 1))
        try check(streamed, first, plan(first))
        first.recolor(.dark)
        try check(streamed, second, plan(second))
        try check(streamed, first, plan(first))
        try check(streamed, second, plan(second))
        second.recolor(.dark)
        try check(streamed, first, plan(first))
    }

    func testALayerShowsTheFullDrawingOfEveryVersion() throws {
        let system = TextSystem(theme: .light)
        let layer = TextLayer()
        layer.contentsScale = 2
        layer.inset = Insets(top: 6, leading: 10, bottom: 6, trailing: 10)
        layer.color = color
        let code: Span = ("inline code ", ["code": .bool(true), "background": .string("#8040c080")])
        var spans = [Span](repeating: word, count: 24) + [code] + [Span](repeating: word, count: 8)
        let before = TextRasterizer.shared.cacheBytes
        var boxes: [TextBox] = []
        for _ in 0..<12 {
            spans.append(("next words ", [:]))
            let box = try box(system, spans)
            boxes.append(box)
            layer.box = box
            layer.bounds = CGRect(x: 0, y: 0, width: 360, height: box.size.height + 12)
            layer.refresh()
            let plan = TextRasterizer.plan(box, color: color, size: layer.bounds.size, scale: 2, inset: layer.inset, align: .start, space: layer.rasterSpace)
            let full = try XCTUnwrap(TextRasterizer.raster(plan, box: box, color: color, scale: 2))
            let shown = try XCTUnwrap(layer.image) as! CGImage
            XCTAssertTrue(try pixels(shown) == pixels(full))
            XCTAssertLessThanOrEqual(TextRasterizer.shared.cacheBytes - before, 2 * full.bytesPerRow * full.height)
        }
    }
}
