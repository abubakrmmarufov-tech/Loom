import AppKit
import LoomCore

private extension LoomCornerRadii {
    var equal: Bool { topLeading == topTrailing && topLeading == bottomLeading && topLeading == bottomTrailing }
}

public final class LoomContextInk {
    private enum Mask {
        case none
        case alpha([Paint])
    }

    private struct Gradient {
        enum Axis {
            case linear(CGPoint, CGPoint)
            case radial(CGPoint, CGSize)
        }

        let shape: Shape
        let gradient: CGGradient
        let axis: Axis

        func draw(in context: CGContext) {
            context.saveGState()
            shape.addClip(in: context)
            switch axis {
            case let .linear(start, end):
                context.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            case let .radial(center, radii):
                if radii.width > 0, radii.height > 0 {
                    context.translateBy(x: center.x, y: center.y)
                    context.scaleBy(x: radii.width, y: radii.height)
                    context.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: [.drawsAfterEndLocation])
                }
            }
            context.restoreGState()
        }
    }

    private struct Picture {
        let bounds: CGRect
        let mode: String
        let imageScale: CGFloat
        let clip: Shape?
        let image: (CGFloat) -> CGImage?

        func draw(in context: CGContext) {
            let device = context.userSpaceToDeviceSpaceTransform
            let scale = max(1, (max(hypot(device.a, device.b), hypot(device.c, device.d)) * 4).rounded(.up) / 4)
            guard let image = image(scale), image.width > 0, image.height > 0 else { return }
            let size = CGSize(width: image.width, height: image.height)
            let rect: CGRect
            switch mode {
            case "stretch", "resize":
                rect = bounds
            case "center":
                let natural = CGSize(width: size.width / imageScale, height: size.height / imageScale)
                rect = CGRect(x: bounds.midX - natural.width / 2, y: bounds.midY - natural.height / 2, width: natural.width, height: natural.height)
            default:
                let fill = mode == "fill" || mode == "aspectFill"
                let k = fill ? max(bounds.width / size.width, bounds.height / size.height) : min(bounds.width / size.width, bounds.height / size.height)
                let drawn = CGSize(width: size.width * k, height: size.height * k)
                rect = CGRect(x: bounds.midX - drawn.width / 2, y: bounds.midY - drawn.height / 2, width: drawn.width, height: drawn.height)
            }
            context.saveGState()
            if let clip {
                clip.addClip(in: context)
            }
            context.interpolationQuality = .high
            context.translateBy(x: rect.minX, y: rect.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: rect.size))
            context.restoreGState()
        }
    }

    private struct Shadow {
        let color: CGColor
        let radius: CGFloat
        let offset: CGSize
        let caster: CGPath?

        func extent(of content: [Paint]) -> CGRect {
            let box = caster?.boundingBoxOfPath ?? content.reduce(CGRect.null) { $0.union($1.bounds) }
            return box.offsetBy(dx: offset.width, dy: offset.height).insetBy(dx: -3 * radius, dy: -3 * radius)
        }

        func draw(in context: CGContext, casting content: [Paint]) {
            let device = context.userSpaceToDeviceSpaceTransform
            let scale = max(hypot(device.a, device.b), hypot(device.c, device.d))
            let extent = extent(of: content)
            let pixels = extent.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
            let area = pixels.applying(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
            guard scale > 0, LoomRuntimeLimits.isSane(area), LoomRuntimeLimits.bitmap(width: area.width, height: area.height, scale: scale) != nil,
                  let layer = LoomRasterSpace.context(width: Int(pixels.width), height: Int(pixels.height), space: LoomRasterSpace.sRGB) else { return }
            let away = 2 * (area.width + abs(offset.width))
            layer.translateBy(x: -pixels.minX, y: pixels.maxY)
            layer.scaleBy(x: scale, y: -scale)
            layer.setShadow(offset: CGSize(width: (away + offset.width) * scale, height: -offset.height * scale), blur: 2 * radius * scale, color: color)
            layer.translateBy(x: -away, y: 0)
            if let caster {
                layer.addPath(caster)
                layer.fillPath()
            } else {
                layer.beginTransparencyLayer(auxiliaryInfo: nil)
                _ = LoomContextInk.drawing(in: layer, flipped: true) {
                    for op in content { op.draw(in: layer, dirtyRect: .infinite) }
                }
                layer.endTransparencyLayer()
            }
            guard let image = layer.makeImage() else { return }
            context.saveGState()
            context.translateBy(x: area.minX, y: area.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: area.size))
            context.restoreGState()
        }
    }

    private indirect enum Paint {
        case fill(Shape, CGColor)
        case stroke(CGRect, CGPath, CGColor, CGFloat, Bool)
        case cutout(Shape, Bool, CGFloat)
        case vector(Vector)
        case text(LoomCoreTextBackend.Label, CGRect)
        case line(CTLine, CGPoint, CGRect, Bool)
        case clip(Shape, [Paint])
        case gradient(Gradient)
        case picture(Picture)
        case masked(CGRect, [Paint], [Paint])
        case transformed(CGAffineTransform, CGRect, [Paint])
        case shadow(Shadow, CGRect, [Paint])

        var bounds: CGRect {
            switch self {
            case let .fill(shape, _), let .clip(shape, _), let .cutout(shape, _, _): return shape.bounds
            case let .stroke(bounds, _, _, _, _), let .text(_, bounds), let .line(_, _, bounds, _), let .masked(bounds, _, _), let .transformed(_, bounds, _), let .shadow(_, bounds, _): return bounds
            case let .vector(vector): return vector.bounds
            case let .gradient(gradient): return gradient.shape.bounds
            case let .picture(picture): return picture.clip?.bounds ?? picture.bounds
            }
        }

        func draw(in context: CGContext, dirtyRect: CGRect) {
            guard bounds.intersects(dirtyRect) else { return }
            switch self {
            case let .cutout(shape, ellipse, opacity):
                context.saveGState()
                context.setBlendMode(opacity == 1 ? .copy : .destinationOut)
                context.setFillColor(gray: 0, alpha: opacity == 1 ? 0 : opacity)
                if ellipse { context.fillEllipse(in: shape.bounds) } else { shape.fill(in: context) }
                context.restoreGState()
            case let .fill(shape, color):
                context.setFillColor(color)
                shape.fill(in: context)
            case let .stroke(_, path, color, width, drawn):
                context.saveGState()
                if !drawn { context.setFlatness(NSBezierPath.defaultFlatness) }
                context.setLineWidth(width)
                context.setLineJoin(.miter)
                context.setLineCap(.butt)
                context.setMiterLimit(10)
                context.setLineDash(phase: 0, lengths: [])
                context.setStrokeColor(color)
                context.beginPath()
                context.addPath(path)
                context.strokePath()
                context.restoreGState()
            case let .vector(vector):
                vector.draw(in: context)
            case let .text(text, rect):
                text.draw(at: rect.origin)
            case let .line(line, origin, _, smooth):
                context.saveGState()
                let matrix = context.textMatrix
                let position = context.textPosition
                let smoothing = smooth || abs(context.userSpaceToDeviceSpaceTransform.d) == 1
                context.setAllowsFontSubpixelPositioning(true)
                context.setShouldSubpixelPositionFonts(true)
                context.setAllowsAntialiasing(true)
                context.setShouldAntialias(true)
                context.setAllowsFontSmoothing(smoothing)
                context.setShouldSmoothFonts(smoothing)
                context.translateBy(x: origin.x, y: origin.y)
                context.scaleBy(x: 1, y: -1)
                context.textMatrix = .identity
                context.textPosition = .zero
                CTLineDraw(line, context)
                context.textMatrix = matrix
                context.textPosition = position
                context.restoreGState()
            case let .clip(shape, children):
                context.saveGState()
                shape.addClip(in: context)
                for child in children { child.draw(in: context, dirtyRect: dirtyRect) }
                context.restoreGState()
            case let .gradient(gradient):
                gradient.draw(in: context)
            case let .picture(picture):
                picture.draw(in: context)
            case let .masked(bounds, content, mask):
                context.saveGState()
                context.clip(to: bounds)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
                for op in content { op.draw(in: context, dirtyRect: dirtyRect) }
                context.setBlendMode(.destinationIn)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
                for op in mask { op.draw(in: context, dirtyRect: bounds) }
                context.endTransparencyLayer()
                context.endTransparencyLayer()
                context.restoreGState()
            case let .transformed(transform, _, content):
                context.saveGState()
                context.concatenate(transform)
                let local = dirtyRect.applying(transform.inverted())
                for op in content { op.draw(in: context, dirtyRect: local) }
                context.restoreGState()
            case let .shadow(shadow, _, content):
                shadow.draw(in: context, casting: content)
                for op in content { op.draw(in: context, dirtyRect: dirtyRect) }
            }
        }
    }

    private struct Vector {
        let bounds: CGRect
        let path: CGPath
        let fill: CGColor?
        let stroke: CGColor?
        let width: CGFloat
        let lineCap: CGLineCap
        let lineJoin: CGLineJoin
        let fillRule: CGPathFillRule
        var erases = false

        func draw(in context: CGContext) {
            context.saveGState()
            if erases { context.setBlendMode(.destinationOut) }
            context.beginPath()
            context.addPath(path)
            if let fill { context.setFillColor(fill) }
            if let stroke {
                context.setStrokeColor(stroke)
                context.setLineWidth(width)
                context.setLineCap(lineCap)
                context.setLineJoin(lineJoin)
                context.setMiterLimit(10)
                context.setLineDash(phase: 0, lengths: [])
            }
            let evenOdd = fillRule == .evenOdd
            switch (fill, stroke) {
            case (.some, .some): context.drawPath(using: evenOdd ? .eoFillStroke : .fillStroke)
            case (.some, .none): context.fillPath(using: fillRule)
            case (.none, .some): context.strokePath()
            case (.none, .none): break
            }
            context.restoreGState()
        }
    }

    private struct Shape {
        let bounds: CGRect
        let path: NSBezierPath?
        let outline: CGPath?
        let drawn: Bool
        let circular: Bool

        init(_ frame: CGRect, radius: CGFloat, ellipse: Bool, corners: Value = .null) {
            bounds = frame
            let corners = LoomCornerRadii(corners, fallback: radius)
            drawn = corners?.drawn == true
            circular = !ellipse && corners?.masked == true && corners?.equal == true
            if circular, let corners {
                path = nil
                let r = corners.topLeading
                outline = CGPath(roundedRect: frame, cornerWidth: r, cornerHeight: r, transform: nil)
            } else if ellipse {
                path = NSBezierPath(ovalIn: frame)
                outline = nil
            } else if let radii = corners, drawn || (!radii.continuous && !radii.masked && !radii.equal) {
                path = nil
                outline = radii.path(frame)
            } else {
                path = radius > 0 ? NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius) : nil
                outline = nil
            }
        }

        func fill(in context: CGContext) {
            if let outline {
                context.saveGState()
                if !drawn && !circular { context.setFlatness(NSBezierPath.defaultFlatness) }
                context.beginPath()
                context.addPath(outline)
                if drawn {
                    context.beginTransparencyLayer(in: bounds, auxiliaryInfo: nil)
                    context.clip()
                    context.fill(bounds)
                    context.endTransparencyLayer()
                } else {
                    context.fillPath()
                }
                context.restoreGState()
            } else if let path {
                path.fill()
            } else {
                context.fill(bounds)
            }
        }

        func addClip(in context: CGContext) {
            if let outline {
                if !drawn && !circular { context.setFlatness(NSBezierPath.defaultFlatness) }
                context.beginPath()
                context.addPath(outline)
                context.clip()
            } else if let path {
                path.addClip()
            } else {
                context.clip(to: bounds)
            }
        }
    }

    private struct TextSources {
        let font: (FontSpec) -> LoomFont?
        let labels: [String: LoomCoreTextBackend.Label]
    }

    final class DisplayList {
        private var operations: [Paint]?

        func prepare(root: Element, theme: LoomTheme, fonts: [String: LoomFont] = [:]) {
            prepare(root: root, theme: theme, font: { spec in spec.style.flatMap { fonts[$0] } })
        }

        func prepare(root: Element, theme: LoomTheme, labels: [String: LoomCoreTextBackend.Label] = [:], font: @escaping (FontSpec) -> LoomFont?) {
            operations = LoomContextInk.paint(root, origin: .zero, theme: theme, fonts: TextSources(font: font, labels: labels))
        }

        func snapshot() -> DisplayList? {
            guard let operations else { return nil }
            let result = DisplayList()
            result.operations = operations
            return result
        }

        func image(in bounds: CGRect, scale: CGFloat, space: CGColorSpace, over previous: CGImage? = nil) -> CGImage? {
            guard scale > 0, LoomRuntimeLimits.isSane(bounds), space.model == .rgb,
                  let pixels = LoomRuntimeLimits.bitmap(width: bounds.width, height: bounds.height, scale: scale) else { return nil }
            if let previous, previous.width != pixels.width || previous.height != pixels.height { return nil }
            guard let context = LoomRasterSpace.context(width: pixels.width, height: pixels.height, space: space) else { return nil }
            if let previous {
                context.draw(previous, in: CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height))
            }
            context.translateBy(x: 0, y: CGFloat(pixels.height))
            context.scaleBy(x: scale, y: -scale)
            context.translateBy(x: -bounds.minX, y: -bounds.minY)
            guard draw(in: context, dirtyRect: bounds, flipped: true) else { return nil }
            return context.makeImage()
        }

        @discardableResult
        func draw(in context: CGContext, dirtyRect: CGRect, flipped: Bool? = nil) -> Bool {
            guard let operations else { return false }
            return LoomContextInk.drawing(in: context, flipped: flipped) {
                for op in operations { op.draw(in: context, dirtyRect: dirtyRect) }
            }
        }
    }

    static func drawing(in context: CGContext, flipped: Bool?, _ body: () -> Void) -> Bool {
        if NSGraphicsContext.current?.cgContext === context {
            body()
            return true
        }
        guard let flipped else { return false }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: flipped)
        body()
        return true
    }

    private static func label(_ style: ElementStyle, font: LoomFont, color: CGColor? = nil) -> LoomCoreTextBackend.Label {
        LoomCoreTextBackend.Label(style.text, font: font, color: color, kern: style.kerning != 0 ? style.kerning : nil)
    }

    private final class InkMeasurer: TextMeasurer {
        let system: TextSystem

        init(_ system: TextSystem) {
            self.system = system
        }

        func measureText(_ element: Element, maxWidth: CGFloat) -> CGSize {
            guard element.style.lineLimit == 1 else { return system.measureText(element, maxWidth: maxWidth) }
            let text = LoomContextInk.label(element.style, font: system.cachedFont(element.effectiveFont))
            return text.singleLine(maxWidth: min(maxWidth, .greatestFiniteMagnitude))?.size ?? .zero
        }

        func imageSize(_ element: Element) -> CGSize { system.imageSize(element) }
        func firstBaseline(_ element: Element) -> CGFloat? { system.firstBaseline(element) }
        func textBrokeLines(_ element: Element) -> Bool? { system.textBrokeLines(element) }
    }

    private let runtime: LoomRuntime
    private let textSystem = TextSystem(theme: .light)
    private lazy var layout = LayoutEngine(measurer: InkMeasurer(textSystem))
    private let displayList = DisplayList()

    public convenience init(document: Document) {
        self.init(document: document, trust: .app)
    }

    public init(document: Document, trust: LoomTrust) {
        LoomAccessibilityDisplay.installMotionSource()
        runtime = LoomRuntime(document: document, libraries: .standard, trust: trust)
        layout.fractionalFrames = true
    }

    public func prepare(state: [String: Value], size: CGSize, theme: LoomTheme) {
        prepare(state: state, size: size, theme: theme, fonts: [:])
    }

    public func prepare(state: [String: Value], size: CGSize, theme: LoomTheme, images: [String: CGImage], labels: [String: LoomCoreTextBackend.Label] = [:]) {
        guard !images.isEmpty else { return prepare(state: state, size: size, theme: theme, fonts: [:], labels: labels) }
        var resolved = theme
        resolved.contextImages = images
        resolved.images = { images[$0] ?? theme.images?($0) }
        prepare(state: state, size: size, theme: resolved, fonts: [:], labels: labels)
    }

    public func prepare(state: [String: Value], size: CGSize, theme: LoomTheme, fonts: [String: LoomFont], labels: [String: LoomCoreTextBackend.Label] = [:]) {
        for (name, value) in state { runtime.set(name, value) }
        _ = runtime.flush()
        var resolved = theme
        if !fonts.isEmpty { resolved.nativeFonts.merge(fonts) { _, override in override } }
        let refonts = !textSystem.theme.sameFonts(resolved)
        textSystem.theme = resolved
        if refonts {
            textSystem.reset()
            runtime.invalidateAllLayout()
        }
        layout.layout(runtime.root, in: size)
        let textSystem = textSystem
        displayList.prepare(root: runtime.root, theme: resolved, labels: labels, font: { textSystem.cachedFont($0) })
    }

    public var size: CGSize { runtime.root.frame.size }

    public func attachmentImage() -> LoomImage? {
        guard let operations = displayList.snapshot(), size.width > 0, size.height > 0,
              size.width.isFinite, size.height.isFinite else { return nil }
        return LoomImage(NSImage(size: size, flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            return operations.draw(in: context, dirtyRect: rect)
        })
    }

    public struct Geometry {
        public let frame: CGRect
        public let topLeading: CGFloat
        public let topTrailing: CGFloat
        public let bottomLeading: CGFloat
        public let bottomTrailing: CGFloat
    }

    public func geometry(of id: String) -> Geometry? {
        func find(_ element: Element, origin: CGPoint) -> Geometry? {
            let style = element.style
            guard !style.hidden else { return nil }
            let frame = element.frame.offsetBy(dx: origin.x + style.offsetX, dy: origin.y + style.offsetY)
            if style.id == id {
                let radius = style.cornerRadius
                let corners = LoomCornerRadii(style.corners, fallback: radius)
                let limit = max(0, min(frame.width, frame.height) / 2)
                return Geometry(frame: frame, topLeading: min(limit, corners?.topLeading ?? radius), topTrailing: min(limit, corners?.topTrailing ?? radius),
                                bottomLeading: min(limit, corners?.bottomLeading ?? radius), bottomTrailing: min(limit, corners?.bottomTrailing ?? radius))
            }
            for child in element.children {
                if let result = find(child, origin: element.kind.isTransparent ? origin : frame.origin) { return result }
            }
            return nil
        }
        return find(runtime.root, origin: .zero)
    }

    public func renderedImage(scale: CGFloat, colorSpace: CGColorSpace = CGColorSpaceCreateDeviceRGB()) -> CGImage? {
        displayList.image(in: CGRect(origin: .zero, size: size), scale: scale, space: colorSpace)
    }

    public func renderedImage(scale: CGFloat, colorSpace: CGColorSpace = CGColorSpaceCreateDeviceRGB(), over previous: CGImage?) -> CGImage? {
        displayList.image(in: CGRect(origin: .zero, size: size), scale: scale, space: colorSpace, over: previous)
    }

    @discardableResult
    public func draw(in context: CGContext, dirtyRect: CGRect) -> Bool {
        displayList.draw(in: context, dirtyRect: dirtyRect)
    }

    @discardableResult
    public func draw(in context: CGContext, dirtyRect: CGRect, flipped: Bool) -> Bool {
        displayList.draw(in: context, dirtyRect: dirtyRect, flipped: flipped)
    }

    private static func paint(_ element: Element, origin: CGPoint, theme: LoomTheme, fonts: TextSources) -> [Paint]? {
        let style = element.style
        if style.hidden { return [] }
        let x = style.scale * style.scaleX
        let y = style.scale * style.scaleY
        guard style.rotation != 0 || x != 1 || y != 1 else { return unrotated(element, origin: origin, theme: theme, fonts: fonts) }
        guard x.isFinite, y.isFinite, x != 0, y != 0 else { return [] }
        guard style.flipsForRightToLeft == false, let content = unrotated(element, origin: origin, theme: theme, fonts: fonts) else { return nil }
        guard !content.isEmpty else { return [] }
        let frame = element.frame.offsetBy(dx: origin.x + style.offsetX, dy: origin.y + style.offsetY)
        let unit = Renderer.anchorPoint(element)
        let anchor = CGPoint(x: frame.minX + frame.width * unit.x, y: frame.minY + frame.height * unit.y)
        let turn = CGAffineTransform(translationX: anchor.x, y: anchor.y).rotated(by: style.rotation * .pi / 180).scaledBy(x: x, y: y).translatedBy(x: -anchor.x, y: -anchor.y)
        let bounds = content.dropFirst().reduce(content[0].bounds) { $0.union($1.bounds) }.applying(turn)
        return [.transformed(turn, bounds, content)]
    }

    private static func unrotated(_ element: Element, origin: CGPoint, theme: LoomTheme, fonts: TextSources) -> [Paint]? {
        let style = element.style
        guard style.opacity == 1,
              style.rotation3D == .null,
              style.shader == .null else { return nil }
        let shadowed = style.shadow > 0 || style.shadowStyle != .null
        if element.kind.isTransparent {
            guard style.gradient == .null, style.mask == .null, !shadowed else { return nil }
            return children(element, origin: origin, theme: theme, fonts: fonts)
        }
        let frame = element.frame.offsetBy(dx: origin.x + style.offsetX, dy: origin.y + style.offsetY)
        guard style.mask != .null else {
            guard let content = unmasked(element, frame: frame, theme: theme, fonts: fonts) else { return nil }
            return shadowed ? shadow(element, frame: frame, theme: theme, content: content) : content
        }
        guard !shadowed, !style.preventsCapture, let content = unmasked(element, frame: frame, theme: theme, fonts: fonts),
              let mask = mask(element, frame: frame, theme: theme, fonts: fonts) else { return nil }
        switch mask {
        case .none: return content
        case let .alpha(paints): return content.isEmpty || paints.isEmpty ? [] : [.masked(frame, content, paints)]
        }
    }

    private static func shadow(_ element: Element, frame: CGRect, theme: LoomTheme, content: [Paint]) -> [Paint]? {
        let style = element.style
        guard !style.clip else { return nil }
        var color = LoomTheme.rgb(0)
        var radius = style.shadow
        var opacity: CGFloat = 0.18
        var x: CGFloat = 0
        var y = radius / 3
        var followsContent = false
        if case .record = style.shadowStyle {
            let value = style.shadowStyle
            radius = LoomEffects.number(LoomEffects.field(value, "radius")) ?? 6
            color = theme.color(ColorRef(LoomEffects.field(value, "color") ?? .null), default: "black")
            opacity = LoomEffects.number(LoomEffects.field(value, "opacity")) ?? 0.18
            x = LoomEffects.number(LoomEffects.field(value, "x")) ?? 0
            y = LoomEffects.number(LoomEffects.field(value, "y")) ?? radius / 3
            followsContent = !style.pathData.isEmpty || LoomEffects.field(value, "path") == .bool(false)
        }
        guard radius.isFinite, radius >= 0, x.isFinite, y.isFinite,
              let tinted = color.copy(alpha: color.alpha * min(max(opacity, 0), 1)) else { return nil }
        var caster: CGPath?
        if !followsContent {
            let radii = LoomCornerRadii(style.corners, fallback: style.cornerRadius)
            if let radii, radii.masked || !radii.equal { return nil }
            let corner = element.kind == .circle ? min(frame.width, frame.height) / 2 : radii?.topLeading ?? style.cornerRadius
            let width = max(0, min(corner, frame.width / 2)), height = max(0, min(corner, frame.height / 2))
            caster = CGPath(roundedRect: frame, cornerWidth: width, cornerHeight: height, transform: nil)
        }
        let cast = Shadow(color: tinted, radius: radius, offset: CGSize(width: x, height: y), caster: caster)
        let bounds = content.reduce(cast.extent(of: content)) { $0.union($1.bounds) }
        return [.shadow(cast, bounds, content)]
    }

    private static func mask(_ element: Element, frame bounds: CGRect, theme: LoomTheme, fonts: TextSources) -> Mask? {
        let mask = element.style.mask
        let black = CGColor.black
        let shape: String
        switch mask {
        case .string("content"):
            var operations: [Paint] = []
            for child in element.children where child.style.maskContent {
                guard let childPaint = paint(child, origin: bounds.origin, theme: theme, fonts: fonts) else { return nil }
                operations.append(contentsOf: childPaint)
            }
            return .alpha(operations)
        case LoomRasterSpace.group, LoomRasterSpace.thumb, .string("shimmer"), .string("pending"), .string("thinking"):
            return nil
        case let .string(name): shape = name
        case let .record(r):
            if let data = r["path"]?.asString {
                guard let source = LoomPathData.path(data) else { return Mask.none }
                var transform = CGAffineTransform(translationX: bounds.minX, y: bounds.minY)
                let outline = LoomEffects.outline(r)
                guard let path = (outline?.path(around: source) ?? source).copy(using: &transform) else { return nil }
                let width = outline == nil ? max(0, LoomEffects.number(r["stroke"]) ?? 0) : 0
                let cap = LoomSurfaceValues.lineCap(r["cap"]?.asString ?? "")
                let join = LoomSurfaceValues.lineJoin(r["join"]?.asString ?? "")
                let lineCap: CGLineCap = cap == .round ? .round : cap == .square ? .square : .butt
                let lineJoin: CGLineJoin = join == .round ? .round : join == .bevel ? .bevel : .miter
                return .alpha([.vector(Vector(bounds: bounds, path: path, fill: width > 0 ? nil : black, stroke: width > 0 ? black : nil,
                                       width: width, lineCap: lineCap, lineJoin: lineJoin,
                                       fillRule: r["fillRule"]?.asString == "evenOdd" ? .evenOdd : .winding))])
            }
            if let name = r["image"]?.text {
                guard r["slice"] == nil else { return nil }
                guard let image = theme.images?(name) else { return Mask.none }
                return .alpha([.picture(Picture(bounds: bounds, mode: "", imageScale: 1, clip: nil, image: { _ in image }))])
            }
            shape = r["value"]?.text ?? ""
        default: return Mask.none
        }
        switch shape {
        case "circle":
            let side = min(bounds.width, bounds.height)
            return .alpha([.fill(Shape(CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side), radius: 0, ellipse: true), black)])
        case "capsule":
            return .alpha([.fill(Shape(bounds, radius: min(bounds.width, bounds.height) / 2, ellipse: false), black)])
        default:
            return Mask.none
        }
    }

    private static func unmasked(_ element: Element, frame: CGRect, theme: LoomTheme, fonts: TextSources) -> [Paint]? {
        let style = element.style
        if element.kind == .image {
            return image(element, frame: frame, theme: theme)
        }
        if !style.pathData.isEmpty {
            guard element.children.isEmpty, !style.clip, style.gradient == .null else { return nil }
            return vector(frame, style: style, theme: theme)
        }
        if element.kind == .text {
            guard style.gradient == .null, element.children.isEmpty, !style.clip, style.background == nil, style.borderWidth == 0,
                  let font = fonts.font(element.effectiveFont) else { return nil }
            let color = theme.color(style.foreground, default: "text")
            if !style.id.isEmpty, let source = fonts.labels[style.id] {
                let label = source.replacingForeground(color)
                return [.text(label, CGRect(origin: frame.origin, size: label.size))]
            }
            let text = label(style, font: font, color: color)
            if style.lineLimit == 1 {
                guard let layout = text.singleLine(maxWidth: frame.width), let line = layout.lines.first else { return [] }
                let flush: CGFloat = style.textAlign == .end ? 1 : style.textAlign == .center ? 0.5 : 0
                let x = CGFloat(CTLineGetPenOffsetForFlush(line, flush, Double(frame.width)))
                return [.line(line, CGPoint(x: frame.minX + x, y: frame.minY + layout.origins[0].y), frame, style.smoothFonts)]
            }
            return [.text(text, CGRect(origin: frame.origin, size: text.size))]
        }
        switch element.kind {
        case .rect, .circle, .zstack, .vstack, .hstack, .spacer: break
        default: return nil
        }
        let ellipse = element.kind == .circle
        let shape = Shape(frame, radius: style.cornerRadius, ellipse: ellipse, corners: style.corners)
        guard let content = children(element, origin: frame.origin, theme: theme, fonts: fonts) else { return nil }
        if style.blend == "destinationOut" {
            guard element.kind == .rect || ellipse, content.isEmpty, style.gradient == .null, style.borderWidth == 0,
                  let color = theme.colorOrNil(style.background ?? style.foreground) else { return nil }
            return [.cutout(shape, ellipse, color.alpha)]
        }
        var operations: [Paint] = []
        if style.gradient != .null {
            guard let gradient = gradient(style.gradient, shape: shape, theme: theme) else { return nil }
            operations.append(.gradient(gradient))
        } else if let color = theme.colorOrNil(style.background ?? (element.kind == .rect || ellipse ? style.foreground : nil)) {
            operations.append(.fill(shape, color))
        }
        if !content.isEmpty {
            if style.clip {
                operations.append(.clip(shape, content))
            } else {
                operations.append(contentsOf: content)
            }
        }
        if style.borderWidth > 0 {
            guard element.kind == .rect, style.borderSides == .null, style.dash == .null,
                  let stroke = border(frame, style: style, theme: theme) else { return nil }
            operations.append(stroke)
        }
        return operations
    }

    private static func gradient(_ value: Value, shape: Shape, theme: LoomTheme) -> Gradient? {
        guard case let .record(g) = value, case let .list(items)? = g["colors"], !items.isEmpty,
              (g["space"]?.asString ?? "").isEmpty else { return nil }
        let type = g["type"]?.text ?? "linear"
        guard type == "linear" || type == "radial" else { return nil }
        let resolved = items.map { theme.color(ColorRef($0), default: "clear") }
        let colors = resolved.count == 1 ? [resolved[0], resolved[0]] : resolved
        var locations: [CGFloat]?
        if case let .list(stops)? = g["stops"] ?? g["locations"], stops.count == items.count, items.count > 1 {
            locations = stops.map { CGFloat($0.asDouble ?? 0) }
        }
        guard let made = CGGradient(colorsSpace: LoomRasterSpace.sRGB, colors: colors as CFArray, locations: locations) else { return nil }
        let box = shape.bounds
        func point(_ unit: CGPoint) -> CGPoint { CGPoint(x: box.minX + unit.x * box.width, y: box.minY + unit.y * box.height) }
        if type == "radial" {
            let (center, edge) = LoomEffects.radialPoints(g)
            let radii = CGSize(width: abs(edge.x - center.x) * box.width, height: abs(edge.y - center.y) * box.height)
            return Gradient(shape: shape, gradient: made, axis: .radial(point(center), radii))
        }
        let start: CGPoint, end: CGPoint
        if let a = LoomEffects.unitPoint(g["start"]), let b = LoomEffects.unitPoint(g["end"]) {
            (start, end) = (a, b)
        } else {
            (start, end) = LoomEffects.gradientPoints(angle: LoomEffects.number(g["angle"]) ?? 90)
        }
        return Gradient(shape: shape, gradient: made, axis: .linear(point(start), point(end)))
    }

    private static func image(_ element: Element, frame: CGRect, theme: LoomTheme) -> [Paint]? {
        let style = element.style
        let mode = style.contentMode
        guard element.children.isEmpty, style.gradient == .null, style.borderWidth == 0, style.checkmark.isEmpty,
              !mode.hasPrefix("slice"), !mode.hasPrefix("nine"), !mode.hasPrefix("viewport") else { return nil }
        let shape = Shape(frame, radius: style.cornerRadius, ellipse: false, corners: style.corners)
        var operations: [Paint] = []
        if let color = theme.colorOrNil(style.background) { operations.append(.fill(shape, color)) }
        guard !style.image.isEmpty, frame.width > 0, frame.height > 0 else { return operations }
        let clips = style.cornerRadius > 0 || style.clip || ImageLayer.clips(mode)
        let size = frame.size
        let input = theme.contextImages?[style.image]
        operations.append(.picture(Picture(bounds: frame, mode: mode, imageScale: theme.resolvedImageScale(fallback: 2), clip: clips ? shape : nil) { scale in
            guard let input else { return ImageLayer.image(for: element, size: size, theme: theme, scale: scale) }
            let source = style.linearGray ? LoomLinearGray.image(input) : input
            guard let tint = ImageLayer.ownTint(element, theme: theme) else { return source }
            return ImageLayer.tinted(source, tint, grey: style.greyTint)
        }))
        return operations
    }

    private static func vector(_ frame: CGRect, style: ElementStyle, theme: LoomTheme) -> [Paint]? {
        guard style.stroke == .null, style.dash == .null,
              let source = LoomPathData.path(style.pathData) else { return nil }
        var transform = LoomEffects.pathTransform(source, in: CGRect(origin: .zero, size: frame.size), style: style)
        transform.tx += frame.minX
        transform.ty += frame.minY
        guard let path = source.copy(using: &transform) else { return nil }
        let fill = theme.colorOrNil(style.background ?? style.foreground)
        let width = style.borderWidth
        let stroke = width > 0 ? theme.color(style.borderColor, default: "separator") : nil
        guard fill != nil || stroke != nil else { return [] }
        let lineCap: CGLineCap = style.lineCap == "round" ? .round : style.lineCap == "square" ? .square : .butt
        let lineJoin: CGLineJoin = style.lineJoin == "round" ? .round : style.lineJoin == "bevel" ? .bevel : .miter
        let bounds = stroke == nil ? path.boundingBoxOfPath
            : path.copy(strokingWithWidth: width, lineCap: lineCap, lineJoin: lineJoin, miterLimit: 10).boundingBoxOfPath
        return [.vector(Vector(bounds: bounds, path: path, fill: fill, stroke: stroke, width: width, lineCap: lineCap,
                               lineJoin: lineJoin, fillRule: style.fillRule == "evenOdd" ? .evenOdd : .winding, erases: style.blend == "destinationOut"))]
    }

    private static func border(_ frame: CGRect, style: ElementStyle, theme: LoomTheme) -> Paint? {
        let width = style.borderWidth
        let inset = width / 2
        let strokeFrame = frame.insetBy(dx: inset, dy: inset)
        let color = theme.color(style.borderColor, default: "separator")
        let path: CGPath
        let radii = LoomCornerRadii(style.corners, fallback: style.cornerRadius)
        if let corners = radii, !corners.drawn || !corners.equal {
            guard !corners.continuous, !corners.masked else { return nil }
            path = corners.path(frame, inset: inset)
        } else {
            let radius = max(0, min((radii?.topLeading ?? style.cornerRadius) - inset, min(strokeFrame.width, strokeFrame.height) / 2))
            path = radius > 0
                ? CGPath(roundedRect: strokeFrame, cornerWidth: radius, cornerHeight: radius, transform: nil)
                : CGPath(rect: strokeFrame, transform: nil)
        }
        return .stroke(frame, path, color, width, radii?.drawn == true)
    }

    private static func children(_ element: Element, origin: CGPoint, theme: LoomTheme, fonts: TextSources) -> [Paint]? {
        var operations: [Paint] = []
        for child in element.children where !child.style.maskContent {
            guard let childPaint = paint(child, origin: origin, theme: theme, fonts: fonts) else { return nil }
            operations.append(contentsOf: childPaint)
        }
        return operations
    }
}

