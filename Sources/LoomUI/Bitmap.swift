import AppKit
import LoomCore
import CoreGraphics
import Foundation

public final class LoomBitmap {
    public static let bgra = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    static let ownedLimit = 32 << 10

    public static func rowBytes(_ width: Int, bytesPerPixel: Int = 4) -> Int {
        (width * bytesPerPixel + 63) & ~63
    }

    #if DEBUG
    private static let images = NSHashTable<CGImage>(options: [.weakMemory, .objectPointerPersonality])
    private static let liveLock = NSLock()
    static var live: Int {
        liveLock.lock()
        defer { liveLock.unlock() }
        return images.allObjects.count
    }
    #endif

    let context: CGContext
    let width: Int
    let height: Int
    let bytesPerRow: Int

    private struct Key: Hashable {
        let width, height, bits: Int
        let format: UInt32
        let space: ObjectIdentifier
    }

    private static let lock = NSLock()
    private final class Slot {
        let key: Key
        var context: CGContext?

        init(_ key: Key) { self.key = key }
    }

    private static var pool: [Key: Slot] = [:]
    private static var recent: Slot?
    private let slot: Slot?
    private var key: Key? { slot?.key }
    private var consumed = false

    static func draw(width: Int, height: Int, space: CGColorSpace, shareStride: Bool = false, _ paint: (CGContext) -> Void) -> CGImage? {
        let canvas: Int
        if shareStride, width > 0, width < ownedLimit / 4, height > 0, height <= (ownedLimit - 1) / rowBytes(width) {
            canvas = rowBytes(width) / 4
        } else {
            canvas = width
        }
        guard let bitmap = LoomBitmap(width: canvas, height: height, space: space) else { return nil }
        if bitmap.key != nil { bitmap.context.saveGState() }
        paint(bitmap.context)
        let image = bitmap.makeImage(width: width)
        bitmap.recycle()
        return image
    }

    init?(width: Int, height: Int, space: CGColorSpace, bitsPerComponent: Int = 8, bitmapInfo: UInt32 = LoomBitmap.bgra) {
        let bytesPerPixel = bitsPerComponent == 16 ? 8 : 4
        guard width > 0, height > 0, width <= Int(Int32.max) / bytesPerPixel else { return nil }
        let row = LoomBitmap.rowBytes(width, bytesPerPixel: bytesPerPixel)
        let (total, overflow) = row.multipliedReportingOverflow(by: height)
        guard !overflow, bitsPerComponent == 8 || bitsPerComponent == 16 else { return nil }
        var cached: CGContext?
        if total < LoomBitmap.ownedLimit {
            let key = Key(width: width, height: height, bits: bitsPerComponent, format: bitmapInfo, space: ObjectIdentifier(space))
            Self.lock.lock()
            let entry: Slot
            if let recent = Self.recent, recent.key == key {
                entry = recent
            } else if let other = Self.pool[key] {
                entry = other
                Self.recent = other
            } else {
                if Self.pool.count >= 64 { Self.pool.removeAll(keepingCapacity: true) }
                entry = Slot(key)
                Self.pool[key] = entry
                Self.recent = entry
            }
            cached = entry.context
            entry.context = nil
            Self.lock.unlock()
            slot = entry
        } else {
            slot = nil
        }
        guard let ctx = cached ?? CGContext(data: nil, width: width, height: height, bitsPerComponent: bitsPerComponent, bytesPerRow: row, space: space, bitmapInfo: bitmapInfo) else { return nil }
        self.context = ctx
        self.width = width
        self.height = height
        self.bytesPerRow = row
    }

    private func recycle() {
        guard let slot else { return }
        context.restoreGState()
        context.setAllowsAntialiasing(true)
        context.setAllowsFontSmoothing(true)
        context.setAllowsFontSubpixelPositioning(true)
        context.beginPath()
        context.textMatrix = .identity
        context.textPosition = .zero
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        Self.lock.lock()
        slot.context = context
        Self.lock.unlock()
    }

