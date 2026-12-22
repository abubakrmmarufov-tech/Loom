import XCTest
@testable import LoomCompiler
@testable import LoomCore

final class LayoutBoundaryTests: XCTestCase {
    final class M: TextMeasurer {
        func measureText(_ element: Element, maxWidth: CGFloat) -> CGSize {
            let n = CGFloat(element.style.text.utf8.count) * 7
            return n <= maxWidth ? CGSize(width: n, height: 17) : CGSize(width: maxWidth, height: 17 * (n / max(1, maxWidth)).rounded(.up))
        }
        func imageSize(_ element: Element) -> CGSize { CGSize(width: 20, height: 20) }
        func firstBaseline(_ element: Element) -> CGFloat? { element.style.text.contains("!") ? 5 : 13 }
    }

    func testZStackRoundsHorizontalCenterAndSnapsVerticalInsetFromBottom() throws {
        let document = try LoomCompiler.compile("""
        ZStack {
            Rect().frame(width: 81, height: 19).id("label")
            Rect().frame(width: 81, height: 51).id("overflow")
            Rect().frame(width: 81, height: 19).alignSelf(.topLeading).id("leading")
        }.pixelCenter("roundX").frame(width: 300, height: 50)
        """)
        let size = CGSize(width: 300, height: 50)
        let session = LoomLayoutSession(document: document, measurer: M())
        let cases: [(CGFloat, CGFloat, CGFloat)] = [(1, 16, 0), (2, 15.5, -0.5), (1, 16, 0)]
        for (scale, labelY, overflowY) in cases {
            session.engine.scale = scale
            let root = session.layout(in: size)

            XCTAssertEqual(LayoutEngine.descendant(of: root, id: "label")?.frame.origin, CGPoint(x: 110, y: labelY))
            XCTAssertEqual(LayoutEngine.descendant(of: root, id: "overflow")?.frame.origin, CGPoint(x: 110, y: overflowY))
            XCTAssertEqual(LayoutEngine.descendant(of: root, id: "leading")?.frame.origin, .zero)
        }
        let arranged = session.engine.arrangeCount
        _ = session.layout(in: size)
        XCTAssertEqual(session.engine.arrangeCount, arranged)
    }

    func testAlignsOverflowCentresAChildTallerThanItsStack() throws {
        func frames(_ modifier: String) throws -> [String: CGRect] {
            let document = try LoomCompiler.compile("""
            VStack(spacing: 0) {
                ZStack {
                    Text("long text that wraps over a few lines here").frame(maxWidth: 120).id("text")
                }.frame(width: 200, height: 36)\(modifier).id("z")
                ZStack(alignment: .bottom) {
                    Rect().frame(width: 40, height: 64).id("bottom")
                }.frame(width: 200, height: 36)\(modifier)
                HStack(spacing: 0) {
                    Rect().frame(width: 40, height: 50).id("cross")
                }.frame(width: 200, height: 30)\(modifier)
                VStack(spacing: 0) {
                    Rect().frame(width: 40, height: 30).id("first")
                    Rect().frame(width: 40, height: 30)
                }.frame(width: 200, height: 40)\(modifier)
            }.frame(width: 200)
            """)
            let runtime = LoomRuntime(document: document)
            let bytes = document.encoded()
            XCTAssertEqual(try Document(data: bytes).encoded(), bytes)
            LayoutEngine(measurer: M()).layout(runtime.root, in: CGSize(width: 200, height: 400))
            var result: [String: CGRect] = [:]
            for id in ["text", "z", "bottom", "cross", "first"] { result[id] = try XCTUnwrap(LayoutEngine.descendant(of: runtime.root, id: id)).frame }
            return result
        }
        let pinned = try frames("")
        XCTAssertEqual(pinned["text"]?.height, 51)
        XCTAssertEqual(pinned["text"]?.minY, 0)
        XCTAssertEqual(pinned["bottom"]?.minY, 0)
        XCTAssertEqual(pinned["cross"]?.minY, 0)
        XCTAssertEqual(pinned["first"]?.minY, 0)

        let aligned = try frames(".alignsOverflow()")
        XCTAssertEqual(aligned["z"], pinned["z"])
        XCTAssertEqual(aligned["text"]?.minY, -8)
        XCTAssertEqual(aligned["text"]?.height, 51)
        XCTAssertEqual(aligned["bottom"]?.minY, -28)
        XCTAssertEqual(aligned["cross"]?.minY, -10)
        XCTAssertEqual(aligned["first"]?.minY, -10)
    }

    func testFlexibleChildrenStopAtTheirMaximumLength() throws {
        let document = try LoomCompiler.compile("""
        VStack(spacing: 0, alignment: .leading) {
            HStack(spacing: 8) {
                Rect().frame(height: 10, maxWidth: 100).grow().id("capped")
                Rect().frame(height: 10).grow().id("rest")
            }.frame(width: 400)
            HStack {
                Rect().frame(height: 10, maxWidth: 100).grow().id("alone")
            }.frame(width: 400)
            HStack(spacing: 0) {
                Spacer().frame(maxWidth: 30)
                Rect().frame(height: 10).grow().id("after")
            }.frame(width: 400)
            VStack(spacing: 0) {
                Rect().frame(width: 10, maxHeight: 50).grow().id("top")
                Rect().frame(width: 10).grow().id("bottom")
            }.frame(height: 200)
        }
        """)
        let runtime = LoomRuntime(document: document)
        LayoutEngine(measurer: M()).layout(runtime.root, in: CGSize(width: 400, height: 230))
        func frame(_ id: String) throws -> CGRect {
            try XCTUnwrap(LayoutEngine.descendant(of: runtime.root, id: id)).frame
        }
        XCTAssertEqual(try frame("capped").width, 100)
        XCTAssertEqual(try frame("rest").minX, 108)
        XCTAssertEqual(try frame("rest").width, 292)
        XCTAssertEqual(try frame("alone").minX, 150)
        XCTAssertEqual(try frame("alone").width, 100)
        XCTAssertEqual(try frame("after").minX, 30)
        XCTAssertEqual(try frame("after").width, 370)
        XCTAssertEqual(try frame("top").height, 50)
        XCTAssertEqual(try frame("bottom").height, 150)
    }

