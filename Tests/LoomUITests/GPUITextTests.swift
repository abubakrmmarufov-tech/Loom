#if DEBUG && os(macOS)
import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@_spi(LoomTools) @testable import LoomUI

private final class ScaledWindow: NSWindow {
    var density: CGFloat = 2
    override var backingScaleFactor: CGFloat { density }
}

final class GPUITextTests: XCTestCase {
    private static let bridge: ValueTransformer? = {
        guard let path = ProcessInfo.processInfo.environment["LOOM_GPUI_BUNDLE"],
              let type = Bundle(path: path)?.principalClass as? ValueTransformer.Type else { return nil }
        return type.init()
    }()

    private let size = CGSize(width: 420, height: 520)
    private var windows: [NSWindow] = []

    override func tearDown() {
        GPUIText.enabled = false
        windows.forEach { $0.close() }
        windows = []
        super.tearDown()
    }

    private static let samples = """
    VStack(spacing: 3, alignment: .leading) {
        Text("The quick brown fox, AVATAR fjord — 1234").font(size: 11)
        Text("Привет, мир! Съешь ещё этих булочек").font(size: 13).color(.accent)
        Text("שלום עולם مرحبا بالعالم mixed").font(size: 14)
        Text("Semibold and wide").font(size: 15, weight: .semibold).color(.secondary)
        Text("Monospaced 0O1lI|").font(size: 12.5).monospaced()
        Text("A longer paragraph that wraps over several lines so every line gets its own baseline and origin in the bitmap.").font(size: 13).color(.secondary).frame(width: 260)
        Text("Faded text overlapping itself").font(size: 16).opacity(0.4)
        Text("Centered").font(size: 13).textAlign(.center).frame(width: 311)
        Text("Trailing").font(size: 13).textAlign(.trailing).frame(width: 311.5)
        Text("Large").font(size: 41, weight: .bold).color(.accent)
        Text("**Bold**, *italic* and [a link](https://t.me)").font(size: 13).markdown()
        Text("Emoji 😀 in 👍🏽 text ❤️ here").font(size: 15)
        Text("Smaller 😀🎉 ones").font(size: 11).color(.secondary).opacity(0.6)
        Text("Inline `code span` and more").font(size: 13).markdown(.rich)
        Text("```\\nlet a = 1\\nprint(a, a + 1)\\n```").font(size: 13).markdown(.rich)
        Text("Fading `code span` here").font(size: 13).markdown(.rich).opacity(0.5)
        Text("Smoothed text").font(size: 13).smoothFonts()
        Text("Kerned text").font(size: 11.5).kerning(0.92)
        HStack(spacing: 12) {
            Text("Turned").font(size: 14).rotation(8)
            Text("Clipped by a round box").font(size: 14).frame(width: 90, height: 14).background(.surface).cornerRadius(7).clip()
            VStack { Text("Group").font(size: 13); Text("faded").font(size: 13) }.opacity(0.5)
        }
    }.padding(7.5)
    """

    private func makeView(_ source: String, theme: LoomTheme, density: CGFloat) throws -> LoomView {
        let view = LoomView(document: try Document(data: try LoomCompiler.compile(source).encoded()), frame: NSRect(origin: .zero, size: size))
        view.theme = theme
        let window = ScaledWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.density = density
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        view.updateNow()
        TextRasterizer.shared.waitForPending()
        return view
    }

    private func texts(_ view: LoomView) -> [TextLayer] {
        var found: [TextLayer] = []
        view.runtime.root.forEachDescendant { if let layer = $0.renderObject as? TextLayer { found.append(layer) } }
        return found
    }

    private func render(_ view: LoomView, _ density: CGFloat, mirror: GPUIMirror = GPUIMirror()) throws -> [UInt8] {
        guard let bridge = Self.bridge else { throw XCTSkip("set LOOM_GPUI_BUNDLE to the bundle built by Devkit/gpui/build.sh") }
        let root = try XCTUnwrap(view.layer)
        let frame = mirror.frame(root: root, size: size, scale: density, time: 1)
        let request: [Any] = ["render", Int(size.width * density), Int(size.height * density), Double(density), frame.data]
        return [UInt8](try XCTUnwrap(bridge.transformedValue(request) as? Data))
    }

    private func save(_ pixels: [UInt8], _ density: CGFloat, _ name: String) {
        let width = Int(size.width * density), height = Int(size.height * density)
        guard let folder = ProcessInfo.processInfo.environment["LOOM_GPUI_SHOTS"], let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: LoomRasterSpace.sRGB,
                                  bitmapInfo: CGBitmapInfo(rawValue: LoomBitmap.bgra), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }

    func testGlyphsMatchTheRasterDayAndNightAtBothScales() throws {
        for density in [1, 2] as [CGFloat] {
            for (name, theme) in [("day", LoomTheme.light), ("night", LoomTheme.dark)] {
                GPUIText.enabled = false
                let raster = try render(try makeView(Self.samples, theme: theme, density: density), density)
                GPUIText.enabled = true
                let view = try makeView(Self.samples, theme: theme, density: density)
                XCTAssertGreaterThanOrEqual(texts(view).filter { $0.gpuiText != nil }.count, 10, "\(GPUIText.refused)")
                let glyphs = try render(view, density)
                save(raster, density, "text-\(name)-\(Int(density))x-raster")
                save(glyphs, density, "text-\(name)-\(Int(density))x-glyphs")
                var worst = 0, over = 0, inked = 0
                for index in raster.indices {
                    let difference = abs(Int(raster[index]) - Int(glyphs[index]))
                    worst = max(worst, difference)
                    if difference > 3 { over += 1 }
                    if raster[index] != raster[index % 4] { inked += 1 }
                }
                print("MEASURE text \(name) \(density)x: worst \(worst), over 3 levels \(over) of \(inked)")
                XCTAssertGreaterThan(inked, 5000)
                XCTAssertLessThanOrEqual(worst, 3, "\(name) \(density)x")
            }
        }
    }

