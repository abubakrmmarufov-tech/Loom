import AppKit
import LoomCore

public struct LoomRevealIcon {
    let layer: CALayer
    let size: CGSize
    let verticalOffset: CGFloat
    let setPlaying: (Bool) -> Void

    public init(layer: CALayer, size: CGSize, verticalOffset: CGFloat, setPlaying: @escaping (Bool) -> Void) {
        self.layer = layer
        self.size = size
        self.verticalOffset = verticalOffset
        self.setPlaying = setPlaying
    }
}

public typealias LoomRevealIconFactory = (_ action: String, _ color: CGColor, _ maxSide: CGFloat, _ displayScale: CGFloat) -> LoomRevealIcon?

final class LoomSwipeDragSession {
    weak var element: Element?
    let width: CGFloat
    var samples: [(time: CFTimeInterval, translation: CGFloat)] = []

    init(element: Element, width: CGFloat) {
        self.element = element
        self.width = width
    }

    func progress(_ translation: CGFloat) -> Double {
        guard width > 0 else { return 0 }
        return Double(min(1, max(-1, translation / width)))
    }
}

enum LoomRevealWheelGesture {
    case idle
    case waitingForDirection(began: NSEvent, point: CGPoint)
    case tracking(translation: CGFloat, skipsNextChange: Bool)
    case suppressingMomentum
}

struct LoomSwipeSpring {
    var value: Double = 0
    var velocity: Double = 0
    var target: Double = 0
    var response: Double = 0.5
    var damping: Double = 1

    var isAtRest: Bool { abs(value - target) < 0.001 && abs(velocity) < 0.01 }

    mutating func snap(to value: Double) {
        self.value = value
        target = value
        velocity = 0
    }

    mutating func advance(by dt: Double) {
        guard dt > 0, dt.isFinite else { return }
        if isAtRest { snap(to: target); return }
        let w = 2 * Double.pi / max(0.01, response)
        let z = max(0.01, damping)
        let y = value - target, v = velocity
        if abs(z - 1) < 0.00001 {
            let e = exp(-w * dt), k = v + w * y
            value = target + (y + k * dt) * e
            velocity = (v - w * k * dt) * e
        } else if z < 1 {
            let a = w * z, b = w * sqrt(1 - z * z)
            let e = exp(-a * dt), c = cos(b * dt), s = sin(b * dt)
            value = target + e * (y * c + (v + a * y) / b * s)
            velocity = e * (v * c - (a * v + w * w * y) / b * s)
        } else {
            let q = sqrt(z * z - 1), r1 = -w * (z - q), r2 = -w * (z + q)
            let a = (v - r2 * y) / (r1 - r2), b = y - a
            let e1 = exp(r1 * dt), e2 = exp(r2 * dt)
            value = target + a * e1 + b * e2
            velocity = a * r1 * e1 + b * r2 * e2
        }
    }
}

struct LoomSwipeParameters {
    var width: Double = 0
    var buttonWidth: Double = 50
    var spacing: Double = 10
    var edgeInset: Double = 10
    var sideInset: Double = 0
    var count: Int = 0
    var isDestructive = false
    var displayScale: Double = 2

    var openDistance: Double {
        count == 0 ? 0 : sideInset + 2 * edgeInset + Double(count) * buttonWidth + Double(count - 1) * spacing
    }

    var confirmationDistance: Double {
        let distance = isDestructive ? max(openDistance, width - 29) : min(width, max(openDistance + 20, width * 0.525))
        let scale = max(1, displayScale)
        return (distance * scale).rounded() / scale
    }

    var armedDistance: Double { isDestructive ? confirmationDistance : max(confirmationDistance, width * 0.75) }

    var edgeZone: Double { width >= 414 ? 90 : (width == 375 ? 75 : 50) }

    func edgeFraction(velocity: Double) -> Double {
        min(width >= 414 ? 0.75 : 0.8, max(width >= 414 ? 0.5 : 0.66, abs(velocity) / 2500))
    }

    func resisted(_ distance: Double, inverse: Bool = false) -> Double {
        let exponent = inverse ? 1 / 0.7 : 0.7
        if distance < 0 { return -pow(-distance, exponent) }
        if distance > confirmationDistance { return confirmationDistance + pow(distance - confirmationDistance, exponent) }
        return distance
    }
}

struct LoomSwipeGeometry {
    var center: Double
    var width: Double
    var scale: Double
    var opacity: Double

    static func calculate(reveal: Double, expansion: Double, parameters p: LoomSwipeParameters) -> [LoomSwipeGeometry] {
        (0..<p.count).map { at($0, reveal: reveal, expansion: expansion, parameters: p) }
    }

    static func at(_ index: Int, reveal: Double, expansion: Double, parameters p: LoomSwipeParameters) -> LoomSwipeGeometry {
        let distance = max(0, reveal)
        let consolidation = p.isDestructive ? 0 : min(1, max(0, expansion))
        do {
            let outside = p.sideInset + p.edgeInset + Double(index) * (p.buttonWidth + p.spacing)
            let end = outside + p.buttonWidth + p.edgeInset
            let start = end - p.buttonWidth + 2 * p.spacing
            var scale = min(1, max(0, (distance - start) / max(1, end - start)))
            var opacity = scale
            var width = p.buttonWidth
            var center = outside + width / 2
            if index == 0 {
                let stretchedWidth = width + max(0, distance - p.openDistance)
                let expandedWidth = max(width, distance - p.sideInset - 2 * p.edgeInset)
                width = stretchedWidth + (expandedWidth - stretchedWidth) * consolidation
                center = p.sideInset + p.edgeInset + width / 2
            }
            if distance > p.openDistance + 0.001 {
                if index == 0 {
                    scale = 1
                    opacity = 1
                } else {
                    center += distance - p.openDistance
                    scale = 1 - consolidation
                    opacity = (1 - min(1, distance / max(1, p.confirmationDistance)) * 0.7) * (1 - consolidation)
                }
            }
            return LoomSwipeGeometry(center: center, width: width, scale: scale, opacity: opacity < 0.01 ? 0 : opacity)
        }
    }
}

struct LoomSwipeMotion {
    enum State: Equatable {
        case closed
        case dragging
        case settling(open: Bool)
        case open
        case filling
    }

    var parameters = LoomSwipeParameters()
    private(set) var state: State = .closed
    private(set) var isArmed = false
    private(set) var body = LoomSwipeSpring()
    private(set) var surface = LoomSwipeSpring(response: 0.66, damping: 0.95)
    private(set) var surfaceOpacity = LoomSwipeSpring(response: 0.66, damping: 0.95)
    private(set) var expansion = LoomSwipeSpring()
    private(set) var scales: [LoomSwipeSpring] = []
    private(set) var opacities: [LoomSwipeSpring] = []
    private var initial = 0.0
    private var confirmationAdjustment = 0.0
    private var gestureOriginAdjustment = 0.0
    private var continuingSpring = false
    private var lastFingerTarget: Double?

    var isAtRest: Bool {
        body.isAtRest && surface.isAtRest && surfaceOpacity.isAtRest && expansion.isAtRest && scales.allSatisfy(\.isAtRest) && opacities.allSatisfy(\.isAtRest)
    }
    var wantsOpen: Bool { state == .dragging || body.target > 0 }
    var isExpanded: Bool { isArmed || state == .filling }

    mutating func configure(_ parameters: LoomSwipeParameters) {
        self.parameters = parameters
        if scales.count != parameters.count {
            scales = Array(repeating: LoomSwipeSpring(response: 0.5, damping: 0.7), count: parameters.count)
            opacities = Array(repeating: LoomSwipeSpring(), count: parameters.count)
        }
        retargetButtons()
    }

    mutating func begin(highlightAlpha: Double = 0) {
        let settling: Bool
        if case .settling = state {
            settling = abs(body.value - body.target) > 0.5 || abs(body.velocity) > 5
        } else {
            settling = false
        }
        continuingSpring = settling
        let advance = state == .filling ? 0 : parameters.armedDistance - parameters.confirmationDistance
        let trackingPosition = body.value - advance * expansion.value
        let trackingTarget = body.target - advance * expansion.target
        initial = parameters.resisted(trackingPosition, inverse: true)
        gestureOriginAdjustment = settling ? parameters.resisted(trackingTarget, inverse: true) - initial : 0
        confirmationAdjustment = 0
        lastFingerTarget = nil
        isArmed = false
        state = .dragging
        surface.target = 1
        if highlightAlpha > surfaceOpacity.value { surfaceOpacity.snap(to: highlightAlpha) }
        surfaceOpacity.target = 1
    }

    mutating func change(translation: Double, velocity: Double, distanceFromCommitEdge: Double, reduceMotion: Bool = false) {
        guard state == .dragging else { return }
        var proposed = initial + translation + gestureOriginAdjustment + confirmationAdjustment
        let confirmation = parameters.confirmationDistance
        var armed = proposed >= confirmation
        if !armed && proposed > confirmation * parameters.edgeFraction(velocity: velocity) && distanceFromCommitEdge < parameters.edgeZone {
            armed = true
            if confirmationAdjustment == 0 {
                confirmationAdjustment = confirmation - proposed
                proposed = confirmation
            }
        }
        isArmed = armed
        if armed && !reduceMotion { continuingSpring = true }
        let fingerTarget = parameters.resisted(proposed)
        let target = fingerTarget + (armed ? parameters.armedDistance - confirmation : 0)
        if (armed || continuingSpring) && !reduceMotion {
            if let lastFingerTarget = lastFingerTarget { body.value += fingerTarget - lastFingerTarget }
            body.target = target
        } else {
            body.snap(to: target)
        }
        lastFingerTarget = fingerTarget
        retargetButtons()
        if reduceMotion { snapToTargets() }
    }

