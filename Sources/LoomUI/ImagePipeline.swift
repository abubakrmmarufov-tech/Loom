import AppKit
import CoreImage
import Accelerate
import LoomCore

public final class LoomImagePipeline: LoomImageSource {
    public typealias Deliver = (_ image: CGImage?, _ final: Bool) -> Void
    public typealias Loader = (_ name: String, _ size: CGSize, _ scale: CGFloat, _ deliver: @escaping Deliver) -> (() -> Void)?
    public typealias BakingLoader = (_ name: String, _ size: CGSize, _ scale: CGFloat, _ options: LoomImageOptions, _ deliver: @escaping Deliver) -> (() -> Void)?

    private enum Entry {
        case raw(Loader)
        case baked(BakingLoader)
    }

    struct Key: Hashable {
        let name: String
        let width: CGFloat
        let height: CGFloat
        let scale: CGFloat
        let options: LoomImageOptions
    }

    static let cache = LoomImageCache<Key>(byteLimit: 64 << 20, countLimit: 4096)
    static let partial = LoomImageCache<Key>(byteLimit: 16 << 20, countLimit: 1024)
    private static let work: OperationQueue = {
        let q = OperationQueue()
        q.name = "loom.images"
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .userInitiated
        return q
    }()

    public static func background(_ block: @escaping () -> Void) {
        work.addOperation(block)
    }

    private final class Subscriber {
        let update: (CGImage?, Bool) -> Void
        var shown: Bool
        var visible = true
        init(update: @escaping (CGImage?, Bool) -> Void, shown: Bool) {
            self.update = update
            self.shown = shown
        }
    }

    private final class Job {
        let key: LoomImagePipeline.Key
        var subscribers: [ObjectIdentifier: Subscriber] = [:]
        var cancelLoad: (() -> Void)?
        private let lock = NSLock()
        private var input: (() -> Void)?
        private var worker: Operation?
        private var stopped = false
        private var receivedFinal = false
        private var visible = true

        init(key: LoomImagePipeline.Key) { self.key = key }

        var isVisible: Bool {
            lock.lock()
            defer { lock.unlock() }
            return visible
        }

        func updatePriority() {
            let visible = subscribers.values.contains { $0.visible }
            lock.lock()
            if self.visible != visible {
                self.visible = visible
                worker?.queuePriority = visible ? .veryHigh : .low
            }
            lock.unlock()
        }

        var cancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return stopped
        }

        func cancel() {
            lock.lock()
            stopped = true
            input = nil
            worker?.cancel()
            worker = nil
            lock.unlock()
            LoomImagePipeline.removeDelivery(for: self)
        }

        func submit(final: Bool, _ transform: @escaping () -> Void) {
            lock.lock()
            defer { lock.unlock() }
            guard !stopped, !receivedFinal else { return }
            receivedFinal = final
            input = transform
            if worker == nil { scheduleWorker() }
        }

        private func scheduleWorker() {
            let operation = BlockOperation { [weak self] in self?.runWorker() }
            operation.queuePriority = visible ? .veryHigh : .low
            worker = operation
            LoomImagePipeline.work.addOperation(operation)
        }

