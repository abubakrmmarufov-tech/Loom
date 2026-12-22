import AppKit
import CoreText
import LoomCore

final class ChartLayer: LoomLayer {
    private final class HeaderLayer: CALayer {
        var layoutTitle: (() -> Void)?

        override func layoutSublayers() {
            super.layoutSublayers()
            let layoutTitle = self.layoutTitle
            self.layoutTitle = nil
            layoutTitle?()
        }
    }

    private static let topInset: CGFloat = 40
    private static let bottomInset: CGFloat = 35
    private static let sideInset: CGFloat = 16
    private static let zoomOutRectHeight: CGFloat = 26
    private static let plotQueue = DispatchQueue(label: "loom.chart-plot", qos: .userInteractive)

    private let dataCache = ChartDataCache()
    weak var chartRenderer: Renderer?
    private(set) var data: ChartData = .empty
    private(set) var chartType: ChartType = .line
    private(set) var options = ChartOptions()
    private(set) var palette = ChartPalette(theme: .light)
    private var theme: LoomTheme = .light
    weak var frameDriver: LoomFrameDriver?
    private var selection = ChartRangeSelection()
    private var configuredRange: Value = .null
    private var animatedRange: ClosedRange<Double>?
    private var visibleMask: [Bool] = []
    private var interactiveVisibleOverride: [String]?

    private struct PieZoomState {
        let data: ChartData
        var range: ClosedRange<Double>

        var selectedIndex: Int { ChartMath.pagedIndex(center: (range.lowerBound + range.upperBound) / 2, count: data.count) }
    }
    private var pieZoom: PieZoomState?

    private(set) var hoveredIndex: Int?
    private(set) var hoveredPieSlice: Int?
    private var cachedPieSlices: [ChartPieSlice] = []
    private var zoomOutButtonFrame: CGRect = .zero

    private var currentWeights: [Double] = []
    private var targetWeights: [Double] = []
    private var leftScale = ChartMath.verticalScale(range: 0...0, plotHeight: 0)
    private var rightScale: ChartVerticalScale?
    private var axisScaleHeight: CGFloat = 0
    private var leftTicks: [ChartYTick] = []
    private var rightTicks: [ChartYTick] = []
    private var tickCurrency = ""
    private var tickRate = 0.0
    private var currentLeftRange: ClosedRange<Double> = 0...1
    private var targetLeftRange: ClosedRange<Double> = 0...1
    private var currentRightRange: ClosedRange<Double>?
    private var targetRightRange: ClosedRange<Double>?
    private var currentPiePop: [Double] = []
    private var hasRenderedOnce = false
    private var lastFrameTime: CFTimeInterval = 0
    private var stopFrames: (() -> Void)?

    private let headerLayer = HeaderLayer()
    private var titleLayer: CALayer?
    private var titleLaidOut = false
    private var zoomOutLayers: (button: CALayer, label: CALayer)?
    private let axesLayer = CALayer()
    private let baselineLayer = CALayer()
    private var gridLayers: [CALayer] = []
    private var leftTickLayers: [CALayer] = []
    private var rightTickLayers: [CALayer] = []
    private var xTickLayers: [CALayer] = []
    private var xTickIndices: [Int] = []
    private var xTickImages: [Int: (image: CGImage, size: CGSize)] = [:]
    private var xTickStyle: XTickStyle?
    private var lastYAxisKey: YAxisKey?
    private let plotLayer = CALayer()
    private var seriesShapes: [CAShapeLayer] = []
    private var areaGradients: [CAGradientLayer] = []
    private var areaMasks: [CAShapeLayer] = []
    private var highlights: [CAShapeLayer] = []
    private var pieLabelLayers: [CALayer] = []
    private var overlayLayer: CALayer?
    private var hoverLineLayer: CALayer?
    private var bulletLayers: [CAShapeLayer] = []
    private var tooltipLayer: CALayer?
    private var skeletonLayer: ChartSkeletonLayer?
    private var errorLayer: CALayer?

    private var plotGeometry = ChartPlotGeometry()
    private var pendingPlot: PlotRequest?
    private var renderingPlotEpoch: UInt64?
    private var plotEpoch: UInt64 = 0
    private var seriesColors: [CGColor] = []

    private struct PlotViewport {
        let range: ClosedRange<Double>
        let left: ClosedRange<Double>
        let right: ClosedRange<Double>?
        let leftTicks: [ChartYTick]
        let rightTicks: [ChartYTick]
    }

    private struct PlotRequest {
        let drawing: ChartPlotInput
        let rect: CGRect
        let viewport: PlotViewport
    }

    private var viewport: PlotViewport {
        PlotViewport(range: effectiveRange, left: currentLeftRange, right: currentRightRange, leftTicks: leftTicks, rightTicks: rightTicks)
    }
    private var presentedViewport: PlotViewport?
    private var lastPlotKey: PlotKey?
    private var lastAxesKey: AxesKey?
    private var lastTooltipKey: TooltipKey?
    private(set) var plotRedraws = 0
    private(set) var axesRedraws = 0

    private struct PlotKey: Equatable {
        let size: CGSize
        let scale: CGFloat
        let type: ChartType
        let dualAxis: Bool
        let style: ChartVisualStyle
        let rangeLo: Double
        let rangeHi: Double
        let yLeftLo: Double
        let yLeftHi: Double
        let yRightLo: Double
        let yRightHi: Double
        let weightsStamp: Int
        let piePopStamp: Int
        let hoveredBarIndex: Int
        let themeIdentity: Int
        let dataCount: Int
        let seriesCount: Int
    }

    private struct AxesKey: Equatable {
        let plotRect: CGRect
        let range: ClosedRange<Double>
        let style: XTickStyle
    }

    private struct XTickStyle: Equatable {
        let format: ChartXFormat
        let themeIdentity: Int
        let space: CGColorSpace
        let scale: CGFloat
    }

    private struct YAxisKey: Equatable {
        let plotRect: CGRect
        let left: ClosedRange<Double>
        let right: ClosedRange<Double>?
        let leftTicks: [ChartYTick]
        let rightTicks: [ChartYTick]
        let type: ChartType
        let dualAxis: Bool
        let leftVisible: Bool
        let themeIdentity: Int
        let space: CGColorSpace
        let scale: CGFloat
        let currency: String
    }

    private struct TooltipKey: Equatable {
        let index: Int
        let pieSum: Double
        let type: ChartType
        let zoomable: Bool
        let zoomed: Bool
        let currency: String
        let rate: Double
        let visibleMask: [Bool]
        let themeIdentity: Int
        let scale: CGFloat
    }

    override func commonInit() {
        super.commonInit()
        delegate = LoomActionlessDelegate.shared
        for l in [headerLayer, axesLayer, baselineLayer, plotLayer] {
            l.delegate = LoomActionlessDelegate.shared
        }
        plotLayer.masksToBounds = true
        axesLayer.addSublayer(baselineLayer)
        addSublayer(plotLayer)
        addSublayer(axesLayer)
        addSublayer(headerLayer)
    }

    deinit {
        stopFrames?()
    }

    var isAnimating: Bool { stopFrames != nil }

    var isEffectivelyZoomed: Bool { options.zoomed || pieZoom != nil }

    var effectiveType: ChartType {
        if pieZoom != nil { return .pie }
        if options.style == .glassFill && chartType == .line { return .area }
        return chartType
    }

    var effectiveRange: ClosedRange<Double> {
        animatedRange ?? targetRange
    }

    private var targetRange: ClosedRange<Double> { pieZoom?.range ?? selection.range }
    private var leadingInterval: Double { effectiveType.usesTrailingBuckets ? data.stepInterval : 0 }
    private var plotXMin: Double { data.xMin - leadingInterval }

