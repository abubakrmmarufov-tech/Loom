import AppKit
import LoomCore

extension CGRect {
    func inset(by p: Insets) -> CGRect {
        CGRect(x: minX + p.leading, y: minY + p.top, width: max(0, width - p.horizontal), height: max(0, height - p.vertical))
    }
}

struct ThemeBits: OptionSet {
    let rawValue: UInt16
    static let base = ThemeBits(rawValue: 1 << 0)
    static let border = ThemeBits(rawValue: 1 << 1)
    static let configure = ThemeBits(rawValue: 1 << 2)
    static let effects = ThemeBits(rawValue: 1 << 3)
    static let vector = ThemeBits(rawValue: 1 << 4)
    static let surface = ThemeBits(rawValue: 1 << 5)
    static let shader = ThemeBits(rawValue: 1 << 6)
    static let group = ThemeBits(rawValue: 1 << 7)
    static let flat = ThemeBits(rawValue: 1 << 8)
    static let hosted = ThemeBits(rawValue: 1 << 9)
    static let all = ThemeBits(rawValue: 0x3ff)
}

public struct LoomRecolorResult {
    public var layers = 0
    public var properties = 0
    public var reshaped = 0
}

extension ColorRef {
    var isLiteral: Bool {
        switch self {
        case .rgba: return true
        case let .alpha(base, _), let .fixed(base, _): return base.isLiteral
        case let .mix(a, b, _), let .mixColors(a, b, _), let .mixHSB(a, b, _): return a.isLiteral && b.isLiteral
        case .token, .themed, .shade: return false
        }
    }
}

struct LoomListRowCrossfade {
    let outgoing: Element?
    let incoming: Element?
    let visibleOrigin: Bool
    let scrollShift: CGFloat
}

struct LoomRowMotionOrigin {
    let offsets: [CGFloat]
    let heights: [CGFloat]
    let anchor: Int
    let above: CGFloat
    let below: CGFloat
}

struct LoomRowMotionLinger {
    let origin: LoomRowMotionOrigin
    let start: CFTimeInterval
    let end: CFTimeInterval
    let curve: LoomCurve
}

final class Renderer {
    var theme: LoomTheme {
        didSet {
            wallpaperColors = nil
            themeWallpaperColors = nil
            resolvedWallpaper = nil
            gradientColors = nil
            themeGeneration &+= 1
        }
    }
    var wallpaperColors: (items: [Value], rgb: [[Float]])?
    var themeWallpaperColors: (colors: [CGColor], rgb: [[Float]])?
    var resolvedWallpaper: (mode: LoomWallpaperMode?, phase: Int)?
    let screenWallpapers = NSHashTable<Element>.weakObjects()
    var gradientColors: (items: [Value], colors: [CGColor])?
    var materialTint: (value: Value, generation: Int, color: CGColor)?
    private(set) var themeGeneration = 0
    private(set) var themeBindings: [LoomLayer?] = []
    var readsThemeWallpaper = false
    private var deadBindings = 0
    private(set) var detaches = 0
    private(set) var renders = 0
    var placements = 0
    private(set) var motionRenders = 0
    private(set) var uniformRenders = 0
    private(set) var recolorRenders = 0
    private(set) var textRepaints = 0
    private(set) var walkedRows = 0
    var imagesReleased = false
    private(set) var scopedRenders = 0
    let root: CALayer
    var scale: CGFloat = 2
    var interfaceScale: CGFloat = 1
    var fractionalLayerFrameIDs: Set<String> = []
    var fractionalFrames = false
    var segmentsCount = 0
    var colorPickersCount = 0
    var timePickersCount = 0
    var codeFieldsCount = 0
    var keyEntriesCount = 0
    var hasVerticalSlider = false
    var space = LoomRasterSpace.of(nil)
    var createMargin: CGFloat = 200
    var keepMargin: CGFloat = 520
    static let defaultPrefetchSlack: CGFloat = 200
    var prefetchSlack: CGFloat = Renderer.defaultPrefetchSlack
    var deferredDetach = 4
    private(set) var prefetchWanted = false
    private var activeCreateMargin: CGFloat = 300
    private(set) var liveLayers = 0
    private(set) var createdLayers = 0
    var hostedPlaybackChecks = 0
    var hostedPlaybackSkips = 0
    var lastHostedPlaybackVisible: CGRect?
    var lastHostedPlaybackGeneration = -1
    var lastHostedPlaybackBackground = false
    var counters = LoomRenderCounters()
    static var skipsUnchangedRevisits = true
    static var skipsCoveredGridWalks = true
    static var skipsStableHostedPlayback = true
    private var pool: [ObjectIdentifier: [LoomLayer]] = [:]
    var captureMasks: [LoomCaptureMask] = []
    var slicedMasks: [LoomSlicedImageMask] = []
    var cubes: [ObjectIdentifier: CGFloat] = [:]
    var cubeSettles: [ObjectIdentifier: CGFloat] = [:]
    var glassPool: [LoomGlassKey: [LoomGlass]] = [:]
    var hostedGlassPool: [String: [LoomHostedGlassSlot]] = [:]
    var metalGlass = LoomMetalGlassBoard()
    var glassVisible: CGRect?
    var hostedGlassChecked: CGRect?
    var hostedGlassTravel: CGFloat = 0
    var hostedGlassScrolls: [ObjectIdentifier: CGPoint] = [:]
    let parkedHostedGlass = NSMapTable<LoomLayer, Element>.weakToWeakObjects()
    let liveHostedGlass = NSMapTable<LoomLayer, Element>.weakToWeakObjects()
    var glassFactory: LoomGlassFactory?
    var glassGroupFactory: LoomGlassGroupFactory?
    var glassTierPool: [LoomGlassTier] = []
    var liveGlassGroups: [ObjectIdentifier: LoomHostedGlassGroupSlot] = [:]
    var blendingGlassGroupCount = 0
    lazy var blendingGlassContexts = NSMapTable<Element, LoomBlendingGlassContext>.weakToStrongObjects()
    let revivableLayers = NSHashTable<CALayer>.weakObjects()
    var gradientSpaces = LoomGradientSpaces()

    func reviveAnimations() {
        for layer in revivableLayers.allObjects {
            (layer as? InfiniteProgressLayer)?.revive()
            (layer as? BarLayer)?.linear?.revive()
            (layer as? RadialProgressLayer)?.reviveRotation()
        }
    }
    var materialPool: [LoomMaterialKey: [LoomMaterial]] = [:]
    let followingMaterials = NSHashTable<LoomMaterial>.weakObjects()
    var windowInactive = false
    private(set) var animation: Double = 0
    private(set) var flushCurve: LoomCurve?
    private var animatesEverything = false
    var rescaling = false
    var tracking = false
    var liveResizing = false
    var zoomGroup: LoomZoomGroup?
    var suppressesLayoutAnimations: Bool { liveResizing || rescaling || LoomView.isReplacingAppearance }
    private var allowsTransitions: Bool { !initial && !suppressesLayoutAnimations }
    var trust: LoomTrust = .untrusted
    var effectBudget: LoomEffectBudget?
    var emitterGate = LoomUserActionGate(runsPerAction: LoomEffectBudget.plugin.emitters)
    var shaderLibrary: Int?
    var sprites: [ObjectIdentifier: Element] = [:]
    var hostedLayers: LoomHostedLayerFactory?
    var hostedLayerFilter: LoomHostedLayerFilter?
    var followsMedia = false

    func offersHostedLayer(_ e: Element) -> Bool {
        guard hostedLayers != nil else { return false }
        return hostedLayerFilter?(e) ?? true
    }
    weak var lifted: Element? {
        didSet {
            guard lifted !== oldValue else { return }
            if let oldValue { observeBlendingGlassChange(oldValue, structureChanged: true) }
            if let lifted { observeBlendingGlassChange(lifted, structureChanged: true) }
        }
    }
    weak var liftHost: CALayer?
    var presentations: [ObjectIdentifier: LoomHostedPresentation] = [:]
    var presentationRoutesChanged = false
    private var activePresentation: LoomPresentationHost?
    var raised: [ObjectIdentifier: LoomRaisedAnchor] = [:] { didSet { noteRaisedRoutes() } }
    var raisedHost: (() -> CALayer?)?
    var raisedClipsToRoot = true
    var lowered: [ObjectIdentifier: LoomRaisedAnchor] = [:]
    var loweredHost: (() -> CALayer?)?
    var raisedScrollHost: ((Element) -> CALayer?)?
    var scrollRaised: [ObjectIdentifier: LoomRaisedAnchor] = [:] { didSet { noteRaisedRoutes() } }
    var scrollRaisedHost: ((Element) -> CALayer?)?
    var overMedia: [ObjectIdentifier: LoomOverMediaMark] = [:] { didSet { noteRaisedRoutes() } }
    private var routesRaised = false

    private func noteRaisedRoutes() {
        routesRaised = !raised.isEmpty || !scrollRaised.isEmpty || !overMedia.isEmpty
    }
    var overMediaPrune = 256
    var liftsOverMedia = false
    let followHub = LoomFollowHub()
    let pausedLayers = NSHashTable<CALayer>.weakObjects()
    var collectsCreated = false
    var createdSincePause: [LoomLayer] = []
    var inactivePauseMark: UInt32 = 0
    weak var reorderGap: CALayer?
    var slideCurve: LoomCurve?
    private var slideSerial = 0
    var walkingLifted = false
    var matched: [String: (CGRect, LoomLayer?)] = [:]
    var revealShifts: [ObjectIdentifier: CGFloat] = [:]
    private var initial = true
    private var reattaching = false
    var controls: [ObjectIdentifier: Element] = [:]
    private var mediaFrames: [ObjectIdentifier: (frame: CGRect, host: CALayer)] = [:]
    var walkedControls = Set<ObjectIdentifier>()
    private static let defaultNativeKinds: Set<NodeKind> = [.searchField, .tokenField]
    var nativeKinds = Renderer.defaultNativeKinds {
        didSet {
            nativeKindsMask = Renderer.kindMask(nativeKinds)
            cullGeneration = cullGeneration >= 1 << 14 ? 1 : cullGeneration + 1
        }
    }
    private var nativeKindsMask = Renderer.kindMask(Renderer.defaultNativeKinds)

    private static func kindMask(_ kinds: Set<NodeKind>) -> UInt64 {
        kinds.reduce(0) { $0 | (UInt64(1) << $1.rawValue) }
    }

    @inline(__always) private func hostsNative(_ kind: NodeKind) -> Bool {
        let bit = UInt64(1) << kind.rawValue
        return bit != 0 ? (nativeKindsMask & bit) != 0 : nativeKinds.contains(kind)
    }

    private var cullGeneration: UInt16 = 1
    var composer: LoomTransformComposer? {
        didSet {
            guard (composer == nil) != (oldValue == nil) else { return }
            for group in liveGlassGroups.values where group.blends { group.membershipDirty = true }
        }
    }
    var navigating = false
    private(set) var rowShifts: [ObjectIdentifier: CGFloat] = [:]

    func rowShift(_ id: ObjectIdentifier) -> CGFloat? {
        let shifts = rowShifts
        return shifts[id]
    }

    func addRowShift(_ id: ObjectIdentifier, _ d: CGFloat) {
        var shifts: [ObjectIdentifier: CGFloat] = [:]
        swap(&shifts, &rowShifts)
        shifts[id, default: 0] += d
        swap(&shifts, &rowShifts)
    }

    func setRowShift(_ id: ObjectIdentifier, _ d: CGFloat) {
        var shifts: [ObjectIdentifier: CGFloat] = [:]
        swap(&shifts, &rowShifts)
        shifts[id] = d
        swap(&shifts, &rowShifts)
    }

    func clearRowShifts() {
        var shifts: [ObjectIdentifier: CGFloat] = [:]
        swap(&shifts, &rowShifts)
        shifts.removeAll(keepingCapacity: true)
        swap(&shifts, &rowShifts)
    }
    var compensateShifts = false
    var holdsRowPlacement = false
    var quietAppears = false
    static let quietRetire: Double = 0.04
    var rowMotionOrigins: [ObjectIdentifier: LoomRowMotionOrigin] = [:]
    var lingeringMotions: [ObjectIdentifier: LoomRowMotionLinger] = [:]
    var contentResiduals: [ObjectIdentifier: CGFloat] = [:]
    var pinOffsets: [ObjectIdentifier: CGFloat] = [:]
    private var pendingShift: CGFloat = 0
    private var contentMoving = false
    private var walkingPin = false
    private var pinning = false
    private var scrollMoving = false
    private var visibleLift: CGFloat = 0
    private var scrollLift: CGFloat = 0
    private var rowContentID: ObjectIdentifier?
    private var rowLevel: Bool { rowContentID != nil }
    private var shiftedLayers = Set<ObjectIdentifier>()
    weak var selectionHolder: Element?
    private var cullBudget = 0
    var scrolls: [ObjectIdentifier: Element] = [:]
    var prefersSharedTextRasters = false
    weak var images: LoomImageSource? {
        didSet {
            if images !== oldValue { clearImageHandoff() }
        }
    }

    enum ImageHandoffKey: Hashable {
        case name(String, LoomImageOptions?, CGColorSpace?, UInt64?)
        case identity(String, UInt64?)

        init(_ key: ImageLayer.SourceKey, source: LoomImageSource) {
            let identity = source.contentIdentity(key.name)
            self = identity == key.name ? .name(key.name, key.options, key.space, key.tint) : .identity(identity, key.tint)
        }
    }

    private(set) var imageHandoff: [ImageHandoffKey: (key: ImageLayer.SourceKey, contents: Any)] = [:]
    private var imageVariants: [ImageLayer.SourceKey: Any] = [:]

    func handedOffImage(for key: ImageLayer.SourceKey, source: LoomImageSource) -> Any? {
        guard !imageHandoff.isEmpty, source === images else { return nil }
        guard let previous = imageHandoff[ImageHandoffKey(key, source: source)] else { return nil }
        if previous.key != key, let exact = imageVariants[key] { return exact }
        if key.hasBakedBlur, !previous.key.hasBakedBlur { return nil }
        return previous.contents
    }

    func handedOffResize(for key: ImageLayer.SourceKey, source: LoomImageSource) -> (key: ImageLayer.SourceKey, contents: Any)? {
        guard !imageHandoff.isEmpty, source === images, imageVariants[key] == nil,
              let previous = imageHandoff[ImageHandoffKey(key, source: source)], key.differsOnlyInSize(from: previous.key) else { return nil }
        return previous
    }

    private func clearImageHandoff() {
        if !imageHandoff.isEmpty { imageHandoff.removeAll() }
        if !imageVariants.isEmpty { imageVariants.removeAll() }
    }

    var rigidListRows = false
    private var insideRow = false
    private var holdsRowContent: Bool { rigidListRows && insideRow }
    private lazy var pendingImages = NSHashTable<ImageLayer>.weakObjects()
    private var hasPendingImagePriorities = false

    func trackImagePriority(_ image: ImageLayer) {
        pendingImages.add(image)
        hasPendingImagePriorities = true
    }

    func untrackImagePriority(_ image: ImageLayer) {
        guard hasPendingImagePriorities else { return }
        pendingImages.remove(image)
        hasPendingImagePriorities = pendingImages.count > 0
    }

    static let imageResizePause = 0.25
    private var postponedImages: [ImageLayer] = []
    private(set) var postponesImages = false
    private var lastDistantResize = -CFTimeInterval.infinity
    private var postponedImagesTimer: Timer?

    var imageResizeClock: () -> CFTimeInterval = CACurrentMediaTime

    var distantImagesResize: Bool { imageResizeClock() - lastDistantResize < Renderer.imageResizePause }

    func postpone(_ image: ImageLayer) {
        postponedImages.append(image)
    }

    func loadPostponedImages() {
        guard !postponedImages.isEmpty else { return }
        var images: [ImageLayer] = []
        swap(&images, &postponedImages)
        var distant: [(image: ImageLayer, key: ImageLayer.SourceKey)] = []
        for image in images {
            guard let postponed = image.postponed else { continue }
            image.postponed = nil
            if nearsViewport(image, margin: image.contents == nil ? createMargin : 0) {
                loadPostponed(image)
            } else {
                if postponed.resized { lastDistantResize = imageResizeClock() }
                distant.append((image, postponed.key))
            }
        }
        guard !distant.isEmpty else { return }
        guard distantImagesResize else { return distant.forEach { loadPostponed($0.image) } }
        for (image, key) in distant {
            image.postponed = (key, resized: false)
            postponedImages.append(image)
        }
        schedulePostponedImages()
    }

    func updatePostponedImages() {
        guard !postponedImages.isEmpty else { return }
        loadPostponedImages()
        if hasPendingImagePriorities { updateImagePriorities() }
    }

    private func loadPostponed(_ image: ImageLayer) {
        guard let e = image.owner, e.renderObject === image else { return }
        image.configure(e, theme: theme)
    }

