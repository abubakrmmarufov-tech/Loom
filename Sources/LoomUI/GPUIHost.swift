#if (DEBUG || LOOM_BENCH) && os(macOS)
import AppKit
import QuartzCore

enum LoomGPUIRenderer {
    static var shared: ValueTransformer? = {
        guard let path = ProcessInfo.processInfo.environment["LOOM_GPUI_BUNDLE"], path.hasPrefix("/"),
              let type = Bundle(path: path)?.principalClass as? ValueTransformer.Type else {
            NSLog("Loom GPUI: no renderer at LOOM_GPUI_BUNDLE, windows stay on Core Animation")
            return nil
        }
        return type.init()
    }()

    static func call(_ arguments: [Any]) -> Any? { shared?.transformedValue(arguments) }

    static func isReady(_ surface: NSNumber) -> Bool { (call(["ready", surface]) as? NSNumber)?.boolValue ?? true }

    static func succeeds(_ arguments: [Any]) -> Bool { (call(arguments) as? NSNumber)?.boolValue ?? false }
}

final class LoomGPUISurfaceLayer: CAMetalLayer {
    override func action(forKey event: String) -> CAAction? { NSNull() }

    override func nextDrawable() -> CAMetalDrawable? {
        let drawable = super.nextDrawable()
        if #available(macOS 10.15.4, *), let onPresent = LoomBenchDriver.onPresent { drawable?.addPresentedHandler { onPresent($0.presentedTime) } }
        return drawable
    }
}

final class LoomGPUIPlainLayer: CALayer {
    override func action(forKey event: String) -> CAAction? { NSNull() }
}

final class LoomGPUINativeMask {
    private let layer = LoomGPUIPlainLayer()
    private var shown: [CGRect]?

    func apply(_ natives: [CGRect], to root: CALayer) {
        if layer.frame != root.bounds {
            layer.bounds = root.bounds
            layer.position = CGPoint(x: root.bounds.midX, y: root.bounds.midY)
        }
        if shown != natives {
            shown = natives
            var holes = layer.sublayers ?? []
            while holes.count > natives.count { holes.removeLast().removeFromSuperlayer() }
            while holes.count < natives.count {
                let hole = LoomGPUIPlainLayer()
                hole.backgroundColor = CGColor(gray: 0, alpha: 1)
                layer.addSublayer(hole)
                holes.append(hole)
            }
            for (hole, frame) in zip(holes, natives) { hole.frame = frame }
        }
        if root.mask !== layer { root.mask = layer }
    }

    func remove() {
        guard let superlayer = layer.superlayer, superlayer.mask === layer else { return }
        superlayer.mask = nil
    }
}

final class LoomGPUIWindowSurface {
    private static let quietFrames = 20
    private(set) weak var window: NSWindow?
    private var surfaceLayer = LoomGPUIWindowSurface.makeSurfaceLayer()
    private let mask = LoomGPUINativeMask()
    private var mirror = GPUIMirror()
    private weak var root: CALayer?
    private var clock: LoomFrameClock?
    private var stopClock: (() -> Void)?
    private var handle: NSNumber?
    private var pixels = CGSize.zero
    private var scale: CGFloat = 0
    private var isShown = false
    private var ticked = false
    private var quiet = 0
    private var failed = false
    private var log = GPUIFrameLog()
    private(set) var submissions = 0
    var keepsClock: Bool { stopClock != nil }
    var showsFrames: Bool { handle != nil && !failed }

    init(window: NSWindow) {
        self.window = window
    }

    private static func makeSurfaceLayer() -> LoomGPUISurfaceLayer {
        let layer = LoomGPUISurfaceLayer()
        layer.isOpaque = false
        layer.anchorPoint = .zero
        layer.colorspace = LoomRasterSpace.sRGB
        return layer
    }

    deinit { release() }

    func release() {
        stopClock?()
        stopClock = nil
        clock = nil
        mask.remove()
        surfaceLayer.removeFromSuperlayer()
        if let handle { _ = LoomGPUIRenderer.call(["destroy", handle]) }
        handle = nil
        isShown = false
        root = nil
        surfaceLayer.drawableSize = CGSize(width: 1, height: 1)
        surfaceLayer = Self.makeSurfaceLayer()
        mirror = GPUIMirror()
    }

    private(set) var submitSeconds = 0.0
    var statistics: GPUIMirror.Statistics { mirror.statistics }

    func takeEncodingTimes() -> [Double]? { handle.flatMap { LoomGPUIRenderer.call(["encodingTimes", $0]) as? [Double] } }

    func pass(at driven: Double? = nil) { autoreleasepool { present(at: driven) } }

