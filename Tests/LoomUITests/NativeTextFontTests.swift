import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class NativeTextFontTests: XCTestCase {
    private final class Window: NSWindow {
        var rasterScale: CGFloat = 1
        override var backingScaleFactor: CGFloat { rasterScale }
    }

    private let frame = NSRect(x: 0, y: 0, width: 270, height: 150)
    private let source = """
    state title = "Quarterly report.pdf"
    VStack(alignment: .leading) {
        Text(title).font("fileTitle").font(size: 13, weight: .medium).id("file")
        Text(title).font(size: 13, weight: .medium).id("plain")
        Text(title).font("fileTitle").font(size: 14).id("otherSize")
        Text(title).font("fileTitle").font(size: 13).lineHeight(points: 32).id("explicitPoints")
        Text(title).font("fileTitle").font(size: 13).lineHeight(multiple: 2).id("explicitMultiple")
    }
    """

    private func mount(_ theme: LoomTheme, scale: CGFloat, documentSource: String? = nil) throws -> (LoomView, Window) {
        let document = try Document(data: LoomCompiler.compile(documentSource ?? source, trust: .app).encoded())
        let view = LoomView(document: document, context: .init(theme: theme, localize: { $0 }), frame: frame, trust: .app, rendersInitially: false)
        view.shapesOffMain = false
        let window = Window(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.rasterScale = scale
        window.contentView = view
        view.adoptBacking(of: window)
        view.updateNow()
        return (view, window)
    }

    private func box(_ view: LoomView, _ id: String) throws -> TextBox {
        try XCTUnwrap(view.element(id: id)?.textLayout as? TextBox, id)
    }

    private func font(_ box: TextBox) throws -> String {
        let line = try XCTUnwrap(box.lines.first)
        let run = try XCTUnwrap((CTLineGetGlyphRuns(line) as? [CTRun])?.first)
        let attributes = CTRunGetAttributes(run) as NSDictionary
        let font = try XCTUnwrap(attributes[kCTFontAttributeName as NSString]) as! CTFont
        return CTFontCopyPostScriptName(font) as String
    }

    private func snapshot(_ view: LoomView, _ scale: CGFloat) throws -> Data {
        view.layoutSubtreeIfNeeded()
        CATransaction.flush()
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(frame.width * scale), pixelsHigh: Int(frame.height * scale),
                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                 bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = frame.size
        view.cacheDisplay(in: frame, to: bitmap)
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    func testClippedNativeTextHasNoEllipsis() throws {
        var theme = LoomTheme.light
        theme.nativeFonts["fileTitle"] = .systemFont(ofSize: 13)
        let (view, window) = try mount(theme, scale: 2, documentSource: """
        VStack {
            Text("Quarterly report with a very long file name.pdf").font("fileTitle").lineBreak(.clip).lineLimit(1).frame(width: 90).id("clip")
        }
        """)
        defer { window.contentView = nil }
        let line = try XCTUnwrap(try box(view, "clip").lines.first)
        XCTAssertLessThan(CTLineGetStringRange(line).length, 47)
        var character: UniChar = 0x2026
        var ellipsis: CGGlyph = 0
        for run in try XCTUnwrap(CTLineGetGlyphRuns(line) as? [CTRun]) {
            let font = try XCTUnwrap((CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName as NSString]) as! CTFont
            XCTAssertTrue(CTFontGetGlyphsForCharacters(font, &character, &ellipsis, 1))
            var glyphs = [CGGlyph](repeating: 0, count: CTRunGetGlyphCount(run))
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            XCTAssertFalse(glyphs.contains(ellipsis))
        }
    }

    func testRichNativeTruncationUsesInkFromTheVisibleSpan() throws {
        let typeface = try XCTUnwrap(NSFont(name: "AvenirNext-Regular", size: 13))
        var theme = LoomTheme.light
        theme.nativeFonts["nativeCaption"] = typeface
        let document = try Document(data: LoomCompiler.compile("""
        state spans = []
        Text(spans: spans).font("nativeCaption").color("#0000ffff").lineLimit(1).frame(maxWidth: 125).id("caption")
        """, trust: .app).encoded())
        let context = LoomUIContext(theme: theme, localize: { $0 })
        let spans: Value = .list([
            .record(["text": .string("Heading: "), "color": .string("#ff0000ff")]),
            .record(["text": .string("A long colored preview that needs truncation"), "color": .string("#008000ff")])
        ])
        let view = LoomView(document: document, context: context, initialState: ["spans": spans], frame: frame, trust: .app, rendersInitially: false)
        view.shapesOffMain = false
        view.updateNow()

        var ellipsis: UniChar = 0x2026
        var expectedGlyph: CGGlyph = 0
        XCTAssertTrue(CTFontGetGlyphsForCharacters(typeface, &ellipsis, &expectedGlyph, 1))

        func tokenColor() throws -> NSColor {
            let caption = try box(view, "caption")
            XCTAssertTrue(caption.truncated)
            let line = try XCTUnwrap(caption.lines.first)
            let runs = try XCTUnwrap(CTLineGetGlyphRuns(line) as? [CTRun])
            let token = try XCTUnwrap(runs.first { run in
                guard CTRunGetGlyphCount(run) == 1 else { return false }
                var glyph: CGGlyph = 0
                CTRunGetGlyphs(run, CFRange(location: 0, length: 1), &glyph)
                return glyph == expectedGlyph
            })
            let ink = try XCTUnwrap(caption.runInk(CTRunGetAttributes(token) as NSDictionary))
            return try XCTUnwrap(NSColor(cgColor: ink)?.usingColorSpace(.sRGB))
        }

        let spanColor = try tokenColor()
        XCTAssertEqual(spanColor.redComponent, 0, accuracy: 0.01)
        XCTAssertEqual(spanColor.greenComponent, 128.0 / 255.0, accuracy: 0.01)
        XCTAssertEqual(spanColor.blueComponent, 0, accuracy: 0.01)

        theme.setNativeRichTruncationInk(NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1).cgColor, for: "nativeCaption")
        view.theme = theme
        view.updateNow()
        let explicitColor = try tokenColor()
        XCTAssertEqual(explicitColor.redComponent, 0, accuracy: 0.01)
        XCTAssertEqual(explicitColor.greenComponent, 0, accuracy: 0.01)
        XCTAssertEqual(explicitColor.blueComponent, 1, accuracy: 0.01)
    }

    func testRichNativeMixedScriptUsesTheCoreTextRunBaselines() throws {
        var theme = LoomTheme.light
        theme.nativeFonts["nativeCaption"] = .systemFont(ofSize: 13)
        let document = try Document(data: LoomCompiler.compile("""
        state spans = []
        Text(spans: spans).font("nativeCaption").lineLimit(1).frame(maxWidth: 223).id("caption")
        """, trust: .app).encoded())
        let spans: Value = .list([
            .record(["text": .string("You: "), "color": .string("#ff0000ff")]),
            .record(["text": .string("آخر تحديث في قائمة المواضيع ونتائج عمل الفريق"), "color": .string("#008000ff")])
        ])
        let view = LoomView(document: document, context: .init(theme: theme, localize: { $0 }),
                            initialState: ["spans": spans], frame: frame, trust: .app, rendersInitially: false)
        view.shapesOffMain = false
        view.updateNow()
        let caption = try box(view, "caption")
        let ink = NSColor.black.cgColor
        let width = 480
        let height = 60

        func raster(_ draw: (CGContext) -> Void) throws -> Data {
            let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.translateBy(x: 0, y: CGFloat(height))
            ctx.scaleBy(x: 2, y: -2)
            draw(ctx)
            return Data(bytes: try XCTUnwrap(ctx.data), count: width * height * 4)
        }

        let expected = try raster { ctx in
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.setAllowsFontSubpixelPositioning(true)
            ctx.setShouldSubpixelPositionFonts(true)
            ctx.setAllowsFontSmoothing(false)
            ctx.setShouldSmoothFonts(false)
            ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            ctx.setFillColor(ink)
            for (line, origin) in zip(caption.lines, caption.origins) {
                for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                    ctx.textPosition = origin
                    CTRunDraw(run, ctx, CFRange(location: 0, length: 0))
                }
            }
        }
        XCTAssertFalse(expected.allSatisfy { $0 == 0 })
        XCTAssertEqual(try raster { caption.draw(in: $0, color: ink, height: caption.size.height, backingScale: 2) }, expected)
    }

    func testNaturalRichAlignmentUsesVisibleGlyphDirection() throws {
        var theme = LoomTheme.light
        theme.nativeFonts["nativeCaption"] = .systemFont(ofSize: 13)
        let (view, window) = try mount(theme, scale: 2, documentSource: """
        state spans = []
        VStack {
            Text(spans: spans).font("nativeCaption").lineLimit(1).textAlign(.leading).frame(maxWidth: 135).id("leading")
            Text(spans: spans).font("nativeCaption").lineLimit(1).textAlign(.trailing).frame(maxWidth: 135).id("trailing")
            Text(spans: spans).font("nativeCaption").lineLimit(1).textAlign(.natural).frame(maxWidth: 135).id("natural")
        }
        """)
        try withExtendedLifetime(window) {
            for (text, expected, truncated) in [
                ("Topics", "leading", false),
                ("الموسيقى", "trailing", false),
                ("A long topic preview with an unseen العربية", "leading", true),
                ("الموسيقى وأخبار التصميم والمواضيع الجديدة", "trailing", true),
            ] {
                view.runtime.set("spans", .list([
                    .record(["text": .string("🤡"), "emoji": .string("topic")]),
                    .record(["text": .string(text)])
                ]))
                view.updateNow()
                let natural = try box(view, "natural")
                XCTAssertEqual(natural.truncated, truncated, text)
                XCTAssertEqual(natural.origins, try box(view, expected).origins, text)
            }
        }
    }

    func testNativeFontVariantPreservesMarkdownBoldInTheSameFamily() throws {
        let regular = try XCTUnwrap(NSFont(name: "AvenirNext-Regular", size: 11.5))
        let bold = try XCTUnwrap(NSFont(name: "AvenirNext-Bold", size: 11.5))
        var theme = LoomTheme.light
        theme.nativeFonts["languagePreviewBody"] = regular
        theme.nativeFonts["languagePreviewBody.bold"] = bold
        let (view, window) = try mount(theme, scale: 2, documentSource: """
        Text("Apply **German**.").font("languagePreviewBody").fontSize(11.5).markdown("bold").id("language")
        """)
        try withExtendedLifetime(window) {
            let line = try XCTUnwrap(box(view, "language").lines.first)
            let runs = try XCTUnwrap(CTLineGetGlyphRuns(line) as? [CTRun])
            let names = runs.map { run in
                let attributes = CTRunGetAttributes(run) as NSDictionary
                return CTFontCopyPostScriptName(attributes[kCTFontAttributeName as NSString] as! CTFont) as String
            }
            XCTAssertTrue(names.contains(regular.fontName))
            XCTAssertTrue(names.contains(bold.fontName))
        }
    }

    func testNativeStyleFontAndScaleRemainExactOnARetainedView() throws {
        let avenir = try XCTUnwrap(NSFont(name: "AvenirNext-Regular", size: 13))
        let helvetica = try XCTUnwrap(NSFont(name: "HelveticaNeue-Medium", size: 13))
        var firstTheme = LoomTheme.light
        firstTheme.nativeFonts["fileTitle"] = avenir
        var secondTheme = firstTheme
        secondTheme.nativeFonts["fileTitle"] = helvetica
        let (view, window) = try mount(firstTheme, scale: 1)
        let runtime = view.runtime
        let file = try XCTUnwrap(view.element(id: "file"))
        let plainFont = try font(box(view, "plain"))
        let otherSize = try font(box(view, "otherSize"))
        XCTAssertEqual(try font(box(view, "file")), avenir.fontName)
        XCTAssertTrue(try box(view, "file").smoothFonts(at: 1))
        XCTAssertFalse(try box(view, "file").smoothFonts(at: 2))
        XCTAssertFalse(try box(view, "plain").smoothFonts(at: 1))
        XCTAssertFalse(try box(view, "otherSize").smoothFonts(at: 1))

        let appearances: [(LoomTheme, String, CGFloat)] = [
            (secondTheme, helvetica.fontName, 1), (secondTheme, helvetica.fontName, 2),
            (firstTheme, avenir.fontName, 2), (firstTheme, avenir.fontName, 1),
            (.light, plainFont, 2), (.light, plainFont, 1),
        ]
        for (theme, expectedFont, scale) in appearances {
            window.rasterScale = scale
            view.viewDidChangeBackingProperties()
            view.theme = theme
            view.updateNow()
            XCTAssertTrue(view.runtime === runtime)
            XCTAssertTrue(view.element(id: "file") === file)
            XCTAssertEqual(try font(box(view, "file")), expectedFont)
            XCTAssertEqual(try self.font(box(view, "plain")), plainFont)
            XCTAssertEqual(try self.font(box(view, "otherSize")), otherSize)
            XCTAssertEqual(try box(view, "explicitPoints").size.height, 32)
            XCTAssertEqual(try box(view, "explicitMultiple").size.height, 26)
            XCTAssertEqual(try box(view, "file").smoothFonts(at: scale), !theme.nativeFonts.isEmpty && scale == 1)
            let (fresh, freshWindow) = try mount(theme, scale: scale)
            try withExtendedLifetime(freshWindow) {
                XCTAssertEqual(try snapshot(view, scale), try snapshot(fresh, scale))
            }
        }
    }
}
