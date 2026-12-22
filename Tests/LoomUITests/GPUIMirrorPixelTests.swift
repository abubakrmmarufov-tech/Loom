#if DEBUG && os(macOS)
import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomUI

final class GPUIMirrorPixelTests: GPUIPixelTestCase {
    func testQuadsClipsAndOrder() throws {
        let root = makeRoot()
        let clip = box(CGRect(x: 10, y: 10, width: 80, height: 60), color(0.8, 0.9, 1), in: root)
        clip.masksToBounds = true
        clip.cornerRadius = 16
        box(CGRect(x: -10, y: -10, width: 50, height: 40), color(1, 0, 0), in: clip)
        let card = box(CGRect(x: 30, y: 20, width: 80, height: 60), color(0, 0.6, 0.2), in: clip)
        card.cornerRadius = 10
        card.maskedCorners = [.layerMinXMinYCorner]
        let edge = box(CGRect(x: 100, y: 10, width: 40, height: 40), color(1, 0.8, 0), in: root)
        edge.cornerRadius = 20
        edge.borderWidth = 3
        edge.borderColor = color(0, 0, 0)
        box(CGRect(x: 110, y: 40, width: 40, height: 40), color(0.5, 0, 0.5), in: root)
        try compare(root, "quads")
    }

    func testOpacityAndTransforms() throws {
        let root = makeRoot()
        let group = box(CGRect(x: 10, y: 10, width: 60, height: 60), color(1, 0, 0), in: root)
        group.opacity = 0.5
        box(CGRect(x: 20, y: 20, width: 60, height: 60), color(0, 0, 1), in: group)
        let turned = box(CGRect(x: 90, y: 30, width: 50, height: 30), color(0, 0.5, 0), in: root)
        turned.transform = CATransform3DMakeRotation(0.5, 0, 0, 1)
        box(CGRect(x: 5, y: 5, width: 10, height: 10), color(1, 1, 1), in: turned)
        let small = box(CGRect(x: 90, y: 80, width: 40, height: 30), color(0, 0, 0), in: root)
        small.cornerRadius = 8
        small.transform = CATransform3DMakeScale(0.5, 0.5, 1)
        try compare(root, "opacity-transforms", allowed: 0.02)
    }

    func testContents() throws {
        let root = makeRoot()
        let image = try picture(40, 40)
        let plain = box(CGRect(x: 10, y: 10, width: 40, height: 40), nil, in: root)
        plain.contents = image
        let circle = box(CGRect(x: 60, y: 10, width: 40, height: 30), nil, in: root)
        circle.contents = image
        circle.contentsGravity = .resizeAspectFill
        circle.masksToBounds = true
        circle.cornerRadius = 15
        let centered = box(CGRect(x: 110, y: 10, width: 40, height: 40), color(0.9, 0.9, 0.9), in: root)
        centered.contents = image
        centered.contentsGravity = .bottom
        let stretched = box(CGRect(x: 10, y: 60, width: 90, height: 50), nil, in: root)
        stretched.contents = image
        stretched.contentsCenter = CGRect(x: 0.25, y: 0.25, width: 0.1, height: 0.1)
        let part = box(CGRect(x: 110, y: 60, width: 40, height: 40), nil, in: root)
        part.contents = image
        part.contentsRect = CGRect(x: 0, y: 0, width: 0.5, height: 1)
        try compare(root, "contents", allowed: 0.03)
    }

    func testShadow() throws {
        let root = makeRoot()
        let card = box(CGRect(x: 30, y: 30, width: 80, height: 50), color(1, 1, 1), in: root)
        card.cornerRadius = 12
        card.shadowOpacity = 0.5
        card.shadowRadius = 6
        card.shadowOffset = CGSize(width: 0, height: 4)
        card.shadowColor = color(0, 0, 0)
        try compare(root, "shadow", allowed: 0.02)
    }

