import Foundation

enum LoomAtlasGeometry {
    static func frame(index: Int, columns: Int, width: Int, height: Int, margin: Int, spacing: Int)
        -> (x: Int, y: Int, width: Int, height: Int)? {
        guard index >= 0, columns > 0, width > 0, height > 0, margin >= 0, spacing >= 0 else { return nil }
        func offset(_ index: Int, _ size: Int) -> Int? {
            let (stride, strideOverflow) = size.addingReportingOverflow(spacing)
            let (offset, offsetOverflow) = index.multipliedReportingOverflow(by: stride)
            let (start, startOverflow) = margin.addingReportingOverflow(offset)
            guard !strideOverflow, !offsetOverflow, !startOverflow, start <= Int.max - size else { return nil }
            return start
        }
        guard let x = offset(index % columns, width), let y = offset(index / columns, height) else { return nil }
        return (x, y, width, height)
    }
}

public struct LoomSpriteEvent: Equatable {
    public var frame: Int32
    public var name: String
    public init(frame: Int32, name: String) {
        self.frame = frame
        self.name = name
    }
}

public struct LoomSpriteClip: Equatable {
    public var name: String
    public var frames: [Int32]
    public var fps: Float
    public var loop: Bool
    public var next: String?
    public var events: [LoomSpriteEvent]

    public init(name: String, frames: [Int32], fps: Float = 10, loop: Bool = true, next: String? = nil, events: [LoomSpriteEvent] = []) {
        self.name = name
        self.frames = frames.isEmpty ? [0] : frames
        self.fps = fps.isFinite ? max(0, min(240, fps)) : 10
        self.loop = loop
        self.next = next
        self.events = events
    }
}

public struct LoomSpriteSheet: Equatable {
    public static let maxClips = 64
    public static let maxFramesPerClip = 256
    public static let maxEventsPerClip = 32

    public var image: String
    public var frameWidth: Int
    public var frameHeight: Int
    public var columns: Int
    public var margin: Int
    public var spacing: Int
    public var clips: [LoomSpriteClip]

    public init(image: String, frameWidth: Int, frameHeight: Int, columns: Int, margin: Int = 0, spacing: Int = 0, clips: [LoomSpriteClip] = []) {
        self.image = image
        self.frameWidth = max(1, frameWidth)
        self.frameHeight = max(1, frameHeight)
        self.columns = max(1, columns)
        self.margin = max(0, margin)
        self.spacing = max(0, spacing)
        self.clips = Array(clips.prefix(Self.maxClips))
    }

    public func clipIndex(_ name: String) -> Int? {
        clips.firstIndex { $0.name == name }
    }

    public func sourceRect(frame: Int32) -> (x: Int, y: Int, width: Int, height: Int) {
        LoomAtlasGeometry.frame(index: max(0, Int(frame)), columns: columns, width: frameWidth, height: frameHeight,
                                margin: margin, spacing: spacing) ?? (0, 0, 0, 0)
    }
}

public struct LoomSpriteAnimator: Equatable {
    public private(set) var clip: Int = 0
    public private(set) var index: Int = 0
    public private(set) var time: Double = 0
    public private(set) var finished = false
    public var speed: Float = 1

    public init(clip: Int = 0) {
        self.clip = clip
    }

    public func frame(in sheet: LoomSpriteSheet) -> Int32 {
        guard clip >= 0, clip < sheet.clips.count else { return 0 }
        let frames = sheet.clips[clip].frames
        guard !frames.isEmpty else { return 0 }
        return frames[min(index, frames.count - 1)]
    }

    public mutating func play(_ clip: Int, restart: Bool = false) {
        guard restart || clip != self.clip else { return }
        self.clip = clip
        index = 0
        time = 0
        finished = false
    }

    public mutating func seek(_ seconds: Double, sheet: LoomSpriteSheet) {
        guard clip >= 0, clip < sheet.clips.count, seconds.isFinite else { return }
        let c = sheet.clips[clip]
        guard c.fps.isFinite, c.fps > 0, !c.frames.isEmpty else { return }
        let seconds = max(0, seconds)
        let rate = Double(c.fps)
        let nearest = (seconds * rate).rounded()
        let raw = seconds < nearest / rate ? nearest - 1 : nearest
        let last = c.frames.count - 1
        if c.loop {
            if let total = Int(exactly: raw) {
                index = total % c.frames.count
            } else {
                let cycle = Double(c.frames.count) / rate
                let progress = seconds.truncatingRemainder(dividingBy: cycle)
                index = Int(min(Double(last), (progress * rate).rounded(.down)))
            }
        } else {
            index = Int(min(Double(last), raw))
        }
        if Int(exactly: raw) != nil {
            time = min(1 / rate, max(0, seconds - raw / rate))
        } else {
            time = seconds.truncatingRemainder(dividingBy: 1 / rate)
        }
        finished = !c.loop && raw >= Double(c.frames.count)
    }

    @discardableResult
    public mutating func advance(_ dt: Double, sheet: LoomSpriteSheet, event: (_ clip: Int, _ name: String) -> Void, ended: (_ clip: Int) -> Void) -> Bool {
        guard clip >= 0, clip < sheet.clips.count, dt > 0, dt.isFinite, !finished else { return false }
        let start = (clip, index)
        var budget = 2 * LoomSpriteSheet.maxFramesPerClip
        let elapsed = dt * Double(max(0, speed))
        guard elapsed > 0, elapsed.isFinite, (time + elapsed).isFinite else { return false }
        time += elapsed
        var clipTime = time
        var advanced = 0
        while budget > 0 {
            budget -= 1
            let c = sheet.clips[clip]
            guard c.fps.isFinite, c.fps > 0, !c.frames.isEmpty else { break }
            let boundary = Double(advanced + 1) / Double(c.fps)
            guard clipTime.nextUp >= boundary else { break }
            advanced += 1
            time = max(0, clipTime - boundary)
            if index + 1 < c.frames.count {
                index += 1
            } else if c.loop {
                index = 0
            } else {
                ended(clip)
                if let n = c.next, let next = sheet.clipIndex(n), next != clip {
                    clip = next
                    index = 0
                    clipTime = time
                    advanced = 0
                } else {
                    finished = true
                    time = 0
                    break
                }
            }
            fire(sheet, event)
        }
        return start != (clip, index)
    }

    func fire(_ sheet: LoomSpriteSheet, _ event: (Int, String) -> Void) {
        let c = sheet.clips[clip]
        guard !c.events.isEmpty else { return }
        let i = Int32(index)
        for e in c.events where e.frame == i { event(clip, e.name) }
    }

    public mutating func start(_ sheet: LoomSpriteSheet, event: (_ clip: Int, _ name: String) -> Void) {
        guard clip >= 0, clip < sheet.clips.count, index == 0, time == 0 else { return }
        fire(sheet, event)
    }
}