    private func schedulePostponedImages() {
        guard postponedImagesTimer == nil else { return }
        let wait = max(0.01, lastDistantResize + Renderer.imageResizePause - imageResizeClock())
        let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.postponedImagesTimer = nil
            if self.distantImagesResize { return self.schedulePostponedImages() }
            LoomFrameCommit.deliver { [weak self] in self?.updatePostponedImages() }
        }
        RunLoop.main.add(timer, forMode: .common)
        postponedImagesTimer = timer
    }

    private func nearsViewport(_ image: ImageLayer, margin: CGFloat) -> Bool {
        var inner: CALayer = image
        var outer = image.superlayer
        while let layer = outer, layer !== root {
            if let scroll = layer as? ScrollLayer, let e = scroll.owner {
                let presented = scroll.presentedRect(offset: e.scrollOffset, size: scroll.bounds.size)
                guard inner.convert(inner.bounds, to: scroll.content).intersects(presented.insetBy(dx: -margin, dy: -margin)) else { return false }
                inner = scroll
            }
            outer = layer.superlayer
        }
        return outer == nil || inner.convert(inner.bounds, to: root).intersects(root.bounds.insetBy(dx: -margin, dy: -margin))
    }

    private func updateImagePriorities() {
        for image in pendingImages.allObjects {
            guard let owner = image.owner, let frame = layerFrameInRoot(owner) else {
                pendingImages.remove(image)
                continue
            }
            var viewport = root.bounds
            var parent = owner.layoutParent
            while frame.intersects(viewport), let ancestor = parent {
                if ancestor.kind == .scroll || ancestor.kind == .hscroll, let clip = layerFrameInRoot(ancestor) {
                    viewport = viewport.intersection(clip)
                }
                parent = ancestor.layoutParent
            }
            if !image.updateViewportPriority(frame.intersects(viewport)) { pendingImages.remove(image) }
        }
        hasPendingImagePriorities = pendingImages.count > 0
    }
    var textSystem: TextSystem?
    var pointerTransforms: LoomPointerTransforms?
    weak var hostView: NSView?
    lazy var sampled = LoomSampledKeyframes(renderer: self)
    weak var mediaVisibilityView: NSView?
    var onMediaPlaybackEvent: ((Element, Value) -> Void)?
    var mediaOwnerView: NSView? { mediaVisibilityView ?? hostView }
    var scrollerInsets = NSEdgeInsets()
    weak var hoverTarget: Element?
    weak var pressTarget: Element?
    weak var hoverBackground: Element?
    let statefulTargets = NSHashTable<Element>.weakObjects()
    let spoilerLayers = NSHashTable<TextLayer>.weakObjects()
    let emojiLayers = NSHashTable<TextLayer>.weakObjects()
    let inlineMediaLayers = NSHashTable<TextLayer>.weakObjects()
    private(set) var playingHosts: [LoomLayer] = []
    let dataHostedLayers = NSHashTable<LoomLayer>.weakObjects()
    let activeHosts = NSHashTable<LoomLayer>.weakObjects()
    let motionHosts = NSHashTable<LoomLayer>.weakObjects()
    var layerHostShown = false
    let viewportPlaybackHosts = NSHashTable<LoomLayer>.weakObjects()
    var hostedStartDwell: CFTimeInterval = 0
    var hostedStartBudget = Int.max
    var hostedStartScans = 0
    var hostedScrollVelocity = CGPoint.zero
    var heldHostedStarts = false
    var hostedStartClock: () -> CFTimeInterval = CACurrentMediaTime
    var viewportImages: [ObjectIdentifier: ViewportImage] = [:]
    var nativePlayback: [ObjectIdentifier: NativePlayback] = [:]
    var playsInBackgroundWindow = false
    var backgroundPlayback = false
    var hasPlayableMedia: Bool { inlineMediaLayers.count > 0 || playingHosts.count > 0 || viewportPlaybackHosts.count > 0 || !nativePlayback.isEmpty }
    var onInlineMedia: (() -> Void)?
    var onPagerSettled: ((Element) -> Void)?
    private var pagerOwner: Element?
    var pagers = false

    func inlineMediaAdded() { onInlineMedia?() }

    func leavesBeforeFirstFrame(_ rect: CGRect, visible: CGRect) -> Bool {
        let v = hostedScrollVelocity
        var remaining = CGFloat.greatestFiniteMagnitude
        if v.y > 0 { remaining = min(remaining, (rect.maxY - visible.minY) / v.y) }
        if v.y < 0 { remaining = min(remaining, (visible.maxY - rect.minY) / -v.y) }
        if v.x > 0 { remaining = min(remaining, (rect.maxX - visible.minX) / v.x) }
        if v.x < 0 { remaining = min(remaining, (visible.maxX - rect.minX) / -v.x) }
        return remaining < Renderer.hostedStartMinimumRemaining
    }

    static let hostedStartMinimumRemaining: CGFloat = 0.25

    func addPlayingHost(_ l: LoomLayer) {
        guard l.playingHostIndex == nil else { return }
        l.playingHostIndex = playingHosts.count
        playingHosts.append(l)
    }

    func removePlayingHost(_ l: LoomLayer) {
        guard let i = l.playingHostIndex else { return }
        l.playingHostIndex = nil
        let last = playingHosts.removeLast()
        guard last !== l else { return }
        playingHosts[i] = last
        last.playingHostIndex = i
    }

    func updateInlinePlayback(visible: CGRect?, attachedViewport: CGRect? = nil) {
        if viewportPlaybackHosts.count > 0 { updateViewportHostedPlayback(visible: attachedViewport) }
        if playingHosts.count > 0 { updateHostedPlayback(visible: visible) }
        guard inlineMediaLayers.count > 0 else { return }
        for t in inlineMediaLayers.allObjects {
            if t.hasInlineMedia {
                t.updateInlinePlayback(visible: backgroundPlayback ? nil : visible, in: root)
            } else {
                inlineMediaLayers.remove(t)
            }
        }
    }
    let pieCharts = NSHashTable<PieChartLayer>.weakObjects()
    lazy var charts = NSHashTable<ChartLayer>.weakObjects()
    lazy var chartPreviews = NSHashTable<ChartPreviewLayer>.weakObjects()
    private weak var recentChartData: ChartDataCache?

    func resolveChartData(_ cache: ChartDataCache, x: Value, series: Value) -> ChartData {
        let data = cache.resolve(x: x, series: series, sharing: recentChartData)
        recentChartData = cache
        return data
    }
    let glassWaves = NSHashTable<GlassWaveLayer>.weakObjects()
    let fireTimers = NSHashTable<FireTimerLayer>.weakObjects()
    var fireTimersVisible = false {
        didSet {
            guard fireTimersVisible != oldValue else { return }
            for f in fireTimers.allObjects { f.visible = fireTimersVisible }
            for w in glassWaves.allObjects { w.visible = fireTimersVisible }
        }
    }

    func adopt(_ w: GlassWaveLayer) {
        glassWaves.add(w)
        w.frameDriver = hostView as? LoomFrameDriver
        w.visible = fireTimersVisible
    }

    func adopt(_ f: FireTimerLayer) {
        fireTimers.add(f)
        f.view = hostView as? LoomView
        f.visible = fireTimersVisible
    }
    let mediaDust = NSHashTable<LoomMediaDustLayer>.weakObjects()
    let particleEmitters = NSHashTable<LoomEmitterLayer>.weakObjects()
    var dustFrozen = false {
        didSet {
            guard dustFrozen != oldValue else { return }
            for t in spoilerLayers.allObjects { t.dustFrozen = dustFrozen }
            for p in pieCharts.allObjects { p.particlesFrozen = dustFrozen }
            for d in mediaDust.allObjects { d.windowFrozen = dustFrozen }
            for emitter in particleEmitters.allObjects { SpoilerDust.freeze(emitter, dustFrozen) }
        }
    }

    init(theme: LoomTheme, root: CALayer) {
        self.theme = theme
        self.root = root
        LoomCaches.watchMemoryPressure()
    }

    deinit {
        for t in emojiLayers.allObjects { t.dropEmoji() }
        ImageLayer.endRequests(under: root)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        Renderer.dismantle(root)
        for layers in pool.values { layers.forEach(Renderer.dismantle) }
        CATransaction.commit()
    }

    private static func dismantle(_ layer: CALayer) {
        guard let sublayers = layer.sublayers else { return }
        for s in sublayers { dismantle(s) }
        layer.sublayers = nil
    }

    static func needsLayer(_ e: Element) -> Bool {
        switch e.kind {
        case .text, .image, .toggle, .slider, .stepSlider, .media, .progress, .spinner, .scroll, .hscroll, .rect, .circle, .divider, .textField, .scene3D, .particles, .segments, .svg, .radialProgress, .infiniteProgress, .voiceBlob, .pieChart, .searchField, .tokenField, .fireTimer, .timePicker, .waveform, .colorPicker, .codeField, .keyEntry, .chart, .chartPreview, .chartLegend:
            return true
        case .vstack, .hstack, .zstack, .list, .hlist, .grid, .wrap, .button, .fits:
            if e.mayPaint || e.kind == .button { return true }
            return e.style.needsLayer
        case .storyRing, .glassWave:
            return true
        case .spacer, .conditional, .forEach, .group, .bind:
            return false
        }
    }

    private func wantsLayer(_ e: Element, host: CALayer) -> Bool {
        guard e.kind == .media else { return Renderer.needsLayer(e) }
        if activePresentation != nil, composer == nil, nativeKinds.contains(.media), !walkingLifted, !walkingPin, !pinning,
           e.children.isEmpty, !offersHostedLayer(e) {
            return paintsMediaLayer(e)
        }
        guard followsMedia, composer == nil, nativeKinds.contains(.media),
              rowContentID == ObjectIdentifier(host), !walkingLifted, !walkingPin, !pinning,
              let row = e.parent, row.kind == .group, row.children.count == 1, row.style.cube == .null,
              let forEach = row.parent, forEach.isLazy, forEach.stickyRows == nil, forEach.pinnedRow == nil, forEach.style.onMove == nil,
              e.children.isEmpty, !offersHostedLayer(e) else { return true }
        return paintsMediaLayer(e) || e.style.cornerRadius != 0
    }

    private func paintsMediaLayer(_ e: Element) -> Bool {
        let style = e.style
        return style.needsLayer || e.mayPaint || style.hasSurface || style.aboveNatives || style.belowNatives || style.hasStateContent
            || style.mask != .null || style.reveal != .null
    }

    private func layerClass(_ e: Element) -> LoomLayer.Type {
        if hostsNative(e.kind) { return e.kind == .textField ? FieldLayer.self : LoomLayer.self }
        switch e.kind {
        case .text: return e.style.counter.isEmpty ? TextLayer.self : CounterLayer.self
        case .image: return e.style.checkmark.isEmpty ? ImageLayer.self : CheckboxLayer.self
        case .toggle: return ToggleLayer.self
        case .slider, .progress: return BarLayer.self
        case .stepSlider: return StepSliderLayer.self
        case .spinner: return SpinnerLayer.self
        case .radialProgress: return RadialProgressLayer.self
        case .infiniteProgress: return InfiniteProgressLayer.self
        case .voiceBlob: return VoiceBlobLayer.self
        case .waveform: return WaveformLayer.self
        case .storyRing: return StoryRingLayer.self
        case .glassWave: return GlassWaveLayer.self
        case .fireTimer: return FireTimerLayer.self
        case .pieChart: return PieChartLayer.self
        case .chart: return ChartLayer.self
        case .chartPreview: return ChartPreviewLayer.self
        case .chartLegend: return ChartLegendLayer.self
        case .scroll, .hscroll: return ScrollLayer.self
        case .segments: return SegmentsLayer.self
        case .colorPicker: return ColorPickerLayer.self
        case .timePicker: return TimePickerLayer.self
        case .codeField: return CodeFieldLayer.self
        case .keyEntry: return KeyEntryLayer.self
        default: return LoomLayer.self
        }
    }

    func takeViewportImage(_ id: ObjectIdentifier) -> ViewportImage? {
        var all: [ObjectIdentifier: ViewportImage] = [:]
        swap(&all, &viewportImages)
        let taken = all.removeValue(forKey: id)
        swap(&all, &viewportImages)
        return taken
    }

    func noteWalkedControl(_ id: ObjectIdentifier) {
        var walked = Set<ObjectIdentifier>()
        swap(&walked, &walkedControls)
        walked.insert(id)
        swap(&walked, &walkedControls)
    }

    func setSprite(_ id: ObjectIdentifier, _ e: Element?) {
        var all: [ObjectIdentifier: Element] = [:]
        swap(&all, &sprites)
        all[id] = e
        swap(&all, &sprites)
    }

    func pinOffset(_ id: ObjectIdentifier) -> CGFloat? {
        let offsets = pinOffsets
        return offsets[id]
    }

    func setPinOffset(_ id: ObjectIdentifier, _ y: CGFloat) {
        var offsets: [ObjectIdentifier: CGFloat] = [:]
        swap(&offsets, &pinOffsets)
        offsets[id] = y
        swap(&offsets, &pinOffsets)
    }

    func clearPinOffsets() {
        var offsets: [ObjectIdentifier: CGFloat] = [:]
        swap(&offsets, &pinOffsets)
        offsets.removeAll(keepingCapacity: true)
        swap(&offsets, &pinOffsets)
    }

    func setScroll(_ id: ObjectIdentifier, _ e: Element?) {
        var all: [ObjectIdentifier: Element] = [:]
        swap(&all, &scrolls)
        all[id] = e
        swap(&all, &scrolls)
    }

    private var reuseStamp: Float = 0

    private func takePooled(_ id: ObjectIdentifier) -> LoomLayer? {
        var all: [ObjectIdentifier: [LoomLayer]] = [:]
        swap(&all, &pool)
        let l = all[id]?.popLast()
        swap(&all, &pool)
        return l
    }

    private func pooledCount(_ id: ObjectIdentifier) -> Int {
        let all = pool
        return all[id]?.count ?? 0
    }

    private func dequeue(_ type: LoomLayer.Type) -> LoomLayer {
        let id = ObjectIdentifier(type)
        if !pool.isEmpty, let l = takePooled(id) {
            reuseStamp = reuseStamp < 1_000_000 ? reuseStamp + 1 : 1
            l.minificationFilterBias = reuseStamp
            if l.contentsScale != scale { l.contentsScale = scale }
            if l.rasterSpace !== space { l.rasterSpace = space }
            switch id {
            case ObjectIdentifier(PieChartLayer.self):
                let pie = l as! PieChartLayer
                pieCharts.add(pie)
                pie.particlesFrozen = dustFrozen
            case ObjectIdentifier(ChartLayer.self):
                let chart = l as! ChartLayer
                chart.frameDriver = hostView as? LoomFrameDriver
                charts.add(chart)
            case ObjectIdentifier(ChartPreviewLayer.self):
                let preview = l as! ChartPreviewLayer
                chartPreviews.add(preview)
            case ObjectIdentifier(FireTimerLayer.self):
                adopt(l as! FireTimerLayer)
            case ObjectIdentifier(GlassWaveLayer.self):
                (l as? GlassWaveLayer).map(adopt)
            default:
                break
            }
            if collectsCreated { createdSincePause.append(l) }
            return l
        }
        createdLayers += 1
        let l: LoomLayer
        switch id {
        case ObjectIdentifier(TextLayer.self): l = TextLayer()
        case ObjectIdentifier(FlatLayer.self): l = FlatLayer()
        case ObjectIdentifier(LoomLayer.self): l = LoomLayer()
        case ObjectIdentifier(ImageLayer.self):
            let image = ImageLayer()
            image.imageRenderer = self
            l = image
        case ObjectIdentifier(CounterLayer.self): l = CounterLayer()
        case ObjectIdentifier(ToggleLayer.self): l = ToggleLayer()
        case ObjectIdentifier(CheckboxLayer.self): l = CheckboxLayer()
        case ObjectIdentifier(BarLayer.self): l = BarLayer(); revivableLayers.add(l)
        case ObjectIdentifier(StepSliderLayer.self): l = StepSliderLayer()
        case ObjectIdentifier(SpinnerLayer.self): l = SpinnerLayer()
        case ObjectIdentifier(RadialProgressLayer.self): l = RadialProgressLayer(); revivableLayers.add(l)
        case ObjectIdentifier(InfiniteProgressLayer.self): l = InfiniteProgressLayer(); revivableLayers.add(l)
        case ObjectIdentifier(VoiceBlobLayer.self): l = VoiceBlobLayer()
        case ObjectIdentifier(WaveformLayer.self): l = WaveformLayer()
        case ObjectIdentifier(StoryRingLayer.self):
            let ring = StoryRingLayer()
            #if (DEBUG || LOOM_BENCH) && os(macOS)
            ring.gpuiView = hostView as? LoomView
            #endif
            l = ring
        case ObjectIdentifier(GlassWaveLayer.self):
            let wave = GlassWaveLayer()
            adopt(wave)
            l = wave
        case ObjectIdentifier(FireTimerLayer.self):
            let timer = FireTimerLayer()
            adopt(timer)
            l = timer
        case ObjectIdentifier(PieChartLayer.self):
            let pie = PieChartLayer()
            pieCharts.add(pie)
            pie.particlesFrozen = dustFrozen
            l = pie
        case ObjectIdentifier(ChartLayer.self):
            let chart = ChartLayer()
            chart.chartRenderer = self
            chart.frameDriver = hostView as? LoomFrameDriver
            charts.add(chart)
            l = chart
        case ObjectIdentifier(ChartPreviewLayer.self):
            let preview = ChartPreviewLayer()
            preview.chartRenderer = self
            chartPreviews.add(preview)
            l = preview
        case ObjectIdentifier(ChartLegendLayer.self): l = ChartLegendLayer()
        case ObjectIdentifier(ScrollLayer.self):
            let scroll = ScrollLayer()
            scroll.scrollerInsets = scrollerInsets
            l = scroll
        case ObjectIdentifier(SegmentsLayer.self): l = SegmentsLayer()
        case ObjectIdentifier(ColorPickerLayer.self): l = ColorPickerLayer()
        case ObjectIdentifier(TimePickerLayer.self):
            let picker = TimePickerLayer()
            picker.view = hostView as? LoomView
            l = picker
        case ObjectIdentifier(CodeFieldLayer.self):
            let field = CodeFieldLayer()
            field.view = hostView as? LoomView
            l = field
        case ObjectIdentifier(KeyEntryLayer.self):
            let entry = KeyEntryLayer()
            entry.view = hostView as? LoomView
            l = entry
        case ObjectIdentifier(FieldLayer.self): l = FieldLayer()
        default: l = LoomLayer()
        }
        l.contentsScale = scale
        l.rasterSpace = space
        l.followHub = followHub
        if collectsCreated { createdSincePause.append(l) }
        return l
    }

    private func unpause(within l: CALayer) {
        if pausedLayers.contains(l) {
            LoomView.reset(l)
            pausedLayers.remove(l)
        }
        for sub in l.sublayers ?? [] where (sub as? LoomLayer)?.owner == nil { unpause(within: sub) }
        if let mask = l.mask { unpause(within: mask) }
    }

    private func recycle(_ l: LoomLayer) {
        l.themeBits = []
        if pausedLayers.count > 0 { unpause(within: l) }
        if !viewportImages.isEmpty, takeViewportImage(ObjectIdentifier(l)) != nil { Renderer.resetViewport(l) }
        if LoomLayerRedirects.isClass(l, PieChartLayer.self), let p = l as? PieChartLayer { pieCharts.remove(p) }
        let kind = l.owner?.kind
        if let gap = reorderGap, gap.superlayer === l { gap.removeFromSuperlayer() }
        l.removeFromSuperlayer()
        let sliced = l.slicedImageMask
        if sliced != nil || (l.modelHasMask && l.mask is LoomCaptureMask.Placeholder) {
            LoomCaptureMask.setRequest(nil, on: l)
            l.mask = nil
            if let sliced { spareSlicedMask(sliced) }
        }
        if l.revealFlash != nil {
            l.sublayers?.filter { $0.name == LoomView.revealFlashName }.forEach { $0.removeFromSuperlayer() }
            l.revealFlash = nil
        }
        l.owner = nil
        switch kind {
        case .chart:
            if let chart = l as? ChartLayer {
                charts.remove(chart)
                chart.reset()
            }
        case .chartPreview:
            if let preview = l as? ChartPreviewLayer {
                chartPreviews.remove(preview)
                preview.reset()
            }
        case .chartLegend:
            (l as? ChartLegendLayer)?.reset()
        default:
            break
        }
        if l.keyframes != nil, l.mask is LoomRevealMask { l.mask = nil }
        if l.sampledTrack != nil { sampled.cancel(l) }
        l.keyframes = nil
        l.curve = nil
        if l.isHidden { l.isHidden = false; LoomLayer.geometryGeneration &+= 1 }
        if l.hostedKey != nil { unhost(l) }
        if let h = l.surface?.hostedGlass {
            recycleHostedGlass(h)
            l.surface?.hostedGlass = nil
        }
        if let g = l.surface?.glassGroup {
            recycleGlassGroup(g)
            l.surface?.glassGroup = nil
        }
        if l.groupBackground != nil || (l.modelHasMask && l.mask is LoomGroupMask) {
            if l.mask is LoomGroupMask { l.mask = nil }
            l.sublayers?.first { $0 is LoomGroupBand }?.removeFromSuperlayer()
            l.groupBackground = nil
        }
        if let b = l as? BarLayer { b.resetLinear() }
        if let sg = l as? SegmentsLayer {
            sg.reset()
            segmentsCount -= 1
        }
        if let picker = l as? ColorPickerLayer {
            picker.reset()
            colorPickersCount -= 1
        }
        if let picker = l as? TimePickerLayer {
            picker.reset()
            timePickersCount -= 1
        }
        if let field = l as? CodeFieldLayer {
            field.reset()
            codeFieldsCount -= 1
        }
        if let entry = l as? KeyEntryLayer {
            entry.reset()
            keyEntriesCount -= 1
        }
        if let f = l as? FlatLayer { f.clearOverlays() }
        if let i = l as? ImageLayer {
            i.sublayers?.first(where: { $0.name == ImageLayer.placeholderName })?.removeFromSuperlayer()
            if i.swapFade == 0, let key = i.sourceKey, let contents = i.contents, let source = i.source, source === images {
                let identity = ImageHandoffKey(key, source: source)
                if let previous = imageHandoff.updateValue((key, contents), forKey: identity), previous.key != key {
                    imageVariants[previous.key] = previous.contents
                }
            }
            i.reset()
        }
        let id = ObjectIdentifier(type(of: l))
        guard pooledCount(id) < 128, !(l is ScrollLayer) else {
            LoomFrameCommit.retire(l)
            if l.themeSlot >= 0 { unbindTheme(l) }
            return
        }
        l.removeAllAnimations()
        l.mayMove = false
        if l.modelZPosition != 0 { l.zPosition = 0 }
        if !CATransform3DIsIdentity(l.transform) { l.transform = CATransform3DIdentity }
        l.pressTransform = nil
        if l.modelOpacity != 1 { l.opacity = 1 }
        if l.shader != nil || l.backgroundColor != nil { l.backgroundColor = nil }
        if l.shader != nil || l.borderWidth != 0 { l.borderWidth = 0 }
        if l.modelShadowOpacity != 0 { l.shadowOpacity = 0 }
        if l.modelCornerRadius != 0 { l.cornerRadius = 0 }
        if l.modelMasksToBounds { l.masksToBounds = false }
        l.zIndexed = false
        let edges: CAEdgeAntialiasingMask = l is ImageLayer || l is CheckboxLayer ? [] : [.layerLeftEdge, .layerRightEdge, .layerBottomEdge, .layerTopEdge]
        if l.edgeAntialiasingMask != edges { l.edgeAntialiasingMask = edges }
        if l.drawnBox != nil { l.drawnBox = nil; l.contents = nil; l.contentsGravity = .resize; l.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1) }
        resetEffects(l)
        if id != ObjectIdentifier(LoomLayer.self) && id != ObjectIdentifier(ImageLayer.self) {
            switch l {
            case let t as TextLayer: t.reset()
            case let f as FlatLayer:
                LoomRetiredContents.retire(f)
                f.contents = nil
                f.generation += 1
            case let c as CounterLayer: c.reset()
            case let s as SpinnerLayer: s.reset()
            case let t as ToggleLayer: t.reset()
            case let t as StepSliderLayer: t.reset()
            case let c as CheckboxLayer: c.reset()
            case let r as RadialProgressLayer: r.reset()
            case let r as InfiniteProgressLayer: r.reset()
            case let v as VoiceBlobLayer: v.reset()
            case let w as WaveformLayer: w.reset()
            case let r as StoryRingLayer: r.reset()
            case let w as GlassWaveLayer:
                w.reset()
                glassWaves.remove(w)
            case let f as FireTimerLayer:
                f.reset()
                fireTimers.remove(f)
            case let r as PieChartLayer: r.reset()
            case let f as FieldLayer: f.clearPreview()
            default: break
            }
        }
        var all: [ObjectIdentifier: [LoomLayer]] = [:]
        swap(&all, &pool)
        all[id, default: []].append(l)
        swap(&all, &pool)
    }

    func respace(_ rootElement: Element) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        TextRasterizer.shared.beginSync()
        FlatRasterizer.shared.beginSync()
        func visit(_ e: Element) {
            let l = e.renderObject as? LoomLayer
            if let l, l.rasterSpace !== space {
                l.rasterSpace = space
                switch l {
                case let f as FlatLayer:
                    f.paint(Flattener.plan(e, theme: theme, scale: scale, interfaceScale: interfaceScale, text: textSystem, lift: isSourceImage), size: f.bounds.size, scale: scale, async: false)
                case let c as CounterLayer:
                    c.rerasterize()
                case is TextLayer:
                    l.configure(e, theme: theme)
                case is ImageLayer where e.style.mask == LoomRasterSpace.thumb:
                    l.configure(e, theme: theme)
                default:
                    break
                }
            }
            for c in e.children { visit(c) }
            if let l, e.style.mask == LoomRasterSpace.group { applyGroup(e, l) }
        }
        visit(rootElement)
        FlatRasterizer.shared.endSync()
        TextRasterizer.shared.endSync()
        TextRasterizer.shared.flushBatch()
        CATransaction.commit()
    }

    private func detachKeepingSourceImages(_ e: Element) {
        if e.renderObject is ImageLayer, isSourceImage(e) { return }
        guard images != nil else {
            detach(e)
            return
        }
        detachFromBlendingGlassTree(e)
        detachNode(e)
        for c in e.children { detachKeepingSourceImages(c) }
    }

    private func unbindControl(_ e: Element) {
        if e.kind == .media {
            let id = ObjectIdentifier(e)
            mediaFrames[id] = nil
            controls[id] = nil
        } else if e.kind == .textField || hostsNative(e.kind) {
            controls[ObjectIdentifier(e)] = nil
        }
    }

    func detach(_ e: Element, preserveBlendingGlassContext: Bool = false) {
        if hostsLeaveTheirTree { LoomLayer.geometryGeneration &+= 1 }
        if !preserveBlendingGlassContext { detachFromBlendingGlassTree(e) }
        detachNode(e)
        for c in e.children { detach(c) }
    }

    private static let layoutAnimationKeys: Set<String> = [
        "position", "bounds", "transform", "contents", "opacity", "appear", listMoveEntrance,
        LoomRowMotion.positionKey, LoomRowMotion.boundsKey, LoomRowMotion.innerKey, LoomRowMotion.enterKey
    ]

    func rescale(_ e: Element) {
        if let layer = e.renderObject as? LoomLayer {
            for key in layer.animationKeys() ?? [] where key.hasPrefix(Self.residualPrefix) || Self.layoutAnimationKeys.contains(key) {
                layer.removeAnimation(forKey: key)
            }
            if layer.mask?.name == LoomRowMotion.clipKey { layer.mask = nil }
            if let scroll = layer as? ScrollLayer {
                scroll.cancelReveal()
                scroll.dropResiduals()
            }
            layer.contentsScale = scale
            e.dirty.insert(.paint)
        }
        e.touched = true
        for child in e.children { rescale(child) }
    }

    private func detachNode(_ e: Element) {
        detaches &+= 1
        if e.kind == .scroll { setScroll(ObjectIdentifier(e), nil) }
        if let l = e.renderObject as? LoomLayer {
            if let group = l.surface?.glassGroup, group.blends {
                recycleGlassGroup(group, reattachMembers: false)
                l.surface?.glassGroup = nil
            }
            recycle(l)
            liveLayers -= 1
            e.renderObject = nil
        }
        unbindControl(e)
        if e.kind == .particles { setSprite(ObjectIdentifier(e), nil) }
        e.touched = true
        e.rendered = false
    }

    private func transitionHost(_ e: Element) -> (LoomLayer, Element)? {
        var top: CALayer?
        func find(_ x: Element) {
            if top != nil { return }
            if let l = x.renderObject as? LoomLayer, l.superlayer != nil { top = l; return }
            x.children.forEach(find)
        }
        find(e)
        guard let host = top?.superlayer as? LoomLayer, let owner = host.owner, owner.kind != .text, !owner.style.contentTransition.isEmpty else { return nil }
        return (host, owner)
    }

    static func containerTransition(_ e: Element) -> CATransition {
        let t = CATransition()
        let transition = e.style.contentTransition
        t.duration = transition == "flipOrFade" ? 0.2 : (e.style.animation > 0 ? e.style.animation : 0.18)
        if transition != "fadeWithDefaultTiming" {
            t.timingFunction = CAMediaTimingFunction(name: .easeOut)
        }
        switch transition {
        case "pushFromLeft":
            t.type = .push
            t.subtype = e.rightToLeft ? .fromRight : .fromLeft
        case "pushFromRight":
            t.type = .push
            t.subtype = e.rightToLeft ? .fromLeft : .fromRight
        case "moveInFromTop":
            t.type = .moveIn
            t.subtype = .fromTop
        default:
            t.type = .fade
        }
        return t
    }

    static func appearKind(_ transition: String) -> Substring {
        guard let bar = transition.firstIndex(of: "|") else { return Substring(transition) }
        return transition[..<bar]
    }

    static func timed(_ kind: Substring) -> (kind: Substring, duration: Double?, curve: Substring?) {
        guard let slash = kind.firstIndex(of: "/") else { return (kind, nil, nil) }
        let rest = kind[kind.index(after: slash)...]
        guard let second = rest.firstIndex(of: "/") else { return (kind[..<slash], Double(rest), nil) }
        let curve = rest[rest.index(after: second)...]
        return (kind[..<slash], Double(rest[..<second]), sideCurveNames.contains(String(curve)) ? curve : nil)
    }

    static let sideCurveNames: Set<String> = ["linear", "easeIn", "easeOut", "easeOutCirc", "easeInOut", "spring"]

    static func sideCurve(_ kind: Substring) -> Substring? {
        timed(LoomBlur.transition(kind).kind).curve
    }

    static func sideTiming(_ curve: Substring?) -> CAMediaTimingFunction? {
        switch curve {
        case "linear"?: return CAMediaTimingFunction(name: .linear)
        case "easeIn"?: return CAMediaTimingFunction(name: .easeIn)
        case "easeOut"?: return CAMediaTimingFunction(name: .easeOut)
        case "easeOutCirc"?: return LoomEasing.easeOutCirc
        case "easeInOut"?: return CAMediaTimingFunction(name: .easeInEaseOut)
        default: return nil
        }
    }

    static func sideOpacity(from: Float?, to: Float?, curve: Substring?, duration: Double, timing: CAMediaTimingFunction) -> CABasicAnimation {
        let a: CABasicAnimation
        if curve == "spring" {
            let s = CASpringAnimation(keyPath: "opacity")
            s.mass = 3
            s.stiffness = 1000
            s.damping = 500
            s.duration = 0.5
            s.timingFunction = CAMediaTimingFunction(name: .linear)
            s.speed = Float(0.5 / max(0.001, duration))
            a = s
        } else {
            a = CABasicAnimation(keyPath: "opacity")
            a.duration = duration
            a.timingFunction = timing
        }
        a.fromValue = from
        a.toValue = to
        return a
    }

    static func motion(_ kind: Substring, owner: Element) -> (kind: Substring, duration: Double, timing: CAMediaTimingFunction) {
        let (name, duration, curve) = timed(LoomBlur.transition(kind).kind)
        let timing = sideTiming(curve)
        guard let duration else { return (name, isSoft(name) ? 0.3 : motionDuration(owner), timing ?? motionTiming(owner)) }
        return (name, duration, timing ?? CAMediaTimingFunction(name: .easeInEaseOut))
    }

    static func scaled(_ kind: Substring) -> (name: Substring, scale: CGFloat?) {
        guard let at = kind.firstIndex(of: "@") else { return (kind, nil) }
        return (kind[..<at], Double(kind[kind.index(after: at)...]).map { CGFloat($0) })
    }

    static func exitKind(_ e: Element) -> Substring? {
        let t = e.style.transition
        if t == "none" { return "none" }
        guard let bar = t.firstIndex(of: "|") else { return nil }
        let kind = t[t.index(after: bar)...]
        return kind.isEmpty ? nil : kind
    }

    static func hasExit(_ e: Element) -> Bool {
        if exitKind(e) != nil { return true }
        if let l = e.renderObject as? LoomLayer, l.superlayer != nil { return false }
        return e.children.contains(where: hasExit)
    }

    private static func exitOwner(_ owner: Element?, root: Element) -> Element? {
        var current = owner
        while let x = current {
            if exitKind(x) != nil { return x }
            if x === root { return nil }
            current = x.parent
        }
        return nil
    }

    static func motionDuration(_ e: Element) -> Double {
        e.style.animation > 0 ? e.style.animation : 0.2
    }

    static func motionTiming(_ e: Element) -> CAMediaTimingFunction {
        switch e.style.animationCurve?.kind {
        case let .timing(name)?: return LoomCurve.standard.timingFunction(name)
        case let .bezier(a, b, c, d)?: return CAMediaTimingFunction(controlPoints: Float(a), Float(b), Float(c), Float(d))
        default: return CAMediaTimingFunction(name: .easeInEaseOut)
        }
    }

    static func isSoft(_ kind: Substring) -> Bool {
        let name = scaled(kind).name
        return name == "softGrow" || name == "softGrowHold" || name == "softShrink" || name == "nativeSoftGrow" || name == "nativeSoftShrink"
    }

    static func softScaleAnimation(from: CGFloat, to: CGFloat, duration: Double) -> CABasicAnimation {
        let s = CASpringAnimation(keyPath: "transform.scale")
        s.mass = 3
        s.stiffness = 1000
        s.damping = 500
        s.duration = 0.5
        s.timingFunction = CAMediaTimingFunction(name: .linear)
        s.speed = Float(0.5 / duration)
        s.fromValue = from
        s.toValue = to
        return s
    }

    static func softFade(from: Float, to: Float) -> CABasicAnimation {
        let o = CABasicAnimation(keyPath: "opacity")
        o.fromValue = from
        o.toValue = to
        o.duration = 0.2
        o.timingFunction = CAMediaTimingFunction(name: .easeOut)
        return o
    }

    static func scaleAnimation(from: CGFloat, to: CGFloat, spring: Bool, duration: Double, timing: CAMediaTimingFunction) -> CABasicAnimation {
        let a: CABasicAnimation
        if spring {
            let s = CASpringAnimation(keyPath: "transform.scale")
            s.mass = 5
            s.stiffness = 900
            s.damping = 88
            s.duration = s.settlingDuration
            s.speed = Float(s.settlingDuration / duration)
            a = s
        } else {
            a = CABasicAnimation(keyPath: "transform.scale")
            a.duration = duration
            a.timingFunction = timing
        }
        a.fromValue = from
        a.toValue = to
        return a
    }

    private typealias RetiringMasks = [(owner: LoomLayer, mask: LoomSlicedImageMask)]

    private static func finishRetirementInFrame(_ layer: LoomLayer, masks: RetiringMasks) {
        let finish = { Renderer.finishRetirement(layer, masks: masks) }
        if !LoomFrameCommit.inNextFrame(finish) { finish() }
    }

    private static func finishRetirement(_ layer: LoomLayer, masks: RetiringMasks) {
        guard layer.owner == nil else { return }
        ImageLayer.endRequests(under: layer)
        layer.removeFromSuperlayer()
        for (owner, mask) in masks where owner.owner == nil && owner.slicedImageMask === mask {
            owner.mask = nil
        }
    }

    private func exit(_ l: LoomLayer, kind side: Substring, owner: Element, masks: RetiringMasks) {
        if side == "none" {
            Renderer.finishRetirement(l, masks: masks)
            return
        }
        let (kind, duration, timing) = Renderer.motion(side, owner: owner)
        noteSinkingExit(l, side: side, owner: owner)
        let (slideName, slideDistance) = Renderer.scaled(kind)
        if let slide = LoomSlide(slideName) {
            let spring = Renderer.sideCurve(side) == "spring"
            let offset = slide.offset(distance: slideDistance, size: l.bounds.size, flipped: true)
            let move = LoomSlide.position(from: .zero, to: offset, spring: spring, duration: duration, timing: timing)
            move.fillMode = .forwards
            move.isRemovedOnCompletion = false
            CATransaction.begin()
            CATransaction.setCompletionBlock { Renderer.finishRetirementInFrame(l, masks: masks) }
            l.add(move, forKey: slide.fade ? "retireSlide" : "retire")
            if slide.fade {
                l.add(Renderer.sideOpacity(from: l.presentation()?.opacity ?? l.opacity, to: 0, curve: nil, duration: duration, timing: LoomSlide.fadeTiming(spring: spring, timing: timing)), forKey: "retire")
                l.opacity = 0
            }
            l.animating = false
            CATransaction.commit()
            return
        }
        let soft = Renderer.isSoft(kind)
        let from = l.presentation()?.opacity ?? l.opacity
        let o = soft ? Renderer.softFade(from: from, to: 0) : Renderer.sideOpacity(from: from, to: 0, curve: Renderer.sideCurve(side), duration: duration, timing: timing)
        CATransaction.begin()
        CATransaction.setCompletionBlock { Renderer.finishRetirementInFrame(l, masks: masks) }
        l.add(o, forKey: "retire")
        let (name, target) = Renderer.scaled(kind)
        if name == "softShrink" || name == "nativeSoftShrink" {
            let scale = Renderer.softScaleAnimation(from: 1, to: target ?? 0.1, duration: duration)
            scale.fillMode = .forwards
            scale.isRemovedOnCompletion = false
            l.add(scale, forKey: "retireScale")
        } else if name == "shrink" || name == "springShrink" {
            let scale = Renderer.scaleAnimation(from: 1, to: target ?? 0.2, spring: name == "springShrink", duration: duration, timing: timing)
            scale.fillMode = .forwards
            scale.isRemovedOnCompletion = false
            l.add(scale, forKey: "retireScale")
        }
        if let shift = Renderer.transitionOffset(side), shift != .zero {
            let drift = CABasicAnimation(keyPath: "position")
            drift.fromValue = NSValue(point: .zero)
            drift.toValue = NSValue(point: NSPoint(x: shift.x, y: shift.y))
            drift.isAdditive = true
            drift.duration = duration
            drift.timingFunction = timing
            drift.fillMode = .forwards
            drift.isRemovedOnCompletion = false
            l.add(drift, forKey: "retireDrift")
        }
        exitBlur(l, kind: side, duration: duration, timing: timing)
        l.animating = false
        l.opacity = 0
        CATransaction.commit()
    }

    static func ownFade(_ e: Element) -> LoomCurve? {
        guard let c = e.style.animationCurve, e.style.transition == "fade" || e.style.transition == "opacity" else { return nil }
        return c
    }

    private static let listMoveEntrance = "loom.listMove.enter"

    static func fadeInListMove(_ layer: CALayer, curve: LoomCurve) {
        if (layer.animation(forKey: "appear") as? CABasicAnimation)?.keyPath == "opacity" {
            layer.removeAnimation(forKey: "appear")
        }
        let fade = curve.animation(keyPath: "opacity", from: 0, to: layer.opacity)
        fade.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil)
        layer.add(fade, forKey: listMoveEntrance)
    }

    private static func fadeOutListMove(_ layer: CALayer, curve: LoomCurve, scrollShift: CGFloat = 0) -> CAAnimation {
        let presented = layer.presentation()
        let opacity: Float
        if let entrance = layer.animation(forKey: listMoveEntrance) as? CABasicAnimation,
           let to = entrance.toValue as? NSNumber {
            let elapsed = layer.convertTime(CACurrentMediaTime(), from: nil) - entrance.beginTime
            opacity = to.floatValue * Float(LoomResidualCurve.progress(entrance, elapsed: elapsed))
            layer.removeAnimation(forKey: listMoveEntrance)
        } else {
            opacity = presented?.opacity ?? layer.opacity
        }
        let position = presented?.position ?? layer.position
        for key in layer.animationKeys() ?? [] where (layer.animation(forKey: key) as? CAPropertyAnimation)?.keyPath == "position" {
            layer.removeAnimation(forKey: key)
        }
        CATransaction.setDisableActions(true)
        let content = layer.superlayer
        let shiftedWithContent = content.map { ScrollLayer.holding($0) != nil } ?? false
        layer.position = CGPoint(x: position.x, y: position.y + (shiftedWithContent ? 0 : scrollShift))
        return curve.animation(keyPath: "opacity", from: opacity, to: 0)
    }

    private static func blurredExits(under root: Element, tops: [LoomLayer], exits: [(Substring, Element)?]) -> [(layer: LoomLayer, top: LoomLayer, kind: Substring, owner: Element)] {
        var found: [(layer: LoomLayer, top: LoomLayer, kind: Substring, owner: Element)] = []
        func visit(_ x: Element) {
            for child in x.children {
                guard let layer = child.renderObject as? LoomLayer, layer.superlayer != nil else {
                    visit(child)
                    continue
                }
                if !tops.contains(where: { $0 === layer }), let kind = exitKind(child), kind.contains("+lift"), LoomBlur.transition(kind).radius != nil,
                   let index = tops.firstIndex(where: { top in var up: CALayer? = layer.superlayer; while let l = up { if l === top { return true }; up = l.superlayer }; return false }),
                   let exit = exits[index], exit.0 != "none" {
                    found.append((layer, tops[index], kind, child))
                    continue
                }
                visit(child)
            }
        }
        visit(root)
        return found
    }

    private var pendingGhosts: [Value: CALayer] = [:]
    var pendingSinks: [(LoomLayer, String)] = []
    private var ghostClips: [CALayer] = []

    func applyGhostClips(for duration: Double) {
        let clips = ghostClips.filter { !$0.masksToBounds }
        ghostClips.removeAll()
        guard !clips.isEmpty else { return }
        for l in clips { l.masksToBounds = true }
        let held = clips.map { GhostClip(layer: $0) }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            for clip in held { clip.layer?.masksToBounds = false }
        }
    }

    private struct GhostClip {
        weak var layer: CALayer?
    }

    func ghostRow(_ row: Element, key: Value) {
        guard key != .null, pendingGhosts[key] == nil else { return }
        var tops: [LoomLayer] = []
        func collect(_ x: Element) {
            if let l = x.renderObject as? LoomLayer, l.superlayer != nil { tops.append(l); return }
            x.children.forEach(collect)
        }
        collect(row)
        guard tops.count == 1, let top = tops.first, let host = top.superlayer, let ghost = snapshot(top) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        host.insertSublayer(ghost, above: top)
        ghost.contentsGravity = ghost.contentsAreFlipped() ? .bottom : .top
        CATransaction.commit()
        pendingGhosts[key] = ghost
        retire(row, ghost: true)
    }

    private func snapshot(_ l: CALayer) -> CALayer? {
        let size = l.bounds.size
        guard size.width >= 1, size.height >= 1 else { return nil }
        let scale = max(1, hostView?.window?.loomRasterScale ?? 2)
        guard let image = LoomRaster.capture(l, size: size, scale: scale, flipped: l.contentsAreFlipped(), pixelLimit: Renderer.ghostPixelLimit) else { return nil }
        let ghost = CALayer()
        ghost.contents = image
        ghost.contentsScale = scale
        ghost.frame = l.frame
        ghost.zPosition = 1
        ghost.masksToBounds = true
        return ghost
    }

    private static let ghostPixelLimit = 2048 * 2048

    func dropPendingGhosts() {
        for ghost in pendingGhosts.values { ghost.removeFromSuperlayer() }
        pendingGhosts.removeAll()
    }

    private static func ghostFade(from: Float, to: Float, start: Double, end: Double, duration: Double) -> CAAnimation {
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [from, from, to, to]
        fade.keyTimes = [0, NSNumber(value: start), NSNumber(value: end), 1]
        fade.duration = duration
        fade.calculationMode = .linear
        return fade
    }

    private func ghostRowKey(_ e: Element) -> Value {
        var row = e
        while let parent = row.parent, !parent.isLazy { row = parent }
        return row.parent?.isLazy == true ? row.key : .null
    }

    private func morphGhost(_ ghost: CALayer, into l: CALayer, from: CGPoint, oldSize: CGSize, to center: CGPoint, size: CGSize) {
        let grows = size.height > oldSize.height
        if grows { ghostClips.append(l) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ghost.bounds = CGRect(origin: .zero, size: size)
        ghost.position = center
        addResidual(ghost, from: from, to: center, oldSize: oldSize, newSize: size, curve: structuralCurve)
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak ghost] in ghost?.removeFromSuperlayer() }
        ghost.add(Renderer.ghostFade(from: ghost.opacity, to: 0, start: grows ? 0 : 0.45, end: grows ? 0.2 : 1, duration: animation), forKey: "ghostRetire")
        ghost.opacity = 0
        l.add(Renderer.ghostFade(from: 0, to: l.opacity, start: grows ? 0.08 : 0.3, end: grows ? 0.4 : 0.75, duration: animation), forKey: "ghostAppear")
        CATransaction.commit()
        CATransaction.commit()
    }

    private func retire(_ e: Element, crossfade: LoomCurve? = nil, scrollShift: CGFloat = 0, ghost: Bool = false) {
        let own = Renderer.ownFade(e)
        let fades = animation > 0 || own != nil
        var tops: [LoomLayer] = []
        func collect(_ x: Element) {
            if let l = x.renderObject as? LoomLayer, l.superlayer != nil { tops.append(l); return }
            x.children.forEach(collect)
        }
        collect(e)
        let exits: [(Substring, Element)?] = tops.map { l in
            Renderer.exitOwner(l.owner, root: e).flatMap { o in Renderer.exitKind(o).map { ($0, o) } }
        }
        let blurredExits = crossfade == nil && !ghost && LoomExitLifting.used ? Renderer.blurredExits(under: e, tops: tops, exits: exits) : []
        let liftedLayers = Set(blurredExits.map { ObjectIdentifier($0.layer) })
        var retiringMasks: [ObjectIdentifier: RetiringMasks] = [:]
        func unbind(_ x: Element, under parent: ObjectIdentifier? = nil) {
            detachFromBlendingGlassTree(x)
            if x.kind == .scroll { setScroll(ObjectIdentifier(x), nil) }
            let layer = x.renderObject as? LoomLayer
            var top = parent
            if let l = layer {
                if (top == nil && l.superlayer != nil) || liftedLayers.contains(ObjectIdentifier(l)) { top = ObjectIdentifier(l) }
                if l.themeSlot >= 0 { unbindTheme(l) }
                if let member = l.surface?.hostedGlass, member.group?.owner?.blends == true {
                    retireBlendingGlass(member, element: x, root: e)
                    l.surface?.hostedGlass = nil
                }
                let mask = l.slicedImageMask
                if mask != nil || (l.modelHasMask && l.mask is LoomCaptureMask.Placeholder) {
                    LoomCaptureMask.setRequest(nil, on: l)
                }
                if let mask {
                    l.owner = nil
                    if let top {
                        retiringMasks[top, default: []].append((l, mask))
                    } else {
                        l.mask = nil
                        spareSlicedMask(mask)
                    }
                }
                liveLayers -= 1
                x.renderObject = nil
            }
            unbindControl(x)
            if x.kind == .particles { setSprite(ObjectIdentifier(x), nil) }
            x.touched = true
            x.rendered = false
            for child in x.children { unbind(child, under: top) }
            if let group = layer?.surface?.glassGroup, group.blends {
                recycleGlassGroup(group, reattachMembers: false)
                layer?.surface?.glassGroup = nil
            }
        }
        unbind(e)
        if ghost {
            for l in tops {
                l.owner = nil
                Renderer.finishRetirement(l, masks: retiringMasks.removeValue(forKey: ObjectIdentifier(l)) ?? [])
            }
            return
        }
        for lifted in blurredExits {
            guard let host = lifted.top.superlayer else { continue }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let center = host.convert(lifted.layer.position, from: lifted.layer.superlayer)
            lifted.layer.removeFromSuperlayer()
            lifted.layer.position = center
            lifted.layer.owner = nil
            host.addSublayer(lifted.layer)
            CATransaction.commit()
            self.exit(lifted.layer, kind: lifted.kind, owner: lifted.owner, masks: retiringMasks.removeValue(forKey: ObjectIdentifier(lifted.layer)) ?? [])
        }
        for (l, exit) in zip(tops, exits) {
            l.owner = nil
            let masks = retiringMasks.removeValue(forKey: ObjectIdentifier(l)) ?? []
            if crossfade == nil, let (kind, owner) = exit {
                self.exit(l, kind: kind, owner: owner, masks: masks)
                continue
            }
            if !fades {
                Renderer.finishRetirement(l, masks: masks)
                continue
            }
            let fade: CAAnimation
            CATransaction.begin()
            if let crossfade {
                fade = Self.fadeOutListMove(l, curve: crossfade, scrollShift: scrollShift)
            } else if let own = own {
                fade = own.animation(keyPath: "opacity", from: l.opacity, to: 0)
            } else {
                let linear = CABasicAnimation(keyPath: "opacity")
                linear.fromValue = l.opacity
                linear.toValue = 0
                linear.duration = quietAppears ? min(animation, Renderer.quietRetire) : animation
                if quietAppears { l.zPosition = -1 }
                fade = linear
            }
            CATransaction.setCompletionBlock { Renderer.finishRetirementInFrame(l, masks: masks) }
            l.add(fade, forKey: "retire")
            l.animating = false
            l.opacity = 0
            CATransaction.commit()
        }
    }

    var scrollPath: [Element] = []
    private(set) static var glassMotionRecording: (layer: ObjectIdentifier, clock: () -> CFTimeInterval)?
    var glassMotionPassStart: CFTimeInterval?
    var pendingBlendingGlass: [(layer: LoomLayer, slot: LoomHostedGlassSlot, spec: LoomGlassSpec)] = []
    var glassPlacementClock: () -> CFTimeInterval = CACurrentMediaTime
    var scheduleGlassPlacement: (CFTimeInterval, DispatchWorkItem) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func moveCoveredList(_ scroll: Element, padding: CGFloat, margin: CGFloat, keep lazyKeep: CGFloat,
                         refill: CGFloat, layerOnly: Bool) -> (ScrollLayer, needsPrefetch: Bool)? {
        guard !initial, scroll.dirty.isEmpty, pinOffsets.isEmpty,
              let layer = scroll.renderObject as? ScrollLayer,
              layer.lastContentSize == scroll.contentSize, layer.bounds.size == snap(scroll.frame).size,
              layer.revealFrom == nil, layer.activeTrail == nil, !layer.hasResiduals,
              scroll.children.count == 1, let list = scroll.children.first, list.kind == .list,
              !list.touched, list.dirty.isEmpty else { return nil }
        let bounds = CGRect(origin: scroll.scrollOffset, size: layer.bounds.size)
        let viewport = bounds.offsetBy(dx: -list.frame.minX, dy: -list.frame.minY)
        let reach = layer.glideAhead(at: scroll.scrollOffset.y).map { CGRect(x: viewport.minX, y: $0.lowerBound - list.frame.minY, width: viewport.width, height: $0.upperBound - $0.lowerBound + viewport.height) }
        if let reach, list.children.contains(where: { rows in
            guard rows.isLazy else { return false }
            guard let span = rows.createdSpan else { return true }
            return reach.minY < span.lowerBound || reach.maxY > span.upperBound
        }) { return nil }
        if layerOnly {
            guard let needsPrefetch = coveredLayerOnlyList(list, viewport: viewport, reach: reach, padding: padding, margin: min(refill, margin), keep: lazyKeep) else { return nil }
            layer.lastOffset = scroll.scrollOffset
            layer.apply(offset: scroll.scrollOffset, contentSize: scroll.contentSize)
            updateStickyPins(in: list, scroll: layer, visible: viewport)
            return (layer, needsPrefetch)
        }
        guard list.children.count == 1,
              let rows = list.children.first, rows.isLazy, rows.rowOffsets.count == rows.rowCount,
              rows.rowHeightList.count == rows.rowCount,
              !rows.touched, rows.dirty.isEmpty,
              let span = rows.createdSpan, let realized = rows.realizedSpan, let slots = rows.lazyRows else { return nil }
        if !Renderer.skipsCoveredGridWalks, rows.isLazyGrid || rows.stickyRows != nil || rows.pinnedRow != nil { return nil }
        if (rows.stickyRows != nil || rows.pinnedRow != nil), !stickyHeadersDrawn(rows, visible: viewport) { return nil }
        guard viewport.minY >= span.lowerBound, viewport.maxY <= span.upperBound else { return nil }
        let offsets = rows.rowOffsets
        let heights = rows.rowHeightList
        let top = viewport.minY - list.style.padding.top
        let bottom = top + viewport.height
        let required = rowRange(rows, viewport, viewport.height * padding)
        let realizeLo = top - viewport.height * padding
        let realizeHi = bottom + viewport.height * padding
        let create = rowRange(rows, viewport, createMargin)
        var missingPadding = false
        for index in required {
            let height = heights[index]
            if !LayoutEngine.measured(height)
                || (offsets[index] <= realizeHi && offsets[index] + height >= realizeLo && slots[index] == nil) {
                guard !create.contains(index) else { return nil }
                missingPadding = true
            }
        }
        for index in create where !rows.createdRange.contains(index)
            && offsets[index] < bottom + createMargin && offsets[index] + heights[index] > top - createMargin {
            guard let row = slots[index], Renderer.drawnRow(row) else { return nil }
        }
        let keep = rowRange(rows, reach.map { viewport.union($0) } ?? viewport, keepMargin)
        let outside = max(0, keep.lowerBound - rows.renderedRange.lowerBound)
            + max(0, rows.renderedRange.upperBound - keep.upperBound)
        guard outside <= deferredDetach * 2 else { return nil }
        let ahead = keepMargin - prefetchSlack
        prefetchWanted = prefetchWanted || outside >= deferredDetach
            || viewport.minY - ahead < span.lowerBound || viewport.maxY + ahead > span.upperBound
            || reach.map { $0.minY < span.lowerBound || $0.maxY > span.upperBound } == true
        let retained = viewport.height * max(0.25, lazyKeep + 0.5)
        let needsPrefetch = missingPadding || offsets[realized.lowerBound] + heights[realized.lowerBound] < top - retained
            || offsets[realized.upperBound] > bottom + retained || margin > padding
        layer.lastOffset = scroll.scrollOffset
        layer.apply(offset: scroll.scrollOffset, contentSize: scroll.contentSize)
        updateStickyPins(in: list, scroll: layer, visible: viewport)
        return (layer, needsPrefetch)
    }

    func scopedScrollHost(_ scroll: Element) -> (host: CALayer, offset: CGPoint)? {
        guard !initial, lifted == nil, !pagers, activePresentation == nil, LoomShaders.live == 0,
              let layer = scroll.renderObject as? ScrollLayer, layer.owner === scroll, let host = layer.superlayer else { return nil }
        var stacks: [Element] = []
        var node = scroll.parent
        while let x = node {
            if let l = x.renderObject as? LoomLayer {
                guard l.contentHost === host else { return nil }
                var above = x.parent
                while let a = above {
                    if a.renderObject is ScrollLayer { return nil }
                    above = a.parent
                }
                return (host, placedOffset(stacks))
            }
            guard x.renderObject == nil else { return nil }
            if !x.kind.isTransparent {
                guard placesScopedScroll(x) else { return nil }
                stacks.append(x)
            }
            node = x.parent
        }
        return host === root ? (host, placedOffset(stacks)) : nil
    }

    private func placesScopedScroll(_ e: Element) -> Bool {
        guard e.kind == .vstack || e.kind == .hstack || e.kind == .zstack, !e.style.hidden, !e.style.aboveNatives, !e.style.belowNatives else { return false }
        let id = ObjectIdentifier(e)
        return presentations[id] == nil && lowered[id] == nil && raised[id] == nil && scrollRaised[id] == nil && overMedia[id] == nil
    }

    private func placedOffset(_ innerFirst: [Element]) -> CGPoint {
        var offset = CGPoint.zero
        for e in innerFirst.reversed() {
            let layoutFrame = e.frame.offsetBy(dx: offset.x, dy: offset.y)
            let fractional = (fractionalFrames && e.style.fractionalFrame) || (!fractionalLayerFrameIDs.isEmpty && fractionalLayerFrameIDs.contains(e.style.id))
            offset = (fractional && LoomRuntimeLimits.isSane(layoutFrame) ? layoutFrame : snap(layoutFrame)).origin
        }
        return offset
    }

    func detachesInPlace(_ removed: [Element]) -> Bool {
        removed.allSatisfy { transitionHost($0) == nil }
    }

    func renderScroll(_ scroll: Element, host: CALayer, offset: CGPoint = .zero, removed: [Element] = [], asyncText: Bool) {
        (hostView as? LoomView)?.invalidateRenderedText()
        (hostView as? LoomView)?.dropStaleTextSelection()
        scopedRenders &+= 1
        if !shiftedLayers.isEmpty {
            var layers = Set<ObjectIdentifier>()
            swap(&layers, &shiftedLayers)
            layers.removeAll(keepingCapacity: true)
            swap(&layers, &shiftedLayers)
        }
        animation = 0
        flushCurve = nil
        animatesEverything = false
        activeCreateMargin = asyncText ? keepMargin : createMargin
        prefetchWanted = false
        TextRasterizer.shared.asyncEnabled = asyncText
        defer { TextRasterizer.shared.asyncEnabled = false }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        collectMatched(removed, retiring: false, exitsRetire: true)
        for e in removed { Renderer.ownFade(e) != nil || Renderer.hasExit(e) ? retire(e) : detach(e) }
        TextRasterizer.shared.beginSync()
        FlatRasterizer.shared.beginSync()
        glassMotionPassStart = glassPlacementClock()
        postponesImages = true
        walk(scroll, host: host, offset: offset, forced: false, visible: nil)
        postponesImages = false
        loadPostponedImages()
        FlatRasterizer.shared.endSync()
        TextRasterizer.shared.endSync()
        TextRasterizer.shared.flushBatch()
        FlatRasterizer.shared.flush()
        if mediaDust.count > 0 { cutMediaDust() }
        if !liveGlassGroups.isEmpty || !pendingBlendingGlass.isEmpty { placeGlassGroups() }
        if gradientSpaces.hasBindings { gradientSpaces.resample(in: root) }
        if hasPendingImagePriorities { updateImagePriorities() }
        if !viewportImages.isEmpty { placeViewportImages() }
        glassMotionPassStart = nil
        CATransaction.commit()
        if !metalGlass.isEmpty { scheduleMetalGlass() }
        matched.removeAll()
        if !revealShifts.isEmpty { revealShifts.removeAll() }
        clearImageHandoff()
    }

    private func coveredLayerOnlyList(_ list: Element, viewport: CGRect, reach: CGRect?, padding: CGFloat, margin: CGFloat, keep lazyKeep: CGFloat) -> Bool? {
        guard !list.children.isEmpty, lifted == nil, !routesRaised, viewportImages.isEmpty, !gradientSpaces.hasBindings,
              liveGlassGroups.isEmpty, pendingBlendingGlass.isEmpty, !hasPendingImagePriorities,
              mediaDust.count == 0, LoomShaders.live == 0 else { return nil }
        let top = viewport.minY - list.style.padding.top
        let bottom = top + viewport.height
        let extra = viewport.height * max(padding, margin)
        let retained = viewport.height * max(0.25, lazyKeep + 0.5)
        let ahead = keepMargin - prefetchSlack
        var needsPrefetch = false
        var needsProjection = false
        var hasRows = false
        for rows in list.children {
            guard !rows.touched, rows.dirty.isEmpty else { return nil }
            guard let slots = rows.lazyRows else {
                guard rows.kind.isTransparent, rows.children.isEmpty else { return nil }
                continue
            }
            guard !slots.isEmpty else { continue }
            if !Renderer.skipsCoveredGridWalks, rows.isLazyGrid || rows.stickyRows != nil || rows.pinnedRow != nil { return nil }
            if (rows.stickyRows != nil || rows.pinnedRow != nil), !stickyHeadersDrawn(rows, visible: viewport) { return nil }
            guard let span = rows.createdSpan,
                  viewport.minY >= span.lowerBound, viewport.maxY <= span.upperBound else { return nil }
            let offsets = rows.rowOffsets
            let heights = rows.rowHeightList
            guard offsets.count == slots.count, heights.count == slots.count else { return nil }
            hasRows = true
            let required = rowRange(rows, viewport, extra)
            for index in required where offsets[index] <= bottom + extra {
                let height = heights[index]
                guard LayoutEngine.measured(height) else { return nil }
                if offsets[index] + height >= top - extra, slots[index] == nil { return nil }
            }
            let create = rowRange(rows, viewport, createMargin)
            let created = rows.createdRange
            for index in create where !created.contains(index)
                && offsets[index] < bottom + createMargin && offsets[index] + heights[index] > top - createMargin {
                guard let row = slots[index], Renderer.drawnRow(row) else { return nil }
            }
            let keep = rowRange(rows, reach.map { viewport.union($0) } ?? viewport, keepMargin)
            let rendered = rows.renderedRange
            let outside = max(0, keep.lowerBound - rendered.lowerBound) + max(0, rendered.upperBound - keep.upperBound)
            guard outside == 0 || (createMargin < keepMargin && outside <= deferredDetach * 2) else { return nil }
            needsProjection = needsProjection || outside >= deferredDetach
                || (createMargin < keepMargin && (viewport.minY - ahead < span.lowerBound || viewport.maxY + ahead > span.upperBound))
                || reach.map { $0.minY < span.lowerBound || $0.maxY > span.upperBound } == true
            if let realized = rows.realizedSpan {
                needsPrefetch = needsPrefetch || offsets[realized.lowerBound] + heights[realized.lowerBound] < top - retained
                    || offsets[realized.upperBound] > bottom + retained
            }
        }
        guard hasRows else { return nil }
        prefetchWanted = prefetchWanted || needsProjection
        return needsPrefetch
    }

    func resizeRoot(_ frame: CGRect) {
        guard root.frame != frame else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.frame = frame
        CATransaction.commit()
        updatePostponedImages()
    }

    func render(_ rootElement: Element, removed: [Element], animation: Double, explicit: Bool = false, flushCurve: LoomCurve? = nil, asyncText: Bool = false,
                rootFrame: CGRect? = nil, crossfades: [LoomListRowCrossfade] = []) {
        (hostView as? LoomView)?.invalidateRenderedText()
        (hostView as? LoomView)?.dropStaleTextSelection()
        renders &+= 1
        if !shiftedLayers.isEmpty {
            var layers = Set<ObjectIdentifier>()
            swap(&layers, &shiftedLayers)
            layers.removeAll(keepingCapacity: true)
            swap(&layers, &shiftedLayers)
        }
        self.animation = animation
        self.flushCurve = flushCurve
        animatesEverything = explicit
        activeCreateMargin = asyncText ? keepMargin : createMargin
        prefetchWanted = false
        TextRasterizer.shared.asyncEnabled = asyncText
        defer { TextRasterizer.shared.asyncEnabled = false }
        CATransaction.begin()
        if let rootFrame, root.frame != rootFrame {
            CATransaction.setDisableActions(true)
            root.frame = rootFrame
        }
        CATransaction.setDisableActions(animation == 0)
        if animation > 0 { CATransaction.setAnimationDuration(animation) }
        collectMatched(removed, retiring: animation > 0 && !initial, exitsRetire: allowsTransitions)
        var reprojected: Set<ObjectIdentifier> = []
        if !crossfades.isEmpty {
            let curve = structuralCurve
            for move in crossfades {
                guard let row = move.outgoing, reprojected.insert(ObjectIdentifier(row)).inserted else { continue }
                if move.visibleOrigin {
                    retire(row, crossfade: curve, scrollShift: move.scrollShift)
                } else {
                    detach(row)
                }
                if let incoming = move.incoming {
                    var ancestor: Element? = incoming
                    while let element = ancestor {
                        element.touched = true
                        ancestor = element.parent
                    }
                }
            }
        }
        var transitioning: Set<ObjectIdentifier> = []
        var swaps: [(LoomLayer, CATransition)] = []
        var flips: [(LoomLayer, CGImage)] = []
        for e in removed where reprojected.isEmpty || !reprojected.contains(ObjectIdentifier(e)) {
            if allowsTransitions, let host = transitionHost(e) {
                if transitioning.insert(ObjectIdentifier(host.0)).inserted {
                    let transition = host.1.style.contentTransition
                    if transition == "flip" || (transition == "flipOrFade" && LoomCardFlip.running(on: host.0) == nil) {
                        LoomCardFlip.finish(on: host.0)
                        if let image = LoomCardFlip.snapshot(host.0) { flips.append((host.0, image)) }
                    } else {
                        swaps.append((host.0, Renderer.containerTransition(host.1)))
                    }
                }
                detach(e)
            } else {
                (animation > 0 || Renderer.ownFade(e) != nil || Renderer.hasExit(e)) && allowsTransitions ? retire(e) : detach(e)
            }
        }
        TextRasterizer.shared.beginSync()
        FlatRasterizer.shared.beginSync()
        glassMotionPassStart = glassPlacementClock()
        presentationRoutesChanged = false
        postponesImages = true
        walk(rootElement, host: root, offset: .zero, forced: false, visible: nil)
        postponesImages = false
        loadPostponedImages()
        if !pendingSinks.isEmpty { sinkRetiringLayers() }
        FlatRasterizer.shared.endSync()
        TextRasterizer.shared.endSync()
        TextRasterizer.shared.flushBatch()
        FlatRasterizer.shared.flush()
        if LoomShaders.live > 0 { LoomShaders.refresh(after: self) }
        for (layer, transition) in swaps { layer.add(transition, forKey: kCATransition) }
        for (l, image) in flips {
            let radius = l.cornerRadius > 0 ? l.cornerRadius : (l.owner?.style.cornerRadius ?? 0)
            LoomCardFlip.start(host: l, from: image, cornerRadius: radius, continuousCorners: LoomCardFlip.continuousCorners(l))
        }
        if mediaDust.count > 0 { cutMediaDust() }
        if !liveGlassGroups.isEmpty || !pendingBlendingGlass.isEmpty { placeGlassGroups() }
        if gradientSpaces.hasBindings { gradientSpaces.resample(in: root) }
        if hasPendingImagePriorities { updateImagePriorities() }
        if !viewportImages.isEmpty { placeViewportImages() }
        glassMotionPassStart = nil
        CATransaction.commit()
        if !metalGlass.isEmpty { scheduleMetalGlass() }
        matched.removeAll()
        if !revealShifts.isEmpty { revealShifts.removeAll() }
        clearImageHandoff()
        initial = false
    }

    func renderMotion(_ changed: [Element], root element: Element, moved: [Element]? = nil) -> Bool {
        guard !initial, !presentationRoutesChanged, lifted == nil else { return false }
        if changed.isEmpty {
            return moved == nil && !element.touched && !hasPendingImagePriorities && liveGlassGroups.isEmpty && mediaDust.count == 0
        }
        let shaded = LoomShaders.live > 0
        var texts: [Element] = []
        var outer = false
        if let moved {
            guard placesTextsAlone else { return false }
            for e in moved {
                if e.kind == .spacer, e.renderObject == nil, e.children.isEmpty { continue }
                guard e.dirty.isSubset(of: Renderer.textDirt), !e.dirty.contains(.paint) || e.textPaint, placesTextAlone(e, shaded) else { return false }
                texts.append(e)
            }
            outer = true
        }
        for e in changed {
            if moved != nil, e.textPaint, e.dirty.contains(.paint), e.dirty.isSubset(of: Renderer.textDirt) {
                guard placesTextAlone(e, shaded) else { return false }
                if !texts.contains(where: { $0 === e }) { texts.append(e) }
                continue
            }
            let painted = e.dirty.contains(.paint)
            guard e.rendered, e.dirty.rawValue != 0, e.dirty.isSubset(of: painted ? Renderer.uniformDirt : Dirty.motion),
                  let l = e.renderObject as? LoomLayer, l.owner === e,
                  l.shader != nil ? painted && e.uniformPaint : !painted || (e.backgroundPaint && Renderer.recolorsInPlace(e, l)),
                  e.children.isEmpty || (!painted && movesWhole(e, l)),
                  l.surface == nil || e.dirty == .paint, l.keyframes == nil,
                  e.kind != .textField, e.kind != .particles, !(l is ScrollLayer), !(l is FlatLayer), !hostsNative(e.kind), l.superlayer != nil,
                  !shaded || !Renderer.capturedByShader(l) else { return false }
            if !outer, !l.motionActionless { outer = true }
        }
        (hostView as? LoomView)?.invalidateRenderedText()
        (hostView as? LoomView)?.dropStaleTextSelection()
        motionRenders &+= 1
        animation = 0
        animatesEverything = false
        if outer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
        }
        if let moved {
            TextRasterizer.shared.beginSync()
            for e in texts {
                if !e.dirty.isSubset(of: .moved) { observeBlendingGlassChange(e) }
                placeTextAlone(e, e.renderObject as! TextLayer)
                e.dirty = Dirty(rawValue: 0)
                e.touched = false
            }
            TextRasterizer.shared.endSync()
            TextRasterizer.shared.flushBatch()
            for e in moved where e.kind == .spacer && e.renderObject == nil {
                e.dirty = Dirty(rawValue: 0)
                e.touched = false
            }
        }
        for e in changed where e.dirty.rawValue != 0 {
            observeBlendingGlassChange(e)
            let l = e.renderObject as! LoomLayer
            let duration = e.style.animation
            let animate = duration > 0 && !tracking && !suppressesLayoutAnimations
            let recolor = !tracking && !suppressesLayoutAnimations ? e.style.colorCurve : nil
            if !animate, recolor == nil, !l.animating, !l.pixelSteps {
                paintMotion(e, l)
                _ = l.consumeHostChange()
                e.dirty = Dirty(rawValue: 0)
                e.touched = false
                continue
            }
            let s = e.style
            l.curve = animate ? (s.animationCurve ?? LoomCurve(kind: .timing("default"), duration: min(duration, limits.duration), delay: 0)) : nil
            l.geometryOnly = false
            l.colorCurve = recolor
            l.animating = animate || recolor != nil
            let steps = animate && l.modelOpacity == 0 && s.opacity > 0 && s.animationAppear == "pixelSteps"
            if l.pixelSteps != steps { l.pixelSteps = steps }
            if animate || recolor != nil {
                CATransaction.begin()
                CATransaction.setDisableActions(false)
                CATransaction.setAnimationDuration(animate ? duration : recolor?.duration ?? 0)
            }
            paintMotion(e, l)
            _ = l.consumeHostChange()
            if animate || recolor != nil { CATransaction.commit() }
            l.animating = false
            l.pixelSteps = false
            l.curve = nil
            e.dirty = Dirty(rawValue: 0)
            e.touched = false
        }
        if blendingGlassGroupCount > 0 { placeGlassGroups(blendingOnly: true) }
        if gradientSpaces.hasBindings {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            gradientSpaces.resample(in: root)
            CATransaction.commit()
        }
        updatePostponedImages()
        if outer { CATransaction.commit() }
        if !metalGlass.isEmpty { scheduleMetalGlass() }
        return true
    }

    static let uniformDirt: Dirty = [.paint, .opacity, .transform]
    static let textDirt: Dirty = [.paint, .layout, .moved]

    var repaintsTextAlone = true

    private var placesTextsAlone: Bool {
        repaintsTextAlone && !tracking && composer == nil && !routesRaised && lowered.isEmpty && presentations.isEmpty && activePresentation == nil
            && rowShifts.isEmpty && pinOffsets.isEmpty && rowMotionOrigins.isEmpty && contentResiduals.isEmpty && slideCurve == nil && !holdsRowPlacement
    }

    private func placesTextAlone(_ e: Element, _ shaded: Bool) -> Bool {
        guard e.kind == .text, e.rendered, e.children.isEmpty, let t = e.renderObject as? TextLayer, t.owner === e, t.placedAlone,
              t.superlayer != nil, LoomLayerRedirects.isClass(t, TextLayer.self), Renderer.showsTextAlone(e, t), !Renderer.moving(t),
              !shaded || !Renderer.capturedByShader(t) else { return false }
        var p = e.parent
        while let x = p {
            if let scroll = x.renderObject as? ScrollLayer, scroll.owner === x, scroll.lastOffset != x.scrollOffset || scroll.lastContentSize != x.contentSize { return false }
            p = x.parent
        }
        return true
    }

    static func showsTextAlone(_ e: Element, _ l: TextLayer) -> Bool {
        let s = e.style
        guard s.counter.isEmpty, !s.hidden, s.background == nil, !s.clip, s.borderWidth == 0, s.shadow == 0, s.cornerRadius == 0, s.animation == 0,
              s.hoverColor == nil, s.pressColor == nil, s.ripple == nil, s.pressScale == 1, s.colorCurve == nil, s.keyframes == nil, s.transition.isEmpty || s.transition == "none",
              s.matchedGeometry.isEmpty, s.zIndex == 0, s.contentTransition.isEmpty, s.glassGroup < 0, s.reveal == .null, !s.hasEffects, !s.hasSurface,
              !s.hasStateContent, s.transform == .null, s.rotation3D == .null, s.pointerTransform == .null, s.cube == .null, s.mask == .null, s.roll == .null,
              !s.aboveNatives, !s.belowNatives, !s.maskContent, s.shadowStyle == .null, s.shader == .null, s.backdrop == .null,
              Renderer.cubeContainer(of: e) == nil else { return false }
        return l.shader == nil && l.surface == nil && l.hosted == nil && !l.hasEffectSublayers && l.keyframes == nil && !l.zIndexed && l.pressTransform == nil
            && l.groupBackground == nil && l.mask == nil && !l.mayMove && !l.animating && !l.hasState && !l.customTiming && l.letters == nil && l.morph == nil
            && l.roll == nil && l.themeBits.isSubset(of: .configure) && l.backgroundColor == nil && l.modelCornerRadius == 0 && l.borderWidth == 0
            && l.modelShadowOpacity == 0 && !l.modelMasksToBounds
    }

    private func placeTextAlone(_ e: Element, _ t: TextLayer) {
        let s = e.style
        let layoutFrame = e.frame.offsetBy(dx: t.placedOffset.x, dy: t.placedOffset.y)
        let fractional = (fractionalFrames && s.fractionalFrame) || (!fractionalLayerFrameIDs.isEmpty && fractionalLayerFrameIDs.contains(s.id))
        let box = fractional && LoomRuntimeLimits.isSane(layoutFrame) ? layoutFrame : snap(layoutFrame)
        let sizeChanged = t.bounds.size != box.size
        if sizeChanged {
            t.bounds = CGRect(origin: .zero, size: box.size)
            noteHostGeometry(e, t, fresh: false)
        }
        let anchor = s.anchor == .null ? CGPoint(x: 0.5, y: 0.5) : Renderer.anchorPoint(e)
        let center = CGPoint(x: box.minX + box.width * anchor.x, y: box.minY + box.height * anchor.y)
        if t.position != center {
            noteHostGeometry(e, t, fresh: false)
            t.position = center
            if e.hitFlags & LoomView.hitPosed != 0 { LoomView.noteEscape(e) }
        }
        if sizeChanged || !e.dirty.isSubset(of: Dirty.unpainted) {
            if t.renderer !== self { t.renderer = self }
            if e.textStamp != e.styleStamp { textSystem?.refreshPaintOnly(e) }
            t.configure(e, theme: theme)
            textRepaints &+= 1
        }
        _ = t.consumeHostChange()
        if sizeChanged { t.layoutAttachments() }
    }

    static func recolorsInPlace(_ e: Element, _ l: LoomLayer) -> Bool {
        let s = e.style
        guard e.kind == .rect, LoomLayerRedirects.isClass(l, LoomLayer.self), l.sublayers?.isEmpty ?? true, !l.themeBits.contains(.base),
              s.background?.isLiteral == true, s.hoverColor == nil, s.pressColor == nil, s.ripple == nil, !s.hasSurface else { return false }
        return true
    }

    private func movesWhole(_ e: Element, _ l: LoomLayer) -> Bool {
        guard e.kind == .zstack || e.kind == .vstack || e.kind == .hstack, LoomLayerRedirects.isClass(l, LoomLayer.self), e.style.cube == .null else { return false }
        var budget = 64
        func drawn(_ x: Element) -> Bool {
            budget -= 1
            let k = x.kind
            guard budget >= 0, x.rendered, !x.isLazy, !k.isScroll, k != .list, k != .hlist, k != .textField, k != .particles, k != .scene3D, !hostsNative(k) else { return false }
            return x.children.allSatisfy(drawn)
        }
        return e.children.allSatisfy(drawn)
    }

    static func capturedByShader(_ l: CALayer) -> Bool {
        var x = l.superlayer
        while let c = x {
            if c is LoomShaderSource { return true }
            x = c.superlayer
        }
        return false
    }

    static func surelyCreated(_ r: Range<Int>, edge: Int = 1) -> Range<Int> {
        r.count > 2 * edge ? (r.lowerBound + edge)..<(r.upperBound - edge) : r.lowerBound..<r.lowerBound
    }

    static func merge(_ a: Range<Int>, _ b: Range<Int>) -> Range<Int> {
        if a.isEmpty || a.upperBound < b.lowerBound || b.upperBound < a.lowerBound { return b }
        return Swift.min(a.lowerBound, b.lowerBound)..<Swift.max(a.upperBound, b.upperBound)
    }

    static func excluding(_ undrawn: [Int], from range: Range<Int>) -> Range<Int> {
        var created = range
        for i in undrawn where created.contains(i) {
            let before = created.lowerBound..<i
            let after = (i + 1)..<created.upperBound
            created = before.count >= after.count ? before : after
        }
        return created
    }

    static func drawnRow(_ row: Element) -> Bool {
        row.layoutChildren.allSatisfy { $0.style.hidden || $0.rendered }
    }

    private func trackCreated(_ e: Element, _ v: CGRect, revisit: Bool, crossVisible: Bool) {
        let horizontal = e.layoutParentKind == .hlist
        let lo = horizontal ? v.minX : v.minY, hi = horizontal ? v.maxX : v.maxY
        var span = (lo - activeCreateMargin)...(hi + activeCreateMargin)
        if revisit, let old = e.createdSpan {
            let a = Swift.max(old.lowerBound, lo - keepMargin), b = Swift.min(old.upperBound, hi + keepMargin)
            if a <= span.upperBound && b >= span.lowerBound { span = Swift.min(a, span.lowerBound)...Swift.max(b, span.upperBound) }
        }
        e.createdSpan = crossVisible ? span : nil
        let ahead = keepMargin - prefetchSlack
        if activeCreateMargin < keepMargin && (span.lowerBound > lo - ahead || span.upperBound < hi + ahead) { prefetchWanted = true }
    }

    private func subtract(_ a: Range<Int>, _ b: Range<Int>) -> [Range<Int>] {
        if a.isEmpty { return [] }
        if b.isEmpty || b.upperBound <= a.lowerBound || b.lowerBound >= a.upperBound { return [a] }
        var out: [Range<Int>] = []
        if a.lowerBound < b.lowerBound { out.append(a.lowerBound..<b.lowerBound) }
        if b.upperBound < a.upperBound { out.append(b.upperBound..<a.upperBound) }
        return out
    }

    private func rowRange(_ e: Element, _ v: CGRect, _ margin: CGFloat) -> Range<Int> {
        let horizontal = e.layoutParentKind == .hlist
        let pad = (horizontal ? e.layoutParent?.style.logicalPadding.leading : e.layoutParent?.style.padding.top) ?? 0
        let offsets = e.rowOffsets
        func lower(_ y: CGFloat) -> Int {
            var a = 0, b = offsets.count
            while a < b {
                let m = (a + b) / 2
                if offsets[m] < y { a = m + 1 } else { b = m }
            }
            return a
        }
        let mirrored = e.layoutParent.flatMap { horizontal && $0.rightToLeft ? $0.frame.width : nil }
        let near = mirrored.map { $0 - v.maxX } ?? (horizontal ? v.minX : v.minY)
        let far = mirrored.map { $0 - v.minX } ?? (horizontal ? v.maxX : v.maxY)
        var lo = max(0, lower(near - margin - pad) - 1)
        if e.isLazyGrid, lo < offsets.count { lo = e.gridRowStart(lo) }
        let hi = min(offsets.count, lower(far + margin - pad) + 1)
        return lo..<max(lo, hi)
    }

    private func stickyPin(_ e: Element, _ v: CGRect) -> (row: Element, dy: CGFloat)? {
        let pad = e.layoutParent?.style.padding.top ?? 0
        guard let (i, y) = e.stickyHeader(top: v.minY - visibleLift - pad + e.stickyTopInset), let rows = e.lazyRows, i < rows.count, let row = rows[i] else { return nil }
        let dy = snapY(y - e.rowOffsets[i])
        return dy > 0 ? (row, dy) : nil
    }

    private func snapY(_ y: CGFloat) -> CGFloat { (y * scale).rounded() / scale }

    private func applyPin(_ e: Element, _ pin: (row: Element, dy: CGFloat)?, host: CALayer, offset: CGPoint, visible v: CGRect, forced: Bool = false) {
        let old = e.pinnedRow
        if let o = old?.row, o !== pin?.row {
            setPinnedZ(o, 0)
            if let i = o.locals.last?.asInt, let rows = e.lazyRows, i >= 0, i < rows.count, rows[i] === o {
                for c in o.children { Renderer.touchTops(c) }
                walkingPin = true
                walk(o, host: host, offset: offset, forced: false, visible: v, revisit: true)
                walkingPin = false
            }
        }
        e.pinnedRow = pin
        let scrollLayer = ScrollLayer.holding(host)
        if let o = old?.row, o !== pin?.row, let sl = scrollLayer, !sl.counterKeys.isEmpty { sl.syncPinned([], unpinned: Renderer.topLayers(o)) }
        guard let p = pin else { return }
        if !forced && old?.row === p.row && old?.dy == p.dy && p.row.children.allSatisfy({ $0.rendered && !$0.touched }) { return }
        for c in p.row.children { Renderer.touchTops(c) }
        walkingPin = true
        pinning = true
        walk(p.row, host: host, offset: CGPoint(x: offset.x, y: offset.y + p.dy), forced: forced, visible: nil, revisit: true)
        pinning = false
        walkingPin = false
        setPinnedZ(p.row, 1)
        if let sl = scrollLayer, sl.content === host, !sl.counterKeys.isEmpty { sl.syncPinned(Renderer.topLayers(p.row), unpinned: []) }
    }

    private func stickyHeadersDrawn(_ rows: Element, visible: CGRect) -> Bool {
        guard let slots = rows.lazyRows else { return false }
        if let pinned = rows.pinnedRow?.row, !Renderer.drawnRow(pinned) { return false }
        let pad = rows.layoutParent?.style.padding.top ?? 0
        guard let (i, _) = rows.stickyHeader(top: visible.minY - pad + rows.stickyTopInset) else { return true }
        guard i >= 0, i < slots.count, let row = slots[i], Renderer.drawnRow(row) else { return false }
        return true
    }

    private func updateStickyPins(in list: Element, scroll: ScrollLayer, visible: CGRect) {
        let savedAnimation = animation
        let savedLift = visibleLift
        animation = 0
        visibleLift = 0
        defer {
            animation = savedAnimation
            visibleLift = savedLift
        }
        let host: CALayer
        let offset: CGPoint
        if let layer = list.renderObject as? LoomLayer {
            host = layer.contentHost
            offset = .zero
        } else {
            host = scroll.content
            offset = list.frame.origin
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for rows in list.children where rows.isLazy && (rows.stickyRows != nil || rows.pinnedRow != nil) && rows.rowOffsets.count == rows.rowCount {
            let pin = stickyPin(rows, visible)
            applyPin(rows, pin, host: host, offset: offset, visible: visible)
        }
        CATransaction.commit()
    }

    private func skipsUnchangedLazyCell(_ row: Element, rows: Element, keep: Range<Int>) -> Bool {
        guard Renderer.skipsUnchangedRevisits, !row.touched, row.dirty.rawValue == 0, Renderer.drawnRow(row),
              let i = row.locals.last?.asInt, keep.contains(i),
              let slots = rows.lazyRows, slots.indices.contains(i), slots[i] === row else { return false }
        return true
    }

    static func topLayers(_ e: Element) -> [CALayer] {
        var out: [CALayer] = []
        func visit(_ x: Element) {
            if let l = x.renderObject as? CALayer {
                out.append(l)
                return
            }
            for c in x.children { visit(c) }
        }
        visit(e)
        return out
    }

    static func touchTops(_ e: Element) {
        e.touched = true
        guard e.renderObject == nil else { return }
        for c in e.children { touchTops(c) }
    }

    private func applyZIndex(_ s: ElementStyle, _ l: LoomLayer) {
        let z = CGFloat(s.zIndex)
        l.zIndexed = z != 0
        if l.modelZPosition != z { l.zPosition = z }
    }

    private func setPinnedZ(_ e: Element, _ z: CGFloat) {
        if let l = e.renderObject as? CALayer {
            if l.zPosition != z { l.zPosition = z }
            return
        }
        guard e.kind.isTransparent else { return }
        for c in e.children { setPinnedZ(c, z) }
    }

    private func isCullCandidate(_ e: Element) -> Bool {
        let k = e.layoutParentKind
        return k == .list || k == .hlist || k == .scroll || k == .hscroll
    }

    @inline(__always) private func placesChildren(_ e: Element) -> Bool {
        switch e.kind {
        case .vstack, .hstack, .grid, .wrap: return composer == nil
        default: return false
        }
    }

    @inline(never) private func cullsChildren(_ e: Element, visible v: CGRect, chained: Bool) -> Bool {
        let f = e.frame
        if f.origin.x >= v.origin.x && f.origin.y >= v.origin.y && f.origin.x + f.size.width <= v.origin.x + v.size.width && f.origin.y + f.size.height <= v.origin.y + v.size.height { return false }
        return (chained || e.layoutParentKind?.isScroll == true) && e.style.drawsInFrame
    }

    @inline(__always) private static func touches(_ f: CGRect, _ v: CGRect) -> Bool {
        f.origin.x <= v.origin.x + v.size.width && v.origin.x <= f.origin.x + f.size.width && f.origin.y <= v.origin.y + v.size.height && v.origin.y <= f.origin.y + f.size.height
    }

    @inline(never) private func cullable(_ e: Element) -> Bool {
        let cached = e.cullPlain
        let plain: Bool
        if cached >> 1 == cullGeneration {
            plain = cached & 1 == 1
        } else {
            cullBudget = 64
            plain = plainSubtree(e)
            e.cullPlain = cullGeneration << 1 | (plain ? 1 : 0)
        }
        return plain && !holdsSelection(e)
    }

    private func holdsSelection(_ e: Element) -> Bool {
        var x = selectionHolder
        while let y = x {
            if y === e { return true }
            x = y.parent
        }
        return false
    }

    private func plainSubtree(_ e: Element) -> Bool {
        cullBudget -= 1
        let k = e.kind
        if cullBudget < 0 || k == .textField || k.isScroll || k == .list || k == .hlist || k == .particles || hostsNative(k) || !e.style.drawsInFrame { return false }
        let children = e.children
        var i = 0
        while i < children.count {
            if !plainSubtree(children[i]) { return false }
            i += 1
        }
        return true
    }

    static let residualPrefix = "loom.residual."


    static let compensationCurve = LoomCurve(kind: .timing("easeOut"), duration: 0.2, delay: 0)

    static let residualFoldLimit = 2

    func addResidual(_ l: CALayer, from: CGPoint, to: CGPoint, oldSize: CGSize, newSize: CGSize, curve: LoomCurve) {
        var dx = from.x - to.x, dy = from.y - to.y
        var dh = oldSize.height - newSize.height, dw = oldSize.width - newSize.width
        guard abs(dx) > 0.001 || abs(dy) > 0.001 || dh != 0 || dw != 0 else { return }
        let flagged = (l as? LoomLayer)?.mayMove ?? true
        (l as? LoomLayer)?.mayMove = true
        if flagged, let keys = l.animationKeys(), keys.count >= Renderer.residualFoldLimit {
            var residuals: [(String, CABasicAnimation)] = []
            var foreign = false
            for k in keys {
                guard let a = l.animation(forKey: k) as? CABasicAnimation else { continue }
                if k.hasPrefix(Renderer.residualPrefix) { residuals.append((k, a)) } else if let path = a.keyPath, path.hasPrefix("position") || path.hasPrefix("bounds") { foreign = true }
            }
            if !foreign && residuals.count >= Renderer.residualFoldLimit {
                let now = l.convertTime(CACurrentMediaTime(), from: nil)
                for (k, a) in residuals {
                    let left = CGFloat(1 - LoomResidualCurve.progress(a, elapsed: a.beginTime == 0 ? 0 : now - a.beginTime))
                    switch a.keyPath {
                    case "position":
                        if let p = (a.fromValue as? NSValue)?.pointValue {
                            dx += p.x * left
                            dy += p.y * left
                        }
                    case "bounds.size.height":
                        dh += CGFloat((a.fromValue as? NSNumber)?.doubleValue ?? 0) * left
                    case "bounds.size.width":
                        dw += CGFloat((a.fromValue as? NSNumber)?.doubleValue ?? 0) * left
                    default:
                        break
                    }
                    l.removeAnimation(forKey: k)
                }
            }
        }
        if abs(dx) > 0.001 || abs(dy) > 0.001 {
            slideSerial &+= 1
            l.add(curve.animation(keyPath: "position", from: NSValue(point: CGPoint(x: dx, y: dy)), to: NSValue(point: .zero), additive: true), forKey: Renderer.residualPrefix + String(slideSerial))
        }
        if abs(dh) > 0.001 {
            slideSerial &+= 1
            l.add(curve.animation(keyPath: "bounds.size.height", from: NSNumber(value: Double(dh)), to: NSNumber(value: 0), additive: true), forKey: Renderer.residualPrefix + String(slideSerial))
        }
        if abs(dw) > 0.001 {
            slideSerial &+= 1
            l.add(curve.animation(keyPath: "bounds.size.width", from: NSNumber(value: Double(dw)), to: NSNumber(value: 0), additive: true), forKey: Renderer.residualPrefix + String(slideSerial))
        }
    }

    func addImplicit(_ l: CALayer, from: CGPoint, to: CGPoint, oldSize: CGSize, newSize: CGSize) {
        let curve = structuralCurve
        if from != to { l.add(curve.animation(keyPath: "position", from: NSValue(point: from)), forKey: "position") }
        if oldSize != newSize { l.add(curve.animation(keyPath: "bounds", from: NSValue(rect: CGRect(origin: .zero, size: oldSize))), forKey: "bounds") }
    }

    static func convertImplicit(_ l: LoomLayer) {
        guard let keys = l.animationKeys(), keys.contains("position") || keys.contains("bounds") else { return }
        let now = l.convertTime(CACurrentMediaTime(), from: nil)
        for k in ["position", "bounds"] where keys.contains(k) {
            guard let a = l.animation(forKey: k) as? CABasicAnimation, !a.isAdditive, a.toValue == nil else { continue }
            let elapsed = a.beginTime == 0 ? 0 : now - a.beginTime
            let left = 1 - LoomResidualCurve.progress(a, elapsed: elapsed)
            l.removeAnimation(forKey: k)
            guard left > 0.0005 else { continue }
            let speed = a.speed == 0 ? 1 : Double(a.speed)
            let curve = LoomCurve(kind: .timing("easeOut"), duration: max(0.02, a.duration / speed - elapsed), delay: 0)
            if k == "position", let from = (a.fromValue as? NSValue)?.pointValue {
                let d = CGPoint(x: (from.x - l.position.x) * CGFloat(left), y: (from.y - l.position.y) * CGFloat(left))
                residualSerial &+= 1
                l.add(curve.animation(keyPath: "position", from: NSValue(point: d), to: NSValue(point: .zero), additive: true), forKey: Renderer.residualPrefix + "i" + String(residualSerial))
            } else if k == "bounds", let from = (a.fromValue as? NSValue)?.rectValue {
                let dh = (from.height - l.bounds.height) * CGFloat(left), dw = (from.width - l.bounds.width) * CGFloat(left)
                if abs(dh) > 0.001 {
                    residualSerial &+= 1
                    l.add(curve.animation(keyPath: "bounds.size.height", from: NSNumber(value: Double(dh)), to: NSNumber(value: 0), additive: true), forKey: Renderer.residualPrefix + "i" + String(residualSerial))
                }
                if abs(dw) > 0.001 {
                    residualSerial &+= 1
                    l.add(curve.animation(keyPath: "bounds.size.width", from: NSNumber(value: Double(dw)), to: NSNumber(value: 0), additive: true), forKey: Renderer.residualPrefix + "i" + String(residualSerial))
                }
            }
        }
    }

    static var residualSerial = 0

    static func moving(_ l: CALayer) -> Bool {
        guard let ll = l as? LoomLayer else { return l.animationKeys() != nil }
        guard ll.mayMove || ll.animating else { return false }
        if l.animationKeys() == nil {
            ll.mayMove = false
            return false
        }
        return true
    }

    func slideAdditively(_ l: CALayer, from: CGPoint, to: CGPoint, curve: LoomCurve) {
        (l as? LoomLayer)?.mayMove = true
        let a = curve.animation(keyPath: "position", from: NSValue(point: CGPoint(x: from.x - to.x, y: from.y - to.y)), to: NSValue(point: .zero), additive: true)
        slideSerial &+= 1
        l.add(a, forKey: "loom.slide.\(slideSerial)")
    }

    func isLifted(_ e: Element) -> Bool {
        guard let g = lifted else { return false }
        var p: Element? = e
        while let x = p {
            if x === g { return true }
            p = x.parent
        }
        return false
    }

    func presentationHost(for element: Element) -> LoomPresentationHost? {
        guard !presentations.isEmpty else { return nil }
        var current: Element? = element
        while let ancestor = current {
            if let presentation = presentations[ObjectIdentifier(ancestor)], presentation.element === ancestor {
                return presentation.host
            }
            current = ancestor.parent
        }
        return nil
    }

    private func walkLifted(_ e: Element, into liftHost: CALayer, forced: Bool, revisit: Bool) {
        guard forced || e.touched || revisit else { return }
        var top = CGFloat.infinity, left = CGFloat.infinity
        for c in e.layoutChildren {
            top = min(top, c.frame.minY)
            left = min(left, c.frame.minX)
        }
        let offset = top.isFinite ? CGPoint(x: -left, y: -top) : .zero
        let was = walkingLifted
        walkingLifted = true
        for c in e.children { walk(c, host: liftHost, offset: offset, forced: forced, visible: nil, revisit: false) }
        walkingLifted = was
        e.touched = false
        e.dirty = []
    }

    func walk(_ e: Element, host: CALayer, offset: CGPoint, forced: Bool, visible: CGRect?, revisit: Bool = false, shallow: Bool = false, cull: Bool = false) {
        if !e.dirty.isSubset(of: .moved) { observeBlendingGlassChange(e) }
        if let activePresentation {
            if e.style.aboveNatives || (overMedia[ObjectIdentifier(e)]?.element === e && Renderer.staysOverMedia(e)),
               !(activePresentation.loadedForeground.map { Renderer.reaches(host, $0) } ?? false) {
                let foreground = activePresentation.foreground
                let local = foreground.convert(offset, from: host)
                walk(e, host: foreground, offset: local, forced: forced, visible: nil, revisit: revisit)
                return
            }
        } else if !presentations.isEmpty,
           let presentation = presentations[ObjectIdentifier(e)], presentation.element === e,
           let presentationHost = presentation.host, let target = presentationHost.layer {
            presentation.originalLayer = host
            presentation.originalOffset = offset
            activePresentation = presentationHost
            let local = CGPoint(x: -e.frame.minX, y: -e.frame.minY)
            walk(e, host: target, offset: local, forced: forced, visible: nil, revisit: revisit)
            activePresentation = nil
            return
        }
        if let g = lifted, e === g, let liftHost = liftHost {
            walkLifted(e, into: liftHost, forced: forced, revisit: revisit)
            return
        }
        if activePresentation == nil,
           e.style.belowNatives || e.style.aboveNatives || (!lowered.isEmpty && lowered[ObjectIdentifier(e)] != nil)
            || (routesRaised && (raised[ObjectIdentifier(e)] != nil || scrollRaised[ObjectIdentifier(e)] != nil || overMedia[ObjectIdentifier(e)]?.element === e)),
           routeRaised(e, host: host, offset: offset, forced: forced, visible: visible, revisit: revisit, shallow: shallow) { return }
        if e.style.hidden {
            let id = ObjectIdentifier(e)
            if e.renderObject != nil || !e.children.isEmpty || (e.kind == .media && mediaFrames[id] != nil) { detach(e, preserveBlendingGlassContext: true) }
            e.dirty = []
            e.walkStatic = true
            return
        }
        if e.kind.isTransparent {
            if !e.isLazy, skipsRevisit(e, forced: forced, revisit: revisit, cull: cull) {
                counters.skippedRevisits &+= 1
                return
            }
            var pin: (row: Element, dy: CGFloat)?
            if e.isLazy, let v = visible, e.rowOffsets.count == e.rowCount {
                let keep = rowRange(e, v, keepMargin)
                let create = rowRange(e, v, activeCreateMargin)
                let edge = e.isLazyGrid ? max(1, e.gridGeometry?.columns ?? 1) : 1
                let horizontal = e.layoutParentKind == .hlist
                let crossVisible = horizontal
                    ? v.minY <= 0 && v.maxY >= (e.layoutParent?.frame.height ?? 0)
                    : v.minX <= 0 && v.maxX >= (e.layoutParent?.frame.width ?? 0)
                let covered = crossVisible ? Renderer.surelyCreated(create, edge: edge) : 0..<0
                if e.stickyRows != nil || e.pinnedRow != nil, e.layoutParentKind == .list { pin = stickyPin(e, v) }
                let updateRange = revisit || (!e.renderedRange.isEmpty && (e.dirty.contains(.children) || e.createdSpan == nil))
                if !forced, updateRange, let rows = e.lazyRows {
                    let samePin = pin?.row === e.pinnedRow?.row
                    let sameRows = !e.dirty.contains(.children)
                    let previouslyCreated = crossVisible && samePin ? e.createdRange : 0..<0
                    var rendered = keep
                    var leaving = subtract(e.renderedRange, keep)
                    if activeCreateMargin < keepMargin && !leaving.isEmpty {
                        let hull = Renderer.merge(e.renderedRange, keep)
                        let outside = hull.count - keep.count
                        if hull != keep && outside <= deferredDetach * 2 {
                            rendered = hull
                            leaving = []
                            if outside >= deferredDetach { prefetchWanted = true }
                        }
                    }
                    leaving.append(contentsOf: subtract(create, previouslyCreated))
                    var visited = Set<Int>()
                    var undrawn: [Int] = []
                    if e.touched {
                        for c in e.children where c.touched && c !== pin?.row {
                            walkedRows &+= 1
                            walk(c, host: host, offset: offset, forced: false, visible: v, revisit: true)
                            guard let i = c.locals.last?.asInt else { continue }
                            if leaving.contains(where: { $0.contains(i) }) { visited.insert(i) }
                            if previouslyCreated.contains(i), !covered.contains(i), !Renderer.drawnRow(c) { undrawn.append(i) }
                        }
                        e.touched = false
                        e.dirty = []
                    }
                    for r in leaving {
                        for i in r where i < rows.count && !visited.contains(i) {
                            if let row = rows[i], row !== pin?.row {
                                if Renderer.skipsUnchangedRevisits, !row.touched, row.dirty.rawValue == 0, keep.contains(i), Renderer.drawnRow(row) {
                                    counters.skippedRevisits &+= 1
                                    continue
                                }
                                walkedRows &+= 1
                                walk(row, host: host, offset: offset, forced: false, visible: v, revisit: true)
                            }
                        }
                    }
                    e.renderedRange = rendered
                    e.createdRange = Renderer.excluding(undrawn, from: Renderer.merge(previouslyCreated.clamped(to: Renderer.surelyCreated(keep, edge: edge)), covered))
                    trackCreated(e, v, revisit: samePin && sameRows, crossVisible: crossVisible)
                    if pin != nil || e.pinnedRow != nil { applyPin(e, pin, host: host, offset: offset, visible: v) }
                    return
                }
                e.renderedRange = keep
                e.createdRange = covered
                trackCreated(e, v, revisit: false, crossVisible: crossVisible)
            }
            if forced || e.touched || revisit {
                e.walkStatic = false
                let children = e.children
                let pinned = pin?.row
                let fits = e.layoutParentKind == .fits ? e.layoutParent : nil
                let restack = !initial && !e.isLazy && e.kind == .forEach && e.dirty.contains(.children) && children.count > 1
                var i = 0
                while i < children.count {
                    let c = children[i]
                    if let fits, !c.kind.isTransparent, fits.chosenAlternative !== c {
                        if c.rendered || c.renderObject != nil { detach(c) }
                    } else if c !== pinned, !(pagers && skipsPage(c)) {
                        if e.isLazy, revisit, !forced, visible != nil, skipsUnchangedLazyCell(c, rows: e, keep: e.renderedRange) {
                            counters.skippedRevisits &+= 1
                        } else {
                            walk(c, host: host, offset: offset, forced: forced || (pagers && createsPage(c)), visible: visible, revisit: revisit, shallow: shallow, cull: cull)
                        }
                    }
                    i += 1
                }
                if restack { Renderer.restack(children, in: host) }
                e.touched = false
                e.dirty = Dirty(rawValue: 0)
                e.walkStatic = !e.isLazy && pin == nil && staticSelf(e) && staticChildren(e)
            }
            if pin != nil || e.pinnedRow != nil, let v = visible { applyPin(e, pin, host: host, offset: offset, visible: v, forced: forced) }
            return
        }
        let pagers = self.pagers
        let savedPager = pagers ? pagerOwner : nil
        if pagers { pagerOwner = e.isPager ? e : nil }
        defer { if pagers { pagerOwner = savedPager } }
        var forced = forced
        var shallow = shallow
        var candidate = false
        if let v = visible {
            candidate = isCullCandidate(e) || (cull && !Renderer.touches(e.frame, v) && cullable(e))
        }
        if candidate, let v = visible {
            if !e.frame.intersects(v.insetBy(dx: -keepMargin, dy: -keepMargin)) {
                if e.rendered { detach(e) }
                return
            }
            if !e.rendered {
                guard e.frame.intersects(v.insetBy(dx: -activeCreateMargin, dy: -activeCreateMargin)) else {
                    if activeCreateMargin < keepMargin && !prefetchWanted && e.frame.intersects(v.insetBy(dx: prefetchSlack - keepMargin, dy: prefetchSlack - keepMargin)) { prefetchWanted = true }
                    return
                }
                forced = true
                shallow = false
                if !reattaching && !e.dirty.contains(.created) && Renderer.isLazyRow(e) {
                    reattaching = true
                    defer { reattaching = false }
                    walk(e, host: host, offset: offset, forced: true, visible: visible, revisit: revisit, shallow: false, cull: cull)
                    return
                }
            }
        }
        guard forced || e.touched || revisit else { return }
        if !forced && !revisit && e.dirty.rawValue == 0, passesThrough(e, host: host) {
            counters.walked &+= 1
            let children = e.children
            let childVisible = visible.map { $0.offsetBy(dx: -e.frame.minX, dy: -e.frame.minY) }
            var childCull = false
            if let v = visible, placesChildren(e) { childCull = cullsChildren(e, visible: v, chained: cull) }
            let l = e.renderObject as! CALayer
            let savedInsideRow = insideRow
            if rowLevel { insideRow = true }
            var i = 0
            while i < children.count {
                walk(children[i], host: l, offset: .zero, forced: false, visible: childVisible, cull: childCull)
                i += 1
            }
            insideRow = savedInsideRow
            if e.style.mask == LoomRasterSpace.group, let group = l as? LoomLayer { applyGroup(e, group) }
            e.touched = false
            e.walkStatic = !candidate && staticSelf(e) && staticChildren(e)
            return
        }
        if candidate && revisit && !forced && !e.touched && (e.layoutParentKind == .list || e.layoutParentKind == .hlist) && !nestedWindowMoves(e, visible) { return }
        if !candidate, e.rendered, skipsRevisit(e, forced: forced, revisit: revisit, cull: cull) {
            counters.skippedRevisits &+= 1
            return
        }
        counters.walked &+= 1
        e.walkStatic = false
        let layoutFrame = e.frame.offsetBy(dx: offset.x, dy: offset.y)
        let preservesFractionalFrame = (fractionalFrames && e.style.fractionalFrame) || (!fractionalLayerFrameIDs.isEmpty && fractionalLayerFrameIDs.contains(e.style.id))
        let frame = preservesFractionalFrame && LoomRuntimeLimits.isSane(layoutFrame) ? layoutFrame : snap(layoutFrame)
        var childRevisit = revisit
        var still = false
        var shift = rowLevel ? pendingShift : 0
        if shift != 0, let l = e.renderObject as? CALayer {
            var layers = Set<ObjectIdentifier>()
            swap(&layers, &shiftedLayers)
            if !layers.insert(ObjectIdentifier(l)).inserted { shift = 0 }
            swap(&layers, &shiftedLayers)
        }
        if candidate, animation > 0, let v = visible, let l = e.renderObject as? CALayer, l.superlayer === host {
            still = !Renderer.moving(l) && !l.frame.offsetBy(dx: 0, dy: shift).union(frame).intersects(v.offsetBy(dx: offset.x, dy: offset.y))
        }
        if !preservesFractionalFrame && flattenRows && (e.layoutParentKind == .list || e.layoutParentKind == .hlist) && !isSourceImage(e) && Flattener.isFlattenable(e) {
            renderFlat(e, host: host, frame: frame, still: still, shift: shift)
            return
        }
        if !preservesFractionalFrame && flattenDrawnBoxes && Flattener.isDrawnTextBox(e) {
            renderFlat(e, host: host, frame: frame, still: still, cached: true, shift: shift)
            return
        }

        let childHost: CALayer
        var childOffset = CGPoint.zero
        var childVisible = visible.map { $0.offsetBy(dx: -e.frame.minX, dy: -e.frame.minY) }
        var childForced = false
        var childShallow = false
        var unflattened = false
        var promoted = false
        var promotedFrom: CGPoint?
        var maskOwner: LoomLayer?
        var startedZoom: LoomZoomGroup?

        if wantsLayer(e, host: host) {
            if e.kind == .media, !mediaFrames.isEmpty {
                let id = ObjectIdentifier(e)
                if mediaFrames.removeValue(forKey: id) != nil { controls[id] = nil }
            }
            var layer = e.renderObject as? LoomLayer
            let created = layer == nil
            if layer == nil || !LoomLayerRedirects.isClass(layer!, layerClass(e)) {
                if let old = layer {
                    recycle(old)
                    liveLayers -= 1
                    if old is FlatLayer {
                        childForced = true
                        unflattened = true
                    }
                }
                if created, !e.dirty.contains(.created) {
                    childForced = true
                    unflattened = true
                    promoted = true
                    if e.style.animation > 0, let c = e.children.first(where: { $0.renderObject is LoomLayer }), let cl = c.renderObject as? LoomLayer, cl.superlayer === host {
                        promotedFrom = CGPoint(x: cl.frame.minX - c.frame.minX, y: cl.frame.minY - c.frame.minY)
                    }
                }
                let l = dequeue(layerClass(e))
                if l is SegmentsLayer { segmentsCount += 1 } else if l is ColorPickerLayer { colorPickersCount += 1 } else if l is TimePickerLayer { timePickersCount += 1 } else if l is CodeFieldLayer { codeFieldsCount += 1 } else if l is KeyEntryLayer { keyEntriesCount += 1 }
                l.owner = e
                e.renderObject = l
                liveLayers += 1
                layer = l
            }
            let l = layer!
            let s = e.style
            if let t = l as? TextLayer {
                t.placedOffset = offset
                t.placedAlone = !rowLevel && !walkingLifted && !walkingPin && !pinning && activePresentation == nil && (visible == nil || (!cull && !isCullCandidate(e)))
            }
            let flip = s.contentTransition == "flipOrFade" && l.superlayer !== host ? LoomCardFlip.running(on: l) : nil
            let keepsFlip = flip?.containsHost(in: host, frame: frame) == true
            if !keepsFlip { flip?.finish() }
            let moved = keepsFlip || l.superlayer === host
            if !moved { attach(l, e, to: host) }
            if let from = promotedFrom {
                let anchor = s.anchor == .null ? CGPoint(x: 0.5, y: 0.5) : Renderer.anchorPoint(e)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                l.bounds = CGRect(origin: .zero, size: frame.size)
                l.position = CGPoint(x: from.x + frame.width * anchor.x, y: from.y + frame.height * anchor.y)
                CATransaction.commit()
                l.animatesFromModel = true
            }
            if e.kind == .divider, l.isHidden != walkingLifted { l.isHidden = walkingLifted }
            let rehosted = !moved && !created
            if rehosted { l.removeAnimation(forKey: "position") }
            let animate = s.animation > 0 && (!created || promotedFrom != nil) && !tracking && !suppressesLayoutAnimations && !rehosted
            let structural = !animate && !created && !tracking && animation > 0 && moved && !still && !holdsRowContent && !(holdsRowPlacement && rowLevel)
            let slide = structural && slideCurve != nil
            let compensating = compensateShifts && !suppressesLayoutAnimations && animation == 0 && rowLevel && moved && !created && !(pinning && navigating) && (shift != 0 || contentMoving || Renderer.moving(l))
            let rowMotion = structural && !slide && rowLevel && !animatesEverything
            let implicit = rowMotion && shift == 0 && !compensating && !walkingPin && l.modelZPosition == 0 && !Renderer.moving(l)
            let additive = (rowMotion && !implicit) || compensating
            if implicit { l.mayMove = true } else if !animate && l.mayMove { Renderer.convertImplicit(l) }
            l.curve = animate ? (s.animationCurve ?? LoomCurve(kind: .timing("default"), duration: min(s.animation, limits.duration), delay: 0)) : (structural && !slide && !additive && !implicit ? structuralCurve : nil)
            l.geometryOnly = structural && !animatesEverything
            LoomLayer.actionShift = animate && moved ? shift : 0
            let recolor = !created && !tracking && !suppressesLayoutAnimations ? s.colorCurve : nil
            l.colorCurve = recolor
            l.animating = animate || (structural && !slide && !additive && !implicit) || recolor != nil
            let steps = animate && l.modelOpacity == 0 && e.style.opacity > 0 && e.style.animationAppear == "pixelSteps"
            if l.pixelSteps != steps { l.pixelSteps = steps }
            if animate || recolor != nil {
                CATransaction.begin()
                CATransaction.setDisableActions(false)
                CATransaction.setAnimationDuration(animate ? s.animation : recolor?.duration ?? 0)
            }
            l.declaresMove = animate
            let insetsLayer = e.kind == .divider || e.kind == .image || e.kind == .spinner || e.kind == .svg || e.kind == .media || e.kind == .segments
            var box = insetsLayer ? frame.inset(by: s.padding) : frame
            if insetsLayer && !preservesFractionalFrame { box = snap(box) }
            if e.kind == .divider {
                box = grid.divider(box, slot: e.frame.inset(by: s.padding).size, vertical: e.layoutParentKind == .hstack)
            }
            if keepsFlip { box.origin = .zero }
            if e.kind == .text, s.pushesContent, (e.textLayout as? TextBox)?.string.length ?? 0 == 0 { box.size.height = 0 }
            let oldSize = l.bounds.size
            let sizeChanged = oldSize != box.size
            let grouped = zoomGroup != nil
            let zoomCandidate = sizeChanged && zoomPreEligible(e, layer: l, animated: l.animating, created: created, still: still)
            let oldVisualRoot = (grouped || zoomCandidate) ? visualFrameInRoot(l) : nil
            let zooming = zoomCandidate && oldVisualRoot.map { zoomEligible(e, layer: l, oldVisual: $0, newSize: box.size, animated: l.animating, created: created, still: still) } == true
            let recordsGlassMotion = l.curve != nil && !rowMotion && blendingGlassGroupCount > 0
            let previousGlassMotionRecording = recordsGlassMotion ? Renderer.glassMotionRecording : nil
            if recordsGlassMotion { Renderer.glassMotionRecording = (ObjectIdentifier(l), glassPlacementClock) }
            if sizeChanged {
                if zooming || grouped {
                    withoutLayerActions { l.bounds = CGRect(origin: .zero, size: box.size) }
                } else {
                    l.bounds = CGRect(origin: .zero, size: box.size)
                }
                noteHostGeometry(e, l, fresh: created && !promoted)
            }
            let anchor = s.anchor == .null ? CGPoint(x: 0.5, y: 0.5) : Renderer.anchorPoint(e)
            let center = CGPoint(x: box.minX + box.width * anchor.x, y: box.minY + box.height * anchor.y)
            if animate, holdsRowPlacement, rowLevel, shift != 0 {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                l.position = CGPoint(x: l.position.x, y: l.position.y + shift)
                CATransaction.commit()
            }
            if rowLevel, animation > 0, !rowMotionOrigins.isEmpty, let block = rowBlockShift(e) {
                addResidual(l, from: CGPoint(x: center.x, y: center.y + block), to: center, oldSize: box.size, newSize: box.size, curve: structuralCurve)
                noteMotionReference(l, shift: block)
            } else {
                if additive { addResidual(l, from: CGPoint(x: l.position.x, y: l.position.y + shift), to: center, oldSize: oldSize, newSize: box.size, curve: compensating ? Renderer.compensationCurve : structuralCurve) }
                if implicit { addImplicit(l, from: l.position, to: center, oldSize: oldSize, newSize: box.size) }
                if created, rowLevel, animation > 0, !rowMotionOrigins.isEmpty, let origin = rowMotionOrigin(e, center: center, size: box.size) {
                    let from = CGPoint(x: origin.center.x, y: origin.center.y + shift)
                    addResidual(l, from: from, to: center, oldSize: origin.size, newSize: box.size, curve: structuralCurve)
                    if !pendingGhosts.isEmpty, let ghost = pendingGhosts.removeValue(forKey: ghostRowKey(e)) {
                        morphGhost(ghost, into: l, from: from, oldSize: origin.size, to: center, size: box.size)
                    }
                } else if created, rowLevel, !suppressesLayoutAnimations, rowMotionOrigins.isEmpty, !lingeringMotions.isEmpty, let late = lingeringShift(e) {
                    addLateResidual(l, dy: late.shift, linger: late.linger)
                }
            }
            if l.position != center {
                counters.moved &+= 1
                noteHostGeometry(e, l, fresh: created && !promoted)
                if slide, let curve = slideCurve { slideAdditively(l, from: CGPoint(x: l.position.x, y: l.position.y + shift), to: center, curve: curve) }
                if zooming || grouped {
                    withoutLayerActions { l.position = center }
                } else {
                    l.position = center
                }
                if e.hitFlags & LoomView.hitPosed != 0 { LoomView.noteEscape(e) }
            }
            if recordsGlassMotion { Renderer.glassMotionRecording = previousGlassMotionRecording }
            LoomLayer.actionShift = 0
            l.animatesFromModel = false
            let revealBox = l.keyframes?.values["reveal"] != nil ? (l as? TextLayer)?.box : nil
            let hadShader = l.shader != nil
            if created || sizeChanged || (forced && !shallow) || !e.dirty.isSubset(of: Dirty.unpainted) {
                glassVisible = visible
                paint(e, l)
                glassVisible = nil
                if e.kind == .media, l.hosted != nil || offersHostedLayer(e) {
                    hostMedia(e, l)
                    bindTheme(l, l.hosted == nil ? [] : .hosted, keeping: .all.subtracting(.hosted))
                }
                if e.kind == .image { noteViewportImage(e, l) }
            } else if !e.dirty.isDisjoint(with: Dirty.motion) {
                paintMotion(e, l)
            }
            if l.consumeHostChange() { childForced = true }
            if s.mask == .string("content") { maskOwner = l }
            if e.kind == .particles { setSprite(ObjectIdentifier(e), l.surface?.emitter == nil ? e : nil) }
            if sizeChanged || created {
                if let text = l as? TextLayer, !hadShader, text.shader == nil {
                    text.layoutAttachments()
                } else {
                    l.layoutContent()
                }
            }
            let zoomCurve = l.curve
            if zooming, let zoomCurve, let oldVisualRoot {
                let newRoot = modelFrameInRoot(l)
                let oldHost = root.convert(oldVisualRoot, to: host)
                applyZoomFlip(l, from: oldHost, to: l.frame, curve: zoomCurve, anchor: anchor, compensateRadius: true)
                startedZoom = LoomZoomGroup(scale: oldVisualRoot.width / max(newRoot.width, 0.0001), oldFrame: oldVisualRoot, newFrame: newRoot)
            } else if grouped {
                settleZoomDescendant(l, oldVisual: created ? nil : oldVisualRoot, host: host, curve: zoomCurve ?? (animation > 0 ? structuralCurve : nil), created: created)
            }
            if animate || recolor != nil { CATransaction.commit() }
            l.declaresMove = false
            l.animating = false
            l.pixelSteps = false
            l.geometryOnly = false
            l.curve = nil
            if let k = l.keyframes, k.values["reveal"] != nil, k == s.keyframes, sizeChanged || (l as? TextLayer)?.box !== revealBox { l.keyframes = nil }
            if let k = l.keyframes, k.lists["text"] != nil, k == s.keyframes, (l as? TextLayer)?.textTrackStale == true { l.keyframes = nil }
            if s.keyframes != nil || l.keyframes != nil { applyKeyframes(e, l) }
            if s.zIndex != 0 || l.zIndexed { applyZIndex(s, l) }
            if created && !promoted && allowsTransitions && !reattaching && !Renderer.realizedRow(e) && !((animation > 0 || s.animation > 0) && moveMatched(e, l, host: host)) { appear(e, l) }
            childHost = l.contentHost
            if let s = l as? ScrollLayer {
                if e.kind == .scroll {
                    setScroll(ObjectIdentifier(e), e)
                    if let own = e.styleScrollerInsets {
                        let insets = NSEdgeInsets(top: own.top, left: 0, bottom: own.bottom, right: 0)
                        if !NSEdgeInsetsEqual(s.scrollerInsets, insets) { s.scrollerInsets = insets }
                    }
                    let chrome = NSEdgeInsets(top: e.contentInsetTop, left: 0, bottom: e.contentInsetBottom, right: 0)
                    if !NSEdgeInsetsEqual(s.chromeInsets, chrome) { s.chromeInsets = chrome }
                }
                s.horizontal = e.kind == .hscroll
                s.showsIndicator = e.style.scrollIndicators
                s.bendsBottom = !s.horizontal && e.style.bendsBottom
                if s.lastOffset != e.scrollOffset || sizeChanged || s.lastContentSize != e.contentSize || activeCreateMargin > createMargin {
                    childRevisit = true
                    s.lastOffset = e.scrollOffset
                    s.lastContentSize = e.contentSize
                }
                let before = s.content.position
                s.apply(offset: e.scrollOffset, contentSize: e.contentSize)
                if s.glideTrack != nil { (hostView as? LoomView)?.layerScroll?.rebaseGlide(e, s) }
                if s.horizontal, let from = e.takeRevealAnimation() {
                    let pager = pagers && e.style.pager
                    let shift = pager ? e.takePagerShift() : 0
                    if allowsTransitions, from != e.scrollOffset.x { springReveal(s, from: from, to: e.scrollOffset.x, pager: pager ? e : nil, shift: shift) } else if pager { e.pagerKeep = -1 }
                }
                let id = ObjectIdentifier(e)
                if animation > 0, contentResiduals[id] != nil, before.y != s.content.position.y {
                    let folded = s.foldResiduals(committed: before.y)
                    s.addResidual(y: before.y - s.content.position.y + folded, curve: structuralCurve, offset: e.scrollOffset.y, counter: false)
                }
                if let shift = rowShift(id), shift != 0 {
                    for r in s.content.sublayers ?? [] where (r as? LoomLayer)?.owner == nil && r.animation(forKey: "retire") != nil { r.position.y += shift }
                }
                childVisible = s.presentedRect(offset: e.scrollOffset, size: frame.size)
                if let ahead = s.glideAhead(at: e.scrollOffset.y) { childVisible = childVisible?.union(CGRect(x: e.scrollOffset.x, y: ahead.lowerBound, width: frame.width, height: ahead.upperBound - ahead.lowerBound + frame.height)) }
                scrollLift = (childVisible?.minY ?? e.scrollOffset.y) - (pinOffsets.isEmpty ? e.scrollOffset.y : pinOffset(id) ?? e.scrollOffset.y)
                scrollMoving = compensateShifts && (navigating || s.hasResiduals)
            }
            if e.kind == .textField || e.kind == .timePicker || e.kind == .codeField || e.kind == .keyEntry || (nativeKinds.contains(e.kind) && l.hosted == nil) {
                let id = ObjectIdentifier(e)
                controls[id] = e
                noteWalkedControl(id)
                if e.kind == .media, liftsOverMedia, followsMedia, scrollRaisedHost != nil, !walkingLifted { markOverMedia(e) }
            }
        } else {
            if let old = e.renderObject as? LoomLayer {
                if old is FlatLayer { unflattened = true }
                recycle(old)
                liveLayers -= 1
                e.renderObject = nil
                childForced = true
            }
            if e.kind == .media {
                let id = ObjectIdentifier(e)
                controls[id] = e
                mediaFrames[id] = (frame, host)
                noteWalkedControl(id)
                if liftsOverMedia, followsMedia, scrollRaisedHost != nil, !walkingLifted { markOverMedia(e) }
            }
            childHost = host
            childOffset = frame.origin
            let hard = childForced || (forced && !shallow)
            childForced = hard || forced || e.dirty.contains(.moved)
            childShallow = !hard
        }
        var childCull = false
        if let v = visible, childVisible != nil, placesChildren(e) {
            if !childRevisit && (forced || e.dirty.rawValue != 0) { childRevisit = true }
            childCull = cullsChildren(e, visible: v, chained: cull)
        }
        let children = e.kind == .scene3D && e.style.scene3d != .null ? panels3D(e) : e.children
        let fits = e.kind == .fits
        let savedShift = pendingShift, savedRowContentID = rowContentID, savedLift = visibleLift, savedMoving = contentMoving, savedInsideRow = insideRow, savedZoom = zoomGroup
        if let startedZoom { zoomGroup = startedZoom }
        if e.renderObject is LoomLayer {
            if e.kind == .scroll, let scroll = e.renderObject as? ScrollLayer {
                pendingShift = rowShift(ObjectIdentifier(e)) ?? 0
                rowContentID = ObjectIdentifier(scroll.content)
                visibleLift = scrollLift
                contentMoving = scrollMoving
                insideRow = false
            } else {
                if rowLevel { insideRow = true }
                pendingShift = 0
                rowContentID = nil
            }
        }
        defer {
            pendingShift = savedShift
            rowContentID = savedRowContentID
            visibleLift = savedLift
            contentMoving = savedMoving
            insideRow = savedInsideRow
            zoomGroup = savedZoom
        }
        var i = 0
        while i < children.count {
            let c = children[i]
            if fits && !e.hostsChosenAlternative(c) {
                if c.rendered || c.renderObject != nil { detach(c) }
            } else {
                let suppressAppear = unflattened && !c.dirty.contains(.created)
                let savedReattaching = reattaching
                if suppressAppear { reattaching = true }
                if let owner = maskOwner, c.style.maskContent {
                    walk(c, host: maskHost(owner), offset: .zero, forced: childForced, visible: nil, revisit: childRevisit, shallow: childShallow)
                } else if !(pagers && skipsPage(c)) {
                    walk(c, host: childHost, offset: childOffset, forced: childForced || (pagers && createsPage(c)), visible: childVisible, revisit: childRevisit, shallow: childShallow, cull: childCull)
                }
                if suppressAppear { reattaching = savedReattaching }
            }
            i += 1
        }
        if e.style.mask == LoomRasterSpace.group, let l = e.renderObject as? LoomLayer, space !== LoomRasterSpace.sRGB || l.groupBackground != nil || l.mask is LoomGroupMask { applyGroup(e, l) }
        e.touched = false
        e.dirty = Dirty(rawValue: 0)
        e.rendered = true
        e.walkStatic = !candidate && staticSelf(e) && staticChildren(e)
    }

    private func skipsRevisit(_ e: Element, forced: Bool, revisit: Bool, cull: Bool) -> Bool {
        revisit && !forced && !cull && e.walkStatic && !e.touched && e.dirty.rawValue == 0 && Renderer.skipsUnchangedRevisits
            && !rowLevel && composer == nil && activePresentation == nil && lifted == nil && !walkingLifted && !walkingPin && !pinning && !pagers
            && !routesRaised && lowered.isEmpty && presentations.isEmpty
    }

    private func staticSelf(_ e: Element) -> Bool {
        switch e.kind {
        case .vstack, .hstack, .zstack, .text, .image, .spacer, .divider, .rect, .circle, .grid, .wrap, .svg, .button, .conditional, .forEach, .group, .bind, .waveform, .radialProgress, .progress:
            break
        case .media:
            if e.renderObject == nil { return false }
        default:
            return false
        }
        if e.hasDynamicRows { return false }
        let s = e.style
        if e.hasExtendedStyle, s.aboveNatives || s.belowNatives || s.zIndex != 0 || s.cube != .null || s.glassGroup >= 0 || s.hasSurface || s.maskContent
            || !s.blend.isEmpty || s.mask != .null { return false }
        if let l = e.renderObject as? LoomLayer, l.surface != nil || l.zIndexed || l.shader != nil || l.sampledTrack != nil { return false }
        return true
    }

    private func staticChildren(_ e: Element) -> Bool {
        let children = e.children
        var i = 0
        while i < children.count {
            if !children[i].walkStatic { return false }
            i += 1
        }
        return true
    }

    private func applyGroup(_ e: Element, _ l: LoomLayer) {
        var background: CGColor?
        if LoomRasterSpace.holdsDeepRaster(l) {
            var p = e.parent
            while let x = p, background == nil {
                background = theme.colorOrNil(x.style.background)
                p = x.parent
            }
        }
        guard let bg = background, bg.alpha >= 1 else {
            l.themeBits.remove(.group)
            if let mask = l.mask, mask is LoomGroupMask { l.mask = nil }
            l.sublayers?.first { $0 is LoomGroupBand }?.removeFromSuperlayer()
            if let old = l.groupBackground {
                l.groupBackground = nil
                if l.backgroundColor == old { l.backgroundColor = theme.colorOrNil(e.style.background) }
            }
            return
        }
        bindTheme(l, .group, keeping: .all)
        let mask = (l.mask as? LoomGroupMask) ?? LoomGroupMask()
        let frame = l.bounds.insetBy(dx: -4096, dy: -4096)
        if mask.frame != frame { mask.frame = frame }
        if l.mask !== mask { l.mask = mask }
        let band = (l.sublayers?.first { $0 is LoomGroupBand }) ?? {
            let b = LoomGroupBand()
            l.insertSublayer(b, at: 0)
            return b
        }()
        let strip = CGRect(x: 0, y: l.bounds.height, width: l.bounds.width, height: 1)
        if band.frame != strip { band.frame = strip }
        if band.backgroundColor != bg { band.backgroundColor = bg }
        if l.groupBackground != bg {
            let replace = l.backgroundColor == nil || l.backgroundColor == l.groupBackground
            l.groupBackground = bg
            if replace { l.backgroundColor = bg }
        }
    }

    private enum Slot {
        case append
        case first
        case above(CALayer)
        case below(CALayer)
    }

    private func attach(_ l: LoomLayer, _ e: Element, to host: CALayer) {
        observeBlendingGlassChange(e, structureChanged: true)
        if !e.style.blend.isEmpty { LoomSurfaceValues.blendThrough(host) }
        if initial {
            host.addSublayer(l)
            return
        }
        switch slot(for: e, in: host) {
        case .append:
            host.addSublayer(l)
        case let .above(previous):
            host.insertSublayer(l, above: previous)
        case let .below(next):
            host.insertSublayer(l, below: next)
        case .first:
            if let group = (host as? LoomLayer)?.surface?.glassGroup, group.blends,
               let tier = group.tiers.first?.host.layer, tier.superlayer === host {
                host.insertSublayer(l, above: tier)
                return
            }
            let layers = host.sublayers ?? []
            let i = layers.firstIndex { !Renderer.isUnderlay($0) } ?? layers.count
            host.insertSublayer(l, at: UInt32(i))
        }
    }

    static func restack(_ children: [Element], in host: CALayer) {
        guard let sublayers = host.sublayers, sublayers.count > 1 else { return }
        var layers: [CALayer] = []
        var budget = 512
        func collect(_ x: Element) {
            budget -= 1
            guard budget >= 0, !x.style.hidden else { return }
            if let l = x.renderObject as? CALayer {
                if l.superlayer === host { layers.append(l) }
                return
            }
            if x.kind.isTransparent || !x.rendered || x.renderObject == nil { x.children.forEach(collect) }
        }
        children.forEach(collect)
        guard budget >= 0, layers.count > 1 else { return }
        var index: [ObjectIdentifier: Int] = [:]
        index.reserveCapacity(sublayers.count)
        for (i, l) in sublayers.enumerated() { index[ObjectIdentifier(l)] = i }
        var last = -1
        var ordered = true
        for l in layers {
            guard let i = index[ObjectIdentifier(l)] else { continue }
            if i < last { ordered = false; break }
            last = i
        }
        guard !ordered else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for k in 1..<layers.count { host.insertSublayer(layers[k], above: layers[k - 1]) }
        CATransaction.commit()
    }

    static func isUnderlay(_ l: CALayer) -> Bool {
        l is LoomGradientLayer || l is LoomWallpaperLayer || l is LoomPathLayer || l is LoomBoxFillLayer || l is LoomGlassLayer || l is LoomGlassHostLayer || l is LoomBakedGlassLayer || l is LoomMaterialLayer || l is LoomGroupBand || l is LoomRippleLayer || (l.superlayer as? LoomLayer)?.surface?.hostedGlass?.layer === l
    }

    private func slot(for e: Element, in host: CALayer) -> Slot {
        var budget = 256
        func last(in x: Element) -> CALayer?? {
            budget -= 1
            if budget < 0 { return .some(nil) }
            if x.style.hidden { return nil }
            if let l = x.renderObject as? CALayer { return l.superlayer === host ? .some(l) : nil }
            if !x.kind.isTransparent && (!x.rendered || Renderer.needsLayer(x)) { return nil }
            for c in x.children.reversed() {
                if let found = last(in: c) { return found }
            }
            return nil
        }
        func first(in x: Element) -> CALayer?? {
            budget -= 1
            if budget < 0 { return .some(nil) }
            if x.style.hidden { return nil }
            if let l = x.renderObject as? CALayer { return l.superlayer === host ? .some(l) : nil }
            if !x.kind.isTransparent && (!x.rendered || Renderer.needsLayer(x)) { return nil }
            for c in x.children {
                if let found = first(in: c) { return found }
            }
            return nil
        }
        var walked: [(siblings: [Element], index: Int)] = []
        var current = e
        while let parent = current.parent {
            if current.style.aboveNatives, !raised.isEmpty, raised[ObjectIdentifier(current)]?.layer === host { return .first }
            if current.style.belowNatives, !lowered.isEmpty, lowered[ObjectIdentifier(current)]?.layer === host { return .first }
            if !scrollRaised.isEmpty, scrollRaised[ObjectIdentifier(current)]?.layer === host { return .first }
            if parent.isLazy {
                for level in walked {
                    for s in level.siblings[(level.index + 1)...] {
                        if let found = first(in: s) { return found.map { .below($0) } ?? .append }
                    }
                }
                return .append
            }
            let siblings = parent.children
            var i = siblings.count - 1
            while i >= 0, budget >= 0, siblings[i] !== current {
                i -= 1
                budget -= 1
            }
            if budget < 0 { return .append }
            if i > 0 {
                for s in siblings[..<i].reversed() {
                    if let found = last(in: s) { return found.map { .above($0) } ?? .append }
                }
            }
            if parent.renderObject is LoomLayer { return .first }
            if i >= 0 { walked.append((siblings, i)) }
            current = parent
        }
        return .first
    }

    var flattenRows = true
    var flattenDrawnBoxes = true

    private func renderFlat(_ e: Element, host: CALayer, frame: CGRect, still: Bool = false, cached: Bool = false, shift: CGFloat = 0) {
        var layer = e.renderObject as? FlatLayer
        let created = layer == nil
        let replaced = created && (e.renderObject != nil || e.rendered)
        if layer == nil {
            if let old = e.renderObject as? LoomLayer { recycle(old); liveLayers -= 1 }
            for c in e.children { detachKeepingSourceImages(c) }
            let l = dequeue(FlatLayer.self) as! FlatLayer
            l.renderer = self
            l.owner = e
            e.renderObject = l
            liveLayers += 1
            layer = l
        }
        let l = layer!
        let moved = l.superlayer === host && !created
        if !moved {
            observeBlendingGlassChange(e, structureChanged: true)
            if !e.style.blend.isEmpty { LoomSurfaceValues.blendThrough(host) }
            host.addSublayer(l)
        }
        let structural = moved && animation > 0 && !tracking && !still && !holdsRowContent
        let compensating = compensateShifts && !suppressesLayoutAnimations && animation == 0 && rowLevel && moved && !(pinning && navigating) && (shift != 0 || contentMoving || Renderer.moving(l))
        let implicit = structural && rowLevel && shift == 0 && !compensating && !walkingPin && l.modelZPosition == 0 && !Renderer.moving(l)
        let additive = (structural && rowLevel && !implicit) || compensating
        if implicit { l.mayMove = true } else if l.mayMove { Renderer.convertImplicit(l) }
        l.curve = structural && !additive && !implicit ? structuralCurve : nil
        l.geometryOnly = true
        l.animating = structural && !additive && !implicit
        let oldSize = l.bounds.size
        let sizeChanged = oldSize != frame.size
        if sizeChanged { l.bounds = CGRect(origin: .zero, size: frame.size) }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        if rowLevel, animation > 0, !rowMotionOrigins.isEmpty, let block = rowBlockShift(e) {
            addResidual(l, from: CGPoint(x: center.x, y: center.y + block), to: center, oldSize: frame.size, newSize: frame.size, curve: structuralCurve)
            noteMotionReference(l, shift: block)
        } else {
            if additive { addResidual(l, from: CGPoint(x: l.position.x, y: l.position.y + shift), to: center, oldSize: oldSize, newSize: frame.size, curve: compensating ? Renderer.compensationCurve : structuralCurve) }
            if implicit { addImplicit(l, from: l.position, to: center, oldSize: oldSize, newSize: frame.size) }
            if created, rowLevel, animation > 0, !rowMotionOrigins.isEmpty, let origin = rowMotionOrigin(e, center: center, size: frame.size) {
                let from = CGPoint(x: origin.center.x, y: origin.center.y + shift)
                addResidual(l, from: from, to: center, oldSize: origin.size, newSize: frame.size, curve: structuralCurve)
                if !pendingGhosts.isEmpty, let ghost = pendingGhosts.removeValue(forKey: ghostRowKey(e)) {
                    morphGhost(ghost, into: l, from: from, oldSize: origin.size, to: center, size: frame.size)
                }
            } else if created, rowLevel, !suppressesLayoutAnimations, rowMotionOrigins.isEmpty, !lingeringMotions.isEmpty, let late = lingeringShift(e) {
                addLateResidual(l, dy: late.shift, linger: late.linger)
            }
        }
        if l.position != center {
            counters.moved &+= 1
            l.position = center
            if e.hitFlags & LoomView.hitPosed != 0 { LoomView.noteEscape(e) }
        }
        l.geometryOnly = false
        let opacity = Float(e.style.opacity)
        if l.modelOpacity != opacity {
            l.animating = structural && animatesEverything
            if l.animating { l.curve = structuralCurve }
            l.opacity = opacity
        }
        l.animating = false
        l.curve = nil
        let clip = e.style.clip
        if l.modelMasksToBounds != clip { l.masksToBounds = clip }
        let radius = clip ? min(e.style.cornerRadius, min(frame.width, frame.height) / 2) : 0
        if l.modelCornerRadius != radius { l.cornerRadius = radius }
        if sizeChanged || !l.isPainted || !e.dirty.isSubset(of: [.moved, .opacity]) || e.children.contains(where: { $0.touched }) {
            counters.flatPlanned &+= 1
            let plan = Flattener.plan(e, theme: theme, scale: scale, interfaceScale: interfaceScale, text: textSystem, lift: isSourceImage)
            if cached, plan.overlays.isEmpty, l.show(plan.ops, size: frame.size, scale: scale) {
                l.clearOverlays()
            } else if cached, plan.overlays.isEmpty, let key = FlatImageKey(plan.ops, size: frame.size, scale: scale, space: l.rasterSpace) {
                l.clearOverlays()
                l.generation += 1
                let image = key.image(plan.ops, size: frame.size, scale: scale)
                if l.contents as CFTypeRef? !== image as CFTypeRef? { l.contents = image }
                else { l.keepDisplayedContents() }
            } else {
                let prefetch = activeCreateMargin > createMargin
                let repaint = !rescaling && !prefetch && l.isPainted && !sizeChanged
                counters.flatPainted &+= 1
                l.paint(plan, size: frame.size, scale: scale, async: prefetch || repaint, repaint: repaint)
            }
        }
        if images != nil {
            var index: UInt32 = 0
            placeSourceImages(e, in: l, origin: CGPoint(x: -e.frame.minX, y: -e.frame.minY), appears: !reattaching && !Renderer.realizedRow(e), index: &index)
            if !l.overlays.isEmpty { l.orderOverlays(above: liftedLayers(e)) }
        }
        if created && !replaced && !initial && !reattaching && animation > 0 && !Renderer.realizedRow(e) { appear(e, l) }
        if created { bindTheme(l, .flat, keeping: []) }
        clearSubtree(e)
    }

    private func rowBlockShift(_ e: Element) -> CGFloat? {
        var row = e
        while let parent = row.parent, !parent.isLazy { row = parent }
        guard let list = row.parent, let origin = rowMotionOrigins[ObjectIdentifier(list)], let i = row.locals.last?.asInt,
              list.rowCount == origin.offsets.count, i != origin.anchor else { return nil }
        return i < origin.anchor ? origin.above : origin.below
    }

    private func lingeringShift(_ e: Element) -> (shift: CGFloat, linger: LoomRowMotionLinger)? {
        var row = e
        while let parent = row.parent, !parent.isLazy { row = parent }
        guard let list = row.parent, let linger = lingeringMotions[ObjectIdentifier(list)], CACurrentMediaTime() < linger.end,
              let i = row.locals.last?.asInt, list.rowCount == linger.origin.offsets.count, i != linger.origin.anchor else { return nil }
        return (i < linger.origin.anchor ? linger.origin.above : linger.origin.below, linger)
    }

    private final class MotionReference {
        weak var layer: CALayer?
        let key: String

        init(layer: CALayer, key: String) {
            self.layer = layer
            self.key = key
        }
    }

    private var motionReference: MotionReference?

    func resetMotionReference() {
        motionReference = nil
    }

    private func noteMotionReference(_ l: CALayer, shift: CGFloat) {
        guard abs(shift) > 0.001, motionReference == nil else { return }
        motionReference = MotionReference(layer: l, key: Renderer.residualPrefix + String(slideSerial))
    }

    private func motionBegan() -> CFTimeInterval? {
        guard let reference = motionReference, let layer = reference.layer, let animation = layer.animation(forKey: reference.key), animation.beginTime > 0 else { return nil }
        return layer.convertTime(animation.beginTime, to: nil)
    }

    private func addLateResidual(_ l: CALayer, dy: CGFloat, linger: LoomRowMotionLinger) {
        guard abs(dy) > 0.001 else { return }
        let animation = linger.curve.animation(keyPath: "position", from: NSValue(point: CGPoint(x: 0, y: dy)), to: NSValue(point: .zero), additive: true)
        if let began = motionBegan() {
            animation.beginTime = l.convertTime(began, from: nil)
        }
        slideSerial &+= 1
        l.add(animation, forKey: Renderer.residualPrefix + String(slideSerial))
    }

    private func rowMotionOrigin(_ e: Element, center: CGPoint, size: CGSize) -> (center: CGPoint, size: CGSize)? {
        var row = e
        while let parent = row.parent, !parent.isLazy { row = parent }
        guard let list = row.parent, let origin = rowMotionOrigins[ObjectIdentifier(list)], let i = row.locals.last?.asInt,
              list.rowCount == origin.offsets.count, i >= 0, i < origin.offsets.count, i < list.rowOffsets.count, i < list.rowHeightList.count else { return nil }
        let dy = origin.offsets[i] - list.rowOffsets[i]
        let height = list.rowHeightList[i]
        guard row === e || abs(e.frame.height - height) < 0.5 else { return (CGPoint(x: center.x, y: center.y + dy), size) }
        let dh = origin.heights[i] - height
        return (CGPoint(x: center.x, y: center.y + dy + dh / 2), CGSize(width: size.width, height: max(0, size.height + dh)))
    }

    private func nestedWindowMoves(_ e: Element, _ visible: CGRect?) -> Bool {
        guard e.kind == .list, let v = visible else { return false }
        let inner = v.offsetBy(dx: -e.frame.minX, dy: -e.frame.minY)
        for fe in e.children where fe.isLazy {
            guard fe.rowOffsets.count == fe.rowCount else { return true }
            if fe.stickyRows != nil || fe.pinnedRow != nil || fe.touched { return true }
            let keep = rowRange(fe, inner, keepMargin)
            let create = rowRange(fe, inner, activeCreateMargin)
            let sure = fe.createdRange
            if !create.isEmpty && (create.lowerBound < sure.lowerBound || create.upperBound > sure.upperBound) { return true }
            let rendered = fe.renderedRange
            if rendered.lowerBound + deferredDetach * 2 < keep.lowerBound || rendered.upperBound > keep.upperBound + deferredDetach * 2 { return true }
        }
        return false
    }

    static func isLazyRow(_ e: Element) -> Bool {
        var p = e.parent
        while let x = p {
            if x.isLazy { return true }
            if !x.kind.isTransparent { return false }
            p = x.parent
        }
        return false
    }

    static func realizedRow(_ e: Element) -> Bool {
        var x = e
        var topLayer = e.dirty.contains(.created)
        var inserted = e.dirty.contains(.inserted)
        while let p = x.parent {
            if p.isLazy {
                if x.dirty.contains(.created) && !x.dirty.contains(.inserted) { return true }
                return topLayer && !inserted
            }
            x = p
            if !x.kind.isTransparent { topLayer = false }
            if x.dirty.contains(.inserted) { inserted = true }
        }
        return false
    }

    func isSourceImage(_ e: Element) -> Bool {
        e.kind == .image && images?.handles(e.style.image) == true
    }

    private func liftedLayers(_ e: Element) -> [CALayer?] {
        var out: [CALayer?] = []
        func visit(_ e: Element) {
            if e.style.hidden { return }
            if isSourceImage(e) {
                out.append(e.renderObject as? CALayer)
                return
            }
            for c in e.children { visit(c) }
        }
        visit(e)
        return out
    }

    private func placeSourceImages(_ e: Element, in flat: FlatLayer, origin: CGPoint, appears: Bool, index: inout UInt32) {
        if e.style.hidden {
            if e.renderObject != nil || !e.children.isEmpty { detach(e) }
            return
        }
        guard e.kind == .image else {
            let children = e.children
            if children.isEmpty { return }
            let childOrigin = e.kind.isTransparent ? origin : e.frame.offsetBy(dx: origin.x, dy: origin.y).origin
            let first = index
            for c in children { placeSourceImages(c, in: flat, origin: childOrigin, appears: appears, index: &index) }
            if index - first > 1, e.kind == .forEach, e.dirty.contains(.children), !initial, flat.overlays.isEmpty {
                Renderer.restack(children, in: flat)
            }
            return
        }
        guard images?.handles(e.style.image) == true else {
            if e.renderObject is ImageLayer { detach(e) }
            return
        }
        let r = e.frame.offsetBy(dx: origin.x, dy: origin.y)
        var layer = e.renderObject as? ImageLayer
        let created = layer == nil
        if layer == nil {
            if let old = e.renderObject as? LoomLayer { recycle(old); liveLayers -= 1 }
            let l = dequeue(ImageLayer.self) as! ImageLayer
            l.owner = e
            e.renderObject = l
            liveLayers += 1
            layer = l
        }
        let l = layer!
        if l.superlayer !== flat { flat.insertSublayer(l, at: index) }
        index += 1
        let box = fractionalFrames && e.style.fractionalFrame ? r.inset(by: e.style.padding) : snap(r.inset(by: e.style.padding))
        if l.bounds.size != box.size { l.bounds = CGRect(origin: .zero, size: box.size) }
        let center = CGPoint(x: box.midX, y: box.midY)
        if l.position != center { l.position = center }
        paint(e, l)
        if created && allowsTransitions && appears { appear(e, l) }
    }

    private func clearSubtree(_ e: Element) {
        e.touched = false
        e.dirty = []
        e.rendered = true
        for c in e.children { clearSubtree(c) }
    }

    private func appear(_ e: Element, _ l: LoomLayer) {
        if quietAppears { return }
        if e.style.transition.isEmpty {
            var parent = e.parent
            while let element = parent {
                if element.style.transition == "none" { return }
                if element.renderObject != nil { break }
                parent = element.parent
            }
        }
        let side = Renderer.appearKind(e.style.transition)
        let (appearKind, duration, timing) = Renderer.motion(side, owner: e)
        let (appearName, appearScale) = Renderer.scaled(appearKind)
        if appearName == "none" { return }
        defer {
            appearBlur(l, kind: side, duration: duration, timing: timing)
            appearOffset(e, l, side: side, duration: duration, timing: timing)
        }
        if let slide = LoomSlide(appearName) {
            let offset = slide.offset(distance: appearScale, size: l.bounds.size, flipped: true)
            l.add(LoomSlide.position(from: offset, to: .zero, spring: Renderer.sideCurve(side) == "spring", duration: duration, timing: timing), forKey: "appear")
            if slide.fade {
                l.add(Renderer.sideOpacity(from: 0, to: nil, curve: nil, duration: duration, timing: LoomSlide.fadeTiming(spring: Renderer.sideCurve(side) == "spring", timing: timing)), forKey: "appearOpacity")
            }
            return
        }
        switch appearName {
        case "softGrow", "softGrowHold", "nativeSoftGrow":
            let scale = Renderer.softScaleAnimation(from: appearScale ?? 0.1, to: 1, duration: duration)
            if appearName == "softGrowHold" {
                scale.isRemovedOnCompletion = false
                scale.fillMode = .forwards
            }
            l.add(scale, forKey: "appear")
            l.add(Renderer.softFade(from: 0, to: 1), forKey: "appearOpacity")
        case "grow", "springGrow":
            l.add(Renderer.scaleAnimation(from: appearScale ?? 0.2, to: 1, spring: appearName == "springGrow", duration: duration, timing: timing), forKey: "appear")
            let o = CABasicAnimation(keyPath: "opacity")
            o.fromValue = 0
            o.duration = duration
            o.timingFunction = timing
            l.add(o, forKey: "appearOpacity")
        case "fade", "opacity":
            if let named = Renderer.sideCurve(side) {
                l.add(Renderer.sideOpacity(from: 0, to: nil, curve: named, duration: duration, timing: timing), forKey: "appear")
                break
            }
            if let own = e.style.animationCurve {
                l.add(own.animation(keyPath: "opacity", from: 0), forKey: "appear")
                break
            }
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 0
            a.duration = max(0.2, animation)
            l.add(a, forKey: "appear")
        case "scale", "pop":
            let a = CASpringAnimation(keyPath: "transform.scale")
            a.fromValue = 0.6
            a.toValue = 1
            a.damping = 14
            a.duration = a.settlingDuration
            l.add(a, forKey: "appear")
            let o = CABasicAnimation(keyPath: "opacity")
            o.fromValue = 0
            o.duration = 0.2
            l.add(o, forKey: "appearOpacity")
        case "bounce":
            let a = CASpringAnimation(keyPath: "transform.scale")
            a.fromValue = appearScale ?? 0.1
            a.toValue = 1
            a.mass = 5
            a.stiffness = 900
            a.damping = 88
            a.duration = a.settlingDuration
            a.speed = Float(a.settlingDuration / 0.3)
            l.add(a, forKey: "appear")
            let o = CABasicAnimation(keyPath: "opacity")
            o.fromValue = 0
            o.duration = 0.2
            o.timingFunction = CAMediaTimingFunction(name: .easeOut)
            l.add(o, forKey: "appearOpacity")
        case "slideLeading":
            let a = CABasicAnimation(keyPath: "transform.translation.x")
            a.fromValue = e.mirroredInParent ? (l.superlayer?.bounds.width ?? l.frame.maxX) - l.frame.minX : -l.frame.maxX
            a.duration = 0.2
            a.timingFunction = CAMediaTimingFunction(name: .easeOut)
            l.add(a, forKey: "appear")
            let o = CABasicAnimation(keyPath: "opacity")
            o.fromValue = 0
            o.duration = 0.2
            o.timingFunction = CAMediaTimingFunction(name: .easeOut)
            l.add(o, forKey: "appearOpacity")
        case "slide":
            let a = CABasicAnimation(keyPath: "transform.translation.y")
            a.fromValue = 12
            a.duration = 0.25
            a.timingFunction = CAMediaTimingFunction(name: .easeOut)
            l.add(a, forKey: "appear")
            let o = CABasicAnimation(keyPath: "opacity")
            o.fromValue = 0
            o.duration = 0.25
            l.add(o, forKey: "appearOpacity")
        default:
            if animation > 0 {
                let a = CABasicAnimation(keyPath: "opacity")
                a.fromValue = 0
                a.duration = animation
                a.timingFunction = CAMediaTimingFunction(name: .easeOut)
                l.add(a, forKey: "appear")
            }
        }
    }

    private func paint(_ e: Element, _ l: LoomLayer) {
        counters.painted &+= 1
        let s = e.style
        var bits: ThemeBits = []
        switch e.kind {
        case .divider:
            l.backgroundColor = theme.color(s.foreground ?? s.background, default: "separator")
            if !((s.foreground ?? s.background)?.isLiteral ?? false) { bits.insert(.base) }
        case .progress, .slider, .stepSlider, .radialProgress, .infiniteProgress, .voiceBlob, .pieChart, .fireTimer, .waveform, .chart, .chartPreview, .chartLegend:
            l.backgroundColor = nil
        case .storyRing, .glassWave:
            l.backgroundColor = nil
        case .colorPicker:
            break
        case .circle:
            l.backgroundColor = theme.colorOrNil(s.background ?? s.foreground)
            l.cornerRadius = min(l.bounds.width, l.bounds.height) / 2
            if let r = s.background ?? s.foreground, !r.isLiteral { bits.insert(.base) }
        case .rect:
            l.backgroundColor = theme.colorOrNil(s.background ?? s.foreground)
            l.cornerRadius = min(s.cornerRadius, min(l.bounds.width, l.bounds.height) / 2)
            repaintDrawnBox(l, s)
            if let r = s.background ?? s.foreground, !r.isLiteral { bits.insert(.base) }
        case .textField where hostsNative(.textField):
            l.backgroundColor = nil
            l.themeBits = []
            return
        case .textField:
            l.backgroundColor = theme.color(s.background, default: "surface")
            l.cornerRadius = s.cornerRadius > 0 ? s.cornerRadius : 6
            if !(s.background?.isLiteral ?? false) { bits.insert(.base) }
        case .segments where hostsNative(.segments):
            l.backgroundColor = nil
            l.themeBits = []
            return
        case .toggle where hostsNative(.toggle):
            l.backgroundColor = nil
            l.themeBits = []
            return
        case .searchField where hostsNative(.searchField):
            l.backgroundColor = nil
            l.themeBits = []
            return
        case .toggle:
            break
        default:
            let bg = s.hoverColor != nil || s.pressColor != nil || e.defaultHoverFeedback ? stateBackground(e, pressed: pressTarget === e, hovered: hoverBackground === e) : theme.colorOrNil(s.background) ?? l.groupBackground
            if (l.shader.map { $0.background } ?? l.backgroundColor) != bg { l.backgroundColor = bg }
            let radius = min(s.cornerRadius, min(l.bounds.width, l.bounds.height) / 2)
            if l.modelCornerRadius != radius { l.cornerRadius = radius }
            repaintDrawnBox(l, s)
            if let r = s.background, !r.isLiteral { bits.insert(.base) } else if l.groupBackground != nil { bits.insert(.base) }
        }
        let border = grid.stroke(s.borderWidth)
        if (l.shader?.borderWidth ?? l.borderWidth) != border { l.borderWidth = border }
        if s.borderWidth > 0 {
            l.borderColor = theme.color(s.borderColor, default: "separator")
            if !(s.borderColor?.isLiteral ?? false) { bits.insert(.border) }
        }
        let opacity = Float(s.opacity)
        if l.modelOpacity != opacity { l.opacity = opacity }
        if s.shadow > 0 {
            l.shadowOpacity = 0.18
            l.shadowRadius = s.shadow
            l.shadowOffset = CGSize(width: 0, height: s.shadow / 3)
            l.shadowColor = LoomTheme.rgb(0)
            l.shadowPath = shadowPath(l, e, s)
        } else if l.modelShadowOpacity != 0 {
            l.shadowOpacity = 0
        }
        let clip = (s.clip || e.kind.isScroll || e.kind == .infiniteProgress) && s.shadow == 0 && (s.backdrop == .null || LoomSurfaceValues.field(s.backdrop, "material")?.text != "glass")
        if l.modelMasksToBounds != clip { l.masksToBounds = clip }
        if s.pressScale != 1 && l.edgeAntialiasingMask != [] { l.edgeAntialiasingMask = [] }
        applyTransform(e, l, s)
        applyEffects(l, e, s)
        if s.cube != .null || (!cubes.isEmpty && cubes[ObjectIdentifier(l)] != nil) { applyCube(e, l) }
        if Renderer.cubeContainer(of: e) != nil { applyCubeFace(e, l) }
        if e.kind == .svg { applyVector(l, e) }
        if s.glassGroup >= 0 || l.surface?.glassGroup != nil { applyGlassGroup(l, e) }
        if s.hasSurface || e.kind == .segments || e.kind == .scene3D || e.kind == .particles || l.surface != nil || l.customTiming { applySurface(l, e) }
        if let i = l as? ImageLayer { i.source = images } else if e.kind == .segments, let sg = l as? SegmentsLayer {
            if sg.images !== images { sg.images = images }
            if sg.renderer !== self { sg.renderer = self }
        }
        if let t = l as? TextLayer {
            if t.renderer !== self { t.renderer = self }
            if e.textStamp != e.styleStamp { textSystem?.refreshPaintOnly(e) }
        }
        prepareState(l, e)
        l.configure(e, theme: theme)
        if !hasVerticalSlider, e.kind == .slider, s.vertical { hasVerticalSlider = true }
        applyShader(l, e, s)
        mountBlendingGlassTier(l)
        if Renderer.configureReadsTheme(l) && (e.kind != .image || !isSourceImage(e)) { bits.insert(.configure) }
        if l.hasEffectSublayers || s.shadowStyle != .null { bits.insert(.effects) }
        if e.kind == .svg { bits.insert(.vector) }
        if s.hasSurface || e.kind == .segments || e.kind == .scene3D || e.kind == .particles || l.surface != nil || l.customTiming { bits.insert(.surface) }
        if l.shader != nil { bits.insert(.shader) }
        bindTheme(l, bits, keeping: [.group, .hosted])
    }

    @inline(__always) static func configureReadsTheme(_ l: LoomLayer) -> Bool {
        let t = type(of: l)
        return t != LoomLayer.self && t != FieldLayer.self && t != FlatLayer.self
    }

    @inline(__always) private func bindTheme(_ l: LoomLayer, _ bits: ThemeBits, keeping: ThemeBits) {
        let merged = bits.union(l.themeBits.intersection(keeping))
        l.themeBits = merged
        if l.themeSlot < 0, !merged.isEmpty {
            l.themeSlot = Int32(themeBindings.count)
            themeBindings.append(l)
        }
    }

    private func unbindTheme(_ l: LoomLayer) {
        let slot = Int(l.themeSlot)
        l.themeSlot = -1
        l.themeBits = []
        themeBindings[slot] = nil
        deadBindings += 1
    }

    private func compactBindings() {
        var live: [LoomLayer?] = []
        live.reserveCapacity(themeBindings.count - deadBindings)
        for case let layer? in themeBindings {
            layer.themeSlot = Int32(live.count)
            live.append(layer)
        }
        themeBindings = live
        deadBindings = 0
    }

    func recolor() -> LoomRecolorResult {
        (hostView as? LoomView)?.invalidateRenderedText()
        var result = LoomRecolorResult()
        if deadBindings > 0 && deadBindings * 2 > themeBindings.count { compactBindings() }
        guard !themeBindings.isEmpty else { return result }
        TextRasterizer.shared.beginSync()
        FlatRasterizer.shared.beginSync()
        for i in themeBindings.indices {
            guard let layer = themeBindings[i], !layer.themeBits.isEmpty, let element = layer.owner else { continue }
            let bits = layer.themeBits
            result.layers += 1
            result.properties += bits.rawValue.nonzeroBitCount
            if !recolor(element, layer, bits) { result.reshaped += 1 }
            if let text = layer as? TextLayer, text.textTrackLayer != nil, text.textTrackStale {
                text.keyframes = nil
                applyKeyframes(element, text)
            }
        }
        FlatRasterizer.shared.endThemeSync()
        TextRasterizer.shared.endThemeSync()
        TextRasterizer.shared.flushBatch()
        FlatRasterizer.shared.flush()
        return result
    }

    private func adoptText(_ e: Element) -> Bool {
        guard let box = e.textLayout as? TextBox, let text = textSystem else { return true }
        if text.adopt(box) { return true }
        e.invalidateLayout()
        e.dirty.insert(.layout)
        return false
    }

    private func adoptTexts(_ e: Element) -> Bool {
        var ok = e.kind == .text ? adoptText(e) : true
        for c in e.children where !c.style.hidden { ok = adoptTexts(c) && ok }
        return ok
    }

    private func recolor(_ e: Element, _ l: LoomLayer, _ bits: ThemeBits) -> Bool {
        let s = e.style
        if bits.contains(.flat), let f = l as? FlatLayer {
            guard adoptTexts(e) else { return false }
            f.paint(Flattener.plan(e, theme: theme, scale: scale, interfaceScale: interfaceScale, text: textSystem, lift: isSourceImage), size: f.bounds.size, scale: scale, async: false)
            return true
        }
        var ok = true
        if bits.contains(.base) {
            switch e.kind {
            case .divider:
                l.backgroundColor = theme.color(s.foreground ?? s.background, default: "separator")
            case .circle:
                l.backgroundColor = theme.colorOrNil(s.background ?? s.foreground)
            case .rect:
                l.backgroundColor = theme.colorOrNil(s.background ?? s.foreground)
                repaintDrawnBox(l, s)
            case .textField:
                l.backgroundColor = theme.color(s.background, default: "surface")
            default:
                let bg = theme.colorOrNil(s.background) ?? l.groupBackground
                if (l.shader.map { $0.background } ?? l.backgroundColor) != bg { l.backgroundColor = bg }
                repaintDrawnBox(l, s)
            }
        }
        if bits.contains(.border) { l.borderColor = theme.color(s.borderColor, default: "separator") }
        if bits.contains(.configure) {
            if e.kind == .text { ok = adoptText(e) }
            if ok { l.configure(e, theme: theme) }
        }
        if bits.contains(.effects) { applyEffects(l, e, s) }
        if bits.contains(.vector) { applyVector(l, e) }
        if bits.contains(.surface) { applySurface(l, e) }
        if let member = l.surface?.hostedGlass, member.refreshPlacement, let tier = member.group {
            placeGlassMember(member, in: tier)
        }
        if bits.contains(.shader) { applyShader(l, e, s) }
        if bits.contains(.group) { applyGroup(e, l) }
        if bits.contains(.hosted) {
            l.hosted?.update(e, size: l.bounds.size, scale: scale, space: space, theme: theme)
        }
        mountBlendingGlassTier(l)
        return ok
    }

    func applyTransform(_ e: Element, _ l: LoomLayer, _ s: ElementStyle) {
        if let c = composer, let t = c.transform(e, s, curve: s.animation > 0 ? l.curve : nil) {
            LoomView.notePose(e, !CATransform3DIsIdentity(t))
            if !CATransform3DEqualToTransform(l.transform, t) {
                let animating = l.animating
                l.animating = false
                l.transform = t
                l.animating = animating
                noteHostGeometry(e, l, fresh: false)
            }
            return
        }
        let local = Renderer.localTransform(e, s, pose: true)
        LoomView.notePose(e, local != nil)
        var t = local ?? CATransform3DIdentity
        if let press = l.pressTransform { t = CATransform3DConcat(t, press) }
        guard !CATransform3DEqualToTransform(l.transform, t) else { return }
        l.transform = t
        noteHostGeometry(e, l, fresh: false)
    }

    var touchedPanels: [Element] = []

    @inline(never) func panels3D(_ scene: Element) -> [Element] {
        guard scene.style.panel3d != .null else { return [] }
        var out: [Element] = []
        Element.forEachPanel3D(in: scene) { p in
            out.append(p)
            if p.touched || p.dirty.rawValue != 0 { touchedPanels.append(p) }
        }
        return out
    }

    static func localTransform(_ e: Element, _ s: ElementStyle, pose: Bool) -> CATransform3D? {
        let r3 = s.rotation3D, tm = s.transform
        var rotation3D: CATransform3D?
        if case .null = r3 {} else { rotation3D = LoomEffects.rotation3D(r3) }
        var matrix: CATransform3D?
        if case .null = tm {} else if e.kind != .scene3D { matrix = LoomSurfaceValues.matrix(tm) }
        let offsetX = pose ? s.offsetX : 0, offsetY = pose ? s.offsetY : 0, rotation = pose ? s.rotation : 0
        let sx = s.flipsForRightToLeft ? -(s.scale * s.scaleX) : s.scale * s.scaleX, sy = s.scale * s.scaleY
        let pointer = s.pointerTransform == .null ? nil : (e.renderObject as? LoomLayer)?.surface?.pointer?.transform
        guard pointer != nil || offsetX != 0 || offsetY != 0 || sx != 1 || sy != 1 || rotation != 0 || rotation3D != nil || matrix != nil else { return nil }
        var t = CATransform3DIdentity
        if offsetX != 0 || offsetY != 0 { t = CATransform3DTranslate(t, offsetX, offsetY, 0) }
        if sx != 1 || sy != 1 { t = CATransform3DScale(t, sx, sy, 1) }
        if rotation != 0 { t = CATransform3DRotate(t, rotation * .pi / 180, 0, 0, 1) }
        if let r = rotation3D { t = CATransform3DConcat(r, t) }
        if let m = matrix { t = CATransform3DConcat(m, t) }
        return pointer.map { CATransform3DConcat($0, t) } ?? t
    }

    @inline(__always) private func skipsPage(_ c: Element) -> Bool {
        guard let owner = pagerOwner, !c.kind.isTransparent, !owner.pageAttached(c) else { return false }
        if c.rendered || c.renderObject != nil { detach(c) }
        return true
    }

    @inline(__always) private func createsPage(_ c: Element) -> Bool {
        pagerOwner != nil && !c.kind.isTransparent && !c.rendered
    }

    private func passesThrough(_ e: Element, host: CALayer) -> Bool {
        switch e.kind {
        case .vstack, .hstack, .zstack, .grid, .wrap, .button: break
        default: return false
        }
        guard e.rendered, let l = e.renderObject as? LoomLayer, LoomLayerRedirects.isClass(l, LoomLayer.self) else { return false }
        return l.superlayer === host && l.surface == nil && l.shader == nil && l.keyframes == nil && !walkingLifted
    }

    private func paintMotion(_ e: Element, _ l: LoomLayer) {
        counters.motionPainted &+= 1
        if e.dirty.contains(.paint), l.shader != nil {
            paintUniforms(e, l)
            return
        }
        if e.dirty.contains(.paint) {
            let s = e.style
            let bg = theme.colorOrNil(s.background ?? s.foreground)
            if l.backgroundColor != bg { l.backgroundColor = bg }
            repaintDrawnBox(l, s)
            recolorRenders &+= 1
        }
        if e.dirty.contains(.transform) {
            switch e.kind {
            case .chart: (l as? ChartLayer)?.updateRange(e.style.chartRange)
            case .chartPreview: (l as? ChartPreviewLayer)?.updateRange(e.style.chartRange)
            default: break
            }
        }
        if let bar = l as? BarLayer, bar.linear != nil, l.shader == nil, l.surface == nil {
            let s = e.style
            if e.dirty.contains(.opacity) {
                let opacity = Float(s.opacity)
                if l.modelOpacity != opacity { l.opacity = opacity }
            }
            if e.dirty.contains(.transform) {
                if s.scale != 1 || s.rotation != 0 || s.offsetX != 0 || s.offsetY != 0 || !CATransform3DIsIdentity(l.transform) { applyTransform(e, l, s) }
                bar.configureMotion(e, style: s, theme: { theme })
            }
            return
        }
        if let check = l as? CheckboxLayer, l.shader == nil, l.surface == nil {
            let s = e.style
            if e.dirty.contains(.opacity) {
                let opacity = Float(s.opacity)
                if l.modelOpacity != opacity { l.opacity = opacity }
            }
            if e.dirty.contains(.transform) {
                if s.scale != 1 || s.rotation != 0 || s.offsetX != 0 || s.offsetY != 0 || !CATransform3DIsIdentity(l.transform) { applyTransform(e, l, s) }
                check.setSelected(s.value != 0, animated: true)
            }
            return
        }
        let check = l as? CheckboxLayer
        let plain = LoomLayerRedirects.isClass(l, LoomLayer.self) || l is ImageLayer || l is TextLayer || e.kind == .chart || e.kind == .chartPreview
        guard plain, check == nil, l.shader == nil, l.surface == nil, !e.style.hasSurface else {
            paint(e, l)
            return
        }
        if e.dirty.contains(.opacity) {
            let opacity = Float(e.style.opacity)
            if l.modelOpacity != opacity { l.opacity = opacity }
        }
        if e.dirty.contains(.transform) {
            applyTransform(e, l, e.style)
            if e.style.cube != .null || (!cubes.isEmpty && cubes[ObjectIdentifier(l)] != nil) { applyCube(e, l) }
        }
        if Renderer.cubeContainer(of: e) != nil { applyCubeFace(e, l) }
    }

    private func paintUniforms(_ e: Element, _ l: LoomLayer) {
        let s = e.style
        if e.dirty.contains(.opacity) {
            let opacity = Float(s.opacity)
            if l.modelOpacity != opacity { l.opacity = opacity }
        }
        if e.dirty.contains(.transform) { applyTransform(e, l, s) }
        applyShader(l, e, s)
        uniformRenders &+= 1
        guard let state = l.shader else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let inputs = state.inputs { inputs.refresh() }
        state.refresh()
        CATransaction.commit()
    }

    var grid: LoomInterfaceScale { LoomInterfaceScale(factor: interfaceScale, density: scale) }

    func snap(_ r: CGRect) -> CGRect {
        guard LoomRuntimeLimits.isSane(r) else { return .zero }
        let s = scale
        let x0 = (r.minX * s).rounded() / s, y0 = (r.minY * s).rounded() / s
        let x1 = (r.maxX * s).rounded() / s, y1 = (r.maxY * s).rounded() / s
        return CGRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
    }

    func layerFrame(_ e: Element, in target: CALayer) -> CGRect? {
        guard let l = e.renderObject as? CALayer, l.superlayer != nil else { return nil }
        return l.convert(l.bounds, to: target)
    }

    func contentFrame(_ e: Element, in host: CALayer? = nil) -> CGRect? {
        guard e.kind == .media, let entry = mediaFrames[ObjectIdentifier(e)] else { return nil }
        if let host, entry.host !== host { return entry.host.convert(entry.frame, to: host) }
        return entry.frame
    }

    func contentFrame(_ e: Element, convertedTo target: CALayer) -> CGRect? {
        guard e.kind == .media, let entry = mediaFrames[ObjectIdentifier(e)] else { return nil }
        return entry.host.convert(entry.frame, to: target)
    }

    func contentFrameInRoot(_ e: Element) -> CGRect? {
        guard e.kind == .media, let entry = mediaFrames[ObjectIdentifier(e)] else { return nil }
        return frameInRoot(entry.frame, in: entry.host)
    }

    func layerFrameInRoot(_ e: Element) -> CGRect? {
        guard let l = e.renderObject as? CALayer, l.superlayer != nil else { return nil }
        return frameInRoot(l.bounds, in: l)
    }

    private func frameInRoot(_ frame: CGRect, in layer: CALayer) -> CGRect {
        if !raised.isEmpty || !lowered.isEmpty, let r = raisedFrame(layer, frame: frame) { return r }
        if !scrollRaised.isEmpty, let r = scrollRaisedFrame(layer, frame: frame) { return r }
        if LoomShaders.live > 0, let r = shadedFrameInRoot(layer, frame: frame) { return r }
        return layer.convert(frame, to: root)
    }
}

