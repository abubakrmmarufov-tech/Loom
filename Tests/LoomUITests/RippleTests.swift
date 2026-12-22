import AppKit
import XCTest
import LoomCompiler
import LoomCore
@testable import LoomUI

final class RippleTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        LoomCompilation.useInProcessCompiler()
    }

    private func pressableRow(_ modifiers: String, window: NSWindow) throws -> LoomView {
        let document = try LoomCompiler.compile("""
        VStack(spacing: 0) {
            HStack { Text("Notifications") }.padding(h: 20).frame(height: 40).fillWidth().cornerRadius(6)\(modifiers)
                .onTap { emit("open") }.id("row")
        }
        """)
        let view = LoomView(document: document, context: LoomUIContext(theme: .light, localize: { $0 }), frame: NSRect(x: 0, y: 0, width: 200, height: 40))
        window.contentView = view
        view.updateNow()
        return view
    }

    private func window() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 40), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    private func event(_ type: NSEvent.EventType, in view: LoomView, at point: CGPoint) throws -> NSEvent {
        let window = try XCTUnwrap(view.window)
        return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
    }

    private func ripples(in layer: CALayer) -> [LoomRippleLayer] {
        (layer.sublayers ?? []).compactMap { $0 as? LoomRippleLayer }
    }

    func testButtonFeedbackAndCursorAreIndependentDefaults() throws {
        let window = window()
        let old = (LoomView.buttonPointer, LoomView.buttonFeedback)
        defer { (LoomView.buttonPointer, LoomView.buttonFeedback) = old; window.close() }
        let p = CGPoint(x: 30, y: 20)
        let view = try pressableRow(".accessibility(\"Row\", role: \"button\")", window: window)
        let row = try XCTUnwrap(view.element(id: "row"))
        LoomView.buttonPointer = true
        XCTAssertEqual(view.elementCursor(at: p), .pointingHand)
        XCTAssertFalse(row.defaultFeedback)
        LoomView.buttonPointer = false
        LoomView.buttonFeedback = true
        XCTAssertNil(view.elementCursor(at: p))
        XCTAssertTrue(row.defaultFeedback)
        let disabled = try pressableRow(".disabled(true)", window: window)
        LoomView.buttonPointer = true
        XCTAssertNil(disabled.elementCursor(at: p))
        XCTAssertFalse(try XCTUnwrap(disabled.element(id: "row")).defaultFeedback)
    }

    func testExplicitHoverColorsAndRipplesSurviveDisablingFallbackFill() throws {
        let window = window()
        let old = (LoomView.buttonFeedback, LoomView.buttonHoverFallback)
        defer { (LoomView.buttonFeedback, LoomView.buttonHoverFallback) = old; window.close() }
        LoomView.buttonFeedback = true
        LoomView.buttonHoverFallback = true
        let view = try pressableRow(".background(.accent).accessibility(\"Title\", role: \"button\")", window: window)
        let row = try XCTUnwrap(view.element(id: "row"))
        XCTAssertTrue(row.defaultHoverFeedback)
        LoomView.buttonHoverFallback = false
        XCTAssertFalse(row.defaultHoverFeedback)
        XCTAssertEqual(view.renderer.stateBackground(row, pressed: false, hovered: true), view.renderer.stateBackground(row, pressed: false, hovered: false))
        let point = CGPoint(x: 30, y: 20)
        view.mouseDown(with: try event(.leftMouseDown, in: view, at: point))
        XCTAssertEqual(ripples(in: try XCTUnwrap(row.renderObject as? CALayer)).count, 1)
        view.mouseUp(with: try event(.leftMouseUp, in: view, at: point))
        let explicit = try pressableRow(".hoverColor(.accent)", window: window)
        let target = try XCTUnwrap(explicit.element(id: "row"))
        XCTAssertEqual(explicit.renderer.stateBackground(target, pressed: false, hovered: true), LoomTheme.light.colorOrNil(.token("accent")))
    }

    func testRepaintingAHoveredButtonKeepsItsDefaultHighlight() throws {
        let window = window()
        let old = (LoomView.buttonFeedback, LoomView.buttonHoverFallback)
        defer { (LoomView.buttonFeedback, LoomView.buttonHoverFallback) = old; window.close() }
        LoomView.buttonFeedback = true
        LoomView.buttonHoverFallback = true
        let highlight = LoomTheme.rgb(0xd0d0d0)
        var theme = LoomTheme.light
        theme.colors["highlight"] = highlight
        let document = try LoomCompiler.compile("""
        state wide = false
        on widen() { wide = true }
        VStack(spacing: 0) {
            HStack { Text("Copy") }.frame(width: wide ? 180 : 120, height: 40).background(.accent).accessibility("Copy", role: "button")
                .onTap { emit("copy") }.id("row")
        }
        """)
        let view = LoomView(document: document, context: LoomUIContext(theme: theme, localize: { $0 }), frame: NSRect(x: 0, y: 0, width: 200, height: 40))
        window.contentView = view
        view.updateNow()
        let host = try XCTUnwrap(view.element(id: "row")?.renderObject as? CALayer)
        view.mouseMoved(with: try event(.mouseMoved, in: view, at: CGPoint(x: 100, y: 20)))
        XCTAssertEqual(host.backgroundColor, highlight)
        XCTAssertTrue(view.handle("widen"))
        XCTAssertEqual(host.bounds.width, 180)
        XCTAssertEqual(host.backgroundColor, highlight)
    }

    func testRadiusReachesTheFarthestCorner() {
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 40)
        XCTAssertEqual(LoomRippleLayer.radius(from: CGPoint(x: 30, y: 10), in: bounds), hypot(170, 30), accuracy: 0.0001)
        XCTAssertEqual(LoomRippleLayer.radius(from: CGPoint(x: 100, y: 20), in: bounds), hypot(100, 20), accuracy: 0.0001)
    }

    func testPressGrowsAClippedWaveFromThePointBelowTheContentAndReleaseFadesIt() throws {
        let window = window()
        defer { window.close() }
        let view = try pressableRow(".hoverColor(.highlight).ripple(.accent)", window: window)
        let row = try XCTUnwrap(view.element(id: "row"))
        let host = try XCTUnwrap(row.renderObject as? CALayer)
        XCTAssertTrue(ripples(in: host).isEmpty)
        let point = CGPoint(x: 30, y: 20)
        view.mouseDown(with: try event(.leftMouseDown, in: view, at: point))
        let ripple = try XCTUnwrap(ripples(in: host).first)
        XCTAssertTrue(ripple.masksToBounds)
        XCTAssertEqual(ripple.frame, host.bounds)
        XCTAssertEqual(ripple.cornerRadius, host.cornerRadius)
        XCTAssertEqual(host.opacity, 1)
        let grow = try XCTUnwrap(ripple.wave.animation(forKey: "grow") as? CABasicAnimation)
        XCTAssertEqual(grow.keyPath, "transform.scale")
        XCTAssertEqual(grow.duration, LoomRippleLayer.growDuration, accuracy: 0.0001)
        let center = host.convert(CGPoint(x: ripple.wave.frame.midX, y: ripple.wave.frame.midY), from: ripple)
        let expected = host.convert(point, from: view.layer)
        XCTAssertEqual(center.x, expected.x, accuracy: 0.5)
        XCTAssertEqual(center.y, expected.y, accuracy: 0.5)
        XCTAssertEqual(ripple.wave.frame.width / 2, LoomRippleLayer.radius(from: expected, in: host.bounds), accuracy: 0.5)
        let index = try XCTUnwrap(host.sublayers?.firstIndex { $0 === ripple })
        XCTAssertTrue((host.sublayers ?? []).prefix(index).allSatisfy { Renderer.isUnderlay($0) })

        view.mouseUp(with: try event(.leftMouseUp, in: view, at: point))
        XCTAssertEqual(ripple.opacity, 0)
        XCTAssertNotNil(ripple.animation(forKey: "fade"))
        XCTAssertNil(view.activeRipple)
    }

    func testRowsWithoutARippleOrDisabledRowsGrowNone() throws {
        let window = window()
        defer { window.close() }
        let plain = try pressableRow(".hoverColor(.highlight)", window: window)
        let host = try XCTUnwrap(plain.element(id: "row")?.renderObject as? CALayer)
        plain.mouseDown(with: try event(.leftMouseDown, in: plain, at: CGPoint(x: 30, y: 20)))
        XCTAssertTrue(ripples(in: host).isEmpty)
        plain.mouseUp(with: try event(.leftMouseUp, in: plain, at: CGPoint(x: 30, y: 20)))

        let disabled = try pressableRow(".ripple(.accent).disabled(true)", window: window)
        let disabledHost = try XCTUnwrap(disabled.element(id: "row")?.renderObject as? CALayer)
        disabled.mouseDown(with: try event(.leftMouseDown, in: disabled, at: CGPoint(x: 30, y: 20)))
        XCTAssertTrue(ripples(in: disabledHost).isEmpty)
    }
}