    @discardableResult mutating func end(translation: Double, velocity: Double, cancelled: Bool, animated: Bool = true) -> Bool {
        guard state == .dragging else { return false }
        let commit = !cancelled && isArmed
        let open = commit || (abs(velocity) > 50 ? velocity > 50 : initial + translation + gestureOriginAdjustment > parameters.openDistance / 2)
        settle(to: open ? parameters.openDistance : 0, velocity: velocity, animated: animated)
        return commit
    }

    mutating func settle(to target: Double, velocity: Double, animated: Bool, filling: Bool = false) {
        state = filling ? .filling : .settling(open: target > 0)
        isArmed = false
        continuingSpring = false
        body.target = target
        body.velocity = Self.transferredVelocity(velocity, position: body.value, target: target)
        surface.target = target > 0 ? 1 : 0
        surfaceOpacity.target = surface.target
        retargetButtons()
        if !animated { snapToTargets(); didSettle() }
    }

    static func transferredVelocity(_ velocity: Double, position: Double, target: Double) -> Double {
        let remaining = target - position
        guard abs(remaining) > 0.000001 else { return 0 }
        return min(100, max(0, velocity / remaining)) * remaining
    }

    private mutating func retargetButtons() {
        expansion.target = isExpanded ? 1 : 0
        for i in scales.indices {
            let g = LoomSwipeGeometry.at(i, reveal: body.target, expansion: expansion.target, parameters: parameters)
            scales[i].target = g.scale
            opacities[i].target = g.opacity
            opacities[i].response = state == .dragging ? 0.25 : 0.5
        }
    }

    mutating func snapToTargets() {
        body.snap(to: body.target)
        surface.snap(to: surface.target)
        surfaceOpacity.snap(to: surfaceOpacity.target)
        expansion.snap(to: expansion.target)
        for i in scales.indices {
            scales[i].snap(to: scales[i].target)
            opacities[i].snap(to: opacities[i].target)
        }
    }

    mutating func advance(by dt: Double) {
        if state != .dragging || isArmed || continuingSpring { body.advance(by: dt) }
        surface.advance(by: dt)
        surfaceOpacity.advance(by: dt)
        retargetButtons()
        expansion.advance(by: dt)
        for i in scales.indices {
            scales[i].advance(by: dt)
            opacities[i].advance(by: dt)
        }
        if isAtRest { snapToTargets(); didSettle() }
    }

    private mutating func didSettle() {
        if case let .settling(open) = state { state = open ? .open : .closed }
    }

    mutating func reset() {
        let parameters = self.parameters
        self = Self()
        configure(parameters)
    }
}

struct LoomSwipeMetrics {
    var scale: CGFloat
    var shapeSize: CGSize
    var slotWidth: CGFloat
    var titleWidth: CGFloat
    var iconMaxSide: CGFloat
    var cornerRadius: CGFloat
    var expandedIconInset: CGFloat
    var spacing: CGFloat
    var edgeInset: CGFloat

    var titleSpacing: CGFloat { 4 * scale }
    var titleGap: CGFloat { 6 * scale }
    var iconlessTitleExpandedHorizontalPadding: CGFloat { 8 * scale }

    static func metrics(for height: CGFloat, hasVisualIcons: Bool, scale: CGFloat, titleFont: LoomFont) -> LoomSwipeMetrics {
        let side = 50 * scale
        let titleLineHeight = ceil(titleFont.ascender - titleFont.descender + titleFont.leading)
        if height < side + 4 * scale + titleLineHeight || !hasVisualIcons {
            return LoomSwipeMetrics(scale: scale, shapeSize: CGSize(width: 60 * scale, height: 32 * scale), slotWidth: 70 * scale, titleWidth: 70 * scale, iconMaxSide: 24 * scale, cornerRadius: 16 * scale, expandedIconInset: 16 * scale, spacing: 10 * scale, edgeInset: 10 * scale)
        }
        return LoomSwipeMetrics(scale: scale, shapeSize: CGSize(width: side, height: side), slotWidth: 60 * scale, titleWidth: 60 * scale, iconMaxSide: 40 * scale, cornerRadius: 25 * scale, expandedIconInset: 20 * scale, spacing: 10 * scale, edgeInset: 10 * scale)
    }

    func withTitleWidths(_ widths: [CGFloat]) -> LoomSwipeMetrics {
        guard let first = widths.first, let last = widths.last else { return self }
        var stride = shapeSize.width + spacing
        for i in 0 ..< widths.count - 1 { stride = max(stride, ceil((widths[i] + widths[i + 1]) / 2 + titleGap)) }
        var r = self
        r.spacing = stride - shapeSize.width
        r.edgeInset = max(edgeInset, ceil((max(first, last) - shapeSize.width) / 2 + titleGap / 2))
        return r
    }

    func withGroupTitleWidth(_ maxTitleWidth: CGFloat) -> LoomSwipeMetrics {
        if maxTitleWidth <= shapeSize.width - iconlessTitleExpandedHorizontalPadding { return self }
        let w = ceil(maxTitleWidth + iconlessTitleExpandedHorizontalPadding)
        var r = self
        r.slotWidth = w + (slotWidth - shapeSize.width)
        r.titleWidth = max(titleWidth, w - iconlessTitleExpandedHorizontalPadding)
        r.shapeSize = CGSize(width: w, height: shapeSize.height)
        return r
    }
}

struct LoomSwipeOption: Equatable {
    var id: String
    var title: String
    var icon: String
    var color: CGColor
    var iconColor: CGColor
    var textColor: CGColor
    var destructive: Bool
    var fill: Bool
    var closeOnUpdate = false
    var animationGroup: String? = nil

    var animationKey: String { animationGroup ?? id }

    static func list(_ v: Value?, theme: LoomTheme) -> [LoomSwipeOption] {
        (v?.asList ?? []).compactMap { item in
            guard case let .record(r) = item else { return nil }
            func color(_ key: String, _ d: String) -> CGColor { theme.color(r[key].flatMap { ColorRef($0) }, default: d) }
            let id = r["id"]?.text ?? ""
            return LoomSwipeOption(id: id, title: r["title"]?.text ?? id, icon: r["icon"]?.asString ?? "", color: color("color", "accent"), iconColor: color("iconColor", "white"), textColor: color("textColor", "secondary"), destructive: r["destructive"]?.isTruthy ?? false, fill: r["fill"]?.isTruthy ?? false, closeOnUpdate: r["closeOnUpdate"]?.isTruthy ?? false, animationGroup: r["animationGroup"]?.asString)
        }
    }
}

struct LoomSwipeOptionLists: Equatable {
    let leading: Value
    let trailing: Value

    init(_ record: LoomRecord) {
        leading = record["leading"] ?? .null
        trailing = record["trailing"] ?? .null
    }

    func options(direction: CGFloat, rightToLeft: Bool, theme: LoomTheme) -> [LoomSwipeOption] {
        let list = LoomSwipeOption.list((direction > 0) != rightToLeft ? leading : trailing, theme: theme)
        return rightToLeft ? list.reversed() : list
    }
}

final class LoomSwipeButton {
    let option: LoomSwipeOption
    let slot = CALayer()
    let background = CALayer()
    let highlight = CALayer()
    let iconClip = CALayer()
    let icon = CALayer()
    let title = CALayer()
    let image: CGImage?
    let animatedIcon: LoomRevealIcon?
    let titleSize: CGSize
    var displaysTitleInsidePill: Bool { image == nil && animatedIcon == nil }
    var highlighted = false
    private(set) var iconPlaying = false

