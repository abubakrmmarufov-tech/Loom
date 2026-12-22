import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable @_spi(LoomTools) import LoomUI

private final class FlippedContainer: NSView {
    override var isFlipped: Bool { true }
}

final class PointerCensusTests: XCTestCase {
    static let behaviors = [
        "1. A pointer move over a document with no hover, cursor, link or selectable text looks nothing up, and the lookups come back as soon as an update adds such a view",
        "2. The same move delivered twice (the view's own tracking area and a host that forwards it) is handled once, and again after the document changed under a resting pointer",
        "3. Restyling a view that is already shown adds or drops its lookups, and a lookup stays while any view still needs it",
    ]

    private var windows: [NSWindow] = []

    override class func setUp() {
        super.setUp()
        LoomCompilation.useInProcessCompiler()
    }

    override func tearDown() {
        windows.forEach { $0.contentView = nil; $0.close() }
        windows = []
        super.tearDown()
    }

    private func makeView(_ source: String) throws -> LoomView {
        let frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let container = FlippedContainer(frame: frame)
        let view = LoomView(document: try Document(data: LoomCompiler.compile(source).encoded()), frame: container.bounds, trust: .app)
        container.addSubview(view)
        window.contentView = container
        windows.append(window)
        view.updateNow()
        CATransaction.flush()
        return view
    }

