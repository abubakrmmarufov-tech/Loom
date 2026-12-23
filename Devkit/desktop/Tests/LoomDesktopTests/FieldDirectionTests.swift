@testable import LoomDesktop
import CLoomHost
import LoomCompiler
import LoomCore
import XCTest

final class FieldDirectionTests: XCTestCase {
    private struct Driver {
        let screen: Screen
        let field: Field
        let element: Element

        var caret: Int { field.edit.caret }
        var layout: FieldLayout { FieldLayout(element, screen.type, field: field, texts: FieldTexts()) }
        var place: CGRect { rect(caret..<caret) }

        func rect(_ range: Range<Int>) -> CGRect { screen.caret(field.session, range) ?? .null }

        func click(_ x: CGFloat, _ y: CGFloat? = nil, clicks: Int = 1) {
            let point = CGPoint(x: x, y: y ?? place.midY)
            screen.down(point, button: 0, clicks: clicks, modifiers: 0)
            screen.up(point, button: 0, clicks: clicks, modifiers: 0)
        }

        func press(_ name: String, times: Int = 1, modifiers: UInt32 = 0) -> [Int] {
            (0..<times).map { _ in
                screen.key(name, modifiers: modifiers)
                return caret
            }
        }

        func compose(_ text: String) { screen.edit(1, session: field.session, range: nil, text: text, selected: nil) }

        func commit(_ text: String) { screen.edit(0, session: field.session, range: nil, text: text, selected: nil) }
    }

    private static let width: CGFloat = 300
    private static var screen: Screen?
    private static var height: CGFloat = 0
    private static var work: ((Driver) -> Void)?
    private static var ran = false

    private static func start() {
        guard let screen else { return }
        var focused: Field?
        screen.onFieldSync = { field, _ in focused = field ?? focused }
        let middle = CGPoint(x: width / 2, y: height / 2)
        screen.down(middle, button: 0, clicks: 1, modifiers: 0)
        screen.up(middle, button: 0, clicks: 1, modifiers: 0)
        guard let focused, let element = focused.element else { return }
        ran = true
        work?(Driver(screen: screen, field: focused, element: element))
    }

    private func drive(_ field: String, _ text: String, height: CGFloat = 100, rightToLeft: Bool = false, _ work: @escaping (Driver) -> Void) throws {
        let document = try LoomCompiler.compile("""
        state note = "\(text)"
        on rewrite(v) { note = v }
        VStack { \(field).fillWidth() }
        """)
        let size = CGSize(width: Self.width, height: height)
        let image = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        Self.screen = try Screen(document: document, title: "", size: size, state: [:], rightToLeft: rightToLeft)
        Self.height = height
        Self.work = work
        Self.ran = false
        defer {
            Self.screen = nil
            Self.work = nil
            try? FileManager.default.removeItem(at: image)
        }
        let captured = loom_host_capture(image.path, Float(size.width), Float(size.height), 1, { width, height, scale, time in
            FieldDirectionTests.screen?.frame(CGSize(width: Double(width), height: Double(height)), scale: Double(scale), time: time)
        }, { _, _, _, _, _, _ in }, { _, _, _, _, _ in }, { _, _, _ in }, { _ in
            FieldDirectionTests.start()
            return false
        })
        XCTAssertTrue(captured)
        XCTAssertTrue(Self.ran)
    }

    private let line = "TextField(\"Note\", text: $note)"
    private let several = "TextField(\"Note\", text: $note).lineLimit(12)"

    func testHebrewCaretsClicksAndArrowsStartAtTheRight() throws {
        try drive(line, "שלום") { field in
            let places = (0...4).map { field.rect($0..<$0).minX }
            XCTAssertEqual(places, places.sorted(by: >))
            XCTAssertEqual(Set(places).count, 5)
            XCTAssertEqual(places[4], CGFloat(field.layout.left), accuracy: 1)
            field.click(places[0] + 60)
            XCTAssertEqual(field.caret, 0)
            XCTAssertEqual(field.place.minX, places[0], accuracy: 0.5)
            XCTAssertEqual(field.press("left", times: 5), [1, 2, 3, 4, 4])
            XCTAssertEqual(field.press("right", times: 5), [3, 2, 1, 0, 0])
            XCTAssertGreaterThan(places[4], 1)
            field.click(places[4] - 1)
            XCTAssertEqual(field.caret, 4)
            for offset in 0..<4 {
                let letter = field.rect(offset..<offset + 1)
                field.click(letter.minX + letter.width * 0.8)
                XCTAssertEqual(field.caret, offset)
                field.click(letter.minX + letter.width * 0.2)
                XCTAssertEqual(field.caret, offset + 1)
            }
        }
    }

