@testable import LoomDesktop
import LoomCompiler
import LoomCore
import XCTest

final class DustTests: XCTestCase {
    func testDustCoversOnlyWhatTheWindowShows() {
        let line = CGRect(x: 10, y: 10, width: 80, height: 16), below = CGRect(x: 10, y: 300, width: 80, height: 16)
        XCTAssertEqual(Dust([line, below], on: Canvas(), in: CGRect(x: 0, y: 0, width: 100, height: 100)).rects, [line.insetBy(dx: 2, dy: 2)])
        var canvas = Canvas()
        canvas.t = Affine.translation(0, 500)
        XCTAssertEqual(Dust([line, below], on: canvas, in: CGRect(x: 0, y: 500, width: 100, height: 100)).rects, [line.insetBy(dx: 2, dy: 2)])
    }

    private let size = CGSize(width: 300, height: 100), middle = CGPoint(x: 150, y: 50)

    private func open(_ span: String, _ events: @escaping (String) -> Void) throws -> Screen {
        let source = """
        VStack {
            Text { \(span) }.font(size: 40).frame(width: 300, height: 100).textAlign(.center)
                .onTextAction { emit("action", phase, id) }.onLink { emit("link", url) }
        }
        """
        let screen = try Screen(document: try LoomCompiler.compile(source), title: "", size: size, state: [:])
        screen.type.rects = { _, _, _ in [CGRect(x: 100, y: -50, width: 100, height: 101)] }
        screen.emitted = { name, arguments in
            events(([name] + arguments.map(\.text)).joined(separator: " "))
            return true
        }
        screen.frame(size, scale: 1, time: 0)
        return screen
    }

    private func click(_ screen: Screen, _ from: CGPoint, to: CGPoint? = nil) {
        screen.down(from, button: 0, clicks: 1, modifiers: 0)
        screen.up(to ?? from, button: 0, clicks: 1, modifiers: 0)
    }

    func testAClickRevealsASpoilerOnce() throws {
        var events: [String] = []
        let screen = try open("Span(\"MMMM\").spoiler()") { events.append($0) }
        let beside = CGPoint(x: 50, y: 50)
        click(screen, beside)
        click(screen, middle, to: beside)
        XCTAssertEqual(events, [])
        click(screen, middle)
        XCTAssertEqual(events, ["action reveal spoiler"])
        screen.frame(size, scale: 1, time: 1)
        click(screen, middle)
        XCTAssertEqual(events, ["action reveal spoiler"])
    }

    func testAHiddenLinkOpensOnlyAfterItIsRevealed() throws {
        var events: [String] = []
        let screen = try open("Span(\"MMMM\").link(\"https://example.com\").spoiler()") { events.append($0) }
        click(screen, middle)
        XCTAssertEqual(events, ["action reveal spoiler"])
        screen.frame(size, scale: 1, time: 1)
        click(screen, middle)
        XCTAssertEqual(events, ["action reveal spoiler", "link https://example.com"])
    }

    func testReplacingTextConcealsTheReturningSpoiler() throws {
        let source = """
        state message = "||MMMM||"
        VStack {
            Text(message).markdown(.rich).font(size: 40).frame(width: 300, height: 100).textAlign(.center)
                .onTextAction { emit("action", phase, id) }
        }
        """
        for (replacement, shown) in [("||NNNN||", [0.0]), ("NNNN", []), ("MMMM", []), ("M||MM||M", [0.0])] {
            let screen = try Screen(document: LoomCompiler.compile(source), title: "", size: size, state: [:])
            screen.type.rects = { _, _, _ in [CGRect(x: 100, y: -50, width: 100, height: 101)] }
            var events: [String] = []
            screen.emitted = { name, arguments in
                events.append(([name] + arguments.map(\.text)).joined(separator: " "))
                return true
            }
            screen.frame(size, scale: 1, time: 0)
            var label: Element?
            screen.change(0) { $0.root.forEachDescendant { if $0.kind == .text { label = $0 } } }
            let text = try XCTUnwrap(label)
            click(screen, middle)
            screen.frame(size, scale: 1, time: 1)
            XCTAssertEqual(screen.type.content(text).marks.first?.shown, 1)

            screen.change(0) { $0.set("message", .string(replacement)) }
            screen.frame(size, scale: 1, time: 2)
            screen.change(0) { $0.root.forEachDescendant { if $0.kind == .text { label = $0 } } }
            XCTAssertTrue(text === label)
            XCTAssertEqual(text.style.rawText, replacement)
            XCTAssertEqual(screen.type.content(text).marks.map(\.shown), shown, replacement)

            screen.change(0) { $0.set("message", .string("||MMMM||")) }
            screen.frame(size, scale: 1, time: 3)
            XCTAssertEqual(screen.type.content(text).marks.first?.shown, 0, replacement)
            click(screen, middle)
            XCTAssertEqual(events, ["action reveal spoiler", "action reveal spoiler"], replacement)
        }
    }

