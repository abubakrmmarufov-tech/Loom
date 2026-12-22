import XCTest
@testable import LoomCore
@testable import LoomCompiler

final class BaselineMeasurer: TextMeasurer {
    var baselineReads: [String: Int] = [:]

    func measureText(_ element: Element, maxWidth: CGFloat) -> CGSize {
        let size = CGFloat(element.effectiveFont.size ?? 10)
        return CGSize(width: CGFloat(element.style.text.count) * size / 2, height: size * 1.25)
    }
    func imageSize(_ element: Element) -> CGSize { CGSize(width: 20, height: 20) }
    func firstBaseline(_ element: Element) -> CGFloat? {
        baselineReads[element.style.id, default: 0] += 1
        return CGFloat(element.effectiveFont.size ?? 10)
    }
}

final class BoxModelTests: XCTestCase {
    private func layout(_ source: String, _ size: CGSize, measurer: TextMeasurer = FixedMeasurer()) throws -> Element {
        let rt = LoomRuntime(document: try LoomCompiler.compile(source))
        _ = rt.flush()
        LayoutEngine(measurer: measurer).layout(rt.root, in: size)
        return rt.root
    }

    private func find(_ root: Element, _ id: String) -> Element {
        var found: Element? = root.style.id == id ? root : nil
        root.forEachDescendant { if found == nil, $0.style.id == id { found = $0 } }
        return found!
    }

    func testCircleUsesItsHeightInAHorizontalScrollView() throws {
        let root = try layout("""
        ScrollView(.horizontal) {
            Circle().frame(height: 24).id("dot")
            Circle().frame(width: 16, height: 28).id("next")
        }.frame(width: 30, height: 28)
        """, CGSize(width: 30, height: 28))
        XCTAssertEqual(find(root, "dot").frame.size, CGSize(width: 24, height: 24))
        XCTAssertEqual(find(root, "next").frame, CGRect(x: 24, y: 0, width: 16, height: 28))
        XCTAssertEqual(root.contentSize.width, 40)
    }

    func testNaturalScrollHeightIncludesBothContentInsets() throws {
        let root = try layout("""
        VStack(spacing: 0) {
            ScrollView {
                Rect().frame(height: 30).id("row")
            }.contentInsets(top: 4, bottom: 6).padding(v: 5).id("scroll")
            Rect().frame(height: 10).id("footer")
        }
        """, CGSize(width: 200, height: CGFloat.infinity))
        let scroll = find(root, "scroll")
        XCTAssertEqual(find(root, "row").frame.minY, 9)
        XCTAssertEqual(scroll.frame.height, 50)
        XCTAssertEqual(scroll.contentSize.height, 50)
        XCTAssertEqual(scroll.maxScrollOffset, 0)
        XCTAssertEqual(find(root, "footer").frame.minY, 50)
    }

    func testWrapRemeasuresFillChildWhenMarginsForceANewRow() throws {
        let root = try layout("""
        Wrap(spacing: 4) {
            Rect().frame(width: 120, height: 20)
            Rect().frame(height: 30).frame(minWidth: 70).fillWidth().margin(h: 8).id("field")
        }.frame(width: 200)
        """, CGSize(width: 200, height: CGFloat.infinity))
        XCTAssertEqual(find(root, "field").frame, CGRect(x: 8, y: 24, width: 184, height: 30))
    }

    func testWrapFillChildTakesTheRestOfItsRow() throws {
        let root = try layout("""
        Wrap(spacing: 4) {
            Rect().frame(width: 60, height: 20).id("a")
            Rect().frame(width: 60, height: 20).id("b")
            Rect().frame(height: 30).frame(minWidth: 50).fillWidth().id("field")
        }.frame(width: 200)
        """, CGSize(width: 200, height: CGFloat.infinity))
        XCTAssertEqual(find(root, "field").frame, CGRect(x: 128, y: 0, width: 72, height: 30))
        let wrapped = try layout("""
        Wrap(spacing: 4) {
            Rect().frame(width: 60, height: 20).id("a")
            Rect().frame(width: 60, height: 20).id("b")
            Rect().frame(height: 30).frame(minWidth: 80).fillWidth().id("field")
        }.frame(width: 200)
        """, CGSize(width: 200, height: CGFloat.infinity))
        XCTAssertEqual(find(wrapped, "field").frame, CGRect(x: 0, y: 24, width: 200, height: 30))
        let plain = try layout("""
        Wrap(spacing: 4) {
            Rect().frame(width: 60, height: 20).id("a")
            Rect().frame(height: 30).fillWidth().id("field")
        }.frame(width: 200)
        """, CGSize(width: 200, height: CGFloat.infinity))
        XCTAssertEqual(find(plain, "field").frame, CGRect(x: 0, y: 24, width: 200, height: 30))
    }

