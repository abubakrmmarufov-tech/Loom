@testable import LoomDesktop
import LoomCompiler
import LoomCore
import XCTest


final class ExactRepresentationChallengeTests: XCTestCase {
    private let size = CGSize(width: 300, height: 100)
    private let composed = "\u{E9}", decomposed = "e\u{301}"
    private var pairs: [(String, String)] { [(composed, decomposed), (decomposed, composed)] }
    private var typed: [[UInt16]] = []
    private var carets: [Int] = []
    private var time = 0.0
    private func units(_ field: Field) -> [UInt16] { Array(field.edit.text.utf16) }
    private func tick(_ screen: Screen) {
        time += 0.1
        screen.frame(size, scale: 1, time: time)
    }
    private func put(_ screen: Screen, _ text: String, caret: Int) {
        screen.setText("field", text, caret: caret)
        tick(screen)
    }
    private func open(_ text: String) throws -> (Screen, Field) {
        (typed, carets, time) = ([], [], 0)
        let document = try LoomCompiler.compile(#"VStack { TextField("Name").id("field") }"#)
        let screen = try Screen(document: document, title: "", size: size, state: [:])
        screen.frame(size, scale: 1, time: 0)
        var focused: Field?
        screen.onFieldSync = { field, _ in focused = field }
        screen.typed = { _, text, caret in
            self.typed.append(Array(text.utf16))
            self.carets.append(caret)
        }
        XCTAssertTrue(screen.focus(on: "field"))
        let field = try XCTUnwrap(focused)
        put(screen, text, caret: text.utf16.count)
        XCTAssertEqual(units(field), Array(text.utf16))
        XCTAssertEqual(typed, [])
        return (screen, field)
    }
    func testExternalRespellingIsExactSilentAndDropsStaleHistory() throws {
        for (old, new) in pairs {
            let (screen, field) = try open(old)
            screen.type("x")
            XCTAssertGreaterThan(field.edit.undoDepth, 0)
            put(screen, new + "x", caret: 0)
            XCTAssertEqual(units(field), Array((new + "x").utf16))
            XCTAssertEqual(field.edit.caret, 0)
            XCTAssertEqual(field.edit.undoDepth, 0, "old offsets must not survive")
            XCTAssertEqual(typed, [Array((old + "x").utf16)], "external text is not typing")
        }
    }
    func testNextKeystrokeLandsInExternalSpelling() throws {
        let cases: [(String, String, Int, [UInt16])] = [
            (composed, decomposed, 2, [101, 769, 122, 120, 121]), (decomposed, composed, 1, [233, 122, 120, 121]),
        ]
        for (old, new, caret, expected) in cases {
            let (screen, field) = try open(old + "xy")
            put(screen, new + "xy", caret: caret)
            screen.type("z")
            XCTAssertEqual(units(field), expected)
            XCTAssertEqual(typed, [expected])
            XCTAssertEqual(carets, [caret + 1])
            tick(screen)
            XCTAssertEqual(units(field), expected, "a frame must not restore the old spelling")
        }
    }
    func testImeRangesAddressExternalUnits() throws {
        let cases: [(String, String, Int, [UInt16])] = [(composed, decomposed, 2, [101, 769]), (decomposed, composed, 1, [233])]
        for (old, new, at, head) in cases {
            let (screen, field) = try open(old + "xy")
            put(screen, new + "xy", caret: 0)
            XCTAssertTrue(screen.imeSetSelection(start: at, end: at + 1, session: UInt64(field.session)))
            XCTAssertTrue(screen.imeCommitText("Q", cursor: 1, session: UInt64(field.session)))
            XCTAssertEqual(units(field), head + [81, 121])
            XCTAssertTrue(screen.imeReplaceText(start: at, end: at + 1, text: "R", cursor: 1, session: UInt64(field.session)))
            XCTAssertEqual(units(field), head + [82, 121])
            XCTAssertEqual(typed, [head + [81, 121], head + [82, 121]])
        }
    }
    func testImeRespellingReportsExactUnitsOnce() throws {
        for (old, new) in pairs {
            let (screen, field) = try open(old + "x")
            XCTAssertTrue(screen.imeReplaceText(start: 0, end: old.utf16.count, text: new, cursor: 1, session: UInt64(field.session)))
            tick(screen)
            XCTAssertEqual(units(field), Array((new + "x").utf16))
            XCTAssertEqual(field.edit.caret, new.utf16.count)
            XCTAssertEqual(typed, [Array((new + "x").utf16)])
            XCTAssertEqual(carets, [new.utf16.count])
        }
    }
    func testReportedCaretIsUTF16() throws {
        let (screen, field) = try open("")
        screen.type("👍")
        XCTAssertEqual(field.edit.caret, 2)
        XCTAssertEqual(carets, [2])
        XCTAssertEqual(Array(screen.text("field").utf16), Array("👍".utf16))
    }
    func testIdenticalUnitsRemainANoOp() throws {
        for text in [composed, decomposed] {
            let (screen, field) = try open(text)
            screen.type("x")
            let expected = Array((text + "x").utf16), depth = field.edit.undoDepth, caret = field.edit.caret
            for _ in 0..<3 { put(screen, text + "x", caret: caret) }
            XCTAssertEqual([field.edit.undoDepth, field.edit.caret], [depth, caret])
            _ = screen.imeReplaceText(start: 0, end: text.utf16.count, text: text, cursor: 1, session: UInt64(field.session))
            XCTAssertEqual(units(field), expected)
            XCTAssertEqual(typed, [expected])
        }
    }
}