    init(option: LoomSwipeOption, image: CGImage?, animatedIcon: LoomRevealIcon?, scale: CGFloat) {
        self.option = option
        self.image = image
        self.animatedIcon = animatedIcon
        let inside = image == nil && animatedIcon == nil
        let font = LoomFont.systemFont(ofSize: inside ? 13 : 11, weight: .medium)
        let (titleImage, size) = LoomSwipeButton.titleImage(option.title, font: font, color: inside ? option.iconColor : option.textColor, scale: scale)
        titleSize = size
        for l in [slot, background, highlight, iconClip, icon, title] {
            l.anchorPoint = .zero
            l.contentsScale = scale
            l.actions = LoomSwipeSession.noActions
            l.edgeAntialiasingMask = []
        }
        slot.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        slot.allowsGroupOpacity = true
        background.backgroundColor = option.color
        highlight.backgroundColor = LoomSwipeButton.dimmed(option.color)
        highlight.opacity = 0
        iconClip.masksToBounds = true
        if #available(macOS 10.15, *) {
            background.cornerCurve = .continuous
            highlight.cornerCurve = .continuous
            iconClip.cornerCurve = .continuous
        }
        icon.contents = image
        icon.contentsGravity = .resizeAspect
        if let animatedIcon { icon.addSublayer(animatedIcon.layer) }
        title.contents = titleImage
        title.contentsGravity = .resize
        slot.addSublayer(background)
        slot.addSublayer(highlight)
        iconClip.addSublayer(icon)
        slot.addSublayer(iconClip)
        slot.addSublayer(title)
    }

    var titleWidthForGroupPillSizing: CGFloat { titleSize.width + (displaysTitleInsidePill ? 8 * 0.8 : 0) }

    func updateIcon(scale: Double, opacity: Double) {
        setIconPlaying(Self.iconShouldPlay(scale: scale, opacity: opacity, playing: iconPlaying))
    }

    static func iconShouldPlay(scale: Double, opacity: Double, playing: Bool) -> Bool {
        min(scale, opacity) >= 0.1 || playing && scale > 0.01
    }

    func setIconPlaying(_ playing: Bool) {
        guard let animatedIcon, iconPlaying != playing else { return }
        iconPlaying = playing
        animatedIcon.setPlaying(playing)
    }

    static func dimmed(_ c: CGColor) -> CGColor {
        let color = (NSColor(cgColor: c) ?? .black).usingColorSpace(.deviceRGB) ?? .black
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return NSColor(hue: h, saturation: s, brightness: max(0, min(1, b * 0.9)), alpha: a).cgColor
    }

    static func titleImage(_ text: String, font: LoomFont, color: CGColor, scale: CGFloat) -> (CGImage?, CGSize) {
        let scale = max(1, scale)
        let line = LoomCoreTextBackend.line(text, font: font, ink: color)
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let pw = max(1, Int(ceil(width * scale))), ph = max(1, Int(ceil((ascent + descent) * scale)))
        let size = CGSize(width: CGFloat(pw) / scale, height: CGFloat(ph) / scale)
        guard let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: LoomBitmap.rowBytes(pw), space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return (nil, size) }
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(false)
        ctx.setShouldSmoothFonts(false)
        ctx.scaleBy(x: scale, y: scale)
        ctx.textPosition = CGPoint(x: 0, y: descent)
        CTLineDraw(line, ctx)
        return (ctx.makeImage(), size)
    }
}

struct LoomSwipeButtonFrame {
    var slot: CGRect
    var opacity: CGFloat
    var scale: CGFloat
    var background: CGRect
    var radius: CGFloat
    var icon: CGRect
    var title: CGRect
    var titleOpacity: CGFloat
}

struct LoomSwipeFrame {
    var offset: CGFloat
    var strip: CGRect
    var buttons: [LoomSwipeButtonFrame]
    var surfaceOpacity: CGFloat
}

final class LoomSwipeSession {
    static let noActions: [String: CAAction] = ["position": NSNull(), "bounds": NSNull(), "opacity": NSNull(), "sublayerTransform": NSNull(), "transform": NSNull(), "contents": NSNull(), "backgroundColor": NSNull(), "cornerRadius": NSNull(), "hidden": NSNull()]
    static let frameRate = 120.0
    static let continuationLead = 0.04

    weak var element: Element?
    weak var row: CALayer?
    let direction: CGFloat
    var optionLists: LoomSwipeOptionLists
    private(set) var options: [LoomSwipeOption]
    private(set) var buttons: [LoomSwipeButton]
    private(set) var metrics: LoomSwipeMetrics
    private let pills: Bool
    let container = CALayer()
    let containerFollowsRow: Bool
    let surfaceFollowsRow: Bool
    var surface: CALayer?
    var surfaceInset: CGFloat = 0
    let rowSize: CGSize
    let size: CGSize
    let scale: CGFloat
    var motion = LoomSwipeMotion()
    var time: CFTimeInterval
    var rest: (motion: LoomSwipeMotion, time: CFTimeInterval)?
    var generation = 0
    var tracking = false
    var lastTranslation: CGFloat = 0
    var samples: [(time: CFTimeInterval, translation: CGFloat)] = []
    var pressed: Int?
    var delivering = false
    var closingAfterOptionsUpdate = false
    var completion: (() -> Void)?
    var appliedOrigin: CGPoint = .zero
    weak var probeLayer: CALayer?
    var probeKey = ""
    var applied: [Comp?] = []
    var animated: [Bool] = []
    var targets: [Target] = []
    weak var view: LoomView?
    var timer: CFRunLoopTimer?
    var timerGeneration = 0
    var timerFire: CFTimeInterval = .infinity
    var idlePending = false
    var idleDeadline: CFTimeInterval = 0
    private struct NativePlacement {
        weak var view: NSView?
        var x: CGFloat
    }
    private var nativePlacements: [NativePlacement] = []
    private static let nativeAnimationKey = "loom.reveal.nativePosition"

    init(element: Element, row: CALayer, direction: CGFloat, optionLists: LoomSwipeOptionLists, options: [LoomSwipeOption], images: (String) -> CGImage?, animatedIcon: LoomRevealIconFactory?, pills: Bool, surface: (CGColor, CGFloat, CGFloat)?, scale: CGFloat, trailingInset: CGFloat) {
        self.element = element
        self.row = row
        containerFollowsRow = !row.masksToBounds
        surfaceFollowsRow = containerFollowsRow && !(row is FlatLayer) && row.contents == nil
        self.direction = direction
        self.optionLists = optionLists
        self.options = options
        self.pills = pills
        self.scale = max(1, scale)
        rowSize = row.bounds.size
        size = CGSize(width: max(0, rowSize.width - max(0, trailingInset)), height: rowSize.height)
        time = CACurrentMediaTime()
        (buttons, metrics) = Self.makeButtons(options, height: size.height, scale: self.scale, pills: pills, images: images, animatedIcon: animatedIcon)
        container.anchorPoint = .zero
        container.masksToBounds = true
        container.edgeAntialiasingMask = []
        container.actions = LoomSwipeSession.noActions
        container.zPosition = 2
        if let (color, radius, inset) = surface {
            let l = CALayer()
            l.actions = LoomSwipeSession.noActions
            l.anchorPoint = .zero
            l.zPosition = surfaceFollowsRow ? -2 : 0
            if #available(macOS 10.15, *) { l.cornerCurve = .continuous }
            l.backgroundColor = color
            l.cornerRadius = radius
            l.opacity = 0
            surfaceInset = inset
            self.surface = l
        }
        installButtons()
    }

    private static func makeButtons(_ options: [LoomSwipeOption], height: CGFloat, scale: CGFloat, pills: Bool, images: (String) -> CGImage?, animatedIcon: LoomRevealIconFactory?) -> ([LoomSwipeButton], LoomSwipeMetrics) {
        let titleFont = LoomFont.systemFont(ofSize: 11, weight: .medium)
        let visualMetrics = LoomSwipeMetrics.metrics(for: height, hasVisualIcons: true, scale: 0.8, titleFont: titleFont)
        let buttons = options.map { option in
            LoomSwipeButton(option: option, image: option.icon.isEmpty ? nil : images(option.icon),
                            animatedIcon: animatedIcon?(option.id, option.color, visualMetrics.iconMaxSide, scale), scale: scale)
        }
        let hasIcons = buttons.contains { !$0.displaysTitleInsidePill }
        let base = hasIcons ? visualMetrics : LoomSwipeMetrics.metrics(for: height, hasVisualIcons: false, scale: 0.8, titleFont: titleFont)
        let metrics = hasIcons && !pills
            ? base.withTitleWidths(buttons.map(\.titleSize.width))
            : base.withGroupTitleWidth(buttons.reduce(0) { max($0, $1.titleWidthForGroupPillSizing) })
        return (buttons, metrics)
    }

    private func installButtons() {
        let order = direction > 0 ? Array(buttons.reversed()) : buttons
        for button in order { container.addSublayer(button.slot) }
        motion.configure(LoomSwipeParameters(width: Double(size.width), buttonWidth: Double(metrics.shapeSize.width), spacing: Double(metrics.spacing), edgeInset: Double(metrics.edgeInset), sideInset: 0, count: options.count, isDestructive: primary?.destructive ?? false, displayScale: Double(self.scale)))
    }

    func matchesOptionStructure(_ updated: [LoomSwipeOption]) -> Bool {
        options.map(\.animationKey) == updated.map(\.animationKey) && options.map(\.destructive) == updated.map(\.destructive)
    }

    func replaceOptions(_ updated: [LoomSwipeOption], images: (String) -> CGImage?, animatedIcon: LoomRevealIconFactory?, animated shouldAnimate: Bool) {
        dropAnimations()
        for button in buttons {
            button.setIconPlaying(false)
            button.slot.removeFromSuperlayer()
        }
        pressed = nil
        targets.removeAll()
        applied.removeAll()
        animated.removeAll()
        options = updated
        (buttons, metrics) = Self.makeButtons(updated, height: size.height, scale: scale, pills: pills, images: images, animatedIcon: animatedIcon)
        installButtons()
        if motion.state == .open || motion.state == .settling(open: true) {
            motion.settle(to: motion.parameters.openDistance, velocity: motion.body.velocity, animated: shouldAnimate)
        }
        applyCurrent()
    }

    var primary: LoomSwipeOption? { direction > 0 ? options.first : options.last }

    func catchUp(to now: CFTimeInterval) {
        var t = time
        if let r = rest, now >= r.time {
            motion = r.motion
            t = r.time
        }
        let step = 1 / LoomSwipeSession.frameRate
        while now - t > 0.000001, !motion.isAtRest {
            let dt = min(step, now - t)
            motion.advance(by: dt)
            t += dt
        }
        time = now
        rest = nil
    }

