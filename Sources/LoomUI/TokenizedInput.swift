import AppKit
import LoomCore

public struct LoomInputToken: Equatable {
    public var id: Int64
    public var title: String

    public init(id: Int64, title: String) {
        self.id = id
        self.title = title
    }
}

public final class LoomTokenizedView: NSObject, NSTextViewDelegate {
    public struct Style {
        public var background: CGColor
        public var grayBackground: CGColor
        public var textColor: CGColor
        public var grayTextColor: CGColor
        public var underSelectColor: CGColor
        public var accentColor: CGColor
        public var accentSelectColor: CGColor
        public var redColor: CGColor
        public var clearImage: CGImage
        public var placeholder: String
        public var font: LoomFont
        public var inputFont: LoomFont
        public var imageScale: CGFloat

        public init(background: CGColor, grayBackground: CGColor, textColor: CGColor, grayTextColor: CGColor, underSelectColor: CGColor, accentColor: CGColor, accentSelectColor: CGColor, redColor: CGColor, clearImage: CGImage, placeholder: String, font: LoomFont = .systemFont(ofSize: 14), inputFont: LoomFont = .systemFont(ofSize: 13), imageScale: CGFloat = 2) {
            self.background = background
            self.grayBackground = grayBackground
            self.textColor = textColor
            self.grayTextColor = grayTextColor
            self.underSelectColor = underSelectColor
            self.accentColor = accentColor
            self.accentSelectColor = accentSelectColor
            self.redColor = redColor
            self.clearImage = clearImage
            self.placeholder = placeholder
            self.font = font
            self.inputFont = inputFont
            self.imageScale = imageScale
        }
    }

    final class TokenLayer: CALayer {
        var token: LoomInputToken
        let title = CALayer()
        let clear = CALayer()
        var fresh = true
        var isSelected = false
        var isFailed = false
        var toolTip: NSString?

        init(_ token: LoomInputToken) {
            self.token = token
            super.init()
            actions = LoomTokenizedView.noActions
            anchorPoint = .zero
            cornerRadius = LoomTokenizedView.tokenHeight / 2
            masksToBounds = true
            edgeAntialiasingMask = []
            for l in [title, clear] {
                l.actions = LoomTokenizedView.noActions
                l.anchorPoint = .zero
                l.edgeAntialiasingMask = []
                l.masksToBounds = true
                addSublayer(l)
            }
        }

        override init(layer: Any) {
            let other = layer as? TokenLayer
            token = other?.token ?? LoomInputToken(id: 0, title: "")
            super.init(layer: layer)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
    }

    public var style: Style {
        didSet { applyStyle() }
    }

    public private(set) var tokens: [LoomInputToken] = []
    public private(set) var isFocused = false
    public var onTokens: (([LoomInputToken]) -> Void)?
    public var onText: ((String) -> Void)?
    public var onHeight: ((CGFloat, Bool) -> Void)?
    public var onFocus: ((Bool) -> Void)?
    public var onDeleteAtStart: (() -> Void)?

    public var isEnabled = true {
        didSet {
            guard isEnabled != oldValue else { return }
            input.isEditable = isEnabled
            input.isSelectable = isEnabled
            if !isEnabled {
                pressed = nil
                selectedIndex = nil
                if let window = input.window, window.firstResponder === input { window.makeFirstResponder(nil) }
            }
        }
    }
    public var query: String { input.string }
    public var responder: NSResponder? { input }

    static let between = NSPoint(x: 5, y: 4)
    static let tokenHeight: CGFloat = 22
    static let tokenChrome: CGFloat = 34
    static let titleInset: CGFloat = 9
    static let clearInset: CGFloat = 8
    static let poppedScale: CGFloat = 0.6
    static let minInputWidth: CGFloat = 80
    static let maxHeight: CGFloat = 108
    static let noActions: [String: CAAction] = ["position": NSNull(), "bounds": NSNull(), "opacity": NSNull(), "contents": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull(), "sublayers": NSNull(), "onOrderIn": NSNull(), "onOrderOut": NSNull()]

    public let layer = CALayer()
    public weak var host: NSView?
    var layerFollowsFrame = false
    private var size = NSSize.zero
    private var scrollY: CGFloat = 0
    private var toolTipTags: [NSView.ToolTipTag] = []
    private var inputClip: CALayer?

    public var frame: NSRect {
        didSet {
            if frame.size != oldValue.size { setFrameSize(frame.size) }
            placeLayer()
            placeInput()
        }
    }

    public var bounds: NSRect { NSRect(x: 0, y: scrollY, width: size.width, height: size.height) }

