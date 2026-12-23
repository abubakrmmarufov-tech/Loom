import Foundation
import LoomGeometry

private extension CGRect {
    var zoomRect: LoomRect { LoomRect(x: minX, y: minY, width: width, height: height) }
}

package struct LoomZoomMotion {
    package let transform: LoomTransform
    package let radius: (from: CGFloat, to: CGFloat, animated: Bool)?

    package init?(from old: CGRect, to new: CGRect, anchor: CGPoint, presentedAxis: CGPoint, presentedRadius: CGFloat, targetRadius: CGFloat?) {
        guard let flip = LoomUniformScale.flip(from: old.zoomRect, to: new.zoomRect, anchor: LoomPoint(x: anchor.x, y: anchor.y)) else { return nil }
        transform = flip
        if let targetRadius {
            let visual = presentedRadius * max(hypot(presentedAxis.x, presentedAxis.y), 0.0001)
            let start = LoomUniformScale.modelRadius(visual: visual, scale: max(flip.a, 0.0001))
            let end = min(targetRadius, min(new.width, new.height) / 2)
            radius = (start, end, abs(visual - end) > 0.01 || abs(start - end) > 0.01)
        } else {
            radius = nil
        }
    }
}

package struct LoomZoomGroup {
    private let oldFrame: LoomRect
    private let newFrame: LoomRect

    package init(oldFrame: CGRect, newFrame: CGRect) {
        self.oldFrame = oldFrame.zoomRect
        self.newFrame = newFrame.zoomRect
    }

    package func beforeMove(_ frame: CGRect) -> CGRect {
        frame.offsetBy(dx: oldFrame.minX - newFrame.minX, dy: oldFrame.minY - newFrame.minY)
    }

    package func descendantStart(from old: CGRect, to new: CGRect) -> CGRect? {
        let expected = Self.map(new, from: newFrame, to: oldFrame)
        guard !LoomUniformScale.framesMatch(expected.zoomRect, old.zoomRect) else { return nil }
        return Self.map(old, from: oldFrame, to: newFrame)
    }

    private static func map(_ frame: CGRect, from source: LoomRect, to target: LoomRect) -> CGRect {
        guard let min = LoomUniformScale.maps(LoomPoint(x: frame.minX, y: frame.minY), from: source, to: target),
              let max = LoomUniformScale.maps(LoomPoint(x: frame.maxX, y: frame.maxY), from: source, to: target) else { return frame }
        return CGRect(x: min.x, y: min.y, width: max.x - min.x, height: max.y - min.y)
    }
}
