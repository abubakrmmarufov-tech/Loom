import AppKit
import XCTest
@_spi(LoomTools) @testable import LoomUI
@testable import LoomCompiler
@testable import LoomCore

final class TextGlyphPieceTests: XCTestCase {
    static let fixtures: [(text: String, font: String, record: String, width: Int, lines: Int)] = [
        ("محمد عبد الله", "font(size: 15, weight: .semibold)", "[\"size\": 15, \"weight\": \"semibold\"]", 260, 1),
        ("عبد الرحمن بن خالد", "font(size: 20)", "20", 400, 1),
        ("Kowalski office ffi", "font(size: 15, weight: .semibold)", "[\"size\": 15, \"weight\": \"semibold\"]", 260, 1),
        ("Hi 👨‍👩‍👧‍👦 🇺🇸 ok", "font(size: 15)", "15", 260, 1),
        ("Anna-Maria Kowalski-Brandt von Hohenberg", "font(size: 15, weight: .semibold)", "[\"size\": 15, \"weight\": \"semibold\"]", 120, 1),
        ("UQAR EBVW 7c2G HJKL 9xyz", "font(size: 13).kerning(0.8)", "[\"size\": 13, \"kern\": 0.8]", 90, 3),
    ]

    private func render(_ source: String, theme: LoomTheme, scale: CGFloat = 2) throws -> [UInt8] {
        let doc = try Document(data: LoomCompiler.compile(source).encoded())
        let view = LoomView(document: doc, theme: theme, frame: NSRect(x: 0, y: 0, width: 440, height: 90))
        view.wantsLayer = true
        view.layer?.contentsScale = scale
        view.setDeveloperRasterScale(scale)
        view.updateNow()
        TextRasterizer.shared.waitForPending()
        view.updateNow()
        let width = Int(440 * scale), height = Int(90 * scale)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try XCTUnwrap(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: scale, y: -scale)
        try XCTUnwrap(view.layer).render(in: ctx)
        return pixels
    }

    private func source(_ f: (text: String, font: String, record: String, width: Int, lines: Int), pieces: Bool) -> String {
        let text = "Text(\"\(f.text)\").\(f.font).lineLimit(\(f.lines)).frame(width: \(f.width), alignment: .leading)"
        guard pieces else { return "ZStack(alignment: .topLeading) { \(text).id(\"t\") }.padding(10)" }
        return """
        import text
        ZStack(alignment: .topLeading) {
            for c in text.clusters("\(f.text)", \(f.record), \(f.width), \(f.lines)) key c.index {
                \(text).glyphRange(c.index, c.index + max(1, c.length))
            }
        }.padding(10)
        """
    }

    func testPiecesStackPixelEqualToTheWholeText() throws {
        for (theme, scale) in [(LoomTheme.light, CGFloat(2)), (LoomTheme.dark, 2), (LoomTheme.light, 1)] {
            for f in Self.fixtures {
                let whole = try render(source(f, pieces: false), theme: theme, scale: scale)
                let stacked = try render(source(f, pieces: true), theme: theme, scale: scale)
                XCTAssertGreaterThan(whole.filter { $0 > 0 }.count, 100, f.text)
                var worst = 0
                for i in 0 ..< whole.count { worst = max(worst, abs(Int(whole[i]) - Int(stacked[i]))) }
                XCTAssertLessThanOrEqual(worst, 1, "\(f.text) \(theme.isDark) \(scale)")
            }
        }
    }

    func testAPieceDrawsOnlyItsGlyphsWithJoinedForms() throws {
        let f = Self.fixtures[0]
        let whole = try render(source(f, pieces: false), theme: .light)
        let first = try render("ZStack(alignment: .topLeading) { Text(\"\(f.text)\").\(f.font).lineLimit(1).frame(width: 260, alignment: .leading).glyphRange(0, 1) }.padding(10)", theme: .light)
        let alone = try render("ZStack(alignment: .topLeading) { Text(\"م\").\(f.font).lineLimit(1).frame(width: 260, alignment: .leading) }.padding(10)", theme: .light)
        let blank = try render("ZStack(alignment: .topLeading) { Text(\"\") }.padding(10)", theme: .light)
        func inked(_ pixels: [UInt8]) -> Int { (0 ..< pixels.count).filter { pixels[$0] != blank[$0] }.count }
        XCTAssertGreaterThan(inked(first), 10)
        XCTAssertLessThan(inked(first), inked(whole) / 3)
        XCTAssertNotEqual(first, alone)
        let empty = try render("ZStack(alignment: .topLeading) { Text(\"abc\").glyphRange(5, 9) }.padding(10)", theme: .light)
        XCTAssertEqual(inked(empty), 0)
    }

    func testUnderlinedPiecesStackPixelEqualToTheWholeText() throws {
        for fixture in [Self.fixtures[0], Self.fixtures[2], Self.fixtures[5]] {
            var f = fixture
            f.font += ".underline()"
            f.record = f.record.hasPrefix("[") ? f.record : "[\"size\": \(f.record)]"
            let whole = try render(source(f, pieces: false), theme: .light)
            let plain = try render(source(fixture, pieces: false), theme: .light)
            let stacked = try render(source(f, pieces: true), theme: .light)
            XCTAssertNotEqual(whole, plain, f.text)
            var worst = 0
            for i in 0 ..< whole.count { worst = max(worst, abs(Int(whole[i]) - Int(stacked[i]))) }
            XCTAssertLessThanOrEqual(worst, 1, f.text)
        }
    }

    func testAPieceKeepsTheWholeTextFrame() throws {
        let doc = try Document(data: LoomCompiler.compile("VStack(alignment: .leading) { Text(\"Kowalski\").id(\"a\"); Text(\"Kowalski\").glyphRange(2, 3).id(\"b\") }").encoded())
        let view = LoomView(document: doc, theme: .light, frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        view.updateNow()
        var frames: [String: CGRect] = [:]
        view.runtime.root.forEachDescendant { if !$0.style.id.isEmpty { frames[$0.style.id] = $0.frame } }
        XCTAssertEqual(frames["a"]?.size, frames["b"]?.size)
        XCTAssertThrowsError(try LoomCompiler.compile("Text(\"a\").glyphRange(1)"))
    }
}
