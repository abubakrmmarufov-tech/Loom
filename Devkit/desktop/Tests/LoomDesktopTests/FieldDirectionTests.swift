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

        func press(_ name: String, times: Int = 1, shift: Bool = false) -> [Int] {
            (0..<times).map { _ in
                screen.key(name, modifiers: shift ? 1 : 0)
                return caret
            }
        }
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

    private func drive(_ field: String, _ text: String, height: CGFloat = 100, _ work: @escaping (Driver) -> Void) throws {
        let document = try LoomCompiler.compile("""
        state note = "\(text)"
        VStack { \(field).fillWidth() }
        """)
        let size = CGSize(width: Self.width, height: height)
        let image = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        Self.screen = try Screen(document: document, title: "", size: size, state: [:])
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
            field.click(places[4] - 3)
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

    func testShiftExtendsAndAnArrowCollapsesByWhatIsSeen() throws {
        try drive(line, "שלום") { field in
            _ = field.press("home")
            XCTAssertEqual(field.press("left", times: 2, shift: true), [1, 2])
            XCTAssertEqual(field.field.edit.selection, 0..<2)
            XCTAssertEqual(field.press("right", shift: true), [1])
            XCTAssertEqual(field.field.edit.selection, 0..<1)
            field.field.edit.select(1..<3)
            XCTAssertEqual(field.press("left"), [3])
            field.field.edit.select(1..<3)
            XCTAssertEqual(field.press("right"), [1])
            XCTAssertTrue(field.field.edit.selection.isEmpty)
        }
    }

    func testDeletionAndWordMovesStayLogical() throws {
        try drive(line, "שלום עולם") { field in
            _ = field.press("home")
            _ = field.press("left", times: 2)
            _ = field.press("backspace")
            XCTAssertEqual(field.field.edit.text, "שום עולם")
            _ = field.press("delete")
            XCTAssertEqual(field.field.edit.text, "שם עולם")
            field.screen.key("right", modifiers: 4)
            XCTAssertEqual(field.caret, 2)
            field.screen.key("left", modifiers: 4)
            XCTAssertEqual(field.caret, 0)
            XCTAssertEqual(field.press("end"), [7])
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
        }
        try drive("TextField(\"חיפוש\", text: $note)", "") { field in
            XCTAssertEqual(field.layout.caret(0).minX, CGFloat(field.layout.left), accuracy: 0.5)
            XCTAssertEqual(field.press("left") + field.press("right"), [0, 0])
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

    func testArrowsReachBothEndsOfWrappedText() throws {
        let several = "TextField(\"Note\", text: $note).lineLimit(12)"
        let latin = Array(repeating: "wrapped words", count: 9).joined(separator: " ") + "\\n\\nend"
        let hebrew = Array(repeating: "שלום עולם", count: 14).joined(separator: " ") + "\\n\\n12\\nסוף"
        let mixed = "start " + Array(repeating: "שלום one עולם two", count: 8).joined(separator: " ")
        for (text, forward, back) in [(latin, "right", "left"), (hebrew, "left", "right"), (mixed, "right", "left")] {
            try drive(several, text, height: 300) { field in
                let length = field.field.edit.length
                XCTAssertGreaterThan(field.layout.block.lines, 2)
                field.screen.key("home", modifiers: 16)
                XCTAssertEqual(field.caret, 0)
                let there = self.walk(field, forward, limit: length * 2 + 20)
                XCTAssertEqual(field.place.midY, field.rect(length..<length).midY)
                let here = self.walk(field, back, limit: length * 2 + 20)
                XCTAssertEqual(field.caret, 0)
                for (stops, down) in [(there, true), (here, false)] {
                    let turn: CGFloat = (forward == "right") == down ? 1 : -1
                    for (a, b) in zip(stops, stops.dropFirst()) where a.place.minY == b.place.minY {
                        XCTAssertGreaterThan((b.place.minX - a.place.minX) * turn, -0.5)
                    }
                    let lines = stops.map(\.place.minY)
                    XCTAssertEqual(lines, down ? lines.sorted() : lines.sorted(by: >))
                }
                #if os(Windows)
                guard text == latin else { return }
                #endif
                guard text != mixed else { return }
                XCTAssertEqual(there.map(\.offset), Array(0...length))
                XCTAssertEqual(here.map(\.offset), Array((0...length).reversed()))
            }
        }
    }
}