    func testPixelSharesSplitFreeSpaceAtDevicePixels() throws {
        let document = try LoomCompiler.compile("""
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Rect().frame(height: 10).grow(0.5).id("lead")
                Rect().frame(width: 6, height: 10).id("blob")
                Rect().frame(height: 10).grow(0.5)
            }.pixelCenter("shares").frame(width: 345)
            HStack(spacing: 0) {
                Rect().frame(height: 10).grow(0.5).id("plainLead")
                Rect().frame(width: 6, height: 10).id("plainBlob")
                Rect().frame(height: 10).grow(0.5)
            }.frame(width: 345)
            HStack(spacing: 0) {
                Rect().frame(height: 10).grow(0.3478).id("thirdLead")
                Rect().frame(width: 6, height: 10)
                Rect().frame(height: 10).grow(0.6522)
            }.pixelCenter("shares").frame(width: 345)
        }.frame(width: 345)
        """)
        let cases: [(CGFloat, CGFloat, CGFloat)] = [(1, 169, 117), (2, 169.5, 117.5), (3, 169 + 1.0 / 3, 117 + 2.0 / 3)]
        for (scale, blobX, thirdWidth) in cases {
            let runtime = LoomRuntime(document: document)
            let layout = LayoutEngine(measurer: M())
            layout.scale = scale
            layout.layout(runtime.root, in: CGSize(width: 345, height: 30))
            let blob = try XCTUnwrap(LayoutEngine.descendant(of: runtime.root, id: "blob")).frame
            XCTAssertEqual(blob.minX, blobX, accuracy: 0.001, "scale \(scale)")
            XCTAssertEqual(try XCTUnwrap(LayoutEngine.descendant(of: runtime.root, id: "lead")).frame.width, blobX, accuracy: 0.001)
            XCTAssertEqual(try XCTUnwrap(LayoutEngine.descendant(of: runtime.root, id: "plainBlob")).frame.minX, 169, "without the mode shares stay whole points")
            XCTAssertEqual(try XCTUnwrap(LayoutEngine.descendant(of: runtime.root, id: "thirdLead")).frame.width, thirdWidth, accuracy: 0.001)
            XCTAssertEqual(blob.width, 6)
        }
    }

    static let source = """
    state tick = 0
    state wide = false
    state hide = false
    state count = 6
    VStack(spacing: 4) {
        HStack(spacing: 4, alignment: .firstBaseline) {
            VStack(spacing: 1) {
                Text(tick % 4 == 1 ? "ab!" : "abc")
                Text(tick % 3 == 1 ? "x!" : "xy")
            }
            Text("label")
        }
        for i in range(count) {
            VStack(spacing: 1, alignment: .leading) {
                Text(i == tick % 6 && wide ? "row \\(i) wide wide wide wide wide wide wide wide wide wide wide" : "row \\(i)")
                if i % 2 == 0 { Text("\\(tick % 7)").hidden(hide && i == 2) }
                HStack(spacing: 2) {
                    Text("a\\(tick % 10)")
                    Spacer()
                    Rectangle().frame(width: tick % 5 * 10, height: 3)
                }
            }.padding(h: 4, v: 2)
        }
        ScrollView {
            VStack {
                for i in range(3) { Text("s\\(i) \\(tick % (i + 2))") }
            }
        }.frame(height: 50)
        Text("tail \\(tick % 11)")
    }
    """

    func frames(_ e: Element, _ out: inout [CGRect]) {
        for c in e.layoutChildren {
            out.append(c.frame)
            frames(c, &out)
        }
    }

    func clear(_ e: Element) {
        e.touched = false
        e.dirty = []
        for c in e.children { clear(c) }
    }

    func testChangingScrollAnchorRepositionsShortContentInTheSameFlush() throws {
        let document = try LoomCompiler.compile("""
        state bottom = false
        ScrollView(anchor: bottom ? .bottom : .top) {
            Rect().frame(width: 50, height: 30)
        }
        """)
        let runtime = LoomRuntime(document: document)
        let engine = LayoutEngine(measurer: M())
        let scroll = try XCTUnwrap(runtime.root)
        let child = try XCTUnwrap(scroll.layoutChildren.first)
        let size = CGSize(width: 200, height: 100)
        scroll.contentInsetTop = 4
        scroll.contentInsetBottom = 6
        _ = runtime.flush()
        engine.layout(scroll, in: size)
        XCTAssertEqual(child.frame.minY, 4)
        for bottom in [true, false, true, false] {
            clear(scroll)
            runtime.set("bottom", .bool(bottom))
            XCTAssertTrue(runtime.flush().needsLayout)
            engine.layout(scroll, in: size)
            XCTAssertEqual(scroll.anchorsBottom, bottom)
            XCTAssertEqual(child.frame.minY, bottom ? 64 : 4)
            XCTAssertEqual(scroll.contentLead, bottom ? 60 : 0)
            XCTAssertEqual(scroll.contentSize.height, bottom ? 100 : 40)
            XCTAssertEqual(scroll.scrollOffset.y, 0)
        }
    }