struct ViewportImage {
    weak var element: Element?
    weak var layer: LoomLayer?
    var rect: CGRect
}

extension Renderer {
    static let viewportPrefix = "loom.viewport."
    static let viewportFlightKey = viewportPrefix + "flight"
    private static let viewportFlightSignatureKey = "loom.viewport.flight.sig"
    private static let unitRect = CGRect(x: 0, y: 0, width: 1, height: 1)

    static func viewportRect(_ mode: String) -> CGRect? {
        guard mode.hasPrefix("viewport") else { return nil }
        let fields = mode.dropFirst("viewport".count).split(whereSeparator: { $0.isWhitespace || $0 == "," })
        guard fields.count == 4 else { return nil }
        let values = fields.compactMap { Double($0) }.map { CGFloat($0) }
        guard values.count == 4, values.allSatisfy({ $0.isFinite }), values[2] > 0, values[3] > 0 else { return nil }
        return CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
    }

    func noteViewportImage(_ e: Element, _ l: LoomLayer) {
        let id = ObjectIdentifier(l)
        if let rect = Renderer.viewportRect(e.style.contentMode) {
            var all: [ObjectIdentifier: ViewportImage] = [:]
            swap(&all, &viewportImages)
            all[id] = ViewportImage(element: e, layer: l, rect: rect)
            swap(&all, &viewportImages)
        } else if !viewportImages.isEmpty, takeViewportImage(id) != nil {
            Renderer.resetViewport(l)
        }
    }

