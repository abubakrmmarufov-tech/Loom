import LoomGeometry
import Foundation
import LoomCompiler
import LoomCore
import XCTest

final class ChartMathTests: XCTestCase {
    func testScaleLabelsSuppressNegativeZeroAfterRounding() {
        for value in [-0.0000001, -0.001, -0.0049] {
            XCTAssertEqual(ChartMath.formatScaleNumber(value), "0")
        }
        XCTAssertEqual(ChartMath.formatScaleNumber(-0.006), "-0.01")
        XCTAssertEqual(ChartMath.formatScaleNumber(0.006), "0.01")
    }

    func testScaleLabelsMoveToTheNextUnitWhenRoundingReachesAThousand() {
        XCTAssertEqual(ChartMath.formatScaleNumber(999.96), "1K")
        XCTAssertEqual(ChartMath.formatScaleNumber(999_960), "1M")
        XCTAssertEqual(ChartMath.formatScaleNumber(-999_960), "-1M")
        XCTAssertEqual(ChartMath.formatScaleNumber(999_960_000), "1B")
        XCTAssertEqual(ChartMath.formatScaleNumber(999_900), "999.9K")
    }

    private final class FixedMeasurer: TextMeasurer {
        func measureText(_ element: Element, maxWidth: CGFloat) -> CGSize { CGSize(width: 40, height: 16) }
        func imageSize(_ element: Element) -> CGSize { CGSize(width: 16, height: 16) }
    }

    func testChartKeepsMisorderedSamplesAlignedAndFormatsExtremeCoordinates() {
        let data = ChartData.parse(x: [3, 1, 2], series: [["values": [30, 10, 20]]])
        XCTAssertEqual(data.x, [1, 2, 3])
        XCTAssertEqual(data.series.first?.values, [10, 20, 30])
        XCTAssertFalse(ChartMath.formatXLabel(Double.greatestFiniteMagnitude, format: .day).isEmpty)
        XCTAssertFalse(ChartMath.formatDetailDate(Double.infinity).isEmpty)
    }

    func testChartAlignsVariableLengthSeriesBeforeSummarizing() {
        let data = ChartData.parse(x: [4, 2, 2, 3], series: [
            ["id": "long", "values": [.int(40), .int(21), .int(22), .int(30), .int(999)]],
            ["title": "Short", "values": [.string("4.5"), .bool(true)]],
            .null,
            ["name": "Absent"]
        ])
        XCTAssertEqual(data.x, [2, 2, 3, 4])
        XCTAssertEqual(data.series.map(\.id), ["long", "y1", "y3"])
        XCTAssertEqual(data.series.map(\.name), ["long", "Short", "Absent"])
        XCTAssertEqual(data.series.map(\.values), [[21, 22, 30, 40], [1, 0, 0, 4.5], [0, 0, 0, 0]])
        XCTAssertFalse(data.isSyntheticX)

        let axis = Value.list((0..<300).reversed().map(Value.int))
        let values = Value.list((0..<295).map { .double(Double($0) * 2) })
        let reordered = ChartData.parse(x: axis, series: [["values": values]])
        let series = reordered.series[0]
        XCTAssertEqual(Array(series.values.prefix(6)), [0, 0, 0, 0, 0, 588])
        XCTAssertEqual(series.blockMins[0], 0)
        XCTAssertEqual(series.blockMaxs[0], 588)
        XCTAssertEqual(series.minMax(in: 25..<295)?.max, 548)
    }

    func testChartSynthesizesTheAxisAndKeepsMetadataOnlyMode() {
        let series: Value = [["values": [.double(.infinity), .double(.nan), .double(1e101), .int(-3)]],
                             ["color": "#ABCDEF", "values": [2]]]
        let data = ChartData.parse(x: [], series: series)
        XCTAssertEqual(data.x, [0, 1, 2, 3])
        XCTAssertEqual(data.series.map(\.values), [[0, 0, 1e100, -3], [2, 0, 0, 0]])
        XCTAssertTrue(data.isSyntheticX)
        XCTAssertFalse(ChartData.parse(x: [], series: []).isSyntheticX)

        let metadata = ChartData.parse(x: [99], series: series, includeValues: false)
        XCTAssertTrue(metadata.x.isEmpty)
        XCTAssertTrue(metadata.isSyntheticX)
        XCTAssertEqual(metadata.series.map(\.values), [[], []])
        XCTAssertEqual(metadata.series[1].color, ColorRef(string: "#ABCDEF"))
    }

    func testPieWindowPreservesFractionalTotalsAcrossInactiveBlocks() {
        let x = (0...1024).map { Double($0) }
        var a = [Double](repeating: -1, count: x.count)
        a[126] = 77
        a[127] = 0.1
        a[512] = 0.2
        a[897] = 0.3
        a[898] = 77
        let b = [Double](repeating: 1, count: x.count)
        let series = [a, b].map { ChartSeries(id: "", name: "", color: nil, darkColor: nil, values: $0) }
        let data = ChartData(x: x, series: series)
        let range = (127.0 / 1024)...(897.0 / 1024)
        let slices = ChartMath.pieSlices(data: data, visible: [], weights: [0.5, 1], range: range)
        XCTAssertEqual(slices.map(\.sum), [(0.1 + 0.2 + 0.3) * 0.5, 771])
        XCTAssertEqual(ChartMath.pieSlices(data: data, visible: [true, false], range: range, selectedIndex: 512).first?.sum, 0.2)
        XCTAssertTrue(ChartMath.pieSlices(data: data, visible: [true, false], range: range, selectedIndex: 513).isEmpty)
    }