        private func runWorker() {
            lock.lock()
            let transform = input
            input = nil
            lock.unlock()
            transform?()
            lock.lock()
            if input != nil {
                scheduleWorker()
            } else {
                worker = nil
            }
            lock.unlock()
        }
    }

    private var loaders: [(prefix: String, loader: Entry)] = []
    private var jobs: [Key: Job] = [:]
    private var pending: [(Job, () -> (() -> Void)?)] = []

    public private(set) var loads = 0
    public var inlineMediaFactory: ((_ id: String, _ size: CGSize, _ tint: CGColor) -> LoomInlineMedia?)?
    public var activeLoads: Int { jobs.count }

    public init() {
        LoomCaches.watchMemoryPressure()
    }

    deinit {
        for job in jobs.values {
            job.cancel()
            job.cancelLoad?()
        }
    }

    public func register(_ prefix: String, loader: @escaping Loader) {
        loaders.append((prefix, .raw(loader)))
    }

    public func register(_ prefix: String, baking loader: @escaping BakingLoader) {
        loaders.append((prefix, .baked(loader)))
    }

    public func handles(_ name: String) -> Bool {
        loaders.contains { name.hasPrefix($0.prefix) }
    }

    public func appliesTransforms(_ name: String) -> Bool { handles(name) }

    public func inlineMedia(_ id: String, size: CGSize, tint: CGColor) -> LoomInlineMedia? {
        inlineMediaFactory?(id, size, tint)
    }

    public func imageSize(_ name: String, scale: CGFloat) -> CGSize? { nil }

    public func loadImage(_ name: String, size: CGSize, scale: CGFloat, update: @escaping (CGImage?, Bool) -> Void) -> LoomImageRequest? {
        loadImage(name, size: size, scale: scale, options: LoomImageOptions(), update: update)
    }

    public static func key(_ name: String, size: CGSize, scale: CGFloat, options: LoomImageOptions) -> String {
        "\(name)|\(size.width)x\(size.height)@\(scale)|\(options.key)"
    }

    public static var cachedBytes: Int { cache.bytes + partial.bytes }

    public static func purge() {
        cache.removeAll()
        partial.removeAll()
    }

    public func loadImage(_ name: String, size: CGSize, scale: CGFloat, options: LoomImageOptions, update: @escaping (CGImage?, Bool) -> Void) -> LoomImageRequest? {
        let key = Key(name: name, width: size.width, height: size.height, scale: scale, options: options)
        if let done = LoomImagePipeline.cache.get(key) {
            update(done, false)
            return nil
        }
        guard let loader = loaders.first(where: { name.hasPrefix($0.prefix) })?.loader else { return nil }
        var shown = false
        if let stage = LoomImagePipeline.partial.get(key), let image = stage {
            update(image, false)
            shown = true
        }
        let job: Job
        if let existing = jobs[key] {
            job = existing
        } else {
            job = Job(key: key)
            jobs[key] = job
            loads += 1
            pending.append((job, { [weak self, weak job] in
                guard let job, !job.cancelled else { return nil }
                let receive: (CGImage?, Bool, Bool) -> Void = { [weak self, weak job] image, final, baked in
                    guard let job, final || image != nil else { return }
                    job.submit(final: final) { [weak self, weak job] in
                        guard let job, !job.cancelled else { return }
                        let ready: CGImage?
                        if baked {
                            ready = image.flatMap(LoomImagePipeline.raster) ?? image
                        } else {
                            ready = image.flatMap { LoomImageTransform.apply($0, size: size, scale: scale, options: options) }
                        }
                        guard final || ready != nil else { return }
                        LoomImagePipeline.enqueueDelivery(for: job) { [weak self, weak job] in
                            guard let job else { return }
                            self?.deliver(job, ready, final: final)
                        }
                    }
                }
                switch loader {
                case let .raw(loader):
                    return loader(name, size, scale) { image, final in receive(image, final, false) }
                case let .baked(loader):
                    return loader(name, size, scale, options) { image, final in receive(image, final, true) }
                }
            }))
            if pending.count == 1 {
                DispatchQueue.main.async { [weak self] in self?.startPending() }
            }
        }
        let subscriber = Subscriber(update: update, shown: shown)
        let id = ObjectIdentifier(subscriber)
        job.subscribers[id] = subscriber
        job.updatePriority()
        return LoomImageRequest(priority: { [weak self, weak job] visible in
            guard let self, let job, self.jobs[job.key] === job, let subscriber = job.subscribers[id] else { return false }
            if subscriber.visible != visible {
                subscriber.visible = visible
                job.updatePriority()
            }
            return true
        }, cancel: { [weak self, weak job] in
            guard let self, let job, self.jobs[job.key] === job else { return }
            job.subscribers[id] = nil
            if job.subscribers.isEmpty {
                self.jobs[job.key] = nil
                job.cancel()
                job.cancelLoad?()
                job.cancelLoad = nil
            } else {
                job.updatePriority()
            }
        })
    }

    static func raster(_ image: CGImage) -> CGImage? {
        guard let space = image.colorSpace, space.model == .rgb, image.bitsPerComponent == 8, let bitmap = LoomBitmap(width: image.width, height: image.height, space: space) else { return nil }
        bitmap.context.setBlendMode(.copy)
        bitmap.context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return bitmap.makeImage()
    }

    private static let deliveryLock = NSLock()
    private static var deliveries: [() -> Void] = []

    public static func onMain(_ action: @escaping () -> Void) {
        deliveryLock.lock()
        deliveries.append(action)
        let first = deliveries.count == 1
        deliveryLock.unlock()
        if first { DispatchQueue.main.async { drainMain() } }
    }

    private static func drainMain() {
        deliveryLock.lock()
        let batch = deliveries
        deliveries.removeAll(keepingCapacity: true)
        deliveryLock.unlock()
        LoomFrameCommit.deliver {
            for action in batch { action() }
        }
    }

    private struct Delivery {
        let job: Job
        let action: () -> Void
    }

    private static var imageDeliveries: [ObjectIdentifier: Delivery] = [:]
    private static var deliveryScheduled = false

    private static func enqueueDelivery(for job: Job, _ action: @escaping () -> Void) {
        deliveryLock.lock()
        defer { deliveryLock.unlock() }
        guard !job.cancelled else { return }
        imageDeliveries[ObjectIdentifier(job)] = Delivery(job: job, action: action)
        if !deliveryScheduled {
            deliveryScheduled = true
            DispatchQueue.main.async { drainImages() }
        }
    }

    private static func removeDelivery(for job: Job) {
        deliveryLock.lock()
        imageDeliveries[ObjectIdentifier(job)] = nil
        deliveryLock.unlock()
    }

    private static func drainImages() {
        deliveryLock.lock()
        var visible: [ObjectIdentifier] = []
        var speculative: [ObjectIdentifier] = []
        let limit = 12
        for (id, delivery) in imageDeliveries {
            if delivery.job.isVisible {
                visible.append(id)
                if visible.count == limit { break }
            } else if speculative.count < limit {
                speculative.append(id)
            }
        }
        visible += speculative.prefix(limit - visible.count)
        let batch = visible.compactMap { imageDeliveries.removeValue(forKey: $0) }
        deliveryScheduled = !imageDeliveries.isEmpty
        if deliveryScheduled { DispatchQueue.main.async { drainImages() } }
        deliveryLock.unlock()

        LoomFrameCommit.deliver {
            for delivery in batch { delivery.action() }
        }
    }

    private func startPending() {
        let batch = pending
        pending.removeAll()
        let (visible, speculative) = (batch.filter { $0.0.isVisible }, batch.filter { !$0.0.isVisible })
        for (job, start) in visible + speculative where !job.cancelled {
            let cancel = start()
            if job.cancelled { cancel?() } else { job.cancelLoad = cancel }
        }
    }

    private func deliver(_ job: Job, _ image: CGImage?, final: Bool) {
        guard jobs[job.key] === job else { return }
        if final {
            if image != nil { LoomImagePipeline.cache.set(job.key, image) }
            LoomImagePipeline.partial.set(job.key, nil)
            jobs[job.key] = nil
            job.cancelLoad = nil
        } else if image != nil {
            LoomImagePipeline.partial.set(job.key, image)
        }
        guard image != nil || final else { return }
        for s in job.subscribers.values {
            s.update(image, s.shown)
            if image != nil { s.shown = true }
        }
        if final { job.subscribers.removeAll() }
    }
}

