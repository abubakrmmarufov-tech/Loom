import AppKit
import LoomCompiler
import LoomCore
import LoomUI
import Metal
import XCTest

final class LoomContextInkTests: XCTestCase {
    func testArtworkMaskUsesOnlyTheNamedSubtreeAndTheGuideFrame() throws {
        let document = try LoomCompiler.compile("""
        ZStack(alignment: .topLeading) {
            Rect().fill("#00ff00").frame(width: 240, height: 140)
            ZStack(alignment: .topLeading) {
                Rect().frame(width: 128, height: 128).gradient(type: "radial", colors: ["white", "white", "clear"], stops: [0, 0.78, 1])
                    .offset(x: 10, y: 5).id("disc")
                ZStack {}.frame(width: 400, height: 400).offset(x: -80, y: -155).id("guide")
            }.frame(width: 240, height: 140).opacity(0)
        }.frame(width: 240, height: 140)
        """)
        let view = LoomView(document: document, theme: .light, frame: CGRect(x: 0, y: 0, width: 240, height: 140), trust: .app)
        let mask = try XCTUnwrap(view.artworkMask(source: "disc", placement: "guide"))
        XCTAssertEqual(mask.frame, CGRect(x: -80, y: -155, width: 400, height: 400))
        let bitmap = NSBitmapImageRep(cgImage: mask.contents as! CGImage)
        XCTAssertEqual(bitmap.pixelsWide, 128)
        XCTAssertEqual(bitmap.colorAt(x: 64, y: 64)?.alphaComponent, 1)
        XCTAssertEqual(bitmap.colorAt(x: 1, y: 1)?.alphaComponent, 0)
        let scaled = try XCTUnwrap(view.artworkImage(source: "disc", scale: 2))
        XCTAssertEqual(scaled.width, 256)
        XCTAssertNil(view.artworkImage(source: "disc", scale: 0))
        XCTAssertNil(view.artworkImage(source: "disc", scale: .infinity))
        XCTAssertNil(view.artworkMask(source: "unknown", placement: "guide"))
    }

    func testKernedArtworkUsesTheMeasuredWidth() throws {
        let document = try LoomCompiler.compile("""
        Text("Expires in 0:55").font(size: 12).kerning(-0.24).lineLimit(1)
        """)
        let ink = LoomContextInk(document: document)
        ink.prepare(state: [:], size: CGSize(width: CGFloat.infinity, height: CGFloat.infinity), theme: .light)
        let text = NSAttributedString(string: "Expires in 0:55", attributes: [.font: NSFont.systemFont(ofSize: 12), .kern: -0.24])
        XCTAssertEqual(ink.size, try XCTUnwrap(TextSystem.prepareSingleLine(text, maxWidth: 1000)).size)
    }

