#if (DEBUG || LOOM_BENCH) && os(macOS)
import AppKit
import IOSurface

struct GPUIPictureWork: Equatable {
    var count = 0
    var bytes = 0
    var seconds = 0.0

    mutating func add(_ size: Int, since started: Double) {
        count += 1
        bytes += size
        seconds += CACurrentMediaTime() - started
    }
}

final class GPUIMirrorResources {
    struct Work: Equatable {
        var readbacks = GPUIPictureWork()
        var conversions = GPUIPictureWork()
    }

    struct Shown {
        var resource: GPUIResource
        var size: CGSize
        var opaque: Bool
    }

    private enum Key: Hashable {
        case object(ObjectIdentifier)
        case named(GPUIPictureNames.Name)
        case made(AnyHashable)

        static func of(_ image: CGImage) -> Key { GPUIPictureNames.of(image).map(Key.named) ?? .object(ObjectIdentifier(image)) }
    }

    private struct ImageLevel {
        weak var image: CGImage?
        let value: Float
    }

    private final class Entry {
        private(set) var owner: AnyObject?
        private weak var resting: AnyObject?
        var resource: GPUIResource
        var size: CGSize
        var opaque: Bool
        var lastFrame: UInt64 = 0
        var registered = false
        var converting = false
        var firstFrame: UInt64?
        var named = false
        var animates = false
        var looped = false
        var pixels: Data?
        weak var waveform: CALayer?
        var draws: Int?

        init(owner: AnyObject?, resource: GPUIResource, size: CGSize, opaque: Bool) {
            self.owner = owner
            self.resource = resource
            self.size = size
            self.opaque = opaque
        }

        var bytes: Int { Int(size.width * size.height) * 4 }
        var image: AnyObject? { owner ?? resting }

        func restsAlive() -> Bool {
            if let owner { resting = owner }
            owner = nil
            return resting != nil
        }

        func wake(for object: AnyObject) -> Bool {
            if owner === object || named { return true }
            guard owner == nil, resting === object else { return false }
            owner = object
            resting = nil
            return true
        }
    }

    private struct Latest {
        let layer: CALayer
        var shown: Entry?
        var pending: Entry?
        var frame: UInt64 = 0
    }

    private final class Conversion {
        let entry: Entry
        let resource: GPUIResource
        let image: CGImage
        var upload: GPUIImageUpload?

        init(entry: Entry, image: CGImage) {
            self.entry = entry
            resource = entry.resource
            self.image = image
        }

        func run() { upload = GPUIMirrorResources.convert(image, resource: resource) }
    }

    static let maximumSide = 8192
    static let maximumPixels = 33_554_432
    static let maximumCommands = 100_000
    static let retainedFrames: UInt64 = 2
    static let spareBytes = 8 << 20
    static let steadyFrames: UInt64 = 4
    static let loopBytes = 16 << 20
    static let loopFrames: UInt64 = 600
    static let loopSweep: UInt64 = 16
    static let quickFrames: UInt64 = 16
    private static let queue = DispatchQueue(label: "loom.gpui.mirror.images", qos: .userInteractive)
    private static var nextHandle: UInt64 = 0
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    var asynchronousPixels = 2_000_000
    private(set) var uploads = 0
    private(set) var work = Work()
    private(set) var fallbacks: [String: Int] = [:]
    private var frame: UInt64 = 0
    private var epoch = 0
    private var images: [Key: Entry] = [:]
    private var outdated: [GPUIResource] = []
    private var loops: [Key: Entry] = [:]
    private var loopedBytes = 0
    private var paths: [Key: Entry] = [:]
    private var latest: [ObjectIdentifier: Latest] = [:]
    private var conversions: [Conversion] = []
    private var ready: [(Entry, GPUIImageUpload)] = []
    private var levels: [ObjectIdentifier: ImageLevel] = [:]
    private var newPaths: [(GPUIResource, [GPUIPathCommand])] = []

    private struct TextEntry {
        let text: GPUIText
        let resource: GPUIResource
        var lastFrame: UInt64
    }

    static let spareGlyphs = 2048
    private var texts: [ObjectIdentifier: TextEntry] = [:]
    private var glyphs: [ObjectIdentifier: (glyph: GPUIGlyph, uses: Int)] = [:]
    private var newTexts: [(GPUIText, GPUIResource)] = []
    private var newGlyphs: [GPUIGlyph] = []

