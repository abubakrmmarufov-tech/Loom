import Foundation
import LoomCore

extension LoomNativeMotion {
    func appear(_ control: LoomNativeControl, springPivot: CGPoint? = nil) {
        appear(control.view) { springPivot ?? (control as? LoomNativeMotionControl)?.appearanceSpringPivot }
    }

    static func move(_ control: LoomNativeControl, to frame: CGRect, curve: LoomCurve?) {
        if let moving = control as? LoomNativeMotionControl {
            moving.move(to: frame, curve: curve)
        } else {
            move(control.view, to: frame, curve: curve)
        }
    }
}
