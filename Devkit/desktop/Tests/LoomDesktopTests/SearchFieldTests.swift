@testable import LoomDesktop
import LoomCompiler
import LoomCore
import XCTest

final class SearchFieldTests: XCTestCase {
    private let size = CGSize(width: 300, height: 30), text = CGPoint(x: 100, y: 15), button = CGPoint(x: 282, y: 15)
    private var events: [String] = []

    private func open(_ source: String) throws -> Screen {
        let screen = try Screen(document: LoomCompiler.compile(source), title: "", size: size, state: [:])
        screen.emitted = { name, args in
            self.events.append(([name] + args.map(\.text)).joined(separator: " "))
            return true
        }
        screen.frame(size, scale: 1, time: 0)
        return screen
    }

    private func click(_ screen: Screen, _ down: CGPoint, releasedAt up: CGPoint? = nil) {
        screen.down(down, button: 0, clicks: 1, modifiers: 0)
        screen.up(up ?? down, button: 0, clicks: 1, modifiers: 0)
        screen.frame(size, scale: 1, time: 0)
    }

    private func type(_ screen: Screen, _ text: String) {
        for character in text {
            screen.type(String(character))
            screen.frame(size, scale: 1, time: 0)
        }
    }

    private func value(_ screen: Screen) -> String? {
        events = []
        screen.send("read")
        return events.last
    }

    private static let unbound = """
    VStack { SearchField("Search").onChange { emit("change", newValue) } }
    """

    private static func bound(_ query: String, _ options: String = "", chrome: Bool = true) -> String {
        """
        state query = "\(query)"
        on read() { emit("query", query) }
        VStack { SearchField("Search", text: $query, chrome: \(chrome))\(options) }
        """
    }

    func testSpacesAroundTheQueryStayOutOfTheValue() throws {
        let screen = try open(Self.unbound)
        click(screen, text)
        type(screen, " new york ")
        XCTAssertEqual(events, ["n", "ne", "new", "new y", "new yo", "new yor", "new york"].map { "change " + $0 })
        XCTAssertEqual(screen.accessNodes().first?.value, "new york ")
    }

    func testABoundQueryKeepsTheSpaceBeingTyped() throws {
        let screen = try open(Self.bound(""))
        click(screen, text)
        type(screen, "new ")
        XCTAssertEqual(value(screen), "query new")
        type(screen, "york")
        XCTAssertEqual(value(screen), "query new york")
    }

    func testEscapeClearsTheQueryAndEndsTheSearch() throws {
        let screen = try open(Self.unbound)
        click(screen, text)
        type(screen, "a")
        screen.key("escape", modifiers: 0)
        XCTAssertEqual(events, ["change a", "change "])
        XCTAssertFalse(screen.editing)
        click(screen, text)
        screen.key("escape", modifiers: 0)
        XCTAssertEqual(events, ["change a", "change "])
        XCTAssertFalse(screen.editing)
    }

    func testEscapeKeepsTheTextOfOtherFields() throws {
        let screen = try open("VStack { TextField(\"Name\").onChange { emit(\"change\", newValue) } }")
        click(screen, text)
        type(screen, "a ")
        screen.key("escape", modifiers: 0)
        XCTAssertEqual(events, ["change a", "change a "])
        XCTAssertFalse(screen.editing)
    }

    func testTheClearButtonEmptiesTheQueryThenEndsTheSearch() throws {
        let screen = try open(Self.unbound)
        click(screen, button)
        XCTAssertTrue(screen.editing)
        type(screen, "a")
        click(screen, button, releasedAt: text)
        click(screen, text, releasedAt: button)
        XCTAssertEqual(events, ["change a"])
        click(screen, button)
        XCTAssertEqual(events, ["change a", "change "])
        XCTAssertTrue(screen.editing)
        click(screen, button)
        XCTAssertEqual(events, ["change a", "change "])
        XCTAssertFalse(screen.editing)
    }

    func testTheClearButtonLeavesAnIdleFieldIdle() throws {
        let screen = try open(Self.bound("cat"))
        click(screen, button)
        XCTAssertEqual(value(screen), "query ")
        XCTAssertFalse(screen.editing)
    }

