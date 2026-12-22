import AppKit
import CoreText

enum LegacyHostTextDrawing {
    typealias PixelFilter = (UnsafeMutableRawPointer, Int, Int, Int) -> Void

    static func draw(lines: [CTLine], origins: [CGPoint], backgrounds: [(CGRect, CGColor)], decorations: [(CGRect, CGColor)],
                     in context: CGContext, scale: CGFloat, smooth: Bool, filter: PixelFilter? = nil,
                     selection: (range: NSRange, color: CGColor, lineHeight: CGFloat)? = nil) {
        context.setAllowsFontSubpixelPositioning(true)
        context.setShouldSubpixelPositionFonts(true)
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        context.setAllowsFontSmoothing(scale == 1 || smooth)
        context.setShouldSmoothFonts(scale == 1 || smooth)
        if let selection, selection.range.location != NSNotFound {
            var remaining = selection.range
            for (line, origin) in zip(lines, origins) {
                let stringRange = CTLineGetStringRange(line)
                let lineRange = NSRange(location: stringRange.location, length: stringRange.length)
                guard NSIntersectionRange(lineRange, remaining).length > 0 else { continue }
                let begin = remaining.location
                let length = min(NSMaxRange(lineRange) - begin, remaining.length)
                remaining.length -= length
                remaining.location += length
                let end = min(begin + length, NSMaxRange(lineRange))
                var descent: CGFloat = 0
                var leading: CGFloat = 0
                CTLineGetTypographicBounds(line, nil, &descent, &leading)
                let startOffset = CTLineGetOffsetForStringIndex(line, begin, nil)
                var endOffset = CTLineGetOffsetForStringIndex(line, end, nil)
                if begin < end {
                    var index = end - 1
                    while endOffset == 0 && index > 0 {
                        endOffset = CTLineGetOffsetForStringIndex(line, index, nil)
                        index -= 1
                    }
                }
                let height = selection.lineHeight
                let rect = CGRect(x: origin.x + startOffset, y: origin.y - height + height * 0.12,
                                  width: endOffset - startOffset, height: height + ceil(descent - leading))
                context.setFillColor(selection.color)
                context.fill(rect)
            }
        }
        for (rect, color) in backgrounds {
            context.setFillColor(color)
            context.fill(rect)
        }
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for (line, origin) in zip(lines, origins) {
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                context.textPosition = origin
                let range = CFRange(location: 0, length: CTRunGetGlyphCount(run))
                let attributes = CTRunGetAttributes(run) as NSDictionary
                if let filter, let font = attributes[kCTFontAttributeName], CFGetTypeID(font as CFTypeRef) == CTFontGetTypeID(),
                   CTFontGetSymbolicTraits(font as! CTFont).contains(.traitColorGlyphs) {
                    drawFilteredRun(run, in: context, range: range, filter: filter)
                } else {
                    CTRunDraw(run, context, range)
                }
            }
        }
        for (rect, color) in decorations {
            context.setFillColor(color)
            context.fill(rect)
        }
    }

    private static func drawFilteredRun(_ run: CTRun, in context: CGContext, range: CFRange, filter: PixelFilter) {
        let text = context.textMatrix
        let placement = CGAffineTransform(a: text.a, b: text.b, c: text.c, d: text.d, tx: context.textPosition.x, ty: context.textPosition.y)
        let bounds = CTRunGetImageBounds(run, nil, range).applying(placement).insetBy(dx: -1, dy: -1).integral
        let ctm = context.ctm
        let scale = max(1, abs(ctm.a * ctm.d - ctm.b * ctm.c).squareRoot())
        let width = Int((bounds.width * scale).rounded(.up))
        let height = Int((bounds.height * scale).rounded(.up))
        let colorSpace = context.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard !bounds.isNull, width > 0, height > 0, width <= 4096, height <= 4096,
              let offscreen = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: bitmapInfo),
              let pixels = offscreen.data else {
            CTRunDraw(run, context, range)
            return
        }
        offscreen.scaleBy(x: scale, y: scale)
        if ctm.d < 0 {
            offscreen.translateBy(x: 0, y: bounds.height)
            offscreen.scaleBy(x: 1, y: -1)
        }
        offscreen.translateBy(x: -bounds.minX, y: -bounds.minY)
        offscreen.textMatrix = text
        offscreen.textPosition = context.textPosition
        CTRunDraw(run, offscreen, range)
        filter(pixels, width, height, offscreen.bytesPerRow)
        guard let image = offscreen.makeImage() else {
            CTRunDraw(run, context, range)
            return
        }
        context.saveGState()
        if ctm.d < 0 {
            context.translateBy(x: 0, y: bounds.minY + bounds.maxY)
            context.scaleBy(x: 1, y: -1)
        }
        context.draw(image, in: bounds)
        context.restoreGState()
    }

    static func monochrome(_ data: UnsafeMutableRawPointer, width: Int, height: Int, bytesPerRow: Int) {
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * bytesPerRow + x * 4
                let red: Int = 306 * Int(bytes[i + 2])
                let green: Int = 601 * Int(bytes[i + 1])
                let blue: Int = 117 * Int(bytes[i])
                let gray = UInt8((red + green + blue + 512) / 1024)
                bytes[i] = gray
                bytes[i + 1] = gray
                bytes[i + 2] = gray
            }
        }
    }
}