    func testMarksLeaveCaretsClicksAndArrowsAtTheirLetters() throws {
        var bare: [CGFloat] = []
        try drive(line, "שלום") { field in bare = (0...4).map { field.rect($0..<$0).minX } }
        try drive(line, "שָׁלוֹם") { field in
            let offsets = [0, 3, 4, 6, 7]
            XCTAssertEqual(bare.count, offsets.count)
            for (offset, x) in zip(offsets, bare) {
                XCTAssertEqual(field.rect(offset..<offset).minX, x, accuracy: 0.5)
                for near in [x - 1, x + 1] {
                    field.click(near)
                    XCTAssertEqual(field.caret, offset, "\(near)")
                }
            }
            XCTAssertEqual(field.press("home") + field.press("left", times: 5), [0, 3, 4, 6, 7, 7])
            XCTAssertEqual(field.press("right", times: 5), [6, 4, 3, 0, 0])
        }
    }

    func testShiftExtendsAndAnArrowCollapsesByWhatIsSeen() throws {
        try drive(line, "שלום") { field in
            _ = field.press("home")
            XCTAssertEqual(field.press("left", times: 2, modifiers: 1), [1, 2])
            XCTAssertEqual(field.field.edit.selection, 0..<2)
            XCTAssertEqual(field.press("right", modifiers: 1), [1])
            XCTAssertEqual(field.field.edit.selection, 0..<1)
            field.field.edit.select(1..<3)
            XCTAssertEqual(field.press("left"), [3])
            field.field.edit.select(1..<3)
            XCTAssertEqual(field.press("right"), [1])
            XCTAssertTrue(field.field.edit.selection.isEmpty)
        }
    }

    func testDeletionHomeAndEndStayLogical() throws {
        try drive(line, "שלום עולם") { field in
            _ = field.press("home")
            _ = field.press("left", times: 2)
            _ = field.press("backspace")
            XCTAssertEqual(field.field.edit.text, "שום עולם")
            _ = field.press("delete")
            XCTAssertEqual(field.field.edit.text, "שם עולם")
            XCTAssertEqual(field.press("end"), [7])
            _ = field.press("backspace", modifiers: 4)
            XCTAssertEqual(field.field.edit.text, "שם ")
            XCTAssertEqual(field.press("home"), [0])
            _ = field.press("delete", modifiers: 4)
            XCTAssertEqual(field.field.edit.text, " ")
        }
    }

    func testWordArrowsMoveByWhatIsSeen() throws {
        let cases: [(text: String, away: String, there: [Int], back: String, here: [Int])] = [
            ("שלום עולם", "left", [4, 9, 9], "right", [5, 0, 0]),
            ("שלום, 12", "left", [4, 6, 6], "right", [6, 0, 0]),
            ("abc שלום def", "right", [3, 8, 12, 12], "left", [9, 4, 0, 0]),
            ("abc שלום עולם def", "right", [3, 9, 13, 17, 17], "left", [14, 8, 4, 0, 0]),
            ("abcשלוםdef", "right", [10, 10], "left", [0, 0]),
            ("שלום\\nעולם", "left", [4, 9, 9], "right", [5, 0, 0]),
            ("abc\\nשלום", "right", [3, 4, 4], "left", [8, 0, 0]),
            ("abcd efgh, ij", "right", [4, 9, 13, 13], "left", [11, 5, 0, 0]),
        ]
        for modifiers: UInt32 in [4, 18] {
            for (text, away, there, back, here) in cases {
                try drive(several, text) { field in
                    field.screen.key("home", modifiers: 16)
                    XCTAssertEqual(field.press(away, times: there.count, modifiers: modifiers), there, "\(away) in \(text)")
                    XCTAssertEqual(field.press(back, times: here.count, modifiers: modifiers), here, "\(back) in \(text)")
                }
            }
        }
    }

