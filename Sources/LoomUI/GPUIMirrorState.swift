#if (DEBUG || LOOM_BENCH) && os(macOS)
import AppKit
import IOSurface

struct GPUILayerGeometry {
    private final class Matrix {
        let value: CATransform3D
        init(_ value: CATransform3D) { self.value = value }
    }

    var bounds = CGRect.zero
    var anchor = CGPoint(x: 0.5, y: 0.5)
    var anchorZ: CGFloat = 0
    var position = CGPoint.zero
    var zPosition: CGFloat = 0
    var isFlipped = false
    var isDoubleSided = true
    var isTransformLayer = false
    private var own: Matrix?
    private var below: Matrix?

    var transformIsIdentity: Bool { own == nil }
    var sublayerTransformIsIdentity: Bool { below == nil }

    var transform: CATransform3D {
        get { own?.value ?? CATransform3DIdentity }
        set { own = CATransform3DIsIdentity(newValue) ? nil : Matrix(newValue) }
    }

    var sublayerTransform: CATransform3D {
        get { below?.value ?? CATransform3DIdentity }
        set { below = CATransform3DIsIdentity(newValue) ? nil : Matrix(newValue) }
    }

    init() {}

    init(_ layer: CALayer, isTransformLayer: Bool) {
        bounds = layer.bounds
        anchor = layer.anchorPoint
        position = layer.position
        zPosition = layer.zPosition
        isFlipped = layer.isGeometryFlipped
        self.isTransformLayer = isTransformLayer
        transform = layer.transform
        sublayerTransform = layer.sublayerTransform
        let plain = transformIsIdentity && sublayerTransformIsIdentity && !isTransformLayer
        anchorZ = plain ? 0 : layer.anchorPointZ
        isDoubleSided = plain || layer.isDoubleSided
    }
}

final class GPUILayerContents {
    let value: AnyObject
    let image: CGImage?
    let isSurface: Bool
    let rect: CGRect
    let center: CGRect
    let gravity: LoomGravity
    let scale: CGFloat
    var isPrepared = false
    var isRastered = false

    var fills: Bool { gravity == .resize }

    init?(_ shown: CALayer, model: CALayer) {
        guard var value = shown.contents as AnyObject? else { return nil }
        if shown !== model, CFGetTypeID(value) != CGImage.typeID, let own = model.contents as AnyObject? { value = own }
        self.value = value
        if CFGetTypeID(value) == CGImage.typeID {
            image = (value as! CGImage)
            isSurface = false
        } else {
            image = nil
            isSurface = value is IOSurface
        }
        rect = shown.contentsRect
        center = shown.contentsCenter
        gravity = LoomGravity(shown.contentsGravity)
        scale = shown.contentsScale
    }
}

struct GPUILayerDrawing {
    let value: GPUIDrawing
    let size: CGSize
    let gravity: LoomGravity

    init?(_ layer: CALayer, shown: CALayer) {
        let kind = type(of: layer)
        guard kind == TextLayer.self || kind == FlatLayer.self, let value = (layer as? LoomLayer)?.gpuiDrawing else { return nil }
        self.value = value
        size = value.natural(shown)
        gravity = LoomGravity(shown.contentsGravity)
    }
}

struct GPUILayerShadow {
    var color: UInt32
    var offset: CGSize
    var radius: CGFloat
    var path: CGPath?
    var outline: (rect: CGRect, radius: CGFloat)?
}

final class GPUIColors {
    private var known: [ObjectIdentifier: (CGColor, UInt32)] = [:]

    func trim() {
        if known.count > 4096 { known.removeAll(keepingCapacity: true) }
    }

    func color(_ color: CGColor?) -> UInt32 {
        guard let color else { return 0 }
        let key = ObjectIdentifier(color)
        if let found = known[key] { return found.1 }
        let packed = GPUIColor.packed(color)
        known[key] = (color, packed)
        return packed
    }
}