    private func move(_ view: LoomView, _ p: CGPoint, timestamp: TimeInterval) throws -> NSEvent {
        let window = try XCTUnwrap(view.window)
        return try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: view.convert(p, to: nil), modifierFlags: [],
            timestamp: timestamp, windowNumber: window.windowNumber, context: nil, eventNumber: 7, clickCount: 0, pressure: 0))
    }

    private func int(_ view: LoomView, _ name: String) -> Int { view.runtime.value(of: name)?.asInt ?? -1 }

    func testLookupsFollowWhatTheDocumentHolds() throws {
        let view = try makeView("""
        state extras = false
        ZStack(alignment: .topLeading) {
            Rect().frame(width: 300, height: 200).background("#ffffff")
            Text("plain").margin(leading: 10, top: 10)
            if extras {
                Rect().frame(width: 80, height: 40).background("#ff0000").cursor("pointingHand").hoverColor("#00ff00").margin(leading: 100, top: 100)
                Text("pick me").selectable().margin(leading: 10, top: 150)
            }
        }.fillWidth().fillHeight()
        """)
        XCTAssertEqual(view.pointerCensus, [], Self.behaviors[0])
        XCTAssertNil(view.elementCursor(at: CGPoint(x: 120, y: 110)), Self.behaviors[0])
        view.runtime.set("extras", .bool(true))
        view.updateNow()
        XCTAssertEqual(view.pointerCensus, [.cursor, .hoverColor, .selectableText], Self.behaviors[0])
        XCTAssertEqual(view.elementCursor(at: CGPoint(x: 120, y: 110)), .pointingHand, Self.behaviors[0])
        XCTAssertNil(view.elementCursor(at: CGPoint(x: 20, y: 20)), Self.behaviors[0])
        view.runtime.set("extras", .bool(false))
        view.updateNow()
        XCTAssertEqual(view.pointerCensus, [], Self.behaviors[0])
        XCTAssertNil(view.elementCursor(at: CGPoint(x: 120, y: 110)), Self.behaviors[0])
    }

    func testPointerAndBusyChecksFollowRealizedRows() throws {
        let view = try makeView("""
        ScrollView {
            List(spacing: 0) {
                for i in range(500) {
                    if i == 400 {
                        Text("Pending").frame(height: 40).cursor("pointingHand").busy(true)
                    } else {
                        Rect().frame(height: 40)
                    }
                }
            }
        }
        """)
        let scroll = try XCTUnwrap(view.firstScroll())
        let list = try XCTUnwrap(view.runtime.lazyForEaches.first)
        XCTAssertNil(list.lazyRows?[400])
        XCTAssertEqual(view.pointerCensus, [])
        XCTAssertFalse(view.hasBusyElement)

        view.scroll(scroll, toOffset: 400 * 40, animated: false)
        view.updateNow()
        let row = try XCTUnwrap(list.lazyRows?[400])
        XCTAssertTrue(list.children.contains { $0 === row })
        XCTAssertEqual(view.pointerCensus, [.cursor])
        XCTAssertTrue(view.hasBusyElement)

        view.scroll(scroll, toOffset: 0, animated: false)
        view.runtime.unrealize(list, row: 400)
        view.updateNow()
        XCTAssertNil(list.lazyRows?[400])
        XCTAssertEqual(view.pointerCensus, [])
        XCTAssertFalse(view.hasBusyElement)
    }

    func testEveryBehaviorIsFoundBesideBranchesThatCannotHoldIt() throws {
        let view = try makeView("""
        state shown = ""
        state names = ["a", "b"]
        state tint = ""
        component Row(name) {
            HStack {
                Text(name)
                if shown == "cursor" { Rect().frame(width: 10, height: 10).cursor("pointingHand") }
                if shown == "hover" { Rect().frame(width: 10, height: 10).hoverColor(tint) }
            }
        }
        VStack(spacing: 0) {
            Text("plain")
            for n in names key n { Row(name: n) }
            VStack(spacing: 0) {
                if shown == "markdown" { Text("**bold**").markdown() }
                if shown == "spans" { Text(spans: [["text": "span"]]) }
                if shown == "selectable" { Text("pick").selectable() }
                if shown == "action" { Text("act").onTextAction { shown = "" } }
                if shown == "slider" { StepSlider(value: 0, steps: ["a", "b"]) }
            }
        }
        """)
        view.runtime.set("tint", .string("#00ff00"))
        let expected: [(String, PointerCensus)] = [
            ("cursor", .cursor), ("hover", .hoverColor), ("markdown", .markupText), ("spans", .markupText), ("selectable", .selectableText), ("action", .textActions), ("slider", .cursor), ("", []),
        ]
        for (shown, census) in expected {
            view.runtime.set("shown", .string(shown))
            view.updateNow()
            XCTAssertEqual(view.pointerCensus, census, shown)
        }
        view.runtime.set("names", .list([]))
        view.runtime.set("shown", .string("cursor"))
        view.updateNow()
        XCTAssertEqual(view.pointerCensus, [])
        view.runtime.set("names", .list([.string("c")]))
        view.updateNow()
        XCTAssertEqual(view.pointerCensus, [.cursor])
    }

    func testARepeatedMoveIsHandledOnceUntilTheDocumentChanges() throws {
        let view = try makeView("""
        state enters = 0
        state target = false
        ZStack(alignment: .topLeading) {
            Rect().frame(width: 300, height: 200).background("#ffffff")
            if target {
                Rect().frame(width: 100, height: 100).background("#ff0000").onHover { if hovering { enters += 1 } }
            }
        }.fillWidth().fillHeight()
        """)
        let point = CGPoint(x: 50, y: 50)
        let first = try move(view, point, timestamp: 100)
        view.mouseMoved(with: first)
        view.mouseMoved(with: first)
        XCTAssertEqual(int(view, "enters"), 0, Self.behaviors[1])
        view.runtime.set("target", .bool(true))
        view.updateNow()
        view.mouseMoved(with: try move(view, point, timestamp: 100))
        XCTAssertEqual(int(view, "enters"), 1, Self.behaviors[1])
        view.mouseMoved(with: try move(view, point, timestamp: 100))
        XCTAssertEqual(int(view, "enters"), 1, Self.behaviors[1])
        view.mouseMoved(with: try move(view, CGPoint(x: 200, y: 150), timestamp: 101))
        view.mouseMoved(with: try move(view, point, timestamp: 102))
        XCTAssertEqual(int(view, "enters"), 2, Self.behaviors[1])
    }

    func testRestylesKeepTheCensusWhileAnyViewNeedsALookup() throws {
        let view = try makeView("""
        state hovers = 0
        state pointer = false
        state rich = false
        state pick = false
        state act = false
        VStack(alignment: .leading) {
            Rect().frame(width: 20, height: 20).hoverColor(hovers > 0 ? "#00ff00" : "none")
            Rect().frame(width: 20, height: 20).hoverColor(hovers > 1 ? "#00ff00" : "none")
            Rect().frame(width: 20, height: 20).cursor(pointer ? "pointingHand" : "")
            Text("**bold**").markdown(rich)
            Text("pick").selectable(pick)
            if act {
                Text("go").onTextAction { emit("go", id) }
            }
        }
        """)
        XCTAssertEqual(view.pointerCensus, [], Self.behaviors[2])
        for (name, value) in [("hovers", Value.int(2)), ("pointer", .bool(true)), ("rich", .bool(true)), ("pick", .bool(true)), ("act", .bool(true))] {
            view.runtime.set(name, value)
        }
        view.updateNow()
        XCTAssertEqual(view.pointerCensus, [.hoverColor, .cursor, .markupText, .selectableText, .textActions], Self.behaviors[2])
        view.runtime.set("hovers", .int(1))
        view.runtime.set("rich", .bool(false))
        view.updateNow()
        XCTAssertEqual(view.pointerCensus, [.hoverColor, .cursor, .selectableText, .textActions], Self.behaviors[2])
        for (name, value) in [("hovers", Value.int(0)), ("pointer", .bool(false)), ("pick", .bool(false)), ("act", .bool(false))] {
            view.runtime.set(name, value)
        }
        view.updateNow()
        XCTAssertEqual(view.pointerCensus, [], Self.behaviors[2])
    }
}