    func reset() {
        stopTicking()
        dataCache.clear()
        data = .empty
        chartType = .line
        options = ChartOptions()
        selection = ChartRangeSelection()
        configuredRange = .null
        animatedRange = nil
        frameDriver = nil
        removeAnimation(forKey: "chartTransition")
        visibleMask = []
        interactiveVisibleOverride = nil
        pieZoom = nil
        hoveredIndex = nil
        hoveredPieSlice = nil
        cachedPieSlices = []
        currentWeights = []
        targetWeights = []
        currentLeftRange = 0...1
        targetLeftRange = 0...1
        currentRightRange = nil
        targetRightRange = nil
        currentPiePop = []
        hasRenderedOnce = false
        invalidatePlot()
        plotGeometry = ChartPlotGeometry()
        lastPlotKey = nil
        invalidateAxes()
        lastTooltipKey = nil
        plotRedraws = 0
        axesRedraws = 0
        for s in seriesShapes { s.removeFromSuperlayer() }
        seriesShapes.removeAll()
        for gradient in areaGradients { gradient.removeFromSuperlayer() }
        areaGradients.removeAll()
        areaMasks.removeAll()
        for highlight in highlights { highlight.removeFromSuperlayer() }
        highlights.removeAll()
        seriesColors.removeAll()
        for l in pieLabelLayers { l.removeFromSuperlayer() }
        pieLabelLayers.removeAll()
        for b in bulletLayers { b.removeFromSuperlayer() }
        bulletLayers.removeAll()
        for l in gridLayers { l.removeFromSuperlayer() }
        gridLayers.removeAll()
        for l in leftTickLayers { l.removeFromSuperlayer() }
        leftTickLayers.removeAll()
        for l in rightTickLayers { l.removeFromSuperlayer() }
        rightTickLayers.removeAll()
        for l in xTickLayers { l.removeFromSuperlayer() }
        xTickLayers.removeAll()
        tooltipLayer?.removeFromSuperlayer()
        tooltipLayer = nil
        skeletonLayer?.stop()
        skeletonLayer?.removeFromSuperlayer()
        skeletonLayer = nil
        errorLayer?.removeFromSuperlayer()
        errorLayer = nil
        overlayLayer?.removeFromSuperlayer()
        overlayLayer = nil
        hoverLineLayer = nil
        headerLayer.layoutTitle = nil
        titleLayer?.removeFromSuperlayer()
        titleLayer = nil
        titleLaidOut = false
        zoomOutLayers?.button.removeFromSuperlayer()
        zoomOutLayers = nil
        zoomOutButtonFrame = .zero
    }

    override func configure(_ e: Element, theme: LoomTheme) {
        let s = e.style
        self.theme = theme
        self.palette = ChartPalette(theme: theme)
        let prevData = data
        let nextData = chartRenderer?.resolveChartData(dataCache, x: s.axisX, series: s.series)
            ?? dataCache.resolve(x: s.axisX, series: s.series)
        let nextType = ChartType.parse(s.chartType)
        let nextOpts = ChartOptions.parse(s.chartOptions)
        configuredRange = s.chartRange
        let nextRange = ChartRange.parse(configuredRange, minRange: nextOpts.minRange)

        let changedData = nextData != prevData || nextType != chartType
        let previousRange = effectiveRange
        let reveal = options.loading && !nextOpts.loading && nextOpts.error.isEmpty
        let animate = hasRenderedOnce && nextOpts.animated && !ChartLayer.reduceMotion()
        if changedData {
            pieZoom = nil
            clearHover()
            invalidateAxes()
            lastPlotKey = nil
            invalidatePlot()
            plotGeometry = ChartPlotGeometry()
            if nextData.series.map(\.id) != prevData.series.map(\.id) {
                interactiveVisibleOverride = nil
            }
        }
        selection.configure(nextRange, zoomed: nextOpts.zoomed, changedData: changedData)
        self.data = nextData
        self.chartType = nextType
        self.options = nextOpts
        seriesColors = nextData.series.enumerated().map { palette.seriesColor($0.element, index: $0.offset, theme: theme) }

        if let overrideIds = interactiveVisibleOverride, s.chartVisible == .null {
            let val = Value.list(overrideIds.map { .string($0) })
            self.visibleMask = ChartVisibility.parse(val, series: nextData.series)
        } else {
            self.visibleMask = ChartVisibility.parse(s.chartVisible, series: nextData.series)
        }

        if reveal { animateTransition() }
        if animate && !changedData && pieZoom == nil && previousRange != targetRange {
            animatedRange = previousRange
        } else if changedData || !animate {
            animatedRange = nil
        }
        syncTargets(animate: animate)
        autoreleasepool { renderNow() }
    }

    func updateRange(_ value: Value) {
        guard value != configuredRange else { return }
        configuredRange = value
        let previous = effectiveRange
        selection.configure(ChartRange.parse(value, minRange: options.minRange), zoomed: options.zoomed, changedData: false)
        guard pieZoom == nil, previous != targetRange else { return }
        let animate = hasRenderedOnce && options.animated && !ChartLayer.reduceMotion()
        if animate { animatedRange = previous }
        syncTargets(animate: animate)
        renderNow()
    }

    func applyInteractiveRange(_ newRange: ClosedRange<Double>, dragging: Bool = false) {
        guard newRange != targetRange || animatedRange != nil else { return }
        animatedRange = nil
        if pieZoom != nil {
            pieZoom?.range = newRange
            clearHover()
        } else {
            selection.select(newRange)
        }
        let dragPlot = dragging && effectiveType != .pie && hasRenderedOnce && !options.loading && options.error.isEmpty
        syncTargets(animate: !dragPlot && hasRenderedOnce && options.animated && !ChartLayer.reduceMotion(), syncWeights: false)
        if dragPlot {
            renderPlot(plotRect: plotRect(), offMain: true)
        } else {
            renderNow()
        }
    }

    func applyInteractiveVisible(_ ids: [String]) {
        interactiveVisibleOverride = ids
        visibleMask = ChartVisibility.parse(.list(ids.map { .string($0) }), series: data.series)
        syncTargets(animate: hasRenderedOnce && options.animated && !ChartLayer.reduceMotion())
        renderNow()
    }

    override func layoutSublayers() {
        super.layoutSublayers()
        if bounds.width > 0 && bounds.height > 0 {
            renderNow()
        }
    }

    func hover(at point: CGPoint?) {
        guard let point, !options.loading, options.error.isEmpty, !data.isEmpty else {
            clearHover()
            return
        }
        let pr = plotRect()
        if effectiveType == .pie {
            let center = CGPoint(x: pr.width * 0.5, y: pr.height * 0.5)
            let radius = min(pr.width, pr.height) / 2
            let local = CGPoint(x: point.x - pr.minX, y: point.y - pr.minY)
            let slice = ChartMath.hitTestPie(point: local, center: center, radius: radius, slices: cachedPieSlices)
            if slice != hoveredPieSlice {
                hoveredPieSlice = slice
                hoveredIndex = nil
                if options.animated && !ChartLayer.reduceMotion() {
                    startTicking()
                } else {
                    currentPiePop = cachedPieSlices.indices.map { $0 == slice ? 1.0 : 0.0 }
                }
                renderPlotAndOverlay(plotRect: pr)
            }
            return
        }

        guard pr.insetBy(dx: -8, dy: 0).contains(point) else {
            clearHover()
            return
        }
        let normX = pr.width > 0 ? Double((point.x - pr.minX) / pr.width) : 0
        let stepOffset = effectiveType == .step && options.dualAxis
        let redrawsBars = effectiveType == .bars || effectiveType == .stackedBars
        let displayed = redrawsBars ? nil : presentedViewport
        let hit = ChartMath.hitTestCartesian(
            x: data.x,
            range: displayed?.range ?? effectiveRange,
            normalizedX: normX,
            stepInterval: data.stepInterval,
            stepMidpointOffset: stepOffset,
            leadingInterval: leadingInterval
        )
        let newIndex = hit?.index
        if newIndex != hoveredIndex {
            hoveredIndex = newIndex
            hoveredPieSlice = nil
            renderOverlayAndTooltip(plotRect: pr, viewport: displayed)
            if redrawsBars {
                renderPlot(plotRect: pr)
            }
        }
    }

