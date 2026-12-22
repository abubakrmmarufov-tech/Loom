import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class VectorTests: XCTestCase {
    func render(_ source: String, theme: LoomTheme = .light, size: CGSize = CGSize(width: 300, height: 300)) throws -> (LoomView, NSWindow) {
        let doc = try Document(data: LoomCompiler.compile(source).encoded())
        let view = LoomView(document: doc, theme: theme, frame: NSRect(origin: .zero, size: size))
        let window = RetinaTestWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        view.updateNow()
        return (view, window)
    }

    func host(_ view: LoomView, id: String) throws -> LoomVectorLayer {
        var found: Element?
        view.runtime.root.forEachDescendant { if found == nil, $0.style.id == id { found = $0 } }
        let layer = try XCTUnwrap(found?.renderObject as? LoomLayer)
        return try XCTUnwrap(layer.sublayers?.first { $0 is LoomVectorLayer } as? LoomVectorLayer)
    }

    func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &buf, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return buf
    }

    static let icon = ##"<svg viewBox="0 0 24 24"><path d="M4 12l5 5L20 6" fill="none" stroke="currentColor" stroke-width="2"/><circle cx="12" cy="12" r="3" fill="#ff0000"/></svg>"##

    func testDocumentRefreshReusesPreparedPathsOnlyForAnUnchangedDrawing() throws {
        let red = ##"<svg viewBox="0 0 24 24"><rect width="24" height="24" fill="#ff0000"/></svg>"##
        let blue = red.replacingOccurrences(of: "#ff0000", with: "#0000ff")
        func source(_ label: String, _ swatch: String) -> String {
            """
            VStack {
                Text("\(label)")
                Svg(\"\"\"\(Self.icon)\"\"\").frame(width: 48).id("icon")
                Svg(\"\"\"\(swatch)\"\"\").frame(width: 48).rasterize(true).id("swatch")
            }
            """
        }
        let (view, window) = try render(source("Before", red))
        defer { window.orderOut(nil) }
        let previous = view.runtime.document.vectors
        let preparedIcon = try XCTUnwrap(previous[0].renderCache)
        let preparedSwatch = try XCTUnwrap(previous[1].renderCache)
        let originalBitmap = try XCTUnwrap(try host(view, id: "swatch").contents as! CGImage?)
        XCTAssertEqual(pixel(originalBitmap, originalBitmap.width / 2, originalBitmap.height / 2), [255, 0, 0, 255])

        let serialized = try LoomCompiler.compile(source("Edited", blue)).encoded()
        let next = try Document(data: serialized)
        XCTAssertFalse(previous[0] === next.vectors[0])
        view.update(context: LoomUIContext(theme: .light, localize: { $0 }), document: next)
        view.updateNow()

        XCTAssertTrue(next.vectors[0].renderCache === preparedIcon)
        XCTAssertNotNil(next.vectors[1].renderCache)
        XCTAssertFalse(next.vectors[1].renderCache === preparedSwatch)
        let bitmap = try XCTUnwrap(try host(view, id: "swatch").contents as! CGImage?)
        XCTAssertEqual(pixel(bitmap, bitmap.width / 2, bitmap.height / 2), [0, 0, 255, 255])
    }

    func testSvgPercentageFramePreservesTheAspectOnItsUnspecifiedAxis() throws {
        let svg = ##"<svg width="40" height="20"><rect width="40" height="20" fill="#ff0000"/></svg>"##
        let drawing = "Svg(\"\"\"\(svg)\"\"\")"
        let (view, window) = try render("""
        VStack(spacing: 0) {
            ZStack { \(drawing).frame(width: 50%).id("width") }.frame(width: 200, height: 80)
            ZStack { \(drawing).frame(height: 50%).id("height") }.frame(width: 200, height: 80)
            ZStack { \(drawing).frame(width: 50%, height: 50%).id("both") }.frame(width: 200, height: 80)
        }
        """, size: CGSize(width: 200, height: 240))
        window.isReleasedWhenClosed = false
        defer { window.close() }

        for (id, expectedSize) in [("width", CGSize(width: 100, height: 50)),
                                   ("height", CGSize(width: 80, height: 40)),
                                   ("both", CGSize(width: 100, height: 40))] {
            let element = try XCTUnwrap(view.element(id: id))
            XCTAssertEqual(element.frame.size, expectedSize, id)
            let layer = try host(view, id: id)
            XCTAssertEqual(layer.bounds.size, expectedSize, id)
            let shape = try XCTUnwrap(layer.sublayers?.first as? CAShapeLayer)
            let ink = try XCTUnwrap(shape.path).boundingBoxOfPath
            XCTAssertEqual(ink.width, min(expectedSize.width, expectedSize.height * 2), accuracy: 0.01, id)
            XCTAssertEqual(ink.height, expectedSize.height, accuracy: 0.01, id)
        }
    }

    func testLayeredSvgRefitsWhenLogicalSizeChangesAtTheSamePixelSize() throws {
        let svg = ##"<svg viewBox="0 0 2 1"><rect width="2" height="1" fill="#ff0000"/></svg>"##
        let runtime = LoomRuntime(document: try LoomCompiler.compile("Svg(\"\"\"\(svg)\"\"\")"))
        let renderer = Renderer(theme: .light, root: CALayer())
        let layer = LoomLayer()
        for scale: CGFloat in [1, 2, 1] {
            renderer.scale = scale
            layer.bounds = CGRect(x: 0, y: 0, width: 100 / scale, height: 50 / scale)
            renderer.applyVector(layer, runtime.root)
            let host = try XCTUnwrap(layer.sublayers?.first as? LoomVectorLayer)
            let shape = try XCTUnwrap(host.sublayers?.first as? CAShapeLayer)
            XCTAssertEqual(try XCTUnwrap(shape.path).boundingBoxOfPath, layer.bounds)
        }
    }

    func testSmallIconsAreShapeLayersThatFollowTheForeground() throws {
        let (view, window) = try render("VStack { Svg(\"\"\"\(VectorTests.icon)\"\"\").frame(width: 48, height: 48).color(.accent).id(\"icon\") }")
        let h = try host(view, id: "icon")
        XCTAssertTrue(h.builtLayers)
        XCTAssertNil(h.contents)
        XCTAssertFalse(h.masksToBounds)
        let shapes = h.sublayers?.compactMap { $0 as? CAShapeLayer } ?? []
        XCTAssertEqual(shapes.count, 2)
        XCTAssertEqual(shapes[0].strokeColor, LoomTheme.light.colors["accent"])
        XCTAssertEqual(shapes[0].lineWidth, 4, accuracy: 0.001)
        XCTAssertEqual(shapes[1].path?.boundingBoxOfPath.width ?? 0, 12, accuracy: 0.01)
        _ = window
    }

    func testDrawingsAreClippedToTheirFrameInBothRenderingModes() throws {
        let drawings = [
            ##"<svg viewBox="0 0 10 10"><path d="M0 5H20" fill="none" stroke="#ff0000" stroke-width="4"/></svg>"##,
            ##"<svg viewBox="0 0 20 10" preserveAspectRatio="xMinYMid slice"><rect width="20" height="10" fill="#ff0000"/></svg>"##,
        ]
        for svg in drawings {
            for rasterize in [false, true] {
                let (view, window) = try render("VStack { Svg(\"\"\"\(svg)\"\"\").frame(width: 40, height: 40).rasterize(\(rasterize)).id(\"icon\") }")
                let icon = try host(view, id: "icon")
                XCTAssertEqual(icon.builtLayers, !rasterize)
                let context = try XCTUnwrap(LoomRasterSpace.context(width: 80, height: 40))
                icon.render(in: context)
                let image = try XCTUnwrap(context.makeImage())
                XCTAssertEqual(pixel(image, 30, 20)[3], 255)
                XCTAssertEqual(pixel(image, 50, 20)[3], 0)
                _ = window
            }
        }
    }

    func testStrokeModifierDrawsEveryStroke() throws {
        let (view, window) = try render("state p = 0.25\nVStack { Svg(\"\"\"\(VectorTests.icon)\"\"\").frame(width: 24, height: 24).stroke(end: p).animation(0.3).id(\"icon\") }")
        let h = try host(view, id: "icon")
        XCTAssertEqual(h.strokeLayers.count, 1)
        XCTAssertEqual(h.strokeLayers[0].strokeEnd, 0.25, accuracy: 0.001)
        view.runtime.set("p", .double(1))
        view.updateNow()
        XCTAssertEqual(h.strokeLayers[0].strokeEnd, 1, accuracy: 0.001)
        XCTAssertNotNil(h.strokeLayers[0].animation(forKey: "strokeEnd"))
        _ = window
    }

    func testClearingAStrokeRestoresTheWholePathOnTheSameLayer() throws {
        let (view, window) = try render("state p = 0.25\nVStack { Svg(\"\"\"\(VectorTests.icon)\"\"\").frame(width: 24, height: 24).lineCap(\"round\").stroke(p).id(\"icon\") }")
        let h = try host(view, id: "icon")
        let stroke = try XCTUnwrap(h.strokeLayers.first)
        XCTAssertEqual(stroke.strokeEnd, 0.25, accuracy: 0.001)
        view.runtime.set("p", .null)
        view.updateNow()
        XCTAssertTrue(h.strokeLayers.first === stroke)
        XCTAssertEqual(stroke.strokeStart, 0)
        XCTAssertEqual(stroke.strokeEnd, 1)
        _ = window
    }

    func testGradientStrokeCoversOverriddenCapsAndJoins() throws {
        let gradient = ##"<defs><linearGradient id="g" gradientUnits="userSpaceOnUse" x1="4" y1="4" x2="20" y2="20"><stop stop-color="#ff0000"/><stop offset="1" stop-color="#0000ff"/></linearGradient></defs>"##
        let line = ##"<svg viewBox="0 0 24 24">\##(gradient)<path d="M4 12H20" fill="none" stroke="url(#g)" stroke-width="4"/></svg>"##
        let corner = ##"<svg viewBox="0 0 24 24">\##(gradient)<path d="M10 20L12 10L14 20" fill="none" stroke="url(#g)" stroke-width="2" stroke-linejoin="bevel" stroke-miterlimit="10"/></svg>"##
        let drawings: [(svg: String, modifier: String, stroke: CGRect)] = [
            (line, "lineCap(\"round\")", CGRect(x: 20, y: 100, width: 200, height: 40)),
            (line, "lineCap(\"square\")", CGRect(x: 20, y: 100, width: 200, height: 40)),
            (corner, "lineJoin(\"miter\")", CGRect(x: 100, y: 50, width: 40, height: 150))
        ]
        for drawing in drawings {
            let (view, window) = try render("VStack { Svg(\"\"\"\(drawing.svg)\"\"\").frame(width: 240, height: 240).\(drawing.modifier).id(\"stroke\") }")
            let h = try host(view, id: "stroke")
            XCTAssertTrue(h.builtLayers)
            let paint = try XCTUnwrap(h.sublayers?.first?.sublayers?.first as? VectorGradientLayer)
            let covered = paint.convert(paint.bounds, to: h)
            XCTAssertTrue(covered.contains(drawing.stroke), "\(drawing.modifier) paints \(covered)")
            _ = window
        }
    }

    func testRasterModeIsExactAndShared() throws {
        LoomVectorRender.cache.removeAll()
        let svg = ##"<svg viewBox="0 0 10 10"><defs><linearGradient id="g"><stop stop-color="#ff0000"/><stop offset="1" stop-color="#0000ff"/></linearGradient></defs><rect width="10" height="10" fill="url(#g)"/></svg>"##
        let (view, window) = try render("VStack { Svg(\"\"\"\(svg)\"\"\").frame(width: 50, height: 50).id(\"a\"); Svg(\"\"\"\(svg)\"\"\").frame(width: 50, height: 50).id(\"b\") }")
        let a = try host(view, id: "a"), b = try host(view, id: "b")
        XCTAssertFalse(a.builtLayers)
        let image = try XCTUnwrap(a.contents as! CGImage?)
        XCTAssertTrue((b.contents as! CGImage?) === image)
        XCTAssertEqual(LoomVectorRender.cache.count, 1)
        XCTAssertEqual(image.width, Int(50 * view.renderer.scale))
        let left = pixel(image, 1, image.height / 2), right = pixel(image, image.width - 2, image.height / 2)
        XCTAssertGreaterThan(left[0], 240)
        XCTAssertLessThan(left[2], 15)
        XCTAssertGreaterThan(right[2], 240)
        XCTAssertGreaterThan(LoomCaches.vectorBytes, 0)
        LoomCaches.purge()
        XCTAssertEqual(LoomCaches.vectorBytes, 0)
        _ = window
    }

    func testRepeatedGradientHoldsItsEdgeStopsWithinEachPeriod() throws {
        let gradients = [
            ##"<linearGradient id="g" gradientUnits="userSpaceOnUse" x1="0" x2="20" spreadMethod="repeat"><stop offset=".25" stop-color="#ff0000"/><stop offset=".5" stop-color="#0000ff"/></linearGradient>"##,
            ##"<radialGradient id="g" gradientUnits="userSpaceOnUse" cx="0" cy="5" r="20" spreadMethod="repeat"><stop offset=".25" stop-color="#ff0000"/><stop offset=".5" stop-color="#0000ff"/></radialGradient>"##
        ]
        for gradient in gradients {
            let svg = "<svg width=\"60\" height=\"10\" viewBox=\"0 0 60 10\"><defs>\(gradient)</defs><rect width=\"60\" height=\"10\" fill=\"url(#g)\"/></svg>"
            let v = try LoomSVG.compile(svg).vector
            let image = try XCTUnwrap(LoomVectorRender.render(v, VectorPrepared(v.content), width: 60, height: 10, size: v.size, current: LoomTheme.rgb(0), tint: nil))
            for start in [0, 20, 40] {
                let red = pixel(image, start + 2, 5), blue = pixel(image, start + 17, 5)
                XCTAssertGreaterThan(red[0], 240, "red at \(start + 2): \(red)")
                XCTAssertLessThan(red[2], 15, "red at \(start + 2): \(red)")
                XCTAssertGreaterThan(blue[2], 240, "blue at \(start + 17): \(blue)")
                XCTAssertLessThan(blue[0], 15, "blue at \(start + 17): \(blue)")
            }
        }
    }

    func testTintAndThemeChangeRedraw() throws {
        let svg = ##"<svg viewBox="0 0 4 4"><rect width="4" height="4" fill="#00ff00"/></svg>"##
        let (view, window) = try render("VStack { Svg(\"\"\"\(svg)\"\"\").frame(width: 20, height: 20).tint(.red).rasterize(true).id(\"t\") }")
        let h = try host(view, id: "t")
        let image = try XCTUnwrap(h.contents as! CGImage?)
        let p = pixel(image, image.width / 2, image.height / 2)
        XCTAssertGreaterThan(p[0], 240)
        XCTAssertLessThan(p[1], 80)
        view.theme = .dark
        view.updateNow()
        let dark = try XCTUnwrap(try host(view, id: "t").contents as! CGImage?)
        XCTAssertFalse(dark === image)
        _ = window
    }

    func testTintKeepsTheAlphaOfEveryPaintInBothRenderingModes() throws {
        let svg = ##"<svg viewBox="0 0 40 10"><defs><linearGradient id="g"><stop stop-color="#000000" stop-opacity="0.6"/><stop offset="1" stop-color="#000000" stop-opacity="0.6"/></linearGradient></defs><rect width="10" height="10" fill="transparent"/><rect x="10" width="10" height="10" fill="#0000004D"/><rect x="20" width="10" height="10" fill="url(#g)"/><rect x="30" width="10" height="10" fill="#000000"/></svg>"##
        for rasterize in [false, true] {
            let (view, window) = try render("VStack { Svg(\"\"\"\(svg)\"\"\").frame(width: 40, height: 10).tint(.red).rasterize(\(rasterize)).id(\"icon\") }")
            let icon = try host(view, id: "icon")
            XCTAssertEqual(icon.builtLayers, !rasterize)
            let context = try XCTUnwrap(LoomRasterSpace.context(width: 40, height: 10))
            icon.render(in: context)
            let image = try XCTUnwrap(context.makeImage())
            for (x, alpha) in [(5, 0), (15, 77), (25, 153), (35, 255)] {
                XCTAssertEqual(Int(pixel(image, x, 5)[3]), alpha, accuracy: 3, "rasterize \(rasterize) at \(x)")
            }
            _ = window
        }
    }

    func testSvgInAFlattenedRowDrawsIntoTheRowBitmap() throws {
        let svg = ##"<svg viewBox="0 0 4 4"><rect width="4" height="4" fill="#0000ff"/></svg>"##
        let doc = try LoomCompiler.compile("VStack { HStack { Svg(\"\"\"\(svg)\"\"\").frame(width: 20, height: 20); Text(\"row\") } }")
        let runtime = LoomRuntime(document: doc)
        let ts = TextSystem(theme: .light)
        let engine = LayoutEngine(measurer: ts)
        engine.layout(runtime.root, in: CGSize(width: 200, height: 200))
        var found: Element?
        runtime.root.forEachDescendant { if found == nil, $0.kind == .hstack { found = $0 } }
        let row = try XCTUnwrap(found)
        XCTAssertTrue(Flattener.isFlattenable(row))
        let ops = Flattener.ops(row, theme: .light, scale: 2)
        XCTAssertTrue(ops.contains { if case .vector = $0 { return true } else { return false } })
        let image = try XCTUnwrap(Flattener.draw(ops, size: row.frame.size, scale: 2, space: LoomRasterSpace.sRGB))
        let p = pixel(image, 10, 10)
        XCTAssertGreaterThan(p[2], 240)
        XCTAssertLessThan(p[0], 15)
    }
}
