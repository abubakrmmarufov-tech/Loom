import Foundation

public struct LoomPointerState: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var hover: Double
    public var roll: Double
    public var pitch: Double
    public var yaw: Double

    public init(x: Double = 0, y: Double = 0, hover: Double = 0, roll: Double = 0, pitch: Double = 0, yaw: Double = 0) {
        self.x = x
        self.y = y
        self.hover = hover
        self.roll = roll
        self.pitch = pitch
        self.yaw = yaw
    }

    static func weighted(x: Double, y: Double, hover: Double, roll: Double, pitch: Double, yaw: Double) -> LoomPointerState {
        LoomPointerState(x: x * hover, y: y * hover, hover: hover, roll: roll, pitch: pitch, yaw: yaw)
    }
}

enum LoomPointerHostPlan {
    static let untrustedMaxFPS: Double = 30

    static func shouldClearBackground(hadColors: Bool, hasColors: Bool) -> Bool {
        hadColors && !hasColors
    }

    static func shouldUnbindDriver(isEmpty: Bool) -> Bool {
        isEmpty
    }
}
