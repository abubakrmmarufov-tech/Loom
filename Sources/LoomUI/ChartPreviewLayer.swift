import AppKit
import LoomCore

final class ChartPreviewLayer: LoomLayer {
    private static let sideInset: CGFloat = 16
    private static let verticalInset: CGFloat = 1
    private static let handleHitRadius: CGFloat = 25
    private static let handlePadding: CGFloat = 5

    enum DragMode {
        case lowerHandle(offset: Double)
        case upperHandle(offset: Double)
        case pan(initialRange: ClosedRange<Double>, anchorFraction: Double)
    }

    private let dataCache = ChartDataCache()
    weak var chartRenderer: Renderer?
    private(set) var data: ChartData = .empty
    private(set) var chartType: ChartType = .line
    private(set) var options = ChartOptions()
    private var theme: LoomTheme = .light
    private var palette = ChartPalette(theme: .light)
    private(set) var range: ClosedRange<Double> = 0.0...1.0
    private var visibleMask: [Bool] = []
    private var interactiveVisibleOverride: [String]?
    private var selection = ChartRangeSelection()
    private var configuredRange: Value = .null
    private var pieData: ChartData?
    var isPieZoomed: Bool { pieData != nil }
    private var isPaged: Bool { isPieZoomed || options.paged }
    private var dragMode: DragMode?

    private let clipLayer = CALayer()
    private let miniPlotLayer = CALayer()
    private let leftTintLayer = CALayer()
    private let rightTintLayer = CALayer()
    private let frameLayer = CALayer()
    private let leftHandleLayer = CALayer()
    private let rightHandleLayer = CALayer()

    private var lastMiniKey: MiniKey?
    private var lastHandleKey: HandleKey?
    private(set) var miniRedraws = 0

    private struct HandleKey: Equatable {
        let size: CGSize
        let style: ChartVisualStyle
        let theme: Int
        let scale: CGFloat
        let space: CGColorSpace
    }

    private struct MiniKey: Equatable {
        let size: CGSize
        let scale: CGFloat
        let space: CGColorSpace
        let type: ChartType
        let dualAxis: Bool
        let visibleMask: [Bool]
        let themeIdentity: Int
        let dataCount: Int
        let seriesCount: Int
    }

    override func commonInit() {
        super.commonInit()
        delegate = LoomActionlessDelegate.shared
        for l in [clipLayer, miniPlotLayer, leftTintLayer, rightTintLayer, frameLayer, leftHandleLayer, rightHandleLayer] as [CALayer] {
            l.delegate = LoomActionlessDelegate.shared
        }
        clipLayer.masksToBounds = true
        clipLayer.cornerRadius = 9
        frameLayer.cornerRadius = 9
        frameLayer.borderWidth = 1.5
        addSublayer(clipLayer)
        clipLayer.addSublayer(miniPlotLayer)
        clipLayer.addSublayer(leftTintLayer)
        clipLayer.addSublayer(rightTintLayer)
        addSublayer(frameLayer)
        frameLayer.addSublayer(leftHandleLayer)
        frameLayer.addSublayer(rightHandleLayer)
    }

    func reset() {
        dataCache.clear()
        data = .empty
        chartType = .line
        options = ChartOptions()
        range = 0.0...1.0
        visibleMask = []
        interactiveVisibleOverride = nil
        selection = ChartRangeSelection()
        configuredRange = .null
        pieData = nil
        dragMode = nil
        lastMiniKey = nil
        lastHandleKey = nil
        miniRedraws = 0
        miniPlotLayer.contents = nil
        leftHandleLayer.contents = nil
        rightHandleLayer.contents = nil
    }