    func testLeadingChildTracksMirroredParentResize() throws {
        let rt = LoomRuntime(document: try LoomCompiler.compile("""
        VStack(alignment: .leading) {
            Rect().frame(width: 100, height: 20).id("tile")
        }
        """))
        _ = rt.flush()
        let engine = LayoutEngine(measurer: FixedMeasurer())
        engine.rightToLeft = true
        for width: CGFloat in [100, 240, 100] {
            engine.layout(rt.root, in: CGSize(width: width, height: 20))
            XCTAssertEqual(find(rt.root, "tile").frame.maxX, width)
        }
    }

    func testMarginIsOutsideTheFrame() throws {
        let root = try layout("""
        VStack(spacing: 0, alignment: .leading) {
            Rect().frame(width: 50, height: 20).margin(top: 6, leading: 10, bottom: 4).id("a")
            Rect().frame(width: 50, height: 20).id("b")
        }
        """, CGSize(width: 200, height: CGFloat.infinity))
        XCTAssertEqual(find(root, "a").frame, CGRect(x: 10, y: 6, width: 50, height: 20))
        XCTAssertEqual(find(root, "b").frame.minY, 30)
        XCTAssertEqual(root.frame.height, 50)
    }

    func testMarginFormsAndFillWidth() throws {
        let root = try layout("""
        VStack(spacing: 0) {
            Rect().frame(height: 10).fillWidth().margin(h: 12, v: 3).id("a")
            Rect().frame(height: 10).fillWidth().margin(5).id("b")
        }
        """, CGSize(width: 200, height: CGFloat.infinity))
        XCTAssertEqual(find(root, "a").frame, CGRect(x: 12, y: 3, width: 176, height: 10))
        XCTAssertEqual(find(root, "b").frame, CGRect(x: 5, y: 21, width: 190, height: 10))
    }

    func testMarginInHStackAndZStack() throws {
        let root = try layout("""
        VStack(spacing: 0) {
            HStack(spacing: 0) { Rect().frame(width: 20, height: 20).margin(trailing: 8).id("a"); Rect().frame(width: 20, height: 20).id("b") }
            ZStack(alignment: .topLeading) { Rect().frame(width: 100, height: 40); Rect().frame(width: 10, height: 10).margin(top: 5, leading: 7).id("z") }
        }
        """, CGSize(width: 200, height: CGFloat.infinity))
        XCTAssertEqual(find(root, "b").frame.minX - find(root, "a").frame.maxX, 8)
        let z = find(root, "z")
        XCTAssertEqual(z.frame.origin, CGPoint(x: 7, y: 5))
    }

    func testPercentSizes() throws {
        let root = try layout("""
        VStack(spacing: 0, alignment: .leading) {
            Rect().frame(width: 50%, height: 10).id("a")
            HStack(spacing: 0) { Rect().frame(width: 25%, height: 10).id("b"); Text("abc").id("t") }.fillWidth()
        }
        """, CGSize(width: 300, height: CGFloat.infinity))
        XCTAssertEqual(find(root, "a").frame.width, 150)
        XCTAssertEqual(find(root, "b").frame.width, 75)
    }

    func testPercentFromAnExpression() throws {
        let root = try layout("""
        state p = 40
        VStack(alignment: .leading) { Rect().frame(width: "\\(p)%", height: 10).id("a") }
        """, CGSize(width: 200, height: CGFloat.infinity))
        XCTAssertEqual(find(root, "a").frame.width, 80)
    }

    func testPercentIsNotModulo() throws {
        let doc = try LoomCompiler.compile("state a = 7\nstate b = 50%\nText(\"\\(a % 4) \\(a %4)\").frame(width: 10%)")
        XCTAssertEqual(doc.state[1].initial, .string("50%"))
        let rt = LoomRuntime(document: doc)
        _ = rt.flush()
        XCTAssertEqual(rt.root.style.text, "3 3")
        XCTAssertEqual(rt.root.style.widthPercent ?? 0, 0.1, accuracy: 0.0001)
    }

