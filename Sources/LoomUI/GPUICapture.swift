#if (DEBUG || LOOM_BENCH) && os(macOS)
import AppKit
import CoreImage
import Metal
import QuartzCore

public enum LoomHeadless {
    public static let enabled = ProcessInfo.processInfo.environment["LOOM_HEADLESS"] == "1"
    public static let scale: CGFloat = 2
    public static let frame = CGRect(x: 0, y: 0, width: 1080, height: 800)
    private static let device = MTLCreateSystemDefaultDevice()
    private static let queue = device?.makeCommandQueue()

    public static func start() {
        guard enabled else { return }
        LoomFrameClock.assumeVisible = true
        LoomFrameClock.benchRate = 60
    }

    private static let dump = ProcessInfo.processInfo.environment["LOOM_GPUI_DUMP"].map { URL(fileURLWithPath: $0) }

    public static func image(of window: NSWindow) -> CGImage? {
        guard let root = window.contentView?.layer else { return nil }
        window.displayIfNeeded()
        display(root)
        CATransaction.flush()
        let mirrored = LoomGPUIHost.surface(for: window)?.showsFrames == true ? mirrored(root) : nil
        if LoomGPUIHost.enabled, mirrored == nil { return nil }
        if mirrored != nil { record(window, root) }
        return composed(window, below: mirrored, layers: layers(root, masked: true))
    }

    private static func display(_ layer: CALayer) {
        layer.displayIfNeeded()
        layer.sublayers?.forEach(display)
    }

    private static func composed(_ window: NSWindow, below: CGImage?, layers: CGImage?) -> CGImage? {
        guard let content = window.contentView, let layers else { return nil }
        let bounds = CGRect(origin: .zero, size: content.bounds.size)
        let frame = CGRect(x: 0, y: 0, width: window.frame.width, height: max(window.frame.height, bounds.height))
        return LoomRaster.image(in: frame, scale: scale, flipped: false, space: LoomRasterSpace.sRGB) { context in
            context.setFillColor(window.backgroundColor.cgColor)
            context.fill(frame)
            if let below { context.draw(below, in: bounds) }
            context.draw(layers, in: bounds)
        }
    }

    private static func pixels(_ size: CGSize) -> (width: Int, height: Int) {
        (Int((size.width * scale).rounded()), Int((size.height * scale).rounded()))
    }

    private static func layers(_ root: CALayer, masked: Bool) -> CGImage? {
        guard #available(macOS 10.14, *) else { return nil }
        let side = pixels(root.bounds.size)
        guard side.width > 0, side.height > 0, let device, let queue, let copy = LoomLayerCopy(root, presentation: true)?.make() else { return nil }
        guard let texture = LoomElementCapture.clearedTexture(width: side.width, height: side.height, mipmapped: false, device: device, queue: queue) else { return nil }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        copy.anchorPoint = .zero
        copy.position = .zero
        copy.transform = CATransform3DMakeScale(scale, scale, 1)
        if !masked { copy.mask = nil }
        let canvas = LoomGPUIPlainLayer()
        canvas.bounds = CGRect(x: 0, y: 0, width: side.width, height: side.height)
        canvas.anchorPoint = .zero
        canvas.addSublayer(copy)
        let renderer = CARenderer(mtlTexture: texture, options: [kCARendererColorSpace: LoomRasterSpace.sRGB, kCARendererMetalCommandQueue: queue])
        renderer.layer = canvas
        renderer.bounds = canvas.bounds
        CATransaction.commit()
        CATransaction.flush()
        renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        renderer.addUpdate(renderer.bounds)
        renderer.render()
        renderer.endFrame()
        renderer.layer = nil
        guard let drained = queue.makeCommandBuffer() else { return nil }
        drained.commit()
        drained.waitUntilCompleted()
        guard let image = CIImage(mtlTexture: texture, options: [.colorSpace: LoomRasterSpace.sRGB]) else { return nil }
        return CIContext(mtlDevice: device).createCGImage(image, from: image.extent, format: .BGRA8, colorSpace: LoomRasterSpace.sRGB)
    }

    private static func mirrored(_ root: CALayer) -> CGImage? {
        let side = pixels(root.bounds.size)
        let mirror = GPUIMirror()
        mirror.resources.asynchronousPixels = .max
        let frame = mirror.frame(root: root, size: root.bounds.size, scale: scale, time: CACurrentMediaTime())
        guard let data = LoomGPUIRenderer.call(["render", side.width, side.height, Double(scale), frame.data]) as? Data,
              data.count == side.width * side.height * 4, let provider = CGDataProvider(data: data as CFData) else {
            NSLog("Loom GPUI capture: the renderer refused %d bytes", frame.data.count)
            return nil
        }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        return CGImage(width: side.width, height: side.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side.width * 4,
                       space: LoomRasterSpace.sRGB, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private static func record(_ window: NSWindow, _ root: CALayer) {
        guard let dump else { return }
        if let image = composed(window, below: nil, layers: layers(root, masked: false)) {
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: dump.appendingPathComponent("same.png"))
        }
        var lines: [String] = []
        describe(root, depth: 0, kinds: GPUIMirror(), into: &lines)
        try? lines.joined(separator: "\n").write(to: dump.appendingPathComponent("tree.txt"), atomically: true, encoding: .utf8)
    }

    private static func describe(_ layer: CALayer, depth: Int, kinds: GPUIMirror, into lines: inout [String]) {
        guard !layer.isHidden, layer.opacity > 0.001, depth < 60 else { return }
        let owner = layer.delegate.map { " @\(type(of: $0))" } ?? ""
        let contents = layer.contents.map { " contents=\(CFCopyTypeIDDescription(CFGetTypeID($0 as AnyObject)) as String? ?? "?")" } ?? ""
        var marks = layer.masksToBounds ? " clips" : ""
        if let mask = layer.mask { marks += " mask=\(type(of: mask))" }
        if layer.isGeometryFlipped { marks += " flipped" }
        if let filters = layer.filters, !filters.isEmpty { marks += " filters=\(filters)" }
        if let filter = layer.compositingFilter { marks += " blend=\(filter)" }
        if layer.cornerRadius > 0 { marks += " r=\(layer.cornerRadius)" }
        if layer.opacity < 1 { marks += " a=\(layer.opacity)" }
        if layer.zPosition != 0 { marks += " z=\(layer.zPosition)" }
        let animations = layer.animationKeys().map { " anim=\($0.joined(separator: ","))" } ?? ""
        let fill = layer.backgroundColor.map { " bg=\(String(kinds.color($0), radix: 16))" } ?? ""
        let frame = layer.frame
        lines.append(String(repeating: " ", count: depth) + "\(type(of: layer))\(owner) [\(frame.minX),\(frame.minY) \(frame.width)x\(frame.height)] \(kinds.classify(layer).kind)\(fill)\(contents)\(marks)\(animations)")
        for child in layer.sublayers ?? [] { describe(child, depth: depth + 1, kinds: kinds, into: &lines) }
    }
}
#endif