    func testSoftLightPattern() throws {
        for (name, filter) in [("animation", "softLightBlendMode" as Any), ("image", CIFilter(name: "CISoftLightBlendMode") as Any)] {
            for (theme, colors) in [("light", [color(0.86, 0.87, 0.73), color(0.42, 0.65, 0.53), color(0.84, 0.85, 0.55)]),
                                    ("dark", [color(0.05, 0.09, 0.14), color(0.16, 0.11, 0.24), color(0.02, 0.03, 0.05)])] {
                let root = makeRoot()
                let wallpaper = box(CGRect(origin: .zero, size: size), nil, in: root)
                let gradient = CAGradientLayer()
                gradient.delegate = LoomActionlessDelegate.shared
                gradient.frame = wallpaper.bounds
                gradient.colors = colors
                gradient.endPoint = CGPoint(x: 1, y: 1)
                wallpaper.addSublayer(gradient)
                let pattern = box(CGRect(x: 10, y: 10, width: 140, height: 100), nil, in: wallpaper)
                pattern.contents = try picture(280, 200)
                pattern.opacity = 0.5
                pattern.compositingFilter = filter
                box(CGRect(x: 40, y: 40, width: 30, height: 30), color(1, 1, 1), in: root)
                try compare(root, "soft-light-\(name)-\(theme)", tolerance: 2, allowed: 0.01)
            }
        }
    }