final class GPUILayerStyle {
    var cornerRadius: CGFloat = 0
    var maskedCorners = CACornerMask(rawValue: 15)
    var background: UInt32 = 0
    var borderWidth: CGFloat = 0
    var border: UInt32 = 0
    var shadow: GPUILayerShadow?

    init(_ shown: CALayer, casts: Bool, colors: GPUIColors) {
        cornerRadius = shown.cornerRadius
        if cornerRadius > 0 { maskedCorners = shown.maskedCorners }
        background = colors.color(shown.backgroundColor)
        borderWidth = shown.borderWidth
        if borderWidth > 0 { border = colors.color(shown.borderColor) }
        if casts {
            let path = shown.shadowPath
            shadow = GPUILayerShadow(color: colors.color(shown.shadowColor), offset: shown.shadowOffset, radius: shown.shadowRadius,
                                     path: path, outline: path.flatMap(gpuiRoundedPath))
        }
    }
}

final class GPUILayerState {
    struct Emitted {
        var frame: UInt64
        let opened: UInt64
        var depth: Int
        var items: Range<Int>
        var natives: Range<Int>
        var extent: CGRect
        var isSnapped: Bool
        var local: CGAffineTransform
        var surface: CGAffineTransform
        var clip: CGRect
        var flipped: Bool
        var unsupported: Int
        var drawn: Int
        var isEmpty: Bool { items.isEmpty && natives.isEmpty }
        private var itemShift = 0
        private var nativeShift = 0
        private var move = CGPoint.zero
        private let openedDepth: Int

        init(frame: UInt64, opened: UInt64, depth: Int, items: Range<Int>, natives: Range<Int>, extent: CGRect, isSnapped: Bool, local: CGAffineTransform,
             surface: CGAffineTransform, clip: CGRect, flipped: Bool, unsupported: Int, drawn: Int) {
            self.frame = frame
            self.opened = opened
            self.depth = depth
            openedDepth = depth
            self.items = items
            self.natives = natives
            self.extent = extent
            self.isSnapped = isSnapped
            self.local = local
            self.surface = surface
            self.clip = clip
            self.flipped = flipped
            self.unsupported = unsupported
            self.drawn = drawn
        }

        private mutating func shift(items count: Int, natives other: Int) {
            items = items.lowerBound + count ..< items.upperBound + count
            natives = natives.lowerBound + other ..< natives.upperBound + other
            itemShift += count
            nativeShift += other
        }

        mutating func reuse(in frame: UInt64, depth: Int, items first: Int, natives native: Int, local: CGAffineTransform, surface: CGAffineTransform, clip: CGRect, extent: CGRect) {
            self.frame = frame
            self.depth = depth
            shift(items: first - items.lowerBound, natives: native - natives.lowerBound)
            move.x += local.tx - self.local.tx
            move.y += local.ty - self.local.ty
            self.local = local
            self.surface = surface
            self.clip = clip
            self.extent = extent
        }

        mutating func follow(_ parent: Emitted) {
            guard frame == parent.opened else { return }
            frame = parent.frame
            shift(items: parent.itemShift, natives: parent.nativeShift)
            let moves = depth == parent.openedDepth
            depth += parent.depth - parent.openedDepth
            guard moves else { return }
            local.tx += parent.move.x
            local.ty += parent.move.y
            clip = clip.offsetBy(dx: parent.move.x, dy: parent.move.y)
            extent = extent.offsetBy(dx: parent.move.x, dy: parent.move.y)
            move.x += parent.move.x
            move.y += parent.move.y
        }
    }

    private struct Clock {
        var epoch: Int
        var host: Double
        var local: Double
        var rate: Double
    }

