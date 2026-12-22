import AppKit
import XCTest
@testable import LoomUI

final class ModalPresentationTests: XCTestCase {
    final class Floating: NSView, LoomFloatingAboveModals {}

    private final class EscapeRoutingWindow: NSWindow {
        private var handlers: [(id: UUID, invoke: () -> Void)] = []
        override var canBecomeKey: Bool { true }

        func installEscapeHandler(_ handler: @escaping () -> Void) -> () -> Void {
            let id = UUID()
            handlers.append((id, handler))
            return { [weak self] in
                self?.handlers.removeAll { $0.id == id }
            }
        }

        func sendEscape() {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) else {
                XCTFail("Could not create Escape event")
                return
            }
            NSApplication.shared.sendEvent(event)
        }

        override func sendEvent(_ event: NSEvent) {
            if event.type == .keyDown, event.keyCode == 53 {
                handlers.last?.invoke()
            } else {
                super.sendEvent(event)
            }
        }
    }

    override func tearDown() {
        LoomModalOverlayPresentation.presentationParent = { _ in nil }
        LoomModalView.windowRedirect = nil
        LoomModalView.installWindowEscapeHandler = nil
        LoomModalView.resolveWindowTarget = nil
        LoomModalView.isExternalOverlayRoot = nil
        LoomModalView.parentViewRedirect = nil
        LoomModalMorphContext.clear()
        _ = LoomModalMorphContext.consumeOwner()
        super.tearDown()
    }

    func window(_ frame: NSRect = NSRect(x: 100, y: 100, width: 500, height: 400)) -> NSWindow {
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: NSRect(origin: .zero, size: frame.size))
        return window
    }

    func content(_ size: NSSize = NSSize(width: 200, height: 100)) -> NSView {
        let view = NSView(frame: NSRect(origin: .zero, size: size))
        view.wantsLayer = true
        return view
    }

    func image() -> CGImage {
        let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
        return ctx.makeImage()!
    }

    let style = LoomModalView.Style(background: CGColor(gray: 1, alpha: 1), border: CGColor(gray: 0.5, alpha: 0.1))

    func testLaterModalsOpenBelowAnOverlayModal() {
        let w = window()
        let parent = w.contentView!
        let overlay = LoomModalView.present(content(), size: NSSize(width: 200, height: 100), in: parent, style: style, animated: false, options: .overlay)
        let later = LoomModalView.present(content(), size: NSSize(width: 200, height: 100), in: parent, style: style, animated: false)
        XCTAssertLessThan(parent.subviews.firstIndex(of: later.view)!, parent.subviews.firstIndex(of: overlay.view)!)
        let overlayAgain = LoomModalView.present(content(), size: NSSize(width: 200, height: 100), in: parent, style: style, animated: false, options: .overlay)
        XCTAssertEqual(parent.subviews.last, overlayAgain.view)
        [later, overlay, overlayAgain].forEach { $0.close(.noneDelayed(0)) }
        w.close()
    }

    func testLoomNoticeContentAndBackgroundStayBelowExistingExternalOverlay() {
        let w = window()
        defer { w.close() }
        let parent = w.contentView!
        let externalOverlay = content()
        parent.addSubview(externalOverlay)
        LoomModalView.isExternalOverlayRoot = { $0 === externalOverlay }

        let modal = LoomModalView.present(content(), size: NSSize(width: 200, height: 100), in: parent, style: style, animated: false, options: .contentBelowBackground)
        defer { modal.close(.noneDelayed(0)) }
        XCTAssertEqual(parent.subviews, [modal.content, modal.view, externalOverlay])
    }

    func testModalsOpenBelowFloatingViews() {
        let w = window()
        let parent = w.contentView!
        let floating = Floating(frame: NSRect(x: 0, y: 0, width: 40, height: 40))
        parent.addSubview(floating)
        let modal = LoomModalView.present(content(), size: NSSize(width: 200, height: 100), in: parent, style: style, animated: false)
        XCTAssertEqual(parent.subviews.last, floating)
        XCTAssertEqual(parent.subviews.firstIndex(of: modal.view), parent.subviews.firstIndex(of: floating)! - 1)
        let overlay = LoomModalView.present(content(), size: NSSize(width: 200, height: 100), in: parent, style: style, animated: false, options: .overlay)
        XCTAssertEqual(parent.subviews.last, overlay.view)
        [modal, overlay].forEach { $0.close(.noneDelayed(0)) }
        w.close()
    }

    func testContentBelowBackgroundSitsUnderTheDimCentredAndFadesIn() {
        let w = window()
        let parent = w.contentView!
        let page = content()
        let modal = LoomModalView.present(page, size: page.frame.size, in: parent, style: style, options: .contentBelowBackground)
        XCTAssertTrue(page.superview === parent)
        XCTAssertEqual(parent.subviews.firstIndex(of: page)! + 1, parent.subviews.firstIndex(of: modal.view))
        XCTAssertEqual(page.frame, NSRect(x: 150, y: 150, width: 200, height: 100))
        XCTAssertNil(modal.container.border)
        XCTAssertTrue(modal.container.clip.subviews.isEmpty)
        let fade = page.layer?.animation(forKey: "opacity") as? CASpringAnimation
        XCTAssertEqual((fade?.fromValue as? NSNumber)?.doubleValue ?? 0, 0.1, accuracy: 0.0001)
        XCTAssertEqual(Double(fade?.duration ?? 0) / Double(fade?.speed ?? 1), 0.4, accuracy: 0.0001)
        w.setContentSize(NSSize(width: 600, height: 400))
        parent.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        XCTAssertEqual(page.frame.origin, NSPoint(x: 200, y: 150))
        modal.resize(NSSize(width: 300, height: 120))
        XCTAssertEqual(page.frame, NSRect(x: 150, y: 140, width: 300, height: 120))
        modal.close(.noneDelayed(0))
        XCTAssertNil(page.superview)
        XCTAssertNil(modal.view.superview)
        w.close()
    }

    func testContentBelowBackgroundNeverMorphs() {
        let w = window()
        let source = content(NSSize(width: 60, height: 30))
        w.contentView!.addSubview(source)
        LoomModalMorphContext.register(image: image(), screenRect: CGRect(x: 120, y: 120, width: 60, height: 30))
        let modal = LoomModalView.present(content(), size: NSSize(width: 200, height: 100), in: w.contentView!, style: style, morphFrom: { [weak source] in source }, options: .contentBelowBackground)
        XCTAssertEqual(source.layer?.opacity ?? 0, 1)
        XCTAssertTrue(LoomModalMorphContext.hasSnapshot)
        modal.close(.noneDelayed(0))
        w.close()
    }

    func testRedirectMouseAfterClosingPassesHitsThroughTheDimAndContainer() {
        let w = window()
        let parent = w.contentView!
        let page = content()
        let modal = LoomModalView.present(page, size: page.frame.size, in: parent, style: style, animated: false, options: [.contentBelowBackground, .redirectMouseAfterClosing])
        XCTAssertNil(modal.view.hitTest(NSPoint(x: 10, y: 10)))
        XCTAssertNil(modal.view.hitTest(NSPoint(x: 250, y: 200)))
        let plain = LoomModalView.present(content(), size: NSSize(width: 200, height: 100), in: parent, style: style, animated: false)
        XCTAssertTrue(plain.view.hitTest(NSPoint(x: 10, y: 10)) === plain.view)
        [plain, modal].forEach { $0.close(.noneDelayed(0)) }
        w.close()
    }

    func testProgressEscapeUsesTheWindowHandlerOrderAndUnregistersOnClose() throws {
        let w = EscapeRoutingWindow(contentRect: NSRect(x: 100, y: 100, width: 500, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        defer { w.close() }
        w.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 400))
        LoomModalView.installWindowEscapeHandler = { window, handleEscape in
            (window as? EscapeRoutingWindow)?.installEscapeHandler(handleEscape)
        }
        let modal = try XCTUnwrap(LoomModalView.present(content(), size: NSSize(width: 200, height: 100), for: w, style: style, animated: false, options: .contentBelowBackground))
        var progressEscapes = 0
        modal.onEscape = {
            progressEscapes += 1
            return true
        }

        var otherModalEscapes = 0
        let removeOtherModal = w.installEscapeHandler { otherModalEscapes += 1 }
        w.sendEscape()
        XCTAssertEqual(otherModalEscapes, 1)
        XCTAssertEqual(progressEscapes, 0)
        XCTAssertFalse(modal.isClosing)

        removeOtherModal()
        w.sendEscape()
        XCTAssertEqual(progressEscapes, 1)
        XCTAssertFalse(modal.isClosing)

        modal.close(.noneDelayed(0))
        w.sendEscape()
        XCTAssertEqual(progressEscapes, 1)
    }

    func testEscapeGoesToTheInputMethodWhileComposing() {
        let w = window()
        defer { w.close() }
        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        let modal = LoomModalView.present(field, size: field.frame.size, in: w.contentView!, style: style, animated: false)
        defer { modal.close(.noneDelayed(0)) }
        var escapes = 0
        modal.onEscape = {
            escapes += 1
            return true
        }
        XCTAssertTrue(w.makeFirstResponder(field))
        field.setMarkedText("ka", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(modal.routeKey(53))
        XCTAssertEqual(escapes, 0)
        field.unmarkText()
        XCTAssertTrue(modal.routeKey(53))
        XCTAssertEqual(escapes, 1)
    }

    func testRedirectMouseAfterClosingDismissesWithoutConsumingTheKey() {
        let w = window()
        w.orderFront(nil)
        let modal = LoomModalView.present(content(), size: NSSize(width: 200, height: 100), in: w.contentView!, style: style, animated: false, options: [.contentBelowBackground, .redirectMouseAfterClosing])
        var closed = false
        modal.onDisappear = { closed = true }
        XCTAssertFalse(modal.routeKey(0))
        XCTAssertTrue(modal.isClosing)
        waitForModal { closed }
        XCTAssertTrue(closed)
        w.close()
    }

    func testMenuSnapshotMorphsTheNextModalOnce() {
        let w = window()
        LoomModalMorphContext.register(image: image(), screenRect: CGRect(x: 120, y: 120, width: 60, height: 30))
        let first = LoomModalView.present(content(), size: NSSize(width: 200, height: 100), in: w.contentView!, style: style, animated: false)
        XCTAssertTrue(LoomModalMorphContext.hasSnapshot, "a modal opened without animation leaves the snapshot")
        let second = LoomModalView.present(content(), size: NSSize(width: 200, height: 100), in: w.contentView!, style: style)
        XCTAssertFalse(LoomModalMorphContext.hasSnapshot)
        XCTAssertNil(LoomModalMorphContext.consumeSnapshot())
        [second, first].forEach { $0.close(.noneDelayed(0)) }
        w.close()
    }

    func testMenuOwnerBecomesTheMorphSourceOnce() {
        let w = window()
        w.orderFront(nil)
        let owner = LoomPresentationHost(frame: NSRect(x: 0, y: 0, width: 40, height: 40))
        w.contentView!.addSubview(owner)
        LoomModalMorphContext.registerOwner(owner)
        let modal = LoomModalView.present(content(), size: NSSize(width: 200, height: 100), in: w.contentView!, style: style)
        XCTAssertNil(LoomModalMorphContext.consumeOwner())
        XCTAssertEqual(owner.layer?.opacity ?? 1, 0, "the owner is held while the modal morphs out of it")
        modal.close(.noneDelayed(0))
        XCTAssertEqual(owner.layer?.opacity ?? 0, 1)
        w.close()
    }

    func testOwnerFilterAndClear() {
        let previous = LoomModalMorphContext.acceptsOwner
        defer { LoomModalMorphContext.acceptsOwner = previous }
        let w = window()
        let owner = content(NSSize(width: 40, height: 40))
        w.contentView!.addSubview(owner)
        LoomModalMorphContext.acceptsOwner = { _ in false }
        LoomModalMorphContext.registerOwner(owner)
        XCTAssertNil(LoomModalMorphContext.consumeOwner())
        LoomModalMorphContext.acceptsOwner = { _ in true }
        LoomModalMorphContext.registerOwner(owner)
        LoomModalMorphContext.clearOwner(owner)
        XCTAssertNil(LoomModalMorphContext.consumeOwner())
        w.close()
    }

    func testWithSourceNestsAndRestores() {
        let outer = NSView(), inner = NSView()
        LoomModalMorphContext.withSource({ outer }) {
            XCTAssertTrue(LoomModalMorphContext.current?() === outer)
            LoomModalMorphContext.withSource({ inner }) {
                XCTAssertTrue(LoomModalMorphContext.current?() === inner)
            }
            XCTAssertTrue(LoomModalMorphContext.current?() === outer)
        }
        XCTAssertNil(LoomModalMorphContext.current)
    }

    func testWindowAndParentRedirects() {
        let requested = window()
        let target = window(NSRect(x: 300, y: 300, width: 400, height: 300))
        let parent = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        target.contentView!.addSubview(parent)
        LoomModalView.windowRedirect = { [weak target] window in target ?? window }
        LoomModalView.parentViewRedirect = { [weak parent] _ in parent }
        let modal = LoomModalView.present(content(), size: NSSize(width: 100, height: 60), for: requested, style: style, animated: false)
        XCTAssertTrue(modal?.view.superview === parent)
        XCTAssertEqual(modal?.frame, parent.bounds)
        XCTAssertTrue(LoomModalView.hasModals(in: target))
        XCTAssertFalse(LoomModalView.hasModals(in: requested))
        LoomModalView.closeAll(in: target)
        XCTAssertTrue(modal?.isClosing == true)
        XCTAssertFalse(LoomModalView.hasModals(in: target))
        requested.close()
        target.close()
    }

    func testWindowTargetAppliesTheResolvedParentAndInset() throws {
        let requested = window()
        let target = window()
        defer {
            requested.close()
            target.close()
        }
        let parent = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        target.contentView!.addSubview(parent)
        LoomModalView.resolveWindowTarget = { requestedWindow in
            XCTAssertTrue(requestedWindow === requested)
            return .init(window: target, parent: parent, inset: 12, overlay: nil)
        }

        let modal = try XCTUnwrap(LoomModalView.present(content(), size: NSSize(width: 100, height: 60), for: requested, style: style, animated: false))
        defer { modal.close(.noneDelayed(0)) }
        XCTAssertTrue(modal.view.superview === parent)
        XCTAssertTrue(modal.isPresented(in: target))
        XCTAssertFalse(modal.isPresented(in: requested))
        XCTAssertEqual(modal.frame, parent.bounds.insetBy(dx: 12, dy: 12))
    }

    func testClosingOrdinaryWindowRemovesNoticeAndRunsDisappearanceOnce() throws {
        let w = window()
        let modal = try XCTUnwrap(LoomModalView.present(content(), size: NSSize(width: 100, height: 60), for: w, style: style, animated: false, options: .contentBelowBackground))
        var disappearCount = 0
        modal.onDisappear = { disappearCount += 1 }

        w.close()
        modal.close(.noneDelayed(0))
        XCTAssertEqual(disappearCount, 1)
        XCTAssertNil(modal.view.superview)
        XCTAssertNil(modal.content.superview)
        XCTAssertFalse(LoomModalView.hasModals(in: w))
    }

    func testChildWindowPresentsInAnOverlayAboveTheMainWindow() {
        let main = window(NSRect(x: 100, y: 100, width: 600, height: 450))
        let child = window(NSRect(x: 200, y: 150, width: 300, height: 250))
        main.orderFront(nil)
        child.orderFront(nil)
        main.addChildWindow(child, ordered: .above)
        LoomModalOverlayPresentation.presentationParent = { [weak main, weak child] window in window === child ? main : nil }
        weak var weakPresentation: LoomModalOverlayPresentation?
        weak var weakOverlayWindow: NSWindow?
        autoreleasepool {
            let modal = LoomModalView.present(content(), size: NSSize(width: 200, height: 100), for: child, style: style, animated: false)!
            let presentation = modal.overlayPresentation
            XCTAssertNotNil(presentation)
            XCTAssertTrue(modal.window === presentation?.window)
            XCTAssertTrue(presentation?.window.parent === child)
            XCTAssertEqual(presentation?.window.frame, main.convertToScreen(main.contentView!.frame))
            XCTAssertTrue(modal.isPresented(in: main))
            XCTAssertTrue(modal.isPresented(in: child))
            XCTAssertTrue(LoomModalView.hasModals(in: main))
            let second = LoomModalView.present(content(), size: NSSize(width: 100, height: 60), for: child, style: style, animated: false)!
            XCTAssertTrue(second.overlayPresentation === presentation)
            weakPresentation = presentation
            weakOverlayWindow = presentation?.window
            modal.close(.noneDelayed(0))
            XCTAssertNotNil(weakPresentation, "the overlay stays while a modal uses it")
            second.close(.noneDelayed(0))
        }
        waitForModal { weakPresentation == nil }
        XCTAssertNil(weakPresentation, "the overlay presentation is released with its last modal")
        XCTAssertFalse(child.childWindows?.contains { $0 === weakOverlayWindow } ?? false)
        main.close()
        child.close()
    }

    func testClosingTheSourceWindowDismissesItsOverlayModals() {
        let main = window(NSRect(x: 100, y: 100, width: 600, height: 450))
        let child = window(NSRect(x: 200, y: 150, width: 300, height: 250))
        main.orderFront(nil)
        child.orderFront(nil)
        LoomModalOverlayPresentation.presentationParent = { [weak main, weak child] window in window === child ? main : nil }
        weak var weakModal: LoomModalView?
        autoreleasepool {
            weakModal = LoomModalView.present(content(), size: NSSize(width: 200, height: 100), for: child, style: style, animated: false)
            child.close()
        }
        waitForModal { weakModal == nil }
        XCTAssertNil(weakModal)
        main.close()
    }

    func testPlainWindowGetsNoOverlay() {
        let w = window()
        w.orderFront(nil)
        let modal = LoomModalView.present(content(), size: NSSize(width: 200, height: 100), for: w, style: style, animated: false)
        XCTAssertNil(modal?.overlayPresentation)
        XCTAssertTrue(modal?.view.superview === w.contentView)
        modal?.close(.noneDelayed(0))
        w.close()
    }
}