    override func configure(_ e: Element, theme: LoomTheme) {
        let s = e.style
        self.theme = theme
        self.palette = ChartPalette(theme: theme)
        let prevData = data
        let nextData = chartRenderer?.resolveChartData(dataCache, x: s.axisX, series: s.series)
            ?? dataCache.resolve(x: s.axisX, series: s.series)
        let nextType = ChartType.parse(s.chartType)
        let nextOptions = ChartOptions.parse(s.chartOptions)
        let changedData = nextData != prevData || nextType != chartType
        if changedData {
            lastMiniKey = nil
            pieData = nil
            dragMode = nil
        }
        if nextData.series.map(\.id) != prevData.series.map(\.id) {
            interactiveVisibleOverride = nil
        }
        self.data = nextData
        self.chartType = nextType
        self.options = nextOptions
        configuredRange = s.chartRange
        selection.configure(ChartRange.parse(configuredRange, minRange: options.minRange), zoomed: options.zoomed, changedData: changedData)
        if !isPieZoomed {
            range = selection.range
        }
        if let overrideIds = interactiveVisibleOverride, s.chartVisible == .null {
            self.visibleMask = ChartVisibility.parse(.list(overrideIds.map { .string($0) }), series: nextData.series)
        } else {
            self.visibleMask = ChartVisibility.parse(s.chartVisible, series: nextData.series)
        }
        autoreleasepool { renderNow() }
    }

    func updateRange(_ value: Value) {
        guard value != configuredRange else { return }
        configuredRange = value
        selection.configure(ChartRange.parse(value, minRange: options.minRange), zoomed: options.zoomed, changedData: false)
        guard !isPieZoomed, range != selection.range else { return }
        range = selection.range
        layoutSelectionChrome()
    }

    func applyInteractiveVisible(_ ids: [String]) {
        interactiveVisibleOverride = ids
        visibleMask = ChartVisibility.parse(.list(ids.map { .string($0) }), series: data.series)
        renderNow()
    }

    func beginPieZoom(data: ChartData, range: ClosedRange<Double>) {
        pieData = data
        self.range = range
        lastMiniKey = nil
        renderNow()
    }

    func endPieZoom() {
        pieData = nil
        range = selection.range
        lastMiniKey = nil
        renderNow()
    }

    func setInteractiveRange(_ range: ClosedRange<Double>) {
        self.range = range
        if !isPieZoomed { selection.select(range) }
        layoutSelectionChrome()
    }

    func selectAdjacentPage(_ offset: Int) -> ClosedRange<Double>? {
        guard let pieData else { return nil }
        let center = (range.lowerBound + range.upperBound) / 2
        let index = ChartMath.pagedIndex(center: center, count: pieData.count)
        let next = ChartMath.pagedRange(index: index + offset, count: pieData.count)
        guard next != range else { return nil }
        setInteractiveRange(next)
        return next
    }

    private func snapped(_ range: ClosedRange<Double>) -> ClosedRange<Double> {
        guard let pieData else { return range }
        let center = (range.lowerBound + range.upperBound) / 2
        return ChartMath.pagedRange(index: ChartMath.pagedIndex(center: center, count: pieData.count), count: pieData.count)
    }

    override func layoutSublayers() {
        super.layoutSublayers()
        if bounds.width > 0 && bounds.height > 0 {
            renderNow()
        }
    }

    private func previewRect() -> CGRect {
        CGRect(
            x: ChartPreviewLayer.sideInset,
            y: ChartPreviewLayer.verticalInset,
            width: max(1, bounds.width - ChartPreviewLayer.sideInset * 2),
            height: max(1, bounds.height - ChartPreviewLayer.verticalInset * 2)
        )
    }

    private func renderNow() {
        guard bounds.width > 1 && bounds.height > 1 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let pr = previewRect()
        clipLayer.frame = pr
        clipLayer.cornerRadius = options.style.isGlass ? 9 : 6
        frameLayer.cornerRadius = options.style.isGlass ? 9 : 6
        renderMiniPlot(rect: pr)
        updateChromeStyle()
        layoutSelectionChrome()
    }

    private func renderMiniPlot(rect pr: CGRect) {
        let data = pieData ?? self.data
        let chartType: ChartType = isPieZoomed ? .stackedBars : self.chartType
        let series = data.series
        guard !data.isEmpty, pr.width > 1, pr.height > 1 else {
            miniPlotLayer.contents = nil
            lastMiniKey = nil
            return
        }
        let scale = max(1, contentsScale)
        let key = MiniKey(size: pr.size, scale: scale, space: rasterSpace, type: chartType, dualAxis: options.dualAxis, visibleMask: visibleMask,
                          themeIdentity: theme.identity, dataCount: data.count, seriesCount: series.count)
        guard key != lastMiniKey else { return }
        lastMiniKey = key
        miniRedraws += 1

        let type: ChartType = chartType == .pie ? .percent : chartType == .bars ? .stackedBars : chartType
        let weights = series.indices.map { $0 < visibleMask.count && !visibleMask[$0] ? 0.0 : 1.0 }
        let yBounds = ChartMath.visibleYRange(data: data, type: type, visible: visibleMask, weights: weights, window: 0..<data.count, dualAxis: options.dualAxis)
        let colors = series.enumerated().map { palette.seriesColor($0.element, index: $0.offset, theme: theme) }
        let input = ChartPlotInput(data: data, type: type, size: pr.size, scale: scale, range: 0...1,
                                   left: yBounds.left, right: yBounds.right, weights: weights, preview: true)
        miniPlotLayer.frame = CGRect(origin: .zero, size: pr.size)
        miniPlotLayer.contentsScale = input.scale
        miniPlotLayer.contents = ChartPlotGeometry().preview(input, colors: colors, space: rasterSpace)
    }

