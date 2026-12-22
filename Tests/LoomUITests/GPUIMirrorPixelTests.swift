#if DEBUG && os(macOS)
import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomUI

final class GPUIMirrorPixelTests: XCTestCase {
    private static let bridge: ValueTransformer? = {
        guard let path = ProcessInfo.processInfo.environment["LOOM_GPUI_BUNDLE"],
              let type = Bundle(path: path)?.principalClass as? ValueTransformer.Type else { return nil }
        return type.init()
    }()

    private let size = CGSize(width: 160, height: 120)
    private let scale: CGFloat = 2
    private var width: Int { Int(size.width * scale) }
    private var height: Int { Int(size.height * scale) }

    private func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    private func makeRoot() -> CALayer {
        let root = CALayer()
        root.isGeometryFlipped = true
        root.frame = CGRect(origin: .zero, size: size)
        root.backgroundColor = color(1, 1, 1)
        return root
    }

    @discardableResult
    private func box(_ frame: CGRect, _ fill: CGColor?, in parent: CALayer) -> CALayer {
        let layer = CALayer()
        layer.delegate = LoomActionlessDelegate.shared
        layer.contentsScale = scale
        layer.frame = frame
        layer.backgroundColor = fill
        parent.addSublayer(layer)
        return layer
    }

    private func picture(_ width: Int, _ height: Int) throws -> CGImage {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for (index, tint) in [color(1, 0, 0), color(0, 1, 0), color(0, 0, 1), color(1, 1, 0, 0.5)].enumerated() {
            context.setFillColor(tint)
            context.fill(CGRect(x: index % 2 * width / 2, y: index / 2 * height / 2, width: width / 2, height: height / 2))
        }
        return try XCTUnwrap(context.makeImage())
    }

    private func reference(_ root: CALayer) throws -> [UInt8] {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let renderer = CARenderer(mtlTexture: texture, options: [kCARendererMetalCommandQueue: queue, kCARendererColorSpace: space])
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let canvas = CALayer()
        canvas.frame = CGRect(x: 0, y: 0, width: width, height: height)
        root.transform = CATransform3DMakeScale(scale, scale, 1)
        root.position = CGPoint(x: width / 2, y: height / 2)
        canvas.addSublayer(root)
        renderer.layer = canvas
        renderer.bounds = canvas.bounds
        CATransaction.commit()
        CATransaction.flush()
        renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        renderer.addUpdate(renderer.bounds)
        renderer.render()
        renderer.endFrame()
        let buffer = try XCTUnwrap(queue.makeCommandBuffer())
        buffer.commit()
        buffer.waitUntilCompleted()
        renderer.layer = nil
        root.removeFromSuperlayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.transform = CATransform3DIdentity
        root.position = CGPoint(x: size.width / 2, y: size.height / 2)
        CATransaction.commit()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return (0 ..< height).reversed().flatMap { pixels[($0 * width * 4) ..< (($0 + 1) * width * 4)] }
    }

    private func mirrored(_ root: CALayer) throws -> [UInt8] {
        guard let bridge = Self.bridge else { throw XCTSkip("set LOOM_GPUI_BUNDLE to the bundle built by Devkit/gpui/build.sh") }
        let mirror = GPUIMirror()
        let frame = mirror.frame(root: root, size: size, scale: scale, time: 1)
        let request: [Any] = ["render", width, height, Double(scale), frame.data]
        return [UInt8](try XCTUnwrap(bridge.transformedValue(request) as? Data))
    }

    private func save(_ pixels: [UInt8], _ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["LOOM_GPUI_SHOTS"], let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }

    private func compare(_ root: CALayer, _ name: String, tolerance: Int = 24, allowed: Double = 0.01, line: UInt = #line) throws {
        let mirrored = try mirrored(root)
        let reference = try reference(root)
        save(mirrored, name + "-gpui")
        save(reference, name + "-ca")
        var different = 0
        for pixel in 0 ..< width * height {
            let worst = (0 ..< 4).map { (channel: Int) -> Int in
                let index: Int = pixel * 4 + channel
                return abs(Int(mirrored[index]) - Int(reference[index]))
            }.max() ?? 0
            if worst > tolerance { different += 1 }
        }
        let share = Double(different) / Double(width * height)
        print("MEASURE pixels \(name): \(String(format: "%.3f", share * 100))% differ")
        XCTAssertLessThanOrEqual(share, allowed, name, line: line)
    }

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
        let root = makeRoot()
        let wallpaper = box(CGRect(x: 0, y: 0, width: 160, height: 120), color(0.55, 0.72, 0.52), in: root)
        let pattern = box(CGRect(x: 20, y: 20, width: 80, height: 60), color(0, 0, 0), in: wallpaper)
        pattern.opacity = 0.5
        pattern.compositingFilter = "softLightBlendMode"
        try compare(root, "soft-light", tolerance: 12, allowed: 0.01)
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
        try compare(root, "content-shadow", allowed: 0.02)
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