    private func clearHover() {
        let hadHover = hoveredIndex != nil || hoveredPieSlice != nil
        hoveredIndex = nil
        hoveredPieSlice = nil
        guard hadHover else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverLineLayer?.isHidden = true
        for b in bulletLayers { b.isHidden = true }
        tooltipLayer?.isHidden = true
        lastTooltipKey = nil
        CATransaction.commit()
        let pr = plotRect()
        if effectiveType == .bars || effectiveType == .stackedBars || effectiveType == .pie {
            if effectiveType == .pie && options.animated && !ChartLayer.reduceMotion() {
                startTicking()
            } else if effectiveType == .pie {
                currentPiePop = [Double](repeating: 0, count: cachedPieSlices.count)
            }
            renderPlot(plotRect: pr)
        }
    }

    enum ClickAction: Equatable {
        case none
        case zoomOut
        case zoom(x: Double, index: Int)
        case internalHandled
    }

    func click(at point: CGPoint) -> ClickAction {
        guard !options.loading, options.error.isEmpty, !data.isEmpty else { return .none }
        if isEffectivelyZoomed && zoomOutButtonFrame.insetBy(dx: -6, dy: -6).contains(point) {
            if pieZoom != nil {
                animateTransition()
                clearHover()
                pieZoom = nil
                if let e = owner {
                    ChartSiblings.find(from: e).preview?.endPieZoom()
                }
                syncTargets(animate: options.animated && !ChartLayer.reduceMotion())
                renderNow()
                return .internalHandled
            }
            return .zoomOut
        }

        let overTooltip = tooltipLayer.map { !$0.isHidden && $0.frame.contains(point) } ?? false
        if !overTooltip {
            hover(at: point)
        }

        if effectiveType == .percent && options.zoomToPie, let idx = hoveredIndex, idx < data.count {
            let window = ChartMath.pieZoomWindow(around: idx, count: data.count)
            let zoomData = ChartData(x: Array(data.x[window]), series: data.series.map { series in
                ChartSeries(id: series.id, name: series.name, color: series.color, darkColor: series.darkColor, values: Array(series.values[window]))
            })
            let newRange = ChartMath.pagedRange(index: idx - window.lowerBound, count: zoomData.count)
            animateTransition()
            animatedRange = nil
            pieZoom = PieZoomState(data: zoomData, range: newRange)
            hoveredIndex = nil
            if let e = owner {
                ChartSiblings.find(from: e).preview?.beginPieZoom(data: zoomData, range: newRange)
            }
            syncTargets(animate: options.animated && !ChartLayer.reduceMotion())
            renderNow()
            return .internalHandled
        }

        if options.zoomable && !isEffectivelyZoomed, let idx = hoveredIndex, idx < data.count {
            return .zoom(x: data.x[idx], index: idx)
        }
        return .none
    }

    func plotRect() -> CGRect {
        let top: CGFloat = options.header ? ChartLayer.topInset : 12
        let bottom = ChartLayer.bottomInset
        return CGRect(
            x: ChartLayer.sideInset,
            y: top,
            width: max(1, bounds.width - ChartLayer.sideInset * 2),
            height: max(1, bounds.height - top - bottom)
        )
    }

    private func animateTransition() {
        guard options.animated && !ChartLayer.reduceMotion() else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.22
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        add(fade, forKey: "chartTransition")
    }

    private func syncTargets(animate: Bool, syncWeights: Bool = true) {
        if syncWeights {
            targetWeights = visibleMask.map { $0 ? 1 : 0 }
            if currentWeights.count != targetWeights.count { currentWeights = targetWeights }
        }

        let height = plotRect().height
        axisScaleHeight = height
        let window = ChartMath.verticalScaleWindow(x: data.x, range: targetRange, leadingInterval: leadingInterval)
        let yBounds = ChartMath.visibleYRange(
            data: data,
            type: effectiveType,
            visible: visibleMask,
            weights: targetWeights,
            window: window,
            dualAxis: options.dualAxis
        )
        var nextLeftScale = ChartMath.verticalScale(range: yBounds.left, plotHeight: height, percent: effectiveType == .percent)
        var nextRightScale: ChartVerticalScale?
        if let rightBounds = yBounds.right {
            let right = ChartMath.verticalScale(range: rightBounds, plotHeight: height)
            let aligned = ChartMath.alignedVerticalScales(
                left: nextLeftScale,
                right: right,
                leftVisible: visibleMask.first ?? true,
                rightVisible: visibleMask.dropFirst().first ?? true
            )
            nextLeftScale = aligned.left
            nextRightScale = aligned.right
        }
        if nextLeftScale != leftScale || nextRightScale != rightScale || tickCurrency != options.currency || tickRate != options.rate {
            leftScale = nextLeftScale
            rightScale = nextRightScale
            tickCurrency = options.currency
            tickRate = options.rate
            leftTicks = ChartMath.verticalTicks(scale: leftScale, displayedRange: leftScale.range, currency: tickCurrency)
            if !tickCurrency.isEmpty, tickRate > 0 {
                rightTicks = ChartMath.verticalTicks(scale: leftScale, displayedRange: leftScale.range, currency: tickCurrency, rate: tickRate)
            } else if let rightScale {
                rightTicks = ChartMath.verticalTicks(scale: rightScale, displayedRange: rightScale.range)
            } else {
                rightTicks = []
            }
        }
        targetLeftRange = leftScale.range
        targetRightRange = rightScale?.range

        if !animate || !hasRenderedOnce {
            currentWeights = targetWeights
            currentLeftRange = targetLeftRange
            currentRightRange = targetRightRange
            animatedRange = nil
            stopTicking()
        } else if needsAnimation() {
            startTicking()
        } else {
            snapAnimations()
        }
    }

    private func needsAnimation() -> Bool {
        if let animatedRange {
            let delta = max(abs(animatedRange.lowerBound - targetRange.lowerBound), abs(animatedRange.upperBound - targetRange.upperBound))
            if delta > 0.0001 { return true }
        }
        if currentWeights.count == targetWeights.count {
            for i in currentWeights.indices where abs(currentWeights[i] - targetWeights[i]) > 0.002 {
                return true
            }
        }
        let leftSpan = max(1e-6, targetLeftRange.upperBound - targetLeftRange.lowerBound)
        if abs(currentLeftRange.lowerBound - targetLeftRange.lowerBound) > leftSpan * 0.002 ||
            abs(currentLeftRange.upperBound - targetLeftRange.upperBound) > leftSpan * 0.002 {
            return true
        }
        if let cr = currentRightRange, let tr = targetRightRange {
            let rightSpan = max(1e-6, tr.upperBound - tr.lowerBound)
            if abs(cr.lowerBound - tr.lowerBound) > rightSpan * 0.002 ||
                abs(cr.upperBound - tr.upperBound) > rightSpan * 0.002 {
                return true
            }
        }
        if effectiveType == .pie && currentPiePop.count == cachedPieSlices.count {
            for i in currentPiePop.indices {
                let target = i == hoveredPieSlice ? 1.0 : 0.0
                if abs(currentPiePop[i] - target) > 0.005 { return true }
            }
        }
        return false
    }

    private func startTicking() {
        guard stopFrames == nil else { return }
        guard let frameDriver else {
            snapAnimations()
            return
        }
        lastFrameTime = CACurrentMediaTime()
        stopFrames = frameDriver.loomFrames(maxFps: 0) { [weak self] _ in
            self?.stepAnimation(now: CACurrentMediaTime())
        }
    }

    private func stopTicking() {
        stopFrames?()
        stopFrames = nil
    }

    private func snapAnimations() {
        animatedRange = nil
        currentWeights = targetWeights
        currentLeftRange = targetLeftRange
        currentRightRange = targetRightRange
        if effectiveType == .pie {
            currentPiePop = cachedPieSlices.indices.map { $0 == hoveredPieSlice ? 1.0 : 0.0 }
        }
        stopTicking()
    }

