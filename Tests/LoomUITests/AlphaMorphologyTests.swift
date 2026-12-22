import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class AlphaMorphologyTests: XCTestCase {
    func testRoundTripLimitsAndIndependentBlur() throws {
        let document = try Document(data: LoomCompiler.compile("""
        state radius = -9000
        state enabled = true
        Rect().frame(width: 40, height: 40)
            .alphaMorphology(enabled ? ["radius": radius, "blur": 9000, "color": "red", "threshold": 0.5] : null)
            .blur(2).id("cut")
        """).encoded())
        let view = LoomView(document: document, frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        let layer = try XCTUnwrap(view.element(id: "cut")?.renderObject as? LoomLayer)
        let filters = try XCTUnwrap(layer.surface?.morphology?.filters as? [CIFilter])
        XCTAssertEqual(filters[0].name, "CIMorphologyMinimum")
        XCTAssertEqual(filters[0].value(forKey: kCIInputRadiusKey) as? CGFloat, 8)
        XCTAssertEqual(filters[1].value(forKey: kCIInputRadiusKey) as? CGFloat, 8)
        XCTAssertEqual(LoomBlur.radius(layer), 2)
        XCTAssertTrue(layer.shouldRasterize, "the silhouette is kept as a bitmap while only transforms change")
        XCTAssertEqual(layer.rasterizationScale, layer.contentsScale)
        view.runtime.set("enabled", .bool(false))
        view.updateNow()
        XCTAssertFalse(layer.shouldRasterize)
        XCTAssertNil(layer.surface?.morphology)
        XCTAssertEqual(layer.filters?.count, 1)
        XCTAssertEqual(LoomBlur.radius(layer), 2)
        XCTAssertFalse(PropKey.alphaMorphology.affectsLayout)
    }

    func testARecycledLayerIsNoLongerRasterized() throws {
        let document = try LoomCompiler.compile("""
        state outlined = true
        state plain = false
        ZStack {
            if outlined { Rect().frame(width: 20, height: 20).alphaMorphology(radius: 2, color: "white").id("cut") }
            if plain { Rect().frame(width: 20, height: 20).id("plain") }
        }.frame(width: 40, height: 40)
        """)
        let view = LoomView(document: document, frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        view.updateNow()
        let layer = try XCTUnwrap(view.element(id: "cut")?.renderObject as? LoomLayer)
        XCTAssertTrue(layer.shouldRasterize)
        view.runtime.set("outlined", .bool(false))
        view.updateNow()
        view.runtime.set("plain", .bool(true))
        view.updateNow()
        let reused = try XCTUnwrap(view.element(id: "plain")?.renderObject as? LoomLayer)
        XCTAssertTrue(reused === layer)
        XCTAssertFalse(reused.shouldRasterize)
    }

    private final class BakedSource: LoomImageSource {
        let image: CGImage
        init(image: CGImage) { self.image = image }
        func handles(_ name: String) -> Bool { name == "photo:baked" }
        func appliesTransforms(_ name: String) -> Bool { handles(name) }
        func loadImage(_ name: String, size: CGSize, scale: CGFloat, update: @escaping (CGImage?, Bool) -> Void) -> LoomImageRequest? { nil }
        func loadImage(_ name: String, size: CGSize, scale: CGFloat, options: LoomImageOptions, update: @escaping (CGImage?, Bool) -> Void) -> LoomImageRequest? {
            update(image, false)
            return nil
        }
    }

    func testImageSourceThatBakesTransformsKeepsTheMorphologyFilters() throws {
        let ctx = try XCTUnwrap(LoomShaderState.context(4, 4))
        ctx.setFillColor(NSColor.red.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let source = BakedSource(image: try XCTUnwrap(ctx.makeImage()))
        let document = try LoomCompiler.compile("""
        state side = 20
        state outlined = true
        ZStack {
            Image("photo:baked").frame(width: side, height: side).cornerRadius(4)
                .alphaMorphology(outlined ? ["radius": 2, "color": "white"] : null).id("image")
        }.frame(width: 60, height: 60)
        """)
        let view = LoomView(document: document, frame: NSRect(x: 0, y: 0, width: 60, height: 60), images: source)
        view.updateNow()
        let layer = try XCTUnwrap(view.element(id: "image")?.renderObject as? ImageLayer)
        let morphology = try XCTUnwrap(layer.surface?.morphology?.filters)
        XCTAssertEqual((layer.filters as? [NSObject])?.count, morphology.count)
        view.runtime.set("side", .int(30))
        view.updateNow()
        XCTAssertEqual((layer.filters as? [NSObject])?.count, morphology.count)
        view.runtime.set("outlined", .bool(false))
        view.updateNow()
        XCTAssertNil(layer.filters)
    }

    func testTintKeepsItsSRGBColourThroughTheFilters() throws {
        guard #available(macOS 10.15, *) else { throw XCTSkip("Metal readback requires macOS 10.15") }
        let document = try LoomCompiler.compile("""
        ZStack {
            Rect().frame(width: 12, height: 12).fill("black")
        }.frame(width: 40, height: 40)
            .alphaMorphology(radius: 2, color: "#FF8040")
        """)
        let size = CGSize(width: 40, height: 40)
        let view = LoomView(document: document, frame: CGRect(origin: .zero, size: size))
        view.backgroundToken = "clear"
        view.updateNow()
        let probe = try SurfacePixelProbe(size: size, scale: 1)
        probe.root.addSublayer(try XCTUnwrap(view.layer))
        let pixels = try probe.pixels()
        let center = (20 * 40 + 20) * 4
        let expected: [Int] = [0x40, 0x80, 0xFF, 255]
        for (channel, value) in pixels[center ..< center + 4].enumerated() {
            XCTAssertLessThanOrEqual(abs(Int(value) - expected[channel]), 1, "channel \(channel)")
        }
        XCTAssertEqual(pixels[(20 * 40 + 13) * 4 + 3], 255)
        XCTAssertEqual(pixels[(20 * 40 + 9) * 4 + 3], 0)
        XCTAssertEqual(pixels[(4 * 40 + 20) * 4 + 3], 0)
    }

    func testLiveAlphaExpansionAndContraction() throws {
        guard #available(macOS 10.15, *) else { throw XCTSkip("Metal readback requires macOS 10.15") }
        let document = try LoomCompiler.compile("""
        state radius = 3
        state blur = 0
        ZStack {
            Rect().frame(width: 12, height: 12).fill("red")
        }.frame(width: 40, height: 40)
            .alphaMorphology(radius: radius, blur: blur, threshold: 0.5, softness: 0.05, color: "#FFFFFF")
            .id("outline")
        """)
        for scale in [1, 2] {
            let size = CGSize(width: 40, height: 40)
            let view = LoomView(document: document, frame: CGRect(origin: .zero, size: size))
            let layer = try XCTUnwrap(view.element(id: "outline")?.renderObject as? LoomLayer)
            let probe = try SurfacePixelProbe(size: size, scale: scale)
            let source = CALayer()
            source.frame = CGRect(origin: .zero, size: size)
            source.contentsScale = CGFloat(scale)
            let art = CALayer()
            art.frame = CGRect(x: 14, y: 14, width: 12, height: 12)
            art.backgroundColor = NSColor.black.cgColor
            source.addSublayer(art)
            probe.root.addSublayer(source)
            func alpha(_ pixels: [UInt8], _ x: Int, _ y: Int) -> UInt8 {
                pixels[((y * scale) * 40 * scale + x * scale) * 4 + 3]
            }
            source.filters = layer.filters
            let expanded = try probe.pixels()
            XCTAssertEqual(alpha(expanded, 8, 20), 0)
            XCTAssertEqual(alpha(expanded, 12, 20), 255)
            XCTAssertEqual(alpha(expanded, 20, 20), 255)
            let center = (20 * scale * 40 * scale + 20 * scale) * 4
            XCTAssertEqual(Array(expanded[center ..< center + 4]), [255, 255, 255, 255])
            view.runtime.set("blur", .int(1))
            view.updateNow()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            source.filters = layer.filters
            CATransaction.commit()
            let softened = try probe.pixels()
            let side = scale * 40
            let nativeEdges = scale == 1 ? [(14,255), (12,218), (12,255)] :
                [(27,118), (25,118), (24,255), (23,118), (23,255), (22,118)]
            var outliers = 0
            var maximum = 0
            for y in 0..<side {
                for x in 0..<side {
                    let row = min(y, side - 1 - y) - 11 * scale
                    let column = min(x, side - 1 - x)
                    let edge = row >= 0 && row < nativeEdges.count ? nativeEdges[row] : (11 * scale, 255)
                    let expected = row < 0 || column < edge.0 ? 0 : column == edge.0 ? edge.1 : 255
                    let delta = abs(Int(softened[(y * side + x) * 4 + 3]) - expected)
                    maximum = max(maximum, delta)
                    if delta > 2 { outliers += 1 }
                }
            }
            print("Morphology native alpha @\(scale)x: \(outliers)/\(side * side) over two, maximum \(maximum)")
            XCTAssertLessThanOrEqual(outliers, side)
            if let path = ProcessInfo.processInfo.environment["LOOM_PIXEL_PROOF"] {
                try Data(softened).write(to: URL(fileURLWithPath: path).appendingPathComponent("morphology-\(scale)x.bgra"))
            }
            view.runtime.set("blur", .int(0))
            view.runtime.set("radius", .int(-3))
            view.updateNow()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            source.filters = layer.filters
            CATransaction.commit()
            let contracted = try probe.pixels()
            XCTAssertEqual(alpha(contracted, 15, 20), 0)
            XCTAssertEqual(alpha(contracted, 20, 20), 255)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            art.opacity = 0.25
            CATransaction.commit()
            XCTAssertEqual(alpha(try probe.pixels(), 20, 20), 0)
        }
    }
}