    func testPiePagingSelectsOneSampleAndClampsTheSevenDayWindow() {
        XCTAssertEqual(ChartMath.pieZoomWindow(around: 0, count: 30), 0..<7)
        XCTAssertEqual(ChartMath.pieZoomWindow(around: 12, count: 30), 9..<16)
        XCTAssertEqual(ChartMath.pieZoomWindow(around: 29, count: 30), 23..<30)
        XCTAssertEqual(ChartMath.pieZoomWindow(around: 2, count: 4), 0..<4)
        for index in 0..<7 {
            let page = ChartMath.pagedRange(index: index, count: 7)
            XCTAssertEqual(page.upperBound - page.lowerBound, 1.0 / 7.0, accuracy: 1e-12)
            XCTAssertEqual(ChartMath.pagedIndex(center: (page.lowerBound + page.upperBound) / 2, count: 7), index)
        }
        let chart = ChartData.parse(x: [1, 2, 3], series: [["values": [1, 2, 3]], ["values": [10, 20, 30]]])
        XCTAssertEqual(ChartMath.pieSlices(data: chart, visible: [true, true], range: 0...1, selectedIndex: 1).map(\.sum), [2, 20])
    }

    func testBlockMinMaxMatchesBruteForceOnTenThousandPoints() {
        let count = 10_000
        var values: [Double] = []
        values.reserveCapacity(count)
        for i in 0..<count {
            values.append(sin(Double(i) * 0.037) * 500 + Double(i % 97) * 3.5)
        }
        let series = ChartSeries(id: "y0", name: "Growth", color: ColorRef(string: "#34C759"), darkColor: nil, values: values)
        XCTAssertFalse(series.blockMins.isEmpty)
        XCTAssertEqual(series.blockMins.count, (count + ChartSeries.blockSize - 1) / ChartSeries.blockSize)

        let windows: [Range<Int>] = [0..<count, 13..<9876, 64..<128, 63..<257, 4000..<4200, 9950..<10000]
        for w in windows {
            let fast = series.minMax(in: w)
            var bruteMin = Double.infinity
            var bruteMax = -Double.infinity
            for i in w {
                bruteMin = min(bruteMin, values[i])
                bruteMax = max(bruteMax, values[i])
            }
            XCTAssertEqual(fast?.min ?? .nan, bruteMin, accuracy: 1e-12)
            XCTAssertEqual(fast?.max ?? .nan, bruteMax, accuracy: 1e-12)
        }
    }

    func testPixelColumnSamplerKeepsExtremaAndBoundaryPointsInOrder() {
        let x = [-2.0, 0, 0.1, 0.2, 0.9, 1, 1.1, 1.9, 2, 4]
        let y = [3.0, 0, 30, -20, 10, 50, -40, 15, 10, 5]
        var samples = [99]
        ChartMath.pixelColumnSamples(x: x, y: y, window: x.indices, lowerX: 0, upperX: 2, columns: 2, into: &samples)
        XCTAssertEqual(samples, [0, 2, 3, 5, 6, 8, 9])
        ChartMath.pixelColumnSamples(x: x, y: y, window: 2..<5, lowerX: 0, upperX: 2, columns: 8, into: &samples)
        XCTAssertEqual(samples, [2, 3, 4])
    }

    func testLineDecimationClipsUnequalArraysWithExtremeBucketCounts() {
        let points = ChartMath.decimateLine(x: [0, 1, 2], y: [3, 4], window: Int.min..<Int.max, maxBuckets: Int.max)
        XCTAssertEqual(points.map(\.x), [0, 1])
        XCTAssertEqual(points.map(\.y), [3, 4])
    }

    func testLineDecimationPreservesExtremaAndBoundsPointCount() {
        let count = 20_000
        var xs: [Double] = []
        var ys: [Double] = []
        xs.reserveCapacity(count)
        ys.reserveCapacity(count)
        for i in 0..<count {
            xs.append(1_700_000_000 + Double(i) * 300)
            ys.append(sin(Double(i) * 0.01) * 100)
        }
        ys[4321] = 9999
        ys[12345] = -8888

        let decimated = ChartMath.decimateLine(x: xs, y: ys, window: 0..<count, maxBuckets: 300)
        XCTAssertLessThanOrEqual(decimated.count, 1200)
        XCTAssertGreaterThanOrEqual(decimated.count, 300)
        XCTAssertEqual(decimated.first?.x, xs.first)
        XCTAssertEqual(decimated.last?.x, xs.last)
        XCTAssertEqual(decimated.map(\.y).max() ?? 0, 9999, accuracy: 1e-9)
        XCTAssertEqual(decimated.map(\.y).min() ?? 0, -8888, accuracy: 1e-9)
        for i in 1..<decimated.count {
            XCTAssertGreaterThanOrEqual(decimated[i].x, decimated[i - 1].x)
        }
    }

    func testDenseBarPeaksKeepFirstTiesAndDefaultWeights() {
        let x = (0..<5003).map { Double($0) }
        var a = [Double](repeating: -3, count: x.count)
        var b = [Double](repeating: 0, count: x.count)
        a[259] = 16
        b[260] = 8
        b[1166] = 7
        a[4998] = 10
        let series = [a, b, b].map { ChartSeries(id: "", name: "", color: nil, darkColor: nil, values: $0) }
        let bars = ChartMath.decimateBars(x: x, series: series, weights: [0.5, 0], window: 3..<5003, maxBuckets: 8, stepInterval: 1)
        XCTAssertEqual(bars.map(\.index), [259, 1166, 1253, 1878, 2503, 3128, 3753, 4998])
        XCTAssertEqual(bars.first?.values, [8, 0, 0])
        XCTAssertEqual(bars.last?.values, [5, 0, 0])
        XCTAssertEqual(bars.last?.width, 625)
    }

