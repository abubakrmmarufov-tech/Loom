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

    func testTheClearButtonMirrorsBesideTheText() throws {
        let type = Typesetter(palette: try Palette(file: nil, name: "Day"), images: try Images(icons: nil, media: nil)), texts = FieldTexts()
        func layout(_ query: String, rightToLeft: Bool) throws -> FieldLayout {
            let session = LoomLayoutSession(document: try LoomCompiler.compile(Self.bound(query)), measurer: type)
            session.engine.rightToLeft = rightToLeft
            let field = try XCTUnwrap(session.layout(in: size).children.first)
            return FieldLayout(field, type, field: nil, texts: texts)
        }
        let left = try layout("cat", rightToLeft: false), right = try layout("cat", rightToLeft: true)
        XCTAssertEqual(left.clear, CGRect(x: 270, y: 3, width: 24, height: 24))
        XCTAssertEqual(left.area, CGRect(x: 30, y: 0, width: 240, height: 30))
        XCTAssertEqual(right.clear, CGRect(x: 6, y: 3, width: 24, height: 24))
        XCTAssertEqual(right.area, CGRect(x: 30, y: 0, width: 240, height: 30))
        let idle = try layout("", rightToLeft: true)
        XCTAssertNil(idle.clear)
        XCTAssertEqual(idle.area, CGRect(x: 8, y: 0, width: 262, height: 30))
    }
}
