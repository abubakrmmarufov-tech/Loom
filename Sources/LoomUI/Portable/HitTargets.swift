import Foundation
import LoomCore

extension Element {
    func isInteractive(nativeKinds: @autoclosure () -> Set<NodeKind>) -> Bool {
        if style.disabled && style.onTap == nil { return false }
        switch kind {
        case .toggle: return style.binding != nil || style.onTap != nil || (style.onChange != nil && !nativeKinds().contains(.toggle))
        case .slider: return style.binding != nil || style.onChange != nil
        case .stepSlider: return !style.disabled && (style.binding != nil || style.onChange != nil) && !nativeKinds().contains(.stepSlider)
        case .segments: return !style.disabled && !nativeKinds().contains(.segments)
        case .pieChart: return true
        case .chart, .chartPreview, .chartLegend: return !style.disabled
        case .button: return !style.disabled
        default: return style.onTap != nil || style.onLongPress != nil
        }
    }
}

protocol LoomTextHitHost: AnyObject {
    var runtime: LoomRuntime { get }
    func hit(_ e: Element, _ p: CGPoint, _ match: (Element) -> Bool) -> (Element, CGPoint)?
    func activeTextInteractionOccluder() -> String?
}

extension LoomTextHitHost {
    private func hitTextInteraction(at point: CGPoint, occluder id: String, matching match: (Element) -> Bool) -> (Element, CGPoint)? {
        hit(runtime.root, point) { $0.style.id == id || match($0) }
    }

    func hitTextInteraction(at point: CGPoint, matching match: (Element) -> Bool,
                            whenOccluded fallback: ((Element) -> Bool)? = nil) -> (Element, CGPoint)? {
        guard let occluder = activeTextInteractionOccluder() else { return hit(runtime.root, point, match) }
        guard let target = hitTextInteraction(at: point, occluder: occluder, matching: match) else { return nil }
        if match(target.0) { return target }
        return fallback.flatMap { hit(runtime.root, point, $0) }
    }

    func isTextInteractionOccluded(at point: CGPoint, matching match: (Element) -> Bool) -> Bool {
        guard let occluder = activeTextInteractionOccluder(),
              let target = hitTextInteraction(at: point, occluder: occluder, matching: match) else { return false }
        return !match(target.0)
    }
}