    private func updateChromeStyle() {
        let isGlass = options.style.isGlass
        let tint = isGlass ? palette.previewTint.copy(alpha: 0.64) : palette.previewTint
        leftTintLayer.backgroundColor = tint
        rightTintLayer.backgroundColor = tint
        leftTintLayer.cornerRadius = clipLayer.cornerRadius
        rightTintLayer.cornerRadius = clipLayer.cornerRadius
        frameLayer.borderColor = palette.previewFrame
    }

    private func updateHandleImage(size: CGSize) {
        let scale = max(1, contentsScale)
        let key = HandleKey(size: size, style: options.style, theme: theme.identity, scale: scale, space: rasterSpace)
        guard key != lastHandleKey else { return }
        lastHandleKey = key

        let padding = Self.handlePadding
        let width = Int(ceil((size.width + 2 * padding) * scale))
        let height = Int(ceil((size.height + 2 * padding) * scale))
        guard let bitmap = LoomBitmap(width: width, height: height, space: rasterSpace) else { return }
        let context = bitmap.context
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)

        let isGlass = options.style.isGlass
        let canvas = CALayer()
        canvas.frame = CGRect(x: 0, y: 0, width: CGFloat(width) / scale, height: CGFloat(height) / scale)
        let shape = CALayer()
        shape.frame = CGRect(origin: CGPoint(x: padding, y: padding), size: size)
        shape.contentsScale = scale
        shape.cornerRadius = isGlass ? 4 : 1
        shape.backgroundColor = isGlass ? palette.previewHandle : LoomTheme.rgb(0xFFFFFF)
        shape.borderColor = palette.isDark ? LoomTheme.rgb(0xFFFFFF, 0.2) : LoomTheme.rgb(0x000000, 0.1)
        shape.borderWidth = isGlass ? 0.5 : 0
        shape.shadowColor = LoomTheme.rgb(0x000000)
        shape.shadowOffset = CGSize(width: 0, height: -0.5)
        shape.shadowRadius = 1.5
        shape.shadowOpacity = isGlass ? (palette.isDark ? 0.35 : 0.18) : 0
        canvas.addSublayer(shape)
        canvas.render(in: context)