    let container = CALayer()
    let placeholder = CALayer()
    let placeholderText = CALayer()
    private var knob: CALayer?
    let input = LoomSingleLineEditor.make()
    private let editor = LoomSingleLineEditor()
    private var tokenLayers: [TokenLayer] = []
    private var failed: Set<Int64> = []
    private var contentHeight: CGFloat = 30
    private var clearSize = NSSize.zero
    struct TitleRaster {
        let image: CGImage?
        let size: NSSize
        let fittingWidth: CGFloat?
        let scale: CGFloat
    }

    private var titleCache: [String: TitleRaster] = [:]
    private var selectedIndex: Int? {
        didSet { if selectedIndex != oldValue { paintTokens() } }
    }

    public init(frame: NSRect, style: Style) {
        self.style = style
        self.frame = frame
        size = frame.size
        super.init()
        layer.actions = LoomTokenizedView.noActions
        layer.anchorPoint = .zero
        layer.masksToBounds = true
        layer.cornerRadius = 10
        layer.bounds = NSRect(origin: .zero, size: size)
        for l in [container, placeholder] {
            l.actions = LoomTokenizedView.noActions
            l.anchorPoint = .zero
        }
        container.cornerRadius = 10
        container.loomContinuousCorners = true
        container.masksToBounds = true
        container.edgeAntialiasingMask = []
        placeholder.edgeAntialiasingMask = []
        placeholderText.actions = LoomTokenizedView.noActions
        placeholderText.anchorPoint = .zero
        placeholderText.edgeAntialiasingMask = []
        placeholder.addSublayer(placeholderText)
        container.addSublayer(placeholder)
        layer.addSublayer(container)
        configureInput()
        applyStyle()
    }

    public func install(in view: NSView) {
        host = view
        layerFollowsFrame = true
        view.wantsLayer = true
        view.layer?.addSublayer(layer)
        view.addSubview(input)
        placeLayer()
        placeInput()
    }

    func attach(to superlayer: CALayer, in view: NSView) {
        host = view
        layerFollowsFrame = false
        if layer.superlayer !== superlayer || superlayer.sublayers?.last !== layer { superlayer.addSublayer(layer) }
        placeLayer()
    }

    public func detach() {
        removeToolTips()
        layer.removeFromSuperlayer()
        if layerFollowsFrame { input.removeFromSuperview() }
        host = nil
    }

    private var window: NSWindow? { host?.window ?? input.window }

    var scale: CGFloat { window?.loomRasterScale ?? NSScreen.main?.backingScaleFactor ?? 2 }

    public func backingPropertiesChanged() {
        titleCache.removeAll()
        applyStyle()
    }

    private func placeLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let origin = layerFollowsFrame ? frame.origin : .zero
        if layer.position != origin { layer.position = origin }
        CATransaction.commit()
    }

    private var inputFrame = NSRect.zero

    private func placeInput() {
        let local = inputFrame.offsetBy(dx: 0, dy: -scrollY)
        let target = local.offsetBy(dx: frame.minX, dy: frame.minY)
        if input.frame != target { input.frame = target }
        let visible = NSRect(origin: .zero, size: size)
        if visible.contains(local) || local.isEmpty {
            if inputClip != nil {
                input.layer?.mask = nil
                inputClip = nil
            }
            return
        }
        input.wantsLayer = true
        let clip = inputClip ?? CALayer()
        clip.actions = LoomTokenizedView.noActions
        clip.backgroundColor = CGColor(gray: 0, alpha: 1)
        clip.frame = visible.offsetBy(dx: -local.minX, dy: -local.minY).intersection(NSRect(origin: .zero, size: local.size))
        if inputClip == nil {
            inputClip = clip
            input.layer?.mask = clip
        }
    }

    public func localPoint(_ point: NSPoint) -> NSPoint {
        NSPoint(x: point.x - frame.minX, y: point.y - frame.minY + scrollY)
    }

    private func configureInput() {
        input.delegate = self
        editor.onResign = { [weak self] in self?.setFocused(false) }
        editor.onBackingChange = { [weak self] in self?.backingPropertiesChanged() }
        editor.bind(input)
    }

    public var isBare = false {
        didSet { if isBare != oldValue { applyStyle() } }
    }

