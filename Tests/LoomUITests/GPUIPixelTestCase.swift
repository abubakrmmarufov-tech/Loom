#if DEBUG && os(macOS)
import AppKit
import XCTest
@testable import LoomUI

class GPUIPixelTestCase: XCTestCase {
    private static let bridge: ValueTransformer? = {
        guard let path = ProcessInfo.processInfo.environment["LOOM_GPUI_BUNDLE"],
              let type = Bundle(path: path)?.principalClass as? ValueTransformer.Type else { return nil }
        return type.init()
    }()

    var size: CGSize { CGSize(width: 160, height: 120) }
    let scale: CGFloat = 2
    private var width: Int { Int(size.width * scale) }
    private var height: Int { Int(size.height * scale) }

    func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    func makeRoot() -> CALayer {
        let root = CALayer()
        root.isGeometryFlipped = true
        root.frame = CGRect(origin: .zero, size: size)
        root.backgroundColor = color(1, 1, 1)
        return root
    }

    @discardableResult
    func box(_ frame: CGRect, _ fill: CGColor?, in parent: CALayer) -> CALayer {
        let layer = CALayer()
        layer.delegate = LoomActionlessDelegate.shared
        layer.contentsScale = scale
        layer.frame = frame
        layer.backgroundColor = fill
        parent.addSublayer(layer)
        return layer
    }

    func picture(_ width: Int, _ height: Int) throws -> CGImage {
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

    func compare(_ root: CALayer, _ name: String, tolerance: Int = 24, allowed: Double = 0.01, line: UInt = #line) throws {
        let mirrored = try mirrored(root)
        let reference = try reference(root)
        save(mirrored, name + "-gpui")
        save(reference, name + "-ca")
        var different = 0
        for pixel in 0 ..< width * height {
            let differences = (0 ..< 4).map { channel -> Int in
                let index = pixel * 4 + channel
                return abs(Int(mirrored[index]) - Int(reference[index]))
            }
            let worst = differences.max() ?? 0
            if worst > tolerance { different += 1 }
        }
        let share = Double(different) / Double(width * height)
        print("MEASURE pixels \(name): \(String(format: "%.3f", share * 100))% differ")
        XCTAssertLessThanOrEqual(share, allowed, name, line: line)
    }
}
#endif
