import CoreGraphics
import Foundation
import LoomCore

struct ChartPlotInput {
    let data: ChartData
    let type: ChartType
    let size: CGSize
    let scale: CGFloat
    let range: ClosedRange<Double>
    let left: ClosedRange<Double>
    let right: ClosedRange<Double>?
    let weights: [Double]
    var hoveredIndex: Int? = nil
    var preview = false
}

struct ChartPlotPath {
    let seriesIndex: Int
    let path: CGPath
    var stroke = false
    var underlay: CGPath? = nil
    var highlight: CGPath? = nil
}

final class ChartPlotGeometry {
    private static let maximumOutlinedSamples = 128

    private struct BarKey: Equatable {
        let data: ChartData
        let type: ChartType
        let size: CGSize
        let columns: Int
        let range: ClosedRange<Double>
        let left: ClosedRange<Double>
        let weights: [Double]
    }

    private struct BarPosition {
        let index: Int
        let x: Double
        let width: Double
    }

    private struct BarPlot {
        let key: BarKey
        let paths: [ChartPlotPath]
        let positions: [BarPosition]
        let active: [Int]
    }

    private var points: [CGPoint] = []
    private var sampleIndices: [Int] = []
    private var columnRuns: [Range<Int>] = []
    private var bars: [[CGRect]] = []
    private var barPlot: BarPlot?

    func makePaths(_ input: ChartPlotInput) -> [ChartPlotPath] {
        let size = input.size
        var paths: [ChartPlotPath] = []
        if input.type != .bars && input.type != .stackedBars {
            barPlot = nil
            paths.reserveCapacity(input.data.series.count)
        }
        let data = input.data
        let leading = input.type.usesTrailingBuckets ? data.stepInterval : 0
        let xStart = data.xMin - leading
        let span = max(1e-9, data.xMax - xStart)
        let lo = xStart + input.range.lowerBound * span
        let hi = xStart + input.range.upperBound * span
        let xScale = size.width / max(1e-9, hi - lo)
        let window = ChartMath.visibleIndexWindow(x: data.x, range: input.range, leadingInterval: leading)
        let columns = max(1, Int(ceil(size.width * input.scale)))

        func mapX(_ x: Double) -> CGFloat { (x - lo) * xScale }
        func mapY(_ y: Double, _ range: ClosedRange<Double>) -> CGFloat {
            size.height - (y - range.lowerBound) * (size.height / max(1e-9, range.upperBound - range.lowerBound))
        }

        switch input.type {
        case .line, .area, .step:
            let step = input.type == .step
            let stroke = input.preview || window.count > min(columns, Self.maximumOutlinedSamples)
            let sharedColumns = data.series.count > 1 && window.count > columns
                && input.weights.lazy.filter { $0 > 0.005 }.dropFirst().first != nil
            if sharedColumns {
                ChartMath.pixelColumnRuns(x: data.x, window: window, lowerX: lo, upperX: hi, columns: columns, into: &columnRuns)
            }
            for (index, series) in data.series.enumerated() where input.weights[index] > 0.005 {
                let range = index == 1 ? input.right ?? input.left : input.left
                if sharedColumns, !columnRuns.isEmpty, series.values.count >= window.upperBound {
                    ChartMath.pixelColumnSamples(y: series.values, runs: columnRuns, into: &sampleIndices)
                } else {
                    ChartMath.pixelColumnSamples(x: data.x, y: series.values, window: window, lowerX: lo, upperX: hi, columns: columns, into: &sampleIndices)
                }
                points.removeAll(keepingCapacity: true)
                var previous = sampleIndices.first.map { data.x[$0] - data.stepInterval } ?? 0
                for sample in sampleIndices {
                    let x = data.x[sample]
                    let y = mapY(series.values[sample], range)
                    if step { points.append(CGPoint(x: mapX(previous), y: y)) }
                    points.append(CGPoint(x: mapX(x), y: y))
                    previous = x
                }
                guard let first = points.first, let last = points.last, points.count > 1 else { continue }
                let line = CGMutablePath()
                line.addLines(between: points)
                let path = stroke ? line : line.copy(strokingWithWidth: 2, lineCap: step ? .butt : .round,
                                                      lineJoin: step ? .miter : .round, miterLimit: 10)
                var underlay: CGPath?
                if input.type == .area && !input.preview, let fill = line.mutableCopy() {
                    fill.addLine(to: CGPoint(x: last.x, y: size.height))
                    fill.addLine(to: CGPoint(x: first.x, y: size.height))
                    fill.closeSubpath()
                    underlay = fill
                }
                paths.append(ChartPlotPath(seriesIndex: index, path: path, stroke: stroke, underlay: underlay))
            }

        case .stackedArea, .percent:
            let normalized = input.type == .percent
            let (xs, bands) = ChartMath.decimateStacked(x: data.x, series: data.series, weights: input.weights, window: window, maxBuckets: columns, normalized: normalized)
            let range = normalized ? 0.0...100.0 : input.left
            if xs.count >= 2 {
                for index in bands.indices where input.weights[index] > 0.005 {
                    points.removeAll(keepingCapacity: true)
                    for col in xs.indices {
                        points.append(CGPoint(x: mapX(xs[col]), y: mapY(bands[index][col], range)))
                    }
                    for col in xs.indices.reversed() {
                        points.append(CGPoint(x: mapX(xs[col]), y: mapY(index > 0 ? bands[index - 1][col] : 0, range)))
                    }
                    let path = CGMutablePath()
                    path.addLines(between: points)
                    path.closeSubpath()
                    paths.append(ChartPlotPath(seriesIndex: index, path: path))
                }
            }

        case .bars, .stackedBars:
            return makeBarPaths(input, window: window, columns: columns, mapX: mapX, mapY: mapY)

        case .pie:
            break
        }
        return paths
    }