    func testScaledTextKeepsItsCoverageOnADarkBackground() throws {
        func pixels(_ glyphs: Bool, _ ink: String, _ paper: String) throws -> [UInt8] {
            GPUIText.enabled = glyphs
            return try render(try makeView("VStack { Text(\"Scaled text\").font(size: 14).color(\"\(ink)\").scale(1.3) }.frame(width: 420, height: 520).background(\"\(paper)\")", theme: .light, density: 2), 2)
        }
        func worst(_ light: [UInt8], _ dark: [UInt8]) -> Int {
            light.indices.reduce(0) { $1 % 4 == 3 ? $0 : max($0, abs(Int(light[$1]) + Int(dark[$1]) - 255)) }
        }
        let light = try pixels(true, "#000000", "#FFFFFF"), dark = try pixels(true, "#FFFFFF", "#000000")
        let rasterLight = try pixels(false, "#000000", "#FFFFFF"), rasterDark = try pixels(false, "#FFFFFF", "#000000")
        let same = zip(light, rasterLight).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
        print("MEASURE scaled text: glyphs \(worst(light, dark)), raster \(worst(rasterLight, rasterDark)), black on white \(same)")
        XCTAssertTrue(light.contains { $0 < 40 })
        XCTAssertLessThanOrEqual(worst(light, dark), 2)
        XCTAssertLessThanOrEqual(same, 3)
    }

    func testASnapshotStillShowsTheText() throws {
        GPUIText.enabled = false
        let expected = try XCTUnwrap(try makeView(Self.samples, theme: .light, density: 2).snapshotImage(scale: 2)?.dataProvider?.data as Data?)
        GPUIText.enabled = true
        let view = try makeView(Self.samples, theme: .light, density: 2)
        XCTAssertEqual(try XCTUnwrap(view.snapshotImage(scale: 2)?.dataProvider?.data as Data?), expected)
        for layer in texts(view) where layer.gpuiText != nil { XCTAssertNil(layer.contents) }
    }

    func testEqualGlyphsAreRegisteredOnceAndReleasedWithTheirText() throws {
        GPUIText.enabled = true
        let view = try makeView("VStack { Text(\"aaaaaaaa\").font(size: 13).monospaced(); Text(\"aaaa\").font(size: 13).monospaced() }", theme: .light, density: 2)
        let mirror = GPUIMirror()
        let root = try XCTUnwrap(view.layer)
        let first = mirror.frame(root: root, size: size, scale: 2, time: 1)
        XCTAssertEqual(mirror.resources.textCount, 2)
        XCTAssertLessThanOrEqual(mirror.resources.glyphCount, 4)
        XCTAssertEqual(mirror.resources.imageCount, 0)
        let second = mirror.frame(root: root, size: size, scale: 2, time: 2)
        XCTAssertLessThan(second.data.count, first.data.count)
        for time in 3 ... 6 { _ = mirror.frame(root: CALayer(), size: size, scale: 2, time: Double(time)) }
        XCTAssertEqual(mirror.resources.textCount, 0)
    }

    func testOffscreenTextThatReachesIntoViewIsDrawn() throws {
        GPUIText.enabled = true
        for gravity in [CALayerContentsGravity.center, .resize] {
            let view = try makeView("VStack { Text(\"Reaches into view\").font(size: 13) }", theme: .light, density: 2)
            let shown = try XCTUnwrap(texts(view).first)
            XCTAssertNotNil(shown.gpuiText)
            let root = CALayer(), row = LoomLayer(), mirror = GPUIMirror()
            root.isGeometryFlipped = true
            root.frame = CGRect(origin: .zero, size: size)
            row.frame = CGRect(x: 0, y: size.height + 40, width: size.width, height: 40)
            root.addSublayer(row)
            row.addSublayer(shown)
            shown.contentsGravity = gravity
            shown.frame = CGRect(x: 10, y: 0, width: 100, height: 20)
            for time in 1 ... 2 { _ = mirror.frame(root: root, size: size, scale: 2, time: Double(time)) }
            XCTAssertEqual(mirror.resources.textCount, 0)
            shown.contentsScale = 0.1
            _ = mirror.frame(root: root, size: size, scale: 2, time: 3)
            XCTAssertEqual(mirror.resources.textCount, 1, gravity.rawValue)
        }
    }

    func testATextIsFreedWithItsLayer() throws {
        GPUIText.enabled = true
        weak var text: GPUIText?
        try autoreleasepool {
            let view = try makeView("VStack { Text(\"Freed with its layer\").font(size: 13) }", theme: .light, density: 2)
            let shown = try XCTUnwrap(texts(view).first)
            text = shown.gpuiText
            XCTAssertNotNil(text)
            shown.image = nil
            XCTAssertNil(shown.gpuiText)
        }
        XCTAssertNil(text)
    }

    func testUnderlinedTextKeepsItsPicture() throws {
        GPUIText.enabled = true
        let view = try makeView("VStack { Text(\"Underlined\").font(size: 13).underline() }", theme: .light, density: 2)
        let layer = try XCTUnwrap(texts(view).first)
        XCTAssertNil(layer.gpuiText)
        XCTAssertTrue(layer.hasGlyphs)
    }
}
#endif