    func testShiftExtendsByWordsAndToTheLineEdges() throws {
        try drive(line, "שלום עולם") { field in
            _ = field.press("home")
            XCTAssertEqual(field.press("left", modifiers: 5), [4])
            XCTAssertEqual(field.field.edit.selection, 0..<4)
            XCTAssertEqual(field.press("left", modifiers: 19), [9])
            XCTAssertEqual(field.field.edit.selection, 0..<9)
            XCTAssertEqual(field.press("right", modifiers: 5), [5])
            XCTAssertEqual(field.field.edit.selection, 0..<5)
            XCTAssertEqual(field.press("left", modifiers: 25), [9])
            XCTAssertEqual(field.field.edit.selection, 0..<9)
            XCTAssertEqual(field.press("right", modifiers: 24), [0])
            XCTAssertEqual(field.press("left", modifiers: 24), [9])
        }
        try drive(line, "abc שלום def") { field in
            _ = field.press("home")
            XCTAssertEqual(field.press("right", times: 2, modifiers: 5), [3, 8])
            XCTAssertEqual(field.field.edit.selection, 0..<8)
            XCTAssertEqual(field.press("right", modifiers: 24), [12])
            XCTAssertEqual(field.press("left", modifiers: 24), [0])
        }
    }

    func testArrowsCrossAMixedLineInTheOrderItIsSeen() throws {
        try drive(line, "abcשלוםdef") { field in
            _ = field.press("home")
            var places = [field.place.minX]
            let right = (0..<10).map { _ -> Int in
                defer { places.append(field.place.minX) }
                return field.press("right")[0]
            }
            XCTAssertEqual(right, [1, 2, 3, 6, 5, 4, 3, 8, 9, 10])
            XCTAssertTrue(zip(places, places.dropFirst()).allSatisfy { $0 < $1 }, "\(places)")
            var back = [field.place.minX]
            let left = (0..<10).map { _ -> Int in
                defer { back.append(field.place.minX) }
                return field.press("left")[0]
            }
            XCTAssertEqual(left, [9, 8, 7, 4, 5, 6, 7, 2, 1, 0])
            for (there, here) in zip(places, back.reversed()) { XCTAssertEqual(there, here, accuracy: 0.5) }
        }
    }

    func testADroppedPreeditReturnsToItsSideOfASeam() throws {
        for drop in ["commit", "escape", "backspace"] {
            try drive(line, "abcשלוםdef") { field in
                field.field.edit.place(5)
                XCTAssertEqual(field.press("right", times: 2), [4, 3], drop)
                let place = field.place
                XCTAssertGreaterThan(place.minX, field.rect(4..<4).minX, drop)
                for _ in 0..<2 {
                    field.compose("に")
                    field.compose("にほ")
                    XCTAssertEqual(field.field.edit.text, "abcにほשלוםdef", drop)
                    if drop == "commit" { field.commit("") } else { _ = field.press(drop) }
                    XCTAssertEqual(field.field.edit.text, "abcשלוםdef", drop)
                    XCTAssertEqual(field.caret, 3, drop)
                    XCTAssertEqual(field.place, place, drop)
                }
                XCTAssertEqual(field.press("right"), [8], drop)
            }
        }
    }