    func testChangingTransformAnchorStillOnlyRepaints() throws {
        let document = try LoomCompiler.compile("""
        state bottom = false
        Rect().anchor(bottom ? .bottom : .top).scale(0.8)
        """)
        let runtime = LoomRuntime(document: document)
        _ = runtime.flush()
        LayoutEngine(measurer: M()).layout(runtime.root, in: CGSize(width: 200, height: 100))
        clear(runtime.root)
        runtime.set("bottom", .bool(true))
        XCTAssertFalse(runtime.flush().needsLayout)
        XCTAssertTrue(runtime.root.dirty.contains(.paint))
    }

    func testSelfAlignmentChangesMoveEqualSizeChildrenOnTheNextLayout() throws {
        let doc = try LoomCompiler.compile("""
        state edge = "leading"
        VStack(spacing: 0, alignment: .leading) {
            Rect().frame(width: 20, height: 10).alignSelf(edge)
        }
        """)
        let runtime = LoomRuntime(document: doc)
        let engine = LayoutEngine(measurer: M())
        let size = CGSize(width: 200, height: 100)
        engine.layout(runtime.root, in: size)
        let child = try XCTUnwrap(runtime.root.layoutChildren.first)
        XCTAssertEqual(child.frame.minX, 0)
        for (edge, x, width) in [("trailing", 180, 20), ("stretch", 0, 200), ("center", 90, 20), ("leading", 0, 20)] {
            runtime.set("edge", .string(edge))
            XCTAssertTrue(runtime.flush().needsLayout)
            engine.layout(runtime.root, in: size)
            XCTAssertEqual(child.frame.minX, CGFloat(x), edge)
            XCTAssertEqual(child.frame.width, CGFloat(width), edge)
        }
    }

    func testGrowChangesRedistributeSpaceWithoutAnIntrinsicSizeChange() throws {
        let doc = try LoomCompiler.compile("""
        state weight = 1
        VStack(spacing: 0) {
            Rect().frame(width: 20, height: 10).grow(weight)
            Rect().frame(width: 20, height: 10).grow(1)
        }
        """)
        let runtime = LoomRuntime(document: doc)
        let engine = LayoutEngine(measurer: M())
        let size = CGSize(width: 200, height: 100)
        engine.layout(runtime.root, in: size)
        XCTAssertEqual(runtime.root.layoutChildren.map(\.frame.height), [50, 50])
        for (weight, height) in [(3, 75), (0, 10), (1, 50)] {
            runtime.set("weight", .int(weight))
            XCTAssertTrue(runtime.flush().needsLayout)
            engine.layout(runtime.root, in: size)
            XCTAssertEqual(runtime.root.layoutChildren.map(\.frame.height), [CGFloat(height), CGFloat(100 - height)])
            XCTAssertEqual(runtime.root.layoutChildren.last?.frame.minY, CGFloat(height))
        }
    }

    func testFillLimitsChangeHowTheStackDividesItsBounds() throws {
        let doc = try LoomCompiler.compile("""
        state fill = false
        VStack(spacing: 0, alignment: .leading) {
            Rect().frame(width: 20, height: 10, maxWidth: fill ? .infinity : 20, maxHeight: fill ? .infinity : 10)
            Spacer()
        }
        """)
        let runtime = LoomRuntime(document: doc)
        let engine = LayoutEngine(measurer: M())
        let size = CGSize(width: 200, height: 100)
        engine.layout(runtime.root, in: size)
        let child = try XCTUnwrap(runtime.root.layoutChildren.first)
        XCTAssertEqual(child.frame.size, CGSize(width: 20, height: 10))
        for fill in [true, false] {
            runtime.set("fill", .bool(fill))
            XCTAssertTrue(runtime.flush().needsLayout)
            engine.layout(runtime.root, in: size)
            XCTAssertEqual(child.frame.size, fill ? CGSize(width: 200, height: 50) : CGSize(width: 20, height: 10))
            XCTAssertEqual(runtime.root.layoutChildren.last?.frame.minY, fill ? 50 : 10)
        }
    }

    func testNaturalTextAlignmentMovesWithinItsStack() throws {
        let doc = try LoomCompiler.compile("""
        state edge = "top"
        VStack {
            HStack {
                Text("row").alignSelf(edge)
            }.frame(height: 50)
        }
        """)
        let runtime = LoomRuntime(document: doc)
        let engine = LayoutEngine(measurer: M())
        let size = CGSize(width: 200, height: 100)
        engine.layout(runtime.root, in: size)
        let text = try XCTUnwrap(runtime.root.layoutChildren.first?.layoutChildren.first)
        XCTAssertEqual(text.frame.minY, 0)
        runtime.set("edge", .string("bottom"))
        XCTAssertTrue(runtime.flush().needsLayout)
        engine.layout(runtime.root, in: size)
        XCTAssertEqual(text.frame.minY, 33)
    }