    var textCount: Int { texts.count }
    var glyphCount: Int { glyphs.count }
    var imageCount: Int { images.count + loops.count }
    var pathCount: Int { paths.count }
    private(set) var hasPendingWork = false

    static func makeHandle() -> GPUIResource {
        nextHandle += 1
        return GPUIResource(handle: nextHandle)
    }

    func reset() {
        epoch += 1
        images.removeAll()
        paths.removeAll()
        latest.removeAll()
        levels.removeAll()
        conversions.removeAll()
        ready.removeAll()
        newPaths.removeAll()
        texts.removeAll()
        glyphs.removeAll()
        newTexts.removeAll()
        newGlyphs.removeAll()
        outdated.removeAll()
        loops.removeAll()
        loopedBytes = 0
    }

    func text(_ text: GPUIText) -> GPUIResource {
        let key = ObjectIdentifier(text)
        if let index = texts.index(forKey: key) {
            texts.values[index].lastFrame = frame
            return texts.values[index].resource
        }
        let entry = TextEntry(text: text, resource: Self.makeHandle(), lastFrame: frame)
        texts[key] = entry
        for glyph in text.glyphs {
            if (glyphs[ObjectIdentifier(glyph)]?.uses += 1) == nil {
                glyphs[ObjectIdentifier(glyph)] = (glyph, 1)
                newGlyphs.append(glyph)
            }
        }
        newTexts.append((text, entry.resource))
        return entry.resource
    }

    private func releaseTexts(in sink: GPUIDisplaySink) -> Bool {
        var waiting = false
        var released = false
        for (key, entry) in texts where entry.lastFrame != frame {
            if frame - entry.lastFrame < Self.retainedFrames {
                waiting = true
                continue
            }
            texts[key] = nil
            released = true
            sink.release(text: entry.resource)
            for glyph in entry.text.glyphs {
                let key = ObjectIdentifier(glyph)
                glyphs[key]?.uses -= 1
                if !glyph.reusable, glyphs[key]?.uses == 0 {
                    glyphs[key] = nil
                    sink.release(glyph: glyph.resource)
                }
            }
        }
        if released, glyphs.count > Self.spareGlyphs {
            for (key, entry) in glyphs where entry.uses == 0 {
                glyphs[key] = nil
                sink.release(glyph: entry.glyph.resource)
            }
        }
        return waiting
    }

    func beginFrame() { frame += 1 }

    func contents(_ contents: Any, of layer: CALayer) -> Shown? {
        let object = contents as AnyObject
        if CFGetTypeID(object) == CGImage.typeID { return image(object as! CGImage, of: layer) }
        return raster(object, of: layer)
    }

    private func image(_ image: CGImage, of layer: CALayer) -> Shown? {
        var last = latest[ObjectIdentifier(layer)] ?? Latest(layer: layer)
        if let pending = last.pending, !pending.converting { (last.shown, last.pending) = (pending, nil) }
        let key = Key.of(image)
        let waits = last.pending != nil && image.width * image.height > asynchronousPixels
        let entry = known(key, image) ?? (waits ? nil : added(image, as: key, of: layer))
        if let entry {
            if let shown = last.shown, shown !== entry, let first = shown.firstFrame, frame - first < Self.quickFrames { entry.animates = true }
            entry.lastFrame = frame
            if entry.converting { last.pending = entry } else { (last.shown, last.pending) = (entry, nil) }
        }
        last.shown?.lastFrame = frame
        last.pending?.lastFrame = frame
        last.frame = frame
        latest[ObjectIdentifier(layer)] = last
        return last.shown.flatMap(shown)
    }

    func picture(_ image: CGImage, in layer: CALayer) -> Shown? {
        let key = Key.of(image)
        guard let entry = known(key, image) ?? added(image, as: key, of: layer) else { return nil }
        entry.lastFrame = frame
        return shown(entry)
    }

    private func known(_ key: Key, _ object: AnyObject) -> Entry? {
        if let entry = loops.removeValue(forKey: key) { images[key] = entry }
        guard let entry = images[key] else { return nil }
        if entry.wake(for: object) { return entry }
        images[key] = nil
        forget(entry)
        if entry.registered { outdated.append(entry.resource) }
        return nil
    }

    private func forget(_ entry: Entry) {
        guard entry.looped else { return }
        entry.looped = false
        loopedBytes -= entry.bytes
    }