public enum LoomImageTransform {
    public static func undoOrientation(_ orientation: CGImagePropertyOrientation, of image: CGImage) -> CGImage? {
        let transform = CIImage(cgImage: image).orientationTransform(for: orientation).inverted()
        let source = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let bounds = source.applying(transform)
        let space = LoomRasterSpace.canonical(image.colorSpace)
        let floating = image.colorSpace?.model == .rgb && image.bitmapInfo.contains(.floatComponents)
        guard let context = CGContext(data: nil, width: Int(bounds.width), height: Int(bounds.height),
                                      bitsPerComponent: floating ? image.bitsPerComponent : 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: floating ? image.bitmapInfo.rawValue : LoomBitmap.bgra) else { return nil }
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        context.concatenate(transform)
        context.draw(image, in: source)
        return context.makeImage()
    }

    public static func mappingPixels(_ image: CGImage, _ body: (inout [UInt8], Int, Int, Int) -> Void) -> CGImage {
        let width = image.width, height = image.height
        let space = LoomRasterSpace.canonical(image.colorSpace)
        guard let drawn = LoomBitmap.draw(width: width, height: height, space: space, { $0.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height)) }),
              let data = drawn.dataProvider?.data else { return image }
        var pixels = [UInt8](data as Data)
        body(&pixels, width, height, drawn.bytesPerRow)
        return LoomBitmap.image(pixels, width: width, height: height, bytesPerRow: drawn.bytesPerRow, space: space) ?? image
    }

    public static func copied(_ image: CGImage, flippingRows: Bool = false) -> CGImage? {
        guard let data = image.dataProvider?.data as Data?, let space = image.colorSpace else { return nil }
        let row = image.bytesPerRow, height = image.height
        guard row > 0, data.count / row >= height else { return nil }
        var bytes = Data(capacity: row * height)
        for y in 0 ..< height {
            let start = data.startIndex + (flippingRows ? height - 1 - y : y) * row
            bytes.append(data[start ..< start + row])
        }
        guard let provider = CGDataProvider(data: bytes as CFData) else { return nil }
        return CGImage(width: image.width, height: height, bitsPerComponent: image.bitsPerComponent, bitsPerPixel: image.bitsPerPixel,
                       bytesPerRow: row, space: space, bitmapInfo: image.bitmapInfo, provider: provider, decode: nil,
                       shouldInterpolate: image.shouldInterpolate, intent: image.renderingIntent)
    }

    public static func tinted(_ image: CGImage, color: CGColor, space: CGColorSpace) -> CGImage {
        ImageLayer.tinted(image, color, space: space) ?? image
    }

    public static func apply(_ image: CGImage, size: CGSize, scale: CGFloat, options: LoomImageOptions) -> CGImage? {
        guard scale > 0, let (pw, ph) = LoomRuntimeLimits.bitmap(width: size.width, height: size.height, scale: scale, rounding: .toNearestOrAwayFromZero),
              let bitmap = LoomBitmap(width: pw, height: ph, space: LoomRasterSpace.sRGB) else { return nil }
        let ctx = bitmap.context
        ctx.scaleBy(x: scale, y: scale)
        ctx.interpolationQuality = .medium
        let bounds = CGRect(origin: .zero, size: size)
        let rect = drawRect(CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale), in: bounds, mode: options.contentMode)
        ctx.setBlendMode(.copy)
        ctx.draw(image, in: rect)
        let output = options.blur > 0 ? blur(bitmap, radius: options.blur * scale) : bitmap
        guard options.hasCorners else { return output.makeImage() }
        return addCorners(output.context, scale: scale, options: options)
    }

    public static func slice(_ mode: String) -> NSEdgeInsets? {
        guard mode.hasPrefix("slice") else { return nil }
        return insets(mode.dropFirst(5))
    }

    public static func nine(_ mode: String) -> NSEdgeInsets? {
        guard mode.hasPrefix("nine") else { return nil }
        return insets(mode.dropFirst(4))
    }

    static func insets(_ args: Substring) -> NSEdgeInsets {
        let v = args.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }.map { CGFloat(max(0, $0)) }
        switch v.count {
        case 1: return NSEdgeInsets(top: v[0], left: v[0], bottom: v[0], right: v[0])
        case 2: return NSEdgeInsets(top: v[0], left: v[1], bottom: v[0], right: v[1])
        case 4: return NSEdgeInsets(top: v[0], left: v[1], bottom: v[2], right: v[3])
        default: return NSEdgeInsets()
        }
    }

    public static func contentsCenter(_ insets: NSEdgeInsets, imageSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        var r = CGRect(x: 0, y: 0, width: 1, height: 1)
        if insets.left > 0 || insets.right > 0 {
            r.origin.x = (insets.left + 0.49) / imageSize.width
            r.size.width = (imageSize.width - (insets.left + insets.right + 1) + 0.02) / imageSize.width
        }
        if insets.top > 0 || insets.bottom > 0 {
            r.origin.y = (insets.top + 0.49) / imageSize.height
            r.size.height = (imageSize.height - (insets.top + insets.bottom + 1) + 0.02) / imageSize.height
        }
        return r
    }

    public static func drawSlice(_ img: CGImage, in ctx: CGContext, bounds: CGRect, insets: NSEdgeInsets, scale: CGFloat) {
        let iw = CGFloat(img.width) / scale, ih = CGFloat(img.height) / scale
        let l = min(insets.left, iw), r = min(insets.right, iw - l), t = min(insets.top, ih), b = min(insets.bottom, ih - t)
        let sx = [0, l, iw - r, iw], sy = [0, t, ih - b, ih]
        let dx = [bounds.minX, bounds.minX + l, bounds.maxX - r, bounds.maxX], dyTop = [0, t, bounds.height - b, bounds.height]
        for row in 0..<3 {
            for col in 0..<3 {
                let sw = sx[col + 1] - sx[col], sh = sy[row + 1] - sy[row]
                let dw = dx[col + 1] - dx[col], dh = dyTop[row + 1] - dyTop[row]
                guard sw > 0, sh > 0, dw > 0, dh > 0 else { continue }
                let kx = dw / sw, ky = dh / sh
                let dest = CGRect(x: dx[col], y: bounds.maxY - dyTop[row + 1], width: dw, height: dh)
                ctx.saveGState()
                ctx.clip(to: dest)
                ctx.draw(img, in: CGRect(x: dest.minX - sx[col] * kx, y: dest.maxY + sy[row] * ky - ih * ky, width: iw * kx, height: ih * ky))
                ctx.restoreGState()
            }
        }
    }

    public static func drawRect(_ imageSize: CGSize, in bounds: CGRect, mode: String) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return bounds }
        switch mode {
        case "stretch", "resize":
            return bounds
        case "center":
            return CGRect(x: bounds.midX - imageSize.width / 2, y: bounds.midY - imageSize.height / 2, width: imageSize.width, height: imageSize.height)
        case "fit", "aspect":
            let k = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
            let w = imageSize.width * k, h = imageSize.height * k
            return CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
        default:
            let k = max(bounds.width / imageSize.width, bounds.height / imageSize.height)
            let w = imageSize.width * k, h = imageSize.height * k
            return CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
        }
    }

    private static func blur(_ bitmap: LoomBitmap, radius: CGFloat) -> LoomBitmap {
        let ctx = bitmap.context
        guard let k = UInt32(exactly: max(3, (radius * 3 * sqrt(2 * .pi) / 4).rounded())),
              let output = LoomBitmap(width: ctx.width, height: ctx.height, space: LoomRasterSpace.sRGB),
              let data = ctx.data, let tmpData = output.context.data else { return bitmap }
        var src = vImage_Buffer(data: data, height: vImagePixelCount(ctx.height), width: vImagePixelCount(ctx.width), rowBytes: ctx.bytesPerRow)
        var tmp = vImage_Buffer(data: tmpData, height: src.height, width: src.width, rowBytes: output.bytesPerRow)
        let kernel = k | 1
        let flags = vImage_Flags(kvImageEdgeExtend)
        return withExtendedLifetime((bitmap, output)) {
            guard vImageBoxConvolve_ARGB8888(&src, &tmp, nil, 0, 0, kernel, kernel, nil, flags) == kvImageNoError,
                  vImageBoxConvolve_ARGB8888(&tmp, &src, nil, 0, 0, kernel, kernel, nil, flags) == kvImageNoError,
                  vImageBoxConvolve_ARGB8888(&src, &tmp, nil, 0, 0, kernel, kernel, nil, flags) == kvImageNoError else { return bitmap }
            return output
        }
    }

    private struct MaskKey: Hashable { let kind: Int; let radius: Int }
    private static let maskLock = NSLock()
    private static var masks: [MaskKey: (bytes: [UInt8], side: Int, rowBytes: Int)] = [:]

    private static func mask(kind: Int, radius: Int) -> (bytes: [UInt8], side: Int, rowBytes: Int)? {
        let key = MaskKey(kind: kind, radius: radius)
        maskLock.lock()
        if let m = masks[key] { maskLock.unlock(); return m }
        maskLock.unlock()
        guard let (side, _) = LoomRuntimeLimits.bitmap(width: CGFloat(radius), height: CGFloat(radius), scale: 1),
              let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: LoomRasterSpace.sRGB, bitmapInfo: LoomBitmap.bgra) else { return nil }
        ctx.setBlendMode(.copy)
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        let r = CGFloat(radius), d = r * 2
        let rect: CGRect
        switch kind {
        case 0: rect = CGRect(x: 0, y: -r, width: d, height: d)
        case 1: rect = CGRect(x: -r, y: -r, width: d, height: d)
        case 2: rect = CGRect(x: 0, y: 0, width: d, height: d)
        default: rect = CGRect(x: -r, y: 0, width: d, height: d)
        }
        ctx.fillEllipse(in: rect)
        guard let image = ctx.makeImage(), let data = image.dataProvider?.data else { return nil }
        let m = (Array(data as Data), side, image.bytesPerRow)
        maskLock.lock()
        if masks.count >= 64 { masks.removeAll() }
        masks[key] = m
        maskLock.unlock()
        return m
    }

    private static func addCorners(_ image: CGContext, scale: CGFloat, options: LoomImageOptions) -> CGImage? {
        let corners = [options.topLeft, options.topRight, options.bottomLeft, options.bottomRight]
        let width = image.width, height = image.height, rowBytes = image.bytesPerRow
        guard let source = image.data else { return nil }
        var pixels = withExtendedLifetime(image) { Data(bytes: source, count: rowBytes * height) }

        @inline(__always) func apply(_ shade: (Int, UInt8) -> Void) {
            for (kind, radius) in corners.enumerated() where radius > .ulpOfOne {
                guard let r = Int(exactly: (radius * scale).rounded(.towardZero)), r > 0,
                      let m = mask(kind: kind, radius: r) else { continue }
                let x = kind == 1 || kind == 3 ? width - m.side : 0
                let y = kind >= 2 ? height - m.side : 0
                let columns = max(0, -x)..<min(width - x, m.side)
                for row in max(0, -y)..<min(height - y, m.side) {
                    let dst = (y + row) * rowBytes + x * 4
                    let src = row * m.rowBytes
                    for col in columns {
                        shade(dst + col * 4, m.bytes[src + col * 4 + 3])
                    }
                }
            }
        }

        if #available(macOS 10.14.4, *) {
            var bytes = pixels.mutableSpan
            apply { i, a in
                if a == 255 { return }
                if a == 0 {
                    bytes[i] = 0
                    bytes[i + 1] = 0
                    bytes[i + 2] = 0
                    bytes[i + 3] = 0
                    return
                }
                bytes[i] = UInt8(UInt16(bytes[i]) * UInt16(a) / 255)
                bytes[i + 1] = UInt8(UInt16(bytes[i + 1]) * UInt16(a) / 255)
                bytes[i + 2] = UInt8(UInt16(bytes[i + 2]) * UInt16(a) / 255)
                bytes[i + 3] = UInt8(UInt16(bytes[i + 3]) * UInt16(a) / 255)
            }
        } else {
            apply { i, a in
                for c in i..<(i + 4) {
                    pixels[c] = UInt8(UInt16(pixels[c]) * UInt16(a) / 255)
                }
            }
        }
        guard let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
                       space: LoomRasterSpace.sRGB, bitmapInfo: CGBitmapInfo(rawValue: LoomBitmap.bgra), provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }
}