    static func resetViewport(_ l: CALayer) {
        if l.contentsRect != unitRect { l.contentsRect = unitRect }
        for key in l.animationKeys() ?? [] where key.hasPrefix(viewportPrefix) { l.removeAnimation(forKey: key) }
    }

    static func viewport(of layer: CALayer) -> ScrollLayer? {
        var current = layer.superlayer
        while let candidate = current {
            if let scroll = candidate as? ScrollLayer { return scroll }
            current = candidate.superlayer
        }
        return nil
    }

    static func contentsAreFlipped(_ l: CALayer) -> Bool {
        var flipped = false
        var current: CALayer? = l
        while let layer = current {
            if let view = layer.delegate as? NSView { return view.isFlipped != flipped }
            if layer.isGeometryFlipped { flipped.toggle() }
            current = layer.superlayer
        }
        return flipped
    }

    static func viewportContentsRect(layerRect r: CGRect, attached g: CGRect, contentsFlipped: Bool) -> CGRect {
        let x = (r.minX - g.minX) / g.width, w = r.width / g.width
        let top = (r.minY - g.minY) / g.height, h = r.height / g.height
        return CGRect(x: x, y: contentsFlipped ? top : 1 - top - h, width: w, height: h)
    }

    private func viewportPlacement(of l: LoomLayer) -> (scroll: ScrollLayer, rect: CGRect, hosted: LoomHostedPresentation?, row: LoomLayer?)? {
        if let scroll = Renderer.viewport(of: l) {
            return (scroll, scroll.convert(l.bounds, from: l), nil, nil)
        }
        guard !presentations.isEmpty else { return nil }
        for hosted in presentations.values {
            guard let hostLayer = hosted.host?.layer, Renderer.reaches(l, hostLayer),
                  let rowElement = hosted.element, let rowLayer = rowElement.renderObject as? LoomLayer,
                  let original = hosted.originalLayer,
                  let scroll = (original as? ScrollLayer) ?? Renderer.viewport(of: original) else { continue }
            let rowRect = original.convert(rowElement.frame.offsetBy(dx: hosted.originalOffset.x, dy: hosted.originalOffset.y), to: scroll)
            let local = rowLayer.convert(l.bounds, from: l)
            let rect = CGRect(x: rowRect.minX + local.minX, y: rowRect.minY + local.minY, width: local.width, height: local.height)
            return (scroll, rect, hosted, rowLayer)
        }
        return nil
    }