    func stepAnimation(now: CFTimeInterval) {
        let dt = min(0.05, max(0.001, now - lastFrameTime))
        lastFrameTime = now
        let factor = 1.0 - exp(-dt * 18.0)
        if let animatedRange { self.animatedRange = lerpRange(animatedRange, targetRange, factor) }

        for i in currentWeights.indices where i < targetWeights.count {
            currentWeights[i] += (targetWeights[i] - currentWeights[i]) * factor
        }
        currentLeftRange = lerpRange(currentLeftRange, targetLeftRange, factor)
        if let tr = targetRightRange {
            let cr = currentRightRange ?? tr
            currentRightRange = lerpRange(cr, tr, factor)
        } else {
            currentRightRange = nil
        }
        if effectiveType == .pie && currentPiePop.count == cachedPieSlices.count {
            for i in currentPiePop.indices {
                let target = i == hoveredPieSlice ? 1.0 : 0.0
                currentPiePop[i] += (target - currentPiePop[i]) * factor
            }
        }

        if !needsAnimation() {
            snapAnimations()
        }
        renderNow()
    }

    private func lerpRange(_ a: ClosedRange<Double>, _ b: ClosedRange<Double>, _ t: Double) -> ClosedRange<Double> {
        let lo = a.lowerBound + (b.lowerBound - a.lowerBound) * t
        let hi = a.upperBound + (b.upperBound - a.upperBound) * t
        return lo...max(lo + 1e-9, hi)
    }

    private func renderNow() {
        guard bounds.width > 1 && bounds.height > 1 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if !options.error.isEmpty {
            showErrorState()
            return
        }
        errorLayer?.isHidden = true

        if options.loading {
            showSkeletonState()
            return
        }
        skeletonLayer?.stop()
        skeletonLayer?.isHidden = true

        headerLayer.isHidden = !options.header
        axesLayer.isHidden = false
        plotLayer.isHidden = false
        overlayLayer?.isHidden = false

        let pr = plotRect()
        if axisScaleHeight != pr.height { syncTargets(animate: false) }
        headerLayer.frame = CGRect(x: 0, y: 0, width: bounds.width, height: ChartLayer.topInset)
        axesLayer.frame = bounds
        let plotClip = pr.insetBy(dx: -ChartLayer.sideInset, dy: -1)
        plotLayer.frame = plotClip
        plotLayer.bounds.origin = CGPoint(x: -ChartLayer.sideInset, y: -1)
        overlayLayer?.frame = pr

        renderPlot(plotRect: pr)
        if renderingPlotEpoch != plotEpoch {
            renderChrome(plotRect: pr, viewport: viewport)
        }
        hasRenderedOnce = true
    }

    private func showErrorState() {
        invalidatePlot()
        lastPlotKey = nil
        headerLayer.isHidden = true
        axesLayer.isHidden = true
        plotLayer.isHidden = true
        overlayLayer?.isHidden = true
        tooltipLayer?.isHidden = true
        skeletonLayer?.stop()
        skeletonLayer?.isHidden = true

        let layer = errorLayer ?? {
            let l = CALayer()
            l.delegate = LoomActionlessDelegate.shared
            addSublayer(l)
            errorLayer = l
            return l
        }()
        layer.isHidden = false
        let scale = max(1, contentsScale)
        if let rendered = ChartTextCache.label(options.error, size: 13, weight: .regular, color: palette.secondary, scale: scale, space: rasterSpace) {
            layer.contents = rendered.image
            layer.contentsScale = scale
            let w = min(bounds.width - 32, rendered.size.width)
            let h = rendered.size.height
            layer.frame = CGRect(x: floor((bounds.width - w) * 0.5), y: floor((bounds.height - h) * 0.5), width: w, height: h)
        }
    }

    private func showSkeletonState() {
        invalidatePlot()
        lastPlotKey = nil
        headerLayer.isHidden = true
        axesLayer.isHidden = true
        plotLayer.isHidden = true
        overlayLayer?.isHidden = true
        tooltipLayer?.isHidden = true

        let skel = skeletonLayer ?? {
            let s = ChartSkeletonLayer()
            addSublayer(s)
            skeletonLayer = s
            return s
        }()
        skel.isHidden = false
        skel.frame = bounds
        skel.contentsScale = max(1, contentsScale)
        skel.configure(seriesCount: max(1, options.skeletonSeries), palette: palette, animated: options.animated && !ChartLayer.reduceMotion())
    }

    private func renderHeaderTitle(range: ClosedRange<Double>, scale: CGFloat) {
        titleLaidOut = true
        let titleText: String
        if !options.title.isEmpty {
            titleText = options.title
        } else if let zoom = pieZoom {
            titleText = ChartMath.formatDayTitle(zoom.data.x[zoom.selectedIndex])
        } else {
            titleText = ChartMath.formatRangeTitle(
                x: data.x,
                range: range,
                xFormat: options.xFormat,
                stepInterval: data.stepInterval,
                type: effectiveType,
                dualAxis: options.dualAxis
            )
        }

        if let rendered = ChartTextCache.label(titleText, size: 14, weight: .bold, color: palette.text, scale: scale, space: rasterSpace) {
            let titleLayer = self.titleLayer ?? CALayer()
            if self.titleLayer == nil {
                titleLayer.delegate = LoomActionlessDelegate.shared
                headerLayer.insertSublayer(titleLayer, at: 0)
                self.titleLayer = titleLayer
            }
            titleLayer.isHidden = false
            titleLayer.contents = rendered.image
            titleLayer.contentsScale = scale
            let x = floor((bounds.width - rendered.size.width) * 0.5)
            let y = floor((ChartLayer.topInset - rendered.size.height) * 0.5) - 1
            titleLayer.frame = CGRect(x: x, y: y, width: rendered.size.width, height: rendered.size.height)
        } else {
            titleLayer?.isHidden = true
        }
    }

    private func renderHeader(range: ClosedRange<Double>) {
        headerLayer.isHidden = !options.header
        guard options.header else {
            headerLayer.layoutTitle = nil
            return
        }
        let scale = max(1, contentsScale)
        if titleLaidOut {
            renderHeaderTitle(range: range, scale: scale)
        } else {
            headerLayer.layoutTitle = { [weak self] in
                guard let self, self.options.error.isEmpty, !self.options.loading else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.renderHeaderTitle(range: range, scale: scale)
                CATransaction.commit()
            }
            headerLayer.setNeedsLayout()
        }
        if isEffectivelyZoomed {
            let label = "‹ " + options.strings.zoomOut
            let textColor = options.style.isGlass ? palette.text : palette.accent
            if let rendered = ChartTextCache.label(label, size: 12, weight: .semibold, color: textColor, scale: scale, space: rasterSpace) {
                let (zoomOutLayer, zoomOutTextLayer) = zoomOutLayers ?? makeZoomOutLayers()
                zoomOutLayer.isHidden = false
                let padH: CGFloat = 10
                let w = rendered.size.width + padH * 2
                let h = ChartLayer.zoomOutRectHeight
                let frame = CGRect(x: 12, y: floor((ChartLayer.topInset - h) * 0.5), width: w, height: h)
                zoomOutButtonFrame = frame
                zoomOutLayer.frame = frame
                zoomOutLayer.backgroundColor = options.style.isGlass ? palette.zoomOutBackground : nil
                zoomOutLayer.borderColor = options.style.isGlass ? palette.zoomOutBorder : nil
                zoomOutLayer.borderWidth = options.style.isGlass ? 1 : 0
                zoomOutTextLayer.contents = rendered.image
                zoomOutTextLayer.contentsScale = scale
                zoomOutTextLayer.frame = CGRect(x: padH, y: floor((h - rendered.size.height) * 0.5), width: rendered.size.width, height: rendered.size.height)
            }
        } else {
            zoomOutLayers?.button.isHidden = true
            zoomOutButtonFrame = .zero
        }
    }

    private func makeZoomOutLayers() -> (button: CALayer, label: CALayer) {
        let button = CALayer()
        button.delegate = LoomActionlessDelegate.shared
        button.cornerRadius = 13
        let label = CALayer()
        label.delegate = LoomActionlessDelegate.shared
        button.addSublayer(label)
        headerLayer.addSublayer(button)
        zoomOutLayers = (button, label)
        return (button, label)
    }

    private func invalidateAxes() {
        lastAxesKey = nil
        lastYAxisKey = nil
        xTickImages.removeAll(keepingCapacity: true)
    }