public func addAvatarBubblePath(context: CGContext, rect: CGRect) {
    if let path = LoomEffects.vectorPath("M60,30.274903 C60,46.843446 46.568544,60.274904 30,60.274904 C13.431458,60.274904 0,46.843446 0,30.274903 C0,23.634797 2.158635,17.499547 5.810547,12.529785 L6.036133,12.226074 C6.921364,10.896042 7.367402,8.104698 5.548828,5.316895 C3.606939,2.340088 1.186019,0.979668 2.399414,0.470215 C3.148032,0.156204 7.572027,0.000065 10.764648,1.790527 C12.148517,2.56662 13.2296,3.342422 14.09224,4.039734 C14.42622,4.309704 14.892063,4.349773 15.265962,4.138523 C19.618079,1.679604 24.644722,0.274902 30,0.274902 C46.568544,0.274902 60,13.70636 60,30.274903 Z ") {
        let sx = rect.width / 60.0
        let sy = rect.height / 60.0
        var transform = CGAffineTransform(a: sx, b: 0.0, c: 0.0, d: -sy, tx: rect.minX, ty: rect.minY + rect.height)
        if let transformedPath = path.copy(using: &transform) {
            context.addPath(transformedPath)
        }
    }
}

public enum EmptyAvatartType {
    case peer(colors: (top: CGColor, bottom: CGColor), letter: [String], font: LoomFont, cornerRadius: CGFloat?)
    case icon(colors: (top: CGColor, bottom: CGColor), icon: CGImage, iconSize: NSSize, cornerRadius: CGFloat?)
}

