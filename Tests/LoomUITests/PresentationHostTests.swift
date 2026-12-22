import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@_spi(LoomTools) @testable import LoomUI

private final class HostedBox: LoomNativeControl {
    let view = NSView()
    func update(_ element: Element, theme: LoomTheme, animated: Bool) {}
}

final class PresentationHostTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() {
        windows.forEach { $0.close() }
        windows = []
        super.tearDown()
    }

    private let scene = """
    state taps = 0
    state backgroundTaps = 0
    ZStack(alignment: .topLeading) {
        Rect().background("#000000").fillWidth().fillHeight().onTap { backgroundTaps = backgroundTaps + 1 }.id("dim")
        ZStack(alignment: .topLeading) {
            Media("content").frame(width: 200, height: 120).id("content")
            Rect().background("#ff0000").frame(width: 40, height: 30).margin(leading: 10, top: 10).onTap { taps = taps + 1 }.aboveNatives().id("button")
        }.frame(width: 200, height: 120).background("#ffffff").margin(leading: 50, top: 40).id("container")
    }
    """

    private func makeView() throws -> (LoomView, LoomPresentationHost, HostedBox) {
        let view = LoomView(document: try LoomCompiler.compile(scene), frame: NSRect(x: 0, y: 0, width: 300, height: 200), trust: .app)
        view.backgroundToken = "clear"
        let box = HostedBox()
        view.media = { _, _ in box }
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        view.updateNow()
        let container = try XCTUnwrap(view.element(id: "container"))
        let host = LoomPresentationHost(frame: view.layoutFrame(of: container))
        view.addSubview(host)
        view.setPresentationHosts([(container, host)])
        view.updateNow()
        CATransaction.flush()
        return (view, host, box)
    }

    func testAHostThatFollowsItsElementMovesWithTheLayoutAndAnimatesOnlyAnAnimatedFlush() throws {
        let document = try LoomCompiler.compile("""
        state left = 50
        state wide = 200
        ZStack(alignment: .topLeading) {
            Rect().frame(width: wide, height: 120).background("#ffffff").margin(leading: left, top: 40).id("container")
        }
        """)
        let view = LoomView(document: document, frame: NSRect(x: 0, y: 0, width: 400, height: 200), trust: .app)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        view.updateNow()
        let host = LoomPresentationHost(frame: .zero)
        view.addSubview(host)
        view.setPresentationHosts([(try XCTUnwrap(view.element(id: "container")), host)])
        view.updateNow()
        XCTAssertEqual(host.frame, .zero)
        host.followsElementFrame = true
        view.runtime.set("left", .double(60))
        view.updateNow()
        XCTAssertEqual(host.frame, CGRect(x: 60, y: 40, width: 200, height: 120))
        XCTAssertNil(host.layer?.animation(forKey: "position"))
        view.runtime.set("left", .double(80))
        view.runtime.set("wide", .double(150))
        view.runtime.animateNextFlush(0.2, curve: LoomCurve(kind: .timing("easeOut"), duration: 0.2, delay: 0))
        view.updateNow()
        XCTAssertEqual(host.frame, CGRect(x: 80, y: 40, width: 150, height: 120))
        let position = try XCTUnwrap(host.layer?.animation(forKey: "position") as? CABasicAnimation)
        XCTAssertEqual((position.fromValue as? NSValue)?.pointValue, CGPoint(x: 60, y: 40))
        XCTAssertEqual(position.duration, 0.2)
        XCTAssertEqual(position.timingFunction, CAMediaTimingFunction(name: .easeOut))
        let bounds = try XCTUnwrap(host.layer?.animation(forKey: "bounds") as? CABasicAnimation)
        XCTAssertEqual((bounds.fromValue as? NSValue)?.rectValue.size, CGSize(width: 200, height: 120))
        let elsewhere = NSView(frame: .zero)
        elsewhere.addSubview(host)
        view.runtime.set("left", .double(10))
        view.updateNow()
        XCTAssertEqual(host.frame, CGRect(x: 80, y: 40, width: 150, height: 120))
    }

    func testAPresentedSubtreeDrawsInItsHostWithItsNativesBetweenItsLayersAndItsForeground() throws {
        let (view, host, box) = try makeView()
        let container = try XCTUnwrap(view.element(id: "container"))
        XCTAssertEqual(view.layoutFrame(of: container), CGRect(x: 50, y: 40, width: 200, height: 120))
        XCTAssertTrue(box.view.superview === host)
        XCTAssertEqual(box.view.frame, CGRect(x: 0, y: 0, width: 200, height: 120))
        let background = try XCTUnwrap(container.renderObject as? CALayer)
        XCTAssertTrue(Renderer.reaches(background, try XCTUnwrap(host.layer)))
        XCTAssertFalse(Renderer.reaches(background, host.foreground))
        let button = try XCTUnwrap(view.element(id: "button")?.renderObject as? CALayer)
        XCTAssertTrue(Renderer.reaches(button, host.foreground))
        XCTAssertGreaterThan(host.foreground.zPosition, box.view.layer?.zPosition ?? 0)
    }

    func testAPresentedTextFieldMovesIntoItsHostAndBackWithItsSelection() throws {
        let view = LoomView(document: try LoomCompiler.compile("""
        state name = "Ada"
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                TextField("Name", text: $name).frame(width: 160, height: 20).id("name")
            }.frame(width: 200, height: 120).background("#ffffff").margin(leading: 50, top: 40).id("container")
        }
        """), frame: NSRect(x: 0, y: 0, width: 300, height: 200), trust: .app)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        view.updateNow()
        let field = try XCTUnwrap(view.textField(for: try XCTUnwrap(view.element(id: "name"))))
        XCTAssertTrue(window.makeFirstResponder(field))
        field.currentEditor()?.selectedRange = NSRange(location: 1, length: 0)
        let container = try XCTUnwrap(view.element(id: "container"))
        let host = LoomPresentationHost(frame: view.layoutFrame(of: container))
        view.addSubview(host)
        view.setPresentationHosts([(container, host)])
        view.updateNow()
        XCTAssertTrue(field.superview === host)
        XCTAssertEqual(field.frame.minX, 8)
        XCTAssertEqual(field.frame.width, 144)
        XCTAssertEqual(field.currentEditor()?.selectedRange, NSRange(location: 1, length: 0))
        view.setPresentationHosts([])
        view.updateNow()
        XCTAssertTrue(field.superview === view)
        XCTAssertEqual(field.frame.minX, 58)
        XCTAssertEqual(field.currentEditor()?.selectedRange, NSRange(location: 1, length: 0))
    }

    func testAPresentedSubtreeWithoutAboveNativesPartsAddsNoForegroundLayer() throws {
        let view = LoomView(document: try LoomCompiler.compile("""
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                Media("content").frame(width: 200, height: 120).id("content")
            }.frame(width: 200, height: 120).background("#ffffff").margin(leading: 50, top: 40).id("container")
        }
        """), frame: NSRect(x: 0, y: 0, width: 300, height: 200), trust: .app)
        let box = HostedBox()
        view.media = { _, _ in box }
        view.updateNow()
        let container = try XCTUnwrap(view.element(id: "container"))
        let host = LoomPresentationHost(frame: view.layoutFrame(of: container))
        view.addSubview(host)
        view.setPresentationHosts([(container, host)])
        view.updateNow()
        XCTAssertNil(host.loadedForeground)
        XCTAssertNil(view.element(id: "content")?.renderObject as? CALayer)
        let containerLayer = try XCTUnwrap(container.renderObject as? CALayer)
        XCTAssertEqual(host.layer?.sublayers?.filter { $0 !== box.view.layer }.map(ObjectIdentifier.init), [ObjectIdentifier(containerLayer)])
        XCTAssertTrue(box.view.superview === host)
    }

    func testClicksOverAPresentedForegroundReachTheLoomViewAndOtherClicksReachTheHostedNative() throws {
        let (view, host, box) = try makeView()
        XCTAssertTrue(host.hitTest(NSPoint(x: 70, y: 55)) === view)
        XCTAssertTrue(host.hitTest(NSPoint(x: 150, y: 100)) === box.view)
        XCTAssertNil(host.hitTest(NSPoint(x: 20, y: 20)))
        XCTAssertTrue(view.hitTest(NSPoint(x: 150, y: 100)) === box.view)
        XCTAssertTrue(view.hitTest(NSPoint(x: 20, y: 20)) === view)
        host.isHidden = true
        XCTAssertNil(host.hitTest(NSPoint(x: 150, y: 100)))
    }

    func testAForegroundHitFollowsClipsAndHitThrough() throws {
        let source = """
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                Rect().background("#ff0000").frame(width: 40, height: 40).margin(leading: 180, top: 0).aboveNatives().id("outside")
                Rect().background("#00ff00").frame(width: 40, height: 40).hitThrough().aboveNatives().id("through")
            }.frame(width: 100, height: 100).clip().id("clipped")
        }
        """
        let view = LoomView(document: try LoomCompiler.compile(source), frame: NSRect(x: 0, y: 0, width: 300, height: 200), trust: .app)
        view.updateNow()
        let clipped = try XCTUnwrap(view.element(id: "clipped"))
        XCTAssertFalse(Renderer.foregroundHit(clipped, CGPoint(x: 190, y: 10)))
        XCTAssertFalse(Renderer.foregroundHit(clipped, CGPoint(x: 10, y: 10)))
    }
}