    private func renderAxes(plotRect pr: CGRect, viewport: PlotViewport) {
        let type = effectiveType
        if type == .pie {
            guard lastAxesKey != nil || lastYAxisKey != nil else { return }
            invalidateAxes()
            baselineLayer.isHidden = true
            for layers in [gridLayers, leftTickLayers, rightTickLayers, xTickLayers] {
                for layer in layers { layer.isHidden = true }
            }
            return
        }

        let scale = max(1, contentsScale)
        let format = ChartMath.resolvedXFormat(options.xFormat, x: data.x, stepInterval: data.stepInterval)
        let style = XTickStyle(format: format, themeIdentity: theme.identity, space: rasterSpace, scale: scale)
        if style != xTickStyle {
            xTickStyle = style
            xTickImages.removeAll(keepingCapacity: true)
        }
        let xKey = AxesKey(plotRect: pr, range: viewport.range, style: style)
        let yKey = YAxisKey(plotRect: pr, left: viewport.left, right: viewport.right, leftTicks: viewport.leftTicks,
                           rightTicks: viewport.rightTicks, type: type, dualAxis: options.dualAxis,
                           leftVisible: visibleMask.first ?? true, themeIdentity: theme.identity, space: rasterSpace, scale: scale, currency: options.currency)
        guard xKey != lastAxesKey || yKey != lastYAxisKey else { return }
        axesRedraws += 1
        if yKey != lastYAxisKey {
            lastYAxisKey = yKey
            updateYAxis(yKey)
        }
        guard xKey != lastAxesKey else { return }
        lastAxesKey = xKey

        ChartMath.horizontalTickIndices(x: data.x, plotWidth: pr.width, sideInset: pr.minX, format: format,
                                        stepInterval: data.stepInterval, range: viewport.range, type: type, into: &xTickIndices)
        let span = max(1e-9, data.xMax - plotXMin)
        let visLo = plotXMin + viewport.range.lowerBound * span
        let visHi = plotXMin + viewport.range.upperBound * span
        let visSpan = max(1e-9, visHi - visLo)

        ensurePool(&xTickLayers, count: xTickIndices.count, parent: axesLayer)
        var usedCount = 0
        for index in xTickIndices {
            let value = data.x[index]
            let image = xTickImages[index] ?? ChartTextCache.label(ChartMath.formatXLabel(value, format: format), size: 11, weight: .regular,
                                                                 color: palette.secondary, scale: scale, space: rasterSpace)
            guard let image else { continue }
            if xTickImages.count >= 128 { xTickImages.removeAll(keepingCapacity: true) }
            xTickImages[index] = image
            let cx = pr.minX + CGFloat((value - visLo) / visSpan) * pr.width
            let layer = xTickLayers[usedCount]
            layer.isHidden = false
            layer.contents = image.image
            layer.contentsScale = scale
            layer.frame = CGRect(x: cx - image.size.width + 1, y: pr.maxY + 6, width: image.size.width, height: image.size.height)
            usedCount += 1
        }
        for i in usedCount..<xTickLayers.count { xTickLayers[i].isHidden = true }
    }

    private func updateYAxis(_ axis: YAxisKey) {
        let pr = axis.plotRect
        let pixel = 1 / axis.scale
        let usesBarGrid = axis.type == .bars || axis.type == .stackedBars || axis.type == .percent || (axis.type == .step && !axis.dualAxis)
        let gridColor = usesBarGrid ? palette.barGridLine : palette.gridLine
        let useRightGrid = axis.dualAxis && !axis.leftVisible
        let ticks = useRightGrid ? axis.rightTicks : axis.leftTicks
        let range = useRightGrid ? axis.right ?? axis.left : axis.left
        let span = max(1e-9, range.upperBound - range.lowerBound)
        while gridLayers.count < ticks.count {
            let layer = CALayer()
            layer.delegate = LoomActionlessDelegate.shared
            axesLayer.insertSublayer(layer, below: baselineLayer)
            gridLayers.append(layer)
        }
        var usedCount = 0
        for tick in ticks {
            let y = ceil((pr.maxY - CGFloat((tick.value - range.lowerBound) / span) * pr.height) * axis.scale) / axis.scale
            guard y < pr.maxY - 2, y >= pr.minY - pixel else { continue }
            let layer = gridLayers[usedCount]
            layer.isHidden = false
            layer.backgroundColor = gridColor
            layer.frame = CGRect(x: pr.minX, y: y - pixel / 2, width: pr.width, height: pixel)
            usedCount += 1
        }
        for i in usedCount..<gridLayers.count { gridLayers[i].isHidden = true }
        baselineLayer.isHidden = false
        baselineLayer.backgroundColor = usesBarGrid ? palette.barGridLine : palette.baseLine
        baselineLayer.frame = CGRect(x: pr.minX, y: pr.maxY - pixel / 2, width: pr.width, height: pixel)

        let leftColor = axis.dualAxis ? seriesColors.first ?? palette.secondary : palette.secondary
        let rightColor = axis.dualAxis && seriesColors.count >= 2 ? seriesColors[1] : palette.secondary
        updateVerticalTickLayers(&leftTickLayers, ticks: axis.leftTicks, range: axis.left, color: leftColor, currency: axis.currency, plotRect: pr, scale: axis.scale, rightAligned: false)
        updateVerticalTickLayers(&rightTickLayers, ticks: axis.rightTicks, range: axis.right ?? axis.left, color: rightColor, currency: "", plotRect: pr, scale: axis.scale, rightAligned: true)
    }

    private func updateVerticalTickLayers(
        _ layers: inout [CALayer],
        ticks: [ChartYTick],
        range: ClosedRange<Double>,
        color: CGColor,
        currency: String,
        plotRect: CGRect,
        scale: CGFloat,
        rightAligned: Bool
    ) {
        ensurePool(&layers, count: ticks.count, parent: axesLayer)
        let span = max(1e-9, range.upperBound - range.lowerBound)
        for (index, tick) in ticks.enumerated() {
            let layer = layers[index]
            let y = plotRect.maxY - CGFloat((tick.value - range.lowerBound) / span) * plotRect.height
            guard y >= plotRect.minY, y <= plotRect.maxY,
                  let label = ChartTextCache.label(tick.label, size: 11, weight: .regular, color: color, scale: scale, space: rasterSpace, currencyIcon: currency) else {
                layer.isHidden = true
                continue
            }
            layer.isHidden = false
            layer.contents = label.image
            layer.contentsScale = scale
            let x = rightAligned ? plotRect.maxX - label.size.width : plotRect.minX
            layer.frame = CGRect(x: x, y: y - 19, width: label.size.width, height: label.size.height)
        }
        for index in ticks.count..<layers.count { layers[index].isHidden = true }
    }

    private func renderPlotAndOverlay(plotRect pr: CGRect) {
        renderPlot(plotRect: pr)
        renderOverlayAndTooltip(plotRect: pr)
    }

    private func renderChrome(plotRect pr: CGRect, viewport: PlotViewport) {
        renderHeader(range: viewport.range)
        renderAxes(plotRect: pr, viewport: viewport)
        renderOverlayAndTooltip(plotRect: pr, viewport: viewport)
    }

    private func invalidatePlot() {
        plotEpoch &+= 1
        pendingPlot = nil
        presentedViewport = nil
    }