    func makeImage() -> CGImage? {
        makeImage(width: width)
    }

    private func makeImage(width: Int) -> CGImage? {
        guard let key else { return context.makeImage() }
        guard !consumed, let data = context.data, let space = context.colorSpace else { return nil }
        consumed = true
        guard context.bytesPerRow == bytesPerRow, context.height == height, context.bitsPerPixel == key.bits * 4 else { return nil }
        let snapshot = Data(bytes: data, count: bytesPerRow * height)
        return Self.image(snapshot, width: width, height: height, bytesPerRow: bytesPerRow, space: space, bits: key.bits, format: key.format)
    }

    public static func image(_ pixels: [UInt8], width: Int, height: Int, bytesPerRow: Int, space: CGColorSpace) -> CGImage? {
        guard width > 0, height > 0, bytesPerRow / 4 >= width, pixels.count / bytesPerRow >= height else { return nil }
        let made = image(Data(pixels.prefix(height * bytesPerRow)), width: width, height: height, bytesPerRow: bytesPerRow, space: space, bits: 8, format: bgra)
        #if (DEBUG || LOOM_BENCH) && os(macOS)
        if LoomGPUIHost.enabled, let made { GPUIPictureNames.name(made, pixels, bytesPerRow: bytesPerRow) }
        #endif
        return made
    }

    private static func image(_ snapshot: Data, width: Int, height: Int, bytesPerRow: Int, space: CGColorSpace, bits: Int, format: UInt32) -> CGImage? {
        guard let provider = CGDataProvider(data: snapshot as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: bits, bitsPerPixel: bits * 4,
                                  bytesPerRow: bytesPerRow, space: space, bitmapInfo: CGBitmapInfo(rawValue: format),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        #if DEBUG
        LoomBitmap.liveLock.lock()
        LoomBitmap.images.add(image)
        LoomBitmap.liveLock.unlock()
        #endif
        return image
    }
}

public enum WindowColorSpace {
    public static let defaultsKey = "TGWindowsUseSRGB"

    public static let usesSRGB: Bool = {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: defaultsKey) == nil { return true }
        return defaults.bool(forKey: defaultsKey)
    }()

    public static let sRGB: CGColorSpace = LoomRasterSpace.sRGB
    private static let deviceRGB: CGColorSpace = CGColorSpaceCreateDeviceRGB()

    public static func apply(to window: NSWindow) {
        if usesSRGB { window.colorSpace = .sRGB }
    }

    public static func retagged(_ image: CGImage) -> CGImage {
        guard usesSRGB, let colorSpace = image.colorSpace, CFEqual(colorSpace, deviceRGB) else { return image }
        return image.copy(colorSpace: sRGB) ?? image
    }
}

public let deviceColorSpace: CGColorSpace = {
    WindowColorSpace.usesSRGB ? WindowColorSpace.sRGB : CGColorSpaceCreateDeviceRGB()
}()

public enum DisplayColorTarget {
    case window
    case viewer
}

private let displayColorSpaceLock = NSLock()
private var storedWindowColorSpace: CGColorSpace?
private var storedViewerColorSpace: CGColorSpace?

public func currentDisplayColorSpace(_ target: DisplayColorTarget = .window) -> CGColorSpace? {
    displayColorSpaceLock.lock()
    defer { displayColorSpaceLock.unlock() }
    return target == .window ? storedWindowColorSpace : storedViewerColorSpace
}

public func setDisplayColorSpace(_ colorSpace: CGColorSpace?, target: DisplayColorTarget = .window) {
    let value: CGColorSpace?
    if let colorSpace, colorSpace.model == .rgb, !CFEqual(colorSpace, deviceColorSpace) {
        value = colorSpace
    } else {
        value = nil
    }
    displayColorSpaceLock.lock()
    if target == .window { storedWindowColorSpace = value } else { storedViewerColorSpace = value }
    displayColorSpaceLock.unlock()
}

private var storedIconColorSpace: CGColorSpace?