    func testAttributedLabelRetainsRunsAndSnapshotsDoNotChangeOnReuse() throws {
        let document = try LoomCompiler.compile("""
        meta pixelSnap = false
        ZStack(alignment: .topLeading) {
            Text("").color("label").frame(width: 60, height: 20).id("caption").offset(x: 6, y: 10)
        }.frame(width: 72, height: 40)
        """)
        let ink = LoomContextInk(document: document)
        var theme = LoomTheme.light
        theme.colors["label"] = NSColor.white.cgColor
        let label = NSMutableAttributedString(string: "Go 🪁", attributes: [.font: NSFont.boldSystemFont(ofSize: 12)])
        label.addAttribute(.underlineStyle, value: 1, range: NSRange(location: 0, length: 2))
        let size = CGSize(width: 72, height: 40)
        ink.prepare(state: [:], size: size, theme: theme, fonts: [:], labels: ["caption": LoomCoreTextBackend.Label(input: label)])
        let snapshot = try XCTUnwrap(ink.attachmentImage())
        let expectedLabel = NSMutableAttributedString(attributedString: label)
        expectedLabel.addAttribute(.foregroundColor, value: NSColor.white, range: NSRange(location: 0, length: label.length))
        let expected = NSImage(size: size, flipped: true) { _ in
            expectedLabel.draw(at: CGPoint(x: 6, y: 10))
            return true
        }
        label.mutableString.setString("changed")
        ink.prepare(state: [:], size: size, theme: theme)
        for scale: CGFloat in [1, 2] {
            let a = try pixels(scale: scale) { _ in snapshot.nsImage.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1) }
            let b = try pixels(scale: scale) { _ in expected.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1) }
            XCTAssertEqual(a, b)
        }
    }

    func testIntrinsicLineBoxAndBoundedRaster() throws {
        let document = try LoomCompiler.compile("""
        state label = ""
        ZStack {
            Text(label).font(size: 11, weight: "bold", design: "rounded").lineLimit(1).textAlign(.center)
        }.padding(h: 3, v: 2).background(.accent).cornerRadius(4)
        """)
        let ink = LoomContextInk(document: document)
        for label in ["NEW", "NOUVEAU", "НОВОЕ"] {
            ink.prepare(state: ["label": .string(label)], size: CGSize(width: CGFloat.infinity, height: CGFloat.infinity), theme: .light)
            let font = LoomTheme.light.font(FontSpec(size: 11, weight: "bold", design: 2))
            let text = NSAttributedString(string: label, attributes: [.font: font])
            let expected = try XCTUnwrap(TextSystem.prepareSingleLine(text, maxWidth: 1000))
            XCTAssertEqual(ink.size, CGSize(width: expected.size.width + 6, height: expected.size.height + 4))
            let image = try XCTUnwrap(ink.renderedImage(scale: 2))
            XCTAssertEqual(image.width, Int(ink.size.width * 2))
            XCTAssertEqual(image.height, Int(ink.size.height * 2))
        }
        XCTAssertNil(ink.renderedImage(scale: .infinity))
        XCTAssertNil(ink.renderedImage(scale: 10000))
        XCTAssertNil(ink.renderedImage(scale: 0))
    }

    func testDrawnCornersClampToTheBoxAndKeepTheBitmapStroke() throws {
        let document = try LoomCompiler.compile("""
        ZStack(alignment: .topLeading) {
            Rect().frame(width: 31, height: 17).background(.testInk).cornerRadius(100, curve: "drawn")
            Rect().frame(width: 31, height: 15).cornerRadius(2.5, curve: "drawn").border(.testInk, width: 1).offset(x: 36)
        }.fillWidth().fillHeight()
        """)
        var theme = LoomTheme.light
        theme.colors["testInk"] = NSColor.white.cgColor
        let ink = LoomContextInk(document: document)
        let bounds = CGRect(x: 0, y: 0, width: 72, height: 40)
        ink.prepare(state: [:], size: bounds.size, theme: theme)
        for scale: CGFloat in [1, 2] {
            let expected = try pixels(scale: scale) { context in
                context.saveGState()
                let rect = CGRect(x: 0, y: 0, width: 31, height: 17)
                context.beginTransparencyLayer(in: rect, auxiliaryInfo: nil)
                context.addPath(CGPath(roundedRect: rect, cornerWidth: 8.5, cornerHeight: 8.5, transform: nil))
                context.clip()
                context.setFillColor(NSColor.white.cgColor)
                context.fill(rect)
                context.endTransparencyLayer()
                context.restoreGState()
                context.setStrokeColor(NSColor.white.cgColor)
                context.addPath(CGPath(roundedRect: CGRect(x: 36.5, y: 0.5, width: 30, height: 14), cornerWidth: 2, cornerHeight: 2, transform: nil))
                context.strokePath()
            }
            XCTAssertEqual(try pixels(scale: scale) { context in XCTAssertTrue(ink.draw(in: context, dirtyRect: bounds)) }, expected)
        }
    }

    func testMirroredInkReportsTheUntransformedLayoutAndCornerRadii() throws {
        let document = try LoomCompiler.compile("""
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                Rect().frame(width: 8, height: 8).cornerRadius(topLeading: 4, bottomTrailing: 2, curve: "drawn")
                    .background("#00ff00").offset(x: 2).id("body")
            }.frame(width: 20, height: 10).offset(x: 4, y: 2).scale(x: -1, y: 1)
        }.frame(width: 28, height: 14)
        """)
        let ink = LoomContextInk(document: document)
        ink.prepare(state: [:], size: CGSize(width: CGFloat.infinity, height: CGFloat.infinity), theme: .light)
        let body = try XCTUnwrap(ink.geometry(of: "body"))
        XCTAssertEqual(body.frame, CGRect(x: 6, y: 2, width: 8, height: 8))
        XCTAssertEqual(body.topLeading, 4)
        XCTAssertEqual(body.bottomTrailing, 2)
        XCTAssertNil(ink.geometry(of: "absent"))
        let image = try XCTUnwrap(ink.renderedImage(scale: 1))
        XCTAssertEqual(NSBitmapImageRep(cgImage: image).colorAt(x: 18, y: 6)?.alphaComponent, 1)
        XCTAssertEqual(NSBitmapImageRep(cgImage: image).colorAt(x: 8, y: 6)?.alphaComponent, 0)
    }

    func testDestinationOutCutsThroughOverlappingFillsAndRestoresBlending() throws {
        let document = try LoomCompiler.compile("""
        ZStack(alignment: .topLeading) {
            Rect().frame(width: 24, height: 16).fill("#ffff00")
            Rect().frame(width: 12, height: 16).fill("#ff0000")
            Circle().frame(width: 16, height: 12).offset(x: 4, y: 2).fill("#000000").blend("destinationOut")
            Rect().frame(width: 2, height: 2).offset(x: 11, y: 7).fill("#ffffff")
        }.frame(width: 24, height: 16)
        """)
        let ink = LoomContextInk(document: document)
        ink.prepare(state: [:], size: CGSize(width: 24, height: 16), theme: .light)
        let image = NSBitmapImageRep(cgImage: try XCTUnwrap(ink.renderedImage(scale: 1)))
        for x in [8, 16] { XCTAssertEqual(image.colorAt(x: x, y: 8)?.alphaComponent, 0) }
        for x in [1, 12, 22] { XCTAssertEqual(image.colorAt(x: x, y: 8)?.alphaComponent, 1) }
    }

    func testIncrementalPathEraserMatchesFullReplayAndLeavesPreviousFrameIntact() throws {
        let document = try LoomCompiler.compile("""
        state base = true
        state erase = false
        ZStack(alignment: .topLeading) {
            if base { Rect().frame(width: 24, height: 11).fill("#ff0000") }
            if erase {
                Path("M4 4 Q12 8 20 4").contentMode("original").border("#000000", width: 4)
                    .lineCap("round").frame(width: 24, height: 16).blend("destinationOut")
                Path("M0 0H3V3H0Z").contentMode("original").fill("#00000080")
                    .frame(width: 24, height: 16).blend("destinationOut")
                Rect().frame(width: 2, height: 2).offset(x: 11, y: 5).fill("#ffffff")
            }
        }.frame(width: 24, height: 16)
        """)
        let ink = LoomContextInk(document: document)
        let size = CGSize(width: 24, height: 16)
        for scale in [1, 2] {
            func frame(_ base: Bool, _ erase: Bool, over previous: CGImage? = nil) throws -> CGImage {
                ink.prepare(state: ["base": .bool(base), "erase": .bool(erase)], size: size, theme: .light)
                return try XCTUnwrap(ink.renderedImage(scale: CGFloat(scale), over: previous))
            }
            let original = try frame(true, false)
            let result = try frame(false, true, over: original)
            let combined = try frame(true, true)
            XCTAssertEqual(try XCTUnwrap(result.dataProvider?.data) as Data, try XCTUnwrap(combined.dataProvider?.data) as Data)
            let pixels = NSBitmapImageRep(cgImage: result)
            XCTAssertEqual(pixels.colorAt(x: 4 * scale, y: 4 * scale)?.alphaComponent, 0)
            XCTAssertEqual(pixels.colorAt(x: 12 * scale, y: 6 * scale)?.alphaComponent, 1)
            XCTAssertEqual(try XCTUnwrap(pixels.colorAt(x: scale, y: scale)).alphaComponent, 0.5, accuracy: 0.01)
            XCTAssertEqual(NSBitmapImageRep(cgImage: original).colorAt(x: 4 * scale, y: 4 * scale)?.alphaComponent, 1)
            XCTAssertNil(ink.renderedImage(scale: CGFloat(3 - scale), over: original))
        }
    }

    func testRoundedFillAndClippedStripeMatchAppKitInTheOriginalContext() throws {
        let frame = CGRect(x: 4.25, y: 7.7, width: 57.5, height: 24.25)
        let accent = NSColor(srgbRed: 0.2, green: 0.5, blue: 0.8, alpha: 0.81)
        let document = try LoomCompiler.compile("""
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                Rect().frame(width: 3, height: 24.25).background(.testAccent)
            }.frame(width: 57.5, height: 24.25).offset(x: 4.25, y: 7.7)
                .background(color(.testBody, 0.25)).cornerRadius(3).clip()
        }.fillWidth().fillHeight()
        """)
        var theme = LoomTheme.light
        theme.colors["testAccent"] = accent.cgColor
        theme.colors["testBody"] = accent.withAlphaComponent(1).cgColor
        let ink = LoomContextInk(document: document)
        ink.prepare(state: [:], size: CGSize(width: 72, height: 40), theme: theme)

        for scale: CGFloat in [1, 2] {
            let expected = try pixels(scale: scale) { context in
                let path = NSBezierPath(roundedRect: frame, xRadius: 3, yRadius: 3)
                accent.withAlphaComponent(0.25).setFill()
                path.fill()
                path.addClip()
                accent.setFill()
                context.fill(CGRect(x: frame.minX, y: frame.minY, width: 3, height: frame.height))
            }
            let actual = try pixels(scale: scale) { context in
                XCTAssertTrue(ink.draw(in: context, dirtyRect: CGRect(x: 0, y: 0, width: 72, height: 40)))
            }
            XCTAssertEqual(actual, expected, "contextual paint at \(scale)×")
        }
    }

    func testPerCornerFillMatchesAppKitArcsAtTheDefaultFlatness() throws {
        let frame = CGRect(x: 6.5, y: 3.25, width: 17, height: 30.5)
        let accent = NSColor(srgbRed: 0.1, green: 0.45, blue: 0.95, alpha: 1)
        let document = try LoomCompiler.compile("""
        ZStack(alignment: .topLeading) {
            Rect().frame(width: 17, height: 30.5).offset(x: 6.5, y: 3.25)
                .cornerRadius(topLeading: 8.5, topTrailing: 0, bottomLeading: 8.5, bottomTrailing: 0)
                .background(.testAccent).pixelSnap(false)
        }.fillWidth().fillHeight()
        """)
        var theme = LoomTheme.light
        theme.colors["testAccent"] = accent.cgColor
        let ink = LoomContextInk(document: document)
        ink.prepare(state: [:], size: CGSize(width: 72, height: 40), theme: theme)

        for scale: CGFloat in [1, 2] {
            let expected = try pixels(scale: scale) { _ in
                let r: CGFloat = 8.5
                let path = NSBezierPath()
                path.move(to: NSPoint(x: frame.minX + r, y: frame.minY))
                path.line(to: NSPoint(x: frame.maxX, y: frame.minY))
                path.line(to: NSPoint(x: frame.maxX, y: frame.maxY))
                path.line(to: NSPoint(x: frame.minX + r, y: frame.maxY))
                path.appendArc(from: NSPoint(x: frame.minX, y: frame.maxY), to: NSPoint(x: frame.minX, y: frame.maxY - r), radius: r)
                path.line(to: NSPoint(x: frame.minX, y: frame.minY + r))
                path.appendArc(from: NSPoint(x: frame.minX, y: frame.minY), to: NSPoint(x: frame.minX + r, y: frame.minY), radius: r)
                path.close()
                accent.setFill()
                path.fill()
            }
            let actual = try pixels(scale: scale) { context in
                XCTAssertTrue(ink.draw(in: context, dirtyRect: CGRect(x: 0, y: 0, width: 72, height: 40)))
            }
            XCTAssertEqual(actual, expected, "per-corner fill at \(scale)×")
        }
    }

    func testStockContextInkUsesTheOriginalContextAndKeepsItsDisplayListOnNoOpUpdates() throws {
        let frame = CGRect(x: 5.5, y: 23, width: 3.5, height: 2.125)
        let accent = NSColor(srgbRed: 0.2, green: 0.5, blue: 0.8, alpha: 0.9)
        let document = try LoomCompiler.compile("""
        state visible = true
        ZStack(alignment: .topLeading) {
            if visible {
                Rect().frame(width: 3.5, height: 2.125).offset(x: 5.5, y: 23)
                    .background(.testAccent).cornerRadius(2)
            }
        }.fillWidth().fillHeight()
        """)
        var theme = LoomTheme.light
        theme.colors["testAccent"] = accent.cgColor
        let bounds = CGRect(x: 0, y: 0, width: 72, height: 40)
        let view = LoomView(document: document, theme: theme, frame: bounds, trust: .app, usesContextInk: true)
        for scale: CGFloat in [1, 2] {
            let expected = try pixels(scale: scale) { _ in
                accent.setFill()
                NSBezierPath(roundedRect: frame, xRadius: 2, yRadius: 2).fill()
            }
            let actual = try pixels(scale: scale) { _ in view.draw(bounds) }
            XCTAssertEqual(actual, expected)
        }
        XCTAssertTrue(view.layer?.sublayers?.isEmpty ?? true)
        let renders = view.renderPasses
        view.updateNow()
        XCTAssertEqual(view.renderPasses, renders)
        view.runtime.set("visible", .bool(false))
        view.updateNow()
        XCTAssertEqual(view.renderPasses, renders + 1)
        XCTAssertEqual(try pixels(scale: 1) { _ in view.draw(bounds) }, try pixels(scale: 1) { _ in })
    }

    func testStockContextInkDrawsTextWithTheThemeFont() throws {
        let accent = NSColor(srgbRed: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        let document = try LoomCompiler.compile("""
        ZStack(alignment: .topLeading) {
            Text("Hi").font(.body).color(.testAccent).offset(x: 4, y: 6)
        }.fillWidth().fillHeight()
        """)
        var theme = LoomTheme.light
        theme.colors["testAccent"] = accent.cgColor
        let bounds = CGRect(x: 0, y: 0, width: 72, height: 40)
        let view = LoomView(document: document, theme: theme, frame: bounds, trust: .app, usesContextInk: true)
        let font = theme.font(FontSpec(style: "body"))
        let expected = try pixels(scale: 2) { _ in
            NSAttributedString(string: "Hi", attributes: [.font: font, .foregroundColor: accent]).draw(at: CGPoint(x: 4, y: 6))
        }
        let actual = try pixels(scale: 2) { _ in view.draw(bounds) }
        XCTAssertNotEqual(actual, try pixels(scale: 2) { _ in })
        XCTAssertEqual(actual, expected)
    }

    func testAsymmetricInsetStrokeAndCircleMatchAppKitInTheOriginalContext() throws {
        let accent = NSColor(srgbRed: 0.2, green: 0.5, blue: 0.8, alpha: 0.81)
        let document = try LoomCompiler.compile("""
        ZStack(alignment: .topLeading) {
            Rect().frame(width: 57.5, height: 24.25)
                .cornerRadius(topLeading: 0, topTrailing: 8, bottomLeading: 0, bottomTrailing: 0)
                .border(.testAccent, width: 2).offset(x: 4.25, y: 7.7)
            Circle().frame(width: 8, height: 8).background(.testAccent).offset(x: 28.375, y: 3.7)
        }.fillWidth().fillHeight()
        """)
        var theme = LoomTheme.light
        theme.colors["testAccent"] = accent.cgColor
        let ink = LoomContextInk(document: document)
        ink.prepare(state: [:], size: CGSize(width: 72, height: 40), theme: theme)

        for scale: CGFloat in [1, 2] {
            let expected = try pixels(scale: scale) { _ in
                let inset = CGRect(x: 4.25, y: 7.7, width: 57.5, height: 24.25).insetBy(dx: 1, dy: 1)
                let path = NSBezierPath()
                path.move(to: CGPoint(x: inset.minX, y: inset.minY))
                path.line(to: CGPoint(x: inset.maxX - 7, y: inset.minY))
                path.appendArc(from: CGPoint(x: inset.maxX, y: inset.minY),
                               to: CGPoint(x: inset.maxX, y: inset.minY + 7), radius: 7)
                path.line(to: CGPoint(x: inset.maxX, y: inset.maxY))
                path.line(to: CGPoint(x: inset.minX, y: inset.maxY))
                path.close()
                path.lineWidth = 2
                accent.setStroke()
                path.stroke()
                accent.setFill()
                NSBezierPath(ovalIn: CGRect(x: 28.375, y: 3.7, width: 8, height: 8)).fill()
            }
            let actual = try pixels(scale: scale) { context in
                context.setLineCap(.round)
                context.setLineJoin(.round)
                context.setFlatness(1)
                XCTAssertTrue(ink.draw(in: context, dirtyRect: CGRect(x: 0, y: 0, width: 72, height: 40)))
            }
            XCTAssertEqual(actual, expected, "contextual stroke and ellipse at \(scale)×")
        }
    }

    func testOriginalPathSharesTheDrawingCoordinateSystem() throws {
        let document = try LoomCompiler.compile("""
        Path("M7 8L11 8L11 5").contentMode("original").border("#ff0000", width: 2)
            .lineCap("round").frame(width: 72, height: 40)
        """)
        let ink = LoomContextInk(document: document)
        ink.prepare(state: [:], size: CGSize(width: 72, height: 40), theme: .light)
        for scale: CGFloat in [1, 2] {
            let expected = try pixels(scale: scale) { context in
                context.setStrokeColor(NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).cgColor)
                context.setLineWidth(2)
                context.setLineCap(.round)
                context.move(to: CGPoint(x: 7, y: 8))
                context.addLine(to: CGPoint(x: 11, y: 8))
                context.addLine(to: CGPoint(x: 11, y: 5))
                context.strokePath()
            }
            let actual = try pixels(scale: scale) { context in
                XCTAssertTrue(ink.draw(in: context, dirtyRect: CGRect(x: 0, y: 0, width: 72, height: 40)))
            }
            XCTAssertEqual(actual, expected)
        }
    }

    func testVectorAndResolvedFontTextMatchAppKitAtFractionalCoordinates() throws {
        let accent = NSColor(srgbRed: 0.1, green: 0.48, blue: 0.76, alpha: 0.73)
        let font = NSFont.systemFont(ofSize: 17.5, weight: .semibold)
        let document = try LoomCompiler.compile("""
        ZStack(alignment: .topLeading) {
            Path("M0 3.3 L3.15 6.6 L9 0").border(.accentInk, width: 1.5)
                .lineCap("round").lineJoin("round").frame(width: 9, height: 6.6).offset(x: 4.25, y: 7.7)
            Text("◦").font(.resolved).color(.accentInk).offset(x: 19.375, y: 3.7)
        }.fillWidth().fillHeight()
        """)
        var theme = LoomTheme.light
        theme.colors["accentInk"] = accent.cgColor
        let ink = LoomContextInk(document: document)
        ink.prepare(state: [:], size: CGSize(width: 72, height: 40), theme: theme, fonts: ["resolved": font])
        for scale: CGFloat in [1, 2] {
            let expected = try pixels(scale: scale) { context in
                context.setStrokeColor(accent.cgColor)
                context.setLineWidth(1.5)
                context.setLineCap(.round)
                context.setLineJoin(.round)
                context.move(to: CGPoint(x: 4.25, y: 11))
                context.addLine(to: CGPoint(x: 7.4, y: 14.3))
                context.addLine(to: CGPoint(x: 13.25, y: 7.7))
                context.strokePath()
                NSAttributedString(string: "◦", attributes: [.font: font, .foregroundColor: accent])
                    .draw(at: CGPoint(x: 19.375, y: 3.7))
            }
            let actual = try pixels(scale: scale) { context in
                XCTAssertTrue(ink.draw(in: context, dirtyRect: CGRect(x: 0, y: 0, width: 72, height: 40)))
            }
            XCTAssertEqual(actual, expected, "contextual path and text at \(scale)×")
        }
    }

    func testRotatedTextPlacedByTextSizeTurnsAboutItsCentreLikeAppKit() throws {
        let accent = NSColor(srgbRed: 0.1, green: 0.48, blue: 0.76, alpha: 1)
        let font = NSFont.systemFont(ofSize: 14, weight: .bold)
        let document = try LoomCompiler.compile("""
        import text

        ZStack(alignment: .topLeading) {
            let mark = text.size("\u{201C}", ["size": 14, "weight": "bold"])
            Text("\u{201C}").font(size: 14, weight: "bold").color(.accentInk).pixelSnap(false)
                .frame(width: mark[0], height: mark[1]).rotation(180).offset(x: 50 - mark[0], y: 30 - mark[1])
        }.fillWidth().fillHeight()
        """)
        var theme = LoomTheme.light
        theme.colors["accentInk"] = accent.cgColor
        let ink = LoomContextInk(document: document)
        ink.prepare(state: [:], size: CGSize(width: 72, height: 40), theme: theme)
        let mark = NSAttributedString(string: "\u{201C}", attributes: [.font: font, .foregroundColor: accent])
        let size = mark.size()
        let box = CGRect(x: 50 - size.width, y: 30 - size.height, width: size.width, height: size.height)
        for scale: CGFloat in [1, 2] {
            let expected = try pixels(scale: scale) { context in
                context.translateBy(x: box.midX, y: box.midY)
                context.rotate(by: .pi)
                context.translateBy(x: -box.midX, y: -box.midY)
                mark.draw(at: box.origin)
            }
            let actual = try pixels(scale: scale) { context in
                XCTAssertTrue(ink.draw(in: context, dirtyRect: CGRect(x: 0, y: 0, width: 72, height: 40)))
            }
            XCTAssertEqual(actual, expected, "turned measured text at \(scale)×")
        }
    }

    func testGradientFillFollowsStateAndRunsTopToBottomInLoomSpace() throws {
        let document = try LoomCompiler.compile("""
        state w = 100
        ZStack(alignment: .topLeading) {
            Rect().frame(width: w, height: 40).gradient(colors: [.white, color(.white, 0)], start: [0.75, 0], end: [1, 0])
            Rect().frame(width: 100, height: 40).offset(y: 40).gradient(colors: ["#ff0000", "#0000ff"], angle: 90)
            Circle().frame(width: 20, height: 20).offset(x: 40, y: 80).gradient(colors: ["#00ff00", "#000000"], type: "radial")
        }.fillWidth().fillHeight()
        """)
        let ink = LoomContextInk(document: document)
        let size = CGSize(width: 100, height: 100)
        ink.prepare(state: [:], size: size, theme: .light)
        var image = try loomPixels(size) { XCTAssertTrue(ink.draw(in: $0, dirtyRect: CGRect(origin: .zero, size: size))) }
        assertPixel(image, 10, 20, [255, 255, 255, 255])
        assertPixel(image, 80, 20, [209, 209, 209, 255], tolerance: 8)
        assertPixel(image, 99, 20, [64, 64, 64, 255], tolerance: 8)
        assertPixel(image, 50, 41, [250, 0, 5, 255], tolerance: 8)
        assertPixel(image, 50, 78, [8, 0, 247, 255], tolerance: 10)
        assertPixel(image, 50, 90, [0, 250, 0, 255], tolerance: 12)
        assertPixel(image, 41, 81, background)
        ink.prepare(state: ["w": .int(50)], size: size, theme: .light)
        image = try loomPixels(size) { XCTAssertTrue(ink.draw(in: $0, dirtyRect: CGRect(origin: .zero, size: size))) }
        assertPixel(image, 20, 20, [255, 255, 255, 255])
        assertPixel(image, 70, 20, background)
    }

    func testRadialGradientIsCentredOnStartAndReachesEnd() throws {
        let document = try LoomCompiler.compile("""
        Rect().frame(width: 100, height: 50).gradient(colors: ["#ffffff", "#000000"], type: "radial", start: [0, 0], end: [1, 1])
        """)
        let ink = LoomContextInk(document: document)
        let size = CGSize(width: 100, height: 50)
        ink.prepare(state: [:], size: size, theme: .light)
        let image = try loomPixels(size) { XCTAssertTrue(ink.draw(in: $0, dirtyRect: CGRect(origin: .zero, size: size))) }
        assertPixel(image, 1, 1, [246, 246, 246, 255], tolerance: 8)
        assertPixel(image, 50, 1, [126, 126, 126, 255], tolerance: 8)
        assertPixel(image, 1, 25, [125, 125, 125, 255], tolerance: 8)
        assertPixel(image, 99, 49, [0, 0, 0, 255])
    }

    func testSubtreeAndShapeMasksKeepOnlyTheMaskAlpha() throws {
        let document = try LoomCompiler.compile("""
        ZStack(alignment: .topLeading) {
            Rect().frame(width: 40, height: 40).background("#ff0000").mask { Circle().frame(width: 40, height: 40).background(.white) }
            Rect().frame(width: 40, height: 40).background("#0000ff")
                .mask { Rect().frame(width: 40, height: 40).gradient(colors: [.white, color(.white, 0)], angle: 0) }.offset(x: 50)
            Rect().frame(width: 40, height: 20).offset(y: 50).background("#00ff00").mask("capsule")
            Rect().frame(width: 20, height: 20).offset(x: 50, y: 50).background("#00ff00").mask(path: "M0 0 L10 0 L10 20 L0 20 Z")
        }.fillWidth().fillHeight()
        """)
        let ink = LoomContextInk(document: document)
        let size = CGSize(width: 100, height: 80)
        ink.prepare(state: [:], size: size, theme: .light)
        let image = try loomPixels(size) { XCTAssertTrue(ink.draw(in: $0, dirtyRect: CGRect(origin: .zero, size: size))) }
        assertPixel(image, 20, 20, [255, 0, 0, 255])
        assertPixel(image, 2, 2, background)
        assertPixel(image, 37, 37, background)
        assertPixel(image, 52, 20, [0, 0, 250, 255], tolerance: 10)
        assertPixel(image, 88, 20, background, tolerance: 10)
        assertPixel(image, 20, 60, [0, 255, 0, 255])
        assertPixel(image, 1, 51, background)
        assertPixel(image, 55, 60, [0, 255, 0, 255])
        assertPixel(image, 65, 60, background)
    }

    func testGradientSubtreeMaskFadesTextOut() throws {
        let font = NSFont.systemFont(ofSize: 20, weight: .bold)
        let body = "Text(\"MMMMMMMMMMMMMMMMMMMMMMMM\").font(.resolved).color(.white).frame(width: 200, height: 30)"
        let plain = try LoomCompiler.compile("ZStack(alignment: .topLeading) { \(body) }.fillWidth().fillHeight()")
        let faded = try LoomCompiler.compile("""
        ZStack(alignment: .topLeading) {
            \(body).mask { Rect().frame(width: 200, height: 30).gradient(colors: [.white, color(.white, 0)], start: [0.6, 0], end: [0.9, 0]) }
        }.fillWidth().fillHeight()
        """)
        let size = CGSize(width: 200, height: 30)
        func render(_ document: Document) throws -> CGImage {
            let ink = LoomContextInk(document: document)
            ink.prepare(state: [:], size: size, theme: .light, fonts: ["resolved": font])
            return try loomPixels(size) { XCTAssertTrue(ink.draw(in: $0, dirtyRect: CGRect(origin: .zero, size: size))) }
        }
        let before = try render(plain), after = try render(faded)
        let a = try XCTUnwrap(before.dataProvider?.data as Data?), b = try XCTUnwrap(after.dataProvider?.data as Data?)
        var inked = 0
        for y in 0..<30 {
            for x in 0..<200 {
                let i = y * before.bytesPerRow + x * 4
                if x < 110 {
                    XCTAssertLessThanOrEqual(abs(Int(a[i]) - Int(b[i])), 2, "(\(x), \(y))")
                    if a[i] > 200 { inked += 1 }
                } else if x >= 185 {
                    XCTAssertEqual(Array(b[i..<(i + 4)]), background, "(\(x), \(y))")
                }
            }
        }
        XCTAssertGreaterThan(inked, 100)
        XCTAssertFalse((185..<200).allSatisfy { x in (0..<30).allSatisfy { y in a[y * before.bytesPerRow + x * 4] == background[0] } })
    }

    func testFrameInputsStayLocalEvenWhenTheSameNameIsReused() throws {
        let source = LoomContextInk(document: try LoomCompiler.compile("""
        state ink = "#ff0000"
        Rect().fill(ink).frame(width: 10, height: 8)
        """))
        let target = LoomContextInk(document: try LoomCompiler.compile("""
        Image("frame").contentMode(.fit).frame(width: 20, height: 20)
        """))
        let size = CGSize(width: 20, height: 20)
        for name in ["#ff0000", "#0000ff", "#ff0000"] {
            source.prepare(state: ["ink": .string(name)], size: CGSize(width: 10, height: 8), theme: .light)
            let input = try XCTUnwrap(source.renderedImage(scale: 1))
            target.prepare(state: [:], size: size, theme: .light, images: ["frame": input])
            let output = NSBitmapImageRep(cgImage: try XCTUnwrap(target.renderedImage(scale: 1)))
            XCTAssertEqual(output.colorAt(x: 10, y: 0)?.alphaComponent, 0)
            XCTAssertEqual(output.colorAt(x: 10, y: 10)?.redComponent, name == "#ff0000" ? 1 : 0)
        }
    }

    func testThemeImagesDrawUprightTintedAndAtTheirNaturalSize() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 8, width: 16, height: 8))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 8))
        let icon = try XCTUnwrap(context.makeImage())
        var theme = LoomTheme.light
        theme.images = { $0 == "inkProbe" ? icon : nil }
        theme.imageScale = 1
        theme.colors["testAccent"] = CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
        let document = try LoomCompiler.compile("""
        ZStack(alignment: .topLeading) {
            Image("inkProbe").frame(width: 16, height: 16)
            Image("inkProbe").frame(width: 16, height: 16).tint(.testAccent).offset(x: 20)
            Image("inkProbe").offset(x: 40)
        }.fillWidth().fillHeight()
        """)
        let ink = LoomContextInk(document: document)
        let size = CGSize(width: 60, height: 20)
        ink.prepare(state: [:], size: size, theme: theme)
        let image = try loomPixels(size) { XCTAssertTrue(ink.draw(in: $0, dirtyRect: CGRect(origin: .zero, size: size))) }
        assertPixel(image, 4, 2, [255, 0, 0, 255])
        assertPixel(image, 4, 13, [0, 0, 255, 255])
        assertPixel(image, 24, 2, [0, 255, 0, 255])
        assertPixel(image, 24, 13, [0, 255, 0, 255])
        assertPixel(image, 44, 2, [255, 0, 0, 255])
        assertPixel(image, 44, 13, [0, 0, 255, 255])
        assertPixel(image, 44, 18, background)
    }

    private let background: [UInt8] = [60, 60, 60, 255]

    private func loomPixels(_ size: CGSize, draw: (CGContext) -> Void) throws -> CGImage {
        let width = Int(size.width), height = Int(size.height)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0.18, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        defer { NSGraphicsContext.restoreGraphicsState() }
        draw(context)
        return try XCTUnwrap(context.makeImage())
    }

    private func assertPixel(_ image: CGImage, _ x: Int, _ y: Int, _ expected: [UInt8], tolerance: Int = 3, file: StaticString = #filePath, line: UInt = #line) {
        guard let data = image.dataProvider?.data as Data? else { return XCTFail("no pixels", file: file, line: line) }
        let offset = y * image.bytesPerRow + x * 4
        let got = Array(data[offset..<(offset + 4)])
        for (a, b) in zip(got, expected) where abs(Int(a) - Int(b)) > tolerance {
            return XCTFail("pixel (\(x), \(y)) is \(got), expected \(expected)", file: file, line: line)
        }
    }

    func testBareBitmapContextDrawsOnlyWhenTheCallerNamesItsOrientation() throws {
        let accent = NSColor(srgbRed: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        let document = try LoomCompiler.compile("""
        ZStack(alignment: .topLeading) {
            Rect().frame(width: 20, height: 10).offset(x: 4, y: 6).background(.testAccent).cornerRadius(3)
            Text("Hi").font(.body).color(.testAccent).offset(x: 30, y: 6)
        }.fillWidth().fillHeight()
        """)
        var theme = LoomTheme.light
        theme.colors["testAccent"] = accent.cgColor
        let font = theme.font(FontSpec(style: "body"))
        let ink = LoomContextInk(document: document)
        ink.prepare(state: [:], size: CGSize(width: 72, height: 40), theme: theme, fonts: ["body": font])
        let dirty = CGRect(x: 0, y: 0, width: 72, height: 40)
        let expected = try pixels(scale: 2) { context in
            XCTAssertTrue(ink.draw(in: context, dirtyRect: dirty))
        }
        var refused = true
        _ = try pixels(scale: 2, installsGraphicsContext: false) { context in
            refused = !ink.draw(in: context, dirtyRect: dirty)
        }
        XCTAssertTrue(refused)
        let actual = try pixels(scale: 2, installsGraphicsContext: false) { context in
            XCTAssertTrue(ink.draw(in: context, dirtyRect: dirty, flipped: false))
            XCTAssertNil(NSGraphicsContext.current)
        }
        XCTAssertNotEqual(actual, try pixels(scale: 2) { _ in })
        XCTAssertEqual(actual, expected)

        let paint = LoomContextPaint.group([
            .fill(.rect(CGRect(x: 4, y: 6, width: 20, height: 10)), .appKit(accent)),
            .text(LoomContextText(.init("Hi", font: font, color: accent.cgColor), at: CGPoint(x: 30, y: 6))),
            .prepared(ink),
        ])
        let paintExpected = try pixels(scale: 2) { context in XCTAssertTrue(paint.draw(in: context, dirtyRect: dirty)) }
        let paintActual = try pixels(scale: 2, installsGraphicsContext: false) { context in
            XCTAssertFalse(paint.draw(in: context, dirtyRect: dirty))
            XCTAssertTrue(paint.draw(in: context, dirtyRect: dirty, flipped: false))
        }
        XCTAssertEqual(paintActual, paintExpected)
    }

    func testStandaloneInkMeasuresTextLikeTheViewSoStacksPlaceItsNeighbours() throws {
        let accent = NSColor(srgbRed: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        let document = try LoomCompiler.compile("""
        VStack(spacing: 2) {
            HStack(spacing: 3) {
                Text("Hello").font(.body).color(.testAccent)
                Rect().frame(width: 6, height: 6).background(.testAccent)
            }
            Text("centred").font(.caption).color(.testAccent)
        }.fillWidth().fillHeight()
        """)
        var theme = LoomTheme.light
        theme.colors["testAccent"] = accent.cgColor
        let bounds = CGRect(x: 0, y: 0, width: 72, height: 40)
        let view = LoomView(document: document, theme: theme, frame: bounds, trust: .app, usesContextInk: true)
        let ink = LoomContextInk(document: document)
        ink.prepare(state: [:], size: bounds.size, theme: theme)
        let expected = try pixels(scale: 2) { _ in view.draw(bounds) }
        let actual = try pixels(scale: 2) { context in XCTAssertTrue(ink.draw(in: context, dirtyRect: bounds)) }
        XCTAssertNotEqual(actual, try pixels(scale: 2) { _ in })
        XCTAssertEqual(actual, expected)

        let wide = NSFont.systemFont(ofSize: 20)
        ink.prepare(state: [:], size: bounds.size, theme: theme, fonts: ["body": wide])
        var wideTheme = theme
        wideTheme.nativeFonts["body"] = wide
        let wideView = LoomView(document: document, theme: wideTheme, frame: bounds, trust: .app, usesContextInk: true)
        let wideExpected = try pixels(scale: 2) { _ in wideView.draw(bounds) }
        XCTAssertNotEqual(wideExpected, expected)
        XCTAssertEqual(try pixels(scale: 2) { context in XCTAssertTrue(ink.draw(in: context, dirtyRect: bounds)) }, wideExpected)
    }

    func testShadowsMatchCoreGraphicsAtEveryScale() throws {
        let box = "Rect().frame(width: 30, height: 16).background(\"#ffffff\").cornerRadius(4)"
        let dot = "ZStack { Circle().frame(width: 16, height: 16).fill(\"#ffffff\") }.frame(width: 30, height: 16)"
        let rounded = NSBezierPath(roundedRect: CGRect(x: 20, y: 10, width: 30, height: 16), xRadius: 4, yRadius: 4)
        let circle = NSBezierPath(ovalIn: CGRect(x: 27, y: 10, width: 16, height: 16))
        for (source, path, radius, x, y, opacity) in [
            (box + ".shadow(radius: 6, x: 3, y: 4, opacity: 0.5)", rounded, 6.0, 3.0, 4.0, 0.5),
            (box + ".shadow(6)", rounded, 6.0, 0.0, 2.0, 0.18),
            (dot + ".shadow(radius: 4, y: 5, opacity: 0.6, path: false)", circle, 4.0, 0.0, 5.0, 0.6),
        ] {
            let ink = try shadowInk(source)
            for scale: CGFloat in [1, 2] {
                let expected = try pixels(scale: scale) { context in
                    context.translateBy(x: 0, y: 40)
                    context.scaleBy(x: 1, y: -1)
                    context.setShadow(offset: CGSize(width: x * scale, height: -y * scale), blur: 2 * radius * scale, color: CGColor(gray: 0, alpha: opacity))
                    NSColor.white.setFill()
                    path.fill()
                }
                let actual = try pixels(scale: scale) { context in
                    context.translateBy(x: 0, y: 40)
                    context.scaleBy(x: 1, y: -1)
                    XCTAssertTrue(ink.draw(in: context, dirtyRect: CGRect(x: 0, y: 0, width: 72, height: 40), flipped: true))
                }
                XCTAssertLessThanOrEqual(zip(actual, expected).map { abs(Int($0) - Int($1)) }.max() ?? 255, 2, "\(source) at \(scale)x")
            }
        }
    }

    func testShadowKeepsItsSizeInAScaledAppKitContext() throws {
        let ink = try shadowInk("Rect().frame(width: 30, height: 16).background(\"#ffffff\").shadow(radius: 6, x: 8, y: 6, opacity: 1)")
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 144, pixelsHigh: 80, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 576, bitsPerPixel: 32))
        rep.size = NSSize(width: 72, height: 40)
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep)).cgContext
        context.translateBy(x: 0, y: 40)
        context.scaleBy(x: 1, y: -1)
        XCTAssertTrue(ink.draw(in: context, dirtyRect: CGRect(x: 0, y: 0, width: 72, height: 40), flipped: true))
        let expected = NSBitmapImageRep(cgImage: try XCTUnwrap(ink.renderedImage(scale: 2)))
        for (x, y) in [(110, 58), (62, 56), (45, 40), (10, 10)] {
            XCTAssertEqual(try XCTUnwrap(rep.colorAt(x: x, y: y)).alphaComponent, try XCTUnwrap(expected.colorAt(x: x, y: y)).alphaComponent, accuracy: 0.02, "\(x),\(y)")
        }
    }

    func testShadowSpreadsAsFarAsInCoreAnimation() throws {
        let document = try LoomCompiler.compile("""
        ZStack {
            Rect().frame(width: 80, height: 80).background("#ffffff").shadow(radius: 12, y: 0, opacity: 0.5)
        }.frame(width: 160, height: 160).background("#ffffff")
        """)
        let ink = LoomContextInk(document: document)
        let bounds = CGRect(x: 0, y: 0, width: 160, height: 160)
        ink.prepare(state: [:], size: bounds.size, theme: .light)
        let actual = NSBitmapImageRep(cgImage: try XCTUnwrap(ink.renderedImage(scale: 1, colorSpace: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))))

        let root = CALayer()
        root.frame = bounds
        root.backgroundColor = CGColor(gray: 1, alpha: 1)
        let box = CALayer()
        box.frame = CGRect(x: 40, y: 40, width: 80, height: 80)
        box.backgroundColor = CGColor(gray: 1, alpha: 1)
        box.shadowColor = CGColor(gray: 0, alpha: 1)
        box.shadowOpacity = 0.5
        box.shadowRadius = 12
        box.shadowOffset = .zero
        box.shadowPath = CGPath(rect: box.bounds, transform: nil)
        root.addSublayer(box)
        let expected = try coreAnimationImage(of: root)

        for distance in stride(from: 0, through: 28, by: 4) {
            let a = try XCTUnwrap(actual.colorAt(x: 120 + distance, y: 80)).redComponent
            let b = try XCTUnwrap(expected.colorAt(x: 120 + distance, y: 80)).redComponent
            XCTAssertEqual(a, b, accuracy: 0.04, "\(distance) px from the edge")
        }
    }

    private func coreAnimationImage(of layer: CALayer) throws -> NSBitmapImageRep {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw XCTSkip("no Metal device") }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: Int(layer.bounds.width), height: Int(layer.bounds.height), mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let renderer = CARenderer(mtlTexture: texture, options: [kCARendererColorSpace: space, kCARendererMetalCommandQueue: queue])
        renderer.layer = layer
        renderer.bounds = layer.bounds
        CATransaction.flush()
        renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        renderer.addUpdate(layer.bounds)
        renderer.render()
        renderer.endFrame()
        let done = try XCTUnwrap(queue.makeCommandBuffer())
        done.commit()
        done.waitUntilCompleted()
        let image = try XCTUnwrap(CIImage(mtlTexture: texture, options: [.colorSpace: space]))
        return NSBitmapImageRep(cgImage: try XCTUnwrap(CIContext().createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: space)))
    }

    private func shadowInk(_ source: String) throws -> LoomContextInk {
        let document = try LoomCompiler.compile("""
        ZStack(alignment: .topLeading) {
            \(source).offset(x: 20, y: 10)
        }.frame(width: 72, height: 40)
        """)
        let ink = LoomContextInk(document: document)
        ink.prepare(state: [:], size: CGSize(width: 72, height: 40), theme: .light)
        return ink
    }

    private func pixels(scale: CGFloat, installsGraphicsContext: Bool = true, draw: (CGContext) -> Void) throws -> Data {
        let width = Int(72 * scale)
        let height = Int(40 * scale)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0.18, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        guard installsGraphicsContext else {
            let previous = NSGraphicsContext.current
            NSGraphicsContext.current = nil
            defer { NSGraphicsContext.current = previous }
            draw(context)
            return try XCTUnwrap(context.makeImage()?.dataProvider?.data) as Data
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        defer { NSGraphicsContext.restoreGraphicsState() }
        draw(context)
        return try XCTUnwrap(context.makeImage()?.dataProvider?.data) as Data
    }
}