        let image = bitmap.makeImage()
        for handle in [leftHandleLayer, rightHandleLayer] {
            handle.contents = image
            handle.contentsScale = scale
        }
    }

    private func layoutSelectionChrome() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let pr = previewRect()
        let selMin = CGFloat(range.lowerBound) * pr.width
        let selMax = CGFloat(range.upperBound) * pr.width
        let selW = max(0, selMax - selMin)
        let tintInset: CGFloat = 10
        leftTintLayer.frame = CGRect(x: 0, y: 0, width: selMin + tintInset, height: pr.height)
        rightTintLayer.frame = CGRect(x: selMax - tintInset, y: 0, width: pr.width - selMax + tintInset, height: pr.height)
        frameLayer.frame = CGRect(x: pr.minX + selMin, y: pr.minY, width: selW, height: pr.height)

        let isGlass = options.style.isGlass
        let handleWidth: CGFloat = isGlass ? 8 : 2
        let handleHeight: CGFloat = isGlass ? max(0, pr.height - 8) : 16
        let handleY = floor((pr.height - handleHeight) * 0.5)
        let size = CGSize(width: handleWidth, height: handleHeight)
        updateHandleImage(size: size)
        let padding = Self.handlePadding
        leftHandleLayer.frame = CGRect(origin: CGPoint(x: 4, y: handleY), size: size).insetBy(dx: -padding, dy: -padding)
        rightHandleLayer.frame = CGRect(origin: CGPoint(x: selW - 4 - handleWidth, y: handleY), size: size).insetBy(dx: -padding, dy: -padding)
    }

    private func hitsLowerHandle(_ x: CGFloat, _ selMinX: CGFloat, _ selMaxX: CGFloat) -> Bool {
        let hitR = ChartPreviewLayer.handleHitRadius
        return x - selMinX > -hitR * 1.5 && x - selMinX < min(hitR / 2, (selMaxX - selMinX) / 4)
    }

    private func hitsUpperHandle(_ x: CGFloat, _ selMinX: CGFloat, _ selMaxX: CGFloat) -> Bool {
        let hitR = ChartPreviewLayer.handleHitRadius
        return selMaxX - x > -hitR * 1.5 && selMaxX - x < min(hitR / 2, (selMaxX - selMinX) / 4)
    }

    func beginDrag(at point: CGPoint, clickCount: Int) -> ClosedRange<Double>? {
        let pr = previewRect()
        guard pr.width > 1 else { return nil }
        if clickCount >= 2 && !isPaged {
            dragMode = nil
            setInteractiveRange(0...1)
            return range
        }
        let frac = Double((point.x - pr.minX) / pr.width)
        let selMinX = pr.minX + CGFloat(range.lowerBound) * pr.width
        let selMaxX = pr.minX + CGFloat(range.upperBound) * pr.width

        if !isPaged && hitsUpperHandle(point.x, selMinX, selMaxX) {
            dragMode = .upperHandle(offset: frac - range.upperBound)
            return nil
        }
        if !isPaged && hitsLowerHandle(point.x, selMinX, selMaxX) {
            dragMode = .lowerHandle(offset: frac - range.lowerBound)
            return nil
        }
        if point.x >= selMinX && point.x <= selMaxX {
            dragMode = .pan(initialRange: range, anchorFraction: frac)
            return nil
        }
        let halfSpan = (range.upperBound - range.lowerBound) * 0.5
        var lo = frac - halfSpan
        var hi = frac + halfSpan
        if lo < 0 { hi -= lo; lo = 0 }
        if hi > 1 { lo -= (hi - 1); hi = 1 }
        setInteractiveRange(snapped(max(0, lo)...min(1, hi)))
        dragMode = .pan(initialRange: range, anchorFraction: frac)
        return range
    }

    func continueDrag(to point: CGPoint) -> ClosedRange<Double>? {
        guard let mode = dragMode else { return nil }
        let pr = previewRect()
        guard pr.width > 1 else { return nil }
        let frac = Double((point.x - pr.minX) / pr.width)
        let minSpan = max(0.01, options.minRange)
        let candidate: ClosedRange<Double>
        switch mode {
        case let .lowerHandle(offset):
            let lo = min(range.upperBound - minSpan, max(0, frac - offset))
            candidate = lo...range.upperBound
        case let .upperHandle(offset):
            let hi = max(range.lowerBound + minSpan, min(1, frac - offset))
            candidate = range.lowerBound...hi
        case let .pan(initial, anchor):
            let delta = frac - anchor
            let span = initial.upperBound - initial.lowerBound
            var lo = initial.lowerBound + delta
            lo = max(0, min(1 - span, lo))
            candidate = lo...(lo + span)
        }
        let next = snapped(candidate)
        guard abs(next.lowerBound - range.lowerBound) > 1e-5 || abs(next.upperBound - range.upperBound) > 1e-5 else {
            return nil
        }
        setInteractiveRange(next)
        return next
    }

    func endDrag() {
        dragMode = nil
    }

    func cursor(at point: CGPoint) -> NSCursor? {
        let pr = previewRect()
        guard pr.contains(point) else { return nil }
        let selMinX = pr.minX + CGFloat(range.lowerBound) * pr.width
        let selMaxX = pr.minX + CGFloat(range.upperBound) * pr.width
        if !isPaged && (hitsLowerHandle(point.x, selMinX, selMaxX) || hitsUpperHandle(point.x, selMinX, selMaxX)) {
            return .resizeLeftRight
        }
        if point.x >= selMinX && point.x <= selMaxX {
            return .openHand
        }
        return .pointingHand
    }
}
