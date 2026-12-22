import AppKit
import CoreText
import XCTest
import LoomCompiler
import LoomCore
@testable import LoomUI

final class RenderedTextFindTests: XCTestCase {
    private var application: NSApplication?

    override func setUp() {
        super.setUp()
        application = NSApp
        if ProcessInfo.processInfo.environment["LOOM_WINDOWLESS_TESTS"] == "1" { XCTAssertNil(application) }
    }

    override func tearDown() {
        XCTAssertTrue(NSApp === application)
        super.tearDown()
    }

    private func view(_ source: String, height: CGFloat = 300) throws -> LoomView {
        XCTAssertTrue(NSApp === application)
        let document = try LoomCompiler.compile(source, trust: .app)
        let view = LoomView(document: document, frame: CGRect(x: 0, y: 0, width: 360, height: height), trust: .app, startsSources: false)
        view.updateNow()
        XCTAssertNil(view.window)
        XCTAssertTrue(NSApp === application)
        return view
    }

    private func text(_ source: String) throws -> LoomView {
        try view("VStack(alignment: .leading) { \(source) }")
    }

    func testUTF16LiteralCaseInsensitiveAndSegmentBoundaries() throws {
        let view = try text("""
        Text("A😀café .*[x] 😀").selectable().id("one")
        Text("CAFÉ").selectable().id("two")
        """)
        let snapshot = view.renderedTextSnapshot()
        XCTAssertTrue(snapshot.isComplete)
        XCTAssertEqual(snapshot.segments.map(\.text), ["A😀café .*[x] 😀", "CAFÉ"])
        XCTAssertEqual(snapshot.matches("😀").map(\.range), [NSRange(location: 1, length: 2), NSRange(location: 14, length: 2)])
        XCTAssertEqual(snapshot.matches("café").count, 2)
        XCTAssertEqual(snapshot.matches(".*[x]").first?.range, NSRange(location: 8, length: 5))
        XCTAssertTrue(snapshot.matches("x] 😀CAFÉ").isEmpty)
        XCTAssertTrue(snapshot.matches("").isEmpty)
    }

    func testLiteralReplacementSplitsFindableTextWithoutChangingUnicodeOffsets() throws {
        let view = try text("""
        Text("left\u{fffc}right").selectable()
        Text("office café e\u{301} 😀").selectable()
        """)
        let snapshot = view.renderedTextSnapshot()
        XCTAssertTrue(snapshot.isComplete)
        XCTAssertEqual(snapshot.segments.map(\.text), ["left", "right", "office café e\u{301} 😀"])
        XCTAssertEqual(snapshot.segments.prefix(2).map(\.sourceRange), [NSRange(location: 0, length: 4), NSRange(location: 5, length: 5)])
        XCTAssertTrue(snapshot.matches("leftright").isEmpty)
        XCTAssertTrue(snapshot.matches("\u{fffc}").isEmpty)
        let emoji = try XCTUnwrap(snapshot.matches("😀").first)
        XCTAssertEqual(emoji.range, NSRange(location: 15, length: 2))
        XCTAssertFalse(view.rects(for: emoji).isEmpty)
    }

    func testBidiUsesGlyphClustersNotEndpointRectangle() throws {
        let view = try text("Text(\"abc אבג def\").selectable()")
        let snapshot = view.renderedTextSnapshot()
        let latin = view.rects(for: try XCTUnwrap(snapshot.matches("abc").first))
        let hebrew = view.rects(for: try XCTUnwrap(snapshot.matches("אבג").first))
        let trailing = view.rects(for: try XCTUnwrap(snapshot.matches("def").first))
        XCTAssertEqual(latin.count, 1)
        XCTAssertEqual(hebrew.count, 1)
        XCTAssertEqual(trailing.count, 1)
        XCTAssertLessThanOrEqual(latin[0].maxX, hebrew[0].minX)
        XCTAssertLessThanOrEqual(hebrew[0].maxX, trailing[0].minX)
        XCTAssertEqual(view.rects(for: try XCTUnwrap(snapshot.matches(" א").first)).count, 2)
    }

    func testLigaturesCombiningMarksAndWrappedRanges() throws {
        let view = try text("Text(\"office é 😀 first second third fourth\").font(size: 18).frame(width: 115).selectable()")
        let snapshot = view.renderedTextSnapshot()
        for query in ["f", "é", "😀"] {
            let rects = view.rects(for: try XCTUnwrap(snapshot.matches(query).first))
            XCTAssertFalse(rects.isEmpty)
            XCTAssertTrue(rects.allSatisfy { $0.width > 0 && $0.height > 0 })
        }
        XCTAssertGreaterThan(view.rects(for: try XCTUnwrap(snapshot.matches("first second third").first)).count, 1)
    }

    func testTailHeadMiddleTruncationExcludesTokensAndUndrawnUTF16() throws {
        for mode in ["tail", "head", "middle"] {
            let view = try text("Text(\"PREFIX a long hidden middle SUFFIX\").font(size: 16).lineLimit(1).lineBreak(.\(mode)).frame(width: 125).selectable().id(\"t\")")
            let snapshot = view.renderedTextSnapshot()
            XCTAssertTrue(snapshot.matches("hidden").isEmpty)
            XCTAssertTrue(snapshot.matches("…").isEmpty)
            XCTAssertLessThan(snapshot.segments.reduce(0) { $0 + ($1.text as NSString).length }, 33)
            XCTAssertTrue(snapshot.segments.allSatisfy { !$0.text.contains("hidden") })
            if mode == "head" { XCTAssertFalse(snapshot.matches("SUFFIX").isEmpty); XCTAssertTrue(snapshot.matches("PREFIX").isEmpty) }
            if mode == "tail" { XCTAssertFalse(snapshot.matches("PREFIX").isEmpty); XCTAssertTrue(snapshot.matches("SUFFIX").isEmpty) }
        }
    }

