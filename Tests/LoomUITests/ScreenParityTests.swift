#if DEBUG && os(macOS)
import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomUI

final class ScreenParityTests: GPUIPixelTestCase {
    override var size: CGSize { CGSize(width: 480, height: 400) }

    private func show(_ source: String, theme: LoomTheme, _ check: (LoomView, CALayer) throws -> Void) throws {
        let view = LoomView(document: try LoomCompiler.compile(source), theme: theme, frame: CGRect(origin: .zero, size: size), trust: .app)
        view.updateNow()
        CATransaction.flush()
        let layer = try XCTUnwrap(view.layer)
        let root = makeRoot()
        layer.isGeometryFlipped = false
        layer.frame = root.bounds
        root.addSublayer(layer)
        try check(view, root)
        withExtendedLifetime(view) {}
    }

    func testModalOpen() throws {
        let source = """
        state open = 0
        component Row(i) {
            HStack(spacing: 10) {
                Circle().fill("#5b8def").frame(width: 34, height: 34)
                VStack(spacing: 2, alignment: .leading) {
                    Text("Row {i}").font(size: 13, weight: "semibold")
                    Text("Something was said here").font(size: 12).color(.secondary)
                }.grow()
            }.padding(h: 12, v: 6).fillWidth().border(.separator, bottom: 1)
        }
        ZStack {
            VStack(spacing: 0) { for i in range(0, 9) { Row(i: i) } }.fillWidth().fillHeight().background(.background)
            Rect().fill("#00000055").fillWidth().fillHeight().opacity(open)
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    Text("New group").font(size: 15, weight: "semibold").padding(14)
                    for i in range(0, 4) { Row(i: i) }
                }.fillWidth().background(.card).cornerRadius(16).clip()
            }.frame(width: 300).shadow(color: .black, radius: 24, y: 8, opacity: 0.3).offset(y: (1 - open) * 260)
        }.fillWidth().fillHeight()
        """
        for theme in [LoomTheme.light, .dark] {
            try show(source, theme: theme) { view, root in
                for step in 1 ... 4 {
                    let open = Double(step) / 4
                    view.runtime.set("open", .double(open))
                    view.updateNow()
                    CATransaction.flush()
                    let mirror = GPUIMirror()
                    _ = mirror.frame(root: root, size: size, scale: scale, time: 1)
                    XCTAssertEqual(mirror.statistics.unsupported, 0)
                    try compare(root, "modal-\(theme.isDark ? "night" : "day")-\(step)", tolerance: 8, allowed: 0.001)
                }
            }
        }
    }

    func testChatWallpaper() throws {
        let pattern = try picture(960, 800)
        for (name, colors) in [("light", [color(0.86, 0.87, 0.73), color(0.42, 0.65, 0.53), color(0.84, 0.85, 0.55), color(0.53, 0.72, 0.52)]),
                               ("dark", [color(0.05, 0.09, 0.14), color(0.16, 0.11, 0.24), color(0.02, 0.03, 0.05)])] {
            let root = makeRoot()
            let wallpaper = box(CGRect(origin: .zero, size: size), nil, in: root)
            let gradient = CAGradientLayer()
            gradient.delegate = LoomActionlessDelegate.shared
            gradient.frame = wallpaper.bounds
            gradient.colors = colors
            gradient.endPoint = CGPoint(x: 0.7, y: 1)
            wallpaper.addSublayer(gradient)
            let tile = box(CGRect(origin: .zero, size: size), nil, in: wallpaper)
            tile.contents = pattern
            tile.opacity = 0.5
            tile.compositingFilter = "softLightBlendMode"
            try compare(root, "wallpaper-\(name)", tolerance: 2, allowed: 0.01)
            let bubble = box(CGRect(x: 40, y: 60, width: 220, height: 48), color(1, 1, 1), in: root)
            bubble.cornerRadius = 14
            let mirror = GPUIMirror()
            func wallpaperItems() throws -> ArraySlice<GPUIItem> {
                _ = mirror.frame(root: root, size: size, scale: scale, time: 1)
                let start = try XCTUnwrap(mirror.items.firstIndex(of: .pushLayer)), end = try XCTUnwrap(mirror.items.firstIndex(of: .popLayer))
                return mirror.items[start ... end]
            }
            let still = Array(try wallpaperItems())
            XCTAssertEqual(still.count, 6)
            bubble.position.y += 40
            XCTAssertEqual(Array(try wallpaperItems()), still)
        }
    }
}
#endif