    func header(_ m: LoomSwipeMotion) -> (offset: CGFloat, strip: CGRect, distance: CGFloat, surfaceOpacity: CGFloat) {
        let s = scale
        let value = (CGFloat(m.body.value) * s).rounded() / s
        let distance = max(0, value)
        let strip = direction > 0 ? CGRect(x: 0, y: 0, width: distance, height: size.height) : CGRect(x: size.width - distance, y: 0, width: distance, height: size.height)
        return (direction * value, strip, distance, CGFloat(min(1, max(0, m.surfaceOpacity.value))))
    }

    func buttonFrame(_ m: LoomSwipeMotion, _ index: Int, distance: CGFloat) -> LoomSwipeButtonFrame {
        let s = scale
        let isLeft = direction > 0
        let order = isLeft ? index : buttons.count - 1 - index
        guard order < m.parameters.count, order < m.scales.count else {
            return LoomSwipeButtonFrame(slot: .zero, opacity: 0, scale: 0, background: .zero, radius: 0, icon: .zero, title: .zero, titleOpacity: 0)
        }
        let g = LoomSwipeGeometry.at(order, reveal: m.body.value, expansion: m.expansion.value, parameters: m.parameters)
        let isPrimary = order == 0
        let stretched = isPrimary && g.width > Double(metrics.shapeSize.width) + 0.001
        let center = isLeft ? CGFloat(g.center) : distance - CGFloat(g.center)
        let viewWidth = ((stretched ? CGFloat(g.width) : metrics.slotWidth) * s).rounded() / s
        let slot = CGRect(x: ((center - viewWidth / 2) * s).rounded() / s, y: 0, width: viewWidth, height: size.height)
        let expanded = isPrimary ? CGFloat(min(1, max(0, m.expansion.value))) : 0
        return layout(buttons[index], slot: slot, isLeft: isLeft, isPrimary: isPrimary, expanded: expanded, stretched: stretched, scale: CGFloat(m.scales[order].value), opacity: CGFloat(m.opacities[order].value))
    }

    func frame(_ m: LoomSwipeMotion) -> LoomSwipeFrame {
        let h = header(m)
        return LoomSwipeFrame(offset: h.offset, strip: h.strip, buttons: buttons.indices.map { buttonFrame(m, $0, distance: h.distance) }, surfaceOpacity: h.surfaceOpacity)
    }

    private func floorPx(_ v: CGFloat) -> CGFloat { floor(v * scale) / scale }

    private func layout(_ b: LoomSwipeButton, slot: CGRect, isLeft: Bool, isPrimary: Bool, expanded: CGFloat, stretched: Bool, scale motionScale: CGFloat, opacity motionOpacity: CGFloat) -> LoomSwipeButtonFrame {
        let bounds = CGRect(origin: .zero, size: slot.size)
        let m = metrics
        let pill = m.shapeSize
        let titleSize = b.titleSize
        let shapeY = b.displaysTitleInsidePill ? floorPx((bounds.height - pill.height) / 2) : floorPx((bounds.height - (pill.height + m.titleSpacing + titleSize.height)) / 2)
        let shapeX = stretched ? (isLeft ? 0 : bounds.width - pill.width) : floorPx((m.slotWidth - pill.width) / 2)
        let shape = CGRect(x: shapeX, y: shapeY, width: pill.width, height: pill.height)
        let background = stretched ? CGRect(x: 0, y: shapeY, width: bounds.width, height: pill.height) : shape
        let contentScale = max(0.0001, motionScale)
        let contentOpacity = max(0, min(1, motionOpacity))
        let centered = isPrimary ? background.midX : shape.midX
        var iconX = centered
        if isPrimary && expanded > 0 {
            let target = isLeft ? background.maxX - m.cornerRadius : background.minX + m.cornerRadius
            iconX = centered + (target - centered) * expanded
        }
        var icon = CGRect.zero
        if let animation = b.animatedIcon {
            icon = CGRect(x: floorPx(iconX - animation.size.width / 2),
                          y: floorPx(background.midY - animation.size.height / 2) + animation.verticalOffset,
                          width: animation.size.width, height: animation.size.height).offsetBy(dx: -background.minX, dy: -background.minY)
        } else if let image = b.image {
            var fitted = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
            let maxSide = max(fitted.width, fitted.height)
            if maxSide > m.iconMaxSide {
                let k = m.iconMaxSide / maxSide
                fitted = CGSize(width: floorPx(fitted.width * k), height: floorPx(fitted.height * k))
            }
            icon = CGRect(x: floorPx(iconX - fitted.width / 2), y: floorPx(background.midY - fitted.height / 2), width: fitted.width, height: fitted.height).offsetBy(dx: -background.minX, dy: -background.minY)
        }
        let titleOpacity: CGFloat = isPrimary && !b.displaysTitleInsidePill ? 1 - expanded : 1
        let title: CGRect
        if b.displaysTitleInsidePill {
            var titleX = background.midX
            if isPrimary && expanded > 0 {
                let inset = max(m.expandedIconInset, titleSize.width / 2 + m.iconlessTitleExpandedHorizontalPadding)
                let target = isLeft ? background.maxX - inset : background.minX + inset
                titleX = background.midX + (target - background.midX) * expanded
            }
            title = CGRect(x: floorPx(titleX - titleSize.width / 2), y: floorPx(background.midY - titleSize.height / 2), width: titleSize.width, height: titleSize.height)
        } else {
            title = CGRect(x: floorPx(iconX - titleSize.width / 2), y: floorPx(shape.maxY + m.titleSpacing), width: titleSize.width, height: titleSize.height)
        }
        return LoomSwipeButtonFrame(slot: slot, opacity: contentOpacity, scale: contentScale, background: background, radius: m.cornerRadius, icon: icon, title: title, titleOpacity: titleOpacity)
    }

    enum Kind { case point, size, number, translation, scale }

    struct Comp: Equatable {
        var kind: Kind
        var a: CGFloat
        var b: CGFloat = 0
        var c: CGFloat = 0

        var object: NSObject {
            switch kind {
            case .point: return NSValue(point: CGPoint(x: a, y: b))
            case .size: return NSValue(rect: CGRect(x: 0, y: 0, width: a, height: b))
            case .number: return NSNumber(value: Float(a))
            case .translation: return NSValue(caTransform3D: CATransform3DMakeTranslation(a, 0, 0))
            case .scale: return NSNumber(value: Double(a))
            }
        }
    }

    func emit(_ f: LoomSwipeFrame, rowOrigin: CGPoint, _ put: (CALayer, String, Comp) -> Void) {
        emit(offset: f.offset, strip: f.strip, surfaceOpacity: f.surfaceOpacity, rowOrigin: rowOrigin, button: { f.buttons[$0] }, put)
    }

    func emit(_ m: LoomSwipeMotion, rowOrigin: CGPoint, _ put: (CALayer, String, Comp) -> Void) {
        let h = header(m)
        emit(offset: h.offset, strip: h.strip, surfaceOpacity: h.surfaceOpacity, rowOrigin: rowOrigin, button: { buttonFrame(m, $0, distance: h.distance) }, put)
    }

    func emit(offset: CGFloat, strip: CGRect, surfaceOpacity: CGFloat, rowOrigin: CGPoint, button: (Int) -> LoomSwipeButtonFrame, _ put: (CALayer, String, Comp) -> Void) {
        if let row = row { put(row, "transform", Comp(kind: .translation, a: offset)) }
        let stripOrigin = containerFollowsRow
            ? CGPoint(x: strip.minX - offset, y: strip.minY)
            : CGPoint(x: rowOrigin.x + strip.minX, y: rowOrigin.y + strip.minY)
        put(container, "position", Comp(kind: .point, a: stripOrigin.x, b: stripOrigin.y))
        put(container, "bounds", Comp(kind: .size, a: strip.width, b: strip.height))
        if let s = surface {
            put(s, "opacity", Comp(kind: .number, a: surfaceOpacity))
            if !surfaceFollowsRow { put(s, "transform", Comp(kind: .translation, a: offset)) }
        }
        for i in buttons.indices {
            let b = buttons[i], g = button(i)
            put(b.slot, "position", Comp(kind: .point, a: g.slot.midX, b: g.slot.midY))
            put(b.slot, "bounds", Comp(kind: .size, a: g.slot.width, b: g.slot.height))
            put(b.slot, "opacity", Comp(kind: .number, a: g.opacity))
            put(b.slot, "sublayerTransform.scale", Comp(kind: .scale, a: g.scale >= 0.999 ? 1 : g.scale))
            put(b.background, "position", Comp(kind: .point, a: g.background.minX, b: g.background.minY))
            put(b.background, "bounds", Comp(kind: .size, a: g.background.width, b: g.background.height))
            put(b.background, "cornerRadius", Comp(kind: .number, a: g.radius))
            put(b.icon, "position", Comp(kind: .point, a: g.icon.minX, b: g.icon.minY))
            put(b.icon, "bounds", Comp(kind: .size, a: g.icon.width, b: g.icon.height))
            put(b.title, "position", Comp(kind: .point, a: g.title.minX, b: g.title.minY))
            put(b.title, "bounds", Comp(kind: .size, a: g.title.width, b: g.title.height))
            put(b.title, "opacity", Comp(kind: .number, a: g.titleOpacity))
        }
    }

    var rowOrigin: CGPoint {
        guard let row = row else { return .zero }
        return CGPoint(x: row.position.x - row.anchorPoint.x * row.bounds.width, y: row.position.y - row.anchorPoint.y * row.bounds.height)
    }