    func testFixedSpacerBecomesFlexibleWhenItsHeightIsCleared() throws {
        let doc = try LoomCompiler.compile("""
        state requested = 0
        VStack(spacing: 0) {
            Spacer().frame(height: requested)
            Spacer()
        }
        """)
        let runtime = LoomRuntime(document: doc)
        let engine = LayoutEngine(measurer: M())
        let size = CGSize(width: 200, height: 100)
        engine.layout(runtime.root, in: size)
        XCTAssertEqual(runtime.root.layoutChildren.map(\.frame.height), [0, 100])
        runtime.set("requested", .null)
        XCTAssertTrue(runtime.flush().needsLayout)
        engine.layout(runtime.root, in: size)
        XCTAssertEqual(runtime.root.layoutChildren.map(\.frame.height), [50, 50])
    }

    func testPriorityMovesAvailableWidthBetweenNaturalTextChildren() throws {
        let doc = try LoomCompiler.compile("""
        state rank = 1
        VStack {
            HStack(spacing: 0) {
                Text("first").priority(rank)
                Text("other")
            }
        }
        """)
        let runtime = LoomRuntime(document: doc)
        let engine = LayoutEngine(measurer: M())
        let size = CGSize(width: 50, height: 100)
        engine.layout(runtime.root, in: size)
        let row = try XCTUnwrap(runtime.root.layoutChildren.first)
        XCTAssertEqual(row.layoutChildren.map(\.frame.width), [35, 15])
        runtime.set("rank", .int(-1))
        XCTAssertTrue(runtime.flush().needsLayout)
        engine.layout(runtime.root, in: size)
        XCTAssertEqual(row.layoutChildren.map(\.frame.width), [15, 35])
    }

    func testBoundariesLayOutLikeAFreshRuntime() throws {
        let doc = try LoomCompiler.compile(LayoutBoundaryTests.source)
        let rt = LoomRuntime(document: doc)
        let le = LayoutEngine(measurer: M())
        let size = CGSize(width: 220, height: 900)
        le.layout(rt.root, in: size)
        var rng = SystemRandomNumberGenerator()
        var recorded = 0
        for step in 0..<300 {
            switch Int.random(in: 0..<8, using: &rng) {
            case 0: rt.set("wide", .bool(!(rt.value(of: "wide")?.isTruthy ?? false)))
            case 1: rt.set("hide", .bool(!(rt.value(of: "hide")?.isTruthy ?? false)))
            case 2: rt.set("count", .int(Int.random(in: 3..<8, using: &rng)))
            default: rt.set("tick", .int(Int.random(in: 0..<1000, using: &rng)))
            }
            if step % 5 == 0 { rt.set("tick", .int(step)) }
            let r = rt.flush()
            recorded += rt.root.boundaryCount
            if r.needsLayout { le.layout(rt.root, in: size) }
            XCTAssertEqual(rt.root.boundaryCount, 0)
            clear(rt.root)
            var state: [String: Value] = [:]
            for name in ["tick", "wide", "hide", "count"] { state[name] = rt.value(of: name) }
            let fresh = LoomRuntime(document: doc, initialState: state)
            LayoutEngine(measurer: M()).layout(fresh.root, in: size)
            var a: [CGRect] = [], b: [CGRect] = []
            frames(rt.root, &a)
            frames(fresh.root, &b)
            XCTAssertEqual(a, b, "step \(step)")
            if a != b { break }
        }
        XCTAssertGreaterThan(recorded, 0)
    }

    func testUnchangedRowSizeDoesNotRemeasureSiblings() throws {
        let doc = try LoomCompiler.compile("""
        state tick = 0
        ScrollView {
            VStack(spacing: 2) {
                for i in range(200) {
                    HStack(spacing: 8) {
                        Text("Row \\(i)")
                        Spacer()
                        if i < 3 { Text("\\(tick % 10) s") }
                    }.padding(h: 12, v: 4)
                }
            }
        }
        """)
        let rt = LoomRuntime(document: doc)
        let le = LayoutEngine(measurer: M())
        let size = CGSize(width: 320, height: 600)
        le.layout(rt.root, in: size)
        let vstack = rt.root.children[0]
        let before = vstack.frame
        rt.set("tick", .int(1))
        let r = rt.flush()
        XCTAssertTrue(r.needsLayout)
        XCTAssertEqual(rt.root.boundaryCount, 3)
        XCTAssertNotNil(vstack.measuredFor)
        XCTAssertNotNil(rt.root.measuredFor)
        XCTAssertFalse(vstack.subtreeNeedsLayout)
        let m0 = le.measureCount
        le.layout(rt.root, in: size)
        XCTAssertLessThanOrEqual(le.measureCount - m0, 3 * 7)
        XCTAssertEqual(vstack.frame, before)
        XCTAssertTrue(rt.root.touched)
        let fresh = LoomRuntime(document: doc, initialState: ["tick": .int(1)])
        LayoutEngine(measurer: M()).layout(fresh.root, in: size)
        var a: [CGRect] = [], b: [CGRect] = []
        frames(rt.root, &a)
        frames(fresh.root, &b)
        XCTAssertEqual(a, b)
    }

