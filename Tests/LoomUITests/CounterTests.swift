import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class CounterTests: XCTestCase {
    private var windows: [NSWindow] = []
    private static var time: CFTimeInterval = 0

    override func tearDown() {
        CounterLayer.clock = CACurrentMediaTime
        windows.forEach { $0.close() }
        windows = []
        super.tearDown()
    }

    private func makeView(_ source: String) throws -> LoomView {
        let doc = try LoomCompiler.compile(source)
        let view = LoomView(document: try Document(data: doc.encoded()), frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        view.updateNow()
        return view
    }

    private func counter(_ view: LoomView) throws -> (Element, CounterLayer) {
        var found: Element?
        view.runtime.root.forEachDescendant { if found == nil, $0.kind == .text { found = $0 } }
        let e = try XCTUnwrap(found)
        return (e, try XCTUnwrap(e.renderObject as? CounterLayer))
    }

    private func glyphs(_ layer: CounterLayer) -> [CALayer] { layer.clip.sublayers ?? [] }

    private func freeze(_ layers: [CounterLayer]) -> CFTimeInterval {
        let start = CACurrentMediaTime()
        CounterTests.time = start
        CounterLayer.clock = { CounterTests.time }
        for l in layers {
            l.clip.speed = 0
            l.clip.timeOffset = start
        }
        CATransaction.flush()
        return start
    }

    private func advance(_ layers: [CounterLayer], to t: CFTimeInterval) {
        CATransaction.flush()
        CounterTests.time = t
        for l in layers { l.clip.timeOffset = t }
        CATransaction.flush()
    }

    private func waitForTheSweep(_ layers: [CounterLayer]) {
        let end = Date().addingTimeInterval(10)
        while layers.contains(where: { $0.outgoingCount > 0 }), Date() < end {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
    }

    func testWholeTextCountMatchesTheGeneralSplit() {
        for text in ["1,234", "-42", "+7", "12 345", "3.5%", "\u{0663}4", "9"] {
            var general: [CounterBox.Segment] = []
            for ch in text { general.append(CounterBox.Segment(text: String(ch), numeric: Int(String(ch)) != nil)) }
            XCTAssertEqual(CounterBox.segments(text, count: text), general, text)
        }
        let m = CounterBox.match(["1", "2", "3"], ["1", "3"])
        XCTAssertEqual(m.kept, [0: 0, 1: 2])
        XCTAssertEqual(m.removed, [1])
        XCTAssertNil(m.replaced(0))
    }

    func testSegmentsFollowCount() {
        XCTAssertEqual(CounterBox.segments("128", count: "128").map(\.text), ["1", "2", "8"])
        let partial = CounterBox.segments("12 participants", count: "12")
        XCTAssertEqual(partial.map(\.text), ["1", "2", " participants"])
        XCTAssertEqual(partial.map(\.numeric), [true, true, false])
        XCTAssertEqual(CounterBox.segments("1.2K", count: "1234").map(\.text), ["1.2K"])
        XCTAssertEqual(CounterBox.segments("ab", count: "").map(\.text), ["ab"])
        XCTAssertEqual(CounterBox.numericValue(CounterBox.segments("1:05", count: "1:05")), 105)
        XCTAssertEqual(CounterBox.numericValue(CounterBox.segments("-5", count: "-5")), -5)
        XCTAssertEqual(CounterBox.numericValue(CounterBox.segments("\u{2212}3 km", count: "3")), -3)
        XCTAssertEqual(CounterBox.numericValue(CounterBox.segments("COVID-19", count: "19")), 19)
    }

    func testMatchKeepsPrefixAndSuffixAndAlignsTheRestRight() {
        let grow = CounterBox.match(["9", "9"], ["1", "0", "0"])
        XCTAssertEqual(grow.replaced, [1: 0, 2: 1])
        XCTAssertTrue(grow.kept.isEmpty)
        XCTAssertTrue(grow.removed.isEmpty)
        let tick = CounterBox.match(["1", ",", "2", "3", "4"], ["1", ",", "2", "3", "5"])
        XCTAssertEqual(tick.kept, [0: 0, 1: 1, 2: 2, 3: 3])
        XCTAssertEqual(tick.replaced, [4: 4])
        let shrink = CounterBox.match(["1", ",", "0", "0", "0"], ["9", "9", "9"])
        XCTAssertEqual(shrink.replaced, [0: 2, 1: 3, 2: 4])
        XCTAssertEqual(shrink.removed, [0, 1])
        let comma = CounterBox.match(["1", ",", "9", "9", "9"], ["2", ",", "0", "0", "0"])
        XCTAssertEqual(comma.kept, [1: 1])
        XCTAssertEqual(comma.replaced.count, 4)
    }

    func testCompilesCounterModifiersAndRejectsModes() throws {
        let doc = try LoomCompiler.compile("state n = 1\nVStack { Text(\"\\(n)\").counter() Text(\"b 1\").counter(count: \"1\", reversed: true) }")
        let rt = LoomRuntime(document: try Document(data: doc.encoded()))
        var texts: [Element] = []
        rt.root.forEachDescendant { if $0.kind == .text { texts.append($0) } }
        XCTAssertEqual(texts.map { $0.style.counter.isEmpty }, [false, false])
        XCTAssertEqual(texts[1].style.counterCount, "1")
        XCTAssertTrue(texts[1].style.counterReversed)
        XCTAssertThrowsError(try LoomCompiler.compile("Text(\"a\").counter(\"rolling\")"))
    }

    func testDigitsAreTabularAndPlacedLikeTheWholeLine() throws {
        let view = try makeView("state n = 11\nVStack(alignment: .leading) { Text(\"\\(n)\").counter() }")
        let (e, layer) = try counter(view)
        let box = try XCTUnwrap(e.textLayout as? CounterBox)
        XCTAssertEqual(box.key.font.digits, true)
        XCTAssertEqual(box.boxes[0].size.width, box.boxes[1].size.width, accuracy: 0.01)
        XCTAssertEqual(box.offsets[1], box.advances[0], accuracy: 0.01)
        XCTAssertEqual(box.advances[0], box.advances[1], accuracy: 0.01)
        XCTAssertEqual(e.frame.width, box.size.width)
        XCTAssertEqual(layer.glyphCount, 2)
        view.runtime.set("n", .int(10))
        view.updateNow()
        let after = try XCTUnwrap(e.textLayout as? CounterBox)
        XCTAssertEqual(after.size.width, box.size.width, accuracy: 0.01)
    }

    private func makeView(_ source: String, family: LoomFontFamily?) throws -> LoomView {
        let view = try makeView(source)
        guard let family else { return view }
        var theme = view.theme
        theme.fontFamily = family
        view.theme = theme
        view.updateNow()
        return view
    }

    private func staticTextLayer(_ view: LoomView) throws -> (Element, TextLayer) {
        var found: Element?
        view.runtime.root.forEachDescendant { if found == nil, $0.kind == .text { found = $0 } }
        let e = try XCTUnwrap(found)
        return (e, try XCTUnwrap(e.renderObject as? TextLayer))
    }

    func testCounterAtRestDrawsEveryGlyphWhereStaticTextDrawsItForAnyFont() throws {
        let avenir = try XCTUnwrap(NSFont(name: "AvenirNext-Regular", size: 12), "Avenir Next ships with macOS")
        XCTAssertGreaterThan(avenir.ascender - avenir.capHeight, NSFont.systemFont(ofSize: 12).ascender - NSFont.systemFont(ofSize: 12).capHeight, "a family with a taller ascender than the system font")
        let family = LoomFontFamily(id: "avenir", font: { size, weight, _ in
            NSFont(name: weight.rawValue >= NSFont.Weight.semibold.rawValue ? "AvenirNext-Bold" : "AvenirNext-Regular", size: size) ?? .systemFont(ofSize: size)
        })
        for family in [nil, family] {
            for size in [10, 12, 13, 15] {
                for text in ["250", "4.7 MB", "1,089"] {
                    func badge(_ counter: Bool) -> String {
                        "state t = \"\(text)\"\nVStack(alignment: .leading) { HStack(spacing: 0) { Text(t).font(size: \(size), weight: .bold).monospaced(\"digits\").lineLimit(1).padding(h: 5)\(counter ? ".counter()" : "") }.justify(.center).pixelCenter(\"round\").frame(minWidth: 19, height: 23) }"
                    }
                    let plain = try makeView(badge(false), family: family)
                    let rolling = try makeView(badge(true), family: family)
                    let (te, textLayer) = try staticTextLayer(plain)
                    let (ce, layer) = try counter(rolling)
                    let label = "\(family?.id ?? "system") \(size) \"\(text)\""
                    let staticBox = try XCTUnwrap(te.textLayout as? TextBox, label)
                    let counterBox = try XCTUnwrap(ce.textLayout as? CounterBox, label)
                    XCTAssertEqual(plain.textSystem.theme.font(counterBox.key.font).fontName, plain.textSystem.theme.font(staticBox.key.font).fontName, label)
                    if family != nil { XCTAssertTrue(plain.textSystem.theme.font(staticBox.key.font).fontName.hasPrefix("AvenirNext"), label) }
                    XCTAssertEqual(ce.frame, te.frame, label)
                    XCTAssertEqual(counterBox.size, staticBox.size, label)
                    XCTAssertEqual(counterBox.baseline, staticBox.origins[0].y, label)
                    let line = try XCTUnwrap(staticBox.lines.first, label)
                    let textOrigin = TextLayer.origin(staticBox, bounds: textLayer.bounds, inset: textLayer.inset, align: textLayer.align)
                    for scale: CGFloat in [1, 2] {
                        layer.contentsScale = scale
                        layer.rerasterize()
                        let glyphs = glyphs(layer)
                        XCTAssertEqual(glyphs.count, counterBox.segments.count, label)
                        var u = 0
                        for (i, g) in glyphs.enumerated() {
                            let seg = counterBox.segments[i]
                            XCTAssertTrue(CATransform3DIsIdentity(g.transform), label)
                            XCTAssertEqual(g.opacity, 1, label)
                            XCTAssertEqual(counterBox.boxes[i].origins[0].y, staticBox.origins[0].y, "\(label) segment \(seg.text) baseline")
                            let x = counterBox.offsets[i]
                            let frac = x - floor(x * scale) / scale
                            let drawn = g.convert(CGPoint(x: CounterLayer.pad + frac + counterBox.boxes[i].origins[0].x, y: CounterLayer.pad + counterBox.boxes[i].origins[0].y), to: layer)
                            let expected = CGPoint(x: textOrigin.x + staticBox.origins[0].x + CGFloat(CTLineGetOffsetForStringIndex(line, u, nil)), y: textOrigin.y + staticBox.origins[0].y)
                            XCTAssertEqual(drawn.x, expected.x, accuracy: 0.001, "\(label) @\(scale)x glyph \(i) x")
                            XCTAssertEqual(drawn.y, expected.y, accuracy: 0.001, "\(label) @\(scale)x glyph \(i) baseline")
                            XCTAssertEqual(g.frame.minX * scale, (g.frame.minX * scale).rounded(), accuracy: 0.001, "\(label) @\(scale)x glyph \(i) is pixel aligned")
                            u += seg.text.utf16.count
                        }
                    }
                }
            }
        }
    }

    func testDigitSwapReusesTheWholeLineMetricsExactly() throws {
        let pairs: [(String, String, String?)] = [
            ("11", "10", nil), ("19", "20", nil), ("1,234", "9,876", nil), ("-42", "-57", nil), ("3.5%", "8.1%", nil),
            ("12 345", "67 890", nil), ("1:05", "4:59", nil), ("$100", "$711", nil), ("0", "1", nil), ("7777", "1111", nil),
            ("12 participants", "47 participants", "12"), ("a 1 b", "a 8 b", "1")
        ]
        for size in [9, 11, 13, 17, 24] {
            for weight in ["regular", "medium", "bold"] {
                for (from, to, count) in pairs {
                    let countText = count.map { c -> String in from == to ? c : String(to.filter(\.isNumber).prefix(c.count)) }
                    let source = "state t = \"\(from)\"\nstate c = \"\(count ?? "")\"\nVStack(alignment: .leading) { Text(t).font(size: \(size), weight: \"\(weight)\").counter(\(count == nil ? "" : "count: c")) }"
                    let view = try makeView(source)
                    let (e, _) = try counter(view)
                    let first = try XCTUnwrap(e.textLayout as? CounterBox)
                    view.runtime.set("t", .string(to))
                    if let countText { view.runtime.set("c", .string(countText)) }
                    view.updateNow()
                    let swapped = try XCTUnwrap(e.textLayout as? CounterBox)
                    XCTAssertFalse(swapped === first, "\(from) -> \(to)")
                    XCTAssertNotNil(CounterBox.digitSwap(first, key: swapped.key, segments: swapped.segments, box: { view.textSystem.box(for: TextKey(text: $0, font: swapped.key.font, lineLimit: 1, align: .start, strike: false, underline: false)) }), "\(from) -> \(to)")
                    e.textLayout = nil
                    let full = view.textSystem.counterBox(e)
                    let label = "\(from) -> \(to) at \(size) \(weight)"
                    XCTAssertEqual(swapped.segments, full.segments, label)
                    XCTAssertEqual(swapped.offsets, full.offsets, label)
                    XCTAssertEqual(swapped.advances, full.advances, label)
                    XCTAssertEqual(swapped.size, full.size, label)
                    XCTAssertEqual(swapped.baseline, full.baseline, label)
                    XCTAssertEqual(swapped.mid, full.mid, label)
                    XCTAssertEqual(swapped.morphHeight, full.morphHeight, label)
                    XCTAssertEqual(swapped.boxes.map(\.size), full.boxes.map(\.size), label)
                    XCTAssertEqual(swapped.key, full.key, label)
                }
            }
        }
    }

    func testDigitSwapRefusesStructuralChanges() {
        func seg(_ t: String) -> [CounterBox.Segment] { CounterBox.segments(t, count: t) }
        let system = TextSystem(theme: .light)
        var font = FontSpec(); font.digits = true
        func full(_ t: String) -> CounterBox {
            let key = CounterBox.Key(text: t, font: font, count: t)
            let boxes = seg(t).map { system.box(for: TextKey(text: $0.text, font: font, lineLimit: 1, align: .start, strike: false, underline: false)) }
            return CounterBox(key: key, segments: seg(t), boxes: boxes, offsets: boxes.map { _ in 0 }, advances: boxes.map { _ in 0 }, size: .zero, baseline: 0, mid: 0, morphHeight: 0)
        }
        let lookup: (String) -> TextBox = { system.box(for: TextKey(text: $0, font: font, lineLimit: 1, align: .start, strike: false, underline: false)) }
        for (a, b) in [("99", "100"), ("1,234", "1.234"), ("12", "12"), ("-4", "+4"), ("1", "a")] {
            XCTAssertNil(CounterBox.digitSwap(full(a), key: CounterBox.Key(text: b, font: font, count: b), segments: seg(b), box: lookup), "\(a) -> \(b)")
        }
        XCTAssertNotNil(CounterBox.digitSwap(full("1,234"), key: CounterBox.Key(text: "1,235", font: font, count: "1,235"), segments: seg("1,235"), box: lookup))
    }

    func testChangedDigitMorphsUpWithTheWalletCurveAndLeaves() throws {
        let view = try makeView("state n = 18\nVStack(alignment: .leading) { Text(\"\\(n)\").counter() }")
        view.window?.orderFrontRegardless()
        let (e, layer) = try counter(view)
        let start = freeze([layer])
        let before = glyphs(layer)
        view.runtime.set("n", .int(19))
        view.updateNow()
        XCTAssertEqual(layer.glyphCount, 2)
        XCTAssertEqual(layer.outgoingCount, 1)
        XCTAssertTrue((before[0].animationKeys() ?? []).isEmpty, "the unchanged digit stays still")
        let incoming = try XCTUnwrap(glyphs(layer).first { !before.contains($0) })
        let morph = try XCTUnwrap(incoming.animation(forKey: "transform") as? CABasicAnimation)
        XCTAssertEqual(morph.duration, 0.42)
        var c1: [Float] = [0, 0], c2: [Float] = [0, 0]
        morph.timingFunction?.getControlPoint(at: 1, values: &c1)
        morph.timingFunction?.getControlPoint(at: 2, values: &c2)
        XCTAssertEqual(c1 + c2, [0.3, 0, 0.2, 1])
        let box = try XCTUnwrap(e.textLayout as? CounterBox)
        let from = try XCTUnwrap(morph.fromValue as? NSValue).caTransform3DValue
        XCTAssertEqual(from.m42, box.morphHeight * 0.6, accuracy: 0.01, "the new digit rises from below")
        XCTAssertEqual(from.m11, 0.3, accuracy: 0.001)
        let fade = try XCTUnwrap(incoming.animation(forKey: "opacity") as? CABasicAnimation)
        XCTAssertEqual((fade.fromValue as? NSNumber)?.doubleValue ?? -1, 0, accuracy: 0.001)
        let outgoing = before[1]
        let leave = try XCTUnwrap(outgoing.animation(forKey: "transform") as? CABasicAnimation)
        XCTAssertLessThan(try XCTUnwrap(leave.toValue as? NSValue).caTransform3DValue.m42, 0, "the old digit leaves upwards")
        advance([layer], to: start + 0.6)
        waitForTheSweep([layer])
        XCTAssertNil(outgoing.superlayer)
        XCTAssertEqual(layer.outgoingCount, 0)
        XCTAssertEqual(glyphs(layer).count, 2)
    }

    func testSmallerNumberMorphsDownAndReversedFlipsIt() throws {
        let view = try makeView("state n = 19\nVStack(alignment: .leading) { Text(\"\\(n)\").counter() Text(\"\\(n)\").counter(reversed: true) }")
        var layers: [CounterLayer] = []
        view.runtime.root.forEachDescendant { if let l = $0.renderObject as? CounterLayer { layers.append(l) } }
        XCTAssertEqual(layers.count, 2)
        let before = layers.map { glyphs($0) }
        view.runtime.set("n", .int(18))
        view.updateNow()
        let directions: [CGFloat] = zip(layers, before).compactMap { l, b in
            guard let g = glyphs(l).first(where: { !b.contains($0) }), let a = g.animation(forKey: "transform") as? CABasicAnimation, let from = a.fromValue as? NSValue else { return nil }
            return from.caTransform3DValue.m42
        }
        XCTAssertEqual(directions.count, 2)
        XCTAssertLessThan(directions[0], 0)
        XCTAssertGreaterThan(directions[1], 0)
    }

    func testGrowingNumberSlidesKeptSlotsAndAddsTheNewDigit() throws {
        let view = try makeView("state n = 999\nVStack(alignment: .leading) { Text(\"\\(n)\").counter() }")
        let (_, layer) = try counter(view)
        let before = glyphs(layer)
        view.runtime.set("n", .int(1000))
        view.updateNow()
        XCTAssertEqual(layer.glyphCount, 4)
        XCTAssertEqual(layer.outgoingCount, 3)
        for g in before {
            XCTAssertNotNil(g.animationKeys()?.first { $0.hasPrefix("slide") }, "the old digit follows its slot")
        }
    }

    func testCentredCounterGlidesToItsNewPlaceWhenTheWidthChanges() throws {
        let view = try makeView("state n = 99\nVStack(alignment: .center) { Text(\"\\(n)\").counter() }.frame(width: 200)")
        let (e, layer) = try counter(view)
        let x0 = e.frame.minX
        view.runtime.set("n", .int(100))
        view.updateNow()
        XCTAssertLessThan(e.frame.minX, x0)
        let key = try XCTUnwrap(layer.clip.animationKeys()?.first { $0.hasPrefix("slide") })
        let slide = try XCTUnwrap(layer.clip.animation(forKey: key) as? CABasicAnimation)
        XCTAssertTrue(slide.isAdditive)
        XCTAssertEqual(try XCTUnwrap(slide.fromValue as? NSValue).pointValue.x, x0 - e.frame.minX, accuracy: 0.01)
    }

    func testInterruptionContinuesFromThePresentationAndRevivesTheOldDigit() throws {
        let view = try makeView("state n = 18\nVStack(alignment: .leading) { Text(\"\\(n)\").counter() }")
        view.window?.orderFrontRegardless()
        let (_, layer) = try counter(view)
        let start = freeze([layer])
        let eight = glyphs(layer)[1]
        view.runtime.set("n", .int(19))
        view.updateNow()
        CATransaction.flush()
        XCTAssertEqual(try XCTUnwrap(eight.animation(forKey: "opacity")).beginTime, start)
        advance([layer], to: start + 0.12)
        let mid = try XCTUnwrap(eight.presentation()).opacity
        XCTAssertGreaterThan(mid, 0.01)
        XCTAssertLessThan(mid, 0.99)
        view.runtime.set("n", .int(18))
        view.updateNow()
        XCTAssertEqual(layer.glyphCount, 2)
        XCTAssertTrue(glyphs(layer).contains(eight), "the leaving 8 comes back instead of a new layer")
        let fade = try XCTUnwrap(eight.animation(forKey: "opacity") as? CABasicAnimation)
        XCTAssertEqual(Float((fade.fromValue as? NSNumber)?.doubleValue ?? -1), mid, accuracy: 0.001)
        XCTAssertEqual((fade.toValue as? NSNumber)?.doubleValue, 1)
        advance([layer], to: start + 0.72)
        waitForTheSweep([layer])
        XCTAssertEqual(glyphs(layer).count, 2)
        XCTAssertEqual(layer.outgoingCount, 0)
    }

    func testUpdatesFasterThanTheMorphRetargetTheRunningRoll() throws {
        let view = try makeView("state n = 10\nVStack(alignment: .leading) { Text(\"\\(n)\").counter() }")
        view.window?.orderFrontRegardless()
        let (_, layer) = try counter(view)
        let start = freeze([layer])
        for n in 11...40 {
            advance([layer], to: start + Double(n - 10) * 0.01)
            view.runtime.set("n", .int(n))
            view.updateNow()
        }
        XCTAssertEqual(layer.glyphCount, 2)
        XCTAssertLessThanOrEqual(glyphs(layer).count, 5, "a burst keeps one roll per slot instead of a layer per update")
        XCTAssertLessThanOrEqual(layer.outgoingCount, 3)
        let shown = glyphs(layer).compactMap { $0 as? CounterLayer.Glyph }.filter { $0.animation(forKey: "opacity").map { ($0 as? CABasicAnimation)?.toValue as? NSNumber == 1 } ?? true }
        XCTAssertEqual(shown.sorted { $0.position.x < $1.position.x }.map(\.segment.text).joined(), "40")
        for g in glyphs(layer) { XCTAssertLessThanOrEqual(g.animationKeys()?.count ?? 0, 3) }
        advance([layer], to: start + 0.9)
        waitForTheSweep([layer])
        XCTAssertEqual(layer.outgoingCount, 0)
        XCTAssertEqual(glyphs(layer).compactMap { $0 as? CounterLayer.Glyph }.sorted { $0.position.x < $1.position.x }.map(\.segment.text).joined(), "40")
    }

    func testRetargetStartsFromThePresentedMorph() throws {
        let view = try makeView("state n = 18\nVStack(alignment: .leading) { Text(\"\\(n)\").counter() }")
        view.window?.orderFrontRegardless()
        let (_, layer) = try counter(view)
        let start = freeze([layer])
        view.runtime.set("n", .int(19))
        view.updateNow()
        CATransaction.flush()
        let moving = glyphs(layer).compactMap { $0 as? CounterLayer.Glyph }.filter { $0.animation(forKey: "opacity") != nil }
        XCTAssertEqual(moving.count, 2)
        XCTAssertEqual(try XCTUnwrap(moving.first?.animation(forKey: "opacity")).beginTime, start)
        for d in [0.05, 0.12, 0.21, 0.3, 0.4] {
            advance([layer], to: start + d)
            for g in moving {
                let p = try XCTUnwrap(g.presentation())
                let (t, o) = CounterLayer.current(g)
                XCTAssertEqual(o, p.opacity, accuracy: 0.01)
                XCTAssertEqual(t.m22, p.transform.m22, accuracy: 0.01)
                XCTAssertEqual(t.m42, p.transform.m42, accuracy: 0.1)
            }
        }
        XCTAssertEqual(CounterLayer.progress(0), 0, accuracy: 1e-6)
        XCTAssertEqual(CounterLayer.progress(1), 1, accuracy: 1e-6)
    }

    func testFirstValueAndRecolourDoNotAnimate() throws {
        let view = try makeView("state n = 5\nstate c = \"text\"\nVStack(alignment: .leading) { Text(\"\\(n)\").counter().foreground(c) }")
        let (_, layer) = try counter(view)
        XCTAssertTrue(glyphs(layer).allSatisfy { ($0.animationKeys() ?? []).isEmpty })
        view.runtime.set("c", .string("accent"))
        view.updateNow()
        XCTAssertTrue(glyphs(layer).allSatisfy { ($0.animationKeys() ?? []).isEmpty })
        view.runtime.set("n", .int(6))
        view.runtime.set("c", .string("text"))
        view.updateNow()
        XCTAssertEqual(glyphs(layer).count, 1)
        XCTAssertTrue(glyphs(layer).allSatisfy { ($0.animationKeys() ?? []).isEmpty })
    }

    private func drain(timeout: TimeInterval = 5, until done: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !done() && Date() < deadline {
            autoreleasepool {
                _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.005))
            }
        }
    }

    func testCounterViewIsFreedWhileAnimating() throws {
        weak var weakView: LoomView?
        weak var weakGlyph: CALayer?
        try autoreleasepool {
            let view = try makeView("state n = 9\nVStack { Text(\"\\(n)\").counter() }")
            view.runtime.set("n", .int(10))
            view.updateNow()
            let (_, layer) = try counter(view)
            weakGlyph = layer.clip.sublayers?.first
            weakView = view
            windows.forEach { $0.contentView = nil; $0.close() }
            windows = []
        }
        drain { weakView == nil && weakGlyph == nil }
        XCTAssertNil(weakView, "LoomView with a running counter leaked")
        XCTAssertNil(weakGlyph, "counter glyph leaked")
    }

    func testCounterViewIsFreedAfterItsAnimationsEnd() throws {
        weak var weakView: LoomView?
        try autoreleasepool {
            let view = try makeView("state n = 9\nWrap { for i in range(20) { Text(\"\\(n + i)\").counter() Text(\"a\\(n)\").counter(count: \"\\(n)\") } }")
            view.window?.orderFrontRegardless()
            var layers: [CounterLayer] = []
            view.runtime.root.forEachDescendant { if let l = $0.renderObject as? CounterLayer { layers.append(l) } }
            XCTAssertEqual(layers.count, 40)
            let start = freeze(layers)
            view.runtime.set("n", .int(10))
            view.updateNow()
            XCTAssertGreaterThan(layers.map(\.outgoingCount).reduce(0, +), 0)
            advance(layers, to: start + 0.6)
            waitForTheSweep(layers)
            XCTAssertEqual(layers.map(\.outgoingCount).reduce(0, +), 0)
            layers = []
            weakView = view
            windows.forEach { $0.contentView = nil; $0.close() }
            windows = []
        }
        drain { weakView == nil }
        XCTAssertNil(weakView, "LoomView leaked after counter animations")
    }
}