extension LoomView {
    public func artworkImage(source: String, scale: CGFloat) -> CGImage? {
        guard scale > 0, let artwork = element(id: source) else { return nil }
        let bounds = artwork.frame.offsetBy(dx: artwork.style.offsetX, dy: artwork.style.offsetY)
        let display = LoomContextInk.DisplayList()
        display.prepare(root: artwork, theme: theme, font: { [theme] in theme.font($0) })
        return display.image(in: bounds, scale: scale, space: LoomRasterSpace.sRGB)
    }

    public func artworkMask(source: String, placement: String) -> CALayer? {
        guard let guide = element(id: placement) else { return nil }
        let frame = guide.frame.offsetBy(dx: guide.style.offsetX, dy: guide.style.offsetY)
        guard frame.width > 0, frame.height > 0, frame.width.isFinite, frame.height.isFinite,
              frame.midX.isFinite, frame.midY.isFinite, let image = artworkImage(source: source, scale: 1) else { return nil }
        let mask = CALayer()
        mask.contents = image
        mask.frame = frame
        return mask
    }
}

public struct LoomContextText {
    private enum Storage {
        case point(LoomCoreTextBackend.Label, CGPoint)
        case rect(LoomCoreTextBackend.Label, CGRect)
        case layout(AnyObject, CGPoint)
        case glyphs(NSLayoutManager, NSTextContainer, CGPoint)
    }