    private func presentPlot(_ paths: [ChartPlotPath], request: PlotRequest) {
        presentedViewport = request.viewport
        let drawing = request.drawing
        let size = drawing.size
        let frame = CGRect(origin: .zero, size: size)
        ensureShapePool(&seriesShapes, count: paths.count, parent: plotLayer)
        for index in paths.count..<seriesShapes.count { seriesShapes[index].isHidden = true }

        let hasArea = drawing.type == .area
        let hasHighlight = drawing.hoveredIndex != nil
        if hasArea { ensureAreaPool(count: paths.count) }
        if hasHighlight { ensureShapePool(&highlights, count: paths.count, parent: plotLayer) }
        for index in (hasArea ? paths.count : 0)..<areaGradients.count { areaGradients[index].isHidden = true }
        for index in (hasHighlight ? paths.count : 0)..<highlights.count { highlights[index].isHidden = true }
        for (index, part) in paths.enumerated() {
            let color = seriesColors[part.seriesIndex]
            let opacity = Float(drawing.weights[part.seriesIndex])
            let shape = seriesShapes[index]
            shape.isHidden = false
            shape.frame = frame
            shape.path = part.path
            shape.fillColor = part.stroke ? nil : color
            shape.strokeColor = part.stroke ? color : nil
            if part.stroke {
                let step = drawing.type == .step
                shape.lineWidth = 2
                shape.lineJoin = step ? .miter : .round
                shape.lineCap = step ? .butt : .round
            }
            shape.opacity = hasHighlight ? 0.5 : (drawing.type.startsAtZero ? 1 : opacity)

            if hasArea {
                let gradient = areaGradients[index]
                gradient.isHidden = part.underlay == nil
                if let underlay = part.underlay {
                    gradient.frame = frame
                    gradient.colors = [color.copy(alpha: 0.28) ?? color, color.copy(alpha: 0) ?? color]
                    gradient.opacity = opacity
                    let mask = areaMasks[index]
                    mask.frame = frame
                    mask.path = underlay
                }
            }
            if hasHighlight {
                let shape = highlights[index]
                shape.isHidden = part.highlight == nil
                if let highlight = part.highlight {
                    shape.frame = frame
                    shape.path = highlight
                    shape.fillColor = color
                }
            }
        }
        plotRedraws += 1
    }

    private func drawPendingPlot() {
        guard renderingPlotEpoch == nil, let request = pendingPlot else { return }
        pendingPlot = nil
        let epoch = plotEpoch
        renderingPlotEpoch = epoch
        let geometry = plotGeometry
        Self.plotQueue.async { [weak self] in
            let paths = autoreleasepool { geometry.makePaths(request.drawing) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                if epoch == self.plotEpoch {
                    self.presentPlot(paths, request: request)
                    self.renderChrome(plotRect: request.rect, viewport: request.viewport)
                }
                CATransaction.commit()
                self.renderingPlotEpoch = nil
                self.drawPendingPlot()
            }
        }
    }

    private func renderPlot(plotRect pr: CGRect, offMain: Bool = false) {
        let type = effectiveType
        let series = data.series
        guard !data.isEmpty, pr.width > 1, pr.height > 1 else {
            for s in seriesShapes { s.isHidden = true }
            for gradient in areaGradients { gradient.isHidden = true }
            for highlight in highlights { highlight.isHidden = true }
            invalidatePlot()
            lastPlotKey = nil
            for l in pieLabelLayers { l.isHidden = true }
            return
        }

        var wHasher = Hasher()
        for w in currentWeights { wHasher.combine(Int((w * 1000).rounded())) }
        var pHasher = Hasher()
        for p in currentPiePop { pHasher.combine(Int((p * 1000).rounded())) }

        let scale = max(1, contentsScale)
        let key = PlotKey(
            size: pr.size,
            scale: scale,
            type: type,
            dualAxis: options.dualAxis,
            style: options.style,
            rangeLo: effectiveRange.lowerBound,
            rangeHi: effectiveRange.upperBound,
            yLeftLo: (currentLeftRange.lowerBound * 1000).rounded(),
            yLeftHi: (currentLeftRange.upperBound * 1000).rounded(),
            yRightLo: ((currentRightRange?.lowerBound ?? 0) * 1000).rounded(),
            yRightHi: ((currentRightRange?.upperBound ?? 0) * 1000).rounded(),
            weightsStamp: wHasher.finalize(),
            piePopStamp: pHasher.finalize(),
            hoveredBarIndex: (type == .bars || type == .stackedBars) ? (hoveredIndex ?? -1) : -1,
            themeIdentity: theme.identity,
            dataCount: data.count,
            seriesCount: series.count
        )
        guard key != lastPlotKey else { return }
        lastPlotKey = key

        if type == .pie {
            invalidatePlot()
            for gradient in areaGradients { gradient.isHidden = true }
            for highlight in highlights { highlight.isHidden = true }
            renderPiePlot(plotRect: pr, scale: scale)
            plotRedraws += 1
            return
        }

        for label in pieLabelLayers { label.isHidden = true }
        cachedPieSlices = []

        let viewport = viewport
        let drawing = ChartPlotInput(
            data: data, type: type, size: pr.size, scale: scale, range: viewport.range,
            left: viewport.left, right: viewport.right, weights: currentWeights,
            hoveredIndex: (type == .bars || type == .stackedBars) ? hoveredIndex : nil
        )
        let request = PlotRequest(drawing: drawing, rect: pr, viewport: viewport)
        if offMain {
            pendingPlot = request
            drawPendingPlot()
        } else {
            invalidatePlot()
            let geometry = renderingPlotEpoch == nil ? plotGeometry : ChartPlotGeometry()
            presentPlot(geometry.makePaths(drawing), request: request)
        }
    }

    private func renderPiePlot(plotRect pr: CGRect, scale: CGFloat) {
        let slices = ChartMath.pieSlices(data: pieZoom?.data ?? data, visible: visibleMask, weights: currentWeights, range: effectiveRange, selectedIndex: pieZoom?.selectedIndex)
        cachedPieSlices = slices
        if currentPiePop.count != slices.count {
            currentPiePop = slices.indices.map { $0 == hoveredPieSlice ? 1.0 : 0.0 }
        }
        ensureShapePool(&seriesShapes, count: slices.count, parent: plotLayer)
        ensurePool(&pieLabelLayers, count: slices.count, parent: plotLayer)

        let center = CGPoint(x: pr.width * 0.5, y: pr.height * 0.5)
        let radius = min(pr.width, pr.height) / 2
        let selectionOffset = radius / 15
        let diagramRadius = radius - selectionOffset

        for (i, slice) in slices.enumerated() {
            let pop = slices.count > 1 && i < currentPiePop.count ? CGFloat(currentPiePop[i]) * selectionOffset : 0
            let midAngle = (slice.startAngle + slice.endAngle) * 0.5
            let cx = center.x + cos(CGFloat(midAngle)) * pop
            let cy = center.y + sin(CGFloat(midAngle)) * pop
            let path = CGMutablePath()
            path.move(to: CGPoint(x: cx, y: cy))
            path.addArc(center: CGPoint(x: cx, y: cy), radius: diagramRadius, startAngle: CGFloat(slice.startAngle), endAngle: CGFloat(slice.endAngle), clockwise: false)
            path.closeSubpath()

            let shape = seriesShapes[i]
            shape.isHidden = false
            shape.frame = CGRect(origin: .zero, size: pr.size)
            shape.path = path
            shape.fillColor = palette.seriesColor(data.series[slice.seriesIndex], index: slice.seriesIndex, theme: theme)
            shape.strokeColor = nil
            shape.opacity = 1

            let labelLayer = pieLabelLayers[i]
            if slice.fraction >= 0.015 {
                let fraction = min(1, CGFloat(slice.fraction) * 8)
                let fontSize = ceil(4 + (radius / 7 - 4) * fraction)
                if let img = ChartTextCache.label(slice.percentText, size: fontSize, weight: .bold, color: LoomTheme.rgb(0xFFFFFF), scale: scale, space: rasterSpace) {
                    labelLayer.isHidden = false
                    labelLayer.contents = img.image
                    labelLayer.contentsScale = scale
                    let labelR = diagramRadius * (1 - fraction / 2)
                    let lx = cx + cos(CGFloat(midAngle)) * labelR - img.size.width * 0.5
                    let ly = cy + sin(CGFloat(midAngle)) * labelR - img.size.height * 0.5
                    labelLayer.frame = CGRect(x: floor(lx), y: floor(ly), width: img.size.width, height: img.size.height)
                } else {
                    labelLayer.isHidden = true
                }
            } else {
                labelLayer.isHidden = true
            }
        }
        for i in slices.count..<seriesShapes.count { seriesShapes[i].isHidden = true }
        for i in slices.count..<pieLabelLayers.count { pieLabelLayers[i].isHidden = true }
    }