    func attach() {
        guard let row = row, let parent = row.superlayer else { return }
        if containerFollowsRow {
            if container.superlayer !== row { row.addSublayer(container) }
        } else if container.superlayer !== parent {
            parent.insertSublayer(container, above: row)
        }
        if let s = surface {
            if surfaceFollowsRow {
                if s.superlayer !== row { row.insertSublayer(s, at: 0) }
            } else if s.superlayer !== parent {
                parent.insertSublayer(s, below: row)
            }
            let origin: CGPoint = surfaceFollowsRow ? .zero : rowOrigin
            s.bounds = CGRect(x: 0, y: 0, width: max(0, size.width - 2 * surfaceInset), height: max(0, size.height - 2 * surfaceInset))
            s.position = CGPoint(x: origin.x + surfaceInset, y: origin.y + surfaceInset)
        }
    }

    func detach() {
        for button in buttons { button.setIconPlaying(false) }
        container.removeFromSuperlayer()
        surface?.removeFromSuperlayer()
        placeNativeViews(offset: 0)
        nativePlacements.removeAll()
        if let row = row {
            row.removeAnimation(forKey: "loom.reveal.transform")
            row.transform = CATransform3DIdentity
        }
    }

    func syncNativeViews(_ views: [NSView]) -> Bool {
        let changed = nativePlacements.count != views.count || zip(nativePlacements, views).contains { $0.view !== $1 }
        if changed {
            for placement in nativePlacements where !views.contains(where: { $0 === placement.view }) {
                placement.view?.layer?.removeAnimation(forKey: Self.nativeAnimationKey)
            }
        }
        let offset = row?.transform.m41 ?? 0
        nativePlacements = views.map { NativePlacement(view: $0, x: $0.frame.minX - offset) }
        return changed
    }

    private func placeNativeViews(offset: CGFloat, animation: CAKeyframeAnimation? = nil) {
        for placement in nativePlacements {
            guard let view = placement.view, view.superview != nil else { continue }
            let origin = CGPoint(x: placement.x + offset, y: view.frame.minY)
            if view.frame.origin != origin { view.setFrameOrigin(origin) }
            if let animation, let layer = view.layer {
                layer.add(animation, forKey: Self.nativeAnimationKey)
            } else {
                view.layer?.removeAnimation(forKey: Self.nativeAnimationKey)
            }
        }
    }

    static func tolerance(_ kind: Kind) -> CGFloat {
        switch kind {
        case .point, .size, .translation: return 0.02
        case .number: return 0.001
        case .scale: return 0.0001
        }
    }

    struct Track {
        var tolerance: CGFloat = 0
        var count = 0
        var anchor = 0
        var constant = true
        var scalar = true
        var first = Comp(kind: .number, a: 0)
        var a = Comp(kind: .number, a: 0)
        var last = Comp(kind: .number, a: 0)
        var lo = Comp(kind: .number, a: -.infinity, b: -.infinity, c: -.infinity)
        var hi = Comp(kind: .number, a: .infinity, b: .infinity, c: .infinity)
        var kept: [(Int, Comp)] = []

        mutating func reset() {
            lo.a = -.infinity; lo.b = -.infinity; lo.c = -.infinity
            hi.a = .infinity; hi.b = .infinity; hi.c = .infinity
        }

        mutating func feed(_ v: Comp) {
            let j = count
            count += 1
            if j == 0 {
                tolerance = LoomSwipeSession.tolerance(v.kind)
                first = v
                a = v
                last = v
                return
            }
            if constant {
                if v == first {
                    last = v
                    return
                }
                constant = false
            }
            if scalar && (v.b != first.b || v.c != first.c) { scalar = false }
            let k = j - 1
            if k > anchor {
                let d = CGFloat(k - anchor), t = tolerance
                lo.a = max(lo.a, (last.a - t - a.a) / d); hi.a = min(hi.a, (last.a + t - a.a) / d)
                lo.b = max(lo.b, (last.b - t - a.b) / d); hi.b = min(hi.b, (last.b + t - a.b) / d)
                lo.c = max(lo.c, (last.c - t - a.c) / d); hi.c = min(hi.c, (last.c + t - a.c) / d)
            }
            let d = CGFloat(j - anchor)
            let sa = (v.a - a.a) / d, sb = (v.b - a.b) / d, sc = (v.c - a.c) / d
            if !(sa >= lo.a && sa <= hi.a && sb >= lo.b && sb <= hi.b && sc >= lo.c && sc <= hi.c) {
                anchor = k
                a = last
                kept.append((k, last))
                reset()
            }
            last = v
        }

        var animates: Bool { !constant && count > 1 }

        func keyPath(_ key: String) -> String {
            guard scalar else { return key }
            switch first.kind {
            case .point: return key + ".x"
            case .size: return "bounds.size.width"
            case .translation: return "transform.translation.x"
            case .number, .scale: return key
            }
        }

        func value(_ c: Comp) -> NSObject {
            scalar && c.kind != .number ? NSNumber(value: Double(c.a)) : c.object
        }

        func values(relativeTo origin: CGFloat? = nil) -> NSArray {
            func valueForTrack(_ component: Comp) -> NSObject {
                if let origin { return NSNumber(value: Double(component.a - origin)) }
                return value(component)
            }
            let values = NSMutableArray(capacity: kept.count + 2)
            values.add(valueForTrack(first))
            for (_, c) in kept { values.add(valueForTrack(c)) }
            values.add(valueForTrack(last))
            return values
        }

        func times(duration: Int, cache: inout [[Int]: NSArray]) -> NSArray {
            var indices = [Int]()
            indices.reserveCapacity(kept.count + 1)
            for (i, _) in kept { indices.append(i) }
            indices.append(count - 1)
            if let t = cache[indices] { return t }
            let n = Double(max(1, duration))
            let times = NSMutableArray(capacity: indices.count + 1)
            times.add(NSNumber(value: 0.0))
            for i in indices { times.add(NSNumber(value: Double(i) / n)) }
            cache[indices] = times
            return times
        }
    }

    struct Target {
        let layer: CALayer
        let aliases: [CALayer]
        let key: String
        let animationKey: String

        func set(_ c: Comp) {
            Target.set(layer, key, c)
            for l in aliases { Target.set(l, key, c) }
        }

        static func set(_ l: CALayer, _ key: String, _ c: Comp) {
            switch c.kind {
            case .point: l.position = CGPoint(x: c.a, y: c.b)
            case .size: l.bounds = CGRect(x: 0, y: 0, width: c.a, height: c.b)
            case .translation: l.transform = CATransform3DMakeTranslation(c.a, 0, 0)
            case .scale: l.setValue(c.object, forKeyPath: key)
            case .number:
                if key == "opacity" { l.opacity = Float(c.a) } else if key == "cornerRadius" { l.cornerRadius = c.a } else { l.setValue(c.object, forKeyPath: key) }
            }
        }

        func add(_ a: CAAnimation) {
            layer.add(a, forKey: animationKey)
            for l in aliases { l.add(a, forKey: animationKey) }
        }

        func remove() {
            layer.removeAnimation(forKey: animationKey)
            for l in aliases { l.removeAnimation(forKey: animationKey) }
        }
    }

    struct Simulation {
        var motion: LoomSwipeMotion
        var steps: Int
        var tracks: ContiguousArray<Track>
        var iconChanges: [IconChange]
    }

    struct IconChange {
        let step: Int
        let index: Int
        let playing: Bool
    }