    func testPercentLiteralsIgnoreCommentsBeforeTheDelimiter() throws {
        let root = try layout("""
        state proportion = 50% // Half the parent width.
        ZStack {
            Rect().frame(width: proportion, height: 20).id("half")
            Rect().frame(width: 25% /* One quarter. */ /* Of the parent. */, height: 20).id("quarter")
            Text(str(17% /* The right operand follows
             this block comment. */ 5)).id("remainder")
        }.frame(width: 200, height: 80)
        """, CGSize(width: 200, height: 80))
        XCTAssertEqual(find(root, "half").frame.width, 100)
        XCTAssertEqual(find(root, "quarter").frame.width, 50)
        XCTAssertEqual(find(root, "remainder").style.text, "2")
    }

    func testAlignSelfOverridesTheStack() throws {
        let root = try layout("""
        VStack(alignment: .leading) {
            VStack(spacing: 0, alignment: .leading) {
                Text("hello world").id("msg")
                Text("12:00").alignSelf(.trailing).id("time")
            }.id("bubble")
        }
        """, CGSize(width: 300, height: CGFloat.infinity))
        let bubble = find(root, "bubble")
        XCTAssertEqual(bubble.frame.width, 77)
        XCTAssertEqual(find(root, "time").frame.maxX, 77)
        XCTAssertEqual(find(root, "msg").frame.minX, 0)
    }

    func testFirstBaselineAlignment() throws {
        let root = try layout("""
        HStack(spacing: 4, alignment: .firstBaseline) {
            Text("12").font(size: 24).id("big")
            Text("/ mo").font(size: 12).id("small")
            Rect().frame(width: 8, height: 8).id("box")
        }.id("row")
        """, CGSize(width: 300, height: 100), measurer: BaselineMeasurer())
        let big = find(root, "big"), small = find(root, "small"), box = find(root, "box")
        XCTAssertEqual(big.frame.minY + 24, small.frame.minY + 12)
        XCTAssertEqual(box.frame.maxY, big.frame.minY + 24)
        XCTAssertEqual(find(root, "row").layoutChildren.map { $0.frame.minY }.min(), 0)
    }

    func testBaselineIgnoresAChildWithItsOwnAlignment() throws {
        let root = try layout("""
        HStack(alignment: .firstBaseline) {
            HStack(alignment: .firstBaseline) {
                Rect().frame(width: 40, height: 40).alignSelf(.top)
                Text("Ann").font(size: 14).id("name")
            }.id("row")
            Text("12:00").font(size: 10).id("time")
        }
        """, CGSize(width: 320, height: 100), measurer: BaselineMeasurer())
        XCTAssertEqual(find(root, "row").frame.minY, 0)
        XCTAssertEqual(find(root, "name").frame.minY, 0)
        XCTAssertEqual(find(root, "time").frame.minY, 4)
    }

    func testNestedBaselineMeasuresBothLabelsEquallyOften() throws {
        for unitSize in [12, 26] {
            let measurer = BaselineMeasurer()
            let root = try layout("""
            HStack(spacing: 4, alignment: .firstBaseline) {
                HStack(spacing: 2, alignment: .firstBaseline) {
                    Text("USD").font(size: \(unitSize)).id("unit")
                    Text("42").font(size: 24).id("price")
                }.padding(top: 3).id("amount")
                Text("per seat").font(size: 14).id("period")
            }
            """, CGSize(width: 320, height: 100), measurer: measurer)
            let amount = find(root, "amount")
            let baseline = find(root, "period").frame.minY + 14
            XCTAssertEqual(amount.frame.minY + find(root, "unit").frame.minY + CGFloat(unitSize), baseline)
            XCTAssertEqual(amount.frame.minY + find(root, "price").frame.minY + 24, baseline)
            XCTAssertGreaterThan(measurer.baselineReads["price", default: 0], 0)
            XCTAssertEqual(measurer.baselineReads["unit"], measurer.baselineReads["price"])
        }
    }

    func testNestedBaselineKeepsTheHeightFallbackForMissingBaselines() throws {
        let root = try layout("""
        HStack(alignment: .firstBaseline) {
            HStack(alignment: .firstBaseline) {
                Rect().frame(width: 8, height: 8)
                Text("42").font(size: 24)
            }.id("amount")
            HStack(alignment: .firstBaseline) {
                Text("USD").font(size: 12)
                Rect().frame(width: 8, height: 32).id("marker")
            }.id("status")
            Text("per seat").font(size: 14).id("period")
        }
        """, CGSize(width: 320, height: 100), measurer: BaselineMeasurer())
        let baseline = find(root, "period").frame.minY + 14
        XCTAssertEqual(find(root, "amount").frame.maxY, baseline)
        XCTAssertEqual(find(root, "status").frame.minY + find(root, "marker").frame.maxY, baseline)
    }

