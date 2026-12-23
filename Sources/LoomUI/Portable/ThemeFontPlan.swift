import Foundation
import LoomGeometry

enum LoomThemeFontPlan {
    static let small: CGFloat = 11.0
    static let short: CGFloat = 12.0
    static let text: CGFloat = 13.0
    static let title: CGFloat = 14.0
    static let header: CGFloat = 15.0
    static let huge: CGFloat = 18.0
    static let roundedAvatarPostScript = ".SFCompactRounded-Semibold"

    static func isMonospacedDesign(_ design: String) -> Bool {
        design == "monospaced"
    }

    static func shouldFallbackToBaseItalic(italic: Bool, hasItalicDescriptor: Bool) -> Bool {
        italic && !hasItalicDescriptor
    }
}