    func testUndoReturnsToItsSideOfASeam() throws {
        let ways: [(name: String, leave: (Driver) -> Void)] = [
            ("a typed letter", { field in
                field.screen.type("X")
                _ = field.press("z")
            }),
            ("a typed letter after redo", { field in
                field.screen.type("X")
                _ = field.press("z")
                _ = field.press("z", modifiers: 1)
                _ = field.press("z")
            }),
            ("a letter typed over an erased one", { field in
                field.screen.type("X")
                _ = field.press("backspace")
                field.screen.type("Y")
                _ = field.press("z", times: 3)
            }),
            ("a preedit", { field in
                field.compose("に")
                _ = field.press("z")
            }),
            ("a dropped preedit", { field in
                field.compose("に")
                field.commit("")
                _ = field.press("z")
            }),
            ("a committed preedit", { field in
                field.compose("に")
                field.commit("日")
                _ = field.press("z")
            }),
        ]
        for (name, leave) in ways {
            for modifiers: UInt32 in [0, 1] {
                try drive(line, "abcשלוםdef") { field in
                    field.field.edit.place(5)
                    XCTAssertEqual(field.press("right", times: 2, modifiers: modifiers), [4, 3], name)
                    let anchor = field.field.edit.anchor, place = field.place
                    XCTAssertEqual(anchor, modifiers == 0 ? 3 : 5, name)
                    XCTAssertGreaterThan(place.minX, field.rect(4..<4).minX, name)
                    leave(field)
                    XCTAssertEqual(field.field.edit.text, "abcשלוםdef", name)
                    XCTAssertEqual(field.field.edit.anchor, anchor, name)
                    XCTAssertEqual(field.caret, 3, name)
                    XCTAssertEqual(field.place, place, name)
                    XCTAssertEqual(field.press("right", modifiers: modifiers), [8], name)
                    XCTAssertEqual(field.field.edit.anchor, modifiers == 0 ? 8 : 5, name)
                }
            }
        }
    }

    func testRedoReturnsToItsSideOfASeam() throws {
        try drive(line, "abcשלוםdef") { field in
            field.field.edit.place(3)
            field.screen.type("X")
            field.field.edit.place(6)
            XCTAssertEqual(field.press("right", times: 2), [5, 4])
            let place = field.place
            XCTAssertGreaterThan(place.minX, field.rect(5..<5).minX)
            XCTAssertEqual(field.press("z") + field.press("home"), [3, 0])
            XCTAssertEqual(field.press("z", modifiers: 1), [4])
            XCTAssertEqual(field.field.edit.text, "abcXשלוםdef")
            XCTAssertEqual(field.place, place)
            XCTAssertEqual(field.press("right"), [9])
        }
    }

    func testRepeatedStatesKeepTheirOwnSidesOfASeam() throws {
        let text = "abcשלוםdef", typed = "abcXשלוםdef"
        try drive(line, text) { field in
            func visit(_ steps: Int, modifiers: UInt32 = 0) -> [String] {
                (0..<steps).map { _ in
                    _ = field.press("z", modifiers: modifiers)
                    guard field.field.edit.text == text else { return field.field.edit.text }
                    XCTAssertEqual(field.field.edit.selection, 3..<3)
                    return field.place.minX > field.rect(4..<4).minX ? "far" : "near"
                }
            }
            func rewrite() {
                field.screen.type("X")
                XCTAssertEqual(field.press("backspace"), [3])
            }
            field.field.edit.place(3)
            rewrite()
            field.field.edit.place(5)
            XCTAssertEqual(field.press("right", times: 2), [4, 3])
            rewrite()
            field.screen.type("Y")
            XCTAssertEqual(visit(5), ["near", typed, "far", typed, "near"])
            XCTAssertEqual(visit(5, modifiers: 1), [typed, "far", typed, "near", "abcYשלוםdef"])
            XCTAssertEqual(visit(3), ["near", typed, "far"])
            XCTAssertEqual(field.press("right"), [8])
        }
    }

    func testOnlyARestoredStateReturnsToItsSideOfASeam() throws {
        let text = "abcשלוםdef"
        let ways: [(name: String, leave: (Driver) -> Void)] = [
            ("typed back", { field in
                field.screen.type("X")
                _ = field.press("backspace")
            }),
            ("reached again from the other side", { field in
                field.screen.type("X")
                _ = field.press("z")
                XCTAssertEqual(field.press("home") + field.press("right", times: 3), [0, 1, 2, 3])
                field.screen.type("X")
                _ = field.press("z")
            }),
            ("rewritten by the document", { field in
                field.screen.type("X")
                XCTAssertEqual(field.field.edit.text, "abcXשלוםdef")
                XCTAssertTrue(field.screen.send("rewrite", [.string(text)]))
                XCTAssertEqual(field.press("home"), [0])
                XCTAssertEqual(field.field.edit.text, text)
                field.field.edit.place(3)
                _ = field.press("z")
            }),
        ]
        for (name, leave) in ways {
            try drive(line, text) { field in
                field.field.edit.place(5)
                XCTAssertEqual(field.press("right", times: 2), [4, 3], name)
                leave(field)
                XCTAssertEqual(field.field.edit.text, text, name)
                XCTAssertEqual(field.caret, 3, name)
                XCTAssertLessThan(field.place.minX, field.rect(4..<4).minX, name)
                XCTAssertEqual(field.press("right"), [6], name)
            }
        }
    }