public func renderEmptyPhoto(_ dimensions: NSSize, type: EmptyAvatartType, bubble: Bool, scale: CGFloat = System.backingScale) -> CGImage? {
    let scale = max(1, scale)
    let context = CGContext.bitmap(size: dimensions, scale: scale, clear: true)
    let size = context.size
    let bounds = CGRect(origin: .zero, size: size)
    switch type {
    case let .peer(colors, _, _, radius), let .icon(colors, _, _, radius):
        if bubble {
            context.withFlippedContext(vertical: true) { addAvatarBubblePath(context: $0, rect: bounds) }
        } else {
            context.addPath(LoomImageOptions(radius: radius ?? size.height / 2).cornerPath(in: bounds))
        }
        context.clip()
        let stops = [colors.top, colors.bottom] as CFArray
        if let gradient = CGGradient(colorsSpace: deviceColorSpace, colors: stops, locations: [1, 0.2]) {
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
        }
    }
    switch type {
    case let .peer(_, letters, font, _):
        let line = LoomCoreTextBackend.line(letters.prefix(2).joined(), font: font, ink: .white)
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        context.textPosition = CGPoint(x: floorToScreenPixels(scale, bounds.midX - ink.midX), y: floorToScreenPixels(scale, bounds.midY - ink.midY))
        CTLineDraw(line, context)
    case let .icon(_, image, box, _):
        let origin = CGPoint(x: floorToScreenPixels(scale, (dimensions.width - box.width) / 2), y: floorToScreenPixels(scale, (dimensions.height - box.height) / 2))
        context.draw(image, in: CGRect(origin: origin, size: box))
    }
    return context.displayImage(content: true)
}