    func simulate(_ initial: LoomSwipeMotion, origin: CGPoint, horizon: Int) -> Simulation {
        var m = initial
        var tracks: ContiguousArray<Track> = []
        tracks.reserveCapacity(targets.count)
        var steps = 0
        emit(m, rowOrigin: origin) { _, _, value in
            var t = Track()
            t.feed(value)
            tracks.append(t)
        }
        let step = 1 / LoomSwipeSession.frameRate
        let count = tracks.count
        let animatedIcons = buttons.indices.filter { buttons[$0].animatedIcon != nil }
        var playing = buttons.map(\.iconPlaying)
        var iconChanges: [IconChange] = []

        func advance(_ didAdvance: (LoomSwipeMotion) -> Void) {
            while !m.isAtRest && steps < horizon {
                m.advance(by: step)
                steps += 1
                didAdvance(m)
                for index in animatedIcons {
                    let order = direction > 0 ? index : buttons.count - 1 - index
                    let next = LoomSwipeButton.iconShouldPlay(scale: m.scales[order].value, opacity: m.opacities[order].value, playing: playing[index])
                    if next != playing[index] {
                        playing[index] = next
                        iconChanges.append(IconChange(step: steps, index: index, playing: next))
                    }
                }
            }
        }

        if #available(macOS 10.14.4, *) {
            var buffer = tracks.mutableSpan
            advance { motion in
                var i = 0
                emit(motion, rowOrigin: origin) { _, _, value in
                    if i < count { buffer[i].feed(value) }
                    i += 1
                }
            }
        } else {
            advance { motion in
                var i = 0
                emit(motion, rowOrigin: origin) { _, _, value in
                    if i < count { tracks[i].feed(value) }
                    i += 1
                }
            }
        }
        return Simulation(motion: m, steps: steps, tracks: tracks, iconChanges: iconChanges)
    }

    func render(now: CFTimeInterval) {
        updateIcons(motion)
        generation += 1
        rest = nil
        idlePending = false
        if motion.isAtRest {
            renderNow(now)
            return
        }
        if motion.state == .dragging {
            applyCurrent()
            awaitIdle(now)
            return
        }
        let generation = self.generation
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { [weak self] in
            guard let self = self, self.generation == generation else { return }
            self.renderNow(now)
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    private func updateIcons(_ motion: LoomSwipeMotion) {
        for i in buttons.indices where buttons[i].animatedIcon != nil {
            let order = direction > 0 ? i : buttons.count - 1 - i
            buttons[i].updateIcon(scale: motion.scales[order].value, opacity: motion.opacities[order].value)
        }
    }

    func settled(_ remaining: Double) {
        idlePending = false
        guard remaining > 0 else {
            guard let view = view else { return }
            catchUp(to: max(CACurrentMediaTime(), time))
            view.restReveal(self)
            return
        }
        timerGeneration = generation
        arm(in: remaining)
    }

    func awaitIdle(_ now: CFTimeInterval) {
        var interval = 1 / 60.0
        if samples.count >= 2 { interval = samples[samples.count - 1].time - samples[samples.count - 2].time }
        idleDeadline = now + min(1 / 30, max(1.5 / LoomSwipeSession.frameRate, 1.5 * interval))
        idlePending = true
        let current = CACurrentMediaTime()
        if timerFire > current, timerFire <= idleDeadline { return }
        arm(in: max(0, idleDeadline - current))
    }

    func arm(in remaining: Double) {
        timerFire = CACurrentMediaTime() + remaining
        let fire = CFAbsoluteTimeGetCurrent() + remaining
        if let t = timer {
            CFRunLoopTimerSetNextFireDate(t, fire)
            return
        }
        let t = CFRunLoopTimerCreateWithHandler(nil, fire, 1_000_000, 0, 0) { [weak self] _ in self?.timerFired() }
        CFRunLoopAddTimer(CFRunLoopGetMain(), t, .commonModes)
        timer = t
    }

    func timerFired() {
        timer.map { CFRunLoopTimerSetNextFireDate($0, CFAbsoluteTimeGetCurrent() + 1_000_000) }
        timerFire = .infinity
        if idlePending {
            guard motion.state == .dragging, let view = view, view.isLiveReveal(self) else {
                idlePending = false
                return
            }
            let remaining = idleDeadline - CACurrentMediaTime()
            if remaining > 0.0005 {
                arm(in: remaining)
                return
            }
            idlePending = false
            renderNow(time)
            return
        }
        guard timerGeneration == generation, let view = view, view.isLiveReveal(self) else { return }
        catchUp(to: max(CACurrentMediaTime(), time))
        view.restReveal(self)
    }

    func invalidateTimer() {
        if let t = timer { CFRunLoopTimerInvalidate(t) }
        timer = nil
        timerFire = .infinity
        idlePending = false
    }

    deinit {
        invalidateTimer()
    }

    func applyCurrent() {
        guard row != nil else { return }
        attach()
        let origin = rowOrigin
        appliedOrigin = origin
        prepareTargets(origin)
        var i = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        emit(motion, rowOrigin: origin) { _, _, value in
            if i < targets.count {
                if animated[i] {
                    targets[i].remove()
                    animated[i] = false
                    targets[i].set(value)
                    applied[i] = value
                } else if applied[i] != value || i == 0 && targets[i].layer.transform.m41 != value.a {
                    targets[i].set(value)
                    applied[i] = value
                }
            }
            i += 1
        }
        placeNativeViews(offset: header(motion).offset)
        CATransaction.commit()
        probeLayer = nil
    }

    func prepareTargets(_ origin: CGPoint) {
        guard targets.isEmpty else { return }
        do {
            let shared = Dictionary(uniqueKeysWithValues: buttons.map { (ObjectIdentifier($0.background), [$0.highlight, $0.iconClip]) })
            emit(motion, rowOrigin: origin) { layer, key, _ in targets.append(Target(layer: layer, aliases: shared[ObjectIdentifier(layer)] ?? [], key: key, animationKey: "loom.reveal." + key)) }
            applied = Array(repeating: nil, count: targets.count)
            animated = Array(repeating: false, count: targets.count)
        }
    }

    func dropAnimations() {
        guard animated.contains(true) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for i in animated.indices where animated[i] {
            targets[i].remove()
            animated[i] = false
        }
        placeNativeViews(offset: header(motion).offset)
        CATransaction.commit()
        probeLayer = nil
    }

    func renderNow(_ now: CFTimeInterval) {
        guard row != nil else { return }
        attach()
        let origin = rowOrigin
        appliedOrigin = origin
        prepareTargets(origin)
        let sim = simulate(motion, origin: origin, horizon: 600)
        let generation = self.generation
        for change in sim.iconChanges {
            let delay = now + Double(change.step) / Self.frameRate - CACurrentMediaTime()
            if delay <= 0 {
                buttons[change.index].setIconPlaying(change.playing)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, self.generation == generation else { return }
                    self.buttons[change.index].setIconPlaying(change.playing)
                }
            }
        }
        let duration = Double(sim.steps) / LoomSwipeSession.frameRate
        rest = (sim.motion, now + duration)
        probeLayer = nil
        let start = sim.steps > 0 ? container.convertTime(now, from: nil) : 0
        var timesCache: [[Int]: NSArray] = [:]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for i in 0..<min(sim.tracks.count, targets.count) {
            let t = targets[i]
            let track = sim.tracks[i]
            let final = track.last
            if track.animates {
                if applied[i] != final || i == 0 && t.layer.transform.m41 != final.a { t.set(final) }
                applied[i] = final
                animated[i] = true
                let a = CAKeyframeAnimation(keyPath: track.keyPath(t.key))
                a.setValue(track.values(), forKey: "values")
                a.setValue(track.times(duration: sim.steps, cache: &timesCache), forKey: "keyTimes")
                a.duration = duration
                a.beginTime = start
                a.calculationMode = .linear
                t.add(a)
                if probeLayer == nil {
                    probeLayer = t.layer
                    probeKey = t.animationKey
                }
            } else {
                let wasAnimated = animated[i]
                if wasAnimated {
                    t.remove()
                    animated[i] = false
                }
                if wasAnimated || applied[i] != final || i == 0 && t.layer.transform.m41 != final.a {
                    t.set(final)
                    applied[i] = final
                }
            }
        }
        if !nativePlacements.isEmpty, let translation = sim.tracks.first {
            let offset = translation.last.a
            let animation: CAKeyframeAnimation?
            if translation.animates {
                let motion = CAKeyframeAnimation(keyPath: "position.x")
                motion.setValue(translation.values(relativeTo: offset), forKey: "values")
                motion.setValue(translation.times(duration: sim.steps, cache: &timesCache), forKey: "keyTimes")
                motion.isAdditive = true
                motion.duration = duration
                motion.beginTime = start
                motion.calculationMode = .linear
                animation = motion
            } else {
                animation = nil
            }
            placeNativeViews(offset: offset, animation: animation)
        }
        CATransaction.commit()
        if sim.steps == 0 {
            settled(0)
            return
        }
        settled(max(0, now + duration - (sim.motion.isAtRest ? 0 : LoomSwipeSession.continuationLead) - CACurrentMediaTime()))
    }
}

extension LoomView {
    func revealElement(at p: CGPoint) -> Element? {
        hit(runtime.root, p, { element in
            guard !element.style.disabled, element.style.onReveal != nil, case let .record(options) = element.style.reveal else { return false }
            if options["drag"]?.isTruthy == true {
                return (options["leading"]?.isTruthy == true || options["trailing"]?.isTruthy == true) && revealEdgeClaims(element, options, at: p) && !overflowingStrip(at: p)
            }
            return (options["leading"]?.asList?.isEmpty == false || options["trailing"]?.asList?.isEmpty == false) && revealEdgeClaims(element, options, at: p)
        })?.0
    }

    func overflowingStrip(at p: CGPoint) -> Bool {
        deepestElement(at: p) { $0.kind == .hscroll && !$0.style.pager && $0.contentSize.width > $0.frame.width + 1 } != nil
    }

    static func isSwipeDrag(_ e: Element) -> Bool {
        guard case let .record(options) = e.style.reveal else { return false }
        return options["drag"]?.isTruthy == true
    }

    private func beginSwipeDrag(_ e: Element, direction: CGFloat) -> Bool {
        guard case let .record(options) = e.style.reveal, !e.style.disabled, e.style.onReveal != nil else { return false }
        let side = (direction > 0) != e.rightToLeft ? "leading" : "trailing"
        guard options[side]?.isTruthy == true else { return false }
        if let s = revealSession {
            revealSession = nil
            closeOther(s, CACurrentMediaTime())
        }
        if swipeDrag != nil { finishSwipeDrag(cancelled: true) }
        let session = LoomSwipeDragSession(element: e, width: rect(of: e).width)
        swipeDrag = session
        session.samples = [(revealSampleClock(), 0)]
        emitSwipeDrag(session, phase: "began", translation: 0, velocity: 0)
        return true
    }

    private func swipeDragVelocity(_ s: LoomSwipeDragSession, _ now: CFTimeInterval) -> CGFloat {
        guard let first = s.samples.first, let last = s.samples.last, now - last.time <= 0.1 else { return 0 }
        let dt = last.time - first.time
        guard dt > 0.008 else { return 0 }
        return (last.translation - first.translation) / CGFloat(dt)
    }