    func testAMixedSelectionIsPaintedInPartsAndClicksStayAtTheirSeam() throws {
        try drive(line, "abcשלוםdef") { field in
            let hebrew = field.rect(3..<7), latin = field.rect(0..<3)
            field.field.edit.select(1..<5)
            let parts = field.layout.rects(1..<5)
            XCTAssertEqual(parts.count, 2)
            XCTAssertEqual(parts[0].maxX, latin.maxX, accuracy: 0.5)
            XCTAssertEqual(parts[1].maxX, hebrew.maxX, accuracy: 0.5)
            XCTAssertGreaterThan(parts[1].minX, parts[0].maxX + 1)
            XCTAssertEqual(field.layout.rects(0..<10).count, 1)
            for (x, offset) in [(hebrew.minX - 1, 3), (hebrew.minX + 1, 7), (hebrew.maxX - 1, 3), (hebrew.maxX + 1, 7)] {
                field.click(x)
                XCTAssertEqual(field.caret, offset)
                XCTAssertEqual(field.place.minX, x, accuracy: 1.5)
            }
            field.click(hebrew.minX + 1)
            field.screen.type("ש")
            XCTAssertEqual(field.field.edit.text, "abcשלוםשdef")
        }
    }

    func testBothHalvesOfALetterSelectItsWord() throws {
        try drive(line, "one שלום two") { field in
            for offset in [0, 2, 4, 5, 7, 9, 11] {
                let letter = field.rect(offset..<offset + 1), word = offset < 3 ? "one" : offset < 8 ? "שלום" : "two"
                for part in [0.25, 0.75] {
                    field.click(letter.minX + letter.width * part, clicks: 2)
                    XCTAssertEqual(field.field.edit.selected, word, "\(offset) \(part)")
                }
            }
        }
    }

    func testMarkedHebrewKeepsItsCaretAtTheLeft() throws {
        try drive(line, "abc") { field in
            field.screen.edit(1, session: field.field.session, range: nil, text: "של", selected: 2..<2)
            XCTAssertEqual(field.field.edit.text, "abcשל")
            let marked = field.rect(3..<5)
            XCTAssertEqual(field.layout.rects(3..<5).count, 1)
            XCTAssertEqual(field.place.minX, marked.minX, accuracy: 0.5)
            XCTAssertEqual(field.rect(4..<4).minX, field.rect(4..<5).maxX, accuracy: 0.5)
        }
    }

    func testHiddenTextAndAnEmptyFieldReadFromTheLeft() throws {
        try drive("TextField(\"Password\", text: $note).secure()", "שלום") { field in
            let places = (0...4).map { field.rect($0..<$0).minX }
            XCTAssertEqual(places, places.sorted())
            field.click(places[4] + 60)
            XCTAssertEqual(field.caret, 4)
            XCTAssertEqual(field.press("left", times: 2), [3, 2])
            XCTAssertEqual(field.press("right", times: 3), [3, 4, 4])
            XCTAssertEqual(field.press("left", modifiers: 4) + field.press("right", modifiers: 4), [0, 4])
        }
        try drive("CodeField(count: 4, code: $note)", "1234") { field in
            XCTAssertEqual(field.caret, 1)
            let cells = (0..<4).map { field.rect($0..<$0) }
            for (cell, frame) in cells.enumerated() {
                field.click(frame.midX)
                XCTAssertEqual(field.caret, cell)
                XCTAssertEqual(field.place, frame)
            }
            XCTAssertEqual(field.press("left", times: 4), [2, 1, 0, 0])
            XCTAssertEqual(field.press("right", times: 5), [1, 2, 3, 4, 4])
            XCTAssertEqual(field.place, cells[3])
            XCTAssertEqual(field.press("left"), [2])
            XCTAssertEqual(field.press("left", modifiers: 4) + field.press("right", modifiers: 4), [1, 2])
            XCTAssertEqual(field.press("home") + field.press("end"), [0, 4])
        }
        try drive("TextField(\"חיפוש\", text: $note)", "") { field in
            XCTAssertEqual(field.layout.caret(0).minX, CGFloat(field.layout.left), accuracy: 0.5)
            XCTAssertEqual(field.press("left") + field.press("right"), [0, 0])
        }
    }