    let layer: CALayer
    var parent: GPUILayerState?
    var index = 0
    var children: [GPUILayerState] = []
    var mask: GPUILayerState?
    private(set) var stale = GPUILayerParts.whole
    var needsChildren = true
    var needsMask = true
    var isDirty = true
    var isRoot = false
    var checksBlend = true
    var checksOrder = true
    var emitted: Emitted?
    var emittedOpacity: Float = 1
    var pushesTransform = false
    var shownImage: GPUIResource?
    var pendingImage: GPUIResource?

    private(set) var shown: CALayer
    private(set) var kind = GPUIMirrorKind.plain
    private(set) var isGlassContainer = false
    private(set) var isHostedGlass = false
    private(set) var isHidden = false
    private(set) var isAnimated = false
    private(set) var opacity: Float = 1
    private(set) var geometry: GPUILayerGeometry
    private(set) var masksToBounds = false
    private(set) var contents: GPUILayerContents?
    private(set) var drawing: GPUILayerDrawing?
    private(set) var shadowOpacity: Float = 0
    private let colors: GPUIColors
    private var readStyle: GPUILayerStyle?
    private var readFilter = false
    private var knownFilter: String?
    private var tracks: GPUILayerTracks?
    private var model: GPUIAnimated?
    private var clock: Clock?
    private(set) var animatesTransform = false
    private(set) var isRedrawn = true
    private var isUnusual = false
    private(set) var rest = GPUILayerGeometry()
    private var knownReach: LoomMotionReach?
    var knownArea: CGRect??

    var cornerRadius: CGFloat { style.cornerRadius }
    var maskedCorners: CACornerMask { style.maskedCorners }
    var background: UInt32 { style.background }
    var borderWidth: CGFloat { style.borderWidth }
    var border: UInt32 { style.border }
    var isStale: Bool { !stale.isEmpty }
    var shadow: GPUILayerShadow? { shadowOpacity > 0 ? style.shadow : nil }

    var filter: String? {
        if readFilter { return knownFilter }
        readFilter = true
        knownFilter = layer.compositingFilter.map { ($0 as? String) ?? ($0 as? CIFilter)?.name ?? "" }
        return knownFilter
    }

    var blend: GPUIBlend? {
        guard let filter else { return nil }
        return filter == "softLightBlendMode" ? .softLight : filter == "CISoftLightBlendMode" ? .imageSoftLight : nil
    }

    var reach: LoomMotionReach {
        if let knownReach { return knownReach }
        let reach = LoomMotionReach(layer, keys: layer.animationKeys() ?? [])
        knownReach = reach
        return reach
    }

    private var style: GPUILayerStyle {
        if let readStyle { return readStyle }
        let style = GPUILayerStyle(shown, casts: shadowOpacity > 0, colors: colors)
        readStyle = style
        return style
    }

    init(_ layer: CALayer, colors: GPUIColors) {
        self.layer = layer
        self.colors = colors
        shown = layer
        geometry = GPUILayerGeometry()
    }

