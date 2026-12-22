import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class ChartRendererTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() {
        windows.forEach { $0.close() }
        windows.removeAll()
        super.tearDown()
    }

    private func sampleData(count: Int = 30) -> (x: Value, series: Value) {
        let start = 1_704_067_200.0
        let xs = (0..<count).map { Value.double(start + Double($0) * 86_400) }
        let s0 = (0..<count).map { i in Value.double(120 + 40 * sin(Double(i) * 0.4) + Double(i)) }
        let s1 = (0..<count).map { i in Value.double(60 + 25 * cos(Double(i) * 0.35) + Double(i % 7) * 5) }
        let s2 = (0..<count).map { i in Value.double(35 + 15 * sin(Double(i) * 0.25 + 1)) }
        return (
            .list(xs),
            .list([
                .record(["id": "y0", "name": "Joined", "color": "#3497ED", "darkColor": "#3E88F7", "values": .list(s0)]),
                .record(["id": "y1", "name": "Left", "color": "#F34C44", "darkColor": "#FF453A", "values": .list(s1)]),
                .record(["id": "y2", "name": "Muted", "color": "#4BD964", "darkColor": "#30D158", "values": .list(s2)]),
            ])
        )
    }

    private func mount(_ source: String, state: [String: Value], size: NSSize = NSSize(width: 440, height: 420), theme: LoomTheme = .light) throws -> LoomView {
        let doc = try Document(data: LoomCompiler.compile(source).encoded())
        let view = LoomView(document: doc, theme: theme, initialState: state, frame: NSRect(origin: .zero, size: size))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        view.updateNow()
        return view
    }

    func testAllChartTypesRenderInLightAndDarkThemes() throws {
        let sample = sampleData()
        for typeName in ["line", "area", "stackedArea", "bars", "stackedBars", "percent", "step", "pie"] {
            let source = """
            state x = []
            state series = []
            state r = [0.0, 1.0]
            state v = ["y0", "y1", "y2"]
            VStack(spacing: 0) {
                Chart(type: .\(typeName), series: series, x: x, range: $r, visible: $v, animated: false).id("chart")
                ChartPreview(type: .\(typeName), series: series, x: x, range: $r, visible: $v).id("preview")
                ChartLegend(series: series, visible: $v).id("legend")
            }
            """
            let view = try mount(source, state: ["x": sample.x, "series": sample.series])
            let chartLayer = try XCTUnwrap(view.element(id: "chart")?.renderObject as? ChartLayer)
            let previewLayer = try XCTUnwrap(view.element(id: "preview")?.renderObject as? ChartPreviewLayer)
            let legendLayer = try XCTUnwrap(view.element(id: "legend")?.renderObject as? ChartLegendLayer)
            XCTAssertEqual(chartLayer.effectiveType.rawValue, typeName)
            XCTAssertGreaterThan(chartLayer.plotRedraws, 0)
            XCTAssertGreaterThan(previewLayer.miniRedraws, 0)
            XCTAssertEqual(legendLayer.chipFrames.count, 3)

            view.theme = .dark
            view.updateNow()
            XCTAssertTrue(chartLayer.palette.isDark)
        }
    }

    func testHoverDoesNotRedrawLinePlotAndDisplaysTooltip() throws {
        let sample = sampleData()
        let source = """
        state x = []
        state series = []
        state r = [0.0, 1.0]
        Chart(type: .line, series: series, x: x, range: $r, animated: false).id("chart")
        """
        let view = try mount(source, state: ["x": sample.x, "series": sample.series])
        let layer = try XCTUnwrap(view.element(id: "chart")?.renderObject as? ChartLayer)
        let redrawsBefore = layer.plotRedraws
        for xPos in stride(from: CGFloat(40), through: 380, by: 30) {
            layer.hover(at: CGPoint(x: xPos, y: 120))
            XCTAssertNotNil(layer.hoveredIndex)
        }
        XCTAssertEqual(layer.plotRedraws, redrawsBefore)
        layer.hover(at: nil)
        XCTAssertNil(layer.hoveredIndex)
    }

    func testTooltipHidesWhileAllSeriesAreFilteredOut() throws {
        let sample = sampleData()
        let view = try mount("""
        state x = []
        state series = []
        state visible = [true, true, true]
        Chart(type: .line, series: series, x: x, visible: $visible, animated: false).id("chart")
        """, state: ["x": sample.x, "series": sample.series])
        let chart = try XCTUnwrap(view.element(id: "chart")?.renderObject as? ChartLayer)
        chart.hover(at: CGPoint(x: 100, y: 120))
        let tip = try XCTUnwrap(chart.sublayers?.first { $0.zPosition == 20 })
        let frame = tip.frame
        func filter(_ mask: [Value]) {
            view.runtime.set("visible", .list(mask))
            view.updateNow()
        }
        XCTAssertFalse(tip.isHidden)
        XCTAssertNotNil(tip.contents)
        filter([false, false, false])
        XCTAssertTrue(tip.isHidden)
        XCTAssertNil(tip.contents)
        filter([true, true, true])
        XCTAssertFalse(tip.isHidden)
        XCTAssertNotNil(tip.contents)
        XCTAssertEqual(tip.frame, frame)
        filter([false, false, false])
        XCTAssertTrue(tip.isHidden)
        chart.hover(at: CGPoint(x: 300, y: 120))
        XCTAssertTrue(tip.isHidden)
        filter([true, false, false])
        XCTAssertFalse(tip.isHidden)
        XCTAssertNotNil(tip.contents)
    }

    func testPieTooltipTracksTheSumAndSeriesAtTheSameSlicePosition() throws {
        let view = try mount("""
        state r = [0.0, 0.30]
        state series = [
            ["id": "a", "name": "Photos", "values": [10, 10, 10, 10, 90, 90, 90, 90, 0, 0, 0, 0]],
            ["id": "b", "name": "Videos", "values": [0, 0, 0, 0, 0, 0, 0, 0, 90, 90, 90, 90]]
        ]
        Chart(type: .pie, series: series, x: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12], range: $r, animated: false).id("chart")
        """, state: [:])
        let chart = try XCTUnwrap(view.element(id: "chart")?.renderObject as? ChartLayer)
        let plot = chart.plotRect()
        let point = CGPoint(x: plot.midX - 20, y: plot.midY)
        chart.hover(at: point)
        let tip = try XCTUnwrap(chart.sublayers?.first { $0.zPosition == 20 })

        func pixels() throws -> Data {
            let image = try XCTUnwrap(tip.contents as! CGImage?)
            return try XCTUnwrap(image.dataProvider?.data as Data?)
        }
        func select(_ lower: Double, _ upper: Double) {
            view.runtime.set("r", .list([.double(lower), .double(upper)]))
            view.updateNow()
            XCTAssertEqual(chart.hoveredPieSlice, 0)
            XCTAssertFalse(tip.isHidden)
        }
        let first = try pixels()
        select(0.35, 0.65)
        let second = try pixels()
        XCTAssertNotEqual(first, second)
        select(0.70, 1)
        let third = try pixels()
        XCTAssertNotEqual(second, third)
        let image = try XCTUnwrap(tip.contents) as AnyObject
        select(0.71, 1)
        XCTAssertTrue(tip.contents as AnyObject === image)
        chart.hover(at: nil)
        chart.hover(at: point)
        XCTAssertEqual(try pixels(), third)
    }

    func testBarHoverReusesPathsAndUpdatesHighlightsAcrossViewportChanges() throws {
        let sample = sampleData(count: 48)
        let data = ChartData.parse(x: sample.x, series: sample.series)
        for type in [ChartType.bars, .stackedBars] {
            let geometry = ChartPlotGeometry()
            let size = CGSize(width: 23, height: 100)
            func input(_ index: Int?, range: ClosedRange<Double> = 0...1, weights: [Double] = [1, 0, 0.5], replacement: ChartData? = nil) -> ChartPlotInput {
                ChartPlotInput(data: replacement ?? data, type: type, size: size, scale: 1, range: range, left: 0...350, right: nil,
                               weights: weights, hoveredIndex: index)
            }
            let original = geometry.makePaths(input(nil))
            let buckets = ChartMath.decimateBars(x: data.x, series: data.series, weights: [1, 0, 0.5], window: data.x.indices,
                                                 maxBuckets: Int(size.width), stepInterval: data.stepInterval)
            let sampleIndex = try XCTUnwrap(buckets.first?.index)
            let hovered = geometry.makePaths(input(sampleIndex))
            let builtFromScratch = ChartPlotGeometry().makePaths(input(sampleIndex))
            XCTAssertEqual(hovered.map(\.seriesIndex), [0, 2])
            XCTAssertTrue(zip(original, hovered).allSatisfy { $0.path === $1.path })
            XCTAssertTrue(hovered.allSatisfy { $0.highlight != nil })
            XCTAssertEqual(hovered.map(\.highlight), builtFromScratch.map(\.highlight))

            let missingIndex = try XCTUnwrap(data.x.indices.first { index in !buckets.contains { $0.index == index } })
            let missing = geometry.makePaths(input(missingIndex))
            XCTAssertTrue(missing.allSatisfy { $0.highlight == nil })
            XCTAssertTrue(zip(original, missing).allSatisfy { $0.path === $1.path })

            let zoomed = geometry.makePaths(input(nil, range: 0.25...0.75))
            XCTAssertFalse(try XCTUnwrap(zoomed.first?.path) === XCTUnwrap(original.first?.path))
            let toggled = geometry.makePaths(input(nil, range: 0.25...0.75, weights: [0, 1, 0.5]))
            XCTAssertEqual(toggled.map(\.seriesIndex), [1, 2])

            let changed = ChartData(x: data.x, series: data.series.map { series in
                ChartSeries(id: series.id, name: series.name, color: series.color, darkColor: series.darkColor, values: series.values.map { $0 * 0.5 })
            })
            let replaced = geometry.makePaths(input(nil, range: 0.25...0.75, weights: [0, 1, 0.5], replacement: changed))
            XCTAssertNotEqual(replaced.first?.path.boundingBoxOfPath, toggled.first?.path.boundingBoxOfPath)
        }
    }

    func testBarHoverHighlightsMatchTheRectsDrawnForTheHoveredBucket() {
        let sample = sampleData(count: 48)
        let data = ChartData.parse(x: sample.x, series: sample.series)
        func expectedHighlights(_ input: ChartPlotInput) -> [Int: CGRect] {
            let size = input.size
            let leading = input.type.usesTrailingBuckets ? data.stepInterval : 0
            let xStart = data.xMin - leading
            let span = max(1e-9, data.xMax - xStart)
            let lo = xStart + input.range.lowerBound * span
            let hi = xStart + input.range.upperBound * span
            let xScale = size.width / max(1e-9, hi - lo)
            func mapX(_ x: Double) -> CGFloat { (x - lo) * xScale }
            func mapY(_ y: Double) -> CGFloat {
                size.height - (y - input.left.lowerBound) * (size.height / max(1e-9, input.left.upperBound - input.left.lowerBound))
            }
            let window = ChartMath.visibleIndexWindow(x: data.x, range: input.range, leadingInterval: leading)
            let columns = max(1, Int(ceil(size.width * input.scale)))
            let buckets = ChartMath.decimateBars(x: data.x, series: data.series, weights: input.weights, window: window,
                                                 maxBuckets: columns, stepInterval: data.stepInterval)
            let active = data.series.indices.filter { input.weights[$0] > 0.005 }
            var rects: [Int: CGRect] = [:]
            for bucket in buckets where bucket.index == input.hoveredIndex {
                let left = mapX(bucket.x - bucket.width)
                let width = max(1, mapX(bucket.x) - left)
                let gap: CGFloat = width > 4 ? 1 : 0
                let barWidth = max(1, (width - gap * CGFloat(active.count + 1)) / CGFloat(max(1, active.count)))
                var sum = 0.0
                for (slot, index) in active.enumerated() {
                    let value = bucket.values[index]
                    guard value > 0 else { continue }
                    if input.type == .stackedBars {
                        let bottom = mapY(sum)
                        sum += value
                        let top = mapY(sum)
                        rects[index] = CGRect(x: left, y: top, width: width + 0.35, height: max(0.5, bottom - top))
                    } else {
                        let top = mapY(value)
                        rects[index] = CGRect(x: left + gap + CGFloat(slot) * (barWidth + gap), y: top, width: barWidth, height: max(0.5, size.height - top))
                    }
                }
            }
            return rects
        }

        for type in [ChartType.bars, .stackedBars] {
            for (width, scale) in [(CGFloat(23), CGFloat(1)), (23, 2), (240, 1)] {
                for (range, weights) in [(0.0...1.0, [1.0, 0, 0.5]), (0.2...0.8, [0.3, 1, 1])] {
                    let geometry = ChartPlotGeometry()
                    func input(_ index: Int?) -> ChartPlotInput {
                        ChartPlotInput(data: data, type: type, size: CGSize(width: width, height: 100), scale: scale, range: range,
                                       left: 0...350, right: nil, weights: weights, hoveredIndex: index)
                    }
                    let plain = geometry.makePaths(input(nil))
                    var highlighted = 0
                    for index in data.x.indices.reversed() + data.x.indices {
                        let paths = geometry.makePaths(input(index))
                        XCTAssertTrue(zip(plain, paths).allSatisfy { $0.path === $1.path })
                        let expected = expectedHighlights(input(index))
                        XCTAssertEqual(Set(paths.filter { $0.highlight != nil }.map(\.seriesIndex)), Set(expected.keys), "\(type) \(width)x\(scale) \(range) \(index)")
                        for path in paths {
                            guard let highlight = path.highlight, let rect = expected[path.seriesIndex] else { continue }
                            XCTAssertEqual(highlight.boundingBox, rect, "\(type) \(width)x\(scale) \(range) \(index) series \(path.seriesIndex)")
                            highlighted += 1
                        }
                    }
                    XCTAssertGreaterThan(highlighted, 0)
                }
            }
        }
    }

    func testDenseLinesKeepTheSameExtremaWithMultipleVisibleSeries() throws {
        let count = 320
        var position = 0.0
        var x: [Double] = []
        for i in 0..<count {
            position += i % 13 == 0 ? 0 : Double(1 + i % 7)
            x.append(position)
        }
        let series = (0..<3).map { track in
            ChartSeries(id: "y\(track)", name: "Series \(track)", color: nil, darkColor: nil, values: (0..<count).map { i in
                Double((i * (11 + track * 9)) % 43)
            })
        }
        let data = ChartData(x: x, series: series)
        for type in [ChartType.line, .area, .step] {
            for range in [0.0...1.0, 0.17...0.83] {
                func input(_ weights: [Double]) -> ChartPlotInput {
                    ChartPlotInput(data: data, type: type, size: CGSize(width: 23, height: 110), scale: 2,
                                   range: range, left: 0...45, right: nil, weights: weights)
                }
                let geometry = ChartPlotGeometry()
                let combined = geometry.makePaths(input([1, 0, 1]))
                let independent = geometry.makePaths(input([1, 0, 0])) + geometry.makePaths(input([0, 0, 1]))
                XCTAssertEqual(combined.map(\.seriesIndex), [0, 2])
                XCTAssertEqual(combined.map(\.path), independent.map(\.path))
                XCTAssertEqual(combined.map(\.underlay), independent.map(\.underlay))
                XCTAssertEqual(combined.map(\.stroke), independent.map(\.stroke))
            }
        }
    }

    func testPreviewDragUpdatesRangeWithZeroMiniPlotRedrawsAndZeroLayout() throws {
        let sample = sampleData()
        let source = """
        state x = []
        state series = []
        state r = [0.0, 1.0]
        VStack(spacing: 0) {
            Chart(type: .line, series: series, x: x, range: $r, animated: false).id("chart")
            ChartPreview(type: .line, series: series, x: x, range: $r).id("preview")
        }
        """
        let view = try mount(source, state: ["x": sample.x, "series": sample.series])
        let previewEl = try XCTUnwrap(view.element(id: "preview"))
        let previewLayer = try XCTUnwrap(previewEl.renderObject as? ChartPreviewLayer)
        let chartLayer = try XCTUnwrap(view.element(id: "chart")?.renderObject as? ChartLayer)
        let initialMiniRedraws = previewLayer.miniRedraws
        let initialMeasures = view.layoutEngine.measureCount

        _ = previewLayer.beginDrag(at: CGPoint(x: 16, y: 24), clickCount: 1)
        let updated = try XCTUnwrap(previewLayer.continueDrag(to: CGPoint(x: 180, y: 24)))
        view.applyChartRange(previewEl, updated)
        view.updateNow()
        previewLayer.endDrag()

        XCTAssertGreaterThan(chartLayer.effectiveRange.lowerBound, 0.3)
        XCTAssertEqual(previewLayer.miniRedraws, initialMiniRedraws)
        XCTAssertEqual(view.layoutEngine.measureCount, initialMeasures)

        let reset = try XCTUnwrap(previewLayer.beginDrag(at: CGPoint(x: 200, y: 24), clickCount: 2))
        XCTAssertEqual(reset, 0.0...1.0)
    }

    func testGroupedBarPreviewFitsTheVisibleStack() throws {
        let sample = sampleData()
        let view = try mount("""
        state x = []
        state series = []
        VStack {
            ChartPreview(type: .bars, series: series, x: x).id("grouped")
            ChartPreview(type: .stackedBars, series: series, x: x).id("stacked")
        }
        """, state: ["x": sample.x, "series": sample.series])
        let grouped = try XCTUnwrap(view.element(id: "grouped")?.renderObject as? ChartPreviewLayer)
        let stacked = try XCTUnwrap(view.element(id: "stacked")?.renderObject as? ChartPreviewLayer)
        func pixels(_ preview: ChartPreviewLayer) throws -> Data {
            let plot = try XCTUnwrap(preview.sublayers?.first?.sublayers?.first)
            let image = try XCTUnwrap(plot.contents as! CGImage?)
            return try XCTUnwrap(image.dataProvider?.data as Data?)
        }
        let all = try pixels(grouped)
        XCTAssertEqual(all, try pixels(stacked))
        grouped.applyInteractiveVisible(["y0", "y2"])
        stacked.applyInteractiveVisible(["y0", "y2"])
        let filtered = try pixels(grouped)
        XCTAssertNotEqual(filtered, all)
        XCTAssertEqual(filtered, try pixels(stacked))
    }

    func testChartAndPreviewShareNormalizedSamples() throws {
        let sample = sampleData()
        let view = try mount("""
        state x = []
        state series = []
        state previewSeries = []
        VStack {
            Chart(series: series, x: x, animated: false).id("chart")
            ChartPreview(series: previewSeries, x: x).id("preview")
        }
        """, state: ["x": sample.x, "series": sample.series, "previewSeries": sample.series])
        let chart = try XCTUnwrap(view.element(id: "chart")?.renderObject as? ChartLayer)
        let preview = try XCTUnwrap(view.element(id: "preview")?.renderObject as? ChartPreviewLayer)
        chart.data.x.withUnsafeBufferPointer { chartX in
            preview.data.x.withUnsafeBufferPointer { previewX in
                XCTAssertEqual(chartX.baseAddress, previewX.baseAddress)
            }
        }
        chart.data.series[0].values.withUnsafeBufferPointer { chartSamples in
            preview.data.series[0].values.withUnsafeBufferPointer { previewSamples in
                XCTAssertEqual(chartSamples.baseAddress, previewSamples.baseAddress)
            }
        }
        view.runtime.set("previewSeries", sampleData(count: 5).series)
        view.updateNow()
        XCTAssertNotEqual(chart.data.series, preview.data.series)
    }

    func testHeaderRasterizesTheLatestTitleOnFirstLayout() throws {
        let sample = sampleData()
        let view = try mount("""
        state x = []
        state series = []
        state title = "Original"
        Chart(series: series, x: x, title: title, animated: false).id("chart")
        """, state: ["x": sample.x, "series": sample.series])
        let chart = try XCTUnwrap(view.element(id: "chart")?.renderObject as? ChartLayer)
        let header = try XCTUnwrap(chart.sublayers?.last)
        XCTAssertTrue(header.sublayers?.isEmpty != false)
        view.runtime.set("title", .string("Latest title"))
        view.updateNow()

        header.layoutIfNeeded()
        let title = try XCTUnwrap(header.sublayers?.first)
        let expected = try XCTUnwrap(ChartTextCache.label("Latest title", size: 14, weight: .bold, color: chart.palette.text,
                                                          scale: max(1, chart.contentsScale), space: chart.rasterSpace))
        XCTAssertEqual(title.bounds.size, expected.size)
        XCTAssertTrue((title.contents as AnyObject) === expected.image)
    }

    func testPreviewRangeHandlePreservesGrabOffset() throws {
        let sample = sampleData()
        let source = """
        state x = []
        state series = []
        ChartPreview(series: series, x: x, range: [0.2, 0.8]).id("preview")
        """
        let view = try mount(source, state: ["x": sample.x, "series": sample.series])
        let layer = try XCTUnwrap(view.element(id: "preview")?.renderObject as? ChartPreviewLayer)
        let availableWidth = layer.bounds.width - 32
        let rightEdge = 16 + 0.8 * availableWidth
        let grabPoint = CGPoint(x: rightEdge + 10, y: 24)
        XCTAssertNil(layer.beginDrag(at: grabPoint, clickCount: 1))
        XCTAssertNil(layer.continueDrag(to: grabPoint))

        let moved = try XCTUnwrap(layer.continueDrag(to: CGPoint(x: grabPoint.x - availableWidth * 0.1, y: 24)))
        XCTAssertEqual(moved.lowerBound, 0.2, accuracy: 1e-9)
        XCTAssertEqual(moved.upperBound, 0.7, accuracy: 1e-9)
        layer.endDrag()
        XCTAssertNil(layer.continueDrag(to: grabPoint))
    }

    func testPreviewNarrowRangeCanBePannedByItsMiddle() throws {
        let sample = sampleData()
        let view = try mount("""
        state x = []
        state series = []
        ChartPreview(series: series, x: x, range: [0.4, 0.45]).id("preview")
        """, state: ["x": sample.x, "series": sample.series])
        let layer = try XCTUnwrap(view.element(id: "preview")?.renderObject as? ChartPreviewLayer)
        let availableWidth = layer.bounds.width - 32
        let middle = CGPoint(x: 16 + 0.425 * availableWidth, y: 24)
        XCTAssertNil(layer.beginDrag(at: middle, clickCount: 1))
        let moved = try XCTUnwrap(layer.continueDrag(to: CGPoint(x: middle.x + availableWidth * 0.2, y: 24)))
        XCTAssertEqual(moved.lowerBound, 0.6, accuracy: 1e-9)
        XCTAssertEqual(moved.upperBound, 0.65, accuracy: 1e-9)
    }

    func testDragKeepsPreviousPlotAndPresentsLatestBoundRange() throws {
        let sample = sampleData(count: 10_001)
        let view = try mount("""
        state x = []
        state series = []
        state range = [0.0, 1.0]
        VStack(spacing: 0) {
            Chart(type: .line, series: series, x: x, range: $range, zoomable: true, animated: false).id("chart")
            ChartPreview(type: .line, series: series, x: x, range: $range).id("preview")
        }
        """, state: ["x": sample.x, "series": sample.series])
        let chart = try XCTUnwrap(view.element(id: "chart")?.renderObject as? ChartLayer)
        let preview = try XCTUnwrap(view.element(id: "preview"))
        let previewLayer = try XCTUnwrap(preview.renderObject as? ChartPreviewLayer)
        let prior = chart.plotRedraws
        let miniRedraws = previewLayer.miniRedraws
        let measures = view.layoutEngine.measureCount

        for upper in [0.9, 0.8, 0.6] {
            previewLayer.setInteractiveRange(0...upper)
            view.applyChartRange(preview, 0...upper, dragging: true)
        }
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "range")?.asList?.last?.asDouble, 0.6)
        XCTAssertEqual(chart.plotRedraws, prior)
        XCTAssertEqual(view.layoutEngine.measureCount, measures)
        XCTAssertEqual(previewLayer.miniRedraws, miniRedraws)
        let plot = chart.plotRect()
        let middle = CGPoint(x: plot.midX, y: plot.midY)
        guard case let .zoom(_, before) = chart.click(at: middle) else { return XCTFail("Expected a visible point") }
        XCTAssertEqual(before, 5_000)
        chart.hover(at: nil)

        let deadline = Date().addingTimeInterval(2)
        while chart.plotRedraws < prior + 2 && Date() < deadline {
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        XCTAssertEqual(chart.plotRedraws, prior + 2)
        XCTAssertEqual(chart.effectiveRange, 0...0.6)
        guard case let .zoom(_, after) = chart.click(at: middle) else { return XCTFail("Expected a visible point") }
        XCTAssertEqual(after, 3_000)
    }

    func testHitDuringAPreviewDragUsesTheRangeOfThePlotOnScreen() throws {
        let sample = sampleData(count: 101)
        for type in ["step", "bars", "stackedBars"] {
            let view = try mount("""
            state x = []
            state series = []
            Chart(type: .\(type), series: series, x: x, dualAxis: \(type == "step"), zoomable: true, animated: false).id("chart")
            """, state: ["x": sample.x, "series": sample.series])
            let chart = try XCTUnwrap(view.element(id: "chart")?.renderObject as? ChartLayer)
            let plot = chart.plotRect()
            chart.applyInteractiveRange(0...0.6, dragging: true)
            let middle = CGPoint(x: plot.midX, y: plot.midY)
            guard case let .zoom(_, index) = chart.click(at: middle) else { return XCTFail("Expected a visible point in \(type)") }
            XCTAssertEqual(index, type == "step" ? 50 : 29, type)
        }
    }

    func testLegendPressCannotToggleAReplacementSeries() throws {
        let sample = sampleData()
        let view = try mount("""
        state series = []
        state visible = ["y0", "y1", "y2"]
        ChartLegend(series: series, visible: $visible).id("legend")
        """, state: ["series": sample.series])
        let element = try XCTUnwrap(view.element(id: "legend"))
        let layer = try XCTUnwrap(element.renderObject as? ChartLegendLayer)
        let chip = try XCTUnwrap(layer.chipFrames.first)
        let point = view.convert(view.content.convert(CGPoint(x: chip.minX + 10, y: chip.midY), from: layer), to: nil)
        func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let before = view.runtime.value(of: "visible")
        view.mouseDown(with: try mouse(.leftMouseDown))
        view.runtime.set("series", .list(Array(try XCTUnwrap(sample.series.asList).reversed())))
        view.updateNow()
        view.mouseUp(with: try mouse(.leftMouseUp))
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "visible"), before)
        view.mouseDown(with: try mouse(.leftMouseDown))
        view.mouseUp(with: try mouse(.leftMouseUp))
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "visible"), .list([.string("y1"), .string("y0")]))
    }

    func testLegendToggleSoloAndLastSeriesGuard() throws {
        let sample = sampleData()
        let source = """
        state x = []
        state series = []
        state v = ["y0", "y1", "y2"]
        VStack(spacing: 0) {
            Chart(type: .stackedBars, series: series, x: x, visible: $v, animated: false).id("chart")
            ChartLegend(series: series, visible: $v).id("legend")
        }
        """
        let view = try mount(source, state: ["x": sample.x, "series": sample.series])
        let legendEl = try XCTUnwrap(view.element(id: "legend"))
        let legendLayer = try XCTUnwrap(legendEl.renderObject as? ChartLegendLayer)

        let afterHide = try XCTUnwrap(legendLayer.toggle(index: 1))
        XCTAssertEqual(afterHide, ["y0", "y2"])
        view.applyChartVisible(legendEl, afterHide)
        view.updateNow()

        let soloed = try XCTUnwrap(legendLayer.solo(index: 0))
        XCTAssertEqual(soloed, ["y0"])
        view.applyChartVisible(legendEl, soloed)
        view.updateNow()

        XCTAssertNil(legendLayer.toggle(index: 0))

        let restored = try XCTUnwrap(legendLayer.solo(index: 0))
        XCTAssertEqual(restored, ["y0", "y1", "y2"])
    }

    func testPercentBuiltInPieZoomAndExternalZoomCallbacks() throws {
        let sample = sampleData()
        let percentSource = """
        state x = []
        state series = []
        state selection = [0.2, 0.9]
        VStack(spacing: 0) {
            Chart(type: .percent, series: series, x: x, range: $selection, zoomToPie: true, animated: false).id("chart")
            ChartPreview(type: .percent, series: series, x: x, range: $selection).id("preview")
        }
        """
        let view = try mount(percentSource, state: ["x": sample.x, "series": sample.series])
        let chartLayer = try XCTUnwrap(view.element(id: "chart")?.renderObject as? ChartLayer)
        let previewElement = try XCTUnwrap(view.element(id: "preview"))
        let preview = try XCTUnwrap(previewElement.renderObject as? ChartPreviewLayer)
        XCTAssertEqual(chartLayer.effectiveType, .percent)
        XCTAssertEqual(chartLayer.click(at: CGPoint(x: 220, y: 120)), .internalHandled)
        XCTAssertEqual(chartLayer.effectiveType, .pie)
        XCTAssertTrue(chartLayer.isEffectivelyZoomed)
        XCTAssertTrue(preview.isPieZoomed)
        XCTAssertEqual(preview.range.upperBound - preview.range.lowerBound, 1.0 / 7.0, accuracy: 1e-12)
        let nextPage = try XCTUnwrap(preview.selectAdjacentPage(1))
        view.applyChartRange(previewElement, nextPage)
        view.updateNow()
        XCTAssertEqual(chartLayer.effectiveRange, nextPage)
        XCTAssertEqual(view.runtime.value(of: "selection"), [0.2, 0.9])
        XCTAssertEqual(chartLayer.click(at: CGPoint(x: 40, y: 20)), .internalHandled)
        XCTAssertEqual(chartLayer.effectiveType, .percent)
        XCTAssertFalse(chartLayer.isEffectivelyZoomed)
        XCTAssertFalse(preview.isPieZoomed)
        XCTAssertEqual(chartLayer.effectiveRange, 0.2...0.9)
        XCTAssertEqual(preview.range, 0.2...0.9)

        let stepSource = """
        state x = []
        state series = []
        state zoomedX = 0.0
        state zoomedOut = false
        Chart(type: .step, series: series, x: x, zoomable: true, animated: false).id("chart")
            .onZoom { zoomedX = x }
            .onZoomOut { zoomedOut = true }
        """
        let stepView = try mount(stepSource, state: ["x": sample.x, "series": sample.series])
        let stepEl = try XCTUnwrap(stepView.element(id: "chart"))
        let stepLayer = try XCTUnwrap(stepEl.renderObject as? ChartLayer)
        let action = stepLayer.click(at: CGPoint(x: 200, y: 120))
        if case let .zoom(zx, idx) = action {
            stepView.runtime.performChartZoom(stepEl, x: zx, index: idx)
            stepView.updateNow()
            XCTAssertGreaterThan(stepView.runtime.value(of: "zoomedX")?.asDouble ?? 0, 1_700_000_000)
        } else {
            XCTFail("Expected .zoom action")
        }
    }

    func testSameSizeChartReplacementInvalidatesGeometry() throws {
        let sample = sampleData()
        let view = try mount("""
        state series = []
        state x = []
        VStack(spacing: 0) {
            Chart(type: .percent, series: series, x: x, animated: false).id("chart")
            ChartPreview(type: .percent, series: series, x: x).id("preview")
        }
        """, state: ["series": sample.series, "x": sample.x])
        let chart = try XCTUnwrap(view.element(id: "chart")?.renderObject as? ChartLayer)
        let preview = try XCTUnwrap(view.element(id: "preview")?.renderObject as? ChartPreviewLayer)
        let prior = (chart.plotRedraws, chart.axesRedraws, preview.miniRedraws)
        var first = try XCTUnwrap(sample.series.asList)
        guard case var .record(series) = first[0], let values = series["values"]?.asList else {
            return XCTFail("Expected the first series")
        }
        series["values"] = .list(Array(values.reversed()))
        first[0] = .record(series)
        view.runtime.set("series", .list(first))
        view.updateNow()
        XCTAssertGreaterThan(chart.plotRedraws, prior.0)
        XCTAssertGreaterThan(chart.axesRedraws, prior.1)
        XCTAssertGreaterThan(preview.miniRedraws, prior.2)
    }

    func testRangeSelectionRestoresDraggedOverviewAfterDetail() {
        var selection = ChartRangeSelection()
        selection.configure(0.2...1, zoomed: false, changedData: true)
        selection.select(0.4...0.8)
        selection.configure(0...1, zoomed: true, changedData: true)
        XCTAssertEqual(selection.range, 0...1)
        selection.select(0.3...0.8)
        selection.configure(0.2...1, zoomed: false, changedData: true)
        XCTAssertEqual(selection.range, 0.4...0.8)
    }

    func testSkeletonErrorAndCurrencyStatesRenderAndSizeCorrectly() throws {
        let source = """
        state loading = true
        state err = ""
        state x = [1704067200, 1704153600, 1704240000]
        state s = [["id": "y0", "name": "TON", "color": "#3497ED", "values": [1000000000, 2500000000, 1800000000]]]
        VStack(spacing: 0) {
            Chart(type: .stackedBars, series: s, x: x, currency: "TON", rate: 5.5, loading: loading, skeletonSeries: 3, error: err, animated: false).id("chart")
        }
        """
        let view = try mount(source, state: [:])
        let el = try XCTUnwrap(view.element(id: "chart"))
        XCTAssertGreaterThan(el.frame.height, 308)

        view.runtime.set("loading", .bool(false))
        view.runtime.set("err", .string("Unavailable"))
        view.updateNow()
        XCTAssertEqual(el.frame.height, 338)

        view.runtime.set("err", .string(""))
        view.updateNow()
        XCTAssertEqual(el.frame.height, 250)
    }

    func testSkeletonLegendStaysInsideTheCard() throws {
        for width in stride(from: CGFloat(280), through: 420, by: 2) {
            let view = try mount("""
            VStack(spacing: 0) {
                Chart(type: .line, series: [], x: [], loading: true, skeletonSeries: 3, animated: false).id("chart")
            }
            """, state: [:], size: NSSize(width: width, height: 420))
            let chart = try XCTUnwrap(view.element(id: "chart"))
            let layer = try XCTUnwrap(chart.renderObject as? CALayer)
            let skeleton = try XCTUnwrap(layer.sublayers?.compactMap { $0 as? ChartSkeletonLayer }.first)
            let mask = try XCTUnwrap(skeleton.sublayers?.first?.mask as? CAShapeLayer)
            let bottom = try XCTUnwrap(mask.path).boundingBoxOfPath.maxY
            XCTAssertLessThanOrEqual(bottom, chart.frame.height, "width \(width)")
        }
    }

    func testSkeletonShimmersAgainWhenAChartReloads() throws {
        try XCTSkipIf(ChartLayer.reduceMotion(), "Reduce Motion turns the shimmer off")
        let view = try mount("""
        state loading = true
        state x = []
        state series = []
        Chart(type: .line, series: series, x: x, loading: loading, animated: true).id("chart")
        """, state: [:])
        let layer = try XCTUnwrap(view.element(id: "chart")?.renderObject as? ChartLayer)
        let skeleton = try XCTUnwrap(layer.sublayers?.compactMap { $0 as? ChartSkeletonLayer }.first)
        let shimmer = try XCTUnwrap(skeleton.sublayers?.first)
        XCTAssertNotNil(shimmer.animation(forKey: "chartShimmer"))
        view.runtime.set("loading", .bool(false))
        view.updateNow()
        XCTAssertNil(shimmer.animation(forKey: "chartShimmer"))
        view.runtime.set("loading", .bool(true))
        view.updateNow()
        XCTAssertNotNil(shimmer.animation(forKey: "chartShimmer"))
    }

    func testAnimationSettlesAndStopsFrameClock() throws {
        let sample = sampleData()
        let source = """
        state x = []
        state series = []
        state v = ["y0", "y1", "y2"]
        Chart(type: .line, series: series, x: x, visible: $v, animated: true).id("chart")
        """
        let view = try mount(source, state: ["x": sample.x, "series": sample.series])
        let layer = try XCTUnwrap(view.element(id: "chart")?.renderObject as? ChartLayer)
        XCTAssertFalse(layer.isAnimating)
        view.runtime.set("v", .list([.string("y0")]))
        view.updateNow()
        var now = CACurrentMediaTime()
        for _ in 0..<40 {
            now += 0.03
            layer.stepAnimation(now: now)
        }
        XCTAssertFalse(layer.isAnimating)
    }
}