public func setIconColorSpace(_ colorSpace: CGColorSpace?) {
    let value = colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
    displayColorSpaceLock.lock()
    storedIconColorSpace = value
    displayColorSpaceLock.unlock()
}

public func displayIconImage(_ image: CGImage) -> CGImage {
    displayColorSpaceLock.lock()
    let stored = storedIconColorSpace
    displayColorSpaceLock.unlock()
    guard let target = stored, let source = image.colorSpace, source.model == .rgb, !CFEqual(source, target),
          image.bitsPerComponent == 8, image.width > 0, image.height > 0 else { return image }
    if CFEqual(source, deviceRGBColorSpace), target.name == CGColorSpace.sRGB {
        return image.copy(colorSpace: target) ?? image
    }
    let alpha: CGImageAlphaInfo
    switch image.alphaInfo {
    case .none, .noneSkipFirst, .noneSkipLast: alpha = .noneSkipFirst
    default: alpha = .premultipliedFirst
    }
    guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: LoomBitmap.rowBytes(image.width),
                                  space: target, bitmapInfo: alpha.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return image }
    context.setBlendMode(.copy)
    context.interpolationQuality = .none
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return context.makeImage() ?? image
}

private func convertedBitmap(_ image: CGImage, to space: CGColorSpace) -> CGContext? {
    guard let bitmap = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.bytesPerRow, space: space, bitmapInfo: image.bitmapInfo.rawValue) else { return nil }
    bitmap.setBlendMode(.copy)
    bitmap.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return bitmap
}

public func convertPixelsToDisplayColorSpace(source: [UInt8], destination: inout [UInt8], width: Int, height: Int, bytesPerRow: Int, target: DisplayColorTarget = .window) -> CGColorSpace? {
    guard let space = currentDisplayColorSpace(target),
          let image = LoomBitmap.image(source, width: width, height: height, bytesPerRow: bytesPerRow, space: deviceColorSpace),
          let bitmap = convertedBitmap(image, to: space),
          let data = bitmap.makeImage()?.dataProvider?.data, destination.count >= CFDataGetLength(data) else { return nil }
    CFDataGetBytes(data, CFRange(location: 0, length: CFDataGetLength(data)), &destination)
    return space
}

private let deviceRGBColorSpace = CGColorSpaceCreateDeviceRGB()

#if (DEBUG || LOOM_BENCH) && os(macOS)
final class GPUIDisplayImages {
    private struct Key: Hashable {
        let width, height: Int
    }

    private final class Candidate {
        weak var image: CGImage?
        var sample: Data?

        init(_ image: CGImage) { self.image = image }
    }

    static let shared = GPUIDisplayImages()
    private let lock = NSLock()
    private var images: [Key: [Candidate]] = [:]

    func matching(_ image: CGImage) -> CGImage {
        let width = image.width, height = image.height
        let opaque = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard (4...1024).contains(width), (1...1024).contains(height), width * height >= 4096,
              image.bitsPerComponent == 8, image.bitsPerPixel == 32, image.bytesPerRow <= 4096,
              image.bitmapInfo.rawValue == opaque || image.bitmapInfo.rawValue == LoomBitmap.bgra,
              image.decode == nil, image.utType == nil, !image.isMask, image.colorSpace == LoomRasterSpace.sRGB else { return image }
        if #available(macOS 15, *), image.contentHeadroom > 1 { return image }
        let key = Key(width: width, height: height)
        lock.lock()
        let candidates = (images[key] ?? []).filter { $0.image != nil }
        if candidates.isEmpty {
            images[key] = [Candidate(image)]
            lock.unlock()
            return image
        }
        lock.unlock()
        guard let sample = Self.sample(image) else { return image }
        for candidate in candidates {
            guard let other = candidate.image, other !== image else { continue }
            let known = candidate.sample ?? Self.sample(other)
            lock.lock()
            candidate.sample = known
            lock.unlock()
            guard known == sample, image.bitmapInfo == other.bitmapInfo, image.bytesPerRow == other.bytesPerRow,
                  image.shouldInterpolate == other.shouldInterpolate, image.renderingIntent == other.renderingIntent,
                  let pixels = image.dataProvider?.data, CFDataGetLength(pixels) == image.bytesPerRow * height,
                  let previous = other.dataProvider?.data, CFEqual(pixels, previous) else { continue }
            return other
        }
        lock.lock()
        var kept = (images[key] ?? []).filter { $0.image != nil }
        if kept.count < 64 {
            let candidate = Candidate(image)
            candidate.sample = sample
            kept.append(candidate)
        }
        images[key] = kept
        lock.unlock()
        return image
    }