    func testASearchFieldKeepsItsCaretsBesideTheClearButton() throws {
        for (query, back) in [("שלום", "left"), ("cat", "right")] {
            for rightToLeft in [false, true] {
                try drive("SearchField(\"Search\", text: $note)", query, rightToLeft: rightToLeft) { field in
                    let layout = field.layout, length = field.field.edit.length
                    let edge = rightToLeft ? layout.area.maxX - 1 : layout.area.minX
                    let first = layout.caret(0).minX, last = layout.caret(length).minX, clear = layout.search?.clear(scale: 1)
                    XCTAssertEqual(clear?.minX, rightToLeft ? 10 : 274)
                    XCTAssertEqual(first > last, back == "left")
                    XCTAssertEqual(rightToLeft ? max(first, last) : min(first, last), edge, accuracy: 1.5)
                    XCTAssertEqual(field.press("home") + field.press(back), [0, 1])
                    field.click(clear?.midX ?? -1)
                    XCTAssertEqual(field.field.edit.text, "")
                    XCTAssertEqual(field.layout.caret(0).minX, edge, accuracy: 1.5)
                }
            }
        }
    }

    func testArrowsFinishAcrossParagraphsThatReadOppositeWays() throws {
        let cases: [(text: String, away: String, there: [Int], back: String, here: [Int])] = [
            ("abc\\nשלום", "right", [1, 2, 3, 8, 7, 6, 5, 4, 4], "left", [5, 6, 7, 8, 3, 2, 1, 0, 0]),
            ("שלום\\nabc", "left", [1, 2, 3, 4, 8, 7, 6, 5, 5], "right", [6, 7, 8, 4, 3, 2, 1, 0, 0]),
            ("abc\\nשלום\\ndef", "right", [1, 2, 3, 8, 7, 6, 5, 4, 9, 10, 11, 12, 12], "left", [11, 10, 9, 4, 5, 6, 7, 8, 3, 2, 1, 0, 0]),
        ]
        for (text, away, there, back, here) in cases {
            try drive(several, text) { field in
                field.screen.key("home", modifiers: 16)
                XCTAssertEqual(field.press(away, times: there.count), there, "\(away) in \(text)")
                XCTAssertEqual(field.press(back, times: here.count), here, "\(back) in \(text)")
                field.field.edit.select(1..<field.field.edit.length - 1)
                XCTAssertEqual(field.press(away), [field.field.edit.length - 1], "\(away) in \(text)")
                field.field.edit.select(1..<field.field.edit.length - 1)
                XCTAssertEqual(field.press(back), [1], "\(back) in \(text)")
            }
        }
    }