public enum TransformImageResizeMode: Hashable {
    case fill(CGColor)
    case blurBackground
    case none
    case fillTransparent
    case imageColor(CGColor)
}

public enum TransformImageEmptyColor: Equatable, Hashable {
    case color(CGColor)
    case fill(CGColor)
    case gradient(colors: [CGColor], intensity: CGFloat, rotation: Int32?)
}

public struct TransformImageArguments: Hashable {
    public let corners: LoomImageOptions
    public let imageSize: NSSize
    public let boundingSize: NSSize
    public let resizeMode: TransformImageResizeMode
    public let emptyColor: TransformImageEmptyColor?
    public let scale: CGFloat
    public let mirror: Bool
    public let someObject: Int

    public func hash(into hasher: inout Hasher) {
        hasher.combine(imageSize.width)
        hasher.combine(imageSize.height)
        hasher.combine(boundingSize.height)
        hasher.combine(boundingSize.width)
        hasher.combine(scale)
        hasher.combine(mirror)
        hasher.combine(someObject)
        hasher.combine(emptyColor)
        hasher.combine(resizeMode)
        hasher.combine(corners)
    }

    public var drawingSize: CGSize {
        CGSize(width: max(boundingSize.width, 1), height: max(boundingSize.height, 1))
    }

    public var drawingRect: CGRect {
        CGRect(origin: .zero, size: boundingSize)
    }