    private static func sample(_ image: CGImage) -> Data? {
        var bytes = Data()
        for point in [(image.width / 2, image.height / 2), (0, 0), (image.width - 1, 0), (0, image.height - 1), (image.width - 1, image.height - 1)] {
            guard let piece = image.cropping(to: CGRect(x: point.0, y: point.1, width: 1, height: 1)),
                  let data = piece.dataProvider?.data as Data?, data.count >= 4 else { return nil }
            bytes.append(data.prefix(4))
        }
        return bytes
    }
}
#endif

public func makeDisplayImage(_ image: CGImage) -> CGImage {
    guard let space = currentDisplayColorSpace() else {
        #if (DEBUG || LOOM_BENCH) && os(macOS)
        if LoomGPUIOverlay.enabled, image.colorSpace == LoomRasterSpace.sRGB { return GPUIDisplayImages.shared.matching(image) }
        #endif
        let defaults = UserDefaults.standard
        let usesSRGB = defaults.object(forKey: "TGWindowsUseSRGB") == nil ? true : defaults.bool(forKey: "TGWindowsUseSRGB")
        guard usesSRGB, let colorSpace = image.colorSpace, CFEqual(colorSpace, deviceRGBColorSpace) else { return image }
        return image.copy(colorSpace: LoomRasterSpace.sRGB) ?? image
    }
    guard let colorSpace = image.colorSpace, CFEqual(colorSpace, deviceColorSpace), image.bitsPerComponent == 8, image.bitsPerPixel == 32, image.bitmapInfo == CGBitmapInfo(rawValue: LoomBitmap.bgra), image.decode == nil else { return image }
    return convertedBitmap(image, to: space)?.makeImage() ?? image
}

private var previewKey: UInt8 = 0

public extension CGContext {
    static var applyContentFilter: ((CGContext) -> Void)?

    static func bitmap(size: CGSize, scale: CGFloat, clear: Bool = false) -> CGContext {
        let scale = scale.isZero ? System.backingScale : scale
        let width = max(1, Int(max(1, size.width) * scale))
        let height = max(1, Int(max(1, size.height) * scale))
        let context = LoomRasterSpace.context(width: width, height: height, space: deviceColorSpace)!
        if clear { context.clear(CGRect(x: 0, y: 0, width: width, height: height)) }
        context.scaleBy(x: scale, y: scale)
        return context
    }