    func testBaselineReachableFirstChildIsNotABoundary() throws {
        let doc = try LoomCompiler.compile("""
        state t = "abc"
        HStack(spacing: 4, alignment: .firstBaseline) {
            VStack(spacing: 1) {
                Text(t)
                Text("second")
            }
            Text("label")
        }
        """)
        let rt = LoomRuntime(document: doc)
        let le = LayoutEngine(measurer: M())
        let size = CGSize(width: 320, height: 200)
        le.layout(rt.root, in: size)
        rt.set("t", .string("ab!"))
        _ = rt.flush()
        XCTAssertEqual(rt.root.boundaryCount, 0)
        le.layout(rt.root, in: size)
        let fresh = LoomRuntime(document: doc, initialState: ["t": .string("ab!")])
        LayoutEngine(measurer: M()).layout(fresh.root, in: size)
        var a: [CGRect] = [], b: [CGRect] = []
        frames(rt.root, &a)
        frames(fresh.root, &b)
        XCTAssertEqual(a, b)
    }

    func testTextSizeIgnoresTheProposedHeightOnlyWhenItCannotDependOnIt() throws {
        let doc = try LoomCompiler.compile("""
        VStack {
            Text("free text")
            Text("tall text").frame(maxHeight: .infinity)
        }
        """)
        let rt = LoomRuntime(document: doc)
        let le = LayoutEngine(measurer: M())
        let free = rt.root.children[0], tall = rt.root.children[1]
        let a = le.size(free, CGSize(width: 200, height: CGFloat.infinity))
        let m0 = le.measureCount
        XCTAssertEqual(le.size(free, CGSize(width: 200, height: 17)), a)
        XCTAssertEqual(le.size(free, CGSize(width: 200, height: 400)), a)
        XCTAssertEqual(le.measureCount, m0)
        _ = le.size(tall, CGSize(width: 200, height: CGFloat.infinity))
        let m1 = le.measureCount
        XCTAssertEqual(le.size(tall, CGSize(width: 200, height: 400)).height, 400)
        XCTAssertEqual(le.measureCount, m1 + 1)
    }

    func testFixedDimensionIgnoresThatDimensionOfTheProposal() throws {
        let doc = try LoomCompiler.compile("""
        VStack {
            Rectangle().frame(height: 3)
            ZStack(alignment: .leading) {
                Rectangle().frame(width: 40, height: 3)
                Text("label")
            }.frame(height: 20)
            Rectangle().frame(height: 3).margin(4)
            Rectangle()
        }
        """)
        let rt = LoomRuntime(document: doc)
        let le = LayoutEngine(measurer: M())
        let bar = rt.root.children[0], z = rt.root.children[1], boxed = rt.root.children[2], free = rt.root.children[3]
        let a = le.size(bar, CGSize(width: 200, height: CGFloat.infinity))
        let za = le.size(z, CGSize(width: 200, height: CGFloat.infinity))
        let m0 = le.measureCount
        XCTAssertEqual(le.size(bar, CGSize(width: 200, height: 3)), a)
        XCTAssertEqual(le.size(z, CGSize(width: 200, height: 20)), za)
        XCTAssertEqual(le.measureCount, m0)
        XCTAssertEqual(le.size(bar, CGSize(width: 150, height: 3)).width, 150)
        XCTAssertEqual(le.measureCount, m0 + 1)
        _ = le.size(boxed, CGSize(width: 200, height: CGFloat.infinity))
        _ = le.size(free, CGSize(width: 200, height: CGFloat.infinity))
        let m1 = le.measureCount
        _ = le.size(boxed, CGSize(width: 200, height: 40))
        XCTAssertEqual(le.size(free, CGSize(width: 200, height: 40)).height, 40)
        XCTAssertEqual(le.measureCount, m1 + 2)
        le.layout(rt.root, in: CGSize(width: 200, height: 300))
        let fresh = LoomRuntime(document: doc)
        LayoutEngine(measurer: M()).layout(fresh.root, in: CGSize(width: 200, height: 300))
        var x: [CGRect] = [], y: [CGRect] = []
        frames(rt.root, &x)
        frames(fresh.root, &y)
        XCTAssertEqual(x, y)
    }

    func touchLikeRendererDetach(_ removed: [Element]) {
        for e in removed {
            e.touched = true
            e.forEachDescendant { $0.touched = true }
        }
    }

    func testRowMovedToAnotherParentInOneFlushLaysOutItsNewAncestors() throws {
        let doc = try LoomCompiler.compile("""
        state left = [1, 2, 3]
        state right = [4, 5]
        state tick = 0
        VStack(spacing: 4) {
            VStack(spacing: 2) {
                Text("left")
                for x in left key x { HStack(spacing: 4) { Text("L\\(x)"); Text(tick % 3 == x % 3 ? "\\(tick + x) wide wide" : "\\(tick + x)") } }
            }
            VStack(spacing: 2) {
                Text("right")
                for x in right key x { HStack(spacing: 4) { Text("R\\(x)"); Text(tick % 2 == 0 ? "\\(tick * x)" : "\\(tick * x) and more") } }
            }
        }
        """)
        let rt = LoomRuntime(document: doc)
        let le = LayoutEngine(measurer: M())
        let size = CGSize(width: 260, height: 600)
        le.layout(rt.root, in: size)
        let moves: [([Value], [Value])] = [([1, 3], [4, 2, 5]), ([2, 1, 3], [4, 5]), ([3], [1, 4, 2, 5]), ([1, 2, 3], [4, 5]), ([], [3, 2, 1, 4, 5]), ([1, 2, 3], [4, 5])].map { ($0.0.map { .int($0) }, $0.1.map { .int($0) }) }
        for (step, move) in moves.enumerated() {
            rt.set("tick", .int(step * 5 + 1))
            rt.set("left", .list(move.0))
            rt.set("right", .list(move.1))
            rt.set("tick", .int(step * 5 + 2))
            let r = rt.flush()
            touchLikeRendererDetach(r.removed)
            for e in r.changed {
                var p: Element? = e
                while let x = p {
                    XCTAssertTrue(x.touched, "step \(step)")
                    p = x.parent
                }
            }
            if r.needsLayout { le.layout(rt.root, in: size) }
            clear(rt.root)
            touchLikeRendererDetach(r.removed)
            rt.set("tick", .int(step * 5 + 3))
            let r2 = rt.flush()
            if r2.needsLayout { le.layout(rt.root, in: size) }
            let fresh = LoomRuntime(document: doc, initialState: ["left": .list(move.0), "right": .list(move.1), "tick": .int(step * 5 + 3)])
            LayoutEngine(measurer: M()).layout(fresh.root, in: size)
            var a: [CGRect] = [], b: [CGRect] = []
            frames(rt.root, &a)
            frames(fresh.root, &b)
            XCTAssertEqual(a, b, "step \(step)")
            clear(rt.root)
        }
    }

