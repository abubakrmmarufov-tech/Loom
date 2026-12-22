import CoreGraphics
import Foundation
import LoomCore

typealias ChartPlotGeometry = ChartPlotLayout<CoreGraphicsChartPaths>
typealias ChartPlotPath = ChartSeriesPath<CGPath>

enum CoreGraphicsChartPaths: ChartPathBuilder {
    static func polyline(_ points: [CGPoint], closed: Bool) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: points)
        if closed { path.closeSubpath() }
        return path
    }

    static func outline(_ line: CGPath, step: Bool) -> CGPath {
        line.copy(strokingWithWidth: 2, lineCap: step ? .butt : .round,
                  lineJoin: step ? .miter : .round, miterLimit: 10)
    }

    static func underlay(_ line: CGPath, end: CGPoint, start: CGPoint) -> CGPath? {
        guard let fill = line.mutableCopy() else { return nil }
        fill.addLine(to: end)
        fill.addLine(to: start)
        fill.closeSubpath()
        return fill
    }

    static func rectangles(_ rects: [CGRect]) -> CGPath {
        let path = CGMutablePath()
        path.addRects(rects)
        return path
    }

    static func rectangle(_ rect: CGRect) -> CGPath {
        CGPath(rect: rect, transform: nil)
    }
}

extension ChartPlotLayout where Builder == CoreGraphicsChartPaths {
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