    func testWrappedRightToLeftLinesStayInsideTheirWidth() throws {
        for words in ["שלום עולם טוב מאוד", "مرحبا يا صديقي العزيز"] {
            let text = Array(repeating: words, count: 8).joined(separator: " ")
            try drive(several, text, height: 300) { field in
                let edit = field.field.edit, block = field.layout.block, area = field.layout.area, left = CGFloat(field.layout.left)
                XCTAssertGreaterThan(block.lines, 2)
                for line in 0..<block.lines - 1 {
                    let start = edit.offset(byte: block.start(line)), end = edit.offset(byte: block.end(line)), width = CGFloat(block.widths[line])
                    field.field.edit.place(0)
                    XCTAssertEqual(field.layout.caret(start).minX, min(left + width, area.maxX - 1), accuracy: 0.5, "\(words) line \(line)")
                    let parts = field.layout.rects(start..<end)
                    XCTAssertEqual(parts.count, 1, "\(words) line \(line)")
                    XCTAssertEqual(parts[0].minX, left, accuracy: 0.5, "\(words) line \(line)")
                    XCTAssertEqual(parts[0].maxX, left + width, accuracy: 0.5, "\(words) line \(line)")
                    let first = field.rect(start..<start)
                    field.click(first.minX - width + 1, first.midY)
                    XCTAssertEqual(field.caret, end - 1, "\(words) line \(line)")
                    XCTAssertEqual(field.press("left"), [end], "\(words) line \(line)")
                    XCTAssertGreaterThan(field.place.midY, first.midY + 1, "\(words) line \(line)")
                    XCTAssertEqual(field.press("right"), [end - 1], "\(words) line \(line)")
                    XCTAssertEqual(field.place.midY, first.midY, accuracy: 0.5, "\(words) line \(line)")
                    XCTAssertEqual(field.press("right", modifiers: 24) + field.press("left", modifiers: 24), [start, end], "\(words) line \(line)")
                    XCTAssertEqual(field.press("end"), [end], "\(words) line \(line)")
                    let ending = field.layout.caret(end)
                    XCTAssertEqual(field.place.midY, first.midY, accuracy: 0.5, "\(words) line \(line)")
                    XCTAssertGreaterThanOrEqual(ending.minX, area.minX, "\(words) line \(line)")
                    XCTAssertLessThan(ending.minX, area.maxX, "\(words) line \(line)")
                }
            }
        }
    }

    func testACaretAfterATrailingSpaceStaysInsideTheField() throws {
        for kind in [line, several, "SearchField(\"Search\", text: $note)"] {
            try drive(kind, "שלום ") { field in
                XCTAssertEqual(field.press("end"), [5], kind)
                let caret = field.layout.caret(5), area = field.layout.area
                XCTAssertGreaterThanOrEqual(caret.minX, area.minX, kind)
                XCTAssertLessThan(caret.maxX, area.maxX, kind)
                field.screen.type("ם")
                XCTAssertEqual(field.field.edit.text, "שלום ם", kind)
                XCTAssertEqual(field.layout.caret(6).minX, CGFloat(field.layout.left), accuracy: 1, kind)
            }
        }
    }

    private func walk(_ field: Driver, _ name: String, limit: Int) -> [(offset: Int, place: CGRect)] {
        var stops = [(offset: field.caret, place: field.place)]
        while stops.count <= limit {
            let offset = field.press(name)[0], place = field.place, last = stops[stops.count - 1]
            if offset == last.offset, place == last.place { return stops }
            stops.append((offset, place))
        }
        XCTFail("\(name) never reaches an end")
        return stops
    }

    func testSpacesAfterHebrewStayAtTheEndOfItsLine() throws {
        let cases: [(text: String, left: [Int], right: [Int], wordsLeft: [Int], wordsRight: [Int])] = [
            ("שלום ", [1, 2, 3, 4, 5, 5], [4, 3, 2, 1, 0, 0], [4, 5, 5], [0, 0]),
            ("שלום   ", [1, 2, 3, 4, 5, 6, 7, 7], [6, 5, 4, 3, 2, 1, 0, 0], [4, 7, 7], [0, 0]),
            ("שלום  עולם ", [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 11], [10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0, 0], [4, 10, 11, 11], [6, 0, 0]),
            ("שלום 12 ", [1, 2, 3, 4, 5, 6, 5, 8, 8], [7, 6, 7, 4, 3, 2, 1, 0, 0], [4, 7, 8, 8], [5, 0, 0]),
        ]
        for kind in [line, several] {
            for (text, left, right, wordsLeft, wordsRight) in cases {
                try drive(kind, text) { field in
                    let length = field.field.edit.length
                    XCTAssertEqual(field.press("home") + field.press("right"), [0, 0], text)
                    XCTAssertEqual(field.press("left", times: left.count), left, text)
                    XCTAssertEqual(field.press("right", times: right.count), right, text)
                    for modifiers: UInt32 in [4, 18] {
                        XCTAssertEqual(field.press("right", modifiers: modifiers), [0], text)
                        XCTAssertEqual(field.press("left", times: wordsLeft.count, modifiers: modifiers), wordsLeft, text)
                        XCTAssertEqual(field.press("right", times: wordsRight.count, modifiers: modifiers), wordsRight, text)
                    }
                    XCTAssertEqual(field.press("left", modifiers: 24) + field.press("right", modifiers: 24), [length, 0], text)
                    for start in [0, 1, length - 1] {
                        for (name, end) in [("left", length), ("right", start)] {
                            field.field.edit.select(start..<length)
                            XCTAssertEqual(field.press(name), [end], "\(text) \(start) \(name)")
                            XCTAssertTrue(field.field.edit.selection.isEmpty, "\(text) \(start) \(name)")
                        }
                    }
                    XCTAssertEqual(field.press("home") + field.press("right", modifiers: 1), [0, 0], text)
                    XCTAssertTrue(field.field.edit.selection.isEmpty, text)
                    field.screen.type("א")
                    XCTAssertEqual(field.field.edit.text, "א" + text)
                }
            }
        }
    }