    public init(corners: LoomImageOptions, imageSize: NSSize, boundingSize: NSSize, resizeMode: TransformImageResizeMode = .none, emptyColor: TransformImageEmptyColor? = nil, scale: CGFloat = System.backingScale, someObject: Int = 0, mirror: Bool = false) {
        self.corners = corners
        let minSide = corners.topLeft + corners.topRight
        self.imageSize = NSMakeSize(max(imageSize.width, minSide), max(imageSize.height, minSide))
        self.boundingSize = NSMakeSize(max(boundingSize.width, minSide), max(boundingSize.height, minSide))
        self.resizeMode = resizeMode
        self.emptyColor = emptyColor
        self.scale = scale
        self.someObject = someObject
        self.mirror = mirror
    }
}

public final class ImageDataTransformation {
    public let data: ImageRenderData
    public let prepare: ((TransformImageArguments, ImageRenderData, @escaping () -> Void) -> Void)?
    public let execute: (TransformImageArguments, ImageRenderData) -> CGContext?

    public init(data: ImageRenderData = ImageRenderData(nil, nil, false), prepare: ((TransformImageArguments, ImageRenderData, @escaping () -> Void) -> Void)? = nil, execute: @escaping (TransformImageArguments, ImageRenderData) -> CGContext? = { _, _ in nil }) {
        self.data = data
        self.prepare = prepare
        self.execute = execute
    }
}