    func testBarAndStackedDecimationHandleLongSeries() {
        let count = 10_000
        let xs = (0..<count).map { 1_700_000_000 + Double($0) * 86_400 }
        let s0 = ChartSeries(id: "y0", name: "A", color: nil, darkColor: nil, values: (0..<count).map { Double($0 % 50) + 10 })
        let s1 = ChartSeries(id: "y1", name: "B", color: nil, darkColor: nil, values: (0..<count).map { Double(($0 * 3) % 40) + 5 })

        let bars = ChartMath.decimateBars(x: xs, series: [s0, s1], weights: [1, 1], window: 0..<count, maxBuckets: 120, stepInterval: 86_400)
        XCTAssertEqual(bars.count, 120)
        XCTAssertTrue(bars.allSatisfy { $0.values.count == 2 && $0.width > 0 })

        let stacked = ChartMath.decimateStacked(x: xs, series: [s0, s1], weights: [1, 1], window: 0..<count, maxBuckets: 150, normalized: true)
        XCTAssertEqual(stacked.xs.count, 150)
        XCTAssertEqual(stacked.bands.count, 2)
        for col in 0..<stacked.xs.count {
            XCTAssertEqual(stacked.bands[1][col], 100.0, accuracy: 1e-6)
            XCTAssertGreaterThan(stacked.bands[0][col], 0)
            XCTAssertLessThan(stacked.bands[0][col], 100)
        }
    }

    func testSingleStackedBandAccumulatesFromPositiveZero() {
        let series = ChartSeries(id: "s", name: "Sample", color: nil, darkColor: nil, values: [-0.0])
        for normalized in [false, true] {
            let result = ChartMath.decimateStacked(x: [0], series: [series], weights: [1],
                                                   window: 0..<1, maxBuckets: 16, normalized: normalized)
            XCTAssertEqual(result.bands[0][0].bitPattern, Double.zero.bitPattern)
        }
    }

    func testWeightedStackRangeAcrossPartialAndQuietBlocks() {
        let n = 1067
        var a = [Double](repeating: -1, count: n)
        var b = [Double](repeating: 0, count: n)
        a[0] = 900
        a[17] = 80
        b[31] = 24
        a[933] = 60
        b[933] = 48
        b[n - 1] = 800
        let series = [a, b, a].map { ChartSeries(id: "", name: "", color: nil, darkColor: nil, values: $0) }
        let data = ChartData(x: (0..<n).map { Double($0) }, series: series)
        for window in [0..<n, 1..<(n - 1), 17..<933, 32..<932, 64..<128, 933..<934] {
            var peak = 1e-9
            for i in window {
                peak = max(peak, max(0, a[i]) * 0.75 + max(0, b[i]) * 0.5)
            }
            for type in [ChartType.stackedArea, .stackedBars] {
                let range = ChartMath.visibleYRange(data: data, type: type, visible: [], weights: [0.75, 0.5, 0], window: window, dualAxis: false)
                XCTAssertEqual(range.left, 0...peak)
            }
        }
    }

    func testStackedBandsPreserveHiddenLayersAndZeroColumns() {
        let data = ChartData.parse(x: [0, 1, 2], series: [
            ["values": [-1, 0, 2]], ["values": [9, 9, 9]], ["values": [4, 0, 0]]
        ])
        func bands(normalized: Bool) -> [[Double]] {
            ChartMath.decimateStacked(x: data.x, series: data.series, weights: [0.5, 0],
                                      window: 0..<3, maxBuckets: 16, normalized: normalized).bands
        }
        XCTAssertEqual(bands(normalized: false), [[0, 0, 1], [0, 0, 1], [4, 0, 1]])
        XCTAssertEqual(bands(normalized: true), [[0, 0, 100], [0, 0, 100], [100, 0, 100]])
    }

    func testGraphUIVerticalTickSpacingAndDualAxisAlignment() {
        let left = ChartMath.verticalScale(range: 12...480, plotHeight: 175)
        XCTAssertEqual(left.range, 0...600)
        let ticks = ChartMath.verticalTicks(scale: left, displayedRange: left.range)
        XCTAssertEqual(ticks.map(\.value), [0, 200, 400])
        XCTAssertEqual(ticks.map(\.normalizedY), [0, 1.0 / 3, 2.0 / 3])

        let taller = ChartMath.verticalScale(range: 12...480, plotHeight: 350)
        XCTAssertEqual(ChartMath.verticalTicks(scale: taller, displayedRange: taller.range).map(\.value), [0, 100, 200, 300, 400])
        let threshold = ChartMath.verticalScale(range: 0...5, plotHeight: 85)
        XCTAssertEqual(ChartMath.verticalTicks(scale: threshold, displayedRange: threshold.range).map(\.value), [0, 2.5])

        let right = ChartMath.verticalScale(range: 2_100...3_000, plotHeight: 175)
        let pair = ChartMath.alignedVerticalScales(left: left, right: right, leftVisible: true, rightVisible: true)
        let alignedLeft = ChartMath.verticalTicks(scale: pair.left, displayedRange: pair.left.range)
        let alignedRight = ChartMath.verticalTicks(scale: pair.right, displayedRange: pair.right.range)
        XCTAssertEqual(alignedLeft.map(\.normalizedY), alignedRight.map(\.normalizedY))
        XCTAssertEqual(alignedRight.map(\.value), [2_000, 2_250, 2_500, 2_750])
        let solo = ChartMath.alignedVerticalScales(left: left, right: right, leftVisible: true, rightVisible: false)
        XCTAssertEqual(solo.left, left)
        XCTAssertTrue(ChartMath.verticalTicks(scale: solo.right, displayedRange: solo.right.range).isEmpty)
    }

