import XCTest
@testable import LoomCompiler
@testable import LoomCore

final class CoreEfficiencyTests: XCTestCase {
    func testNameValidationMatchesCharacterRules() {
        func reference(_ name: String, limit: Int, dot: Bool) -> Bool {
            guard !name.isEmpty, name.count <= limit, !dot || name.contains(".") else { return false }
            return name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || (dot && $0 == ".") }
        }
        let names = ["", "a", "a.b", "app.open_chat", "a b", "a-b", "a.", ".", "_", "é", "é.b", "ab\u{301}.c", "١٢.x", "x٣", "a\u{0}b", "a.b.c", "Z9_.q", String(repeating: "a", count: 64), String(repeating: "a", count: 65), String(repeating: "b", count: 127) + ".", String(repeating: "é", count: 64), "日本.語", "😀.x"]
        for name in names {
            XCTAssertEqual(Document.validName(name, limit: 128, dot: true), reference(name, limit: 128, dot: true), name)
            XCTAssertEqual(Document.validName(name, limit: 64, dot: false), reference(name, limit: 64, dot: false), name)
        }
    }

    func testStringTableRejectsInvalidUTF8OfAnyLength() throws {
        let doc = try LoomCompiler.compile("Text(\"QQQQ\")\n")
        let bytes = [UInt8](doc.encoded())
        let marker = Array("QQQQ".utf8)
        guard let at = (0...(bytes.count - marker.count)).first(where: { Array(bytes[$0..<$0 + marker.count]) == marker }) else { return XCTFail("no string") }
        for bad: [UInt8] in [[0xF0, 0x90, 0x80, 0x41], [0xC3, 0x41, 0x41, 0x41], [0x41, 0x41, 0x41, 0x80], [0xED, 0xA0, 0x80, 0x41]] {
            var mutated = bytes
            mutated.replaceSubrange(at..<at + 4, with: bad)
            XCTAssertThrowsError(try Document(data: Data(mutated)), "\(bad)")
        }
        var valid = bytes
        valid.replaceSubrange(at..<at + 4, with: [0xC3, 0xA9, 0x41, 0x42])
        let decoded = try Document(data: Data(valid))
        XCTAssertTrue(decoded.nodes.contains { $0.props.contains { $0.value == .constant(.string("éAB")) } })
    }

    func testSlotSetSubtractingLeavesNoEmptyWords() {
        XCTAssertTrue(SlotSet(70).subtracting(SlotSet(70)).isEmpty)
        XCTAssertEqual(SlotSet(70).subtracting(SlotSet(70)), SlotSet())
        var both = SlotSet(70)
        both.insert(200)
        XCTAssertEqual(both.subtracting(SlotSet(70)), SlotSet(200))
        XCTAssertEqual(both.subtracting(SlotSet(200)), SlotSet(70))
    }

    func testSlotSetIsOnly() {
        XCTAssertTrue(SlotSet(3).isOnly(3))
        XCTAssertFalse(SlotSet(3).isOnly(4))
        XCTAssertFalse(SlotSet().isOnly(0))
        var two = SlotSet(3)
        two.insert(70)
        XCTAssertFalse(two.isOnly(3))
        XCTAssertFalse(two.isOnly(70))
        XCTAssertTrue(SlotSet(70).isOnly(70))
        XCTAssertTrue(SlotSet(200).isOnly(200))
        XCTAssertFalse(SlotSet(200).isOnly(136))
        var padded = SlotSet(5)
        padded.formUnion(SlotSet(130))
        XCTAssertFalse(padded.isOnly(5))
        for s in [0, 1, 63, 64, 127, 128, 191, 300] {
            XCTAssertEqual(SlotSet(s).isOnly(s), SlotSet(s).slots == [s])
        }
    }

    func testFastPathShapes() {
        let site = LoomFieldSite.make("a")
        XCTAssertEqual(Expr(code: [.local(0), .field(site)]).fast, .operand(.localField(0, site)))
        XCTAssertEqual(Expr(code: [.slot(1)]).fast, .operand(.slot(1)))
        XCTAssertEqual(Expr(code: [.slot(1), .local(2), .binary(.eq)]).fast, .binary(.slot(1), .local(2), .eq))
        XCTAssertEqual(Expr(code: [.local(0), .field(site), .local(1), .field(site), .binary(.add)]).fast, .binary(.localField(0, site), .localField(1, site), .add))
        XCTAssertEqual(Expr(code: [.slot(1), .field(site)]).fast, .operand(.slotField(1, site)))
        XCTAssertEqual(Expr(code: [.slot(1), .field(site), .local(0), .field(site), .binary(.eq)]).fast, .binary(.slotField(1, site), .localField(0, site), .eq))
        XCTAssertEqual(Expr(code: [.slot(1), .field(site), .slot(2), .field(site), .binary(.add)]).fast, .binary(.slotField(1, site), .slotField(2, site), .add))
        XCTAssertEqual(Expr(code: [.slot(1), .field(site), .field(site)]).fast, FastPath.none)
        XCTAssertNil(Expr(code: [.slot(1), .field(site), .local(0), .binary(.eq)]).selector, "a slot field comparison is not a selector, as before the fusion")
        XCTAssertNotNil(Expr(code: [.slot(1), .local(0), .binary(.eq)]).selector)
        XCTAssertEqual(Expr(code: [.slot(1), .slot(2)]).fast, FastPath.none)
        XCTAssertEqual(Expr(code: [.slot(1), .binary(.add)]).fast, FastPath.none)
        XCTAssertEqual(Expr(code: [.slot(1), .slot(2), .slot(3), .binary(.add)]).fast, FastPath.none)
        XCTAssertEqual(Expr(code: [.local(0), .field(site), .field(site)]).fast, FastPath.none)
        XCTAssertEqual(Expr(code: []).fast, FastPath.none)
        XCTAssertEqual(Expr(code: [.slot(0), .slot(1), .slot(2), .slot(3), .slot(4), .binary(.add)]).fast, FastPath.none)
    }

    func testColourParsingKeepsItsResults() {
        XCTAssertEqual(ColorRef(string: "accent"), .token("accent"))
        XCTAssertEqual(ColorRef(string: "#ff0000"), .rgba(0xff0000ff))
        XCTAssertEqual(ColorRef(string: "#ff0000@0.5"), .rgba(0xff000080))
        XCTAssertEqual(ColorRef(string: "accent@0.5"), .alpha(.token("accent"), 0.5))
        XCTAssertEqual(ColorRef(string: "#fff|#000"), .themed(.rgba(0xffffffff), .rgba(0x000000ff)))
        XCTAssertEqual(ColorRef(string: "accent@0.5|text"), .themed(.alpha(.token("accent"), 0.5), .token("text")))
        XCTAssertNil(ColorRef(string: "a|b|c"))
        XCTAssertNil(ColorRef(string: "a@x"))
        XCTAssertNil(ColorRef(string: "|a"))
        XCTAssertNil(ColorRef(string: "clear"))
        XCTAssertEqual(ColorRef(string: "é|ü@1"), .themed(.token("é"), .token("ü")))
    }

    func testFullListWalkKeepsOffsetsAndEstimate() throws {
        let doc = try LoomCompiler.compile("""
        state n = 50
        ScrollView {
            List(spacing: 2) {
                for i in range(n) { Text("row \\(i)").frame(height: i % 2 == 0 ? 20 : 30) }
            }
        }
        """)
        let rt = LoomRuntime(document: doc)
        let fe = try XCTUnwrap(rt.lazyForEaches.first)
        for i in 0..<5 { rt.realize(fe, row: i) }
        final class M: TextMeasurer {
            func measureText(_ element: Element, maxWidth: CGFloat) -> CGSize { CGSize(width: 40, height: 17) }
            func imageSize(_ element: Element) -> CGSize { .zero }
        }
        let le = LayoutEngine(measurer: M())
        le.layout(rt.root, in: CGSize(width: 300, height: 400))
        XCTAssertEqual(fe.estimatedRowHeight, 20)
        XCTAssertEqual(Array(fe.rowOffsets.prefix(6)), [0, 22, 54, 76, 108, 130])
        XCTAssertEqual(fe.rowOffsets[49], 130 + 44 * 22)
        XCTAssertTrue(fe.offsetsValid)
    }
}