    private func renderOverlayAndTooltip(plotRect pr: CGRect, viewport displayed: PlotViewport? = nil) {
        let viewport = displayed ?? viewport
        let type = effectiveType
        if type == .pie {
            hoverLineLayer?.isHidden = true
            for b in bulletLayers { b.isHidden = true }
            guard let sliceIdx = hoveredPieSlice, cachedPieSlices.indices.contains(sliceIdx) else {
                tooltipLayer?.isHidden = true
                return
            }
            let slice = cachedPieSlices[sliceIdx]
            renderTooltip(index: slice.seriesIndex, pieSum: slice.sum, anchorX: pr.width / 4, plotRect: pr)
            return
        }

        guard let idx = hoveredIndex, idx >= 0, idx < data.count else {
            hoverLineLayer?.isHidden = true
            for b in bulletLayers { b.isHidden = true }
            tooltipLayer?.isHidden = true
            return
        }

        let span = max(1e-9, data.xMax - plotXMin)
        let visLo = plotXMin + viewport.range.lowerBound * span
        let visHi = plotXMin + viewport.range.upperBound * span
        let visSpan = max(1e-9, visHi - visLo)
        let stepOffset = (type == .step && options.dualAxis) ? data.stepInterval * 0.5 : 0
        let xVal = data.x[idx] - stepOffset
        let px = CGFloat((xVal - visLo) / visSpan) * pr.width

        let showLine = type != .bars && type != .stackedBars
        if showLine {
            let hoverLineLayer = self.hoverLineLayer ?? makeHoverLine(plotRect: pr)
            hoverLineLayer.isHidden = false
            hoverLineLayer.backgroundColor = palette.hoverLine
            hoverLineLayer.frame = CGRect(x: floor(px), y: 0, width: 1, height: pr.height)
        } else {
            hoverLineLayer?.isHidden = true
        }

        let showBullets = type == .line || type == .area || type == .step
        if showBullets, let overlayLayer {
            ensureShapePool(&bulletLayers, count: data.series.count, parent: overlayLayer)
            for (si, s) in data.series.enumerated() {
                let b = bulletLayers[si]
                let vis = si < visibleMask.count ? visibleMask[si] : true
                guard vis, idx < s.values.count else {
                    b.isHidden = true
                    continue
                }
                let yRange = (options.dualAxis && si == 1) ? (viewport.right ?? viewport.left) : viewport.left
                let denom = max(1e-9, yRange.upperBound - yRange.lowerBound)
                let py = pr.height - CGFloat((s.values[idx] - yRange.lowerBound) / denom) * pr.height
                b.isHidden = false
                b.frame = CGRect(x: px - 4, y: py - 4, width: 8, height: 8)
                b.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 8, height: 8), transform: nil)
                b.fillColor = palette.card
                b.strokeColor = palette.seriesColor(s, index: si, theme: theme)
                b.lineWidth = 2
            }
        } else {
            for b in bulletLayers { b.isHidden = true }
        }

        renderTooltip(index: idx, anchorX: pr.minX + px, plotRect: pr)
    }

    private func makeHoverLine(plotRect: CGRect) -> CALayer {
        let overlay = CALayer()
        overlay.delegate = LoomActionlessDelegate.shared
        overlay.frame = plotRect
        insertSublayer(overlay, below: headerLayer)
        overlayLayer = overlay

        let line = CALayer()
        line.delegate = LoomActionlessDelegate.shared
        overlay.addSublayer(line)
        hoverLineLayer = line
        return line
    }

    private func renderTooltip(index: Int, pieSum: Double = 0, anchorX: CGFloat, plotRect pr: CGRect) {
        let scale = max(1, contentsScale)
        let tKey = TooltipKey(
            index: index,
            pieSum: pieSum,
            type: effectiveType,
            zoomable: options.zoomable || (effectiveType == .percent && options.zoomToPie),
            zoomed: isEffectivelyZoomed,
            currency: options.currency,
            rate: options.rate,
            visibleMask: visibleMask,
            themeIdentity: theme.identity,
            scale: scale
        )
        let tip = tooltipLayer ?? {
            let l = CALayer()
            l.delegate = LoomActionlessDelegate.shared
            l.zPosition = 20
            l.shadowColor = LoomTheme.rgb(0x000000)
            l.shadowOpacity = palette.isDark ? 0.35 : 0.14
            l.shadowRadius = 8
            l.shadowOffset = CGSize(width: 0, height: 2)
            addSublayer(l)
            tooltipLayer = l
            return l
        }()
        var size = tip.bounds.size
        if tKey != lastTooltipKey {
            lastTooltipKey = tKey
            let rendered = drawTooltipBitmap(tKey)
            tip.contents = rendered?.image
            tip.contentsScale = scale
            size = rendered?.size ?? .zero
        }
        tip.isHidden = tip.contents == nil
        guard !tip.isHidden else { return }
        let margin: CGFloat = 8
        let tx = anchorX < size.width + margin
            ? min(anchorX + margin, bounds.width - size.width)
            : anchorX - size.width - margin
        tip.frame = CGRect(x: floor(max(0, tx) * scale) / scale, y: pr.minY + 5, width: size.width, height: size.height)
    }

    private func drawTooltipBitmap(_ key: TooltipKey) -> (image: CGImage, size: CGSize)? {
        struct Row {
            let prefix: String
            let label: String
            let value: String
            let valueColor: CGColor
            let currencyIcon: String
        }

        let type = key.type
        let index = key.index
        var header = ""
        var rows: [Row] = []

        if type == .pie {
            let s = data.series[index]
            rows.append(Row(
                prefix: "",
                label: s.name,
                value: ChartMath.formatDetailNumber(key.pieSum),
                valueColor: palette.seriesColor(s, index: index, theme: theme),
                currencyIcon: ""
            ))
        } else if index >= 0 && index < data.count {
            if type == .step && !options.dualAxis, let timestamp = Int(exactly: data.x[index].rounded(.towardZero)) {
                header = "\(timestamp):00"
            } else {
                header = ChartMath.formatDetailDate(data.x[index], zoomed: isEffectivelyZoomed)
            }

            if !options.currency.isEmpty && !data.series.isEmpty {
                let raw = data.series[0].values[index]
                let revTitle = options.currency == "TON" ? options.strings.revenueTon : options.strings.revenueXtr
                rows.append(Row(
                    prefix: "",
                    label: revTitle,
                    value: ChartMath.formatCurrencyDetail(raw, currency: options.currency),
                    valueColor: palette.seriesColor(data.series[0], index: 0, theme: theme),
                    currencyIcon: options.currency
                ))
                if options.rate > 0 {
                    rows.append(Row(
                        prefix: "",
                        label: options.strings.revenueUsd,
                        value: ChartMath.formatUsd(raw, currency: options.currency, rate: options.rate),
                        valueColor: palette.text,
                        currencyIcon: ""
                    ))
                }
            } else {
                var sum = 0.0
                var visCount = 0
                for (si, s) in data.series.enumerated() where si < visibleMask.count && visibleMask[si] {
                    sum += max(0, s.values[index])
                    visCount += 1
                }
                for (si, s) in data.series.enumerated() where si < visibleMask.count && visibleMask[si] {
                    let v = s.values[index]
                    let pctPrefix: String
                    if type == .percent && sum > 0 {
                        pctPrefix = "\(Int((max(0, v) / sum * 100).rounded()))%"
                    } else {
                        pctPrefix = ""
                    }
                    rows.append(Row(
                        prefix: pctPrefix,
                        label: s.name,
                        value: ChartMath.formatDetailNumber(v),
                        valueColor: palette.seriesColor(s, index: si, theme: theme),
                        currencyIcon: ""
                    ))
                }
                if type == .stackedBars && visCount > 1 {
                    rows.append(Row(
                        prefix: "",
                        label: options.strings.total,
                        value: ChartMath.formatDetailNumber(sum),
                        valueColor: palette.text,
                        currencyIcon: ""
                    ))
                }
            }
        }

        guard !rows.isEmpty else { return nil }
        let showChevron = key.zoomable && !key.zoomed
        let isGlass = options.style.isGlass
        let rowFont = ChartTextCache.font(size: 12, weight: .regular)
        let valueFont = isGlass ? LoomFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold) : ChartTextCache.font(size: 12, weight: .bold)
        let rowColor = isGlass ? palette.text.copy(alpha: 0.75) ?? palette.text : palette.secondary
        let titleColor = isGlass ? palette.text : palette.secondary
        let padH: CGFloat = isGlass ? 14 : 10
        let padV: CGFloat = isGlass ? 10 : 8
        let inset: CGFloat = 2
        let rowH: CGFloat = 18
        let headerH: CGFloat = header.isEmpty && !showChevron ? 0 : rowH
        let prefixW: CGFloat = type == .percent ? 45 : 0

        func valueWidth(_ text: String) -> CGFloat {
            ceil((text as NSString).size(withAttributes: [.font: valueFont]).width)
        }
        let valueColumn = rows.map { valueWidth($0.value) + ($0.currencyIcon.isEmpty ? 0 : 11) }.max() ?? 0
        let labelColumn = rows.map { ChartTextCache.measureWidth($0.label, size: 12, weight: .regular) }.max() ?? 0
        let width = ceil(2 * (padH + inset) + prefixW + max(60, labelColumn, valueWidth(header)) + valueColumn)
        let height = ceil(padV * 2 + headerH + CGFloat(rows.count) * rowH)

        let pw = Int(ceil(width * key.scale))
        let ph = Int(ceil(height * key.scale))
        guard pw > 0, ph > 0, let bitmap = LoomBitmap(width: pw, height: ph, space: rasterSpace) else { return nil }
        let ctx = bitmap.context
        ctx.translateBy(x: 0, y: CGFloat(ph))
        ctx.scaleBy(x: key.scale, y: -key.scale)

        let rect = CGRect(x: 0.5, y: 0.5, width: width - 1, height: height - 1)
        let corner: CGFloat = isGlass ? 14 : 5
        let bgPath = CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)
        ctx.setFillColor(palette.tooltipBackground)
        ctx.addPath(bgPath)
        ctx.fillPath()
        ctx.setStrokeColor(palette.tooltipBorder)
        ctx.setLineWidth(1)
        ctx.addPath(bgPath)
        ctx.strokePath()

        func drawText(_ s: String, font: LoomFont, color: CGColor, x: CGFloat, y: CGFloat) {
            let line = LoomCoreTextBackend.line(s, font: font, ink: color)
            ctx.saveGState()
            ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }

        var cursorY = padV
        if headerH > 0 {
            drawText(header, font: valueFont, color: titleColor, x: padH + inset, y: cursorY + 13)
            if showChevron {
                drawText("›", font: valueFont, color: palette.secondary, x: width - padH - 6, y: cursorY + 13)
            }
            cursorY += headerH
        }
        for row in rows {
            if !row.prefix.isEmpty {
                let prefixX = padH + 35 - inset - valueWidth(row.prefix)
                drawText(row.prefix, font: valueFont, color: rowColor, x: prefixX, y: cursorY + 13)
            }
            drawText(row.label, font: rowFont, color: rowColor, x: padH + prefixW + inset, y: cursorY + 13)
            let valueX = width - padH - inset - valueWidth(row.value)
            if !row.currencyIcon.isEmpty {
                ChartTextCache.drawCurrencyIcon(row.currencyIcon, in: ctx, origin: CGPoint(x: valueX - 11, y: cursorY + 4), color: row.valueColor)
            }
            drawText(row.value, font: valueFont, color: row.valueColor, x: valueX, y: cursorY + 13)
            cursorY += rowH
        }
        guard let image = bitmap.makeImage() else { return nil }
        return (image, CGSize(width: width, height: height))
    }

    private func ensureAreaPool(count: Int) {
        while areaGradients.count < count {
            let gradient = CAGradientLayer()
            gradient.delegate = LoomActionlessDelegate.shared
            gradient.startPoint = CGPoint(x: 0.5, y: 0)
            gradient.endPoint = CGPoint(x: 0.5, y: 1)
            let mask = CAShapeLayer()
            mask.delegate = LoomActionlessDelegate.shared
            mask.fillColor = LoomTheme.rgb(0xFFFFFF)
            gradient.mask = mask
            plotLayer.insertSublayer(gradient, at: 0)
            areaGradients.append(gradient)
            areaMasks.append(mask)
        }
    }

    private func ensureShapePool(_ pool: inout [CAShapeLayer], count: Int, parent: CALayer) {
        while pool.count < count {
            let s = CAShapeLayer()
            s.delegate = LoomActionlessDelegate.shared
            parent.addSublayer(s)
            pool.append(s)
        }
        for i in count..<pool.count { pool[i].isHidden = true }
    }


    private func ensurePool(_ pool: inout [CALayer], count: Int, parent: CALayer) {
        while pool.count < count {
            let l = CALayer()
            l.delegate = LoomActionlessDelegate.shared
            parent.addSublayer(l)
            pool.append(l)
        }
    }

    static func reduceMotion() -> Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
}

