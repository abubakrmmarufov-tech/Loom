#if DEBUG && os(macOS)
import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@_spi(LoomTools) @testable import LoomUI

private final class DenseWindow: NSWindow {
    var density: CGFloat = 2
    override var backingScaleFactor: CGFloat { density }
}

final class GPUIFlatSceneTests: XCTestCase {
    private static let bridge: ValueTransformer? = {
        guard let path = ProcessInfo.processInfo.environment["LOOM_GPUI_BUNDLE"],
              let type = Bundle(path: path)?.principalClass as? ValueTransformer.Type else { return nil }
        return type.init()
    }()

    private let size = CGSize(width: 360, height: 420)
    private var windows: [NSWindow] = []

    override func tearDown() {
        GPUIFlatScene.enabled = false
        windows.forEach { $0.close() }
        windows = []
        super.tearDown()
    }

    private static let rows = """
    state count = 6
    ScrollView {
        List(spacing: 0) {
            for i in range(count) {
                HStack(spacing: 10) {
                    Circle().frame(width: 36, height: 36).fill(.accent)
                    VStack(spacing: 2, alignment: .leading) {
                        Text("Row title \\(i)").font(size: 13, weight: .semibold)
                        Text("A second line that says more").font(size: 12).color(.secondary)
                    }
                    HStack(spacing: 0) { Text("\\(i * 7)").font(size: 11).color(.accent) }.padding(5).background(.surface).cornerRadius(8).border(.separator, width: 1)
                    Rectangle().frame(width: 9.5, height: 17).fill(.accent).cornerRadius(3).opacity(0.5)
                    HStack(spacing: 0) { Text("12").font(size: 11).color(.white) }.padding(4).background(.accent).cornerRadius(9, curve: "drawn")
                    Text("Faded").font(size: 11).opacity(0.4)
                }.padding(8).frame(height: 60)
            }
        }
    }
    """

    private func makeView(_ source: String, theme: LoomTheme, density: CGFloat) throws -> LoomView {
        let view = LoomView(document: try Document(data: try LoomCompiler.compile(source).encoded()), frame: NSRect(origin: .zero, size: size))
        view.theme = theme
        let window = DenseWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.density = density
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        view.updateNow()
        TextRasterizer.shared.waitForPending()
        FlatRasterizer.shared.waitForPending()
        return view
    }

    private func flats(_ view: LoomView) -> [FlatLayer] {
        var found: [FlatLayer] = []
        view.runtime.root.forEachDescendant { if let layer = $0.renderObject as? FlatLayer { found.append(layer) } }
        return found
    }

    private func render(_ view: LoomView, _ density: CGFloat) throws -> [UInt8] {
        guard let bridge = Self.bridge else { throw XCTSkip("set LOOM_GPUI_BUNDLE to the bundle built by Devkit/gpui/build.sh") }
        let frame = GPUIMirror().frame(root: try XCTUnwrap(view.layer), size: size, scale: density, time: 1)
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

    func testRowsDrawnFromTheirScenesMatchTheirPictures() throws {
        for density in [1, 2] as [CGFloat] {
            for (name, theme) in [("day", LoomTheme.light), ("night", LoomTheme.dark)] {
                GPUIFlatScene.enabled = false
                let before = try makeView(Self.rows, theme: theme, density: density)
                XCTAssertTrue(flats(before).contains { $0.contents != nil })
                let raster = try render(before, density)
                GPUIFlatScene.enabled = true
                let view = try makeView(Self.rows, theme: theme, density: density)
                XCTAssertGreaterThan(flats(view).count, 4)
                XCTAssertTrue(flats(view).allSatisfy { $0.contents == nil && $0.gpuiDrawing != nil })
                let direct = try render(view, density)
                save(raster, density, "rows-\(name)-\(Int(density))x-raster")
                save(direct, density, "rows-\(name)-\(Int(density))x-scene")
                var worst = 0, over = 0
                for index in raster.indices {
                    let difference = abs(Int(raster[index]) - Int(direct[index]))
                    worst = max(worst, difference)
                    if difference > 6 { over += 1 }
                }
                print("MEASURE rows \(name) \(density)x: worst \(worst), over 6 levels \(over) of \(raster.count)")
                XCTAssertLessThanOrEqual(worst, 32, "\(name) \(density)x")
                XCTAssertLessThanOrEqual(over, raster.count / 1000, "\(name) \(density)x")
            }
        }
    }

    func testASnapshotStillShowsTheRows() throws {
        GPUIFlatScene.enabled = false
        let expected = try XCTUnwrap(try makeView(Self.rows, theme: .light, density: 2).snapshotImage(scale: 2)?.dataProvider?.data as Data?)
        GPUIFlatScene.enabled = true
        let view = try makeView(Self.rows, theme: .light, density: 2)
        let snapshot = try XCTUnwrap(view.snapshotImage(scale: 2)?.dataProvider?.data as Data?)
        let worst = zip(expected, snapshot).map { abs(Int($0) - Int($1)) }.max() ?? 0
        print("MEASURE snapshot: worst \(worst)")
        XCTAssertLessThanOrEqual(worst, 10)
        for layer in flats(view) { XCTAssertNil(layer.contents) }
    }

    func testAWindowWithoutASurfaceGoesBackToPictures() throws {
        GPUIFlatScene.enabled = true
        let view = try makeView(Self.rows, theme: .light, density: 2)
        XCTAssertTrue(flats(view).allSatisfy { $0.contents == nil })
        LoomGPUIHost.returnToPictures(view)
        FlatRasterizer.shared.waitForPending()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertGreaterThan(flats(view).count, 4)
        XCTAssertTrue(flats(view).allSatisfy { $0.contents != nil && $0.gpuiDrawing == nil })
    }

    func testARowThatChangesIsDrawnFromANewScene() throws {
        GPUIFlatScene.enabled = true
        let view = try makeView("state n = 1\nScrollView { List { for i in range(3) { HStack { Text(\"Row \\(i) \\(n)\") }.padding(8) } } }", theme: .light, density: 2)
        let before = flats(view).compactMap { $0.gpuiDrawing }
        XCTAssertEqual(before.count, 3)
        view.runtime.set("n", .int(2))
        view.updateNow()
        let after = flats(view).compactMap { $0.gpuiDrawing }
        XCTAssertEqual(after.count, 3)
        XCTAssertTrue(zip(before, after).allSatisfy { $0 !== $1 })
        view.updateNow()
        XCTAssertTrue(zip(after, flats(view).compactMap { $0.gpuiDrawing }).allSatisfy { $0 === $1 })
    }
}
#endif