    private let storage: Storage
    private var calibrated = false

    public init(_ text: LoomCoreTextBackend.Label, at point: CGPoint) {
        storage = .point(text, point)
    }

    public init(_ text: LoomCoreTextBackend.Label, in rect: CGRect) {
        storage = .rect(text, rect)
    }

    @available(macOS 12, *)
    public init(_ manager: NSTextLayoutManager, at point: CGPoint) {
        storage = .layout(manager, point)
    }

    public init(_ layoutManager: NSLayoutManager, container: NSTextContainer, at point: CGPoint) {
        storage = .glyphs(layoutManager, container, point)
    }

    public func calibrated(_ enabled: Bool = true) -> LoomContextText {
        var copy = self
        copy.calibrated = enabled
        return copy
    }

    func draw(in context: CGContext, dirtyRect: CGRect) {
        guard calibrated else { return drawText(in: context, dirtyRect: dirtyRect) }
        let smooths = LoomContextTextPlan.shouldSmoothFonts(ctmA: context.ctm.a, ctmB: context.ctm.b)
        context.saveGState()
        context.setAllowsFontSubpixelPositioning(true)
        context.setShouldSubpixelPositionFonts(true)
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        context.setAllowsFontSmoothing(smooths)
        context.setShouldSmoothFonts(smooths)
        drawText(in: context, dirtyRect: dirtyRect)
        context.restoreGState()
    }