    func testFindKeepsSourceOffsetsForWrappedAndTruncatedClusters() throws {
        let start = "L e\u{301} 👩🏽‍💻"
        let end = "R office 🚲"
        let padding = String(repeating: " wrap", count: 40)
        let content = start + padding + " hidden " + padding + " " + end
        for mode in ["wrap", "head", "middle", "tail"] {
            let limit = mode == "wrap" ? "" : ".lineLimit(1).lineBreak(.\(mode))"
            let view = try text("Text(\"\(content)\").font(size: 16)\(limit).frame(width: 260).selectable()")
            let snapshot = view.renderedTextSnapshot()
            XCTAssertTrue(snapshot.isComplete)
            XCTAssertEqual(snapshot.matches("hidden").count, mode == "wrap" ? 1 : 0)
            XCTAssertTrue(snapshot.matches("…").isEmpty)
            for (query, visible) in [("e\u{301}", mode != "head"), ("👩🏽‍💻", mode != "head"), ("office", mode != "tail"), ("🚲", mode != "tail")] {
                let hits = snapshot.matches(query)
                XCTAssertEqual(hits.count, visible ? 1 : 0, "\(mode) \(query)")
                if let hit = hits.first {
                    let segment = try XCTUnwrap(snapshot.segments.first { $0.id == hit.segmentID })
                    let range = NSRange(location: segment.sourceRange.location + hit.range.location, length: hit.range.length)
                    XCTAssertEqual(range, (content as NSString).range(of: query))
                    XCTAssertFalse(view.rects(for: hit).isEmpty)
                }
            }
        }
    }

    func testQuotedTruncationDoesNotExposeTail() throws {
        let view = try text("Text(spans: [[\"text\": \"visible long quoted secret suffix\", \"quote\": [\"id\": \"q\", \"color\": \"accent\"]]]).lineLimit(1).frame(width: 80).selectable()")
        let snapshot = view.renderedTextSnapshot()
        XCTAssertFalse(snapshot.segments.isEmpty)
        XCTAssertTrue(snapshot.matches("secret").isEmpty)
        XCTAssertTrue(snapshot.matches("…").isEmpty)
    }

    func testInlineAndSpoilersAreSeparateBoundariesUntilRevealed() throws {
        let view = try text("""
        Text(spans: [["text": "ab"], ["text": "SECRET", "spoiler": true], ["text": "cd"], ["text": "INLINE", "emoji": "emoji"], ["text": "ef"]]).selectable().id("t")
        """)
        let before = view.renderedTextSnapshot()
        XCTAssertEqual(before.segments.map(\.text), ["ab", "cd", "ef"])
        for query in ["SECRET", "INLINE", "abcd", "cdef"] { XCTAssertTrue(before.matches(query).isEmpty) }
        let layer = try XCTUnwrap(view.element(id: "t")?.renderObject as? TextLayer)
        layer.reveal()
        XCTAssertFalse(view.isCurrent(before))
        let after = view.renderedTextSnapshot()
        XCTAssertEqual(after.matches("SECRET").count, 1)
        XCTAssertTrue(after.matches("INLINE").isEmpty)
        XCTAssertTrue(NSApp === application)
    }

    func testCollapsedHiddenOpacityAndTransparentInkExcluded() throws {
        let view = try view("""
        state expanded = false
        VStack(alignment: .leading) {
            Text("visible").selectable()
            if expanded { Text("collapsed").selectable() }
            VStack { Text("hidden child").selectable() }.hidden()
            VStack { Text("transparent parent").selectable() }.opacity(0)
            Text(spans: [["text": "before"], ["text": "invisible", "color": "#00000000"], ["text": "after"]]).selectable()
        }
        """)
        let snapshot = view.renderedTextSnapshot()
        for query in ["collapsed", "hidden", "transparent", "invisible", "beforeafter"] { XCTAssertTrue(snapshot.matches(query).isEmpty, "\(query): \(snapshot.segments.map(\.text))") }
        view.runtime.set("expanded", .bool(true))
        XCTAssertFalse(view.isCurrent(snapshot))
        XCTAssertEqual(view.renderedTextSnapshot().omissions, [.pendingUpdate])
        view.updateNow()
        XCTAssertEqual(view.renderedTextSnapshot().matches("collapsed").count, 1)
    }

    func testClippingExcludesUndrawnLinesAndClipsGeometry() throws {
        let view = try view("""
        VStack(alignment: .leading) {
            ZStack(alignment: .topLeading) {
                Text("visible\nhidden").font(size: 16).selectable().id("t")
            }.frame(width: 100, height: 16).clip().id("clip")
        }
        """)
        let snapshot = view.renderedTextSnapshot()
        XCTAssertFalse(snapshot.matches("visible").isEmpty)
        XCTAssertTrue(snapshot.matches("hidden").isEmpty)
        let clip = view.rect(of: try XCTUnwrap(view.element(id: "clip")))
        XCTAssertTrue(view.rects(for: try XCTUnwrap(snapshot.matches("visible").first)).allSatisfy { clip.contains($0) })
    }

    func testSelectionPreservedAndHighlightsAreIndependent() throws {
        let view = try text("Text(\"cat cat\").selectable().id(\"t\")")
        let element = try XCTUnwrap(view.element(id: "t"))
        view.setTextSelection(element, NSRange(location: 0, length: 3))
        let snapshot = view.renderedTextSnapshot()
        let matches = snapshot.matches("cat")
        XCTAssertEqual(matches.count, 2)
        let normal = view.theme.color(.token("accent"), default: "accent").copy(alpha: 0.2)!
        XCTAssertTrue(view.setFindHighlights(matches, selected: matches.last, color: normal, selectedColor: normal))
        XCTAssertEqual(view.selectedText, "cat")
        XCTAssertEqual(view.selectedTextRange, NSRange(location: 0, length: 3))
        XCTAssertFalse(view.renderedTextState!.overlays.isEmpty)
        view.clearFindHighlights()
        XCTAssertEqual(view.selectedText, "cat")
        XCTAssertTrue(view.renderedTextState!.overlays.isEmpty)
        XCTAssertTrue(view.isCurrent(snapshot))
    }