    var scale: CGFloat { abs(ctm.a) }
    var size: CGSize { CGSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale) }
    var isHighQuality: Bool { objc_getAssociatedObject(self, &previewKey) == nil }

    func withContext(isHighQuality: Bool = true, _ draw: (CGContext) -> Void) {
        if self.isHighQuality != isHighQuality {
            objc_setAssociatedObject(self, &previewKey, isHighQuality ? nil : true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        draw(self)
    }

    func withFlippedContext(isHighQuality: Bool = true, horizontal: Bool = false, vertical: Bool = false, _ draw: (CGContext) -> Void) {
        saveGState()
        translateBy(x: horizontal ? size.width : 0, y: vertical ? size.height : 0)
        scaleBy(x: horizontal ? -1 : 1, y: vertical ? -1 : 1)
        withContext(isHighQuality: isHighQuality, draw)
        restoreGState()
    }

    func displayImage(target: DisplayColorTarget = .window, content: Bool = false) -> CGImage? {
        if content { Self.applyContentFilter?(self) }
        guard let space = currentDisplayColorSpace(target), let image = makeImage() else { return makeImage() }
        return convertedBitmap(image, to: space)?.makeImage() ?? image
    }
}

public extension CGImage {
    var backingSize: NSSize { systemSize }
    var size: NSSize { NSMakeSize(CGFloat(width), CGFloat(height)) }
    var systemSize: NSSize { NSMakeSize(CGFloat(width) / scale, CGFloat(height) / scale) }
    var scale: CGFloat { System.backingScale }
}

private struct IconTintKey: Hashable {
    let source: ObjectIdentifier
    let color: CGColor
    let width: CGFloat
    let height: CGFloat
    let scale: CGFloat
    let flipX: Bool
    let flipY: Bool
}

private let iconTintsLock = NSLock()
private let iconTintsCache = LoomImageCache<IconTintKey>(byteLimit: 1024 * 1024, countLimit: 64)

public typealias UIImage = NSImage

public extension NSImage {
    var _cgImage: CGImage? {
        cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    convenience init(cgImage: CGImage, scale: CGFloat, orientation: CGImagePropertyOrientation) {
        self.init(cgImage: cgImage, size: cgImage.systemSize)
    }
}

extension NSImage {
    func precomposed(_ color: CGColor? = nil, flipVertical: Bool = false, flipHorizontal: Bool = false, scale: CGFloat = System.backingScale, zoom: CGFloat = 1) -> CGImage {
        var rect = CGRect(x: 0, y: 0, width: size.width * zoom, height: size.height * zoom)
        let scale = scale.isZero ? System.backingScale : scale
        guard let image = cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
            return CGContext.bitmap(size: rect.size, scale: scale, clear: true).makeImage()!
        }
        let key = color.flatMap { color -> IconTintKey? in
            guard zoom == 1, size.width <= 64, size.height <= 64 else { return nil }
            return IconTintKey(source: ObjectIdentifier(image), color: color, width: size.width, height: size.height, scale: scale, flipX: flipHorizontal, flipY: flipVertical)
        }
        if let key {
            iconTintsLock.lock()
            let cached = iconTintsCache.get(key, owner: image) ?? nil
            iconTintsLock.unlock()
            if let cached { return cached }
        }
        let result: CGImage
        if let color, !flipVertical, !flipHorizontal, zoom == 1, CGFloat(image.width) == size.width * scale, CGFloat(image.height) == size.height * scale {
            result = LoomImageTransform.tinted(image, color: color, space: deviceColorSpace)
        } else {
            let context = CGContext.bitmap(size: rect.size, scale: scale, clear: true)
            context.withFlippedContext(horizontal: flipHorizontal, vertical: flipVertical) { ctx in
                ctx.interpolationQuality = .high
                guard let color else { ctx.draw(image, in: rect); return }
                let mask = CGRect(origin: .zero, size: ctx.size)
                ctx.clip(to: mask, mask: image)
                ctx.setFillColor(color)
                ctx.fill(mask)
            }
            result = context.makeImage()!
        }
        if let key, result.bytesPerRow * result.height <= 64 * 1024 {
            iconTintsLock.lock()
            iconTintsCache.set(key, result, owner: image)
            iconTintsLock.unlock()
        }
        return result
    }
}

public extension CGContext {
    func colorAt(_ point: CGPoint) -> CGColor {
        let x = Int(point.x * scale), y = Int(point.y * scale)
        guard x >= 0, x < width, y >= 0, y < height, let data = makeImage()?.dataProvider?.data else { return .clear }
        var pixel = [UInt8](repeating: 0, count: 4)
        CFDataGetBytes(data, CFRange(location: y * bytesPerRow + x * 4, length: 4), &pixel)
        return CGColor(colorSpace: deviceRGBColorSpace, components: [CGFloat(pixel[2]) / 255, CGFloat(pixel[1]) / 255, CGFloat(pixel[0]) / 255, 1]) ?? .clear
    }
}
