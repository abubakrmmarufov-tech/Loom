import AppKit
import CoreText
import LoomCore

struct TextQuote {
    var frame: CGRect
    var color: CGColor
    var secondary: CGColor?
    var tertiary: CGColor?
    var icon: CGImage?
    var code = false
    var header: CTLine?
    var headerText: String?
    var headerAscent: CGFloat = 0
    var headerHeight: CGFloat = 0
    var link: String?

    var headerFrame: CGRect? {
        header == nil ? nil : CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: TextSystem.quoteHeaderBar)
    }
}

extension TextSystem {
    static let quoteRadius: CGFloat = 3
    static let quoteBar: CGFloat = 3
    static let quoteGap: CGFloat = 20
    static let quoteHeaderSpace: CGFloat = 20
    static let quoteHeaderBar: CGFloat = 22
    static let quoteHeaderInset: CGFloat = 8

    static func quotedLines(_ breaker: LoomTypesetter.Breaker, text: NSAttributedString, width: CGFloat, limit: Int, quotes: [(range: NSRange, quote: LoomQuote)], lineHeight: CGFloat, spacing: CGFloat, truncation: Int, attrs: LoomCoreTextBackend.Style, font: FontSpec, theme: LoomTheme) -> (lines: [CTLine], origins: [CGPoint], width: CGFloat, height: CGFloat, truncated: Bool, boxes: [TextQuote], source: CTLine?) {
        let headers = quoteHeaderLines(quotes, font: font, theme: theme)
        let length = breaker.length
        func header(_ qi: Int) -> CGFloat { quotes[qi].quote.header == nil ? 0 : quoteHeaderSpace }
        func minimumWidth(_ qi: Int) -> CGFloat {
            guard quotes[qi].quote.header != nil, qi < headers.count else { return 0 }
            return (headers[qi]?.width ?? 0) + CGFloat(quotes[qi].quote.space) * 2 + quoteGap
        }
        func quote(at index: Int) -> Int? {
            guard length > 0 else { return nil }
            let p = min(index, length - 1)
            return quotes.firstIndex { NSLocationInRange(p, $0.range) }
        }
        func quote(in range: NSRange) -> Int? {
            quotes.lastIndex { NSIntersectionRange($0.range, range).length > 0 }
        }
        var lines: [CTLine] = []
        var origins: [CGPoint] = []
        var rects: [(frame: CGRect, quote: Int)] = []
        var height: CGFloat = 0
        let lift = attrs.font.map { LoomTextBaseline.lift($0, lineHeight: lineHeight, spacing: spacing) } ?? 0
        var maxW: CGFloat = 0
        var first = true
        var previousQuote: Int?
        var truncated = false
        var source: CTLine?
        var start = 0
        while true {
            var breakInset: CGFloat = 0
            var offset: CGFloat = 0
            var additional: CGFloat = 0
            var quotedSpace: CGFloat?
            let currentQuote = quote(at: start)
            let opens = currentQuote != previousQuote
            let isLastAllowed = limit != Int.max && lines.count == limit - 1
            let clips = truncation == Int(TextKey.clip)
            if let qi = currentQuote {
                let space = CGFloat(quotes[qi].quote.space)
                breakInset = space * 2 + quoteGap
                offset = space * 2
                additional = breakInset
                if opens {
                    height += space + spacing + (isLastAllowed && !clips ? 0 : header(qi))
                }
                quotedSpace = space
            }
            previousQuote = currentQuote
            var originY = floor(height + lineHeight - spacing * 2) + lift
            if !first { originY += spacing }
            let breakWidth = width - breakInset
            let count: Int
            if isLastAllowed && !clips && start < length && breakWidth > 0 && breakWidth.isFinite {
                count = 1
            } else {
                count = breaker.suggestedCount(at: start, width: breakWidth)
            }
            if isLastAllowed && !clips && count > 0 {
                if first { first = false } else { height += spacing }
                let original = breaker.rest(at: start)
                let mode: CTLineTruncationType = truncation == 1 ? .middle : (truncation == 2 ? .start : .end)
                let cut = LoomTypesetter.paragraphEndLine(text, from: start, maxWidth: width, truncation: mode) { attrs.truncationToken }
                let fitted = cut.map { (line: $0, truncated: true) } ?? LoomTypesetter.truncate(original, maxWidth: width, truncation: mode) { attrs.truncationToken }
                let line = fitted.line
                if fitted.truncated {
                    source = original
                    truncated = true
                }
                let lineWidth = ceil(LoomTypesetter.lineWidth(line))
                height += lineHeight + spacing
                maxW = max(maxW, lineWidth + additional)
                lines.append(line)
                origins.append(CGPoint(x: offset, y: originY))
                break
            }
            guard count > 0 else {
                if !lines.isEmpty { height += spacing }
                break
            }
            if first { first = false } else { height += spacing }
            let line = breaker.line(at: start, count: count)
            let lineWidth = ceil(LoomTypesetter.lineWidth(line))
            height += lineHeight
            maxW = max(maxW, lineWidth + additional)
            if let qi = quote(in: NSRange(location: start, length: count)) {
                let space = CGFloat(quotes[qi].quote.space) * 2
                let top = opens ? header(qi) : 0
                let boxWidth = max(lineWidth + max(space + quoteGap, additional), minimumWidth(qi))
                maxW = max(maxW, boxWidth)
                rects.append((CGRect(x: 0, y: originY - lineHeight - top, width: boxWidth, height: lineHeight + space + top), qi))
            }
            lines.append(line)
            origins.append(CGPoint(x: offset, y: originY))
            start += count
            if let space = quotedSpace, start >= length || quote(at: start) != currentQuote {
                height += space + space / 2
            }
            if isLastAllowed {
                truncated = start < length
                break
            }
        }
        if lines.isEmpty { height = lineHeight + spacing }
        let boxes = combine(rects).map { rect in
            let quote = quotes[rect.quote].quote
            let header = headers[rect.quote]
            return TextQuote(frame: rect.frame, color: theme.color(quote.color, default: "accent"), secondary: quote.secondary.map { theme.color($0, default: "accent") }, tertiary: quote.tertiary.map { theme.color($0, default: "accent") }, icon: quote.icon.flatMap { theme.images?($0) },
                             code: quote.code, header: header?.line, headerText: quote.header, headerAscent: header?.ascent ?? 0, headerHeight: header?.height ?? 0, link: quote.link)
        }
        return (lines, origins, maxW, height, truncated, boxes, source)
    }