    func testRelayoutReplacementAndForeignViewsRejectOldResults() throws {
        let view = try view("state value = \"old target\"\nVStack { Text(value).selectable().id(\"t\") }")
        let snapshot = view.renderedTextSnapshot()
        let match = try XCTUnwrap(snapshot.matches("target").first)
        let other = try text("Text(\"old target\").selectable()")
        XCTAssertTrue(other.rects(for: match).isEmpty)
        view.runtime.set("value", .string("new text"))
        XCTAssertTrue(view.rects(for: match).isEmpty)
        view.updateNow()
        XCTAssertFalse(view.reveal(match))
        XCTAssertTrue(view.renderedTextSnapshot().matches("target").isEmpty)
    }

    func testFindGlyphGroupsMatchIntersectionsAcrossClusterOrders() {
        let ranges = [NSRange(location: 3, length: 3), NSRange(location: 3, length: 3),
                      NSRange(location: 5, length: 2), NSRange(location: 7, length: 1),
                      NSRange(location: 4, length: 1), NSRange(location: 4, length: 5)]
        for order in [[0, 1, 2, 3], [3, 2, 1, 0], [0, 2, 1, 3], [0, 4, 2, 3], [0, 2, 5], [0, 3, 2], [3, 0], [1], []] {
            let glyphs = order.enumerated().map { index, id in
                LoomFindGlyph(range: ranges[id], rect: CGRect(x: index, y: 0, width: id == 1 ? 0 : 1, height: 1), line: 0)
            }
            var group = LoomFindGlyphGroup()
            for glyph in glyphs { group.append(glyph) }
            var covered = IndexSet()
            for glyph in glyphs { covered.insert(integersIn: glyph.range.location..<NSMaxRange(glyph.range)) }
            var segments: [NSRange] = []
            group.forEachSegment { range, segment in
                segments.append(range)
                let expected = glyphs.filter { NSIntersectionRange($0.range, range).length > 0 && $0.rect.width > 0 }
                XCTAssertEqual(segment.visibleGlyphs(in: range).map(\.rect), expected.map(\.rect))
            }
            XCTAssertEqual(segments, covered.rangeView.map { NSRange(location: $0.lowerBound, length: $0.count) })
            for start in 0...9 {
                for length in 0...4 {
                    let range = NSRange(location: start, length: length)
                    let expected = glyphs.filter { NSIntersectionRange($0.range, range).length > 0 && $0.rect.width > 0 }
                    XCTAssertEqual(group.visibleGlyphs(in: range).map(\.rect), expected.map(\.rect))
                }
            }
        }
    }

    func testHighlightBatchesValidateEveryRangeBeforeInstallingOverlays() throws {
        let view = try view("""
        VStack {
            Text("cat cat").selectable()
            Text("cat").selectable()
        }
        """)
        let old = try XCTUnwrap(view.renderedTextSnapshot().matches("cat").last)
        let matches = view.renderedTextSnapshot().matches("cat")
        XCTAssertEqual(matches.count, 3)
        let first = try XCTUnwrap(matches.first)
        let last = try XCTUnwrap(matches.last)
        XCTAssertNotEqual(first.segmentID, last.segmentID)
        let normal = view.theme.color(.token("accent"), default: "accent")
        let active = try XCTUnwrap(normal.copy(alpha: 0.4))
        let state = try XCTUnwrap(view.renderedTextState)
        let invalid = [
            old,
            LoomRenderedTextMatch(segmentID: last.segmentID, range: NSRange(location: 0, length: 0)),
            LoomRenderedTextMatch(segmentID: last.segmentID, range: NSRange(location: 1, length: Int.max)),
            LoomRenderedTextMatch(segmentID: last.segmentID, range: NSRange(location: NSNotFound, length: 1))
        ]
        for bad in invalid {
            XCTAssertTrue(view.setFindHighlights([last, first, last], selected: last, color: normal, selectedColor: active))
            XCTAssertEqual(state.overlays.count, 2)
            XCTAssertFalse(view.setFindHighlights(matches + [bad], color: normal, selectedColor: active))
            XCTAssertTrue(state.overlays.isEmpty)
        }
        XCTAssertFalse(view.setFindHighlights([first], selected: last, color: normal, selectedColor: active))
        XCTAssertTrue(state.overlays.isEmpty)
    }

    func testInterleavedFindSegmentsShareOnePairOfHighlightPaths() throws {
        let view = try text("Text(\"cat cat\u{fffc}cat cat\").selectable()")
        let matches = view.renderedTextSnapshot().matches("cat")
        XCTAssertEqual(matches.count, 4)
        guard matches.count == 4 else { return }
        XCTAssertNotEqual(matches[0].segmentID, matches[2].segmentID)
        let normal = view.theme.color(.token("accent"), default: "accent")
        let active = try XCTUnwrap(normal.copy(alpha: 0.4))
        let order = [matches[2], matches[0], matches[1], matches[3]]
        XCTAssertTrue(view.setFindHighlights(order, selected: matches[1], color: normal, selectedColor: active))
        let overlays = try XCTUnwrap(view.renderedTextState?.overlays)
        XCTAssertEqual(overlays.count, 2)
        let regular = try XCTUnwrap(overlays.first)
        let selected = try XCTUnwrap(overlays.last)
        let layer = try XCTUnwrap(regular.superlayer)
        XCTAssertTrue(layer === selected.superlayer)
        XCTAssertEqual(regular.fillColor, normal)
        XCTAssertEqual(selected.fillColor, active)
        for match in matches {
            let rect = try XCTUnwrap(view.rects(for: match).first)
            let point = layer.convert(CGPoint(x: rect.midX, y: rect.midY), from: view.layer)
            XCTAssertEqual(regular.path?.contains(point), match != matches[1])
            XCTAssertEqual(selected.path?.contains(point), match == matches[1])
        }
    }

