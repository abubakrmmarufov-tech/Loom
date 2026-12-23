import Foundation
import LoomGeometry

enum LoomDocumentModalViewPlan {
    static let containerElementID = "modal.container"
    static let pageElementID = "modal.page"
    static let contentElementID = "modal.content"
    static let motionKeyPrefix = "modal.motion."
    static let chromeTransactionKey = "modal.chrome"

    static func shouldUpdateInitially(isPresented: Bool, hasPendingUpdate: Bool) -> Bool {
        !isPresented || hasPendingUpdate
    }

    static func motionKey(for carrier: String) -> String {
        motionKeyPrefix + carrier
    }

    static func shouldAttachContainer(isAttached: Bool) -> Bool {
        !isAttached
    }

    static func resolvedFrame(elementFrame: CGRect?) -> CGRect {
        elementFrame ?? .zero
    }
}
