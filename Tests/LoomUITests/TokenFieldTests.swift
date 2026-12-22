import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class TokenFieldTests: XCTestCase {
    func make(_ source: String, theme: LoomTheme = .light) throws -> (NSWindow, LoomView, LoomTokenizedView) {
        let doc = try LoomCompiler.compile(source)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = LoomView(document: doc, context: LoomUIContext(theme: theme, localize: { $0 }), frame: NSRect(x: 0, y: 0, width: 400, height: 200), trust: .app)
        window.contentView = view
        view.updateNow()
        addTeardownBlock { window.close() }
        return (window, view, try XCTUnwrap(field(view)))
    }

    func field(_ view: LoomView) -> LoomTokenizedView? {
        guard let e = view.element(id: "t") else { return nil }
        return (view.nativeControl(for: e) as? LoomTokenFieldControl)?.field
    }

    static let source = """
    state toks = [["id": 1, "title": "Alice"], ["id": 2, "title": "Bob Smith"], ["id": 3, "title": "Charlie Brown"]]
    state q = ""
    state seen = ""
    state removed = 0
    VStack(spacing: 0, alignment: .leading) { TokenField("Find", text: $q, tokens: toks, failed: [2]).id("t").frame(width: 340).onChange { seen = newValue }.onRemove { removed = id }; Spacer() }
    """

    func testCompilesToANativeTokenizedViewSizedByItsRows() throws {
        let (_, view, f) = try make(TokenFieldTests.source)
        XCTAssertEqual(f.style.placeholder, "Find")
        XCTAssertEqual(f.tokens.map(\.title), ["Alice", "Bob Smith", "Charlie Brown"])
        XCTAssertEqual(f.frame.width, 340)
        XCTAssertEqual(f.frame.height, LoomTokenizedView.height(titles: ["Alice", "Bob Smith", "Charlie Brown"], width: 340))
        XCTAssertTrue(f.frame.height > 30)
        XCTAssertEqual(view.element(id: "t")?.frame.height, f.frame.height)
        XCTAssertTrue(f.input.superview === view)
        XCTAssertTrue(f.layer.superlayer === view.element(id: "t")?.renderObject as? CALayer)
        XCTAssertEqual(view.subviews.filter { !($0 is NSTextView) }.count, view.subviews.count - 1)
    }

    func testNativeTokenTitleFontParticipatesInMeasurementAndRendering() throws {
        var theme = LoomTheme.light
        let font = NSFont.monospacedDigitSystemFont(ofSize: 19, weight: .regular)
        theme.nativeFonts["tokenTitle"] = font
        let (_, view, field) = try make(TokenFieldTests.source, theme: theme)
        let expectedHeight = LoomTokenizedView.height(titles: field.tokens.map(\.title), width: 340, font: font)
        XCTAssertEqual(field.style.font as NSFont, font)
        XCTAssertEqual(field.frame.height, expectedHeight)
        XCTAssertEqual(view.element(id: "t")?.frame.height, expectedHeight)
    }

    func testTypingWritesTheBindingAndBackspaceRunsOnRemove() throws {
        let (_, view, f) = try make(TokenFieldTests.source)
        f.setString("hello")
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "q"), .string("hello"))
        XCTAssertEqual(view.runtime.value(of: "seen"), .string("hello"))
        f.setString("")
        view.updateNow()
        XCTAssertTrue(f.perform(command: #selector(NSResponder.deleteBackward(_:))))
        XCTAssertTrue(f.perform(command: #selector(NSResponder.deleteBackward(_:))))
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "removed"), .int(3))
    }

    func testBackspaceDeletesSelectedTextBeforeTouchingRecipients() throws {
        let (window, view, field) = try make(Self.source)
        field.focus()
        let input = field.input
        XCTAssertTrue(window.firstResponder === input)
        input.insertText("abc", replacementRange: input.selectedRange())
        input.selectAll(nil)
        XCTAssertEqual(input.selectedRange(), NSRange(location: 0, length: 3))
        input.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        view.updateNow()
        XCTAssertEqual(input.string, "")
        XCTAssertEqual(view.runtime.value(of: "q"), .string(""))
        XCTAssertEqual(view.runtime.value(of: "seen"), .string(""))

        input.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        view.updateNow()
        XCTAssertEqual(field.tokens.map(\.id), [1, 2, 3])
        XCTAssertEqual(view.runtime.value(of: "removed"), .int(0))
    }

    func testASelectedPrefixTakesPrecedenceOverASelectedToken() throws {
        let (_, view, field) = try make(Self.source)
        field.focus()
        field.setString("abc")
        field.input.setSelectedRange(NSRange(location: 0, length: 0))
        XCTAssertTrue(field.perform(command: #selector(NSResponder.moveLeft(_:))))
        field.input.setSelectedRange(NSRange(location: 0, length: 2))
        field.input.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "q"), .string("c"))
        XCTAssertEqual(field.tokens.map(\.id), [1, 2, 3])
        XCTAssertEqual(view.runtime.value(of: "removed"), .int(0))
    }

    func testCollapsingTextSelectionDoesNotLeaveARecipientSelected() throws {
        let (_, view, field) = try make(Self.source)
        field.focus()
        field.setString("abc")
        field.input.setSelectedRange(NSRange(location: 0, length: 0))
        XCTAssertTrue(field.perform(command: #selector(NSResponder.moveLeft(_:))))
        field.input.selectAll(nil)
        field.input.doCommand(by: #selector(NSResponder.moveLeft(_:)))
        XCTAssertEqual(field.input.selectedRange(), NSRange(location: 0, length: 0))
        field.input.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "removed"), .int(0))
        XCTAssertEqual(view.runtime.value(of: "q"), .string("abc"))
    }

    func testSlotChangesAddAndRemoveTokensAndResizeTheElement() throws {
        let (_, view, f) = try make(TokenFieldTests.source)
        view.runtime.set("toks", .list([.record(["id": .int(1), "title": .string("Alice")])]))
        view.updateNow()
        XCTAssertEqual(f.tokens.map(\.id), [1])
        XCTAssertEqual(f.frame.height, 30)
        XCTAssertEqual(view.element(id: "t")?.frame.height, 30)
        view.runtime.set("q", .string("abc"))
        view.updateNow()
        XCTAssertEqual(f.query, "abc")
    }

    func testATokenAddedByTheScreenClearsTheBoundQuery() throws {
        let (_, view, f) = try make(TokenFieldTests.source)
        f.setString("abc")
        view.updateNow()
        view.runtime.set("toks", .list([.record(["id": .int(4), "title": .string("Dana")])]))
        view.updateNow()
        XCTAssertEqual(f.query, "")
        let reported = expectation(description: "query reported")
        DispatchQueue.main.async { reported.fulfill() }
        wait(for: [reported], timeout: 1)
        XCTAssertEqual(view.runtime.value(of: "q"), .string(""))
        XCTAssertEqual(view.runtime.value(of: "seen"), .string(""))
    }

    func testUpdatingTokenTitlesAndOrderMovesTheSelectionWithItsID() throws {
        let (_, view, field) = try make(TokenFieldTests.source)
        let selected = try XCTUnwrap(view.accessibilityChildren()?.compactMap { $0 as? LoomTokenAccessibility }.last)
        XCTAssertTrue(field.perform(command: #selector(NSResponder.moveLeft(_:))))
        let updated: [Value] = [
            .record(["id": .int(3), "title": .string("C")]),
            .record(["id": .int(1), "title": .string("A")]),
            .record(["id": .int(2), "title": .string("B")])
        ]
        view.runtime.set("toks", .list(updated))
        view.updateNow()
        XCTAssertEqual(field.tokens.map(\.id), [3, 1, 2])
        XCTAssertEqual(field.frame.height, 30)
        let buttons = view.accessibilityChildren()?.compactMap { $0 as? LoomTokenAccessibility } ?? []
        XCTAssertEqual(buttons.map { $0.accessibilityLabel() }, ["C", "A", "B"])
        XCTAssertEqual(selected.accessibilityLabel(), "C")
        XCTAssertTrue(buttons.first?.isAccessibilitySelected() == true)
        XCTAssertEqual(selected.accessibilityFrame(), buttons.first?.accessibilityFrame())
        XCTAssertTrue(field.perform(command: #selector(NSResponder.deleteBackward(_:))))
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "removed"), .int(3))
    }

    func testResizingReusesFittingTitlesAndRedrawsForTruncationThemeAndScale() throws {
        final class BackingWindow: NSWindow {
            var scale: CGFloat = 1
            override var backingScaleFactor: CGFloat { scale }
        }

        let source = """
        state q = ""
        state toks = []
        TokenField("Find", text: $q, tokens: toks).fillWidth().id("t")
        """
        let document = try LoomCompiler.compile(source)
        let frame = CGRect(x: 0, y: 0, width: 520, height: 220)
        let window = BackingWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let titles: [Value] = [.string("Plans"), .string(String(repeating: "Draft for review ", count: 5))]
        let view = LoomView(document: document, theme: .light, initialState: ["toks": .list(titles)], frame: frame)
        window.contentView = view
        view.updateNow()
        let control = try XCTUnwrap(field(view))
        let layers = (control.container.sublayers ?? []).compactMap { $0 as? LoomTokenizedView.TokenLayer }
        let short = try XCTUnwrap(layers.first)
        let long = try XCTUnwrap(layers.last)
        let shortRaster = try XCTUnwrap(short.title.contents as AnyObject?)
        let longRaster = try XCTUnwrap(long.title.contents as AnyObject?)
        let longWidth = long.bounds.width

        view.setFrameSize(CGSize(width: 145, height: frame.height))
        view.updateNow()
        XCTAssertTrue(short.title.contents as AnyObject? === shortRaster)
        XCTAssertFalse(long.title.contents as AnyObject? === longRaster)
        XCTAssertLessThan(long.bounds.width, longWidth)

        view.setFrameSize(frame.size)
        view.updateNow()
        XCTAssertTrue(short.title.contents as AnyObject? === shortRaster)
        XCTAssertEqual(long.bounds.width, longWidth)

        window.scale = 2
        control.backingPropertiesChanged()
        XCTAssertEqual(short.title.contentsScale, 2)
        let scaledRaster = try XCTUnwrap(short.title.contents as AnyObject?)
        XCTAssertFalse(scaledRaster === shortRaster)

        view.theme = .dark
        view.updateNow()
        XCTAssertFalse(short.title.contents as AnyObject? === scaledRaster)
    }

    func testFailedTokensAreMarked() throws {
        let (_, _, f) = try make(TokenFieldTests.source)
        let failed = (f.container.sublayers ?? []).compactMap { $0 as? LoomTokenizedView.TokenLayer }.filter(\.isFailed).map(\.token.id)
        XCTAssertEqual(failed, [2])
    }

    func mouse(_ type: NSEvent.EventType, _ view: LoomView, _ f: LoomTokenizedView, _ local: NSPoint) {
        let point = view.convert(NSPoint(x: f.frame.minX + local.x, y: f.frame.minY + local.y - f.bounds.minY), to: nil)
        let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
        if type == .leftMouseUp { view.mouseUp(with: event) } else { view.mouseDown(with: event) }
    }

    func testADisabledTokenFieldIgnoresClearFocusAndKeys() throws {
        let source = """
        state locked = true
        state toks = [["id": 1, "title": "Alice"], ["id": 2, "title": "Bob Smith"], ["id": 3, "title": "Charlie Brown"]]
        state q = ""
        state seen = ""
        state removed = 0
        VStack(spacing: 0, alignment: .leading) { TokenField("Find", text: $q, tokens: toks).id("t").frame(width: 340).onChange { seen = newValue }.onRemove { removed = id }.disabled(locked); Spacer() }
        """
        let (window, view, f) = try make(source)
        let bob = try XCTUnwrap(f.rect(forToken: 2))
        mouse(.leftMouseDown, view, f, NSPoint(x: bob.maxX - 12, y: bob.midY))
        mouse(.leftMouseUp, view, f, NSPoint(x: bob.maxX - 12, y: bob.midY))
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "removed"), .int(0))
        f.focus()
        XCTAssertFalse(window.firstResponder === f.input)
        XCTAssertTrue(f.perform(command: #selector(NSResponder.deleteBackward(_:))))
        XCTAssertTrue(f.perform(command: #selector(NSResponder.deleteBackward(_:))))
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "removed"), .int(0))
        XCTAssertEqual(f.tokens.map(\.id), [1, 2, 3])
    }

    func testTheViewRoutesPressesToTokensAndTheirClearButtons() throws {
        let (w, view, f) = try make(TokenFieldTests.source)
        let bob = try XCTUnwrap(f.rect(forToken: 2))
        mouse(.leftMouseDown, view, f, NSPoint(x: bob.minX + 12, y: bob.midY))
        mouse(.leftMouseUp, view, f, NSPoint(x: bob.minX + 12, y: bob.midY))
        XCTAssertTrue(view.subviews.allSatisfy { $0 === f.input })
        XCTAssertTrue(f.perform(command: #selector(NSResponder.deleteBackward(_:))))
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "removed"), .int(2))
        let alice = try XCTUnwrap(f.rect(forToken: 1))
        mouse(.leftMouseDown, view, f, NSPoint(x: alice.maxX - 12, y: alice.midY))
        mouse(.leftMouseUp, view, f, NSPoint(x: alice.maxX - 12, y: alice.midY))
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "removed"), .int(1))
        let e = try XCTUnwrap(view.element(id: "t"))
        let point = view.convert(NSPoint(x: f.frame.minX + alice.midX, y: f.frame.minY + alice.midY), to: nil)
        let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        XCTAssertFalse(view.acceptsFirstMouse(for: down))
        XCTAssertNotNil(view.tokenRect(e, token: 3))
    }

    func testClickingATokenFocusesTheFieldSoDeleteRemovesIt() throws {
        let (window, view, f) = try make(TokenFieldTests.source)
        window.makeFirstResponder(nil)
        let bob = try XCTUnwrap(f.rect(forToken: 2))
        mouse(.leftMouseDown, view, f, NSPoint(x: bob.minX + 12, y: bob.midY))
        mouse(.leftMouseUp, view, f, NSPoint(x: bob.minX + 12, y: bob.midY))
        XCTAssertTrue(window.firstResponder === f.input)
        window.firstResponder?.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "removed"), .int(2))
    }

    func testAnOverflowingFieldScrollsUnderTheWheelAndClipsItsInput() throws {
        let many = (1...14).map { "[\"id\": \($0), \"title\": \"Person number \($0)\"]" }.joined(separator: ", ")
        let (w, view, f) = try make("""
        state toks = [\(many)]
        state q = ""
        VStack(spacing: 0, alignment: .leading) { TokenField("Find", text: $q, tokens: toks).id("t").frame(width: 340); Spacer() }
        """)
        XCTAssertEqual(f.frame.height, 108)
        let token = try XCTUnwrap(view.accessibilityChildren()?.first as? NSAccessibilityElement)
        let rect = try XCTUnwrap(f.hostRect(forToken: 1))
        let screen = w.convertToScreen(view.convert(rect, to: nil))
        XCTAssertEqual(token.accessibilityFrame(), screen)
        XCTAssertEqual((view.accessibilityHitTest(CGPoint(x: screen.midX, y: screen.midY)) as? NSAccessibilityElement)?.accessibilityLabel(), "Person number 1")
        XCTAssertTrue(f.scrolls)
        XCTAssertEqual(f.bounds.minY, 0)
        XCTAssertGreaterThan(f.input.frame.minY, f.frame.maxY - 16)
        XCTAssertNotNil(f.input.layer?.mask)
        func wheel(_ delta: Int32) throws {
            let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0))
            XCTAssertTrue(f.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel))))
        }
        XCTAssertTrue(view.tokenField(at: CGPoint(x: f.frame.minX + 20, y: f.frame.minY + 20)) === f)
        XCTAssertNil(view.tokenField(at: CGPoint(x: f.frame.minX + 20, y: f.frame.maxY + 20)))
        try wheel(-400)
        XCTAssertEqual(token.accessibilityFrame(), .zero)
        XCTAssertGreaterThan(f.bounds.minY, 0)
        XCTAssertEqual(f.layer.bounds.minY, f.bounds.minY)
        XCTAssertLessThanOrEqual(f.input.frame.maxY, f.frame.maxY)
        XCTAssertNil(f.input.layer?.mask)
        try wheel(400)
        XCTAssertEqual(token.accessibilityFrame(), screen)
        XCTAssertEqual(f.bounds.minY, 0)
        XCTAssertNotNil(f.input.layer?.mask)
    }

    func testTheViewListsTokensAndTheInputForVoiceOverAndDetachesOnRemoval() throws {
        let (_, view, f) = try make("""
        state shown = true
        state q = ""
        VStack(spacing: 0, alignment: .leading) { if shown { TokenField("Find", text: $q, tokens: [["id": 1, "title": "Alice"]]).id("t").frame(width: 340) }; Spacer() }
        """)
        let children = view.accessibilityChildren() ?? []
        let token = try XCTUnwrap(children.first as? NSAccessibilityElement)
        XCTAssertEqual(token.accessibilityLabel(), "Alice")
        XCTAssertTrue(children.contains { ($0 as AnyObject) === f.input })
        XCTAssertNotNil(f.layer.superlayer)
        view.runtime.set("shown", .bool(false))
        view.updateNow()
        XCTAssertNil(f.layer.superlayer)
        XCTAssertNil(f.input.superview)
        XCTAssertEqual(token.accessibilityFrame(), .zero)
    }
}