    func testFindHighlightsAfterRevealingALateMatchInOneTextLayer() throws {
        let content = String(repeating: "row \u{1F600} note ", count: 160)
        let view = try view("""
        ScrollView {
            Text("start\u{fffc}\(content)").font(size: 16).frame(width: 240).selectable()
        }
        """, height: 100)
        let initial = view.renderedTextSnapshot().matches("note")
        XCTAssertEqual(initial.count, 160)
        let last = try XCTUnwrap(initial.last)
        XCTAssertTrue(view.rects(for: last).isEmpty)
        XCTAssertTrue(view.reveal(last))
        let snapshot = view.renderedTextSnapshot()
        let matches = snapshot.matches("note")
        let selected = try XCTUnwrap(matches.last)
        XCTAssertEqual(try XCTUnwrap(snapshot.segments.last).sourceRange.location, 6)
        XCTAssertTrue(view.rects(for: try XCTUnwrap(matches.first)).isEmpty)
        XCTAssertFalse(view.rects(for: selected).isEmpty)
        let normal = view.theme.color(.token("accent"), default: "accent")
        let active = try XCTUnwrap(normal.copy(alpha: 0.4))
        XCTAssertTrue(view.setFindHighlights(matches, selected: selected, color: normal, selectedColor: active))
        let overlays = try XCTUnwrap(view.renderedTextState?.overlays)
        XCTAssertEqual(overlays.count, 2)
        XCTAssertEqual(overlays.last?.fillColor, active)
    }

    func testScrollRevealAndViewportGeometryDoNotChangeSelection() throws {
        let view = try view("""
        ScrollView {
            VStack(spacing: 0, alignment: .leading) {
                Text("selected").selectable().id("selection")
                Rect().frame(height: 180)
                Text("target").selectable().id("target")
                Rect().frame(height: 180)
            }
        }.id("scroll")
        """, height: 100)
        let selection = try XCTUnwrap(view.element(id: "selection"))
        view.setTextSelection(selection, NSRange(location: 0, length: 8))
        let snapshot = view.renderedTextSnapshot()
        let match = try XCTUnwrap(snapshot.matches("target").first)
        XCTAssertTrue(view.rects(for: match).isEmpty)
        XCTAssertTrue(view.reveal(match))
        XCTAssertEqual(view.selectedText, "selected")
        XCTAssertGreaterThan(try XCTUnwrap(view.element(id: "scroll")).scrollOffset.y, 0)
        let next = view.renderedTextSnapshot()
        XCTAssertFalse(view.rects(for: try XCTUnwrap(next.matches("target").first)).isEmpty)
        XCTAssertFalse(view.isCurrent(snapshot))
    }

    func testRevealKeepsAllFourWrappedLinesInView() throws {
        let view = try view("""
        ScrollView {
            VStack(spacing: 0, alignment: .leading) {
                Rect().frame(height: 180)
                Text("word word word word").font(size: 16).frame(width: 56).selectable()
                Rect().frame(height: 180)
            }
        }
        """, height: 100)
        let query = "word word word word"
        let match = try XCTUnwrap(view.renderedTextSnapshot().matches(query).first)
        XCTAssertTrue(view.reveal(match))
        let revealed = try XCTUnwrap(view.renderedTextSnapshot().matches(query).first)
        let lines = view.rects(for: revealed)
        XCTAssertEqual(lines.count, 4)
        XCTAssertTrue(lines.allSatisfy { $0.minY > 0 && $0.maxY < view.bounds.height })
    }

    func testRevealKeepsTheFirstLineCenteredWhenTheMatchExceedsAnInnerScroll() throws {
        let query = Array(repeating: "word", count: 12).joined(separator: " ")
        let view = try view("""
        ScrollView {
            VStack(spacing: 0) {
                Rect().frame(height: 300)
                ScrollView {
                    VStack(spacing: 0) {
                        Rect().frame(height: 180)
                        Text("\(query)").font(size: 16).frame(width: 56).selectable()
                        Rect().frame(height: 180)
                    }
                }.frame(height: 100).id("inner")
                Rect().frame(height: 300)
            }
        }
        """, height: 300)
        let match = try XCTUnwrap(view.renderedTextSnapshot().matches(query).first)
        XCTAssertTrue(view.reveal(match))
        let revealed = try XCTUnwrap(view.renderedTextSnapshot().matches(query).first)
        let first = try XCTUnwrap(view.rects(for: revealed).first)
        let inner = view.rect(of: try XCTUnwrap(view.element(id: "inner")))
        XCTAssertEqual(first.midY, inner.midY, accuracy: 2)
        XCTAssertEqual(inner.midY, view.bounds.midY, accuracy: 2)
    }

    func testLazyListsReportIncompleteAndRecycleIDs() throws {
        let view = try view("""
        state items = range(0, 1000)
        ScrollView { List(spacing: 0) {
            for i in items key i { Text("row \\(i)").frame(height: 30).selectable().id("row_\\(i)") }
        } }.id("scroll")
        """, height: 100)
        let snapshot = view.renderedTextSnapshot()
        XCTAssertTrue(snapshot.omissions.contains(.unrealizedContent))
        XCTAssertTrue(snapshot.matches("row 999").isEmpty)
        let first = try XCTUnwrap(snapshot.matches("row 0").first)
        XCTAssertTrue(view.reveal(id: "row_999", animated: false, flash: false))
        XCTAssertTrue(view.rects(for: first).isEmpty)
        XCTAssertFalse(view.reveal(first))
        let next = view.renderedTextSnapshot()
        XCTAssertFalse(next.matches("row 999").isEmpty)
    }