    func testLazyRowUnrealizedAndRealizedAgainInOneFlushLaysOut() throws {
        let doc = try LoomCompiler.compile("""
        state tick = 0
        ScrollView {
            List {
                for i in range(50) {
                    VStack(spacing: 2) {
                        Text("Row \\(i)")
                        Text(tick % 2 == 0 ? "\\(tick + i)" : "\\(tick + i) is longer than the row is wide by a lot of words")
                    }
                }
            }
        }
        """)
        let rt = LoomRuntime(document: doc)
        let fe = try XCTUnwrap(rt.lazyForEaches.first)
        for i in 0..<10 { rt.realize(fe, row: i) }
        _ = rt.flush()
        let le = LayoutEngine(measurer: M())
        let size = CGSize(width: 200, height: 400)
        le.layout(rt.root, in: size)
        clear(rt.root)
        for step in 1...6 {
            rt.set("tick", .int(step))
            let r0 = rt.flush()
            if r0.needsLayout { le.layout(rt.root, in: size) }
            rt.unrealize(fe, row: step)
            rt.set("tick", .int(step * 3))
            rt.realize(fe, row: step)
            let r = rt.flush()
            touchLikeRendererDetach(r.removed + r0.removed)
            if r.needsLayout { le.layout(rt.root, in: size) }
            let group = try XCTUnwrap(fe.lazyRows?[step] ?? nil)
            XCTAssertTrue(group.parent === fe)
            let row = group.kind.isTransparent ? try XCTUnwrap(group.layoutChildren.first) : group
            for c in row.layoutChildren + [row] { XCTAssertNotNil(c.measuredFor, "step \(step)") ; XCTAssertFalse(c.subtreeNeedsLayout || c.needsLayout, "step \(step)") }
            var p: Element? = row
            while let x = p, !x.kind.isTransparent {
                XCTAssertNotNil(x.measuredFor, "step \(step)")
                p = x.parent
            }
            let text = row.layoutChildren[1]
            XCTAssertEqual(text.frame.height, M().measureText(text, maxWidth: size.width).height, "step \(step)")
            XCTAssertEqual(row.frame.height, row.layoutChildren[0].frame.height + 2 + text.frame.height, "step \(step)")
            clear(rt.root)
        }
    }

    static let hstackTexts = """
    state tick = 0
    state narrow = false
    VStack(spacing: 2) {
        for i in range(8) {
            HStack(spacing: 6) {
                Text("n\\(i)")
                if i % 3 == 0 { Text(tick % 4 == i % 4 ? "\\(tick % 100)!" : "\\(tick % 10)") }
                Spacer()
                Text(narrow && i == 2 ? "a long label that has to shrink and wrap \\(tick % 3)" : "\\(tick % 10) s")
                HStack(spacing: 2) {
                    Text("\\((tick + i) % 7)")
                    Text("x")
                }
            }.padding(h: 4, v: 2)
        }
        HStack(spacing: 4, alignment: .firstBaseline) {
            Text(tick % 2 == 0 ? "b!" : "bb")
            Text("\\(tick % 10)")
        }
        VStack {
            HStack {
                Text("\\(tick % 10)")
                Text("tail")
            }
        }
    }
    """

    func testTextInAnHStackLaysOutLikeAFreshRuntime() throws {
        let doc = try LoomCompiler.compile(LayoutBoundaryTests.hstackTexts)
        let rt = LoomRuntime(document: doc)
        let le = LayoutEngine(measurer: M())
        let size = CGSize(width: 180, height: 900)
        le.layout(rt.root, in: size)
        var rng = SystemRandomNumberGenerator()
        var recorded = 0
        for step in 0..<400 {
            if Int.random(in: 0..<6, using: &rng) == 0 {
                rt.set("narrow", .bool(!(rt.value(of: "narrow")?.isTruthy ?? false)))
            } else {
                rt.set("tick", .int(Int.random(in: 0..<1000, using: &rng)))
            }
            let r = rt.flush()
            recorded += rt.root.boundaryCount
            if r.needsLayout { le.layout(rt.root, in: size) }
            clear(rt.root)
            var state: [String: Value] = [:]
            for name in ["tick", "narrow"] { state[name] = rt.value(of: name) }
            let fresh = LoomRuntime(document: doc, initialState: state)
            LayoutEngine(measurer: M()).layout(fresh.root, in: size)
            var a: [CGRect] = [], b: [CGRect] = []
            frames(rt.root, &a)
            frames(fresh.root, &b)
            XCTAssertEqual(a, b, "step \(step)")
            if a != b { break }
        }
        XCTAssertGreaterThan(recorded, 0)
    }