    static func quoteHeaderLines(_ quotes: [(range: NSRange, quote: LoomQuote)], font: FontSpec, theme: LoomTheme) -> [(line: CTLine, width: CGFloat, ascent: CGFloat, height: CGFloat)?] {
        guard quotes.contains(where: { $0.quote.header != nil }) else { return Array(repeating: nil, count: quotes.count) }
        var spec = font
        spec.weight = "medium"
        let font = theme.font(spec)
        return quotes.map { entry in
            guard let title = entry.quote.header, !title.isEmpty else { return nil }
            let line = LoomCoreTextBackend.line(title, font: font, ink: theme.color(entry.quote.color, default: "accent"))
            let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
            return (line, ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))), ascent, ceil(ascent + descent))
        }
    }

    static func combine(_ rects: [(frame: CGRect, quote: Int)]) -> [(frame: CGRect, quote: Int)] {
        guard rects.count > 1 else { return rects }
        var result: [(frame: CGRect, quote: Int)] = []
        var maxW: CGFloat = 0
        for current in rects {
            if result.last?.quote == current.quote {
                let index = result.count - 1
                result[index].frame = result[index].frame.union(current.frame)
            } else {
                result.append(current)
            }
            maxW = max(maxW, current.frame.width)
        }
        return result.map { (CGRect(origin: $0.frame.origin, size: CGSize(width: maxW, height: $0.frame.height)), $0.quote) }
    }
}