    func testBackdropBlur() throws {
        for (name, tint) in [("light", color(1, 1, 1, 0.45)), ("dark", color(0.1, 0.13, 0.17, 0.6))] {
            let root = makeRoot()
            for column in 0 ..< 8 { box(CGRect(x: column * 20, y: 0, width: 12, height: 120), color(CGFloat(column) / 8, 0.4, 0.8), in: root) }
            let bar = box(CGRect(x: 10, y: 40, width: 140, height: 40), tint, in: root)
            bar.cornerRadius = 20
            bar.masksToBounds = true
            bar.backgroundFilters = [try XCTUnwrap(CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: 5])),
                                     try XCTUnwrap(CIFilter(name: "CIColorControls", parameters: [kCIInputSaturationKey: 1.6]))]
            box(CGRect(x: 60, y: 10, width: 30, height: 30), color(0, 0, 0), in: bar)
            try compare(root, "backdrop-\(name)", tolerance: 12, allowed: 0.02)
        }
    }

    func testVariableBlurDrawsNothing() throws {
        guard let blur = LoomVariableBlur(radius: 1) else { throw XCTSkip("no backdrop layer") }
        blur.update(size: CGSize(width: 160, height: 40), edgeSize: 30, fade: .bottom, scale: 2, curve: nil)
        let root = CALayer()
        root.frame = CGRect(origin: .zero, size: size)
        root.addSublayer(blur.layer)
        let mirror = GPUIMirror()
        _ = mirror.frame(root: root, size: size, scale: 2, time: 1)
        XCTAssertEqual(mirror.items, [])
    }

    func testContentShadow() throws {
        let root = makeRoot()
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 160, height: 120, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(color(1, 0.5, 0))
        context.fillEllipse(in: CGRect(x: 0, y: 0, width: 100, height: 100))
        context.fill(CGRect(x: 120, y: 60, width: 20, height: 60))
        let layer = box(CGRect(x: 30, y: 20, width: 80, height: 60), nil, in: root)
        layer.contents = try XCTUnwrap(context.makeImage())
        layer.shadowOpacity = 0.6
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 2, height: 5)
        layer.shadowColor = color(0, 0, 0.4)
        try compare(root, "content-shadow", tolerance: 4, allowed: 0.01)
    }

    private func shade(_ layer: CALayer, radius: CGFloat = 5) {
        layer.shadowOpacity = 0.6
        layer.shadowRadius = radius
        layer.shadowOffset = CGSize(width: 2, height: 5)
        layer.shadowColor = color(0, 0, 0.4)
    }

    func testShadowCastByText() throws {
        for theme in [LoomTheme.light, .dark] {
            let view = LoomView(document: try LoomCompiler.compile("""
            VStack(spacing: 8, alignment: .leading) {
                Text("Shadow").font(size: 34, weight: "bold")
                Text("cast by text").font(size: 18)
            }.padding(12)
            """), theme: theme, frame: CGRect(origin: .zero, size: size), trust: .app)
            view.updateNow()
            CATransaction.flush()
            let layer = try XCTUnwrap(view.layer)
            let root = makeRoot()
            root.backgroundColor = theme.isDark ? color(0.4, 0.4, 0.4) : color(1, 1, 1)
            layer.isGeometryFlipped = false
            layer.frame = root.bounds
            layer.backgroundColor = nil
            shade(layer, radius: 3)
            root.addSublayer(layer)
            try compare(root, theme.isDark ? "shadow-text-dark" : "shadow-text-light", tolerance: 8, allowed: 0.005)
            withExtendedLifetime(view) {}
        }
    }

    func testShadowCastBySublayers() throws {
        let root = makeRoot()
        let group = box(CGRect(x: 30, y: 20, width: 60, height: 50), nil, in: root)
        shade(group)
        box(CGRect(x: 0, y: 0, width: 40, height: 30), color(1, 0.4, 0.2), in: group).cornerRadius = 10
        let inner = box(CGRect(x: 30, y: 20, width: 20, height: 20), nil, in: group)
        box(CGRect(x: 10, y: 10, width: 50, height: 30), color(0.2, 0.7, 0.4), in: inner).cornerRadius = 15
        box(CGRect(x: 5, y: 40, width: 20, height: 20), color(0.2, 0.3, 0.9, 0.5), in: group)
        try compare(root, "shadow-sublayers", tolerance: 4, allowed: 0.005)
    }

    func testShadowCastByAMaskedLayer() throws {
        func star(_ rect: CGRect) -> CAShapeLayer {
            let mask = CAShapeLayer()
            mask.delegate = LoomActionlessDelegate.shared
            mask.frame = rect
            let path = CGMutablePath()
            path.move(to: CGPoint(x: rect.width / 2, y: 0))
            path.addLine(to: CGPoint(x: rect.width, y: rect.height))
            path.addLine(to: CGPoint(x: 0, y: rect.height * 0.4))
            path.closeSubpath()
            mask.path = path
            return mask
        }
        let root = makeRoot()
        let caster = box(CGRect(x: 10, y: 20, width: 60, height: 60), nil, in: root)
        shade(caster)
        let masked = box(CGRect(x: 0, y: 0, width: 60, height: 60), color(1, 0.4, 0.2), in: caster)
        masked.mask = star(masked.bounds)
        let own = box(CGRect(x: 90, y: 20, width: 60, height: 60), color(0.2, 0.7, 0.4), in: root)
        shade(own)
        own.mask = star(CGRect(x: 0, y: 0, width: 70, height: 75))
        try compare(root, "shadow-masked", tolerance: 8, allowed: 0.005)
    }

    func testShadowPathAndOverflow() throws {
        let root = makeRoot()
        let shaped = box(CGRect(x: 20, y: 20, width: 40, height: 40), color(0.9, 0.9, 0.2), in: root)
        shade(shaped)
        shaped.shadowPath = CGPath(ellipseIn: CGRect(x: -5, y: -5, width: 50, height: 50), transform: nil)
        let card = box(CGRect(x: 90, y: 30, width: 40, height: 40), color(1, 1, 1), in: root)
        shade(card)
        box(CGRect(x: 30, y: 30, width: 30, height: 30), color(0.8, 0.2, 0.6), in: card)
        try compare(root, "shadow-path", tolerance: 8, allowed: 0.005)
    }

    func testAStillShadowIsNotBuiltAgainWhenItMoves() throws {
        let root = makeRoot()
        let group = box(CGRect(x: 30, y: 20, width: 60, height: 50), nil, in: root)
        shade(group)
        let child = box(CGRect(x: 0, y: 0, width: 40, height: 30), color(1, 0.4, 0.2), in: group)
        let mirror = GPUIMirror()
        func shadowed() throws -> [GPUIItem] {
            _ = mirror.frame(root: root, size: size, scale: scale, time: 1)
            let first = try XCTUnwrap(mirror.items.firstIndex { if case .beginShadow = $0 { return true } else { return false } })
            return Array(mirror.items[first ... (try XCTUnwrap(mirror.items.lastIndex(of: .endShadow)))])
        }
        let before = try shadowed()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        group.position.x += 13.5
        CATransaction.commit()
        XCTAssertEqual(try shadowed(), before)
        child.backgroundColor = color(0, 0, 1)
        XCTAssertNotEqual(try shadowed(), before)
    }

    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state ^ state >> 29
        }
    }

    func testRandomTrees() throws {
        let image = try picture(48, 32)
        let gravities: [CALayerContentsGravity] = [.resize, .resizeAspect, .resizeAspectFill, .center, .top, .bottomRight, .left]
        for seed in 1 ... 40 {
            var generator = Seeded(state: UInt64(seed) &* 7919)
            func chance(_ odds: Double) -> Bool { Double.random(in: 0 ..< 1, using: &generator) < odds }
            func number(_ range: ClosedRange<CGFloat>) -> CGFloat { CGFloat.random(in: range, using: &generator).rounded() }
            let root = makeRoot()
            var parents = [root]
            for _ in 0 ..< 12 {
                let parent = parents[Int.random(in: 0 ..< parents.count, using: &generator)]
                let frame = CGRect(x: number(-10 ... 90), y: number(-10 ... 70), width: number(16 ... 80), height: number(16 ... 60))
                let layer = box(frame, chance(0.7) ? color(number(0 ... 4) / 4, number(0 ... 4) / 4, number(0 ... 4) / 4, chance(0.2) ? 0.5 : 1) : nil, in: parent)
                layer.masksToBounds = chance(0.4)
                layer.isGeometryFlipped = chance(0.2)
                if chance(0.4) { layer.cornerRadius = number(2 ... 8) }
                if chance(0.2) { layer.borderWidth = 2; layer.borderColor = color(0, 0, 0) }
                if chance(0.2) { layer.opacity = 0.5 }
                if chance(0.15) { layer.transform = CATransform3DMakeRotation(number(-3 ... 3), 0, 0, 1) }
                if chance(0.1) { layer.transform = CATransform3DScale(layer.transform, 1.5, 1.5, 1) }
                if chance(0.2) { layer.zPosition = number(-2 ... 2) }
                if chance(0.1) { layer.bounds.origin = CGPoint(x: number(-10 ... 10), y: number(-10 ... 10)) }
                if chance(0.4) {
                    layer.contents = image
                    layer.contentsGravity = gravities[Int.random(in: 0 ..< gravities.count, using: &generator)]
                    if chance(0.3) { layer.contentsRect = CGRect(x: 0.25, y: 0, width: 0.5, height: 0.5) }
                }
                parents.append(layer)
            }
            try compare(root, "tree-\(seed)", tolerance: 32, allowed: 0.025)
        }
    }

    func testLoomDocument() throws {
        let source = """
        VStack(spacing: 6, alignment: .leading) {
            HStack(spacing: 8) {
                Circle().fill("#3366cc").frame(width: 30, height: 30)
                VStack(spacing: 2, alignment: .leading) {
                    Text("Loom").font(size: 14, weight: "semibold")
                    Text("Mirrored by GPUI").font(size: 11).color(.secondary)
                }
            }
            Rect().fill("#cc6633").frame(height: 24).cornerRadius(6).fillWidth()
        }.padding(10).fillWidth().fillHeight()
        """
        let view = LoomView(document: try LoomCompiler.compile(source), theme: .light, frame: CGRect(origin: .zero, size: size), trust: .app)
        view.updateNow()
        CATransaction.flush()
        let layer = try XCTUnwrap(view.layer)
        let root = makeRoot()
        layer.isGeometryFlipped = false
        layer.frame = root.bounds
        root.addSublayer(layer)
        try compare(root, "document", tolerance: 40, allowed: 0.02)
        withExtendedLifetime(view) {}
    }
}
#endif
