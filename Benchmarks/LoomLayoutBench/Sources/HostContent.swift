import AppKit
import LoomBenchScenes
import LoomCore
import LoomUI

final class HostImages: LoomImageSource {
    private static let originals: [CGImage] = (0..<48).compactMap { drawPhoto($0) }
    private let queue = DispatchQueue(label: "loom.bench.images", qos: .userInitiated)
    private var ready: [String: CGImage] = [:]
    private(set) var pending = 0

    static func prepare() { _ = originals.count }

    weak var stickers: StickerPlayer?

    func handles(_ name: String) -> Bool { name.hasPrefix("photo:") }

    func inlineMedia(_ id: String, size: CGSize, tint: CGColor) -> LoomInlineMedia? { stickers?.sticker(named: id) }

    func loadImage(_ name: String, size: CGSize, scale: CGFloat, update: @escaping (CGImage?, Bool) -> Void) -> LoomImageRequest? {
        let number = Int(name.dropFirst(6)) ?? 0
        let width = max(1, Int(max(size.width, size.height) * scale))
        let key = "\(number):\(width)"
        if let image = ready[key] {
            update(image, false)
            return nil
        }
        var cancelled = false
        pending += 1
        queue.async { [weak self] in
            let image = Self.resized(Self.originals[number % Self.originals.count], width: min(width, 1024))
            DispatchQueue.main.async {
                self?.ready[key] = image
                self?.pending -= 1
                if !cancelled { update(image, true) }
            }
        }
        return LoomImageRequest { cancelled = true }
    }

    private static func context(_ side: Int) -> CGContext? {
        CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: deviceColorSpace,
                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }

    private static func resized(_ image: CGImage, width: Int) -> CGImage? {
        guard let context = context(width) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: width))
        return context.makeImage().map(makeDisplayImage)
    }

    private static func drawPhoto(_ seed: Int) -> CGImage? {
        guard let context = context(512) else { return nil }
        var random = SeededRandom(UInt64(seed) + 77)
        context.setFillColor(CGColor.loomSRGB(red: 0.8, green: 0.85, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 512, height: 512))
        for _ in 0..<60 {
            context.setFillColor(CGColor.loomSRGB(red: random.unit(), green: random.unit(), blue: random.unit(), alpha: 0.5))
            let side = 40 + random.unit() * 240
            context.fillEllipse(in: CGRect(x: random.unit() * 512 - side / 2, y: random.unit() * 512 - side / 2, width: side, height: side))
        }
        return context.makeImage()
    }
}

final class StickerPlayer {
    static let frameCount = 60
    private static let sets: [[CGImage]] = (0..<12).map { set in (0..<frameCount).compactMap { drawFrame(set, $0) } }
    private struct Playing { weak var sticker: AnimatedSticker? }
    private var playing: [ObjectIdentifier: Playing] = [:]
    private var stop: (() -> Void)?
    private var elapsed = 0.0
    private weak var view: LoomView?

    static func prepare() { _ = sets.count }

    func attach(to view: LoomView) { self.view = view }

    func layer(for element: Element) -> LoomHostedLayer? { sticker(named: element.style.image) }

    func sticker(named name: String) -> AnimatedSticker? {
        guard name.hasPrefix("sticker:") || name.hasPrefix("emoji:"), let number = Int(name.split(separator: ":").last ?? "") else { return nil }
        return AnimatedSticker(frames: Self.sets[number % Self.sets.count], offset: number % Self.frameCount, player: self)
    }

    var isPlaying: Bool { !playing.isEmpty }

    func play(_ id: ObjectIdentifier, _ sticker: AnimatedSticker?) {
        playing[id] = sticker.map(Playing.init)
        if isPlaying, stop == nil {
            stop = view?.loomFrames(maxFps: 60) { [weak self] in self?.tick($0) }
        } else if !isPlaying {
            stop?()
            stop = nil
        }
    }

    private func tick(_ interval: Double) {
        elapsed += interval
        display(frame: Int(elapsed * 60))
    }

    func display(frame: Int) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for entry in playing.values { entry.sticker?.show(frame) }
        CATransaction.commit()
    }

    private static func drawFrame(_ set: Int, _ frame: Int) -> CGImage? {
        guard let context = CGContext(data: nil, width: 152, height: 152, bitsPerComponent: 8, bytesPerRow: 0, space: deviceColorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        let angle = Double(frame) / Double(frameCount) * 2 * .pi
        context.translateBy(x: 76, y: 76)
        context.rotate(by: sin(angle) * 0.4)
        let hue = CGFloat(set) / 12
        context.setFillColor(NSColor(hue: hue, saturation: 0.7, brightness: 0.95, alpha: 1).cgColor)
        context.fillEllipse(in: CGRect(x: -58, y: -58 + abs(sin(angle * 2)) * 14, width: 116, height: 104))
        context.setFillColor(CGColor(gray: 0.1, alpha: 1))
        context.fillEllipse(in: CGRect(x: -30, y: 4, width: 14, height: 18))
        context.fillEllipse(in: CGRect(x: 16, y: 4, width: 14, height: 18))
        return context.makeImage()
    }
}

final class AnimatedSticker: LoomHostedLayer, LoomInlineMedia {
    let layer = CALayer()
    private let frames: [CGImage]
    private let offset: Int
    private weak var player: StickerPlayer?
    private(set) var playing = false

    init(frames: [CGImage], offset: Int, player: StickerPlayer) {
        self.frames = frames
        self.offset = offset
        self.player = player
        layer.contentsGravity = .resizeAspect
        show(0)
    }

    var playsMedia: Bool { true }

    func hosted(in view: NSView?) {}

    func update(_ element: Element, size: CGSize, scale: CGFloat, space: CGColorSpace, theme: LoomTheme) {}

    func setPlayable(_ playable: Bool) {
        guard playing != playable else { return }
        playing = playable
        player?.play(ObjectIdentifier(self), playable ? self : nil)
    }

    deinit { if playing { player?.play(ObjectIdentifier(self), nil) } }

    func show(_ frame: Int) {
        guard !frames.isEmpty else { return }
        layer.contents = frames[(frame + offset) % frames.count]
    }
}