    func testBaselineThroughAVStack() throws {
        let root = try layout("""
        HStack(spacing: 0, alignment: .firstBaseline) {
            VStack(spacing: 0) { Text("A").font(size: 20).id("a"); Text("sub").font(size: 10) }.padding(top: 4)
            Text("b").font(size: 10).id("b")
        }
        """, CGSize(width: 300, height: 100), measurer: BaselineMeasurer())
        XCTAssertEqual(find(root, "a").frame.minY + 20, find(root, "b").frame.minY + 10)
    }

    func testBaselineThroughAVStackFollowsItsJustification() throws {
        for justify in ["center", "end", "start"] {
            let root = try layout("""
            HStack(spacing: 0, alignment: .firstBaseline) {
                VStack(spacing: 0) { Text("A").font(size: 20).id("a") }.justify(.\(justify)).frame(height: 60).id("column")
                Text("b").font(size: 10).id("b")
            }
            """, CGSize(width: 300, height: 100), measurer: BaselineMeasurer())
            XCTAssertEqual(find(root, "column").frame.minY + find(root, "a").frame.minY + 20, find(root, "b").frame.minY + 10, justify)
        }
    }

    func testLineHeightInheritsLikeFont() throws {
        let rt = LoomRuntime(document: try LoomCompiler.compile("VStack { Text(\"a\").id(\"a\"); Text(\"b\").lineHeight(points: 20).id(\"b\") }.font(size: 14).lineHeight(1.3)"))
        _ = rt.flush()
        var a: Element?, b: Element?
        rt.root.forEachDescendant { if $0.style.id == "a" { a = $0 } else if $0.style.id == "b" { b = $0 } }
        XCTAssertEqual(a?.effectiveFont.lineHeightMultiple ?? 0, 1.3, accuracy: 0.001)
        XCTAssertEqual(a?.effectiveFont.lineHeight(pointSize: 14) ?? 0, 18.2, accuracy: 0.01)
        XCTAssertEqual(b?.effectiveFont.lineHeightPoints, 20)
        XCTAssertNil(b?.effectiveFont.lineHeightMultiple)
        XCTAssertEqual(MemoryLayout<FontSpec>.size, 53)
    }

    func testAspectHeightFollowsTheLimitedWidth() throws {
        let root = try layout("""
        VStack(spacing: 0) {
            Rect().frame(width: "100%", maxWidth: 200).aspect(2).id("capped")
            Rect().frame(width: 40, minWidth: 100).aspect(2).id("raised")
        }
        """, CGSize(width: 400, height: CGFloat.infinity))
        XCTAssertEqual(find(root, "capped").frame.size, CGSize(width: 200, height: 100))
        XCTAssertEqual(find(root, "raised").frame.size, CGSize(width: 100, height: 50))
    }

    func testBoxPropertiesCompile() throws {
        let doc = try LoomCompiler.compile("""
        VStack {
            Rect().cornerRadius(topLeading: 6, topTrailing: 6)
            Rect().cornerRadius(18).cornerRadius(bottomTrailing: 4)
            Text("q").border(.blue, leading: 4)
            Text("r").border(bottom: 1)
            Rect().border(.separator, 1, dash: [4, 2])
        }
        """)
        let props = doc.nodes.flatMap { $0.props.map(\.key) }
        XCTAssertEqual(props.filter { $0 == .corners }.count, 2)
        XCTAssertEqual(props.filter { $0 == .borderSides }.count, 2)
        XCTAssertTrue(props.contains(.dash))
        XCTAssertThrowsError(try LoomCompiler.compile("Rect().cornerRadius(top: 4)"))
    }

    func testOldDocumentsLayOutTheSame() throws {
        let source = "VStack(spacing: 6) { HStack { Text(\"a\"); Spacer(); Text(\"bb\") }.padding(8); Rect().frame(height: 10) }"
        let root = try layout(source, CGSize(width: 200, height: CGFloat.infinity))
        XCTAssertEqual(root.frame.height, 48)
        XCTAssertNil(root.style.layoutBox)
    }
}
