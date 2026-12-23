import Foundation
import LoomCore
import LoomCoreAnimation
import LoomGeometry

struct ModalMorphCorners<T> {
    var bottomLeft: T
    var bottomRight: T
    var topRight: T
    var topLeft: T
}

extension ModalMorphCorners: Equatable where T: Equatable {}

extension ModalMorphCorners where T == Bool {
    static var all: Self { Self(bottomLeft: true, bottomRight: true, topRight: true, topLeft: true) }

    func radii(rounded: CGFloat, square: CGFloat) -> ModalMorphCorners<CGFloat> {
        .init(bottomLeft: bottomLeft ? rounded : square, bottomRight: bottomRight ? rounded : square,
              topRight: topRight ? rounded : square, topLeft: topLeft ? rounded : square)
    }
}

struct ModalMorphStyle {
    let cornerRadius: CGFloat
    let controlCornerRadius: CGFloat
    let controlCorners: ModalMorphCorners<Bool>
    let borderWidth: CGFloat
    let backgroundAlpha: CGFloat?
    let hasControl: Bool
}

struct ModalMorphLanding {
    let frame: CGRect
    let viewport: CGRect
    let area: CGFloat

    init(frame: CGRect, viewport: CGRect) {
        self.frame = frame
        self.viewport = viewport
        let visible = viewport.intersection(frame)
        area = visible.width * visible.height
    }

    func offset(center: CGPoint) -> CGPoint {
        CGPoint(x: center.x - frame.midX, y: center.y - frame.midY)
    }

    func coverage(at offset: CGPoint) -> CGFloat {
        guard area > 0 else { return 1 }
        let visible = viewport.intersection(frame.offsetBy(dx: offset.x, dy: offset.y))
        return visible.width * visible.height / area
    }
}

struct ModalMorphFrame {
    let fraction: Double
    let rect: CGRect
    let radius: CGFloat
    let radii: ModalMorphCorners<CGFloat>
    let shadowOpacity: CGFloat
    let borderWidth: CGFloat
    let backgroundOpacity: CGFloat
    let dimOpacity: CGFloat
    let controlSize: CGSize
    let controlOpacity: CGFloat
    let contentPosition: CGPoint
    let contentScale: CGFloat
    let contentOpacity: CGFloat
    let landingOffset: CGPoint?

    var bounds: CGRect { CGRect(origin: .zero, size: rect.size) }
    var controlPosition: CGPoint { CGPoint(x: rect.width / 2, y: rect.height / 2) }
    var controlBounds: CGRect { CGRect(origin: .zero, size: controlSize) }

    func position(anchor: CGPoint) -> CGPoint {
        CGPoint(x: rect.minX + anchor.x * rect.width, y: rect.minY + anchor.y * rect.height)
    }
}

extension ModalMotion {
    func morph(from control: CGRect, count: Int, style: ModalMorphStyle, contentSize: CGSize, contentAnchor: CGPoint,
               landing: ModalMorphLanding? = nil, centerInLanding: (CGPoint) -> CGPoint = { $0 }) -> [ModalMorphFrame] {
        var places: [(fraction: Double, rect: CGRect, offset: CGPoint?)] = []
        places.reserveCapacity(count)
        let values = morphFrames(count: count, contentSize: contentSize, contentAnchor: contentAnchor, hasControl: style.hasControl,
                                 controlCornerRadius: style.controlCornerRadius, cornerRadius: style.cornerRadius,
                                 backgroundAlpha: style.backgroundAlpha, borderWidth: style.borderWidth) { fraction, rect in
            let offset = landing.map { $0.offset(center: centerInLanding(CGPoint(x: rect.midX, y: rect.midY))) }
            places.append((fraction, rect, offset))
            return offset.flatMap { landing?.coverage(at: $0) }
        }
        return zip(places, values).map { place, value in
            guard case let .record(frame) = value else { preconditionFailure() }
            let radius = frame.dimension("radius")
            return ModalMorphFrame(
                fraction: place.fraction,
                rect: place.rect,
                radius: radius,
                radii: style.controlCorners.radii(rounded: radius, square: frame.dimension("square")),
                shadowOpacity: frame.dimension("shadow"),
                borderWidth: frame.dimension("border"),
                backgroundOpacity: frame.dimension("paper"),
                dimOpacity: frame.dimension("dim"),
                controlSize: CGSize(width: min(control.width, place.rect.width), height: min(control.height, place.rect.height)),
                controlOpacity: frame.dimension("control"),
                contentPosition: CGPoint(x: frame.dimension("x"), y: frame.dimension("y")),
                contentScale: frame.dimension("scale"),
                contentOpacity: frame.dimension("alpha"),
                landingOffset: place.offset
            )
        }
    }

    static func contentSize(_ size: CGSize) -> CGSize {
        CGSize(width: max(1, size.width), height: max(1, size.height))
    }

    static func displayedBounds(_ bounds: CGRect, layerSize: CGSize, anchor: CGPoint, transform: CGAffineTransform) -> CGRect {
        let center = CGPoint(x: layerSize.width * (0.5 - anchor.x), y: layerSize.height * (0.5 - anchor.y))
        let displayed = center.applying(transform)
        guard abs(transform.b) < 0.001, abs(transform.c) < 0.001, transform.a > 0, transform.d > 0,
              abs(displayed.x - center.x) < 1, abs(displayed.y - center.y) < 1 else { return bounds }
        return bounds.insetBy(dx: bounds.width * (1 - transform.a) / 2, dy: bounds.height * (1 - transform.d) / 2)
    }
}