    private func updateSwipeDrag(_ s: LoomSwipeDragSession, translation: CGFloat, velocity: CGFloat?) {
        let now = revealSampleClock()
        s.samples.append((now, translation))
        s.samples.removeAll { now - $0.time > 0.1 }
        emitSwipeDrag(s, phase: "changed", translation: translation, velocity: velocity ?? swipeDragVelocity(s, now))
    }

    func finishSwipeDrag(translation: CGFloat? = nil, velocity: CGFloat? = nil, cancelled: Bool) {
        guard let s = swipeDrag else { return }
        swipeDrag = nil
        let now = revealSampleClock()
        let v = velocity ?? swipeDragVelocity(s, now)
        emitSwipeDrag(s, phase: cancelled ? "cancelled" : "ended", translation: translation ?? s.samples.last?.translation ?? 0, velocity: v)
    }

    private func emitSwipeDrag(_ s: LoomSwipeDragSession, phase: String, translation: CGFloat, velocity: CGFloat) {
        guard let e = s.element, let action = e.style.onReveal else { return }
        let sign: CGFloat = e.rightToLeft ? -1 : 1
        let record: Value = .record(LoomRecord([
            "phase": .string(phase),
            "progress": .double(s.progress(translation * sign)),
            "translation": .double(Double(translation * sign)),
            "velocity": .double(Double(velocity * sign)),
        ]))
        runtime.perform(action: action, on: e, arguments: [record])
    }

    func revealEdgeClaims(_ row: Element, _ options: LoomRecord, at p: CGPoint) -> Bool {
        guard let zone = options["edge"]?.asDouble, zone > 0 else { return true }
        let rect = rect(of: row)
        let x = p.x - rect.minX
        return x <= zone || x >= rect.width - zone
    }

    func revealEdgeBlocksPaging(_ row: Element, at p: CGPoint) -> Bool {
        guard case let .record(options) = row.style.reveal else { return false }
        return revealEdgeClaims(row, options, at: p)
    }

    public var isRevealActive: Bool { revealSession != nil }

    public var isRevealOpen: Bool { revealSession?.motion.wantsOpen ?? false }

    public var isTrackingReveal: Bool { revealSession?.tracking == true }

    @discardableResult public func beginReveal(at p: CGPoint, direction: CGFloat) -> Bool {
        guard let e = revealElement(at: p) else { return false }
        return beginReveal(e, direction: direction)
    }

    @discardableResult func beginReveal(_ e: Element, direction: CGFloat) -> Bool {
        if LoomView.isSwipeDrag(e) { return beginSwipeDrag(e, direction: direction) }
        let now = CACurrentMediaTime()
        let row = e.renderObject as? CALayer
        if let s = revealSession, s.element !== e || s.row !== row {
            revealSession = nil
            closeOther(s, now)
        }
        if revealSession == nil, let i = closingReveals.firstIndex(where: { $0.element === e && $0.row === row }) {
            revealSession = closingReveals.remove(at: i)
        }
        if let s = revealSession {
            guard s.motion.state != .filling, !s.delivering, !s.closingAfterOptionsUpdate else { return false }
            s.catchUp(to: now)
            let moving = abs(s.motion.body.value) >= 0.1 || abs(s.motion.body.velocity) >= 5
            if !moving && (direction > 0 ? 1 : -1) != s.direction {
                finishReveal(s)
            }
        }
        if revealSession == nil {
            guard let row = e.renderObject as? CALayer, row.superlayer != nil else { return false }
            guard case let .record(rec) = e.style.reveal else { return false }
            let lists = LoomSwipeOptionLists(rec)
            let r = lists.options(direction: direction, rightToLeft: e.rightToLeft, theme: theme)
            guard !r.isEmpty else { return false }
            let theme = self.theme
            let surface = rec["surface"].flatMap { ColorRef($0) }.flatMap { theme.colorOrNil($0) }.map { ($0, CGFloat(rec["surfaceRadius"]?.asDouble ?? 14), CGFloat(rec["surfaceInset"]?.asDouble ?? 3)) }
            let session = LoomSwipeSession(element: e, row: row, direction: direction > 0 ? 1 : -1, optionLists: lists, options: r, images: { theme.images?($0) }, animatedIcon: makeRevealIcon, pills: rec["style"]?.asString == "pills", surface: surface, scale: window?.loomRasterScale ?? 2, trailingInset: CGFloat(rec["trailingInset"]?.asDouble ?? 0))
            _ = session.syncNativeViews(revealNativeViews(in: e))
            revealSession = session
        }
        guard let s = revealSession else { return false }
        s.completion = nil
        s.tracking = true
        s.motion.begin(highlightAlpha: 0)
        s.samples = []
        s.lastTranslation = 0
        updateReveal(translation: 0)
        return true
    }