    private func keyframeChain(for l: LoomLayer, stopAt stop: CALayer, row: LoomLayer?) -> (bubble: LoomLayer?, row: LoomLayer?) {
        var first: LoomLayer? = l.keyframes != nil ? l : nil
        var last: LoomLayer? = first
        var current = l.superlayer
        while let candidate = current, candidate !== stop {
            if let loom = candidate as? LoomLayer, loom.keyframes != nil {
                if first == nil { first = loom }
                last = loom
            }
            if candidate === row { break }
            current = candidate.superlayer
        }
        if let row {
            let bubble = first !== row ? first : nil
            return (bubble, row.keyframes != nil ? row : nil)
        }
        return first !== last ? (first, last) : (first, nil)
    }

    private func syncViewportFlight(_ l: LoomLayer, stopAt stop: CALayer, row: LoomLayer?, resting: CGRect, attached g: CGRect, contentsFlipped: Bool) {
        let chain = keyframeChain(for: l, stopAt: stop, row: row)
        let bubbleLayer = chain.bubble
        let rowLayer = chain.row
        let rowKf = rowLayer?.keyframes
        let bubbleKf = bubbleLayer?.keyframes
        let timeline = bubbleKf ?? rowKf
        guard let k = timeline, let since = k.since else {
            if l.animation(forKey: Renderer.viewportFlightKey) != nil { l.removeAnimation(forKey: Renderer.viewportFlightKey) }
            return
        }
        let duration = min(k.duration, limits.duration)
        let delay = min(k.delay, limits.duration)
        if CACurrentMediaTime() >= since + delay + duration {
            if l.animation(forKey: Renderer.viewportFlightKey) != nil { l.removeAnimation(forKey: Renderer.viewportFlightKey) }
            return
        }
        let rx = rowKf?.values["x"], ry = rowKf?.values["y"]
        let rsx = rowKf?.values["scaleX"], rsy = rowKf?.values["scaleY"]
        let bx = bubbleKf?.values["x"], by = bubbleKf?.values["y"]
        let bw = bubbleKf?.values["width"], bh = bubbleKf?.values["height"]
        let rowCount = max(rx?.count ?? 0, ry?.count ?? 0, rsx?.count ?? 0, rsy?.count ?? 0)
        let bubbleCount = max(bx?.count ?? 0, by?.count ?? 0, bw?.count ?? 0, bh?.count ?? 0)
        let count = max(rowCount, bubbleCount)
        guard count >= 2 else {
            if l.animation(forKey: Renderer.viewportFlightKey) != nil { l.removeAnimation(forKey: Renderer.viewportFlightKey) }
            return
        }
        let sig = "\(since):\(duration):\(delay):\(resting.minX):\(resting.minY):\(resting.width):\(resting.height):\(g.minX):\(g.minY):\(g.width):\(g.height):\(contentsFlipped):\(count)"
        if let existing = l.animation(forKey: Renderer.viewportFlightKey), existing.value(forKey: Renderer.viewportFlightSignatureKey) as? String == sig {
            return
        }
        let rowSign: Double = rowLayer?.owner?.mirroredInParent == true ? -1 : 1
        let bubbleSign: Double = bubbleLayer?.owner?.mirroredInParent == true ? -1 : 1
        let rowBaseX = Double(rowLayer?.transform.m41 ?? 0), rowBaseY = Double(rowLayer?.transform.m42 ?? 0)
        let bubbleBaseX = Double(bubbleLayer?.transform.m41 ?? 0), bubbleBaseY = Double(bubbleLayer?.transform.m42 ?? 0)
        let rowCenterX = Double(rowLayer.map { resting.minX - $0.convert(l.bounds, from: l).minX + $0.bounds.width / 2 } ?? resting.midX)
        let rowCenterY = Double(rowLayer.map { resting.minY - $0.convert(l.bounds, from: l).minY + $0.bounds.height / 2 } ?? resting.midY)
        func sample(_ track: [Double]?, _ i: Int, fallback: Double) -> Double {
            guard let track, !track.isEmpty else { return fallback }
            return track[min(i, track.count - 1)]
        }
        var rects: [NSValue] = []
        rects.reserveCapacity(count)
        for i in 0 ..< count {
            let drx = rx != nil ? sample(rx, i, fallback: 0) * rowSign - rowBaseX : 0
            let dry = ry != nil ? sample(ry, i, fallback: 0) - rowBaseY : 0
            let dbx = bx != nil ? sample(bx, i, fallback: bubbleBaseX) * bubbleSign - bubbleBaseX : 0
            let dby = by != nil ? sample(by, i, fallback: bubbleBaseY) - bubbleBaseY : 0
            let w = bw != nil ? max(0.01, sample(bw, i, fallback: Double(resting.width))) : Double(resting.width)
            let h = bh != nil ? max(0.01, sample(bh, i, fallback: Double(resting.height))) : Double(resting.height)
            let sx = rsx != nil ? max(0.01, sample(rsx, i, fallback: 1)) : 1
            let sy = rsy != nil ? max(0.01, sample(rsy, i, fallback: 1)) : 1
            let ux = Double(resting.minX) + dbx
            let uy = Double(resting.minY) + dby
            let x = rowCenterX + (ux - rowCenterX) * sx + drx
            let y = rowCenterY + (uy - rowCenterY) * sy + dry
            let frame = CGRect(x: x, y: y, width: w * sx, height: h * sy)
            rects.append(NSValue(rect: Renderer.viewportContentsRect(layerRect: frame, attached: g, contentsFlipped: contentsFlipped)))
        }
        let anim = CAKeyframeAnimation(keyPath: "contentsRect")
        anim.values = rects
        if let times = k.times, times.count == count { anim.keyTimes = times.map { NSNumber(value: $0) } }
        anim.timingFunctions = LoomKeyframeTiming(k).functions(for: nil, values: count)
        anim.duration = duration
        anim.beginTime = l.convertTime(since, from: nil) + delay
        anim.fillMode = .backwards
        anim.setValue(sig, forKey: Renderer.viewportFlightSignatureKey)
        l.add(anim, forKey: Renderer.viewportFlightKey)
    }