public final class ImageRenderData {
    public let thumbnailData: Data?
    public let fullSizeData: Data?
    public let fullSizeComplete: Bool
    public let thumbnailIdentity: String?
    public let fullSizeIdentity: String?

    public init(_ thumbnailData: Data?, _ fullSizeData: Data?, _ fullSizeComplete: Bool, thumbnailIdentity: String? = nil, fullSizeIdentity: String? = nil) {
        self.thumbnailData = thumbnailData
        self.fullSizeData = fullSizeData
        self.fullSizeComplete = fullSizeComplete
        self.thumbnailIdentity = thumbnailData == nil ? nil : thumbnailIdentity
        self.fullSizeIdentity = fullSizeData == nil || !fullSizeComplete ? nil : fullSizeIdentity
    }
}

public struct TransformImageResult {
    public let image: CGImage?
    public let highQuality: Bool

    public init(_ image: CGImage?, _ highQuality: Bool) {
        self.image = image
        self.highQuality = highQuality
    }
}

public extension LoomImagePipeline {
    static var deliverOnMain: (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }
    static var redrawScope: (() -> Void) -> Void = { $0() }
}

public extension ImageDataTransformation {
    func render(_ arguments: TransformImageArguments, completion: @escaping (TransformImageResult?) -> Void) -> LoomImageRequest {
        let lock = NSLock()
        var cancelled = false
        let draw = {
            LoomImagePipeline.background {
                lock.lock(); let stopped = cancelled; lock.unlock()
                guard !stopped else { return }
                var result: TransformImageResult?
                LoomImagePipeline.redrawScope {
                    guard let context = self.execute(arguments, self.data) else { return }
                    lock.lock(); let stopped = cancelled; lock.unlock()
                    guard !stopped else { return }
                    result = TransformImageResult(context.displayImage(content: true), context.isHighQuality)
                }
                completion(result)
            }
        }
        if let prepare { prepare(arguments, data, draw) } else { draw() }
        return LoomImageRequest {
            lock.lock(); cancelled = true; lock.unlock()
        }
    }
}