    private func applyStyle() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        titleCache.removeAll()
        layer.backgroundColor = isBare ? nil : style.background
        layer.cornerRadius = isBare ? 0 : 10
        container.backgroundColor = isBare ? nil : style.grayBackground
        container.cornerRadius = isBare ? 0 : 10
        input.font = style.inputFont
        input.textColor = style.textColor.native
        input.insertionPointColor = style.textColor.native
        input.setAccessibilityLabel(style.placeholder)
        input.setAccessibilityPlaceholderValue(style.placeholder)
        let image = LoomTokenizedView.lineImage(style.placeholder, font: style.font, color: style.grayTextColor, maxWidth: .greatestFiniteMagnitude, scale: scale)
        placeholderText.contents = image.image
        placeholderText.contentsScale = scale
        placeholderText.frame = LoomTokenizedView.padded(NSRect(origin: .zero, size: image.size))
        placeholder.backgroundColor = isBare ? nil : style.grayBackground
        placeholder.bounds = NSRect(origin: .zero, size: image.size)
        let imageScale = max(1, style.imageScale)
        clearSize = NSSize(width: CGFloat(style.clearImage.width) / imageScale, height: CGFloat(style.clearImage.height) / imageScale)
        for t in tokenLayers { renderToken(t) }
        paintTokens()
        CATransaction.commit()
        layoutContainer(animated: false)
    }

    static let pad = NSEdgeInsets(top: 3, left: 2, bottom: 3, right: 2)

    static func padded(_ frame: NSRect) -> NSRect {
        NSRect(x: frame.minX - pad.left, y: frame.minY - pad.top, width: frame.width + pad.left + pad.right, height: frame.height + pad.top + pad.bottom)
    }

    static func line(_ string: String, font: LoomFont, color: CGColor?, maxWidth: CGFloat) -> (line: CTLine, width: CGFloat, fullWidth: CGFloat) {
        var line = LoomCoreTextBackend.line(string, font: font, ink: color)
        let fullWidth = LoomTypesetter.lineWidth(line)
        var width = fullWidth
        if width > maxWidth {
            let token = LoomCoreTextBackend.line("\u{2026}", font: font, ink: color)
            if let cut = CTLineCreateTruncatedLine(line, Double(maxWidth), .end, token) {
                line = cut
                width = min(maxWidth, LoomTypesetter.lineWidth(line))
            }
        }
        return (line, ceil(width), fullWidth)
    }

    static func lineHeight(_ font: LoomFont) -> (height: CGFloat, baseline: CGFloat) {
        let ctFont = font as CTFont
        let lineHeight = floor(CTFontGetAscent(ctFont) + CTFontGetDescent(ctFont))
        let spacing = floor(lineHeight * 0.12)
        return (lineHeight + spacing, floor(lineHeight - spacing * 2) + LoomTextBaseline.lift(font, lineHeight: lineHeight, spacing: spacing))
    }

    static func lineImage(_ string: String, font: LoomFont, color: CGColor, maxWidth: CGFloat, scale: CGFloat) -> TitleRaster {
        let (line, width, fullWidth) = LoomTokenizedView.line(string, font: font, color: color, maxWidth: maxWidth)
        let metrics = lineHeight(font)
        let baseline = metrics.baseline
        let size = NSSize(width: width, height: metrics.height)
        let full = padded(NSRect(origin: .zero, size: size)).size
        let pw = Int((full.width * scale).rounded()), ph = Int((full.height * scale).rounded())
        guard pw > 0, ph > 0, let ctx = LoomRasterSpace.context(width: pw, height: ph) else {
            return TitleRaster(image: nil, size: size, fittingWidth: nil, scale: scale)
        }
        ctx.scaleBy(x: scale, y: scale)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSubpixelPositioning(true)
        ctx.setShouldSubpixelPositionFonts(true)
        ctx.setAllowsFontSmoothing(scale == 1)
        ctx.setShouldSmoothFonts(scale == 1)
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: pad.left, y: pad.bottom + size.height - baseline)
        CTLineDraw(line, ctx)
        let image = ctx.makeImage()
        let fittingWidth = image != nil && fullWidth <= maxWidth ? fullWidth : nil
        return TitleRaster(image: image, size: size, fittingWidth: fittingWidth, scale: scale)
    }

    private var maxTokenWidth: CGFloat { bounds.width - 10 - LoomTokenizedView.tokenChrome }

    private func renderToken(_ t: TokenLayer) {
        let key = t.token.title
        let scale = self.scale
        let image: TitleRaster
        if let cached = titleCache[key], cached.scale == scale {
            image = cached
        } else {
            image = LoomTokenizedView.lineImage(key, font: style.font, color: style.underSelectColor, maxWidth: maxTokenWidth, scale: scale)
            titleCache[key] = image
        }
        let h = LoomTokenizedView.tokenHeight
        let w = image.size.width + LoomTokenizedView.tokenChrome
        t.bounds = NSRect(x: 0, y: 0, width: w, height: h)
        t.cornerRadius = h / 2
        t.title.contents = image.image
        t.title.contentsScale = scale
        t.title.frame = LoomTokenizedView.padded(NSRect(x: LoomTokenizedView.titleInset, y: ((h - image.size.height) / 2).rounded() - 1, width: image.size.width, height: image.size.height))
        t.clear.contents = style.clearImage
        t.clear.contentsScale = scale
        t.clear.frame = NSRect(x: w - LoomTokenizedView.clearInset - clearSize.width, y: ((h - clearSize.height) / 2).rounded(), width: clearSize.width, height: clearSize.height)
    }

    private func tokenColor(_ t: TokenLayer) -> CGColor {
        if t.isSelected {
            if t.isFailed {
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                (style.redColor.native.usingColorSpace(.sRGB) ?? style.redColor.native).getRed(&r, green: &g, blue: &b, alpha: &a)
                return NSColor(red: min(r + 0.1, 1), green: min(g + 0.1, 1), blue: min(b + 0.1, 1), alpha: a).cgColor
            }
            return style.accentSelectColor
        }
        return t.isFailed ? style.redColor : style.accentColor
    }

    private func paintTokens() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let selected = selectedIndex.flatMap { $0 < tokens.count ? tokens[$0].id : nil }
        for t in tokenLayers {
            t.isSelected = selected == t.token.id
            t.isFailed = failed.contains(t.token.id)
            t.backgroundColor = tokenColor(t)
        }
        CATransaction.commit()
    }

    public func addTokens(_ added: [LoomInputToken], animated: Bool) {
        guard !added.isEmpty else { return }
        appendLayers(added)
        didAddTokens(animated: animated)
    }

    private func appendLayers(_ added: [LoomInputToken]) {
        tokens.append(contentsOf: added)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for token in added {
            let t = TokenLayer(token)
            renderToken(t)
            t.isFailed = failed.contains(token.id)
            t.backgroundColor = tokenColor(t)
            container.addSublayer(t)
            tokenLayers.append(t)
        }
        CATransaction.commit()
    }

    private func didAddTokens(animated: Bool, scrollLimit: CGFloat? = nil) {
        if !input.string.isEmpty { input.string = "" }
        textChanged()
        layoutContainer(animated: animated)
        scroll(to: scrollLimit ?? contentHeight)
        onTokens?(tokens)
    }

    public func removeTokens(_ ids: [Int64], animated: Bool) {
        let selected = selectedIndex.map { tokens[$0] }
        let set = Set(ids)
        guard tokens.contains(where: { set.contains($0.id) }) else { return }
        let mayShareTitles = titleCache.count < tokens.count
        tokens.removeAll { set.contains($0.id) }
        let retainedTitles = mayShareTitles ? Set(tokens.lazy.map(\.title)) : []
        tokenLayers.removeAll { layer in
            guard set.contains(layer.token.id) else { return false }
            if !retainedTitles.contains(layer.token.title) { titleCache[layer.token.title] = nil }
            fadeOut(layer, animated: animated)
            return true
        }
        selectedIndex = selected.flatMap { tokens.firstIndex(of: $0) }
        layoutContainer(animated: animated)
        onTokens?(tokens)
    }

    public func setTokens(_ list: [LoomInputToken], animated: Bool) {
        let previousScrollLimit = max(0, contentHeight - bounds.height)
        let ids = Set(list.map(\.id))
        let removed = tokens.filter { !ids.contains($0.id) }.map(\.id)
        if !removed.isEmpty { removeTokens(removed, animated: animated) }
        let known = Set(tokens.map(\.id))
        let unique = ids.count == list.count && known.count == tokens.count
        let added = list.filter { !known.contains($0.id) }
        if !added.isEmpty { appendLayers(added) }
        let needsUpdate = unique && tokens.count == list.count && tokens != list
        if needsUpdate {
            let selected = selectedIndex.map { tokenLayers[$0] }
            let layers = Dictionary(uniqueKeysWithValues: tokenLayers.map { ($0.token.id, $0) })
            tokenLayers = list.compactMap { layers[$0.id] }
            for (layer, token) in zip(tokenLayers, list) where layer.token.title != token.title {
                titleCache[layer.token.title] = nil
                layer.token = token
                renderToken(layer)
            }
            tokens = list
            selectedIndex = selected.flatMap { tokenLayers.firstIndex(of: $0) }
        }
        if !added.isEmpty {
            didAddTokens(animated: animated, scrollLimit: previousScrollLimit)
        } else if needsUpdate {
            layoutContainer(animated: animated)
        }
        if needsUpdate, let host { NSAccessibility.post(element: host, notification: .layoutChanged) }
    }

    private func fadeOut(_ t: TokenLayer, animated: Bool) {
        guard animated else {
            t.removeFromSuperlayer()
            return
        }
        let from = t.presentation()?.opacity ?? t.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak t] in t?.removeFromSuperlayer() }
        t.opacity = 0
        let a = LoomTokenizedView.basic("opacity", from: from, to: Float(0))
        t.add(a, forKey: "opacity")
        if !LoomTokenizedView.reducesMotion {
            let shrunk = LoomTokenizedView.scaled(LoomTokenizedView.poppedScale, size: t.bounds.size)
            let current = t.presentation()?.transform ?? t.transform
            t.transform = shrunk
            let shrink = LoomTokenizedView.basic("transform", from: NSValue(caTransform3D: current), to: NSValue(caTransform3D: shrunk))
            shrink.timingFunction = CAMediaTimingFunction(name: .easeIn)
            t.add(shrink, forKey: "transform")
        }
        CATransaction.commit()
    }

    static var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    static func scaled(_ factor: CGFloat, size: NSSize) -> CATransform3D {
        let toCenter = CATransform3DMakeTranslation(-size.width / 2, -size.height / 2, 0)
        let back = CATransform3DMakeTranslation(size.width / 2, size.height / 2, 0)
        return CATransform3DConcat(CATransform3DConcat(toCenter, CATransform3DMakeScale(factor, factor, 1)), back)
    }

    static func spring(_ keyPath: String, from: Any, to: Any) -> CASpringAnimation {
        let a = CASpringAnimation(keyPath: keyPath)
        a.fromValue = from
        a.toValue = to
        a.mass = 1
        a.stiffness = 420
        a.damping = 30
        a.duration = a.settlingDuration
        a.isRemovedOnCompletion = true
        return a
    }

    static func basic(_ keyPath: String, from: Any, to: Any) -> CABasicAnimation {
        let a = CABasicAnimation(keyPath: keyPath)
        a.fromValue = from
        a.toValue = to
        a.duration = 0.2
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        a.isRemovedOnCompletion = true
        return a
    }

    public func markAsFailed(_ ids: [Int64], animated: Bool) {
        failed = Set(ids)
        paintTokens()
        let shaking = tokenLayers.filter { failed.contains($0.token.id) }
        shaking.forEach(shake)
        if !shaking.isEmpty { NSSound.beep() }
    }

    public func removeAllFailed(animated: Bool) {
        failed = []
        paintTokens()
    }

    private func shake(_ t: TokenLayer) {
        let a = CABasicAnimation(keyPath: "position")
        a.duration = 0.04
        a.repeatCount = 4
        a.autoreverses = true
        a.isRemovedOnCompletion = true
        a.fromValue = NSValue(point: NSPoint(x: t.position.x - 3, y: t.position.y))
        a.toValue = NSValue(point: NSPoint(x: t.position.x + 3, y: t.position.y))
        t.add(a, forKey: "position")
    }

    public func addTooltip(for id: Int64, text: String) {
        guard let t = tokenLayers.first(where: { $0.token.id == id }) else { return }
        t.toolTip = text as NSString?
        updateToolTips()
    }

    public func rect(forToken id: Int64) -> NSRect? {
        tokenLayers.first { $0.token.id == id }?.frame
    }

    public func hostRect(forToken id: Int64) -> NSRect? {
        rect(forToken: id).map(hostRect)
    }

    func hostRect(_ rect: NSRect) -> NSRect {
        rect.offsetBy(dx: frame.minX, dy: frame.minY - scrollY)
    }

    private func removeToolTips() {
        for tag in toolTipTags { host?.removeToolTip(tag) }
        toolTipTags = []
    }

    private func updateToolTips() {
        removeToolTips()
        guard let host else { return }
        for t in tokenLayers {
            if let owner = t.toolTip { toolTipTags.append(host.addToolTip(hostRect(t.frame), owner: owner, userData: nil)) }
        }
    }

    public static func layout(widths: [CGFloat], width mainw: CGFloat) -> (origins: [NSPoint], end: NSPoint, contentHeight: CGFloat) {
        layout(widths: widths, width: mainw, heightOnly: false)
    }

    private static func layout<Widths: Collection>(widths: Widths, width mainw: CGFloat, heightOnly: Bool)
        -> (origins: [NSPoint], end: NSPoint, contentHeight: CGFloat) where Widths.Element == CGFloat {
        var point = between
        var origins: [NSPoint] = []
        if !heightOnly { origins.reserveCapacity(widths.count) }
        var iterator = widths.makeIterator()
        var next = iterator.next()
        while let w = next {
            if !heightOnly { origins.append(point) }
            point.x += w + between.x
            next = iterator.next()
            let nextWidth = next ?? min(minInputWidth, mainw / 3)
            if mainw - (point.x + nextWidth + between.x) < between.x {
                point.x = between.x
                point.y += tokenHeight + between.y
                if heightOnly && point.y + tokenHeight + between.y >= maxHeight { break }
            }
        }
        return (origins, point, max(point.y + tokenHeight + between.y, 30))
    }

    public static func height(titles: [String], width: CGFloat, font: LoomFont = .systemFont(ofSize: 14)) -> CGFloat {
        let widths = titles.lazy.map { line($0, font: font, color: nil, maxWidth: width - 40).width + tokenChrome }
        return min(layout(widths: widths, width: width, heightOnly: true).contentHeight, maxHeight)
    }

    private var appliedHeight: CGFloat?

    private func layoutContainer(animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let mainw = bounds.width
        let laid = LoomTokenizedView.layout(widths: tokenLayers.map(\.bounds.width), width: mainw)
        let springs = !LoomTokenizedView.reducesMotion
        for (t, origin) in zip(tokenLayers, laid.origins) {
            if springs, animated, !t.fresh, t.position != origin {
                let from = t.presentation()?.position ?? t.position
                t.position = origin
                t.add(LoomTokenizedView.spring("position", from: NSValue(point: from), to: NSValue(point: origin)), forKey: "position")
            } else {
                move(t, to: origin, animated: t.fresh ? false : animated)
            }
            if animated, t.fresh {
                let fadeIn = LoomTokenizedView.basic("opacity", from: Float(0), to: Float(1))
                t.add(fadeIn, forKey: "opacity")
                t.clear.add(fadeIn, forKey: "opacity")
                if springs {
                    let popped = LoomTokenizedView.scaled(LoomTokenizedView.poppedScale, size: t.bounds.size)
                    t.add(LoomTokenizedView.spring("transform", from: NSValue(caTransform3D: popped), to: NSValue(caTransform3D: CATransform3DIdentity)), forKey: "transform")
                }
            }
            t.fresh = false
        }
        let point = laid.end
        inputFrame = NSRect(x: point.x, y: point.y + 3, width: mainw - point.x - LoomTokenizedView.between.x, height: 16)
        placeInput()
        move(placeholder, to: NSPoint(x: point.x + 6, y: point.y + 3), animated: animated)
        fade(placeholder, to: tokens.isEmpty ? 1 : 0, animated: animated)
        contentHeight = laid.contentHeight
        resize(container, to: NSSize(width: mainw, height: contentHeight), animated: animated)
        let height = min(contentHeight, LoomTokenizedView.maxHeight)
        CATransaction.commit()
        if height != appliedHeight {
            let first = appliedHeight == nil
            appliedHeight = height
            resizeSelf(height: height, animated: animated && !first)
            if !first || height != frame.height { onHeight?(height, animated) }
        }
        scroll(to: bounds.minY)
        if !toolTipTags.isEmpty || tokenLayers.contains(where: { $0.toolTip != nil }) { updateToolTips() }
    }

    private func move(_ l: CALayer, to p: NSPoint, animated: Bool) {
        guard l.position != p else { return }
        let from = l.presentation()?.position ?? l.position
        l.position = p
        if animated { l.add(LoomTokenizedView.basic("position", from: NSValue(point: from), to: NSValue(point: p)), forKey: "position") }
    }

    private func fade(_ l: CALayer, to opacity: Float, animated: Bool) {
        guard l.opacity != opacity else { return }
        let from = l.presentation()?.opacity ?? l.opacity
        l.opacity = opacity
        if animated { l.add(LoomTokenizedView.basic("opacity", from: from, to: opacity), forKey: "opacity") }
    }

    private func resize(_ l: CALayer, to size: NSSize, animated: Bool) {
        guard l.bounds.size != size else { return }
        let from = l.presentation()?.bounds ?? l.bounds
        l.bounds = NSRect(origin: .zero, size: size)
        if animated { l.add(LoomTokenizedView.basic("bounds", from: NSValue(rect: from), to: NSValue(rect: l.bounds)), forKey: "bounds") }
    }

    private var shownBounds: NSRect?

    private func resizeSelf(height: CGFloat, animated: Bool) {
        let from = layer.presentation()?.bounds ?? shownBounds ?? bounds
        if frame.height != height { frame.size.height = height }
        if animated, from.height != layer.bounds.height {
            layer.add(LoomTokenizedView.basic("bounds", from: NSValue(rect: from), to: NSValue(rect: layer.bounds)), forKey: "bounds")
        }
        shownBounds = bounds
    }

    private func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != size.width
        size = newSize
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.bounds = bounds
        CATransaction.commit()
        if widthChanged {
            let previous = titleCache
            titleCache.removeAll()
            let width = maxTokenWidth
            let scale = self.scale
            for layer in tokenLayers {
                let title = layer.token.title
                if titleCache[title] == nil, let index = previous.index(forKey: title), let minimum = previous[index].value.fittingWidth,
                   minimum <= width, previous[index].value.scale == scale, layer.title.contentsScale == scale,
                   previous[index].key.utf8.elementsEqual(title.utf8) {
                    titleCache[title] = previous[index].value
                } else {
                    renderToken(layer)
                }
            }
            layoutContainer(animated: false)
        }
    }

    private func scroll(to y: CGFloat) {
        let target = min(max(0, y), max(0, contentHeight - bounds.height))
        guard scrollY != target else { return }
        scrollY = target
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.bounds = bounds
        CATransaction.commit()
        placeInput()
        if !toolTipTags.isEmpty { updateToolTips() }
        flashKnob()
    }

    private func flashKnob() {
        let h = bounds.height
        guard contentHeight > h else {
            knob?.removeFromSuperlayer()
            knob = nil
            return
        }
        let knob = self.knob ?? {
            let l = CALayer()
            l.actions = LoomTokenizedView.noActions
            l.anchorPoint = .zero
            l.cornerRadius = 3
            l.loomContinuousCorners = true
            l.backgroundColor = NSColor(white: 0, alpha: 0.5).cgColor
            l.edgeAntialiasingMask = []
            l.opacity = 0
            layer.addSublayer(l)
            self.knob = l
            return l
        }()
        let track = h - 6
        let length = (track * h / contentHeight).rounded()
        let progress = bounds.minY / (contentHeight - h)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        knob.frame = NSRect(x: bounds.width - 9, y: bounds.minY + 3 + ((track - length) * progress).rounded(), width: 6, height: length)
        knob.opacity = 0
        let a = CAKeyframeAnimation(keyPath: "opacity")
        a.values = [1, 1, 0]
        a.keyTimes = [0, 0.64, 1]
        a.duration = 0.7
        a.isRemovedOnCompletion = true
        knob.add(a, forKey: "opacity")
        CATransaction.commit()
    }

    public var scrolls: Bool { contentHeight > bounds.height }

    @discardableResult
    public func scrollWheel(with event: NSEvent) -> Bool {
        guard isEnabled, scrolls else { return false }
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 10
        scroll(to: bounds.minY - delta)
        return true
    }

    private func showPlaceholder() {
        let hidden = !input.string.isEmpty
        if placeholder.isHidden != hidden {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            placeholder.isHidden = hidden
            CATransaction.commit()
        }
    }

    private func textChanged() {
        showPlaceholder()
        if input.window?.firstResponder === input { setFocused(true) }
        onText?(input.string)
        selectedIndex = nil
    }

    private func setFocused(_ focused: Bool) {
        guard focused != isFocused else { return }
        isFocused = focused
        onFocus?(focused)
    }

    public func setString(_ string: String) {
        input.string = string
        textChanged()
    }

    public func textDidChange(_ notification: Notification) {
        LoomSingleLineEditor.normalize(input)
        textChanged()
    }

    public func textViewDidChangeSelection(_ notification: Notification) {
        if input.hasMarkedText() { showPlaceholder() }
    }

    public func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        perform(command: commandSelector)
    }

    @discardableResult
    public func perform(command: Selector) -> Bool {
        guard isEnabled else { return true }
        if command == #selector(NSResponder.insertNewline(_:)) { return true }
        let selection = input.selectedRange()
        guard selection.length == 0 else {
            selectedIndex = nil
            return false
        }
        guard selection.location == 0 else { return false }
        if command == #selector(NSResponder.moveLeft(_:)) {
            if let index = selectedIndex {
                selectedIndex = max(index - 1, 0)
            } else if !tokens.isEmpty {
                selectedIndex = tokens.count - 1
            }
            return true
        }
        if command == #selector(NSResponder.moveRight(_:)), let index = selectedIndex {
            if index + 1 == tokens.count {
                selectedIndex = nil
                input.setSelectedRange(NSRange(location: (input.string as NSString).length, length: 0))
            } else {
                selectedIndex = index + 1
            }
            return true
        }
        if command == #selector(NSResponder.deleteBackward(_:)) {
            if let index = selectedIndex {
                removeTokens([tokens[index].id], animated: true)
                if index != tokens.count {
                    selectedIndex = min(index, tokens.count - 1)
                } else {
                    selectedIndex = nil
                    input.setSelectedRange(NSRange(location: (input.string as NSString).length, length: 0))
                }
                return true
            }
            if !tokens.isEmpty {
                selectedIndex = tokens.count - 1
                return true
            }
            if let onDeleteAtStart {
                onDeleteAtStart()
                return true
            }
        }
        return false
    }

    public func focus() {
        guard isEnabled else { return }
        input.window?.makeFirstResponder(input)
    }

    private var pressed: (token: TokenLayer, onClear: Bool)?

    private func hit(_ p: NSPoint) -> (token: TokenLayer, onClear: Bool)? {
        for t in tokenLayers.reversed() where t.frame.contains(p) {
            let local = NSPoint(x: p.x - t.frame.minX, y: p.y - t.frame.minY)
            return (t, t.clear.frame.contains(local))
        }
        return nil
    }

    public func mouseDown(at p: NSPoint) {
        guard isEnabled else { return }
        pressed = hit(p)
        if pressed == nil, placeholder.opacity > 0, !placeholder.isHidden, placeholder.frame.contains(p) {
            focus()
        }
    }

    public func mouseUp(at p: NSPoint) {
        defer { pressed = nil }
        guard isEnabled, let pressed, let now = hit(p), now.token === pressed.token else { return }
        if pressed.onClear, now.onClear {
            removeTokens([pressed.token.token.id], animated: true)
        } else {
            focus()
            selectedIndex = tokens.firstIndex(of: pressed.token.token)
        }
    }

    public func accessibilityChildren(parent: NSView) -> [Any] {
        var children: [Any] = tokenLayers.map { t in
            let e = LoomTokenAccessibility()
            e.setAccessibilityRole(.button)
            e.setAccessibilityParent(parent)
            e.field = self
            e.token = t
            return e
        }
        children.append(input)
        return children
    }
}

