import XCTest
import LoomCore


final class IndependentPreeditTests: XCTestCase {
    private func editor(_ text: String, limit: Int, at start: Int, to end: Int? = nil) -> LoomFieldEditor {
        var e = LoomFieldEditor(text: text, limit: limit, sessionID: 7)
        e.setSelection(utf16Start: start, utf16End: end ?? start)
        return e
    }
    private func expect(_ e: LoomFieldEditor, _ text: String, _ ends: [Int]? = nil, marked: String? = nil, line: UInt = #line) {
        XCTAssertEqual(Array(e.text.utf16), Array(text.utf16), e.text, line: line)
        XCTAssertEqual(e.markedText.map { Array($0.utf16) }, marked.map { Array($0.utf16) }, "marked text", line: line)
        if let ends { XCTAssertEqual([e.caret, e.anchor], ends, "caret, anchor", line: line) }
    }
    func testChangingDraftsThenDifferentCommitIsOneUndo() {
        for (cursor, caret) in [(1, 2), (0, 1)] {
            var e = editor("ab", limit: 3, at: 1)
            for draft in ["z", "zhong", "zhongguo"] {
                e.setComposingText(draft, newCursorPosition: 1)
                expect(e, "a\(draft)b", marked: draft)
            }
            e.commitText("中国", newCursorPosition: cursor)
            expect(e, "a中b", [caret, caret])
            XCTAssertTrue(e.revert().committed)
            expect(e, "ab", [1, 1])
            XCTAssertFalse(e.revert().committed)
        }
    }
    func testUndoRestoresReplacedSelectionInEitherDirection() {
        for (start, end) in [(3, 1), (1, 3)] {
            var e = editor("abcd", limit: 4, at: start, to: end)
            let original = [e.caret, e.anchor]
            XCTAssertEqual(original.sorted(), [1, 3])
            e.setComposingText("zhongguoren", newCursorPosition: 1)
            e.commitText("中国人", newCursorPosition: 1)
            expect(e, "a中国d", [3, 3])
            XCTAssertTrue(e.revert().committed)
            expect(e, "abcd", original)
            XCTAssertTrue(e.redo().committed)
            expect(e, "a中国d")
        }
    }
    func testFinishMapsEachSelectionEndpointIndependently() {
        let mapped = [0, 1, 2, 3, 3, 3, 4]
        for pair in 0..<49 {
            let start = pair / 7, end = pair % 7
            var e = editor("AZ", limit: 4, at: 1)
            e.setComposingText("wxyz", newCursorPosition: 1)
            e.setSelection(utf16Start: start, utf16End: end)
            let before = [e.caret, e.anchor]
            XCTAssertEqual(before.sorted(), [start, end].sorted())
            expect(e, "AwxyzZ", marked: "wxyz")
            e.finishComposingText()
            expect(e, "AwxZ", before.map { mapped[$0] })
        }
    }
    func testTrimKeepsWholeGraphemesAndUTF16Offsets() {
        let thumb = "\u{1F44D}\u{1F3FD}", kept = "e\u{301}\u{1F1FA}\u{1F1F3}"
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        var e = editor(thumb + "Z", limit: 4, at: 4)
        e.setComposingText(kept + family + "k", newCursorPosition: 1)
        expect(e, thumb + kept + family + "kZ", marked: kept + family + "k")
        XCTAssertEqual([e.utf16Marked?.start, e.utf16Marked?.end], [4, 19])
        e.finishComposingText()
        expect(e, thumb + kept + "Z", [3, 3])
        XCTAssertEqual([e.utf16Selection.start, e.utf16Selection.end], [10, 10])
    }
    func testFlagDraftNeverConsumesAdjacentFlag() {
        let suffix = "\u{1F1F8}\u{1F1E9}", half = "\u{1F1FA}"
        for isCommit in [false, true] {
            var e = editor(suffix, limit: isCommit ? 2 : 1, at: 0)
            e.setComposingText(half, newCursorPosition: 1)
            expect(e, half + suffix, marked: half)
            if isCommit { e.commitText("x", newCursorPosition: 1) } else { e.finishComposingText() }
            expect(e, (isCommit ? "x" : "") + suffix)
        }
    }
    func testCombiningDraftKeepsItsBaseWithinLimit() {
        var e = editor("e", limit: 1, at: 1)
        e.setComposingText("\u{301}x", newCursorPosition: 1)
        expect(e, "e\u{301}x", marked: "\u{301}x")
        e.finishComposingText()
        XCTAssertTrue(["e", "e\u{301}"].contains(e.text), e.text)
        XCTAssertNil(e.markedText)
        XCTAssertEqual([e.caret, e.anchor], [1, 1])
    }
    func testFullyTrimmedDraftAddsNoHistoryEntry() {
        var e = editor("a", limit: 2, at: 1)
        e.commitText("b", newCursorPosition: 1)
        e.setSelection(utf16Start: 1, utf16End: 1)
        for draft in ["n", "nihao", "ni"] { e.setComposingText(draft, newCursorPosition: 1) }
        expect(e, "anib", marked: "ni")
        e.finishComposingText()
        expect(e, "ab", [1, 1])
        XCTAssertTrue(e.revert().committed)
        expect(e, "a")
        XCTAssertFalse(e.revert().committed)
    }
    func testFittingDraftSurvivesAndNoOpFinishKeepsRedo() {
        var e = editor("ab", limit: 3, at: 1)
        for draft in ["zhong", "zhongguo", "z"] { e.setComposingText(draft, newCursorPosition: 1) }
        e.finishComposingText()
        expect(e, "azb", [2, 2])
        XCTAssertTrue(e.revert().committed)
        expect(e, "ab", [1, 1])
        XCTAssertFalse(e.finishComposingText().textChanged)
        XCTAssertTrue(e.redo().committed)
        expect(e, "azb")
    }
    func testStaleEventsAreIgnoredAndEndSessionStaysWithinLimit() {
        var e = editor("ab", limit: 3, at: 1)
        e.setComposingText("zhong", newCursorPosition: 1, session: 7)
        XCTAssertTrue(e.setSelection(utf16Start: 0, utf16End: 0, session: 6).rejected)
        XCTAssertTrue(e.setComposingText("q", newCursorPosition: 1, session: 6).rejected)
        XCTAssertTrue(e.commitText("q", newCursorPosition: 1, session: 6).rejected)
        XCTAssertTrue(e.finishComposingText(session: 6).rejected)
        expect(e, "azhongb", [6, 6], marked: "zhong")
        e.endSession()
        XCTAssertNil(e.markedText)
        XCTAssertLessThanOrEqual(e.text.count, 3)
        XCTAssertTrue(e.text.hasPrefix("a") && e.text.hasSuffix("b"), e.text)
    }
}