final class ChartSkeletonLayer: CALayer {
    private let shimmer = CAGradientLayer()
    private let maskShape = CAShapeLayer()
    private var lastKey: (Int, Int, Int, Bool, Bool)?

    override init() {
        super.init()
        delegate = LoomActionlessDelegate.shared
        shimmer.delegate = LoomActionlessDelegate.shared
        maskShape.delegate = LoomActionlessDelegate.shared
        shimmer.startPoint = CGPoint(x: 0, y: 0.5)
        shimmer.endPoint = CGPoint(x: 1, y: 0.5)
        shimmer.locations = [0, 0.5, 1]
        shimmer.mask = maskShape
        addSublayer(shimmer)
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { nil }

    func configure(seriesCount: Int, palette: ChartPalette, animated: Bool) {
        let key = (Int(bounds.width.rounded()), Int(bounds.height.rounded()), seriesCount, palette.isDark, animated)
        guard lastKey == nil || lastKey! != key else { return }
        lastKey = key

        shimmer.frame = bounds
        maskShape.frame = bounds
        shimmer.colors = [palette.skeletonBase, palette.skeletonShine, palette.skeletonBase]

        let path = CGMutablePath()
        let side: CGFloat = 16
        let w = max(40, bounds.width - side * 2)
        path.addRoundedRect(in: CGRect(x: floor((bounds.width - 140) * 0.5), y: 14, width: 140, height: 14), cornerWidth: 7, cornerHeight: 7)

        let barCount = 16
        let barGap: CGFloat = 6
        let barW = max(4, (w - barGap * CGFloat(barCount - 1)) / CGFloat(barCount))
        let plotTop: CGFloat = 52
        let plotH: CGFloat = 162
        let heights: [CGFloat] = [0.32, 0.52, 0.44, 0.72, 0.61, 0.85, 0.54, 0.68, 0.92, 0.64, 0.48, 0.77, 0.58, 0.83, 0.69, 0.45]
        for i in 0..<barCount {
            let bh = plotH * heights[i % heights.count]
            let bx = side + CGFloat(i) * (barW + barGap)
            let by = plotTop + (plotH - bh)
            path.addRoundedRect(in: CGRect(x: bx, y: by, width: barW, height: bh), cornerWidth: 4, cornerHeight: 4)
        }
        path.addRoundedRect(in: CGRect(x: side, y: 251, width: w, height: 46), cornerWidth: 9, cornerHeight: 9)

        if seriesCount > 1 {
            let titles = [String](repeating: "Series", count: seriesCount)
            let layout = ChartLegendLayout.frames(width: bounds.width, titles: titles) { title in
                ChartTextCache.measureWidth(title, size: 14, weight: .medium)
            }
            for f in layout.frames {
                let shifted = f.offsetBy(dx: 0, dy: ChartLegendLayout.baseCardContentHeight)
                path.addRoundedRect(in: shifted, cornerWidth: 15, cornerHeight: 15)
            }
        }
        maskShape.path = path
        maskShape.fillColor = LoomTheme.rgb(0xFFFFFF)

        shimmer.removeAnimation(forKey: "chartShimmer")
        if animated {
            let anim = CABasicAnimation(keyPath: "locations")
            anim.fromValue = [-1.0, -0.5, 0.0]
            anim.toValue = [1.0, 1.5, 2.0]
            anim.duration = 1.35
            anim.repeatCount = .infinity
            shimmer.add(anim, forKey: "chartShimmer")
        }
    }

    func stop() {
        lastKey = nil
        shimmer.removeAnimation(forKey: "chartShimmer")
    }
}