final class LoomTokenAccessibility: NSAccessibilityElement {
    weak var field: LoomTokenizedView?
    weak var token: LoomTokenizedView.TokenLayer?

    override func accessibilityLabel() -> String? { token?.token.title }
    override func isAccessibilitySelected() -> Bool { token?.isSelected == true }

    override func accessibilityFrame() -> NSRect {
        guard let field, let host = field.host, let token, token.superlayer != nil, token.opacity > 0 else { return .zero }
        let visible = token.frame.intersection(field.bounds)
        guard !visible.isEmpty else { return .zero }
        return NSAccessibility.screenRect(fromView: host, rect: field.hostRect(visible))
    }
}

extension LoomView {
    func tokenField(at p: CGPoint) -> LoomTokenizedView? {
        guard tokenFieldControls > 0, let e = hit(runtime.root, p, { $0.kind == .tokenField })?.0 else { return nil }
        return (natives[ObjectIdentifier(e)] as? LoomTokenFieldControl)?.field
    }

    func tokenFieldPoint(_ field: LoomTokenizedView, _ p: CGPoint) -> CGPoint {
        field.localPoint(field.input.superview.map { convert(p, to: $0) } ?? p)
    }

    func tokenFieldMouseDown(_ p: CGPoint) -> Bool {
        guard let field = tokenField(at: p) else { return false }
        tokenFieldTracking = field
        field.mouseDown(at: tokenFieldPoint(field, p))
        return true
    }

    func tokenFieldMouseUp(_ p: CGPoint) -> Bool {
        guard let field = tokenFieldTracking else { return false }
        tokenFieldTracking = nil
        field.mouseUp(at: tokenFieldPoint(field, p))
        return true
    }

    func tokenFieldScrollWheel(_ event: NSEvent) -> Bool {
        guard tokenFieldControls > 0, let field = tokenField(at: convert(event.locationInWindow, from: nil)) else { return false }
        return field.scrollWheel(with: event)
    }

    public func tokenRect(_ e: Element, token id: Int64) -> CGRect? {
        guard let field = (natives[ObjectIdentifier(e)] as? LoomTokenFieldControl)?.field, let rect = field.hostRect(forToken: id) else { return nil }
        return field.input.superview.map { convert(rect, from: $0) } ?? rect
    }
}