    func testADisabledFieldKeepsItsQuery() throws {
        let screen = try open(Self.bound("cat", ".disabled(true)"))
        click(screen, button)
        XCTAssertEqual(value(screen), "query cat")
    }

    func testTheTrailingPaddingClearsAFieldWithoutChrome() throws {
        let screen = try open(Self.bound("cat", ".padding(trailing: 50)", chrome: false))
        click(screen, CGPoint(x: 260, y: 15))
        XCTAssertEqual(value(screen), "query ")
    }

    private func layout(_ source: String, rightToLeft: Bool = false, focused: Bool = false) throws -> FieldLayout {
        let type = Typesetter(palette: try Palette(file: nil, name: "Day"), images: try Images(icons: nil, media: nil)), texts = FieldTexts()
        let session = LoomLayoutSession(document: try LoomCompiler.compile(source), measurer: type)
        session.engine.rightToLeft = rightToLeft
        let element = try XCTUnwrap(session.layout(in: size).children.first)
        return FieldLayout(element, type, field: focused ? Field(element, texts: texts, session: 1, since: 0) : nil, texts: texts)
    }

    func testTheClearButtonMirrorsBesideTheText() throws {
        let left = try layout(Self.bound("cat")), right = try layout(Self.bound("cat"), rightToLeft: true)
        XCTAssertEqual(left.search?.clear(scale: 1), CGRect(x: 274, y: 7, width: 16, height: 16))
        XCTAssertEqual(left.area, CGRect(x: 38, y: 0, width: 223, height: 30))
        XCTAssertEqual(right.search?.clear(scale: 1), CGRect(x: 10, y: 7, width: 16, height: 16))
        XCTAssertEqual(right.area, CGRect(x: 39, y: 0, width: 223, height: 30))
        XCTAssertNil(try layout(Self.bound("")).search?.clear(scale: 1))
    }

    func testTheClearButtonAnswersAroundItsPicture() throws {
        let left = try XCTUnwrap(layout(Self.bound("cat")).search), right = try XCTUnwrap(layout(Self.bound("cat"), rightToLeft: true).search)
        XCTAssertTrue(left.cancels(at: CGPoint(x: 271, y: 4), scale: 1))
        XCTAssertFalse(left.cancels(at: CGPoint(x: 269, y: 15), scale: 1))
        XCTAssertFalse(left.cancels(at: CGPoint(x: 297, y: 15), scale: 1))
        XCTAssertTrue(right.cancels(at: CGPoint(x: 28, y: 4), scale: 1))
        XCTAssertFalse(right.cancels(at: CGPoint(x: 271, y: 4), scale: 1))
        XCTAssertFalse(try XCTUnwrap(layout(Self.bound("")).search).cancels(at: button, scale: 1))
    }

    func testAnIdlePromptIsCentredUntilTheFieldIsUsed() throws {
        let idle = try layout(Self.bound("")), prompt = try XCTUnwrap(idle.search?.prompt), icon = try XCTUnwrap(idle.search?.icon)
        XCTAssertEqual((icon.minX + prompt.maxX) / 2, 149, accuracy: 1)
        XCTAssertEqual(prompt.minX, icon.minX + 27)
        XCTAssertGreaterThan(icon.minX, 80)
        for used in [try layout(Self.bound(""), focused: true), try layout(Self.bound("cat"))] {
            XCTAssertEqual(used.search?.icon, CGRect(x: 10, y: 5, width: 20, height: 20))
        }
        XCTAssertEqual(try layout(Self.bound(""), focused: true).search?.prompt?.minX, 37)
        XCTAssertNil(try layout(Self.bound("cat")).search?.prompt)
    }

    func testAnIdlePromptMirrors() throws {
        let left = try XCTUnwrap(layout(Self.bound("")).search), right = try XCTUnwrap(layout(Self.bound(""), rightToLeft: true).search)
        XCTAssertEqual(right.icon?.maxX, left.icon.map { 300 - $0.minX })
        XCTAssertEqual(right.prompt?.maxX, left.prompt.map { 300 - $0.minX })
    }