    func testMeasuringTextDoesNotRetireThePaintedSpoiler() throws {
        let source = """
        state message = "||MMMM MMMM MMMM||"
        VStack { Text(message).markdown(.rich) }
        """
        let runtime = LoomRuntime(document: try LoomCompiler.compile(source))
        _ = runtime.flush()
        var element: Element?
        runtime.root.forEachDescendant { if $0.kind == .text { element = $0 } }
        let text = try XCTUnwrap(element)
        let type = try Typesetter(palette: Palette(file: nil, name: "Day"), images: Images(icons: nil, media: nil))
        type.spoilers.reveal(text)
        type.spoilers.time = Spoilers.duration
        XCTAssertEqual(type.content(text, drawing: true).marks.map(\.shown), [1])

        runtime.set("message", .string("||NNNN||"))
        _ = runtime.flush()
        XCTAssertEqual(text.textRuns.string, "NNNN")
        _ = type.measureText(text, maxWidth: 60)
        runtime.set("message", .string("||MMMM MMMM MMMM||"))
        _ = runtime.flush()

        _ = type.measureText(text, maxWidth: 30)
        XCTAssertEqual(type.content(text, drawing: true).marks.map(\.shown), [1])
    }

    func testReplacingAnAttachmentConcealsTheNewImage() throws {
        let source = """
        state asset = "icon.one"
        VStack { Text { Span("MMMM").image(asset).spoiler() } }
        """
        let screen = try Screen(document: LoomCompiler.compile(source), title: "", size: size, state: [:])
        screen.frame(size, scale: 1, time: 0)
        var element: Element?
        screen.change(0) { $0.root.forEachDescendant { if $0.kind == .text { element = $0 } } }
        let text = try XCTUnwrap(element)
        screen.type.spoilers.reveal(text)
        screen.frame(size, scale: 1, time: 1)
        XCTAssertEqual(screen.type.content(text).marks.first?.shown, 1)

        screen.change(0) { $0.set("asset", .string("icon.two")) }
        screen.frame(size, scale: 1, time: 2)
        let mark = try XCTUnwrap(screen.type.content(text).marks.first)
        XCTAssertEqual(mark.image, "icon.two")
        XCTAssertEqual(mark.shown, 0)
    }

    func testHiddenTextHasNoInkUntilItIsRevealed() throws {
        let runtime = LoomRuntime(document: try LoomCompiler.compile("VStack { Text { Span(\"Code \"); Span(\"1234\").background(.red).spoiler() } }"))
        _ = runtime.flush()
        var text: Element?
        runtime.root.forEachDescendant { if $0.kind == .text { text = $0 } }
        let label = try XCTUnwrap(text)
        let type = try Typesetter(palette: Palette(file: nil, name: "Day"), images: Images(icons: nil, media: nil))
        XCTAssertEqual(type.content(label).spans.map(\.ink.a), [1, 0])
        XCTAssertEqual(type.content(label).spans.map(\.background.a), [0, 0])
        type.spoilers.reveal(label)
        type.spoilers.time = Spoilers.duration
        XCTAssertEqual(type.content(label).spans.map(\.ink.a), [1, 1])
        XCTAssertEqual(type.content(label).spans.map(\.background.a), [0, 1])
    }
}