    private func drawText(in context: CGContext, dirtyRect: CGRect) {
        switch storage {
        case let .point(text, point):
            text.draw(at: point)
        case let .rect(text, rect):
            text.draw(in: rect)
        case let .layout(storage, origin):
            guard #available(macOS 12, *), let manager = storage as? NSTextLayoutManager else { return }
            context.saveGState()
            context.translateBy(x: origin.x, y: origin.y)
            manager.enumerateTextLayoutFragments(from: nil, options: [.ensuresLayout]) { fragment in
                fragment.draw(at: fragment.layoutFragmentFrame.origin, in: context)
                return true
            }
            context.restoreGState()
        case let .glyphs(manager, container, origin):
            let visible = LoomContextTextPlan.visibleGlyphRect(dirtyRect: dirtyRect, origin: origin)
            let glyphs = manager.glyphRange(forBoundingRect: visible, in: container)
            guard LoomContextTextPlan.shouldDrawGlyphs(length: glyphs.length) else { return }
            manager.drawBackground(forGlyphRange: glyphs, at: origin)
            manager.drawGlyphs(forGlyphRange: glyphs, at: origin)
        }
    }
}

public typealias LoomContextPaint = LoomPaintPlan<LoomContextCanvas>

public struct LoomContextCanvas: LoomPaintCanvas {
    public enum Shape {
        case rect(CGRect)
        case ellipse(CGRect)
        case path(CGPath)
        case bezier(NSBezierPath)