    func testFlattenedTextIsSearchableWithoutRebuildingLayout() throws {
        let view = try view("""
        ScrollView { List { for i in range(0, 3) key i {
            VStack(alignment: .leading) { Text("flat \\(i)").id("text_\\(i)") }.padding(8)
        } } }
        """)
        let layouts = view.textSystem.layouts
        let passes = view.renderPasses
        let snapshot = view.renderedTextSnapshot()
        XCTAssertFalse(snapshot.matches("flat 0").isEmpty)
        XCTAssertFalse(view.rects(for: try XCTUnwrap(snapshot.matches("flat 0").first)).isEmpty)
        XCTAssertEqual(view.textSystem.layouts, layouts)
        XCTAssertEqual(view.renderPasses, passes)
    }

    func testLazyProjectionFindsNeverRealizedRowsWithoutChangingLiveTree() throws {
        let view = try view("""
        state items = range(0, 100)
        state expanded = false
        ScrollView { List(spacing: 0) {
            for i in items key i {
                VStack(alignment: .leading) {
                    Text("row \\(i) needle").selectable().id("row_\\(i)")
                    if expanded { Text("collapsed").selectable() }
                }.frame(height: 32)
            }
        } }.id("scroll")
        """, height: 100)
        let list = try XCTUnwrap(view.runtime.lazyForEaches.first)
        let count = view.runtime.liveElements
        let realized = list.children.map(ObjectIdentifier.init)
        let scroll = try XCTUnwrap(view.firstScroll()).scrollOffset
        let search = try XCTUnwrap(view.makeTextSearch(in: list, query: "needle"))
        search.advance(maximumRows: 3)
        XCTAssertEqual(search.processedRows, 3)
        XCTAssertEqual(search.status, .searching)
        while search.status == .searching { search.advance(maximumRows: 8) }
        XCTAssertEqual(search.status, .complete)
        XCTAssertEqual(search.matches.count, 100)
        XCTAssertEqual(view.runtime.liveElements, count)
        XCTAssertEqual(list.children.map(ObjectIdentifier.init), realized)
        XCTAssertFalse(view.runtime.hasPendingChanges)
        XCTAssertEqual(view.firstScroll()?.scrollOffset, scroll)
        XCTAssertNil(view.element(id: "row_99"))
        let rendered = try XCTUnwrap(search.reveal(try XCTUnwrap(search.matches.last)))
        XCTAssertFalse(view.rects(for: rendered).isEmpty)
        XCTAssertNotNil(view.element(id: "row_99"))
        XCTAssertTrue(NSApp === application)
    }

    func testLazyProjectionFormatsRowsWithTheContextLocaleAndTimeZone() throws {
        let document = try LoomCompiler.compile("""
        ScrollView { List(spacing: 0) {
            for i in range(0, 100) key i {
                Text(str(formatDate(1710498030, "MMMM")) + " " + str(dateParts(1710498030).hour) + "h").frame(height: 32).selectable()
            }
        } }.id("scroll")
        """, trust: .app)
        var context = LoomUIContext(theme: .light, localize: { $0 })
        context.locale = Locale(identifier: "ru_RU")
        context.timeZone = TimeZone(identifier: "Asia/Tokyo")
        let view = LoomView(document: document, context: context, frame: CGRect(x: 0, y: 0, width: 360, height: 100), trust: .app, startsSources: false)
        view.updateNow()
        let list = try XCTUnwrap(view.runtime.lazyForEaches.first)
        let search = try XCTUnwrap(view.makeTextSearch(in: list, query: "март 19h"))
        while search.status == .searching { search.advance(maximumRows: 8) }
        XCTAssertEqual(search.status, .complete)
        XCTAssertEqual(search.matches.count, 100)
    }

    func testLazyProjectionBudgetCancelAndStateInvalidation() throws {
        let view = try view("""
        state value = "old"
        ScrollView { List { for i in range(0, 80) key i { Text(value).selectable() } } }
        """, height: 80)
        let list = try XCTUnwrap(view.runtime.lazyForEaches.first)
        let cancelled = try XCTUnwrap(view.makeTextSearch(in: list, query: "old"))
        cancelled.advance(maximumRows: 1)
        XCTAssertEqual(cancelled.processedRows, 1)
        cancelled.cancel()
        cancelled.advance(maximumRows: 100)
        XCTAssertEqual(cancelled.processedRows, 1)
        XCTAssertEqual(cancelled.status, .cancelled)
        XCTAssertTrue(cancelled.matches.isEmpty)
        let stale = try XCTUnwrap(view.makeTextSearch(in: list, query: "old"))
        stale.advance(maximumRows: 1)
        view.runtime.set("value", .string("new"))
        stale.advance(maximumRows: 1)
        XCTAssertEqual(stale.status, .invalidated)
        XCTAssertTrue(stale.matches.isEmpty)
    }

    func testLazyProjectionHonorsTruncationCollapseAndSpoilers() throws {
        let view = try view("""
        state expanded = false
        ScrollView { List { for i in range(0, 20) key i {
            VStack(alignment: .leading) {
                Text("prefix a very long hidden tail").lineLimit(1).frame(width: 50)
                Text(spans: [["text": "before "], ["text": "secret", "spoiler": true]]).selectable()
                if expanded { Text("collapsed") }
            }
        } } }
        """, height: 80)
        let list = try XCTUnwrap(view.runtime.lazyForEaches.first)
        for query in ["tail", "secret", "collapsed"] {
            let search = try XCTUnwrap(view.makeTextSearch(in: list, query: query))
            while search.status == .searching { search.advance() }
            XCTAssertEqual(search.status, .complete)
            XCTAssertTrue(search.matches.isEmpty, query)
        }
    }