    func testSameSizeTextInAnHStackDoesNotRemeasureItsRow() throws {
        let doc = try LoomCompiler.compile("""
        state tick = 0
        VStack(spacing: 2) {
            for i in range(100) {
                HStack(spacing: 8) {
                    Text("Row \\(i)")
                    Spacer()
                    Text("\\(tick % 10) s")
                }.padding(h: 12, v: 4)
            }
        }
        """)
        let rt = LoomRuntime(document: doc)
        let le = LayoutEngine(measurer: M())
        let size = CGSize(width: 320, height: 3000)
        le.layout(rt.root, in: size)
        let row = rt.root.layoutChildren[0]
        let text = row.layoutChildren[2]
        let rowFrame = row.frame, textFrame = text.frame
        rt.set("tick", .int(1))
        let r = rt.flush()
        XCTAssertEqual(rt.root.boundaryCount, 100)
        XCTAssertNotNil(row.measuredFor)
        XCTAssertTrue(row.touched)
        let m0 = le.measureCount
        if r.needsLayout { le.layout(rt.root, in: size) }
        XCTAssertEqual(le.measureCount - m0, 100)
        XCTAssertEqual(row.frame, rowFrame)
        XCTAssertEqual(text.frame, textFrame)
        XCTAssertEqual(text.style.text, "1 s")
        XCTAssertFalse(text.needsLayout || text.subtreeNeedsLayout || row.subtreeNeedsLayout)
    }

    func testTextThatChangedSizeRelaysOnlyItsRow() throws {
        let doc = try LoomCompiler.compile("""
        state t = "1"
        VStack(spacing: 2) {
            HStack(spacing: 8) {
                Text("Row")
                Spacer()
                Text(t)
            }
            Text("below")
        }
        """)
        let rt = LoomRuntime(document: doc)
        let le = LayoutEngine(measurer: M())
        let size = CGSize(width: 200, height: 400)
        le.layout(rt.root, in: size)
        let row = rt.root.layoutChildren[0]
        let text = row.layoutChildren[2]
        let below = rt.root.layoutChildren[1]
        let belowFrame = below.frame
        rt.set("t", .string("1234"))
        _ = rt.flush()
        XCTAssertEqual(rt.root.boundaryCount, 1)
        XCTAssertTrue(rt.root.pendingBoundaries[0] === text)
        le.layout(rt.root, in: size)
        XCTAssertEqual(text.frame.width, 28)
        XCTAssertEqual(text.frame.maxX, 200)
        XCTAssertEqual(below.frame, belowFrame)
        for k in 0..<3 {
            rt.set("t", .string(k % 2 == 0 ? "12" : "1234"))
            _ = rt.flush()
            XCTAssertTrue(rt.root.pendingBoundaries.first === text)
            le.layout(rt.root, in: size)
            XCTAssertEqual(text.frame.maxX, 200)
            XCTAssertEqual(below.frame, belowFrame)
        }
        rt.set("t", .string("4321"))
        _ = rt.flush()
        XCTAssertTrue(rt.root.pendingBoundaries.first === text)
        le.layout(rt.root, in: size)
        XCTAssertEqual(text.frame.width, 28)
    }

    static let zstackBadges = """
    state tick = 0
    state narrow = false
    state wide = false
    VStack(spacing: 2) {
        for i in range(10) {
            HStack(spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    Circle().frame(width: 30, height: 30)
                    Text(wide && i == 3 ? "\\(tick % 100) badge wide" : "\\((tick + i) % 10)").padding(h: 2)
                }
                Text(narrow && i % 2 == 0 ? "a long contact name that will need to shrink and wrap \\(i)" : "Contact \\(i)")
                Spacer()
                ZStack {
                    Rectangle().fill(.red)
                    Text("\\((tick * 3 + i) % 10)")
                }
                if i % 4 == 0 {
                    ZStack {
                        ZStack {
                            Text("\\(tick % 7)")
                            Circle().frame(width: 8, height: 8)
                        }
                        Text(tick % 5 == 0 ? "xx" : "x")
                    }.padding(h: 3)
                }
            }.padding(h: 4, v: 2)
        }
        HStack {
            ZStack { Text(narrow ? "\\(tick % 10) and a lot more words to wrap" : "\\(tick % 10)") }
            Text("tail")
        }
    }
    """

    func testTextInAZStackInAnHStackLaysOutLikeAFreshRuntime() throws {
        let doc = try LoomCompiler.compile(LayoutBoundaryTests.zstackBadges)
        let rt = LoomRuntime(document: doc)
        let le = LayoutEngine(measurer: M())
        let size = CGSize(width: 180, height: 900)
        le.layout(rt.root, in: size)
        var rng = SystemRandomNumberGenerator()
        var recorded = 0
        for step in 0..<400 {
            switch Int.random(in: 0..<8, using: &rng) {
            case 0: rt.set("narrow", .bool(!(rt.value(of: "narrow")?.isTruthy ?? false)))
            case 1: rt.set("wide", .bool(!(rt.value(of: "wide")?.isTruthy ?? false)))
            default: rt.set("tick", .int(Int.random(in: 0..<1000, using: &rng)))
            }
            let r = rt.flush()
            recorded += rt.root.pendingBoundaries.filter { $0.kind == .text && $0.layoutParentKind == .zstack }.count
            if r.needsLayout { le.layout(rt.root, in: size) }
            clear(rt.root)
            var state: [String: Value] = [:]
            for name in ["tick", "narrow", "wide"] { state[name] = rt.value(of: name) }
            let fresh = LoomRuntime(document: doc, initialState: state)
            LayoutEngine(measurer: M()).layout(fresh.root, in: size)
            var a: [CGRect] = [], b: [CGRect] = []
            frames(rt.root, &a)
            frames(fresh.root, &b)
            XCTAssertEqual(a, b, "step \(step)")
            if a != b { break }
        }
        XCTAssertGreaterThan(recorded, 0)
    }