    func testAFocusedLoadingFieldShowsASpinnerInPlaceOfTheClearButton() throws {
        let source = Self.bound("cat", ".loading(true)")
        let focused = try XCTUnwrap(layout(source, focused: true).search), idle = try XCTUnwrap(layout(source).search)
        XCTAssertEqual(focused.spinner, CGRect(x: 274, y: 6, width: 18, height: 18))
        XCTAssertNil(focused.clear(scale: 1))
        XCTAssertNil(idle.spinner)
        XCTAssertNotNil(idle.clear(scale: 1))
        XCTAssertEqual(try layout(source, rightToLeft: true, focused: true).search?.spinner, CGRect(x: 8, y: 6, width: 18, height: 18))
    }

    func testClickingTheSpinnerCancelsTheSearch() throws {
        let screen = try open(Self.bound("cat", ".loading(true)"))
        click(screen, text)
        XCTAssertTrue(screen.editing)
        click(screen, button)
        XCTAssertEqual(value(screen), "query ")
        XCTAssertTrue(screen.editing)
        click(screen, button)
        XCTAssertFalse(screen.editing)
    }

    func testAFieldWithoutChromeKeepsOnlyItsText() throws {
        let source = Self.bound("cat", ".loading(true).padding(leading: 20, trailing: 50)", chrome: false)
        let typed = try layout(source, focused: true), search = try XCTUnwrap(typed.search)
        XCTAssertEqual(typed.area, CGRect(x: 23, y: 0, width: 222, height: 30))
        XCTAssertNil(search.icon)
        XCTAssertNil(search.clear(scale: 1))
        XCTAssertNil(search.spinner)
        XCTAssertTrue(search.cancels(at: CGPoint(x: 251, y: 1), scale: 1))
        XCTAssertFalse(search.cancels(at: CGPoint(x: 249, y: 15), scale: 1))
        XCTAssertNil(try layout(Self.bound("", chrome: false)).search?.prompt)
    }

    func testALeadingBlankOrANewlineIsRefused() throws {
        let screen = try open(Self.unbound)
        click(screen, text)
        type(screen, " ")
        screen.type("\n")
        type(screen, "a")
        screen.type("\n")
        XCTAssertEqual(events, ["change a"])
        XCTAssertEqual(screen.accessNodes().first?.value, "a")
    }

    func testTheInputMethodStaysInPlaceWhileThePromptSlides() throws {
        let screen = try open(Self.bound(""))
        var focused: Field?
        screen.onFieldSync = { field, _ in focused = field }
        click(screen, text)
        let field = try XCTUnwrap(focused)
        screen.edit(0, session: field.session, range: nil, text: "東京", selected: nil)
        screen.edit(1, session: field.session, range: nil, text: "にほん", selected: 1..<1)
        XCTAssertEqual(field.edit.marked, 2..<5)
        var places: [CGRect] = []
        for time in [0, 0.05, 0.1, 0.2, 1] {
            screen.frame(size, scale: 1, time: time)
            places.append(try XCTUnwrap(screen.caret(field.session, field.edit.selection)))
        }
        XCTAssertEqual(places, Array(repeating: places[4], count: 5))
        let slide = SearchSlide.of(try XCTUnwrap(field.element))
        XCTAssertGreaterThan(slide.offset(to: 10, focused: true, still: false, at: 0.05), 1)
        XCTAssertEqual(slide.offset(to: 10, focused: true, still: false, at: 0.2), 0)
    }

    func testThePromptSlidesOnlyWhenTheFocusChanges() {
        let slide = SearchSlide()
        XCTAssertEqual(slide.offset(to: 110, focused: false, still: false, at: 0), 0)
        XCTAssertEqual(slide.offset(to: 90, focused: false, still: false, at: 1), 0)
        XCTAssertEqual(slide.offset(to: 10, focused: true, still: false, at: 2), 80)
        let middle = slide.offset(to: 10, focused: true, still: false, at: 2.1)
        XCTAssertTrue((1..<40).contains(middle))
        XCTAssertEqual(slide.offset(to: 90, focused: false, still: false, at: 2.1), middle - 80, accuracy: 0.0001)
        XCTAssertEqual(slide.offset(to: 90, focused: false, still: false, at: 2.3), 0)
        XCTAssertEqual(slide.offset(to: 10, focused: true, still: true, at: 3), 0)
    }
}