    func placeViewportImages() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var released: [ObjectIdentifier] = []
        let images = viewportImages
        for (id, entry) in images {
            guard let l = entry.layer, let e = entry.element, l.owner === e, e.renderObject === l else {
                released.append(id)
                continue
            }
            guard l.superlayer != nil, l.bounds.width > 0, l.bounds.height > 0,
                  let placed = viewportPlacement(of: l) else { continue }
            let g = entry.rect
            let flipped = Renderer.contentsAreFlipped(l)
            let rect = Renderer.viewportContentsRect(layerRect: placed.rect, attached: g, contentsFlipped: flipped)
            if l.contentsRect != rect { l.contentsRect = rect }
            let stop: CALayer = placed.hosted?.host?.layer ?? placed.scroll
            syncViewportFlight(l, stopAt: stop, row: placed.row, resting: placed.rect, attached: g, contentsFlipped: flipped)
            if placed.hosted == nil {
                Renderer.counterViewportResiduals(l, content: placed.scroll.content, attached: g, contentsFlipped: flipped)
            } else {
                for key in l.animationKeys() ?? [] where key.hasPrefix(Renderer.viewportPrefix) && key != Renderer.viewportFlightKey {
                    l.removeAnimation(forKey: key)
                }
            }
        }
        for id in released {
            if let l = takeViewportImage(id)?.layer { Renderer.resetViewport(l) }
        }
        CATransaction.commit()
    }

    static func counterViewportResiduals(_ l: CALayer, content: CALayer, attached g: CGRect, contentsFlipped: Bool) {
        let sources = content.animationKeys() ?? []
        let mine = (l.animationKeys() ?? []).filter { $0.hasPrefix(viewportPrefix) && $0 != viewportFlightKey }
        guard !sources.isEmpty || !mine.isEmpty else { return }
        var live = Set<String>()
        for key in sources {
            guard let b = content.animation(forKey: key) as? CABasicAnimation, b.keyPath == "position", b.isAdditive,
                  let from = (b.fromValue as? NSValue)?.pointValue else { continue }
            let mirrored = viewportPrefix + key
            live.insert(mirrored)
            guard l.animation(forKey: mirrored) == nil, let c = b.copy() as? CABasicAnimation else { continue }
            let dy = from.y / g.height
            c.keyPath = "contentsRect"
            c.fromValue = NSValue(rect: CGRect(x: from.x / g.width, y: contentsFlipped ? dy : -dy, width: 0, height: 0))
            c.toValue = NSValue(rect: .zero)
            c.delegate = nil
            l.add(c, forKey: mirrored)
        }
        for key in mine where !live.contains(key) { l.removeAnimation(forKey: key) }
    }
}