    func testLazyProjectionNeverInvokesLiveLibrariesSourcesOrActions() throws {
        var calls = 0, subscriptions = 0, actions = 0
        let libraries = LoomLibraries([LoomLibrary(name: "probe", summary: "", functions: [
            LoomFunction("label", ["index"], access: .app, summary: ""),
            LoomFunction("feed", kind: .source, access: .app, summary: ""),
            LoomFunction("action", kind: .action, access: .app, summary: "")
        ])])
        libraries.implement("probe.label") { args in calls += 1; return .string("target \(args[0].text)") }
        libraries.implementSource("probe.feed") { _, _, _ in subscriptions += 1; return {} }
        libraries.implementAction("probe.action") { _, _ in actions += 1 }
        let source = """
        import probe
        state feed = 0 from probe.feed()
        on appear() { probe.action() }
        ScrollView { List { for i in range(0, 40) key i { Text(probe.label(i)).selectable().onTap { probe.action() } } } }
        """
        let document = try LoomCompiler.compile(source, libraries: libraries, trust: .app)
        var context = LoomUIContext(theme: .light, localize: { $0 })
        context.libraries = libraries
        let view = LoomView(document: document, context: context, frame: CGRect(x: 0, y: 0, width: 360, height: 80), trust: .app, startsSources: false)
        view.updateNow()
        let liveCalls = calls
        let list = try XCTUnwrap(view.runtime.lazyForEaches.first)
        let denied = try XCTUnwrap(view.makeTextSearch(in: list, query: "target"))
        while denied.status == .searching { denied.advance() }
        XCTAssertEqual(denied.status, .incomplete)
        XCTAssertTrue(denied.matches.isEmpty)
        XCTAssertEqual(calls, liveCalls)
        let explicit = LoomTextFindProjection(evaluate: { name, args in
            name == "probe.label" ? .string("target \(args[0].text)") : nil
        })
        let allowed = try XCTUnwrap(view.makeTextSearch(in: list, query: "target", projection: explicit))
        while allowed.status == .searching { allowed.advance() }
        XCTAssertEqual(allowed.status, .complete)
        XCTAssertEqual(allowed.matches.count, 40)
        XCTAssertEqual(calls, liveCalls)
        XCTAssertEqual(subscriptions, 0)
        XCTAssertEqual(actions, 0)
        XCTAssertTrue(NSApp === application)
    }

    func testLazyProjectionIncludesOffscreenHorizontalTableAndPreservesScrollBinding() throws {
        let view = try view("""
        state scrollY = 0
        ScrollView(offset: $scrollY) { List(spacing: 0) {
            for i in range(0, 40) key i {
                VStack(alignment: .leading) {
                    Text("header \\(i)").selectable().id("header_\\(i)")
                    ScrollView(.horizontal) {
                        HList { for table in [i] key table {
                            ZStack(alignment: .topLeading) {
                                Text("left").selectable()
                                Text("cell target \\(i)").selectable().margin(leading: 800).id("cell_\\(i)")
                            }.frame(width: 1000, height: 40)
                        } }
                    }.frame(height: 40).id("table_\\(i)")
                }
            }
        } }.id("outer")
        """, height: 100)
        let list = try XCTUnwrap(view.runtime.lazyForEaches.first { $0.layoutParent?.kind == .list })
        let search = try XCTUnwrap(view.makeTextSearch(in: list, query: "cell target"))
        while search.status == .searching { search.advance(maximumRows: 4) }
        XCTAssertEqual(search.status, .complete)
        XCTAssertEqual(search.matches.count, 40)
        let rendered = try XCTUnwrap(search.reveal(try XCTUnwrap(search.matches.last)))
        XCTAssertFalse(view.rects(for: rendered).isEmpty)
        XCTAssertGreaterThan(try XCTUnwrap(view.element(id: "table_39")).scrollOffset.x, 0)
        XCTAssertEqual(search.status, .complete)
        XCTAssertNotNil(search.reveal(search.matches[0]))
    }

    func testLazyProjectionDeclinesOversizedRowAndSupportsFixedMediaCaptions() throws {
        let view = try view("""
        ScrollView { List {
            for i in range(0, 2) key i {
                VStack(alignment: .leading) {
                    Media("never-load").frame(width: 100, height: 40)
                    Text("caption").selectable()
                    if i == 1 { for j in range(0, 3000) { Text("too many") } }
                }
            }
        } }
        """, height: 60)
        let list = try XCTUnwrap(view.runtime.lazyForEaches.first)
        let search = try XCTUnwrap(view.makeTextSearch(in: list, query: "caption"))
        search.advance()
        XCTAssertEqual(search.status, .incomplete)
        XCTAssertEqual(search.matches.count, 1)
    }

    func testLogicalLocationSurvivesRelayoutWithoutMovingSelection() throws {
        let view = try view("""
        state ignored = 0
        ScrollView { List { for i in range(0, 30) key i { Text("target target").selectable().id("t_\\(i)") } } }
        """, height: 80)
        let list = try XCTUnwrap(view.runtime.lazyForEaches.first)
        let search = try XCTUnwrap(view.makeTextSearch(in: list, query: "target"))
        while search.status == .searching { search.advance() }
        let location = try XCTUnwrap(search.location(of: search.matches[41]))
        view.runtime.set("ignored", .int(1))
        view.updateNow()
        let replacement = try XCTUnwrap(view.makeTextSearch(in: list, query: "target"))
        while replacement.status == .searching { replacement.advance() }
        XCTAssertEqual(replacement.match(at: location), replacement.matches[41])
        XCTAssertNotNil(replacement.reveal(replacement.matches[41]))
        let text = try XCTUnwrap(view.element(id: "t_20"))
        view.setTextSelection(text, NSRange(location: 0, length: 6))
        let selected = view.selectedTextRange
        let snapshot = view.renderedTextSnapshot()
        XCTAssertNotNil(replacement.renderedMatch(replacement.matches[41], in: snapshot))
        XCTAssertEqual(view.selectedTextRange, selected)
    }