extension TextBox {
    func drawQuotes(in ctx: CGContext, fills: LoomTextFills = LoomTextFills()) {
        let radius = TextSystem.quoteRadius
        for q in quotes {
            let frame = q.frame
            let fill = q.code ? (q.tertiary ?? q.color) : q.color
            ctx.setFillColor(fill.copy(alpha: fill.alpha * (q.code ? 0.25 : 0.1)) ?? fill)
            fills.roundedRect(frame, radius: radius, in: ctx)
            if let line = q.header, let bar = q.headerFrame {
                let path = CGMutablePath()
                path.move(to: CGPoint(x: bar.minX, y: bar.maxY))
                path.addLine(to: CGPoint(x: bar.minX, y: bar.minY + radius))
                path.addArc(tangent1End: CGPoint(x: bar.minX, y: bar.minY), tangent2End: CGPoint(x: bar.minX + radius, y: bar.minY), radius: radius)
                path.addLine(to: CGPoint(x: bar.maxX - radius, y: bar.minY))
                path.addArc(tangent1End: CGPoint(x: bar.maxX, y: bar.minY), tangent2End: CGPoint(x: bar.maxX, y: bar.minY + radius), radius: radius)
                path.addLine(to: CGPoint(x: bar.maxX, y: bar.maxY))
                path.closeSubpath()
                ctx.setFillColor(q.color.copy(alpha: q.color.alpha * 0.2) ?? q.color)
                ctx.addPath(path)
                ctx.fillPath()
                ctx.saveGState()
                ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
                ctx.textPosition = CGPoint(x: bar.minX + TextSystem.quoteHeaderInset, y: bar.minY + floor((bar.height - q.headerHeight) / 2) - 1 + ceil(q.headerAscent))
                CTLineDraw(line, ctx)
                ctx.restoreGState()
            }
            if let icon = q.icon {
                let size = CGSize(width: CGFloat(icon.width) / imageScale, height: CGFloat(icon.height) / imageScale)
                let rect = q.headerFrame.map { bar in CGRect(origin: CGPoint(x: bar.maxX - 3 - size.width, y: bar.minY + (bar.height - size.height) / 2), size: size) }
                    ?? CGRect(origin: CGPoint(x: frame.maxX - 4 - size.width, y: frame.minY + 4), size: size)
                ctx.saveGState()
                ctx.translateBy(x: rect.midX, y: rect.midY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.translateBy(x: -rect.midX, y: -rect.midY)
                ctx.clip(to: rect, mask: icon)
                ctx.setFillColor(q.color)
                ctx.fill(rect)
                ctx.restoreGState()
            }
            ctx.saveGState()
            LoomHostTextLayout.drawQuoteBar(ctx, frame: frame, radius: radius, lineWidth: TextSystem.quoteBar, tint: q.color, secondary: q.secondary, tertiary: q.tertiary)
            ctx.restoreGState()
        }
    }
}

public extension LoomHostTextLayout {
    static func drawQuoteBar(_ ctx: CGContext, frame: CGRect, radius: CGFloat, lineWidth: CGFloat, tint: CGColor, secondary: CGColor?, tertiary: CGColor?) {
        let bar = CGRect(x: frame.minX, y: frame.minY, width: lineWidth, height: frame.height)
        ctx.move(to: CGPoint(x: bar.minX, y: bar.minY + radius))
        ctx.addArc(tangent1End: CGPoint(x: bar.minX, y: bar.minY), tangent2End: CGPoint(x: bar.minX + radius, y: bar.minY), radius: radius)
        ctx.addLine(to: CGPoint(x: bar.minX + radius, y: bar.maxY))
        ctx.addArc(tangent1End: CGPoint(x: bar.minX, y: bar.maxY), tangent2End: CGPoint(x: bar.minX, y: bar.maxY - radius), radius: radius)
        ctx.closePath()
        ctx.clip()
        guard let secondary else {
            ctx.setFillColor(tint)
            ctx.fill(bar)
            return
        }
        let monochrome = abs(secondary.alpha - 0.2) < 0.001
        let dashHeight: CGFloat = tertiary != nil ? 6 : 9
        let dashOffset: CGFloat = tertiary != nil ? (monochrome ? -2 : 0) : (monochrome ? -4 : 5)
        if monochrome {
            ctx.setFillColor(tint.copy(alpha: tint.alpha * 0.2) ?? tint)
            ctx.fill(bar)
            ctx.setFillColor(tint)
        } else {
            ctx.setFillColor(tint)
            ctx.fill(bar)
            ctx.setFillColor(secondary)
        }
        func dashes() {
            ctx.translateBy(x: frame.minX, y: frame.minY + dashOffset)
            var offset: CGFloat = 0
            while offset < frame.height {
                ctx.move(to: CGPoint(x: 0, y: 3))
                ctx.addLine(to: CGPoint(x: lineWidth, y: 0))
                ctx.addLine(to: CGPoint(x: lineWidth, y: dashHeight))
                ctx.addLine(to: CGPoint(x: 0, y: dashHeight + 3))
                ctx.closePath()
                ctx.fillPath()
                ctx.translateBy(x: 0, y: 18)
                offset += 18
            }
        }
        ctx.saveGState()
        dashes()
        ctx.restoreGState()
        if let tertiary {
            ctx.saveGState()
            ctx.translateBy(x: 0, y: dashHeight)
            ctx.setFillColor(monochrome ? (tint.copy(alpha: 0.4) ?? tint) : tertiary)
            dashes()
            ctx.restoreGState()
        }
    }
}

public struct LoomQuoteColors: Equatable, Hashable {
    public let main: CGColor
    public let secondary: CGColor?
    public let tertiary: CGColor?

    public init(main: CGColor, secondary: CGColor? = nil, tertiary: CGColor? = nil) {
        self.main = main
        self.secondary = secondary
        self.tertiary = tertiary
    }
}

public final class TextViewBlockQuoteData: NSObject {
    public let id: Int
    public let colors: LoomQuoteColors
    public let space: CGFloat
    public let isCode: Bool
    public let header: LoomCoreTextBackend.LabelLayout?
    public let collapsable: Bool

    public init(id: Int, colors: LoomQuoteColors, isCode: Bool = false, space: CGFloat = 4, header: LoomCoreTextBackend.LabelLayout? = nil, collapsable: Bool = false) {
        self.id = id
        self.colors = colors
        self.isCode = isCode
        self.space = space
        self.header = header
        self.collapsable = collapsable
        super.init()
    }

    override public func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? TextViewBlockQuoteData else { return false }
        return id == other.id && colors == other.colors && isCode == other.isCode
            && space == other.space && collapsable == other.collapsable && header === other.header
    }

    public override var hash: Int {
        var hasher = Hasher()
        hasher.combine(id)
        hasher.combine(colors.main)
        hasher.combine(colors.secondary)
        hasher.combine(colors.tertiary)
        hasher.combine(space)
        hasher.combine(isCode)
        hasher.combine(collapsable)
        if let header {
            hasher.combine(ObjectIdentifier(header))
        }
        return hasher.finalize()
    }
}