    private func keepsLooping(_ entry: Entry) -> Bool {
        guard entry.registered, entry.animates, entry.looped || loopedBytes + entry.bytes <= Self.loopBytes, entry.restsAlive() || entry.named else { return false }
        if !entry.looped { loopedBytes += entry.bytes }
        entry.looped = true
        return true
    }

    private func sweepLoops(in sink: GPUIDisplaySink) {
        guard frame % Self.loopSweep == 0 else { return }
        for (key, entry) in loops where frame - entry.lastFrame >= Self.loopFrames || entry.image == nil && !entry.named {
            loops[key] = nil
            forget(entry)
            sink.release(image: entry.resource)
        }
    }

    private func source(_ layer: CALayer) -> String {
        let name = String(describing: type(of: layer))
        guard name == "CALayer" || name == "LoomLayer", let parent = layer.superlayer else { return name }
        return name + "<" + String(describing: type(of: parent))
    }

    private func added(_ image: CGImage, as key: Key, of layer: CALayer) -> Entry? {
        guard image.width > 0, image.height > 0 else { return nil }
        let opaque: Bool
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: opaque = !image.isMask
        default: opaque = false
        }
        let entry = Entry(owner: image, resource: Self.makeHandle(), size: CGSize(width: image.width, height: image.height), opaque: opaque)
        entry.firstFrame = frame
        if case .named = key { entry.named = true }
        images[key] = entry
        if GPUIFrameLog.enabled { fallbacks[source(layer), default: 0] += 1 }
        convertLater(entry, image, as: key)
        return entry
    }

    func made(_ key: AnyHashable, owner: AnyObject? = nil, width: Int, height: Int, bgra: () -> Data?) -> Shown? {
        let key = Key.made(key)
        if let entry = images[key] {
            entry.lastFrame = frame
            return shown(entry)
        }
        guard width > 0, height > 0, let data = bgra(), data.count == width * height * 4 else { return nil }
        let entry = Entry(owner: owner, resource: Self.makeHandle(), size: CGSize(width: width, height: height), opaque: false)
        entry.lastFrame = frame
        images[key] = entry
        ready.append((entry, GPUIImageUpload(resource: entry.resource, width: width, height: height, bytesPerRow: width * 4, bgra: data)))
        return shown(entry)
    }

    func level(_ image: CGImage) -> Float {
        let key = ObjectIdentifier(image)
        if let known = levels[key], known.image === image { return known.value }
        guard let context = Self.context(1, 1) else { return 0.65 }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let data = context.makeImage()?.dataProvider?.data as Data?, data.count >= 4, data[3] > 0 else { return 0.65 }
        let level = min(1, (Float(data[0]) + Float(data[1]) + Float(data[2])) / (3 * Float(data[3])))
        if levels.count >= 8 { levels.removeAll() }
        levels[key] = ImageLevel(image: image, value: level)
        return level
    }

    private struct ShadowKey: Hashable {
        var image: ObjectIdentifier
        var width: Int
        var height: Int
        var blur: CGFloat
        var color: UInt32
    }

    func shadow(of image: CGImage, width: Int, height: Int, blur: CGFloat, padding: Int, color: UInt32) -> Shown? {
        let key = ShadowKey(image: ObjectIdentifier(image), width: width, height: height, blur: blur, color: color)
        let wide = width + 2 * padding, tall = height + 2 * padding
        guard width > 0, height > 0, wide <= Self.maximumSide, tall <= Self.maximumSide, wide * tall <= 4_000_000 else { return nil }
        return made(key, owner: image, width: wide, height: tall) {
            guard let context = Self.context(wide, tall) else { return nil }
            let tint = CGColor.loomSRGB(red: CGFloat(color >> 24) / 255, green: CGFloat(color >> 16 & 0xFF) / 255, blue: CGFloat(color >> 8 & 0xFF) / 255, alpha: 1)
            context.setShadow(offset: CGSize(width: 2 * wide, height: 0), blur: 2 * blur, color: tint)
            context.draw(image, in: CGRect(x: padding - 2 * wide, y: padding, width: width, height: height))
            return context.makeImage()?.dataProvider?.data as Data?
        }
    }

    func path(_ path: CGPath) -> GPUIResource {
        let key = Key.object(ObjectIdentifier(path))
        if let entry = paths[key] {
            entry.lastFrame = frame
            return entry.resource
        }
        let entry = Entry(owner: path, resource: Self.makeHandle(), size: .zero, opaque: false)
        entry.lastFrame = frame
        paths[key] = entry
        newPaths.append((entry.resource, Self.commands(path)))
        return entry.resource
    }

    static func commands(_ path: CGPath) -> [GPUIPathCommand] {
        var commands: [GPUIPathCommand] = []
        path.applyWithBlock { element in
            guard commands.count < maximumCommands else { return }
            let points = element.pointee.points
            switch element.pointee.type {
            case .moveToPoint: commands.append(.init(verb: .move, first: points[0]))
            case .addLineToPoint: commands.append(.init(verb: .line, first: points[0]))
            case .addQuadCurveToPoint: commands.append(.init(verb: .quadratic, first: points[0], second: points[1]))
            case .addCurveToPoint: commands.append(.init(verb: .cubic, first: points[0], second: points[1], third: points[2]))
            case .closeSubpath: commands.append(.init(verb: .close))
            @unknown default: break
            }
        }
        return commands
    }

    private func shown(_ entry: Entry) -> Shown? {
        if entry.converting { return nil }
        return Shown(resource: entry.resource, size: entry.size, opaque: entry.opaque)
    }

    private func raster(_ object: AnyObject, of layer: CALayer) -> Shown? {
        let key = Key.object(ObjectIdentifier(object))
        let surface = object as? IOSurface
        let redrawsInPlace = surface == nil && !(object is NSImage)
        let known = known(key, object)
        let generation = surface.map { UInt64($0.seed) + 1 } ?? (redrawsInPlace ? (known?.resource.generation ?? 0) + 1 : 1)
        if let known, known.resource.generation == generation {
            known.lastFrame = frame
            return shown(known)
        }
        let started = CACurrentMediaTime()
        let scale = max(1, layer.contentsScale)
        let points = (object as? NSImage)?.size ?? layer.bounds.size
        let pixels = surface.map { CGSize(width: $0.width, height: $0.height) } ?? CGSize(width: points.width * scale, height: points.height * scale)
        guard pixels.width > 0, pixels.height > 0, pixels.width.isFinite, pixels.height.isFinite else { return nil }
        let fit = min(1, CGFloat(Self.maximumSide) / max(pixels.width, pixels.height), (CGFloat(Self.maximumPixels) / (pixels.width * pixels.height)).squareRoot())
        let width = max(1, Int((pixels.width * fit).rounded(fit < 1 ? .down : .up)))
        let height = max(1, Int((pixels.height * fit).rounded(fit < 1 ? .down : .up)))
        let size = CGSize(width: width, height: height)
        let draws = redrawsInPlace ? (layer as? WaveformLayer)?.draws ?? (layer as? WaveformPlayedLayer)?.draws : nil
        if let draws, let known, known.waveform === layer, known.draws == draws, known.size == size {
            known.lastFrame = frame
            return shown(known)
        }
        let canvas = CALayer()
        canvas.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        canvas.contents = object
        guard let context = Self.context(width, height) else { return nil }
        canvas.render(in: context)
        guard let data = context.makeImage()?.dataProvider?.data as Data? else { return nil }
        work.readbacks.add(data.count, since: started)
        let entry = known ?? Entry(owner: object, resource: Self.makeHandle(), size: size, opaque: false)
        entry.lastFrame = frame
        entry.waveform = draws == nil ? nil : layer
        entry.draws = draws
        if redrawsInPlace, entry.size == size, entry.pixels == data { return shown(entry) }
        entry.resource.generation = generation
        entry.size = size
        entry.pixels = redrawsInPlace ? data : nil
        images[key] = entry
        ready.append((entry, GPUIImageUpload(resource: entry.resource, width: width, height: height, bytesPerRow: width * 4, bgra: data)))
        return shown(entry)
    }

    private static func context(_ width: Int, _ height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: sRGB,
                  bitmapInfo: LoomBitmap.bgra)
    }

    private static func stored(_ image: CGImage) -> Data? {
        guard image.bitsPerComponent == 8, image.bitsPerPixel == 32, image.bitmapInfo.rawValue == LoomBitmap.bgra,
              image.decode == nil, !image.isMask, image.colorSpace == sRGB,
              max(image.width, image.height) <= maximumSide, image.width * image.height <= maximumPixels,
              let data = image.dataProvider?.data as Data?, data.count == image.bytesPerRow * image.height else { return nil }
        return data
    }

    private static func convert(_ image: CGImage, resource: GPUIResource) -> GPUIImageUpload? {
        if let data = stored(image) {
            return GPUIImageUpload(resource: resource, width: image.width, height: image.height, bytesPerRow: image.bytesPerRow, bgra: data)
        }
        let scale = min(1, CGFloat(maximumSide) / CGFloat(max(image.width, image.height)),
                        (CGFloat(maximumPixels) / (CGFloat(image.width) * CGFloat(image.height))).squareRoot())
        let width = max(1, Int(CGFloat(image.width) * scale))
        let height = max(1, Int(CGFloat(image.height) * scale))
        guard let context = context(width, height) else { return nil }
        context.interpolationQuality = scale < 1 ? .high : .none
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.makeImage()?.dataProvider?.data as Data?, data.count >= width * height * 4 else { return nil }
        return GPUIImageUpload(resource: resource, width: width, height: height, bytesPerRow: width * 4, bgra: data.prefix(width * height * 4))
    }

    private func convertLater(_ entry: Entry, _ image: CGImage, as key: Key) {
        let conversion = Conversion(entry: entry, image: image)
        guard image.width * image.height > asynchronousPixels else {
            conversions.append(conversion)
            return
        }
        entry.converting = true
        let epoch = epoch
        Self.queue.async { [weak self] in
            conversion.run()
            DispatchQueue.main.async {
                guard let self, self.epoch == epoch else { return }
                entry.converting = false
                guard self.images[key] === entry else { return }
                if let upload = conversion.upload { self.ready.append((entry, upload)) }
            }
        }
    }

    func register(in sink: GPUIDisplaySink) {
        let jobs = conversions
        let started = CACurrentMediaTime()
        conversions.removeAll(keepingCapacity: true)
        if jobs.count > 1 {
            DispatchQueue.concurrentPerform(iterations: jobs.count) { jobs[$0].run() }
        } else {
            jobs.first?.run()
        }
        if !jobs.isEmpty {
            work.conversions.count += jobs.count - 1
            work.conversions.add(jobs.reduce(0) { $0 + ($1.upload?.bgra.count ?? 0) }, since: started)
        }
        for job in jobs {
            if let upload = job.upload { ready.append((job.entry, upload)) }
        }
        for (entry, upload) in ready {
            entry.registered = true
            uploads += 1
            sink.register(upload)
        }
        ready.removeAll(keepingCapacity: true)
        for (resource, commands) in newPaths { sink.register(path: resource, commands: commands) }
        newPaths.removeAll(keepingCapacity: true)
        for glyph in newGlyphs { sink.register(glyph: glyph) }
        newGlyphs.removeAll(keepingCapacity: true)
        for (text, resource) in newTexts { sink.register(text: text, as: resource) }
        newTexts.removeAll(keepingCapacity: true)
    }

    func release(in sink: GPUIDisplaySink) {
        var waiting = releaseTexts(in: sink)
        for (key, last) in latest where last.frame != frame { latest[key] = nil }
        for resource in outdated { sink.release(image: resource) }
        outdated.removeAll()
        var spare: [(key: Key, entry: Entry)] = []
        var spareBytes = 0
        func drop(_ key: Key, _ entry: Entry) {
            images[key] = nil
            forget(entry)
            if entry.registered { sink.release(image: entry.resource) }
        }
        sweepLoops(in: sink)
        for (key, entry) in images where entry.lastFrame != frame {
            if frame - entry.lastFrame < Self.retainedFrames {
                waiting = true
            } else if keepsLooping(entry) {
                images[key] = nil
                loops[key] = entry
            } else if entry.registered, let first = entry.firstFrame, entry.lastFrame - first >= Self.steadyFrames, entry.bytes <= Self.spareBytes / 4, entry.restsAlive() {
                spare.append((key, entry))
                spareBytes += entry.bytes
            } else {
                drop(key, entry)
            }
        }
        if spareBytes > Self.spareBytes {
            for (key, entry) in spare.sorted(by: { $0.entry.lastFrame < $1.entry.lastFrame }) {
                drop(key, entry)
                spareBytes -= entry.bytes
                if spareBytes <= Self.spareBytes { break }
            }
        }
        for (key, entry) in paths where entry.lastFrame != frame {
            if frame - entry.lastFrame < Self.retainedFrames {
                waiting = true
                continue
            }
            paths[key] = nil
            sink.release(path: entry.resource)
        }
        hasPendingWork = waiting || images.values.contains { $0.converting }
    }
}
#endif