    func testLazyProjectionKeepsTheStateBudgetAndEachRowIndependent() throws {
        let view = try view("""
        state reserved = []
        state spare = ""
        ScrollView { List { for i in range(0, 12) key i { Text("row").selectable() } } }
        """, height: 80)
        let block = Value.string(String(repeating: "x", count: LoomRuntimeLimits.stringBytes))
        let count = LoomRuntimeLimits.stateBytes / LoomRuntimeLimits.stringBytes - 1
        view.runtime.set("reserved", .list(Array(repeating: block, count: count)))
        view.updateNow()
        let list = try XCTUnwrap(view.runtime.lazyForEaches.first)
        let batch = LoomRuntime.TextProjectionBatch(view.runtime)
        func project(_ index: Int) -> LoomRuntime? {
            view.runtime.projectLazyRow(list, index: index, environment: DefaultEnvironment(), maximumElements: 2048, batch: batch)?.runtime
        }
        let first = try XCTUnwrap(project(0))
        let second = try XCTUnwrap(project(1))
        XCTAssertFalse(first === second)
        XCTAssertEqual(second.trust, .user)
        second.set("spare", block)
        XCTAssertEqual(second.value(of: "spare"), .string(""))
        second.set("reserved", .list([]))
        second.set("spare", block)
        XCTAssertEqual(second.value(of: "spare"), block)
        XCTAssertEqual(first.value(of: "reserved")?.asList?.count, count)
        XCTAssertEqual(view.runtime.value(of: "reserved")?.asList?.count, count)
        XCTAssertEqual(project(2)?.value(of: "spare"), .string(""))
        view.runtime.set("spare", block)
        view.updateNow()
        XCTAssertNil(project(3))
        view.runtime.set("spare", .string("ok"))
        view.updateNow()
        XCTAssertEqual(project(4)?.value(of: "spare"), .string("ok"))
    }

    func testLazyProjectionRechecksUnrelatedStateChangedDuringLocalization() throws {
        let view = try view("""
        state other = []
        ScrollView { List { for i in range(0, 12) key i { Text(l10n("title")).selectable() } } }
        """, height: 80)
        let list = try XCTUnwrap(view.runtime.lazyForEaches.first)
        var deep = Value.int(0)
        for _ in 0...LoomRuntimeLimits.valueDepth { deep = .list([deep]) }
        var calls = 0
        let projection = LoomTextFindProjection(localize: { _, _ in
            calls += 1
            if calls == 1 {
                view.runtime.set("other", deep)
                view.updateNow()
            }
            return "target"
        })
        let search = try XCTUnwrap(view.makeTextSearch(in: list, query: "target", projection: projection))
        while search.status == .searching { search.advance() }
        XCTAssertEqual(search.status, .incomplete)
        XCTAssertEqual(search.processedRows, 12)
        XCTAssertEqual(search.matches.count, 1)
        XCTAssertEqual(calls, 1)
        view.runtime.set("other", .list([]))
        view.updateNow()
        let next = try XCTUnwrap(view.makeTextSearch(in: list, query: "target", projection: projection))
        while next.status == .searching { next.advance() }
        XCTAssertEqual(next.status, .complete)
        XCTAssertEqual(next.matches.count, 12)
    }

    func testThousandRowProjectionBatchesAreBoundedAndDoNotRetainRows() throws {
        let view = try view("ScrollView { List { for i in range(0, 1000) key i { Text(\"needle \\(i)\").selectable() } } }", height: 80)
        let list = try XCTUnwrap(view.runtime.lazyForEaches.first)
        let count = view.runtime.liveElements
        let search = try XCTUnwrap(view.makeTextSearch(in: list, query: "needle"))
        let start = CACurrentMediaTime()
        var maximumBatch: Double = 0
        var batches = 0
        while search.status == .searching {
            let before = search.processedRows
            let clock = CACurrentMediaTime()
            search.advance(maximumRows: 64)
            maximumBatch = max(maximumBatch, CACurrentMediaTime() - clock)
            XCTAssertLessThanOrEqual(search.processedRows - before, 64)
            XCTAssertEqual(view.runtime.liveElements, count)
            batches += 1
        }
        XCTAssertEqual(search.status, .complete)
        XCTAssertEqual(search.matches.count, 1000)
        print("FIND_PROJECTION_1000 seconds=\(CACurrentMediaTime() - start) maxBatchSeconds=\(maximumBatch) batches=\(batches)")
    }

    func testLazyCustomEmojiExcludesOnlyInlineRange() throws {
        let view = try view("""
        ScrollView { List { for i in range(0, 20) key i {
            Text(spans: [["text": "before"], ["text": "INLINE", "emoji": "123"], ["text": "after"]]).selectable()
        } } }
        """, height: 80)
        let list = try XCTUnwrap(view.runtime.lazyForEaches.first)
        for (query, expected) in [("before", 20), ("after", 20), ("INLINE", 0), ("beforeafter", 0)] {
            let search = try XCTUnwrap(view.makeTextSearch(in: list, query: query))
            while search.status == .searching { search.advance() }
            XCTAssertEqual(search.status, .complete)
            XCTAssertEqual(search.matches.count, expected)
        }
    }

