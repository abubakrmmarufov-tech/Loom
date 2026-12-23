import Foundation

struct TextStreamPlan {
    static let edgeWidth: CGFloat = 26
    static let fadeOut = 0.12
    static let fadeIn = 0.06

    let start: CGFloat
    let end: CGFloat
    let wait: Double
    let duration: Double
    let cover: CGRect
    let outset: CGFloat

    init(size: CGSize, outset: CGSize, start: CGFloat, interrupted: Bool) {
        self.start = start
        self.outset = outset.width
        end = size.width + outset.width + Self.edgeWidth
        wait = interrupted ? 0 : 0.13
        duration = min(0.5, max(0.22, Double(end - start) / 420))
        cover = CGRect(x: -outset.width, y: -outset.height, width: end + outset.width + Self.edgeWidth, height: size.height + outset.height * 2)
    }

    var from: CGFloat { start + outset }
    var to: CGFloat { end + outset }
    var solid: CGRect { CGRect(x: 0, y: 0, width: to, height: cover.height) }
    var edge: CGRect { CGRect(x: to, y: 0, width: Self.edgeWidth, height: cover.height) }

    static func visiblePrefix(shown width: CGFloat, outset: CGSize) -> CGFloat { width - outset.width }

    static func advance(line origin: CGFloat, caret: CGFloat, width: CGFloat) -> CGFloat { min(width, max(0, origin + caret)) }

    static func suffix(of size: CGSize, from prefix: CGFloat, outset: CGSize) -> CGRect {
        CGRect(x: prefix, y: -outset.height, width: size.width + outset.width - prefix, height: size.height + outset.height * 2)
    }
}
