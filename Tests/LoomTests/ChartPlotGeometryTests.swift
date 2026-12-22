import XCTest
import LoomCore

final class ChartPlotGeometryTests: XCTestCase {
    private enum Paths: ChartPathBuilder {
        enum Path: Equatable {
            case line([CGPoint], closed: Bool)
            case outline(step: Bool)
            case rects([CGRect])
        }

        static func polyline(_ points: [CGPoint], closed: Bool) -> Path { .line(points, closed: closed) }
        static func outline(_ line: Path, step: Bool) -> Path { .outline(step: step) }
        static func underlay(_ line: Path, end: CGPoint, start: CGPoint) -> Path? {
            guard case let .line(points, false) = line else { return nil }
            return .line(points + [end, start], closed: true)
        }
        static func rectangles(_ rects: [CGRect]) -> Path { .rects(rects) }
        static func rectangle(_ rect: CGRect) -> Path { .rects([rect]) }
    }

    private func input(_ type: ChartType, hover: Int? = nil, preview: Bool = false) -> ChartPlotInput {
        let series = ChartSeries(id: "a", name: "A", color: nil, darkColor: nil, values: [2, 6, 4])
        return ChartPlotInput(data: ChartData(x: [1, 2, 3], series: [series]), type: type,
                              size: CGSize(width: 60, height: 100), scale: 1, range: 0...1,
                              left: 0...10, right: nil, weights: [1], hoveredIndex: hover, preview: preview)
    }

    func testAreaUnderlayClosesAtBaselineAndPreviewOnlyStrokes() throws {
        let layout = ChartPlotLayout<Paths>()
        let points = [CGPoint(x: 0, y: 80), CGPoint(x: 30, y: 40), CGPoint(x: 60, y: 60)]
        let area = try XCTUnwrap(layout.makePaths(input(.area)).first)
        XCTAssertEqual(area.path, .outline(step: false))
        XCTAssertEqual(area.underlay, .line(points + [CGPoint(x: 60, y: 100), CGPoint(x: 0, y: 100)], closed: true))
        let preview = try XCTUnwrap(layout.makePaths(input(.area, preview: true)).first)
        XCTAssertTrue(preview.stroke)
        XCTAssertEqual(preview.path, .line(points, closed: false))
        XCTAssertNil(preview.underlay)
    }

    func testStepStartsOneIntervalBeforeFirstSample() throws {
        let layout = ChartPlotLayout<Paths>()
        let step = try XCTUnwrap(layout.makePaths(input(.step, preview: true)).first)
        XCTAssertEqual(step.path, .line([CGPoint(x: 0, y: 80), CGPoint(x: 20, y: 80),
                                         CGPoint(x: 20, y: 40), CGPoint(x: 40, y: 40),
                                         CGPoint(x: 40, y: 60), CGPoint(x: 60, y: 60)], closed: false))
    }

    func testBarHighlightDoesNotPersistInCachedPaths() throws {
        let layout = ChartPlotLayout<Paths>()
        let bars = try XCTUnwrap(layout.makePaths(input(.bars, hover: 1)).first)
        XCTAssertEqual(bars.highlight, .rects([CGRect(x: 21, y: 40, width: 18, height: 60)]))
        let next = try XCTUnwrap(layout.makePaths(input(.bars)).first)
        XCTAssertEqual(next.path, bars.path)
        XCTAssertNil(next.highlight)
    }

    func testStackedBarsUseWeightedHeightAndSkipHiddenSeries() {
        let series = [2.0, 9.0, 6.0].enumerated().map { index, value in
            ChartSeries(id: String(index), name: "", color: nil, darkColor: nil, values: [value, value])
        }
        let input = ChartPlotInput(data: ChartData(x: [1, 2], series: series), type: .stackedBars,
                                   size: CGSize(width: 60, height: 100), scale: 1, range: 0...1,
                                   left: 0...10, right: nil, weights: [1, 0, 0.5], hoveredIndex: 1)
        let paths = ChartPlotLayout<Paths>().makePaths(input)
        XCTAssertEqual(paths.map(\.seriesIndex), [0, 2])
        XCTAssertEqual(paths.map(\.highlight), [
            .rects([CGRect(x: 30, y: 80, width: 30.35, height: 20)]),
            .rects([CGRect(x: 30, y: 50, width: 30.35, height: 30)])
        ])
    }

    func testPercentBandReturnsAlongTheBaseline() throws {
        let band = try XCTUnwrap(ChartPlotLayout<Paths>().makePaths(input(.percent)).first)
        XCTAssertEqual(band.path, .line([CGPoint(x: 0, y: 0), CGPoint(x: 30, y: 0), CGPoint(x: 60, y: 0),
                                         CGPoint(x: 60, y: 100), CGPoint(x: 30, y: 100), CGPoint(x: 0, y: 100)], closed: true))
    }
}