    func testArrowsWalkEveryLineThatEndsInASpaceInTheOrderItIsPainted() throws {
        for text in ["שלום ", "שלום 12 ", "abc שלום ", "  שלום ", "שלום! ", "(שלום) ", "שלום one ", "שלום one עולם ", "one "] {
            try drive(line, text) { field in
                let length = field.field.edit.length, limit = length * 2 + 20
                _ = field.press("home")
                _ = self.walk(field, "right", limit: limit)
                let there = self.walk(field, "left", limit: limit), here = self.walk(field, "right", limit: limit)
                XCTAssertEqual(there.count, length + 1, text)
                XCTAssertEqual(here.count, length + 1, text)
                XCTAssertEqual(Set((there + here).map { $0.offset }), Set(0...length), text)
                for (a, b) in zip(there, there.dropFirst()) { XCTAssertLessThan(b.place.minX, a.place.minX + 0.5, text) }
                for (a, b) in zip(there, here.reversed()) { XCTAssertEqual(a.place.minX, b.place.minX, accuracy: 0.5, text) }
            }
        }
    }

    func testArrowsReachBothEndsOfWrappedText() throws {
        let latin = Array(repeating: "wrapped words", count: 9).joined(separator: " ")
        let hebrew = Array(repeating: "שלום עולם", count: 14).joined(separator: " ")
        let mixed = "start " + Array(repeating: "שלום one עולם two", count: 8).joined(separator: " ")
        let numbered: [Int] = Array(0...140) + [143, 142, 141] + Array(144...147)
        let opposite: [Int] = Array(0...139) + [143, 142, 141, 140]
        let cases: [(text: String, forward: String, back: String, order: [Int]?)] = [
            ("\(latin)\\n\\nend", "right", "left", Array(0...130)),
            ("\(hebrew)\\n\\nסוף", "left", "right", Array(0...144)),
            ("\(hebrew)\\n\\n12\\nסוף", "left", "right", numbered),
            ("\(hebrew)\\nend", "left", "right", opposite),
            ("\(mixed)\\n\\n12", "right", "left", nil),
        ]
        for (text, forward, back, order) in cases {
            try drive(several, text, height: 300) { field in
                let length = field.field.edit.length
                XCTAssertGreaterThan(field.layout.block.lines, 2)
                field.screen.key("home", modifiers: 16)
                XCTAssertEqual(field.caret, 0)
                let there = self.walk(field, forward, limit: length * 2 + 20)
                XCTAssertEqual(field.place.midY, field.rect(length..<length).midY)
                let here = self.walk(field, back, limit: length * 2 + 20)
                XCTAssertEqual(field.place.midY, field.rect(0..<0).midY)
                for (stops, down) in [(there, true), (here, false)] {
                    let turn: CGFloat = (forward == "right") == down ? 1 : -1
                    for (a, b) in zip(stops, stops.dropFirst()) where a.place.minY == b.place.minY {
                        XCTAssertGreaterThan((b.place.minX - a.place.minX) * turn, -0.5)
                    }
                    let lines = stops.map { $0.place.minY }
                    XCTAssertEqual(lines, down ? lines.sorted() : lines.sorted(by: >))
                }
                XCTAssertEqual(field.caret, 0)
                guard let order else { return }
                XCTAssertEqual(there.map { $0.offset }, order)
                XCTAssertEqual(here.map { $0.offset }, order.reversed())
            }
        }
    }
}