    func testNarrowRangesKeepAbbreviatedTicksDistinct() {
        let sep = Locale.current.decimalSeparator ?? "."
        let million = ChartMath.verticalScale(range: 1_000_000...1_001_000, plotHeight: 350)
        XCTAssertEqual(ChartMath.verticalTicks(scale: million, displayedRange: million.range).map(\.label),
                       ["1M", "1\(sep)0002M", "1\(sep)0004M", "1\(sep)0006M", "1\(sep)0008M"])
        let quarters = ChartMath.verticalScale(range: 1_000_000...1_001_000, plotHeight: 300)
        XCTAssertEqual(ChartMath.verticalTicks(scale: quarters, displayedRange: quarters.range).map(\.label),
                       ["1M", "1\(sep)00025M", "1\(sep)0005M", "1\(sep)00075M"])
        let crossover = ChartMath.verticalScale(range: 999_998...1_000_002, plotHeight: 171)
        XCTAssertEqual(ChartMath.verticalTicks(scale: crossover, displayedRange: crossover.range).map(\.label),
                       ["999\(sep)998K", "999\(sep)999K", "1M", "1\(sep)000001M"])
        let thousands = ChartMath.verticalScale(range: -10_010 ... -10_000, plotHeight: 350)
        XCTAssertEqual(ChartMath.verticalTicks(scale: thousands, displayedRange: thousands.range).map(\.label),
                       ["-10\(sep)01K", "-10\(sep)008K", "-10\(sep)006K", "-10\(sep)004K", "-10\(sep)002K"])
    }

    func testAlreadyDistinctAbbreviatedTicksKeepTheirPrecision() {
        let scale = ChartMath.verticalScale(range: 123_450_000...123_570_000, plotHeight: 350)
        let ticks = ChartMath.verticalTicks(scale: scale, displayedRange: scale.range)
        XCTAssertEqual(ticks.map(\.value), [123_450_000, 123_475_000, 123_500_000, 123_525_000, 123_550_000])
        XCTAssertEqual(Set(ticks.map(\.label)).count, ticks.count)
        XCTAssertEqual(ticks.map { $0.label.count }.max(), "123.45M".count)
    }

    func testNegativeTickLabelsAreShortened() {
        let thousands = ChartMath.verticalScale(range: -25_000...0, plotHeight: 175)
        XCTAssertEqual(ChartMath.verticalTicks(scale: thousands, displayedRange: thousands.range).map(\.label), ["-30K", "-20K", "-10K"])
        let millions = ChartMath.verticalScale(range: -2_500_000...0, plotHeight: 175)
        XCTAssertEqual(ChartMath.verticalTicks(scale: millions, displayedRange: millions.range).map(\.label), ["-3M", "-2M", "-1M"])
    }

    func testPercentAndCurrencyTickLabels() {
        let pct = ChartMath.verticalScale(range: 0...100, plotHeight: 175, percent: true)
        XCTAssertEqual(ChartMath.verticalTicks(scale: pct, displayedRange: pct.range).map(\.label), ["0", "25", "50", "75", "100"])

        let ton = ChartMath.verticalScale(range: 0...5_000_000_000, plotHeight: 175)
        let tonTicks = ChartMath.verticalTicks(scale: ton, displayedRange: ton.range, currency: "TON")
        let usdTicks = ChartMath.verticalTicks(scale: ton, displayedRange: ton.range, currency: "TON", rate: 5.2)
        XCTAssertEqual(tonTicks.map(\.label), ["0", "2", "4"])
        XCTAssertEqual(usdTicks.map(\.label), ["~$0.000", "~$10.4", "~$20.8"])
    }

    func testExplicitDateFormatsKeepSmallEpochValuesInSeconds() {
        let times = [0.0, 12, 24]
        let ticks = ChartMath.horizontalTicks(x: times, plotWidth: 480, sideInset: 16, xFormat: .day, stepInterval: 12, range: 0...1)
        XCTAssertFalse(ticks.isEmpty)
        let day = ChartMath.formatXLabel(30, format: .day)
        for tick in ticks { XCTAssertEqual(tick.label, day) }
        for time in times {
            let expected = ChartMath.formatDetailDate(time, zoomed: true)
            XCTAssertEqual(ChartMath.formatXLabel(time, format: .hour), expected)
            XCTAssertEqual(ChartMath.formatXLabel(time, format: .minutes5), expected)
        }
        XCTAssertEqual(ChartMath.formatXLabel(12, format: .timeOfDay), "12:00")
        XCTAssertEqual(ChartMath.formatXLabel(12, format: .auto), "12:00")
    }

    func testHorizontalTicksAnchorAndFormats() {
        let dayStart = 1_704_067_200.0
        let xs = (0..<60).map { dayStart + Double($0) * 86_400 }
        let ticks = ChartMath.horizontalTicks(x: xs, plotWidth: 360, sideInset: 16, xFormat: .day, stepInterval: 86_400, range: 0...1)
        XCTAssertEqual(ticks.map(\.index), [11, 27, 43, 59])

        let hours = (0..<24).map { Double($0) }
        let hourTicks = ChartMath.horizontalTicks(x: hours, plotWidth: 360, sideInset: 16, xFormat: .timeOfDay, stepInterval: 1, range: 0...1, type: .step)
        XCTAssertEqual(hourTicks.last?.label, "23:00")
        XCTAssertEqual(ChartMath.formatRangeTitle(x: hours, range: 0...1, xFormat: .timeOfDay, stepInterval: 1), "")
    }

    func testDateFormattingUsesGraphUICalendarAndDateStyles() {
        let timestamp = 1_704_196_800.0
        let date = Date(timeIntervalSince1970: timestamp)
        var calendar = Calendar.current
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = .current
        formatter.dateFormat = "HH:mm"
        XCTAssertEqual(ChartMath.formatXLabel(timestamp, format: .minutes5), formatter.string(from: date))
        XCTAssertEqual(ChartMath.formatDetailDate(timestamp, zoomed: true), formatter.string(from: date))
        formatter.dateFormat = "MMM d"
        XCTAssertEqual(ChartMath.formatXLabel(timestamp, format: .day), formatter.string(from: date))
        formatter.dateStyle = .medium
        XCTAssertEqual(ChartMath.formatDetailDate(timestamp), formatter.string(from: date))
        let earlier = date.addingTimeInterval(-86_400)
        let dates = [earlier.timeIntervalSince1970, timestamp]
        let expectedRange = formatter.string(from: earlier.addingTimeInterval(3_600)) + " - " + formatter.string(from: date)
        XCTAssertEqual(ChartMath.formatRangeTitle(x: dates, range: 0...1, xFormat: .day, stepInterval: 86_400), expectedRange)
        formatter.dateStyle = .full
        XCTAssertEqual(ChartMath.formatDayTitle(timestamp), formatter.string(from: date))
    }