    public func updateReveal(translation: CGFloat, velocity: CGFloat? = nil) {
        if let d = swipeDrag {
            updateSwipeDrag(d, translation: translation, velocity: velocity)
            return
        }
        guard let s = revealSession, s.motion.state == .dragging else { return }
        let now = CACurrentMediaTime()
        s.catchUp(to: now)
        s.lastTranslation = translation
        let sampled = revealSampleClock()
        s.samples.append((sampled, translation))
        s.samples.removeAll { sampled - $0.time > 0.1 }
        let v = velocity ?? revealVelocity(s, sampled)
        let wasArmed = s.motion.isArmed
        s.motion.change(translation: Double(translation * s.direction), velocity: Double(v * s.direction), distanceFromCommitEdge: .greatestFiniteMagnitude, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        if wasArmed != s.motion.isArmed { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        settleReveal(s, now)
    }

    public func endReveal(translation: CGFloat, velocity: CGFloat? = nil, cancelled: Bool = false) {
        if swipeDrag != nil {
            finishSwipeDrag(translation: translation, velocity: velocity, cancelled: cancelled)
            return
        }
        guard let s = revealSession, s.motion.state == .dragging else { return }
        let now = CACurrentMediaTime()
        s.catchUp(to: now)
        let v = velocity ?? revealVelocity(s, revealSampleClock())
        s.samples = []
        s.tracking = false
        let commit = s.motion.end(translation: Double(translation * s.direction), velocity: Double(v * s.direction), cancelled: cancelled, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        if commit, let option = s.primary, deliverReveal(s, option) { return }
        settleReveal(s, now)
    }

    func closeOther(_ s: LoomSwipeSession, _ now: CFTimeInterval) {
        closingReveals.append(s)
        guard s.motion.state != .filling else { return }
        s.catchUp(to: now)
        s.tracking = false
        s.completion = nil
        s.closingAfterOptionsUpdate = false
        s.pressed = nil
        s.motion.settle(to: 0, velocity: s.motion.body.velocity, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        settleReveal(s, now)
    }

    func isLiveReveal(_ s: LoomSwipeSession) -> Bool {
        revealSession === s || closingReveals.contains { $0 === s }
    }

    func finishAllReveals() {
        revealWheelGesture = .idle
        revealWheelCandidate = nil
        finishSwipeDrag(cancelled: true)
        if let s = revealSession { finishReveal(s) }
        for s in closingReveals { finishReveal(s) }
    }

    public func closeReveal(animated: Bool = true) {
        if swipeDrag != nil { finishSwipeDrag(cancelled: true) }
        guard let s = revealSession, s.motion.state != .filling else { return }
        let now = CACurrentMediaTime()
        s.catchUp(to: now)
        s.tracking = false
        s.completion = nil
        s.closingAfterOptionsUpdate = false
        s.motion.settle(to: 0, velocity: s.motion.body.velocity, animated: animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        settleReveal(s, now)
    }

    public func fillReveal() {
        guard let s = revealSession else { return }
        let now = CACurrentMediaTime()
        s.catchUp(to: now)
        s.tracking = false
        s.completion = { [weak self, weak s] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard let self = self, let s = s, self.isLiveReveal(s), s.motion.state == .filling else { return }
                let now = CACurrentMediaTime()
                s.catchUp(to: now)
                s.motion.settle(to: 0, velocity: 0, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
                self.settleReveal(s, now)
            }
        }
        s.motion.settle(to: Double(s.size.width + 74), velocity: s.motion.body.velocity, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, filling: true)
        settleReveal(s, now)
    }

    private func revealVelocity(_ s: LoomSwipeSession, _ now: CFTimeInterval) -> CGFloat {
        guard let first = s.samples.first, let last = s.samples.last, now - last.time <= 0.1 else { return 0 }
        let dt = last.time - first.time
        guard dt > 0.008 else { return 0 }
        return (last.translation - first.translation) / CGFloat(dt)
    }

    func settleReveal(_ s: LoomSwipeSession, _ now: CFTimeInterval) {
        s.view = self
        s.render(now: now)
    }

    func restReveal(_ s: LoomSwipeSession) {
        if s.motion.state == .closed {
            finishReveal(s)
            return
        }
        if s.motion.isAtRest {
            s.dropAnimations()
            if let c = s.completion {
                s.completion = nil
                c()
            }
        } else {
            settleReveal(s, s.time)
        }
    }

    func finishReveal(_ s: LoomSwipeSession) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        s.detach()
        CATransaction.commit()
        s.generation += 1
        s.invalidateTimer()
        if revealSession === s { revealSession = nil }
        closingReveals.removeAll { $0 === s }
    }

    @discardableResult private func deliverReveal(_ s: LoomSwipeSession, _ option: LoomSwipeOption) -> Bool {
        guard !s.delivering, !s.closingAfterOptionsUpdate, s.motion.state != .filling, let e = s.element else { return false }
        s.delivering = true
        if option.fill {
            fillReveal()
        } else if option.closeOnUpdate {
            s.closingAfterOptionsUpdate = true
            settleReveal(s, CACurrentMediaTime())
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self, weak s] in
                guard let self, let s, self.revealSession === s, s.closingAfterOptionsUpdate else { return }
                self.closeReveal()
            }
        } else {
            closeReveal(animated: true)
        }
        if let a = e.style.onReveal { runtime.perform(action: a, on: e, arguments: [.string(option.id)]) }
        s.delivering = false
        return true
    }

    private func revealButton(_ s: LoomSwipeSession, _ p: CGPoint) -> Int? {
        guard s.container.superlayer != nil else { return nil }
        let presentation = s.motion.isAtRest ? nil : s.container.presentation()
        let drawingLayer = presentation ?? s.container
        let coordinateSpace = presentation == nil ? content : content.presentation() ?? content
        let local = drawingLayer.convert(p, from: coordinateSpace)
        guard drawingLayer.bounds.contains(local) else { return nil }
        let order = s.direction > 0 ? Array(s.buttons.indices) : Array(s.buttons.indices.reversed())
        for i in order {
            let slot = s.buttons[i].slot
            let drawingSlot = presentation == nil ? slot : slot.presentation() ?? slot
            if drawingSlot.opacity > 0.1 && drawingSlot.sublayerTransform.m11 > 0.3 && drawingSlot.frame.contains(local) { return i }
        }
        return nil
    }

    private func highlightReveal(_ b: LoomSwipeButton, _ on: Bool) {
        guard b.highlighted != on else { return }
        b.highlighted = on
        let from = b.highlight.presentation()?.opacity ?? b.highlight.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        b.highlight.removeAnimation(forKey: "opacity")
        b.highlight.opacity = on ? 1 : 0
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = from
            a.toValue = on ? 1 : 0
            a.duration = on ? 0.08 : 0.18
            a.timingFunction = CAMediaTimingFunction(name: .easeOut)
            b.highlight.add(a, forKey: "opacity")
        }
        CATransaction.commit()
    }

    func revealMouseDown(_ p: CGPoint) -> Bool {
        guard let s = revealSession, !s.tracking else { return false }
        if let i = revealButton(s, p) {
            s.pressed = i
            highlightReveal(s.buttons[i], true)
            return true
        }
        let inside = s.element.map { drawnContains($0, p) } ?? false
        closeReveal(animated: true)
        return inside
    }

    func revealMouseDragged(_ p: CGPoint) -> Bool {
        guard let s = revealSession, let i = s.pressed, i < s.buttons.count else { return false }
        highlightReveal(s.buttons[i], revealButton(s, p) == i)
        return true
    }

    func revealMouseUp(_ p: CGPoint) -> Bool {
        guard let s = revealSession, let i = s.pressed else { return false }
        s.pressed = nil
        for b in s.buttons { highlightReveal(b, false) }
        if revealButton(s, p) == i, i < s.options.count { deliverReveal(s, s.options[i]) }
        return true
    }

    public func handleRevealScrollWheel(_ event: NSEvent, at point: CGPoint?) -> Bool {
        let phase = event.phase
        let momentum = event.momentumPhase
        if !momentum.isEmpty {
            if case .tracking = revealWheelGesture { return true }
            guard case .suppressingMomentum = revealWheelGesture else { return false }
            if momentum.contains(.ended) || momentum.contains(.cancelled) { revealWheelGesture = .idle }
            return true
        }
        if phase == .mayBegin {
            return !requiresHorizontalRevealStart && point.flatMap { revealElement(at: $0) } != nil
        }
        let dy = event.scrollingDeltaY
        let dx = revealWheelDelta(event)
        if phase == .began {
            if case .tracking = revealWheelGesture { closeReveal() }
            revealWheelGesture = .idle
            let canStart = !requiresHorizontalRevealStart || (dy == 0 && dx != 0)
            revealWheelCandidate = canStart ? point.flatMap { revealElement(at: $0) } : nil
        } else if case let .tracking(translation, skipsNextChange) = revealWheelGesture {
            switch phase {
            case .changed:
                let next = skipsNextChange ? translation : translation + dx
                revealWheelGesture = .tracking(translation: next, skipsNextChange: false)
                updateReveal(translation: next)
                onClaimedRevealScroll?(event)
            case .stationary:
                onClaimedRevealScroll?(event)
            case .ended, .cancelled:
                let delta = !requiresHorizontalRevealStart && phase == .ended ? dx : 0
                revealWheelGesture = requiresHorizontalRevealStart ? .idle : .suppressingMomentum
                if delta != 0 { updateReveal(translation: translation + delta) }
                endReveal(translation: translation + delta, cancelled: !requiresHorizontalRevealStart && phase == .cancelled)
                return !requiresHorizontalRevealStart
            default: break
            }
            return true
        }
        if requiresHorizontalRevealStart, phase == .ended || phase == .cancelled { return false }
        guard revealSession != nil || revealWheelCandidate != nil else { return false }
        let vertical = dy != 0 && abs(dy) >= abs(dx)
        guard let row = revealWheelCandidate else {
            if vertical && isRevealOpen { closeReveal() }
            return false
        }
        if dx == 0 && dy == 0 {
            if phase == .began, let point {
                revealWheelGesture = .waitingForDirection(began: event, point: point)
                return true
            }
            if phase == .changed || phase == .stationary { return true }
        }
        revealWheelCandidate = nil
        let direction: CGFloat = dx > 0 ? 1 : -1
        if (phase == .began || phase == .changed), abs(dx) > abs(dy),
           revealSession?.element === row || allowsRevealDirection?(row.rightToLeft ? -direction : direction) != false,
           beginReveal(row, direction: direction) {
            pendingReveal = nil
            layerScroll?.yieldTouch()
            let translation = requiresHorizontalRevealStart ? 0 : dx
            revealWheelGesture = .tracking(translation: translation, skipsNextChange: requiresHorizontalRevealStart)
            if !requiresHorizontalRevealStart { updateReveal(translation: translation) }
            onClaimedRevealScroll?(event)
            return true
        }
        if case let .waitingForDirection(began, beganPoint) = revealWheelGesture {
            revealWheelGesture = .idle
            if vertical { scrollWheelAfterReveal(began, at: beganPoint) }
        }
        if vertical && isRevealOpen { closeReveal() }
        return false
    }

    private func revealWheelDelta(_ event: NSEvent) -> CGFloat {
        let inverted = revealScrollInverted?() ?? LoomView.isScrollInverted
        return inverted ? event.scrollingDeltaX : -event.scrollingDeltaX
    }

    func syncReveal() {
        if let s = revealSession { syncReveal(s) }
        for s in closingReveals { syncReveal(s) }
    }

    func syncReveal(_ s: LoomSwipeSession) {
        guard let e = s.element, let row = s.row, e.renderObject as? CALayer === row, row.superlayer != nil else {
            finishReveal(s)
            return
        }
        let nativesChanged = s.syncNativeViews(revealNativeViews(in: e))
        guard row.bounds.size == s.rowSize else {
            finishReveal(s)
            return
        }
        guard !e.style.disabled, e.style.onReveal != nil, case let .record(record) = e.style.reveal else { finishReveal(s); return }
        let lists = LoomSwipeOptionLists(record)
        if s.optionLists != lists {
            let updated = lists.options(direction: s.direction, rightToLeft: e.rightToLeft, theme: theme)
            guard s.matchesOptionStructure(updated) else { finishReveal(s); return }
            s.optionLists = lists
            if updated != s.options {
                let now = CACurrentMediaTime()
                s.catchUp(to: now)
                s.replaceOptions(updated, images: { theme.images?($0) }, animatedIcon: makeRevealIcon, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
                if s.closingAfterOptionsUpdate { closeReveal() } else { settleReveal(s, now) }
                return
            }
            if s.closingAfterOptionsUpdate {
                closeReveal()
                return
            }
        }
        let offsetChanged = s.applied.first.flatMap { $0 }.map { $0.a != row.transform.m41 } ?? false
        let expectedParent = s.containerFollowsRow ? row : row.superlayer
        let expectedSurfaceParent = s.surfaceFollowsRow ? row : row.superlayer
        let surfaceMoved = s.surface.map { $0.superlayer !== expectedSurfaceParent } ?? false
        guard nativesChanged || offsetChanged || !s.surfaceFollowsRow && s.rowOrigin != s.appliedOrigin || s.container.superlayer !== expectedParent || surfaceMoved || s.rest != nil && !s.motion.isAtRest && (s.probeLayer.map { $0.animation(forKey: s.probeKey) == nil } ?? false) else { return }
        let now = CACurrentMediaTime()
        s.catchUp(to: now)
        settleReveal(s, now)
    }

    private func revealNativeViews(in element: Element) -> [NSView] {
        var views: [NSView] = []
        func collect(_ element: Element) {
            if let view = nativeControl(for: element)?.view ?? textField(for: element), view.superview != nil {
                view.wantsLayer = true
                views.append(view)
            }
            for child in element.children { collect(child) }
        }
        collect(element)
        return views
    }
}
