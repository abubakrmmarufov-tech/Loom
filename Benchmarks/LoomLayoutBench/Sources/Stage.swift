import AppKit
import LoomBenchScenes
import LoomCompiler
import LoomCore
@_spi(LoomBench) @_spi(LoomTools) import LoomUI

public enum LayoutBenchError: Error, CustomStringConvertible {
    case unavailable(String)

    public var description: String {
        switch self {
        case let .unavailable(reason): return reason
        }
    }
}

public final class Stage: SceneStage {
    public static let framesPerSecond = 120
    public static let period = 1 / Double(framesPerSecond)

    let view: LoomView
    let window: NSWindow
    public var data: SeededData
    private(set) var now: CFTimeInterval
    private let driver: LoomBenchDriver
    private let images = HostImages()
    private let stickers = StickerPlayer()
    private var pointer = CGPoint.zero

    init(document: Document, scenario: Scenario, start: CFTimeInterval) {
        data = SeededData(seed: scenario.seed)
        now = start
        let bounds = CGRect(origin: .zero, size: scenario.size)
        let stickers = stickers
        view = LoomView(document: document, theme: .light, initialState: scenario.state(&data), frame: bounds, images: images,
                        layers: { stickers.layer(for: $0) }, trust: .app, rendersInitially: false)
        stickers.attach(to: view)
        images.stickers = stickers
        window = NSWindow(contentRect: bounds.offsetBy(dx: -12000, dy: -12000), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true
        WindowColorSpace.apply(to: window)
        window.contentView = view
        driver = LoomBenchDriver(view: view, framesPerSecond: Self.framesPerSecond, from: start)
        window.orderFrontRegardless()
        view.setGlideReplayClock { [weak self] in self?.now ?? start }
        view.updateNow()
        CATransaction.flush()
    }

    func close() {
        view.setGlideReplayClock(nil)
        window.contentView = nil
        window.close()
        CATransaction.flush()
    }

    var replayTick: Int?

    func advance(to time: CFTimeInterval) {
        if let tick = replayTick {
            replayTick = tick + 1
            SnapshotReplay.advance(Double(tick + 1) * Stage.period)
        }
        now = time
        driver.advance(to: time)
        view.updateNow()
        if let tick = replayTick {
            stickers.display(frame: tick * 60 / Stage.framesPerSecond)
        }
    }

    var playsAtRest: Bool {
        func animates(_ layer: CALayer) -> Bool {
            layer.animationKeys()?.contains { (layer.animation(forKey: $0)?.repeatCount ?? 0) > 0 } == true || layer.sublayers?.contains(where: animates) == true
        }
        return stickers.isPlaying || view.layer.map(animates) == true
    }

    var loadsImages: Bool { images.pending > 0 }

    func moveClock(to time: CFTimeInterval) { now = time }

    func presentMirror() -> LoomBenchMirrorPass? { driver.presentMirror(at: now) }

    func takeEncodingTimes() -> [Double]? { driver.takeEncodingTimes() }

    public func set(_ slot: String, _ value: Value, animation: Double) {
        if animation > 0 { view.runtime.set(slot, value, animation: animation) } else { view.runtime.set(slot, value) }
    }

    public func apply(_ slot: String, _ operations: [LoomListOp], animation: Double) {
        if animation > 0 { view.runtime.animateNextFlush(animation) }
        _ = view.runtime.applyListOps(slot, operations)
    }

    public func count(_ slot: String) -> Int {
        view.runtime.value(of: slot)?.asList?.count ?? 0
    }

    public func wheel(_ dy: Double, dx: Double, phase: Int64, at point: CGPoint) {
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(dy), wheel2: Int32(dx), wheel3: 0) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        event.timestamp = CGEventTimestamp(now * 1e9)
        guard let wheel = NSEvent(cgEvent: event) else { return }
        view.scrollWheel(with: wheel, at: point)
    }

    private func mouse(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent? {
        NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: now, windowNumber: window.windowNumber,
                           context: nil, eventNumber: 0, clickCount: type == .mouseMoved ? 0 : 1, pressure: type == .mouseMoved ? 0 : 1)
    }

    public func hover(at point: CGPoint) { mouse(.mouseMoved, point).map { view.mouseMoved(with: $0) } }

    public func press(at point: CGPoint) { mouse(.leftMouseDown, point).map { view.mouseDown(with: $0) } }

    public func drag(to point: CGPoint) { mouse(.leftMouseDragged, point).map { view.mouseDragged(with: $0) } }

    func release(at point: CGPoint) { mouse(.leftMouseUp, point).map { view.mouseUp(with: $0) } }

    public func beginResize() { view.viewWillStartLiveResize() }

    public func resize(to size: CGSize) {
        window.setContentSize(size)
        view.setFrameSize(size)
    }

    public func switchTheme(dark: Bool) {
        LoomView.replaceAppearance { view.replaceTheme(dark ? .dark : .light) }
    }
}