    func testCartesianStepAndPieHitTesting() {
        let xs = (0..<10).map { 1_704_067_200.0 + Double($0) * 86_400 }
        let hitMid = ChartMath.hitTestCartesian(x: xs, range: 0.0...1.0, normalizedX: 0.5, stepInterval: 86_400, stepMidpointOffset: false)
        XCTAssertNotNil(hitMid)
        XCTAssertTrue(hitMid?.index == 4 || hitMid?.index == 5)

        let hitStep = ChartMath.hitTestCartesian(x: xs, range: 0.0...1.0, normalizedX: 0.5, stepInterval: 86_400, stepMidpointOffset: true)
        XCTAssertEqual(hitStep?.index, 5)

        let bars = [1.0, 2.0, 3.0, 4.0]
        let bar = ChartMath.hitTestCartesian(x: bars, range: 0...1, normalizedX: 0.6, stepInterval: 1, stepMidpointOffset: false, leadingInterval: 1)
        XCTAssertEqual(bar?.index, 1)
        let step = ChartMath.hitTestCartesian(x: bars, range: 0...1, normalizedX: 0.6, stepInterval: 1, stepMidpointOffset: true, leadingInterval: 1)
        XCTAssertEqual(step?.index, 2)

        let data = ChartData(x: xs, series: [
            ChartSeries(id: "y0", name: "English", color: nil, darkColor: nil, values: [Double](repeating: 75, count: 10)),
            ChartSeries(id: "y1", name: "Spanish", color: nil, darkColor: nil, values: [Double](repeating: 25, count: 10)),
        ])
        let slices = ChartMath.pieSlices(data: data, visible: [true, true], range: 0.0...1.0)
        XCTAssertEqual(slices.count, 2)
        XCTAssertEqual(slices[0].percentText, "75%")
        XCTAssertEqual(slices[1].percentText, "25%")

        let center = CGPoint(x: 100, y: 100)
        XCTAssertEqual(ChartMath.hitTestPie(point: CGPoint(x: 60, y: 100), center: center, radius: 80, slices: slices), 0)
        XCTAssertEqual(ChartMath.hitTestPie(point: CGPoint(x: 140, y: 100), center: center, radius: 80, slices: slices), 1)
        XCTAssertNil(ChartMath.hitTestPie(point: CGPoint(x: 200, y: 200), center: center, radius: 80, slices: slices))
    }

    func testLegendUsesBothSideInsetsExactlyOnce() {
        func layout(_ width: CGFloat) -> (frames: [CGRect], height: CGFloat) {
            ChartLegendLayout.frames(width: width, titles: ["A", "B"]) { _ in 40 }
        }
        let exact = layout(200)
        XCTAssertEqual(exact.frames[1].maxX, 184)
        XCTAssertEqual(exact.height, 30)
        XCTAssertEqual(layout(208).height, 30)
        XCTAssertEqual(layout(199).height, 68)
    }

    func testLegendLayoutAndSkeletonHeight() {
        let single = ChartLegendLayout.frames(width: 360, titles: ["Only"])
        XCTAssertEqual(single.height, 0)
        XCTAssertTrue(single.frames.isEmpty)

        let multi = ChartLegendLayout.frames(width: 360, titles: ["Joined", "Left", "Muted", "Unmuted", "Notifications"])
        XCTAssertEqual(multi.frames.count, 5)
        XCTAssertGreaterThanOrEqual(multi.height, 68)

        let skelSingle = ChartLegendLayout.skeletonHeight(width: 360, seriesCount: 1)
        XCTAssertEqual(skelSingle, 308)
        let skelMany = ChartLegendLayout.skeletonHeight(width: 360, seriesCount: 4)
        XCTAssertGreaterThan(skelMany, 308)
    }

    func testDataCacheTracksNestedEditsAndEmptyInputs() {
        let cache = ChartDataCache()
        let x: Value = [0, 1]
        var values: [Value] = [2, 4]
        var series: [Value] = [.record(["values": .list(values), "title": "Original"])]
        let first = cache.resolve(x: x, series: .list(series))

        values[1] = 8
        series[0] = .record(["values": .list(values), "title": "Edited"])
        let edited = cache.resolve(x: x, series: .list(series))
        XCTAssertEqual(first.series[0].values, [2, 4])
        XCTAssertEqual(edited.series[0].values, [2, 8])
        XCTAssertEqual(edited.series[0].name, "Edited")

        cache.clear()
        XCTAssertEqual(cache.resolve(x: .null, series: .null), ChartData.parse(x: .null, series: .null))
    }

    func testSeriesEditsPreserveAlignmentAndExtrema() {
        let cache = ChartDataCache()
        let x: Value = .list((0..<320).reversed().map(Value.int))
        let fixed: Value = .record(["values": .list((0..<300).map(Value.int))])
        var changing: Value = .record(["values": [3, 5]])
        func check(_ axis: Value, _ items: [Value]) {
            XCTAssertEqual(cache.resolve(x: axis, series: .list(items)), ChartData.parse(x: axis, series: .list(items)))
        }
        check(x, [fixed, changing])
        changing = .record(["title": "Updated", "values": [7, 9]])
        check(x, [fixed, changing])
        check(.list((0..<320).map(Value.int)), [fixed, changing])
        check(.null, [fixed, changing])
        check(.null, [fixed, .record(["values": .list(Array(repeating: 1, count: 330))])])
        check(.null, [fixed, changing])
    }

    func testSeriesEditsDoNotReuseCompactedOrMovedRows() {
        let cache = ChartDataCache()
        let x: Value = [0, 1, 2]
        let a: Value = .record(["values": [1, 2]])
        let b: Value = .record(["values": [3, 4]])
        for items: [Value] in [[.null, a, b], [b, a], [a, b], [.null, b], [a, b], [a], [b, a]] {
            let input = Value.list(items)
            XCTAssertEqual(cache.resolve(x: x, series: input), ChartData.parse(x: x, series: input))
        }
    }

