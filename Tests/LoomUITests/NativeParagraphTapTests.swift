import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@_spi(LoomTools) @testable import LoomUI

final class NativeParagraphTapTests: XCTestCase {
    private var window: NSWindow?

    override func tearDown() {
        window?.contentView = nil
        window?.close()
        window = nil
        super.tearDown()
    }

    private func makeView(selectable: Bool = false) throws -> LoomView {
        let doc = try Document(data: LoomCompiler.compile("""
        state taps = 0
        state links = 0
        VStack(spacing: 0, alignment: .leading) {
            ZStack(alignment: .topLeading) {
                Text("Plain words then [a link](https://telegram.org)").markdown()\(selectable ? ".selectable()" : "").onLink { links = links + 1 }.id("text")
            }
            .frame(width: 300, height: 40)
            .onTap { taps = taps + 1 }
            .id("box")
            Text("Outside").frame(width: 300, height: 30).id("outside")
        }
        """).encoded())
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 320, height: 100))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        self.window = window
        view.nativeParagraphText = LoomCoreTextBackend.Label(input: NSAttributedString(string: "Plain words then a link"))
        view.updateNow()
        return view
    }

    private func click(_ view: LoomView, _ p: CGPoint) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: view.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
        }
    }

    func testPlainClicksOnNativeParagraphTextReachTheTappableContainerAndLinkClicksDoNot() throws {
        let view = try makeView()
        let text = try XCTUnwrap(view.element(id: "text"))
        let frame = view.rect(of: text)
        click(view, CGPoint(x: frame.minX + 6, y: frame.midY))
        XCTAssertEqual(view.runtime.value(of: "taps"), .int(1))
        XCTAssertEqual(view.runtime.value(of: "links"), .int(0))

        let font = NSFont.systemFont(ofSize: 13)
        let plain = NSAttributedString(string: "Plain words then ", attributes: [.font: font]).size().width
        let linkPoint = CGPoint(x: frame.minX + plain + 12, y: frame.midY)
        XCTAssertNotNil(view.nativeParagraphLink(at: linkPoint))
        click(view, linkPoint)
        XCTAssertEqual(view.runtime.value(of: "links"), .int(1))
        XCTAssertEqual(view.runtime.value(of: "taps"), .int(1))
    }

    func testReturningASelectionDragToItsLinkDoesNotOpenIt() throws {
        let view = try makeView(selectable: true)
        let element = try XCTUnwrap(view.element(id: "text"))
        let frame = view.rect(of: element)
        let plain = NSAttributedString(string: "Plain words then ", attributes: [.font: NSFont.systemFont(ofSize: 13)]).size().width
        let start = CGPoint(x: frame.minX + plain + 12, y: frame.midY)
        XCTAssertNotNil(view.nativeParagraphLink(at: start))
        func event(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: view.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        view.mouseDown(with: event(.leftMouseDown, start))
        view.mouseDragged(with: event(.leftMouseDragged, CGPoint(x: frame.minX + 6, y: start.y)))
        XCTAssertNotNil(view.selectedText)
        view.mouseDragged(with: event(.leftMouseDragged, start))
        view.mouseUp(with: event(.leftMouseUp, start))
        XCTAssertNil(view.selectedText)
        XCTAssertEqual(view.runtime.value(of: "links"), .int(0))
        XCTAssertEqual(view.runtime.value(of: "taps"), .int(0))
        click(view, start)
        XCTAssertEqual(view.runtime.value(of: "links"), .int(1))
    }

    func testNativeParagraphClicksOutsideTappableViewsStayInert() throws {
        let view = try makeView()
        let outside = try XCTUnwrap(view.element(id: "outside"))
        let frame = view.rect(of: outside)
        click(view, CGPoint(x: frame.midX, y: frame.midY))
        XCTAssertEqual(view.runtime.value(of: "taps"), .int(0))
        XCTAssertNil(view.window?.firstResponder === view ? view : nil)
    }
}