    func testFindKeepsOnlySelectedLazyRowOutOfRecycling() throws {
        let view = try view("ScrollView { List { for i in range(0, 1000) key i { Text(\"row \\(i)\").selectable().frame(height: 30).id(\"t_\\(i)\") } } }", height: 80)
        let list = try XCTUnwrap(view.runtime.lazyForEaches.first)
        let element = try XCTUnwrap(view.element(id: "t_0"))
        view.setTextSelection(element, NSRange(location: 0, length: 5))
        _ = view.renderedTextSnapshot()
        let search = try XCTUnwrap(view.makeTextSearch(in: list, query: "row 999"))
        let before = view.staleRows(list, list.rowOffsets, keepLo: 29_000, keepHi: 30_000, pinned: -1, retained: -1, limit: 100)
        XCTAssertFalse(before.contains(0))
        XCTAssertFalse(before.isEmpty)
        while search.status == .searching { search.advance() }
        XCTAssertNotNil(search.reveal(try XCTUnwrap(search.matches.first)))
        XCTAssertEqual(view.selectedText, "row 0")
        search.cancel()
        XCTAssertEqual(view.activeTextSearches, 0)
        let after = view.staleRows(list, list.rowOffsets, keepLo: 29_000, keepHi: 30_000, pinned: -1, retained: -1, limit: 100)
        XCTAssertTrue(after.contains(0))
    }

    func testStateFreeRowReorderInvalidatesLogicalMatches() throws {
        let view = try view("ScrollView { List { for i in range(0, 10) key i { Text(\"row \\(i)\").selectable() } } }", height: 80)
        let list = try XCTUnwrap(view.runtime.lazyForEaches.first)
        let search = try XCTUnwrap(view.makeTextSearch(in: list, query: "row"))
        while search.status == .searching { search.advance() }
        XCTAssertEqual(search.matches.count, 10)
        XCTAssertTrue(view.runtime.moveRow(list, from: 0, to: 5))
        view.updateNow()
        XCTAssertFalse(search.isCurrent)
        XCTAssertEqual(search.status, .invalidated)
        XCTAssertTrue(search.matches.isEmpty)
        XCTAssertEqual(view.activeTextSearches, 0)
    }

    func testBoundTextStateInvalidatesProjectedMatches() throws {
        let view = try view("state value = \"old\"\nScrollView { List { for i in range(0, 20) key i { Text($value).selectable() } } }")
        let list = try XCTUnwrap(view.runtime.lazyForEaches.first)
        let search = try XCTUnwrap(view.makeTextSearch(in: list, query: "old"))
        while search.status == .searching { search.advance() }
        XCTAssertEqual(search.matches.count, 20)
        view.runtime.set("value", .string("new"))
        view.updateNow()
        XCTAssertFalse(search.isCurrent)
        XCTAssertTrue(search.matches.isEmpty)
    }

    func testHiddenViewAndInteractionHiddenContentCannotBeProjected() throws {
        let view = try view("ScrollView { List { for i in range(0, 20) key i { Text(\"target\").selectable().id(\"row_\\(i)\") } } }")
        let list = try XCTUnwrap(view.runtime.lazyForEaches.first)
        let first = try XCTUnwrap(view.makeTextSearch(in: list, query: "target"))
        while first.status == .searching { first.advance() }
        view.isHidden = true
        XCTAssertFalse(first.isCurrent)
        XCTAssertTrue(first.matches.isEmpty)
        XCTAssertNil(view.makeTextSearch(in: list, query: "target"))
        view.isHidden = false
        let second = try XCTUnwrap(view.makeTextSearch(in: list, query: "target"))
        while second.status == .searching { second.advance() }
        view.setInteractionHidden(true, id: "row_0")
        XCTAssertFalse(second.isCurrent)
        XCTAssertTrue(second.matches.isEmpty)
        XCTAssertNil(view.makeTextSearch(in: list, query: "target"))
    }

    func testCachedDrawnBoxRemainsSearchableWhenImageIsUnchanged() throws {
        let view = try view("""
        state label = "first"
        VStack {
            HStack(spacing: 0) { Text("needle").padding(h: 4) }.justify(.center).frame(minWidth: 80, height: 24).background(.accent).cornerRadius(12, curve: "drawn").accessibility(label).id("box")
        }
        """)
        let flat = try XCTUnwrap(view.element(id: "box")?.renderObject as? FlatLayer)
        let original = try XCTUnwrap(flat.contents)
        XCTAssertEqual(view.renderedTextSnapshot().matches("needle").count, 1)
        view.runtime.set("label", .string("second"))
        view.updateNow()
        XCTAssertTrue(flat.contents as AnyObject === original as AnyObject)
        XCTAssertEqual(flat.displayedGeneration, flat.generation)
        XCTAssertEqual(view.renderedTextSnapshot().matches("needle").count, 1)
    }

    func testInactiveFitAlternativeAndPagerListsAreNotProjected() throws {
        let fits = try view("""
        ViewThatFits {
            ScrollView { List { for i in range(0, 10) { Text("hidden target") } } }.frame(width: 1000)
            Text("chosen")
        }
        """)
        let inactive = try XCTUnwrap(fits.runtime.lazyForEaches.first)
        XCTAssertTrue(inactive.isInactiveAlternative)
        XCTAssertNil(fits.makeTextSearch(in: inactive, query: "target"))
        let pager = try view("""
        state page = 0
        Pager(selection: $page) {
            Text("chosen")
            ScrollView { List { for i in range(0, 10) { Text("hidden target") } } }
        }
        """)
        let unselected = try XCTUnwrap(pager.runtime.lazyForEaches.first)
        XCTAssertNil(pager.makeTextSearch(in: unselected, query: "target"))
    }

    func testBoundedSnapshotReportsOmittedWork() throws {
        let view = try text("Text(\"more glyphs than the budget\").selectable()")
        let snapshot = view.renderedTextSnapshot(maximumGlyphs: 2)
        XCTAssertTrue(snapshot.omissions.contains(.limitExceeded))
        XCTAssertTrue(snapshot.segments.isEmpty)

        let styled = try text("""
        Text(spans: [["text": "ab"], ["text": "cd", "color": "#ff0000"]]).selectable()
        """)
        let partial = styled.renderedTextSnapshot(maximumGlyphs: 2)
        XCTAssertTrue(partial.omissions.contains(.limitExceeded))
        XCTAssertEqual(partial.segments.map(\.text), ["ab"])
    }
}