    func testSeriesCacheRespectsLimitAcrossInsertions() {
        let cache = ChartDataCache()
        let x: Value = [0, 1]
        var items: [Value] = (0..<258).map { .record(["values": .list([.int($0)])]) }
        func check() {
            let input = Value.list(items)
            XCTAssertEqual(cache.resolve(x: x, series: input), ChartData.parse(x: x, series: input))
        }
        check()
        items.insert(.null, at: 254)
        check()
        items.removeFirst()
        check()
        items.swapAt(255, 256)
        check()
    }

    func testDataCacheHitsOnSameStorageAndInvalidatesOnChange() {
        let cache = ChartDataCache()
        let xVal: Value = .list((0..<100).map { .double(Double($0)) })
        let sVal: Value = .list([
            .record(["id": "y0", "name": "Joined", "color": "#34C759", "values": .list((0..<100).map { .double(Double($0 * 2)) })])
        ])
        let first = cache.resolve(x: xVal, series: sVal)
        let second = cache.resolve(x: xVal, series: sVal)
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.count, 100)
        XCTAssertEqual(first.series[0].values[50], 100)

        let sVal2: Value = .list([
            .record(["id": "y0", "name": "Joined", "color": "#34C759", "values": .list((0..<100).map { .double(Double($0 * 3)) })])
        ])
        let third = cache.resolve(x: xVal, series: sVal2)
        XCTAssertEqual(third.series[0].values[50], 150)
    }

    func testCompilerRoundTripZeroLayoutBindingsAndZoomActions() throws {
        let source = """
        state range = [0.2, 0.8]
        state visible = ["y0", "y1"]
        state zoomedX = 0.0
        state zoomedIdx = -1
        state zoomOutCount = 0
        state x = [1704067200, 1704153600, 1704240000]
        state series = [
            ["id": "y0", "name": "Joined", "color": "#34C759", "values": [10, 20, 30]],
            ["id": "y1", "name": "Left", "color": "#FF3B30", "values": [2, 5, 1]]
        ]

        VStack(spacing: 0) {
            Chart(type: .line, series: series, x: x, range: $range, visible: $visible, zoomable: true, style: .glass)
                .onZoom { zoomedX = x; zoomedIdx = index }
                .onZoomOut { zoomOutCount += 1 }
            ChartPreview(type: .line, series: series, x: x, range: $range, visible: $visible)
            ChartLegend(series: series, visible: $visible)
        }
        """
        let doc = try LoomCompiler.compile(source)
        let data = doc.encoded()
        let decoded = try Document(data: data)
        XCTAssertEqual(doc, decoded)

        let runtime = LoomRuntime(document: decoded)
        let layout = LayoutEngine(measurer: FixedMeasurer())
        layout.layout(runtime.root, in: CGSize(width: 360, height: 600))
        _ = runtime.flush()

        let stack = runtime.root!
        XCTAssertEqual(stack.children.count, 3)
        let chart = stack.children[0]
        let preview = stack.children[1]
        let legend = stack.children[2]
        XCTAssertEqual(chart.kind, NodeKind.chart)
        XCTAssertEqual(preview.kind, NodeKind.chartPreview)
        XCTAssertEqual(legend.kind, NodeKind.chartLegend)
        XCTAssertEqual(chart.frame.height, 250)
        XCTAssertEqual(preview.frame.height, 48)
        XCTAssertEqual(legend.frame.height, 30)

        runtime.writeChartRange(preview, 0.3...0.9)
        let rangeUpdate = runtime.flush()
        XCTAssertFalse(rangeUpdate.needsLayout)
        XCTAssertEqual(ChartRange.parse(chart.style.chartRange), 0.3...0.9)

        runtime.writeChartVisible(legend, ["y0"])
        let visUpdate = runtime.flush()
        XCTAssertFalse(visUpdate.needsLayout)
        XCTAssertEqual(chart.style.chartVisible.asList?.compactMap { $0.asString }, ["y0"])

        runtime.performChartZoom(chart, x: 1_704_153_600, index: 1)
        _ = runtime.flush()
        XCTAssertEqual(runtime.value(of: "zoomedX")?.asDouble ?? 0, 1_704_153_600, accuracy: 1e-6)
        XCTAssertEqual(runtime.value(of: "zoomedIdx")?.asInt, 1)

        runtime.performChartZoomOut(chart)
        _ = runtime.flush()
        XCTAssertEqual(runtime.value(of: "zoomOutCount")?.asInt, 1)
    }

    func testFormattingHelpersCoverScaleDetailCurrencyAndUsdEdgeCases() {
        XCTAssertEqual(ChartMath.formatScaleNumber(.nan), "0")
        XCTAssertEqual(ChartMath.formatScaleNumber(.infinity), "0")
        XCTAssertEqual(ChartMath.formatScaleNumber(-.infinity), "0")
        XCTAssertEqual(ChartMath.formatScaleNumber(0), "0")
        XCTAssertEqual(ChartMath.formatScaleNumber(-0.0), "0")
        XCTAssertEqual(ChartMath.formatScaleNumber(1e-12), "0")
        XCTAssertEqual(ChartMath.formatScaleNumber(-1e-12), "0")
        XCTAssertEqual(ChartMath.formatScaleNumber(0.05), "0.05")
        XCTAssertEqual(ChartMath.formatScaleNumber(0.5), "0.5")
        XCTAssertEqual(ChartMath.formatScaleNumber(-0.25), "-0.25")
        XCTAssertEqual(ChartMath.formatScaleNumber(1.0), "1")
        XCTAssertEqual(ChartMath.formatScaleNumber(1.5), "1.5")
        XCTAssertEqual(ChartMath.formatScaleNumber(12.34), "12.3")
        XCTAssertEqual(ChartMath.formatScaleNumber(-42.7), "-42.7")
        XCTAssertEqual(ChartMath.formatScaleNumber(1_000), "1K")
        XCTAssertEqual(ChartMath.formatScaleNumber(1_500), "1.5K")
        XCTAssertEqual(ChartMath.formatScaleNumber(12_340), "12.3K")
        XCTAssertEqual(ChartMath.formatScaleNumber(1_000_000), "1M")
        XCTAssertEqual(ChartMath.formatScaleNumber(2_550_000), "2.5M")
        XCTAssertEqual(ChartMath.formatScaleNumber(1_000_000_000), "1B")
        XCTAssertEqual(ChartMath.formatScaleNumber(-3_450_000_000), "-3.5B")

        XCTAssertEqual(ChartMath.formatDetailNumber(.nan), "0")
        XCTAssertEqual(ChartMath.formatDetailNumber(.infinity), "0")
        XCTAssertEqual(ChartMath.formatDetailNumber(0), "0")
        XCTAssertEqual(ChartMath.formatDetailNumber(-0.0), "0")
        XCTAssertEqual(ChartMath.formatDetailNumber(42), "42")
        XCTAssertEqual(ChartMath.formatDetailNumber(-42), "-42")
        XCTAssertEqual(ChartMath.formatDetailNumber(999), "999")
        XCTAssertEqual(ChartMath.formatDetailNumber(1_000), "1 000")
        XCTAssertEqual(ChartMath.formatDetailNumber(-1_000), "-1 000")
        XCTAssertEqual(ChartMath.formatDetailNumber(12_345), "12 345")
        XCTAssertEqual(ChartMath.formatDetailNumber(1_234_567), "1 234 567")
        XCTAssertEqual(ChartMath.formatDetailNumber(-12_345_678), "-12 345 678")
        XCTAssertEqual(ChartMath.formatDetailNumber(12.34), "12.34")
        XCTAssertEqual(ChartMath.formatDetailNumber(12.30), "12.3")
        XCTAssertEqual(ChartMath.formatDetailNumber(-0.001), "-0")
        XCTAssertEqual(ChartMath.formatDetailNumber(1.15), "1.15")
        XCTAssertEqual(ChartMath.formatDetailNumber(1e16), "10000000000000000")

        XCTAssertEqual(ChartMath.formatCurrencyDetail(0, currency: "TON"), "0")
        XCTAssertEqual(ChartMath.formatCurrencyDetail(1_500_000_000, currency: "TON"), "1.5")
        XCTAssertEqual(ChartMath.formatCurrencyDetail(123_456_789, currency: "TON"), "0.123456789")
        XCTAssertEqual(ChartMath.formatCurrencyDetail(-500_000_000, currency: "TON"), "-0.5")
        XCTAssertEqual(ChartMath.formatCurrencyDetail(12_345, currency: "XTR"), "12 345")
        XCTAssertEqual(ChartMath.formatCurrencyDetail(12.5, currency: ""), "12.5")

        XCTAssertEqual(ChartMath.formatUsd(10, currency: "XTR", rate: 0), "")
        XCTAssertEqual(ChartMath.formatUsd(10, currency: "XTR", rate: -1), "")
        XCTAssertEqual(ChartMath.formatUsd(10, currency: "XTR", rate: .nan), "")
        XCTAssertEqual(ChartMath.formatUsd(10, currency: "XTR", rate: .infinity), "")
        XCTAssertEqual(ChartMath.formatUsd(500_000_000, currency: "TON", rate: 1.5), "~$0.750")
        XCTAssertEqual(ChartMath.formatUsd(2_000_000_000, currency: "TON", rate: 5.2), "~$10.4")
        XCTAssertEqual(ChartMath.formatUsd(1, currency: "XTR", rate: 1.0), "~$1.000")
        XCTAssertEqual(ChartMath.formatUsd(1, currency: "XTR", rate: 1.01), "~$1.0")
    }

    func testVerticalTicksCoverSuffixesCurrenciesRatesAndEmptySpan() {
        let zeroSpanScale = ChartMath.verticalScale(range: 0...30, plotHeight: 175)
        XCTAssertTrue(ChartMath.verticalTicks(scale: zeroSpanScale, displayedRange: 5...5).isEmpty)

        let thousands = ChartMath.verticalScale(range: 0...25_000, plotHeight: 175)
        XCTAssertEqual(ChartMath.verticalTicks(scale: thousands, displayedRange: thousands.range).map(\.label), ["0", "10K", "20K"])

        let millions = ChartMath.verticalScale(range: 0...2_500_000, plotHeight: 175)
        XCTAssertEqual(ChartMath.verticalTicks(scale: millions, displayedRange: millions.range).map(\.label), ["0", "1M", "2M"])

        let xtr = ChartMath.verticalScale(range: 0...25_000, plotHeight: 175)
        XCTAssertEqual(ChartMath.verticalTicks(scale: xtr, displayedRange: xtr.range, currency: "XTR").map(\.label), ["0", "10 000", "20 000"])
        XCTAssertEqual(ChartMath.verticalTicks(scale: xtr, displayedRange: xtr.range, currency: "XTR", rate: 0.013).map(\.label), ["~$0.000", "~$130.0", "~$260.0"])

        let smallRate = ChartMath.verticalScale(range: 0...25, plotHeight: 175)
        XCTAssertEqual(ChartMath.verticalTicks(scale: smallRate, displayedRange: smallRate.range, currency: "XTR", rate: 0.013).map(\.label), ["~$0.000", "~$0.130", "~$0.260"])
        XCTAssertEqual(ChartMath.verticalTicks(scale: thousands, displayedRange: thousands.range, currency: "", rate: 0.5).map(\.label), ["~$0.000", "~$5000.0", "~$10000.0"])

        let sep = Locale.current.decimalSeparator ?? "."
        let tonFrac = ChartMath.verticalScale(range: 0...3_000_000_000, plotHeight: 350)
        XCTAssertEqual(ChartMath.verticalTicks(scale: tonFrac, displayedRange: tonFrac.range, currency: "TON").map(\.label), ["0", "0\(sep)5", "1", "1\(sep)5", "2", "2\(sep)5"])
        let tonHuge = ChartMath.verticalScale(range: 0...25_000_000_000_000, plotHeight: 175)
        XCTAssertEqual(ChartMath.verticalTicks(scale: tonHuge, displayedRange: tonHuge.range, currency: "TON").map(\.label), ["0", "10000", "20000"])

        let fractional = ChartMath.verticalScale(range: 0...5, plotHeight: 85)
        XCTAssertEqual(ChartMath.verticalTicks(scale: fractional, displayedRange: fractional.range).map(\.label), ["0", "2\(sep)5"])
    }

    func testShortChartRangesKeepTheirVisibleDatesAtMidnight() {
        let midnight = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_704_196_800)).timeIntervalSince1970
        let first = midnight - 1_800
        let last = midnight - 300
        let title = ChartMath.formatRangeTitle(x: [first, last], range: 0...1, xFormat: .minutes5, stepInterval: 300)
        XCTAssertEqual(title, ChartMath.formatDayTitle(first))
        let end = midnight + 300
        let crossing = ChartMath.formatRangeTitle(x: [first, end], range: 0...1, xFormat: .minutes5, stepInterval: 300)
        XCTAssertEqual(crossing, ChartMath.formatDetailDate(first) + " - " + ChartMath.formatDetailDate(end))
        let single = ChartMath.formatRangeTitle(x: [last], range: 0...1, xFormat: .hour, stepInterval: 3_600)
        XCTAssertEqual(single, ChartMath.formatDayTitle(last))
    }

    func testChartDataStepIntervalFallbackAndDateRangeTitles() {
        let s = ChartSeries(id: "y0", name: "A", color: nil, darkColor: nil, values: [1, 2, 3])
        XCTAssertEqual(ChartData(x: [10, 10, 20], series: [s]).stepInterval, 5)
        XCTAssertEqual(ChartData(x: [10, 10, 10], series: [s]).stepInterval, 1)
        XCTAssertEqual(ChartData(x: [5], series: [ChartSeries(id: "y0", name: "A", color: nil, darkColor: nil, values: [1])]).stepInterval, 1)
        XCTAssertEqual(ChartData(x: [], series: []).stepInterval, 1)

        XCTAssertEqual(ChartMath.formatRangeTitle(x: [], range: 0...1, xFormat: .day, stepInterval: 86_400), "")
        XCTAssertEqual(ChartMath.formatRangeTitle(x: [.nan, 1_704_067_200], range: 0...1, xFormat: .day, stepInterval: 86_400), "")

        let day = 1_704_196_800.0
        let sameDay = ChartMath.formatRangeTitle(x: [day, day + 3_600], range: 0...1, xFormat: .day, stepInterval: 3_600)
        XCTAssertEqual(sameDay, ChartMath.formatDayTitle(day + 3_600))
        XCTAssertEqual(ChartMath.formatRangeTitle(x: [day, day + 86_400], range: 0...1, xFormat: .day, stepInterval: 86_400, type: .step, dualAxis: false), "")
        XCTAssertFalse(ChartMath.formatRangeTitle(x: [day, day + 86_400], range: 0...1, xFormat: .day, stepInterval: 86_400, type: .step, dualAxis: true).isEmpty)
        XCTAssertFalse(ChartMath.formatRangeTitle(x: [day, day + 86_400 * 3], range: 0...1, xFormat: .day, stepInterval: 86_400, type: .bars).isEmpty)
    }

    func testConcurrentTickAndDateFormattingMatchesSequentialResults() {
        let scale = ChartMath.verticalScale(range: 0...45_000, plotHeight: 350)
        let tonScale = ChartMath.verticalScale(range: 0...5_000_000_000, plotHeight: 350)
        let timestamp = 1_704_196_800.0
        let dates = [timestamp - 86_400 * 3, timestamp]
        let expectedTicks = ChartMath.verticalTicks(scale: scale, displayedRange: scale.range).map(\.label)
        let expectedTon = ChartMath.verticalTicks(scale: tonScale, displayedRange: tonScale.range, currency: "TON", rate: 5.2).map(\.label)
        let expectedXDay = ChartMath.formatXLabel(timestamp, format: .day)
        let expectedXHour = ChartMath.formatXLabel(timestamp, format: .hour)
        let expectedDetail = ChartMath.formatDetailDate(timestamp)
        let expectedRange = ChartMath.formatRangeTitle(x: dates, range: 0...1, xFormat: .day, stepInterval: 86_400)

        let lock = NSLock()
        var failures: [String] = []
        DispatchQueue.concurrentPerform(iterations: 6) { worker in
            for i in 0..<25 {
                let ticks = ChartMath.verticalTicks(scale: scale, displayedRange: scale.range).map(\.label)
                let ton = ChartMath.verticalTicks(scale: tonScale, displayedRange: tonScale.range, currency: "TON", rate: 5.2).map(\.label)
                let xDay = ChartMath.formatXLabel(timestamp, format: .day)
                let xHour = ChartMath.formatXLabel(timestamp, format: .hour)
                let detail = ChartMath.formatDetailDate(timestamp)
                let range = ChartMath.formatRangeTitle(x: dates, range: 0...1, xFormat: .day, stepInterval: 86_400)
                if ticks != expectedTicks || ton != expectedTon || xDay != expectedXDay || xHour != expectedXHour || detail != expectedDetail || range != expectedRange {
                    lock.lock()
                    failures.append("worker \(worker) iter \(i)")
                    lock.unlock()
                }
            }
        }
        XCTAssertTrue(failures.isEmpty, "Mismatches: \(failures.prefix(5))")
    }
}