        fileprivate func addClip(in context: CGContext) {
            switch self {
            case let .rect(rect): context.clip(to: rect)
            case let .ellipse(rect):
                context.addEllipse(in: rect)
                context.clip()
            case let .path(path):
                context.addPath(path)
                context.clip()
            case let .bezier(path): path.addClip()
            }
        }

        fileprivate func fill(in context: CGContext) {
            switch self {
            case let .rect(rect): context.fill(rect)
            case let .ellipse(rect): context.fillEllipse(in: rect)
            case let .path(path):
                context.addPath(path)
                context.fillPath()
            case let .bezier(path): path.fill()
            }
        }

        fileprivate func stroke(in context: CGContext, width: CGFloat) {
            switch self {
            case let .rect(rect): context.stroke(rect)
            case let .ellipse(rect): context.strokeEllipse(in: rect)
            case let .path(path):
                context.addPath(path)
                context.strokePath()
            case let .bezier(path):
                path.lineWidth = width
                path.stroke()
            }
        }
    }

    public enum Color {
        case appKit(NSColor)
        case coreGraphics(CGColor)

        fileprivate func setFill(in context: CGContext) {
            switch self {
            case let .appKit(color): color.setFill()
            case let .coreGraphics(color): context.setFillColor(color)
            }
        }