    func testSameSizeTextInAZStackDoesNotRemeasureItsRow() throws {
        let doc = try LoomCompiler.compile("""
        state tick = 0
        VStack(spacing: 2) {
            for i in range(100) {
                HStack(spacing: 8) {
                    ZStack(alignment: .topTrailing) {
                        Circle().frame(width: 36, height: 36)
                        Text("\\((tick + i) % 10)").padding(h: 4)
                    }
                    Text("Contact \\(i)")
                    Spacer()
                }.padding(h: 12, v: 4)
            }
        }
        """)
        let rt = LoomRuntime(document: doc)
        let le = LayoutEngine(measurer: M())
        let size = CGSize(width: 320, height: 6000)
        le.layout(rt.root, in: size)
        let row = rt.root.layoutChildren[0]
        let badge = row.layoutChildren[0]
        let text = badge.layoutChildren[1]
        let rowFrame = row.frame, badgeFrame = badge.frame, textFrame = text.frame
        XCTAssertEqual(badge.measuredFor?.width, CGFloat.infinity)
        rt.set("tick", .int(1))
        let r = rt.flush()
        XCTAssertEqual(rt.root.boundaryCount, 100)
        XCTAssertTrue(rt.root.pendingBoundaries.allSatisfy { $0.kind == .text })
        XCTAssertNotNil(row.measuredFor)
        XCTAssertNotNil(badge.measuredFor)
        XCTAssertTrue(row.touched && badge.touched)
        let m0 = le.measureCount
        if r.needsLayout { le.layout(rt.root, in: size) }
        XCTAssertEqual(le.measureCount - m0, 100)
        XCTAssertEqual(row.frame, rowFrame)
        XCTAssertEqual(badge.frame, badgeFrame)
        XCTAssertEqual(text.frame, textFrame)
        XCTAssertEqual(text.style.text, "1")
        XCTAssertFalse(text.needsLayout || text.subtreeNeedsLayout || badge.subtreeNeedsLayout || row.subtreeNeedsLayout)
    }

    func testIntrinsicZStackAnswersWiderProposalsFromItsNaturalSize() throws {
        let doc = try LoomCompiler.compile("""
        VStack {
            ZStack {
                Circle().frame(width: 20, height: 20)
                Text("abcdef").padding(h: 2)
            }
            ZStack {
                Rectangle().fill(.red)
                Text("abc")
            }
            ZStack {
                Text("abcdef")
            }.frame(maxWidth: 200)
        }
        """)
        let rt = LoomRuntime(document: doc)
        let le = LayoutEngine(measurer: M())
        let kids = rt.root.layoutChildren
        let natural = le.size(kids[0], CGSize(width: CGFloat.infinity, height: .infinity))
        XCTAssertEqual(natural, CGSize(width: 46, height: 20))
        let m0 = le.measureCount
        XCTAssertEqual(le.size(kids[0], CGSize(width: 46, height: 30)), natural)
        XCTAssertEqual(le.size(kids[0], CGSize(width: 300, height: 5)), natural)
        XCTAssertEqual(le.measureCount, m0)
        XCTAssertEqual(kids[0].measuredFor?.width, CGFloat.infinity)
        XCTAssertEqual(le.size(kids[0], CGSize(width: 30, height: CGFloat.infinity)).width, CGFloat(30))
        XCTAssertEqual(kids[0].measuredFor?.width, CGFloat(30))
        _ = le.size(kids[1], CGSize(width: CGFloat.infinity, height: .infinity))
        let m1 = le.measureCount
        XCTAssertEqual(le.size(kids[1], CGSize(width: 100, height: 40)), CGSize(width: 100, height: 40))
        XCTAssertGreaterThan(le.measureCount, m1)
        _ = le.size(kids[2], CGSize(width: CGFloat.infinity, height: .infinity))
        XCTAssertFalse(LayoutEngine.intrinsic(kids[2], depth: 0))
    }

    func testRemovedLazyListLeavesTheRegistryAndIsFreed() throws {
        let doc = try LoomCompiler.compile("""
        state show = true
        VStack {
            if show {
                List {
                    for i in range(20) { Text("row \\(i)") }
                }
            }
        }
        """)
        let rt = LoomRuntime(document: doc)
        weak var list: Element?
        do {
            let fe = try XCTUnwrap(rt.lazyForEaches.first)
            list = fe
            rt.realize(fe, row: 0)
        }
        _ = rt.flush()
        rt.set("show", .bool(false))
        _ = rt.flush()
        XCTAssertTrue(rt.lazyForEaches.isEmpty)
        XCTAssertNil(list)
        rt.set("show", .bool(true))
        _ = rt.flush()
        XCTAssertEqual(rt.lazyForEaches.count, 1)
    }
}
