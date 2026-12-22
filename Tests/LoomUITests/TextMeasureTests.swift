import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class TextMeasureTests: XCTestCase {
    static let samples = ["Sample Contact", "", "Anna-Maria Kowalski-Brandt von Hohenberg und Weißenfels", "王小明 测试 通话", "محمد عبد الله", "👨‍👩‍👧‍👦 Family 🇺🇸", "office ffi fl", "Line one\nLine two"]
    static let fonts: [(Value, CGFloat, Int?)] = [
        (.record(["size": .int(26), "weight": .string("medium")]), 300, nil),
        (.record(["size": .int(13), "weight": .string("medium")]), .greatestFiniteMagnitude, nil),
        (.record(["size": .int(12), "design": .string("rounded")]), 100, 1),
        (.int(13), 120, 2),
    ]

    func testMeasureEqualsShapeAttributedText() {
        for (fontValue, width, limit) in Self.fonts {
            let font = LoomTextMeasure.font(fontValue)
            for text in Self.samples where limit != 1 || !text.contains("\n") {
                let measured = LoomTextMeasure.measure(text, font: fontValue, maxWidth: width.isFinite && width < 1e10 ? .double(Double(width)) : nil, lineLimit: limit.map { .int($0) })
                let attributed = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.textColor])
                let legacy = TextSystem.shapeAttributedText(attributed, maxWidth: width, alignment: .leading, lineLimit: limit)
                XCTAssertEqual(measured[0], Double(legacy?.size.width ?? 0), accuracy: 0.01, "\(text) \(fontValue)")
                XCTAssertEqual(measured[1], Double(legacy?.size.height ?? 0), accuracy: 0.01, "\(text) \(fontValue)")
                XCTAssertEqual(Int(measured[2]), legacy?.lines.count ?? 0, "\(text) \(fontValue)")
            }
        }
    }

    func testLineLimitEndsTheLastLineAtAHardBreak() throws {
        let font = LoomTextMeasure.font(.int(13))
        var theme = LoomTheme.light
        theme.nativeFonts["body"] = font
        func width(_ text: String) -> CGFloat {
            LoomTypesetter.lineWidth(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font])))
        }
        for (text, limit, last) in [("Hi\nthere", 1, "Hi\u{2026}"), ("Hi\r\nthere", 1, "Hi\u{2026}"), ("a\nbb\nc", 2, "bb\u{2026}")] {
            let attributed = NSAttributedString(string: text, attributes: [.font: font])
            let shaped = try XCTUnwrap(TextSystem.shapeAttributedText(attributed, maxWidth: 300, alignment: .leading, lineLimit: limit))
            XCTAssertEqual(shaped.lines.count, limit, text)
            XCTAssertEqual(LoomTypesetter.lineWidth(try XCTUnwrap(shaped.lines.last)), width(last), accuracy: 0.5, text)

            for modifier in ["font(size: 13)", "font(.body)"] {
                let document = try LoomCompiler.compile("""
                state value = ""
                Text(value).\(modifier).lineLimit(\(limit)).frame(width: 300).id("t")
                """)
                let view = LoomView(document: document, theme: theme, initialState: ["value": .string(text)], frame: NSRect(x: 0, y: 0, width: 400, height: 300))
                view.shapesOffMain = false
                view.updateNow()
                let box = try XCTUnwrap(view.element(id: "t")?.textLayout as? TextBox)
                XCTAssertEqual(box.lines.count, limit, "\(modifier) \(text)")
                XCTAssertEqual(LoomTypesetter.lineWidth(try XCTUnwrap(box.lines.last)), width(last), accuracy: 0.5, "\(modifier) \(text)")
            }
        }
    }

    func testMeasuringALabelWithALineBreakLeavesRoomForAllOfIt() {
        for label in ["x\ny Grape", "Star\nof the North"] {
            let whole = LoomTypesetter.lineWidth(LoomTypesetter.line(label, font: LoomTextMeasure.font(.int(13))))
            for source in [Value.string(label), .list([.record(["text": .string(label)])])] {
                XCTAssertEqual(LoomTextMeasure.measure(source, font: .int(13), maxWidth: .int(160), lineLimit: .int(1)), [Double(ceil(whole)), 16, 1], label)
                XCTAssertEqual(LoomTextMeasure.measure(source, font: .int(13), maxWidth: .int(160), lineLimit: .int(1), exact: true)[0], Double(whole), accuracy: 0.001, label)
            }
        }
    }

    func testFontRecordMatchesThemeFonts() {
        let rounded = LoomTextMeasure.font(.record(["size": .int(12), "weight": .string("semibold"), "design": .string("rounded")]))
        XCTAssertEqual(rounded.fontName, LoomTheme.light.font(FontSpec(size: 12, weight: "semibold", design: FontSpec.designCode(.string("rounded")))).fontName)
        XCTAssertEqual(LoomTextMeasure.font(.int(13)), LoomFont.systemFont(ofSize: 13))
    }

    func testDocumentReadsMeasureInARenderedView() throws {
        let source = """
        import text
        VStack {
            let size = text.measure("Sample Contact", ["size": 26, "weight": "medium"], 300)
            Text(str(size[0])).id("w")
            Text(str(size[1])).id("h")
            Text(str(size[2])).id("n")
            Text(str(text.measure("", 13)[0])).id("empty")
        }
        """
        let doc = try Document(data: LoomCompiler.compile(source).encoded())
        let view = LoomView(document: doc, theme: .light, frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        view.updateNow()
        let expected = LoomTextMeasure.measure("Sample Contact", font: .record(["size": .int(26), "weight": .string("medium")]), maxWidth: .int(300), lineLimit: nil)
        var texts: [String: String] = [:]
        view.runtime.root.forEachDescendant { if !$0.style.id.isEmpty { texts[$0.style.id] = $0.style.text } }
        XCTAssertEqual(texts["w"], Value.double(expected[0]).text)
        XCTAssertEqual(texts["h"], Value.double(expected[1]).text)
        XCTAssertEqual(texts["n"], "1")
        XCTAssertEqual(texts["empty"], "0")
    }

    func testClustersCoverLigaturesEmojiArabicAndTheTruncationToken() {
        let font = LoomTextMeasure.font(.record(["size": .int(15), "weight": .string("semibold")]))
        let family = LoomTextMeasure.clusters("Hi 👨‍👩‍👧‍👦 🇺🇸", font: font, maxWidth: .greatestFiniteMagnitude, lineLimit: nil)
        XCTAssertEqual(family.map(\.text), ["H", "i", " ", "👨‍👩‍👧‍👦", " ", "🇺🇸"])
        XCTAssertNotEqual(family[3].fontName, family[0].fontName)
        let line = LoomTextMeasure.shape("Hi 👨‍👩‍👧‍👦 🇺🇸", font: font, maxWidth: .greatestFiniteMagnitude, lineLimit: nil)!.lines[0]
        let total = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        XCTAssertEqual(family.reduce(0) { $0 + $1.advance }, total, accuracy: 0.01)
        for (a, b) in zip(family, family.dropFirst()) { XCTAssertEqual(a.x + a.advance, b.x, accuracy: 0.01) }

        let menlo = NSFont(name: "Menlo", size: 14)!
        let ligature = LoomTextMeasure.clusters("affix", font: NSFont(name: "Times New Roman", size: 20) ?? menlo, maxWidth: .greatestFiniteMagnitude, lineLimit: nil)
        XCTAssertEqual(ligature.map(\.text).joined(), "affix")
        XCTAssertEqual(ligature.reduce(0) { $0 + $1.length }, 5)

        let arabic = LoomTextMeasure.clusters("محمد عبد الله", font: font, maxWidth: .greatestFiniteMagnitude, lineLimit: nil)
        XCTAssertEqual(arabic.reduce(0) { $0 + $1.length }, ("محمد عبد الله" as NSString).length)
        XCTAssertEqual(arabic.map(\.x), arabic.map(\.x).sorted())

        let cut = LoomTextMeasure.clusters("Anna-Maria Kowalski-Brandt", font: font, maxWidth: 90, lineLimit: 1)
        XCTAssertEqual(cut.last?.text, "…")
        XCTAssertEqual(cut.last?.token, true)
        XCTAssertLessThanOrEqual((cut.last?.x ?? 0) + (cut.last?.advance ?? 0), 90.01)

        let lines = LoomTextMeasure.clusters("one two three four", font: font, maxWidth: 50, lineLimit: nil)
        let measured = LoomTextMeasure.measure("one two three four", font: .record(["size": .int(15), "weight": .string("semibold")]), maxWidth: .int(50), lineLimit: nil)
        XCTAssertEqual(Double((lines.map(\.line).max() ?? 0) + 1), measured[2])
        let legacy = TextSystem.shapeAttributedText(NSAttributedString(string: "one two three four", attributes: [.font: font]), maxWidth: 50, alignment: .leading)!
        for c in lines { XCTAssertEqual(c.baseline, legacy.origins[c.line].y, accuracy: 0.001) }
    }

    func testClusterLineMetricsPlaceAnEmbeddedItemWhereTextBoxDoes() throws {
        let font = NSFont.systemFont(ofSize: 13)
        for title in ["On sale for 🤡\u{2009}\u{2009}1.5", "🤡\u{2009}\u{2009}12 500 on sale", "Продается за 🤡\u{2009}\u{2009}0.000000001"] {
            let marker = try XCTUnwrap(LoomTextMeasure.clusters(title, font: font, maxWidth: 304, lineLimit: nil).first { $0.text == "🤡" })
            let shape = TextSystem.shapeAttributedParagraph(NSAttributedString(string: title, attributes: [.font: font]), width: 304)
            let line = try XCTUnwrap(shape.lines.first)
            var ascent: CGFloat = 0, descent: CGFloat = 0
            _ = CTLineGetTypographicBounds(line.line, &ascent, &descent, nil)
            XCTAssertEqual(marker.lineAscent, ascent)
            XCTAssertEqual(marker.lineDescent, descent)
            XCTAssertGreaterThan(marker.lineAscent + marker.lineDescent, font.ascender - font.descender)
            let origins = shape.lines.map { CGPoint(x: CTLineGetPenOffsetForFlush($0.line, 0.5, Double(shape.size.width)), y: $0.frame.minY) }
            let legacy = try XCTUnwrap(TextBox.embeddedRects([(title as NSString).range(of: "🤡")], lines: shape.lines.map(\.line), origins: origins)[0])
            let left = floor(marker.x)
            var width = floor(ceil(marker.x + marker.advance) - left)
            if Int(width) % 2 != 0 { width += 1 }
            XCTAssertEqual(legacy, CGRect(x: left - 1, y: marker.baseline + floor(-marker.lineAscent) - 2,
                                          width: width + 4, height: ceil(marker.lineAscent + marker.lineDescent) + 4), title)
        }
    }

    func testClusterCaretIsTheLineCaretOffsetBeforeKerning() {
        let font = NSFont.systemFont(ofSize: 14, weight: .medium)
        let text = "Add to News"
        let clusters = LoomTextMeasure.clusters(text, font: font, maxWidth: .greatestFiniteMagnitude, lineLimit: nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        XCTAssertEqual(clusters.count, (text as NSString).length)
        for cluster in clusters {
            XCTAssertEqual(cluster.caret, CTLineGetOffsetForStringIndex(line, cluster.location, nil), accuracy: 0.0001)
        }
        XCTAssertEqual(clusters[0].caret, 0)
        XCTAssertGreaterThan(clusters[1].caret - clusters[1].x, 0.1)
        let cut = LoomTextMeasure.clusters("Anna-Maria Kowalski-Brandt", font: font, maxWidth: 90, lineLimit: 1)
        XCTAssertEqual(cut.last?.caret, cut.last?.x)
    }

    func testClusterCaretEndIsTheLineCaretOffsetAfterTheCluster() {
        let font = NSFont.systemFont(ofSize: 10)
        let text = "12:34, 999.9 KB / 1.0 GB"
        let whole = LoomTextMeasure.clusters(text, font: font, maxWidth: .greatestFiniteMagnitude, lineLimit: nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        for cluster in whole {
            XCTAssertEqual(cluster.caretEnd, CTLineGetOffsetForStringIndex(line, cluster.location + cluster.length, nil), accuracy: 0.0001)
        }
        let cut = LoomTextMeasure.clusters(text, font: font, maxWidth: 60, lineLimit: 1)
        guard let token = cut.last, token.token, let before = cut.dropLast().last else { return XCTFail("expected a truncated line") }
        XCTAssertEqual(token.caretEnd, token.x + token.advance, accuracy: 0.0001)
        XCTAssertGreaterThan(before.caretEnd, token.caret)
        let values = LoomTextMeasure.clusterValues(.string(text), font: .double(10), maxWidth: .double(60), lineLimit: .int(1))
        guard case let .list(records) = values, case let .record(first)? = records.first else { return XCTFail("expected records") }
        XCTAssertEqual(first["caretEnd"]?.asDouble ?? 0, Double(cut[0].caretEnd), accuracy: 0.0001)
    }

    func testClusterRecordsMatchShapedClusters() {
        for text in Self.samples {
            let clusters = LoomTextMeasure.clusters(text, font: LoomTextMeasure.font(.int(15)), maxWidth: 90, lineLimit: 2)
            let values = LoomTextMeasure.clusterValues(.string(text), font: .int(15), maxWidth: .int(90), lineLimit: .int(2))
            XCTAssertEqual(values, .list(clusters.map { c in
                .record([
                    "text": .string(c.text), "index": .int(c.location), "length": .int(c.length), "line": .int(c.line),
                    "x": .double(Double(c.x)), "width": .double(Double(c.advance)), "top": .double(Double(c.top)),
                    "caret": .double(Double(c.caret)), "caretEnd": .double(Double(c.caretEnd)), "baseline": .double(Double(c.baseline)),
                    "font": .string(c.fontName), "size": .double(Double(c.fontSize)), "truncation": .bool(c.token),
                    "glyphs": .int(c.glyphs), "glyphIndex": .int(c.glyphIndex),
                    "lineAscent": .double(Double(c.lineAscent)), "lineDescent": .double(Double(c.lineDescent)),
                ])
            }))
        }
    }

    func testFontRecordNameSelectsANamedFont() {
        let menlo = LoomTextMeasure.font(.record(["size": .double(11.5), "name": .string("Menlo-Regular")]))
        XCTAssertEqual(menlo.fontName, "Menlo-Regular")
        XCTAssertEqual(menlo.pointSize, 11.5)
        let measured = LoomTextMeasure.measure("UQAR EBVW", font: .record(["size": .double(11.5), "name": .string("Menlo-Regular")]), maxWidth: nil, lineLimit: nil)
        let legacy = TextSystem.shapeAttributedText(NSAttributedString(string: "UQAR EBVW", attributes: [.font: NSFont(name: "Menlo-Regular", size: 11.5)!]), maxWidth: .greatestFiniteMagnitude, alignment: .leading)!
        XCTAssertEqual(measured[0], Double(legacy.size.width), accuracy: 0.01)
        XCTAssertEqual(LoomTextMeasure.font(.record(["size": .int(13), "name": .string("NoSuchFont-Regular")])), LoomFont.systemFont(ofSize: 13))
    }

    func testClustersMatchTheGlyphsARenderedTextDraws() throws {
        for (source, font) in [("Kowalski office", "font(size: 15, weight: .semibold)"), ("Hi 👨‍👩‍👧‍👦 🇺🇸 ok", "font(size: 15, weight: .semibold)"), ("UQAR EBVW 7c2G", "font(size: 13)")] {
            let doc = try Document(data: LoomCompiler.compile("ZStack { Text(\"\(source)\").\(font).id(\"t\") }").encoded())
            let view = LoomView(document: doc, theme: .light, frame: NSRect(x: 0, y: 0, width: 600, height: 200))
            view.updateNow()
            var box: TextBox?
            view.runtime.root.forEachDescendant { if $0.style.id == "t" { box = $0.textLayout as? TextBox } }
            let rendered = try XCTUnwrap(box)
            let pens = TextPathLetters.pens(rendered)
            let record: Value = font.contains("semibold") ? .record(["size": .int(15), "weight": .string("semibold")]) : .int(13)
            let clusters = LoomTextMeasure.clusters(source, font: LoomTextMeasure.font(record), maxWidth: .greatestFiniteMagnitude, lineLimit: nil)
            XCTAssertEqual(clusters.count, pens.count, source)
            for c in clusters {
                let pen = try XCTUnwrap(pens[TextPathLetters.PenKey(line: 0, location: c.location)], "\(source) \(c.text)")
                XCTAssertEqual(c.x, pen.x, accuracy: 0.01, "\(source) \(c.text)")
                XCTAssertEqual(c.advance, pen.advance, accuracy: 0.01, "\(source) \(c.text)")
            }
        }
    }

    func testSizeGivesTheUnroundedAttributedStringWidth() throws {
        for (text, size) in [("End-to-end Encrypted", 13.0), ("Sample Contact", 26.0), ("office ffi fl", 15.0), ("محمد عبد الله", 13.0)] {
            let exact = LoomTextMeasure.measure(text, font: .double(size), maxWidth: nil, lineLimit: nil, exact: true)
            let rounded = LoomTextMeasure.measure(text, font: .double(size), maxWidth: nil, lineLimit: nil)
            let legacy = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: CGFloat(size))]).size()
            XCTAssertEqual(exact[0], Double(legacy.width), accuracy: 0.01, text)
            XCTAssertEqual(rounded[0], ceil(exact[0]), text)
            XCTAssertEqual(exact[1], rounded[1], text)
        }
        let legacyKey = floor((NSAttributedString(string: "End-to-end Encrypted", attributes: [.font: NSFont.systemFont(ofSize: 13)]).size().width + 104) * 1.2)
        let source = """
        import text
        VStack {
            Text(str(floor((text.size("End-to-end Encrypted", 13)[0] + 104) * 1.2))).id("key")
            Text(str(floor((text.measure("End-to-end Encrypted", 13)[0] + 104) * 1.2))).id("rounded")
            Text(str(text.size("0000", ["name": "Menlo-Regular", "size": 11.5, "kern": 0.5])[0])).id("menlo")
        }
        """
        let doc = try Document(data: LoomCompiler.compile(source).encoded())
        let view = LoomView(document: doc, theme: .light, frame: NSRect(x: 0, y: 0, width: 400, height: 100))
        view.updateNow()
        var shown: [String: String] = [:]
        view.runtime.root.forEachDescendant { if !$0.style.id.isEmpty { shown[$0.style.id] = $0.style.text } }
        XCTAssertEqual(shown["key"], String(Int(legacyKey)))
        XCTAssertEqual(shown["rounded"], String(Int(legacyKey) + 1))
        let menlo = NSAttributedString(string: "0000", attributes: [.font: NSFont(name: "Menlo-Regular", size: 11.5)!, .kern: CGFloat(0.5)]).size().width
        XCTAssertEqual(Double(shown["menlo"] ?? "") ?? 0, Double(menlo), accuracy: 0.01)
        let trailing = LoomTextMeasure.measure("Sample ", font: .int(13), maxWidth: nil, lineLimit: nil, exact: true)
        let trimmed = NSAttributedString(string: "Sample", attributes: [.font: NSFont.systemFont(ofSize: 13)]).size().width
        XCTAssertEqual(trailing[0], Double(trimmed), accuracy: 0.01)
    }

    func testKernInFontRecordsMatchesAttributedStringKern() {
        let menlo = NSFont(name: "Menlo-Regular", size: 11.5)!
        let zero = NSAttributedString(string: "0", attributes: [.font: menlo]).size().width
        let kern = 0.08 * zero
        let record: Value = .record(["size": .double(11.5), "name": .string("Menlo-Regular"), "kern": .double(Double(kern))])
        for text in ["0000 0000 0000", "UQAR EBVW 7c2G", "EQDtFpEwcFAEcRe5mLVh2N6C0x"] {
            let attributed = NSAttributedString(string: text, attributes: [.font: menlo, .kern: kern])
            let exact = LoomTextMeasure.measure(text, font: record, maxWidth: nil, lineLimit: nil, exact: true)
            XCTAssertEqual(exact[0], Double(attributed.size().width), accuracy: 0.01, text)
            let plain = LoomTextMeasure.measure(text, font: .record(["size": .double(11.5), "name": .string("Menlo-Regular")]), maxWidth: nil, lineLimit: nil, exact: true)
            XCTAssertEqual(exact[0] - plain[0], Double(kern) * Double(text.utf16.count), accuracy: 0.01, text)
            let clusters = LoomTextMeasure.clusterValues(.string(text), font: record, maxWidth: nil, lineLimit: nil).asList ?? []
            let line = CTLineCreateWithAttributedString(attributed)
            var pens: [Int: CGFloat] = [:]
            for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
                let n = CTRunGetGlyphCount(run)
                var indices = [CFIndex](repeating: 0, count: n)
                var positions = [CGPoint](repeating: .zero, count: n)
                CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
                CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
                for k in 0 ..< n { pens[indices[k]] = positions[k].x }
            }
            XCTAssertEqual(clusters.count, text.utf16.count, text)
            for c in clusters {
                guard case let .record(r) = c, let index = r["index"]?.asInt, let x = r["x"]?.asDouble, let width = r["width"]?.asDouble else { continue }
                XCTAssertEqual(x, Double(pens[index] ?? -1), accuracy: 0.01, "\(text) \(index)")
                XCTAssertEqual(width, Double(zero + kern), accuracy: 0.01, "\(text) \(index)")
            }
        }
        let cut = LoomTextMeasure.clusterValues(.string("EQDtFpEwcFAEcRe5mLVh2N6C0x"), font: record, maxWidth: .int(90), lineLimit: .int(1)).asList ?? []
        XCTAssertEqual(cut.last.flatMap { if case let .record(r) = $0 { return r["truncation"] } else { return nil } }, .bool(true))
    }

    func testSpansMeasureAsOneAttributedString() throws {
        var state: UInt64 = 3
        func next(_ n: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(n))
        }
        let semibold15 = NSFont.systemFont(ofSize: 15, weight: .semibold), semibold12 = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let medium20 = NSFont.systemFont(ofSize: 20, weight: .medium), medium15 = NSFont.systemFont(ofSize: 15, weight: .medium)
        let names = ["Plush Pepe", "Durov's Cap", "Precious Peach", "Astral Shard", "Signet Ring of the Very Long Collectible Name"]
        for k in 0 ..< 1000 {
            let parts: [(String, NSFont, Value)]
            let width: CGFloat
            let limit: Int?
            if k % 2 == 0 {
                let integral = (next(3) == 0 ? "-" : "+") + String(next(100_000))
                let fraction = next(4) == 0 ? "" : "." + String(next(1_000_000_000))
                parts = [(integral, semibold15, .record(["text": .string(integral), "size": .int(15), "weight": .string("semibold")])),
                         (fraction, semibold12, .record(["text": .string(fraction), "font": .record(["size": .int(12), "weight": .string("semibold")])]))]
                width = .greatestFiniteMagnitude
                limit = nil
            } else {
                let name = names[next(names.count)]
                let serial = " #" + String(next(100_000))
                parts = [(name, medium20, .record(["text": .string(name), "size": .int(20)])), (serial, medium15, .record(["text": .string(serial), "size": .int(15)]))]
                width = [CGFloat(140), 220, 600][next(3)]
                limit = next(2) == 0 ? nil : 2
            }
            let attributed = NSMutableAttributedString()
            for (text, font, _) in parts where !text.isEmpty { attributed.append(NSAttributedString(string: text, attributes: [.font: font])) }
            let spans = Value.list(parts.map(\.2))
            let base: Value = .record(["weight": .string(k % 2 == 0 ? "semibold" : "medium")])
            let measured = LoomTextMeasure.measure(spans, font: base, maxWidth: width < 1e10 ? .double(Double(width)) : nil, lineLimit: limit.map { .int($0) })
            let legacy = try XCTUnwrap(TextSystem.shapeAttributedText(attributed, maxWidth: width, alignment: .leading, lineLimit: limit))
            XCTAssertEqual(measured[0], Double(legacy.size.width), accuracy: 0.01, attributed.string)
            XCTAssertEqual(measured[1], Double(legacy.size.height), accuracy: 0.01, attributed.string)
            XCTAssertEqual(Int(measured[2]), legacy.lines.count, attributed.string)
            if k % 2 == 0 {
                let exact = LoomTextMeasure.measure(spans, font: base, maxWidth: nil, lineLimit: nil, exact: true)
                XCTAssertEqual(exact[0], Double(attributed.size().width), accuracy: 0.01, attributed.string)
            }
        }
        let doc = try Document(data: LoomCompiler.compile("""
        import text
        VStack {
            let size = text.measure([["text": "Plush Pepe", "size": 20], ["text": " #12345", "size": 15]], ["weight": "medium"], 120)
            Text(str(size[1])).id("h")
            Text(str(count(text.clusters([["text": "12", "weight": "semibold"], ["text": ".5", "size": 12]], 15)))).id("c")
        }
        """).encoded())
        let view = LoomView(document: doc, theme: .light, frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        view.updateNow()
        var shown: [String: String] = [:]
        view.runtime.root.forEachDescendant { if !$0.style.id.isEmpty { shown[$0.style.id] = $0.style.text } }
        let title = NSMutableAttributedString(string: "Plush Pepe", attributes: [.font: medium20])
        title.append(NSAttributedString(string: " #12345", attributes: [.font: medium15]))
        let legacy = try XCTUnwrap(TextSystem.shapeAttributedText(title, maxWidth: 120, alignment: .leading))
        XCTAssertEqual(legacy.lines.count, 2)
        XCTAssertEqual(shown["h"], Value.double(Double(legacy.size.height)).text)
        XCTAssertEqual(shown["c"], "4")
    }
}
