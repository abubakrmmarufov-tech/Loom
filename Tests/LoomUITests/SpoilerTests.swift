import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class SpoilerTests: XCTestCase {
    func render(_ source: String) throws -> (LoomView, NSWindow) {
        let doc = try Document(data: LoomCompiler.compile(source).encoded())
        let view = LoomView(document: doc, theme: .light, frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.updateNow()
        return (view, window)
    }

    func text(_ view: LoomView) -> Element? {
        var out: Element?
        view.runtime.root.forEachDescendant { if $0.kind == .text, out == nil { out = $0 } }
        return out
    }

    func click(_ view: LoomView, _ p: CGPoint) {
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: view.convert(p, to: nil), modifierFlags: [], timestamp: 0, windowNumber: view.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        view.mouseDown(with: event(.leftMouseDown))
        view.mouseUp(with: event(.leftMouseUp))
    }

    func testResizeDuringRevealKeepsDustAndFadingGlyphsTogether() throws {
        let doc = try LoomCompiler.compile("""
        state wide = false
        VStack {
            Text("Code ||1234||").markdown(.rich).textAlign(.center).frame(width: wide ? 260 : 160, height: wide ? 52 : 28).id("line")
        }
        """)
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        view.updateNow()
        let layer = try XCTUnwrap(view.element(id: "line")?.renderObject as? TextLayer)
        let dust = try XCTUnwrap(layer.sublayers?.first { $0 is CAEmitterLayer })
        let initial = dust.frame
        layer.reveal()
        let overlay = try XCTUnwrap(layer.sublayers?.first { $0.contents != nil && $0.animation(forKey: "opacity") != nil })
        let original = overlay.frame
        let animation = try XCTUnwrap(overlay.animation(forKey: "opacity"))
        let fade = try XCTUnwrap(dust.animation(forKey: "opacity"))
        view.runtime.set("wide", .bool(true))
        view.updateNow()
        XCTAssertTrue(layer.revealed)
        XCTAssertEqual(layer.bounds.size, CGSize(width: 260, height: 52))
        XCTAssertEqual(dust.frame, initial.offsetBy(dx: 50, dy: 12))
        XCTAssertEqual(overlay.frame.midX, original.midX + 50)
        XCTAssertEqual(overlay.frame.midY, original.midY + 12)
        XCTAssertTrue(overlay.superlayer === layer)
        XCTAssertTrue(dust.superlayer === layer)
        XCTAssertEqual(dust.opacity, 0)
        XCTAssertTrue(overlay.animation(forKey: "opacity") === animation)
        XCTAssertTrue(dust.animation(forKey: "opacity") === fade)
        let resized = try XCTUnwrap(overlay.contents as AnyObject?)
        layer.layoutContent()
        XCTAssertTrue(overlay.contents as AnyObject? === resized)
        view.runtime.set("wide", .bool(false))
        view.updateNow()
        XCTAssertEqual(dust.frame, initial)
        XCTAssertEqual(overlay.frame, original)
        XCTAssertTrue(overlay.animation(forKey: "opacity") === animation)
        let raster = try XCTUnwrap(overlay.contents as AnyObject?)
        layer.bounds.size.width += 20
        layer.layoutContent()
        XCTAssertTrue(overlay.contents as AnyObject? === raster)
        XCTAssertEqual(overlay.frame.midX, original.midX + 10)
        XCTAssertEqual(dust.frame, initial.offsetBy(dx: 10, dy: 0))
        layer.contentsScale *= 2
        layer.layoutContent()
        XCTAssertEqual(overlay.contentsScale, layer.contentsScale)
        XCTAssertFalse(overlay.contents as AnyObject? === raster)
        XCTAssertTrue(overlay.animation(forKey: "opacity") === animation)
    }

    func testImageSpansDrawOnlyInTheirOwnSpoilerPass() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 24, height: 24, bitsPerComponent: 8, bytesPerRow: 128, space: LoomRasterSpace.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        let icon = try XCTUnwrap(context.makeImage())
        var theme = LoomTheme.light
        theme.imageScale = 2
        theme.images = { _ in icon }
        let doc = try LoomCompiler.compile("""
        state label = []
        VStack { Text(spans: label).frame(width: 240, height: 32).id("label") }
        """)
        func spans(_ secret: String, _ visible: String) -> Value {
            .list([
                .record(["text": .string("#"), "image": .string(secret), "spoiler": .bool(true)]),
                .record(["text": .string("    ")]),
                .record(["text": .string("#"), "image": .string(visible)])
            ])
        }
        let view = LoomView(document: doc, theme: theme, initialState: ["label": spans("a", "b")], frame: NSRect(x: 0, y: 0, width: 260, height: 44))
        view.updateNow()
        let layer = try XCTUnwrap(view.element(id: "label")?.renderObject as? TextLayer)
        let box = try XCTUnwrap(layer.box)
        let rects = try box.embeddedRects(box.images.map { $0.range }).map { try XCTUnwrap($0) }
        XCTAssertEqual(rects.count, 2)
        func alphas(_ mode: TextBox.SpoilerMode) throws -> [UInt8] {
            let raster = try XCTUnwrap(TextRasterizer.draw(box, color: CGColor(gray: 0, alpha: 1), size: box.size, scale: 2, inset: Insets(), align: .start, space: LoomRasterSpace.sRGB, spoiler: mode))
            let data = try XCTUnwrap(raster.dataProvider?.data as Data?)
            return rects.map { rect in
                let x = Int((rect.midX + TextLayer.outset.width) * 2)
                let y = Int((rect.midY + TextLayer.outset.height) * 2)
                return data[y * raster.bytesPerRow + x * 4 + 3]
            }
        }
        XCTAssertEqual(try alphas(.hidden), [0, 255])
        XCTAssertEqual(try alphas(.only), [255, 0])
        XCTAssertEqual(try alphas(.shown), [255, 255])
        layer.reveal()
        let overlay = try XCTUnwrap(layer.sublayers?.first { $0.contents != nil && $0.animation(forKey: "opacity") != nil })
        view.runtime.set("label", spans("a", "c"))
        view.updateNow()
        XCTAssertTrue(layer.revealed)
        XCTAssertTrue(overlay.superlayer === layer)
        view.runtime.set("label", spans("d", "c"))
        view.updateNow()
        XCTAssertFalse(layer.revealed)
        XCTAssertNil(overlay.superlayer)
        XCTAssertEqual(layer.sublayers?.first { $0 is CAEmitterLayer }?.opacity, 1)
    }

    func testRichMarkdownAndSpansMarkSpoilers() throws {
        let r = LoomRichMarkdown.parse("code ||1234|| and \\|| a || lone")
        XCTAssertEqual(r.string, "code 1234 and || a || lone")
        XCTAssertEqual(r.spoilers, [NSRange(location: 5, length: 4)])
        let doc = try LoomCompiler.compile("Text { Span(\"a \"); Span(\"b\").spoiler(); Span(\"c\").spoiler().bold() }")
        let spans = doc.nodes.lazy.compactMap { $0.props.first { $0.key == .spans }?.value }.first
        guard case let .constant(list)? = spans else { return XCTFail("spans fold") }
        XCTAssertTrue(LoomSpans.hasSpoiler(list))
        XCTAssertEqual(LoomSpans.parse(list).spoilers, [NSRange(location: 2, length: 2)], "adjacent spoiler runs merge")
    }

    func testHiddenSpoilerHasDustAndClickRevealsIt() throws {
        let (view, window) = try render("VStack { Text(\"Your code is ||123456||, keep it\").markdown(.rich).padding(leading: 10, top: 10) }")
        let e = try XCTUnwrap(text(view))
        let box = try XCTUnwrap(e.textLayout as? TextBox)
        XCTAssertEqual(box.spoilers, [NSRange(location: 13, length: 6)])
        XCTAssertFalse(Flattener.isFlattenable(e), "spoiler text keeps its own layer")
        let layer = try XCTUnwrap(e.renderObject as? TextLayer)
        let dust = layer.sublayers?.compactMap { $0 as? CAEmitterLayer } ?? []
        XCTAssertEqual(dust.count, 1)
        let rect = box.spoilerRects()[0]
        XCTAssertEqual(rect.minY, box.origins[0].y - box.lineHeight + 2)
        XCTAssertEqual(dust[0].frame.minX, rect.minX + 10, accuracy: 0.01)
        XCTAssertEqual(dust[0].emitterCells?.first?.birthRate ?? 0, Float((rect.width - 4) * (rect.height - 4)) * 0.35, accuracy: 0.5)
        XCTAssertEqual(dust[0].speed, 0, "dust is frozen while the window is not key")
        let frame = view.frameInRoot(e)
        let inside = CGPoint(x: frame.minX + 10 + rect.midX, y: frame.minY + 10 + rect.midY)
        XCTAssertEqual(view.textCursor(at: inside), .pointingHand)
        click(view, CGPoint(x: frame.minX + 12, y: inside.y))
        XCTAssertFalse(layer.revealed, "a click outside the spoiler keeps it hidden")
        click(view, inside)
        XCTAssertTrue(layer.revealed)
        XCTAssertNil(view.spoiler(at: inside))
        XCTAssertEqual(layer.sublayers?.compactMap { $0 as? CAEmitterLayer }.first?.animation(forKey: "opacity")?.duration, 0.2)
        view.runtime.set("unused", .int(1))
        view.updateNow()
        XCTAssertTrue(layer.revealed, "an update with the same text keeps it revealed")
        _ = window
    }

    func testAClickRevealRunsTheTextActionOnceSoTheDocumentKeepsIt() throws {
        let (view, window) = try render("""
        state shown = false
        state reveals = 0
        state phases = ""
        VStack {
            Text(spans: [["text": "Code "], ["text": "123456", "spoiler": !shown]]).id("code")
        }.padding(leading: 10, top: 10).onTextAction {
            phases = phases + phase + ":" + id + ";"
            if phase == "reveal" { shown = true reveals += 1 }
        }
        """)
        let e = try XCTUnwrap(view.element(id: "code"))
        let box = try XCTUnwrap(e.textLayout as? TextBox)
        let rect = box.spoilerRects()[0]
        let frame = view.frameInRoot(e)
        let inside = CGPoint(x: frame.minX + rect.midX, y: frame.minY + rect.midY)
        click(view, CGPoint(x: frame.minX + 2, y: inside.y))
        XCTAssertEqual(view.runtime.value(of: "reveals"), .int(0), "a click beside the spoiler reveals nothing")
        click(view, inside)
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "reveals"), .int(1))
        XCTAssertEqual(view.runtime.value(of: "phases"), .string("reveal:spoiler;"))
        XCTAssertEqual((view.element(id: "code")?.textLayout as? TextBox)?.spoilers, [], "the document drops the spoiler once it is shown")
        click(view, inside)
        XCTAssertEqual(view.runtime.value(of: "reveals"), .int(1), "a revealed text reports nothing again")
        _ = window
    }

    func testReplacingTextDuringRevealRetiresOnlyTheOldSpoiler() throws {
        let doc = try LoomCompiler.compile("""
        state message = "Code ||123456||"
        VStack { Text(message).markdown(.rich).id("message") }
        """)
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 300, height: 80))
        view.updateNow()
        let layer = try XCTUnwrap(view.element(id: "message")?.renderObject as? TextLayer)
        let dust = try XCTUnwrap(layer.sublayers?.first { $0 is CAEmitterLayer })
        layer.reveal()
        let overlay = try XCTUnwrap(layer.sublayers?.first { $0.contents != nil && $0.animation(forKey: "opacity") != nil })
        layer.layoutContent()
        XCTAssertTrue(overlay.superlayer === layer)
        XCTAssertTrue(dust.superlayer === layer)
        view.runtime.set("message", .string("Code ||654321||"))
        view.updateNow()
        XCTAssertTrue(view.element(id: "message")?.renderObject === layer)
        XCTAssertFalse(layer.revealed)
        XCTAssertNil(overlay.superlayer)
        XCTAssertNil(dust.superlayer)
        XCTAssertEqual(layer.sublayers?.filter { $0 is CAEmitterLayer }.count, 1)
        layer.reveal()
        XCTAssertTrue(layer.revealed)
        XCTAssertEqual(layer.sublayers?.filter { $0.contents != nil && $0.animation(forKey: "opacity") != nil }.count, 1)
    }

    func testRecyclingDuringRevealDetachesTheFadingDustImmediately() throws {
        let doc = try LoomCompiler.compile("""
        state show = true
        VStack { if show { Text("Code ||123456||").markdown(.rich).id("message") } }
        """)
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 300, height: 80))
        view.updateNow()
        let layer = try XCTUnwrap(view.element(id: "message")?.renderObject as? TextLayer)
        let dust = try XCTUnwrap(layer.sublayers?.first { $0 is CAEmitterLayer })
        layer.reveal()
        XCTAssertNotNil(dust.animation(forKey: "opacity"))
        view.runtime.set("show", .bool(false))
        view.updateNow()
        XCTAssertNil(layer.superlayer)
        XCTAssertNil(dust.superlayer)
        XCTAssertTrue(layer.sublayers?.isEmpty ?? true)
    }

    func testDisabledSpoilerTextPassesClicksToItsRow() throws {
        let (view, window) = try render("state taps = 0\nVStack { HStack { Text(\"Your code is ||123456||, keep it\").markdown(.rich).disabled(true) }.padding(10).onTap { taps = taps + 1 } }")
        let e = try XCTUnwrap(text(view))
        let box = try XCTUnwrap(e.textLayout as? TextBox)
        let layer = try XCTUnwrap(e.renderObject as? TextLayer)
        let rect = box.spoilerRects()[0]
        let frame = view.frameInRoot(e)
        let inside = CGPoint(x: frame.minX + rect.midX, y: frame.minY + rect.midY)
        XCTAssertNil(view.spoiler(at: inside))
        XCTAssertNotEqual(view.textCursor(at: inside), .pointingHand)
        click(view, inside)
        XCTAssertFalse(layer.revealed, "a disabled text keeps its spoilers hidden")
        XCTAssertEqual(view.runtime.value(of: "taps"), .int(1), "the click reaches the row")
        _ = window
    }

    func testRendererFreezesAndThawsDustWithKeyState() throws {
        let (view, window) = try render("VStack { Text(\"a ||b c d e|| f\").markdown(.rich) }")
        let layer = try XCTUnwrap(text(view)?.renderObject as? TextLayer)
        let dust = try XCTUnwrap(layer.sublayers?.compactMap { $0 as? CAEmitterLayer }.first)
        view.renderer.dustFrozen = false
        XCTAssertEqual(dust.speed, 1)
        view.renderer.dustFrozen = true
        XCTAssertEqual(dust.speed, 0)
        _ = window
    }

    func testShimmerMaskMatchesTextViewShimmer() throws {
        let (view, window) = try render("state on = true\nVStack { Text(\"Thinking\").mask(on ? \"shimmer\" : \"\") }")
        let e = try XCTUnwrap(text(view))
        XCTAssertFalse(Flattener.isFlattenable(e))
        let layer = try XCTUnwrap(e.renderObject as? TextLayer)
        let mask = try XCTUnwrap(layer.mask as? CAGradientLayer)
        XCTAssertEqual(mask.frame, layer.bounds.insetBy(dx: -2, dy: -3))
        XCTAssertEqual(mask.locations, [0, 0.15, 0.3])
        let a = try XCTUnwrap(mask.animation(forKey: "textShimmer") as? CABasicAnimation)
        XCTAssertEqual(a.keyPath, "locations")
        XCTAssertEqual(a.duration, 1.6)
        XCTAssertEqual(a.repeatCount, .infinity)
        view.runtime.set("on", .bool(false))
        view.updateNow()
        XCTAssertNil(layer.mask)
        _ = window
    }

    func testShimmersStayOnTheirLayersOutOfAWindow() throws {
        let (view, window) = try render("""
        VStack {
            Text("Thinking").mask("shimmer").id("shimmer")
            Text("Sending").mask("pending").id("pending")
            Rect().frame(width: 80, height: 12).gradient(type: "shimmer", colors: ["#00000020", "#FFFFFF80"], band: 40, duration: 1.2).id("skeleton")
        }
        """)
        func layer(_ id: String) throws -> CALayer { try XCTUnwrap(view.element(id: id)?.renderObject as? CALayer) }
        func band(in layer: CALayer) -> CALayer? {
            layer is LoomShimmerBandLayer ? layer : layer.sublayers?.lazy.compactMap { band(in: $0) }.first
        }
        let animations = [
            try layer("shimmer").mask?.animation(forKey: LoomShimmerMask.animationKey),
            try layer("pending").mask?.animation(forKey: LoomPendingMask.animationKey),
            try band(in: layer("skeleton"))?.animation(forKey: LoomShimmer.animationKey),
        ]
        for animation in animations {
            XCTAssertFalse(try XCTUnwrap(animation).isRemovedOnCompletion)
        }
        _ = window
    }

    func testSpoilerViewIsFreed() throws {
        weak var weakView: LoomView?
        weak var weakLayer: CALayer?
        try autoreleasepool {
            let (view, window) = try render("VStack { Text(\"a ||b|| c\").markdown(.rich) }")
            weakView = view
            weakLayer = text(view)?.renderObject as? CALayer
            let e = try XCTUnwrap(text(view))
            let rect = (e.textLayout as! TextBox).spoilerRects()[0]
            let frame = view.frameInRoot(e)
            click(view, CGPoint(x: frame.minX + rect.midX, y: frame.minY + rect.midY))
            window.contentView = nil
            window.close()
        }
        let end = Date().addingTimeInterval(0.5)
        while Date() < end, weakView != nil || weakLayer != nil { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertNil(weakView)
        XCTAssertNil(weakLayer)
    }
}
