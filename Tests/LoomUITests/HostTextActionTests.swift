import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@_spi(LoomTools) @testable import LoomUI

final class HostTextActionTests: XCTestCase {
    private var window: NSWindow?

    override func tearDown() {
        window?.contentView = nil
        window?.close()
        window = nil
        super.tearDown()
    }

    private let text = "Ping @alex about the build"
    private let mention = NSRange(location: 5, length: 5)
    private let hotspot = CGRect(x: 250, y: 0, width: 40, height: 16)

    private func makeView(handler: Bool = true, textModifiers: String = "") throws -> (LoomView, Element) {
        let string = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.black])
        let layout = try XCTUnwrap(TextSystem.prepareParagraph(string, maxWidth: 300, centered: false)).withFixedColors().withActions([
            LoomHostTextAction(range: mention, id: "mention", payload: .record(["peer": .int(42)])),
            LoomHostTextAction(rect: hotspot, id: "copy", payload: .string("code"), cursor: "crosshair", label: "Copy")
        ])
        let registry = LoomHostText()
        let generation = registry.register("body", layout)
        let source = """
        state message = ["spans": [["text": ""]]]
        state count = 0
        state lastPhase = ""
        state action = ""
        state lastPayload = 0
        state rect = []
        state taps = 0
        ZStack(alignment: .topLeading) {
            Text(spans: message.spans).font(size: 13).frame(width: 300).id("t")\(textModifiers)
        }.onTap { taps = taps + 1 }\(handler ? """
        .onTextAction {
                count = count + 1
                lastPhase = phase
                action = id
                lastPayload = payload
                rect = [x, y, width, height]
            }
        """ : "")
        """
        let span: LoomRecord = ["text": .string(text), "host": .string("body"), "gen": .int(Int(generation))]
        let view = LoomView(document: try LoomCompiler.compile(source), initialState: ["message": .record(["spans": .list([.record(span)])])],
                            frame: NSRect(x: 0, y: 0, width: 320, height: 80), trust: .app, rendersInitially: false, hostTextRegistry: registry)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        self.window = window
        view.updateNow()
        let element = try XCTUnwrap(view.element(id: "t"))
        XCTAssertEqual((element.textLayout as? TextBox)?.actions.count, 2)
        return (view, element)
    }

    private func point(_ view: LoomView, _ element: Element, action index: Int) throws -> CGPoint {
        let local = try XCTUnwrap(view.textActionRect(element, index: index))
        let frame = view.rect(of: element)
        return CGPoint(x: frame.minX + local.midX, y: frame.minY + local.midY)
    }

    private func event(_ view: LoomView, _ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: view.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    private func click(_ view: LoomView, _ p: CGPoint) {
        view.mouseDown(with: event(view, .leftMouseDown, p))
        view.mouseUp(with: event(view, .leftMouseUp, p))
    }

    func testARangeActionTapsWithItsIdPayloadAndRect() throws {
        let (view, element) = try makeView()
        let p = try point(view, element, action: 0)
        XCTAssertTrue(view.textCursor(at: p) === NSCursor.pointingHand)
        click(view, p)
        XCTAssertEqual(view.runtime.value(of: "count"), .int(1))
        XCTAssertEqual(view.runtime.value(of: "lastPhase"), .string("tap"))
        XCTAssertEqual(view.runtime.value(of: "action"), .string("mention"))
        XCTAssertEqual(view.runtime.value(of: "lastPayload"), .record(["peer": .int(42)]))
        let rect = try XCTUnwrap(view.runtime.value(of: "rect")?.asList).compactMap { $0.asDouble }
        let expected = try XCTUnwrap(view.textActionRect(element, index: 0))
        XCTAssertEqual(rect, [expected.minX, expected.minY, expected.width, expected.height].map(Double.init))
        XCTAssertGreaterThan(expected.minX, 10)
        XCTAssertGreaterThan(expected.width, 10)
    }

    func testAHotspotRectTakesItsOwnCursorAndTap() throws {
        let (view, element) = try makeView()
        let p = try point(view, element, action: 1)
        XCTAssertTrue(view.textCursor(at: p) === NSCursor.crosshair)
        click(view, p)
        XCTAssertEqual(view.runtime.value(of: "action"), .string("copy"))
        XCTAssertEqual(view.runtime.value(of: "lastPayload"), .string("code"))
        let rect = try XCTUnwrap(view.runtime.value(of: "rect")?.asList).compactMap { $0.asDouble }
        XCTAssertEqual(rect, [250, 0, 40, 16])
    }

    func testPlainTextOutsideTheActionsStaysInert() throws {
        let (view, element) = try makeView()
        let frame = view.rect(of: element)
        let p = CGPoint(x: frame.minX + 3, y: frame.midY)
        XCTAssertNil(view.textActionHit(at: p))
        click(view, p)
        XCTAssertEqual(view.runtime.value(of: "count"), .int(0))
    }

    func testHoverEntersAndExitsOncePerAction() throws {
        let (view, element) = try makeView()
        let p = try point(view, element, action: 0)
        view.updateTextActionHover(p)
        XCTAssertEqual(view.runtime.value(of: "lastPhase"), .string("enter"))
        view.updateTextActionHover(CGPoint(x: p.x + 1, y: p.y))
        XCTAssertEqual(view.runtime.value(of: "count"), .int(1))
        view.updateTextActionHover(try point(view, element, action: 1))
        XCTAssertEqual(view.runtime.value(of: "count"), .int(3))
        XCTAssertEqual(view.runtime.value(of: "lastPhase"), .string("enter"))
        XCTAssertEqual(view.runtime.value(of: "action"), .string("copy"))
        view.updateTextActionHover(nil)
        XCTAssertEqual(view.runtime.value(of: "count"), .int(4))
        XCTAssertEqual(view.runtime.value(of: "lastPhase"), .string("exit"))
        XCTAssertEqual(view.runtime.value(of: "action"), .string("copy"))
    }

    func testARightClickOnAnActionSendsMenuWithTheEvent() throws {
        let (view, element) = try makeView()
        let p = try point(view, element, action: 0)
        XCTAssertTrue(view.openContextMenu(event(view, .rightMouseDown, p), at: p))
        XCTAssertEqual(view.runtime.value(of: "lastPhase"), .string("menu"))
        XCTAssertEqual(view.runtime.value(of: "action"), .string("mention"))
    }

    func testSelectionMenuWinsOverASelectedActionOnly() throws {
        let (view, element) = try makeView(textModifiers: ".selectable()")
        let point = try point(view, element, action: 0)
        var menu: LoomTextMenu?
        view.textMenu = { _, request in menu = request }
        view.setTextSelection(element, mention)
        XCTAssertTrue(view.openContextMenu(event(view, .rightMouseDown, point), at: point))
        XCTAssertEqual(menu?.selectionRange, mention)
        XCTAssertEqual(view.runtime.value(of: "count"), .int(0))
        view.clearTextSelection()
        XCTAssertTrue(view.openContextMenu(event(view, .rightMouseDown, point), at: point))
        XCTAssertEqual(view.runtime.value(of: "count"), .int(1))
    }

    func testAccessibilityExposesEveryActionAsAPressableLink() throws {
        let (view, element) = try makeView()
        XCTAssertEqual(view.accessibilityRole(for: element), .group)
        let parent = LoomAccessibilityElement()
        let children = try XCTUnwrap(view.linkChildren(of: element, parent: parent) as? [LoomAccessibilityElement])
        XCTAssertEqual(children.map { $0.accessibilityLabel() }, ["@alex", "Copy"])
        XCTAssertEqual(children.map { $0.accessibilityRole() }, [.link, .link])
        XCTAssertTrue(children[1].accessibilityPerformPress())
        XCTAssertEqual(view.runtime.value(of: "lastPhase"), .string("tap"))
        XCTAssertEqual(view.runtime.value(of: "action"), .string("copy"))
        XCTAssertTrue(children[0].accessibilityPerformShowMenu())
        XCTAssertEqual(view.runtime.value(of: "lastPhase"), .string("menu"))
        XCTAssertEqual(view.runtime.value(of: "action"), .string("mention"))
    }

    func testActionsNeedAHandler() throws {
        let (view, element) = try makeView(handler: false)
        let p = try point(view, element, action: 0)
        XCTAssertNil(view.textActionHit(at: p))
        XCTAssertFalse(view.textCursor(at: p) === NSCursor.crosshair)
        XCTAssertNotEqual(view.accessibilityRole(for: element), .group)
    }

    func testAnActionTapDoesNotAlsoTapItsContainer() throws {
        let (view, element) = try makeView()
        click(view, try point(view, element, action: 0))
        XCTAssertEqual(view.runtime.value(of: "action"), .string("mention"))
        XCTAssertEqual(view.runtime.value(of: "taps"), .int(0))
        let frame = view.rect(of: element)
        click(view, CGPoint(x: frame.minX + 3, y: frame.midY))
        XCTAssertEqual(view.runtime.value(of: "taps"), .int(1))
    }

    func testADragThatStartsOnAnActionSelectsInsteadOfTapping() throws {
        let (view, element) = try makeView(textModifiers: ".selectable()")
        let start = try point(view, element, action: 0)
        let frame = view.rect(of: element)
        let end = CGPoint(x: frame.minX + 200, y: start.y)
        view.mouseDown(with: event(view, .leftMouseDown, start))
        view.mouseDragged(with: event(view, .leftMouseDragged, CGPoint(x: start.x + 40, y: start.y)))
        view.mouseDragged(with: event(view, .leftMouseDragged, end))
        view.mouseUp(with: event(view, .leftMouseUp, end))
        XCTAssertTrue(view.textSelection.hasSelection)
        XCTAssertEqual(view.runtime.value(of: "count"), .int(0))
    }

    func testReturningToTheStartOfATextDragClearsSelectionWithoutTriggeringTheAction() throws {
        let (view, element) = try makeView(textModifiers: ".selectable()")
        let start = try point(view, element, action: 0)
        let end = CGPoint(x: view.rect(of: element).minX + 200, y: start.y)
        view.mouseDown(with: event(view, .leftMouseDown, start))
        for _ in 0..<2 {
            view.mouseDragged(with: event(view, .leftMouseDragged, end))
            XCTAssertTrue(view.textSelection.hasSelection)
            view.mouseDragged(with: event(view, .leftMouseDragged, start))
            XCTAssertNil(view.selectedText)
        }
        view.mouseUp(with: event(view, .leftMouseUp, start))
        XCTAssertNil(view.selectedText)
        XCTAssertEqual(view.runtime.value(of: "count"), .int(0))
    }

    func testTheHostQueryAndCursorWorkUnderHostPointerClosures() throws {
        let (view, element) = try makeView()
        view.pointerCursor = { _ in .iBeam }
        view.allowsHitTest = { [weak view] point in view?.textAction(at: point) != nil }
        let p = try point(view, element, action: 1)
        let action = try XCTUnwrap(view.textAction(at: p))
        XCTAssertEqual(action.id, "copy")
        XCTAssertEqual(action.payload, .string("code"))
        XCTAssertTrue(action.cursor === NSCursor.crosshair)
        let frame = view.rect(of: element)
        XCTAssertEqual(action.frame, hotspot.offsetBy(dx: frame.minX, dy: frame.minY))
        XCTAssertTrue(view.hitTest(view.convert(p, to: view.superview)) === view)
        XCTAssertNil(view.hitTest(view.convert(CGPoint(x: frame.minX + 3, y: frame.midY), to: view.superview)))
        view.mouseMoved(with: event(view, .mouseMoved, p))
        XCTAssertTrue(NSCursor.current === NSCursor.crosshair)
        XCTAssertEqual(view.runtime.value(of: "lastPhase"), .string("enter"))
    }

    func testTheModifierRoundTripsThroughTheBinaryFormat() throws {
        let document = try LoomCompiler.compile("Text(\"a\").onTextAction { emit(\"go\", id) }")
        let bytes = document.encoded()
        XCTAssertEqual(try Document(data: bytes).encoded(), bytes)
    }
}