    private func present(at driven: Double?) {
        submitSeconds = 0
        guard !failed, let window, window.isVisible, !window.isMiniaturized, LoomFrameClock.assumeVisible || window.occlusionState.contains(.visible),
              let content = window.contentView, let root = content.layer else { return }
        if root.superlayer == nil { content.superview?.wantsLayer = true }
        guard let frameLayer = root.superlayer else { return }
        if driven == nil, stopClock != nil, !ticked { return }
        ticked = false
        if self.root !== root {
            mask.remove()
            self.root = root
            stopClock?()
            stopClock = nil
            clock = LoomFrameClock(view: content)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard place(root: root, in: frameLayer, scale: window.backingScaleFactor) else { return }
        if let handle, !LoomGPUIRenderer.isReady(handle) {
            quiet = 0
            if driven == nil { keepRunning() }
            return
        }
        let time = driven ?? (stopClock == nil ? CACurrentMediaTime() : clock?.frameTarget ?? CACurrentMediaTime())
        if !isShown { mirror.encodeAgain() }
        let frame = mirror.frame(root: root, size: root.bounds.size, scale: scale, time: time)
        let changed = !isShown || !frame.isUnchanged
        if changed, let handle {
            let started = CACurrentMediaTime()
            let accepted = LoomGPUIRenderer.succeeds(["submit", handle, frame.data])
            submitSeconds = CACurrentMediaTime() - started
            guard accepted else {
                NSLog("Loom GPUI: the renderer refused a frame of %d bytes", frame.data.count)
                _ = LoomGPUIRenderer.call(["destroy", handle])
                self.handle = nil
                isShown = false
                mirror.reset()
                if driven == nil { keepRunning() }
                return
            }
            submissions += 1
            isShown = true
        }
        if GPUIFrameLog.enabled { log.add(mirror.statistics, mirror.resources, submit: submitSeconds, bytes: frame.data.count, surface: handle) }
        mask.apply(frame.natives, to: root)
        guard driven == nil else { return }
        quiet = changed || frame.animates ? 0 : quiet + 1
        if quiet < Self.quietFrames { keepRunning() } else { stopClock?(); stopClock = nil }
    }

    private func keepRunning() {
        guard stopClock == nil else { return }
        stopClock = clock?.add(maxFps: 0) { [weak self] _ in self?.ticked = true }
    }

    private func place(root: CALayer, in frameLayer: CALayer, scale: CGFloat) -> Bool {
        let siblings = frameLayer.sublayers ?? []
        let index = siblings.firstIndex { $0 === root } ?? 0
        if index == 0 || siblings[index - 1] !== surfaceLayer { frameLayer.insertSublayer(surfaceLayer, below: root) }
        if surfaceLayer.frame != root.frame { surfaceLayer.frame = root.frame }
        let size = CGSize(width: (root.bounds.width * scale).rounded(), height: (root.bounds.height * scale).rounded())
        guard size.width >= 1, size.height >= 1 else { return false }
        if let handle, size == pixels, scale == self.scale { return handle.uint64Value != 0 }
        surfaceLayer.contentsScale = scale
        let geometry: [Any] = [Int(size.width), Int(size.height), Double(scale)]
        if let handle {
            guard LoomGPUIRenderer.succeeds(["resize", handle] + geometry) else { return false }
        } else {
            let made = LoomGPUIRenderer.call(["create", surfaceLayer] + geometry) as? NSNumber
            guard let made, made.uint64Value != 0 else {
                NSLog("Loom GPUI: no surface for a window, it stays on Core Animation")
                failed = true
                mask.remove()
                surfaceLayer.removeFromSuperlayer()
                if let content = window?.contentView { DispatchQueue.main.async { LoomGPUIHost.returnToPictures(content) } }
                return false
            }
            handle = made
        }
        pixels = size
        self.scale = scale
        isShown = false
        return true
    }
}

enum LoomGPUIHost {
    static var enabled = ProcessInfo.processInfo.environment["LOOM_BACKEND"] == "gpui"
    private static let afterCommit = 2_000_001
    private static var surfaces: [ObjectIdentifier: LoomGPUIWindowSurface] = [:]
    private static var observer: CFRunLoopObserver?
    private static var closing: NSObjectProtocol?

    static func attach(_ window: NSWindow) {
        guard enabled, surfaces[ObjectIdentifier(window)]?.window !== window, LoomGPUIRenderer.shared != nil else { return }
        surfaces[ObjectIdentifier(window)] = LoomGPUIWindowSurface(window: window)
        guard observer == nil else { return }
        observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, afterCommit) { _, _ in pass() }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: nil) { note in
            guard let window = note.object as? NSWindow else { return }
            surfaces[ObjectIdentifier(window)]?.release()
        }
    }

    static func returnToPictures(_ content: NSView) {
        GPUIText.enabled = false
        GPUIFlatScene.enabled = false
        func visit(_ view: NSView) {
            if let view = view as? LoomView {
                view.renderer.rescale(view.runtime.root)
                view.update(force: true)
            }
            view.subviews.forEach(visit)
        }
        visit(content)
    }

    static func surface(for window: NSWindow) -> LoomGPUIWindowSurface? { surfaces[ObjectIdentifier(window)] }

    static var driven = false

    static func pass() {
        guard !driven else { return }
        for (id, surface) in surfaces {
            if surface.window == nil {
                surface.release()
                surfaces[id] = nil
            } else {
                surface.pass()
            }
        }
    }
}
#endif
