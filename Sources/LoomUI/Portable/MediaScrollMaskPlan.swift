import Foundation
import LoomGeometry

enum LoomMediaScrollMaskPlan {
    static func shouldRestack(
        placingMedia: Bool,
        restacking: Bool,
        hasOverlayOrRaised: Bool,
        isRaisedView: Bool
    ) -> Bool {
        !placingMedia && !restacking && hasOverlayOrRaised && !isRaisedView
    }

    static func shouldKeepMask(visibleRect: CGRect?) -> Bool {
        visibleRect != nil
    }

    static func shouldUpdateFrame(current: CGRect, next: CGRect) -> Bool {
        current != next
    }
}
