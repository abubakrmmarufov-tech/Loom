import Foundation
import LoomCore

struct LoomGlassReplayClock {
    let time: Double
    let frameGrid: MetalGlassSegmentedLens.FrameGrid?
    let platterPressLead: Double?
    let hidStallRepeat: Bool?
}

final class LoomGlassSegmentedInput {
    private(set) var model: MetalGlassSegmentedLens
    private(set) var labels: [String]
    private(set) var size: MetalGlassSegmentSize
    var dark = false
    var key = true
    private var selection: LoomGlassSegmentedSelection
    private let measure: ([String], MetalGlassSegmentSize) -> MetalGlassSegmentedLayout
    private let frames: LoomScreenFrames
    private let replay: () -> LoomGlassReplayClock?

    init(labels: [String], size: MetalGlassSegmentSize, selected: Int, frames: LoomScreenFrames = .shared,
         measure: @escaping ([String], MetalGlassSegmentSize) -> MetalGlassSegmentedLayout, replay: @escaping () -> LoomGlassReplayClock? = { nil }) {
        self.labels = labels
        self.size = size
        self.frames = frames
        self.measure = measure
        self.replay = replay
        model = MetalGlassSegmentedLens(layout: measure(labels, size), selected: selected)
        selection = LoomGlassSegmentedSelection(selected)
    }

    var isAnimating: Bool { model.state(at: modelTime()).animating }

    func configure(labels: [String], size: MetalGlassSegmentSize, selected: Int?, dark: Bool, key: Bool) -> Bool {
        if labels != self.labels || size != self.size {
            self.labels = labels
            self.size = size
            model.setLayout(measure(labels, size), selected: selected ?? model.selected)
            selection = LoomGlassSegmentedSelection(selected)
        }
        self.dark = dark
        self.key = key
        guard let selected, let next = selection.follow(selected, isPressed: model.pressing) else { return false }
        move(to: next.index, animated: next.animated)
        return true
    }

    func modelTime() -> Double {
        if let replay = replay() { return replay.time }
        model.frameGrid = frames.frameGrid
        return frames.modelTime
    }

    func receiptTime() -> Double {
        guard let replay = replay() else {
            model.frameGrid = frames.frameGrid
            return frames.hostTime()
        }
        model.frameGrid = replay.frameGrid
        if replay.frameGrid != nil { model.latency.releaseStallFrames = 0 }
        if let lead = replay.platterPressLead { model.platterPressLead = lead }
        if let stall = replay.hidStallRepeat { model.hidStallRepeat = stall }
        return replay.time
    }

    private func move(to index: Int, animated: Bool) {
        model.setSelected(index, animated: animated, time: receiptTime(), frames: replay() == nil ? model.latency.animatedSelectionFrames : nil)
    }

    func press(at p: CGPoint) {
        model.mouseDown(x: Double(p.x), y: Double(p.y), time: receiptTime())
    }

    func drag(to p: CGPoint) {
        model.mouseDragged(x: Double(p.x), y: Double(p.y), time: receiptTime())
    }

    func release(at p: CGPoint) -> Int? {
        guard model.pressing else { return nil }
        model.mouseUp(x: Double(p.x), y: Double(p.y), time: receiptTime())
        let index = model.releasedSelection ?? model.selected
        selection.release(index)
        return index
    }

    func hover(at p: CGPoint?) -> Bool {
        let time = receiptTime()
        return p.map { model.pointerMoved(x: Double($0.x), time: time) } ?? model.pointerExited(time: time)
    }

    func select(_ index: Int, animated: Bool) {
        move(to: index, animated: animated)
        selection.forgetRelease()
    }

    func cancel() {
        model.cancel(time: receiptTime())
    }

    func frame(at time: Double, in area: CGRect) -> LoomGlassSegmentedFrame {
        LoomGlassSegmentedFrame(layout: model.layout, state: model.state(at: time), dark: dark, key: key,
                                origin: LoomGlassSegmentedFrame.origin(of: model.layout.controlSize, in: area))
    }

    func localPoint(_ p: CGPoint, hostSize: CGSize) -> CGPoint {
        let at = LoomGlassSegmentedFrame.origin(of: model.layout.controlSize, in: CGRect(origin: .zero, size: hostSize))
        return CGPoint(x: p.x - at.x, y: p.y - at.y)
    }
}

struct LoomGlassSegmentedPacing {
    enum Step {
        case reuse
        case wait
        case draw
    }

    static let maximumInFlight = 2

    var isDirty = true
    private(set) var inFlight = 0
    private(set) var draws = 0
    private var signature: Int?

    func step(signature: Int, isStill: Bool, isActive: Bool, hasOutput: Bool) -> Step {
        if isStill { return .draw }
        if !isActive, !isDirty, hasOutput, signature == self.signature { return .reuse }
        return inFlight >= Self.maximumInFlight ? .wait : .draw
    }

    func isFinished(isAnimating: Bool) -> Bool { !isAnimating && inFlight == 0 }

    mutating func begin(signature: Int) {
        self.signature = signature
        isDirty = false
    }

    mutating func submit() { inFlight += 1 }
    mutating func complete() { inFlight -= 1 }
    mutating func finish() { draws += 1 }
}