    private func makeBarPaths(
        _ input: ChartPlotInput, window: Range<Int>, columns: Int,
        mapX: (Double) -> CGFloat, mapY: (Double, ClosedRange<Double>) -> CGFloat
    ) -> [ChartPlotPath] {
        let data = input.data
        let key = BarKey(data: data, type: input.type, size: input.size, columns: columns, range: input.range,
                         left: input.left, weights: input.weights)
        let plot: BarPlot
        if !input.preview, let barPlot, barPlot.key == key {
            plot = barPlot
        } else {
            plot = buildBarPlot(input, key: key, window: window, mapX: mapX, mapY: mapY)
            if !input.preview { barPlot = plot }
        }
        var paths = plot.paths
        guard let index = input.hoveredIndex, let position = Self.barPosition(at: index, in: plot.positions) else { return paths }
        addBarRects(input, x: position.x, width: position.width, active: plot.active, mapX: mapX, mapY: mapY,
                    value: { max(0, data.series[$0].values[index]) * input.weights[$0] }) { slot, _, rect in
            paths[slot].highlight = CGPath(rect: rect, transform: nil)
        }
        return paths
    }

    private func buildBarPlot(
        _ input: ChartPlotInput, key: BarKey, window: Range<Int>,
        mapX: (Double) -> CGFloat, mapY: (Double, ClosedRange<Double>) -> CGFloat
    ) -> BarPlot {
        let data = input.data
        let buckets = ChartMath.decimateBars(x: data.x, series: data.series, weights: input.weights, window: window, maxBuckets: key.columns, stepInterval: data.stepInterval)
        let active = data.series.indices.filter { input.weights[$0] > 0.005 }
        while bars.count < data.series.count { bars.append([]) }
        for index in active { bars[index].removeAll(keepingCapacity: true) }
        for bucket in buckets {
            addBarRects(input, x: bucket.x, width: bucket.width, active: active, mapX: mapX, mapY: mapY,
                        value: { bucket.values[$0] }) { _, index, rect in
                bars[index].append(rect)
            }
        }
        let paths = active.map { index in
            let path = CGMutablePath()
            path.addRects(bars[index])
            return ChartPlotPath(seriesIndex: index, path: path)
        }
        let positions = !input.preview || input.hoveredIndex != nil
            ? buckets.map { BarPosition(index: $0.index, x: $0.x, width: $0.width) } : []
        return BarPlot(key: key, paths: paths, positions: positions, active: active)
    }

    private func addBarRects(
        _ input: ChartPlotInput, x: Double, width: Double, active: [Int],
        mapX: (Double) -> CGFloat, mapY: (Double, ClosedRange<Double>) -> CGFloat,
        value: (Int) -> Double, append: (Int, Int, CGRect) -> Void
    ) {
        let left = mapX(x - width)
        let width = max(1, mapX(x) - left)
        let gap: CGFloat = width > 4 ? 1 : 0
        let barWidth = max(1, (width - gap * CGFloat(active.count + 1)) / CGFloat(max(1, active.count)))
        let stacked = input.type == .stackedBars
        var sum = 0.0
        for (slot, index) in active.enumerated() {
            let value = value(index)
            guard value > 0 else { continue }
            let rect: CGRect
            if stacked {
                let bottom = mapY(sum, input.left)
                sum += value
                let top = mapY(sum, input.left)
                rect = CGRect(x: left, y: top, width: width + (input.preview ? 0.3 : 0.35), height: max(0.5, bottom - top))
            } else {
                let top = mapY(value, input.left)
                let x = left + gap + CGFloat(slot) * (barWidth + gap)
                rect = CGRect(x: x, y: top, width: barWidth, height: max(0.5, input.size.height - top))
            }
            append(slot, index, rect)
        }
    }

    private static func barPosition(at index: Int, in positions: [BarPosition]) -> BarPosition? {
        var lower = 0
        var upper = positions.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            let position = positions[middle]
            if position.index == index { return position }
            if position.index < index { lower = middle + 1 }
            else { upper = middle }
        }
        return nil
    }

    func preview(_ input: ChartPlotInput, colors: [CGColor], space: CGColorSpace) -> CGImage? {
        let width = input.size.width * input.scale
        let height = input.size.height * input.scale
        guard width > 0, height > 0, width <= 16_384, height <= 16_384,
              let bitmap = LoomBitmap(width: Int(ceil(width)), height: Int(ceil(height)), space: space) else { return nil }
        let ctx = bitmap.context
        ctx.translateBy(x: 0, y: height)
        ctx.scaleBy(x: input.scale, y: -input.scale)
        let step = input.type == .step
        ctx.setLineWidth(step ? 2 : 1)
        ctx.setLineJoin(step ? .miter : .round)
        for part in makePaths(input) {
            ctx.addPath(part.path)
            if part.stroke {
                ctx.setStrokeColor(colors[part.seriesIndex])
                ctx.strokePath()
            } else {
                ctx.setFillColor(colors[part.seriesIndex])
                ctx.fillPath()
            }
        }
        return bitmap.makeImage()
    }
}