        fileprivate func setStroke(in context: CGContext) {
            switch self {
            case let .appKit(color): color.setStroke()
            case let .coreGraphics(color): context.setStrokeColor(color)
            }
        }
    }

    let context: CGContext

    public func save() { context.saveGState() }
    public func restore() { context.restoreGState() }
    public func translate(x: CGFloat, y: CGFloat) { context.translateBy(x: x, y: y) }
    public func scale(x: CGFloat, y: CGFloat) { context.scaleBy(x: x, y: y) }
    public func concatenate(_ transform: CGAffineTransform) { context.concatenate(transform) }
    public func clip(to shape: Shape) { shape.addClip(in: context) }
    public func clip(to rect: CGRect, mask: CGImage) { context.clip(to: rect, mask: mask) }
    public func setFill(_ color: Color) { color.setFill(in: context) }
    public func setStroke(_ color: Color) { color.setStroke(in: context) }
    public func setLine(width: CGFloat) { context.setLineWidth(width) }
    public func setLine(cap: CGLineCap) { context.setLineCap(cap) }
    public func setLine(join: CGLineJoin) { context.setLineJoin(join) }
    public func setLine(dash: [CGFloat]) { context.setLineDash(phase: 0, lengths: dash) }
    public func fill(_ shape: Shape) { shape.fill(in: context) }
    public func fill(rect: CGRect) { context.fill(rect) }
    public func stroke(_ shape: Shape, width: CGFloat) { shape.stroke(in: context, width: width) }
    public func draw(text: LoomContextText, dirtyRect: CGRect) { text.draw(in: context, dirtyRect: dirtyRect) }
    public func draw(ink: LoomContextInk, dirtyRect: CGRect) { ink.draw(in: context, dirtyRect: dirtyRect) }
}

extension LoomPaintPlan where Canvas == LoomContextCanvas {
    @discardableResult
    public func draw(in context: CGContext, dirtyRect: CGRect) -> Bool {
        LoomContextInk.drawing(in: context, flipped: nil) { replay(on: LoomContextCanvas(context: context), dirtyRect: dirtyRect) }
    }

    @discardableResult
    public func draw(in context: CGContext, dirtyRect: CGRect, flipped: Bool) -> Bool {
        LoomContextInk.drawing(in: context, flipped: flipped) { replay(on: LoomContextCanvas(context: context), dirtyRect: dirtyRect) }
    }
}