    func read(in mirror: GPUIMirror, delay: Double = 0) {
        if isStale || delay != 0 { isRedrawn = true }
        if delay == 0, isStale ? refresh(in: mirror) : advance(in: mirror) { return }
        isRedrawn = true
        tracks = nil
        model = nil
        animatesTransform = false
        if isStale { isUnusual = false }
        readTree()
        if stale.contains(.look) { parent?.checksBlend = true }
        let redraws = stale.contains(.contents)
        stale = []
        readStyle = nil
        readFilter = false
        isHidden = layer.isHidden && !isRoot
        guard !isHidden else {
            isAnimated = false
            return
        }
        let classified = mirror.classify(layer)
        kind = classified.kind
        if kind == .plain, parent?.kind == .material, mirror.isSystemMaterial(layer) { kind = .backdrop }
        isGlassContainer = classified.isGlassContainer
        isHostedGlass = layer is LoomGlassHostLayer
        isAnimated = !(layer.animationKeys()?.isEmpty ?? true)
        if isAnimated { rest = GPUILayerGeometry(layer, isTransformLayer: kind == .transform) }
        if isAnimated, !isUnusual, delay == 0, kind == .plain || kind == .shape || kind == .gradient, !isHostedGlass {
            tracks = GPUILayerTracks(layer, model: rest)
            if tracks != nil {
                model = GPUIAnimated(rest, opacity: layer.opacity, cornerRadius: layer.cornerRadius)
            } else {
                isUnusual = !GPUILayerTracks.isPending(layer)
            }
        }
        shown = isAnimated && tracks == nil ? mirror.presented(layer, delay: delay) : layer
        opacity = shown.opacity
        let depth = geometry.zPosition
        geometry = GPUILayerGeometry(shown, isTransformLayer: kind == .transform)
        if geometry.zPosition != depth { parent?.checksOrder = true }
        masksToBounds = shown.masksToBounds
        let old = contents
        contents = kind == .native ? nil : GPUILayerContents(shown, model: layer)
        drawing = GPUILayerDrawing(layer, shown: shown)
        if !redraws, let old, let contents, old.value === contents.value {
            contents.isPrepared = old.isPrepared
            contents.isRastered = old.isRastered
        }
        shadowOpacity = shown.shadowOpacity
        guard tracks != nil else { return }
        geometry.anchorZ = layer.anchorPointZ
        geometry.isDoubleSided = layer.isDoubleSided
        _ = animate(in: mirror)
    }

    private func readTree() {
        knownReach = nil
        knownArea = nil
        guard stale.contains(.tree) else { return }
        needsChildren = true
        needsMask = true
    }

    private func refresh(in mirror: GPUIMirror) -> Bool {
        guard stale != .whole, !isHidden, !isHostedGlass, shown === layer, !isAnimated || tracks != nil, !stale.contains(.tree) || parent?.kind != .material, !layer.isHidden || isRoot else { return false }
        if stale.contains(.motion) {
            guard retrack(in: mirror) else { return false }
        } else if !stale.isDisjoint(with: [.place, .look]), stale.contains(.place) || tracks != nil {
            let own = GPUILayerGeometry(layer, isTransformLayer: kind == .transform)
            if tracks != nil {
                guard own.transformIsIdentity, rest.transformIsIdentity else { return false }
                follow(own)
            } else {
                geometry = own
            }
        }
        if stale.contains(.look) {
            opacity = layer.opacity
            masksToBounds = layer.masksToBounds
            shadowOpacity = layer.shadowOpacity
            readStyle = nil
            readFilter = false
        }
        if stale.contains(.contents), kind != .native {
            contents = GPUILayerContents(layer, model: layer)
            drawing = GPUILayerDrawing(layer, shown: layer)
        }
        if tracks != nil, !animate(in: mirror) { return false }
        readTree()
        stale = []
        return true
    }

    private func follow(_ own: GPUILayerGeometry) {
        model = GPUIAnimated(own, opacity: layer.opacity, cornerRadius: layer.cornerRadius)
        rest = own
        animatesTransform = false
        geometry = own
        geometry.anchorZ = layer.anchorPointZ
        geometry.isDoubleSided = layer.isDoubleSided
    }

    private func advance(in mirror: GPUIMirror) -> Bool {
        if animate(in: mirror) { return true }
        guard tracks != nil, shown === layer, retrack(in: mirror) else { return false }
        readTree()
        return tracks == nil || animate(in: mirror)
    }

    private func retrack(in mirror: GPUIMirror) -> Bool {
        guard kind == .plain || kind == .shape || kind == .gradient else { return false }
        let animates = !(layer.animationKeys()?.isEmpty ?? true)
        let own = GPUILayerGeometry(layer, isTransformLayer: false)
        if own.zPosition != geometry.zPosition { parent?.checksOrder = true }
        if animates {
            guard let found = GPUILayerTracks(layer, model: own) else { return false }
            tracks = found
            follow(own)
        } else {
            tracks = nil
            model = nil
            animatesTransform = false
            geometry = own
            opacity = layer.opacity
        }
        isAnimated = animates
        isRedrawn = true
        if let readStyle, readStyle.cornerRadius != layer.cornerRadius { self.readStyle = nil }
        return true
    }

    private func time(in mirror: GPUIMirror) -> Double {
        if let clock, clock.epoch == mirror.timing { return clock.local + (mirror.now - clock.host) * clock.rate }
        let local = layer.convertTime(mirror.now, from: nil)
        clock = Clock(epoch: mirror.timing, host: mirror.now, local: local, rate: layer.convertTime(mirror.now + 1, from: nil) - local)
        return local
    }

    private func animate(in mirror: GPUIMirror) -> Bool {
        guard let tracks, var sample = model else { return false }
        guard tracks.apply(at: time(in: mirror), to: &sample) else { return false }
        mirror.keepAnimating()
        if geometry.bounds != sample.bounds || sample.cornerRadius != Double(cornerRadius) { isRedrawn = true }
        geometry.position = sample.position
        geometry.bounds = sample.bounds
        if sample.movesTransform || animatesTransform {
            geometry.transform = sample.transform
        }
        animatesTransform = sample.movesTransform
        opacity = Float(sample.opacity)
        if sample.cornerRadius != Double(cornerRadius) {
            readStyle?.cornerRadius = CGFloat(sample.cornerRadius)
            readStyle?.maskedCorners = sample.cornerRadius > 0 ? layer.maskedCorners : CACornerMask(rawValue: 15)
        }
        return true
    }

    func matches(_ other: GPUILayerState) -> Bool {
        guard isHidden == other.isHidden else { return false }
        guard !isHidden else { return true }
        return kind == other.kind && isAnimated == other.isAnimated && opacity == other.opacity && geometry.bounds == other.geometry.bounds
            && geometry.position == other.geometry.position && geometry.anchor == other.geometry.anchor && geometry.zPosition == other.geometry.zPosition
            && geometry.isFlipped == other.geometry.isFlipped && CATransform3DEqualToTransform(geometry.transform, other.geometry.transform)
            && CATransform3DEqualToTransform(geometry.sublayerTransform, other.geometry.sublayerTransform)
            && masksToBounds == other.masksToBounds && cornerRadius == other.cornerRadius && maskedCorners == other.maskedCorners
            && background == other.background && borderWidth == other.borderWidth && border == other.border
            && contents?.value === other.contents?.value && drawing?.value === other.drawing?.value
            && contents?.rect == other.contents?.rect && contents?.center == other.contents?.center
            && contents?.gravity == other.contents?.gravity && contents?.scale == other.contents?.scale
            && shadowOpacity == other.shadowOpacity && shadow?.color == other.shadow?.color && shadow?.offset == other.shadow?.offset
            && shadow?.radius == other.shadow?.radius && shadow?.path === other.shadow?.path && filter == other.filter
    }

    var hasCurrentTree: Bool {
        if !needsMask, mask?.layer !== layer.mask { return false }
        guard !needsChildren else { return true }
        let sublayers = layer.sublayers ?? []
        return sublayers.count == children.count && zip(sublayers, children).allSatisfy { $0 === $1.layer }
    }

    func takeRedraw() -> Bool {
        defer { isRedrawn = false }
        return isRedrawn
    }

    func detach() {
        parent = nil
        children = []
        mask = nil
        emitted = nil
    }

    func expire(_ parts: GPUILayerParts = .whole) {
        stale.formUnion(parts)
        if parts.contains(.look) { parent?.checksBlend = true }
        if parts.contains(.place) { parent?.checksOrder = true }
        markDirty()
    }

    private func markDirty() {
        var state: GPUILayerState? = self
        while let current = state, !current.isDirty {
            current.isDirty = true
            state = current.parent
        }
    }
}
#endif
