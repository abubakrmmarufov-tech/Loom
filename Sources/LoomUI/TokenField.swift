import AppKit
import LoomCore

final class LoomTokenFieldControl: LoomNativeTextInput, LoomHostFramedControl {
    private struct Key: Equatable {
        var background: CGColor
        var surface: CGColor
        var text: CGColor
        var secondary: CGColor
        var accentText: CGColor
        var accent: CGColor
        var accentSelect: CGColor
        var red: CGColor
        var title: String
        var font: LoomFont
        var isDark: Bool
    }

    let field: LoomTokenizedView
    private let changed: (Value) -> Void
    private var reported = ""
    private var key: Key?
    private var tokens: [LoomInputToken] = []
    private var failed: [Int64] = []
    private var applying = false
    var onSubmit: ((String) -> Void)?

    var view: NSView { field.input }
    var responder: NSResponder? { field.responder }

    init(_ element: Element, theme: LoomTheme, changed: @escaping (Value) -> Void) {
        self.changed = changed
        let key = LoomTokenFieldControl.key(element, theme)
        field = LoomTokenizedView(frame: NSRect(x: 0, y: 0, width: 200, height: 30), style: LoomTokenFieldControl.style(key, theme))
        field.isBare = element.style.stripWheel
        self.key = key
        field.onText = { [weak self] text in self?.report(text) }
        field.onTokens = { [weak self] list in self?.removed(list) }
        field.onDeleteAtStart = { [weak self] in self?.changed(.record(["removed": .null])) }
    }

    private func report(_ text: String) {
        guard !applying, text != reported else { return }
        reported = text
        changed(.string(text))
    }

    private func removed(_ list: [LoomInputToken]) {
        guard !applying else { return }
        let kept = Set(list.map(\.id))
        let gone = tokens.filter { !kept.contains($0.id) }
        tokens = list
        for t in gone { changed(.record(["removed": .int(Int(t.id))])) }
    }

    func frame(for rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: max(rect.height, 30))
    }

    func slotChanged(_ frame: CGRect) {
        field.frame = frame
    }

    func update(_ element: Element, theme: LoomTheme, animated: Bool) {
        let key = LoomTokenFieldControl.key(element, theme)
        if key != self.key {
            self.key = key
            field.style = LoomTokenFieldControl.style(key, theme)
        }
        if field.isBare != element.style.stripWheel { field.isBare = element.style.stripWheel }
        applying = true
        defer { applying = false }
        let list = LoomTokenFieldControl.tokens(element.style.steps)
        if list != tokens {
            tokens = list
            field.setTokens(list, animated: animated)
        }
        let failed = (element.style.markers.asList ?? []).compactMap { $0.asInt.map(Int64.init) }
        if failed != self.failed {
            self.failed = failed
            if failed.isEmpty { field.removeAllFailed(animated: animated) } else { field.markAsFailed(failed, animated: animated) }
        }
        let text = element.style.text
        if text != reported {
            reported = text
            if field.query != text { field.setString(text) }
        } else if field.query != text {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.report(self.field.query)
            }
        }
        let enabled = !element.style.disabled
        if field.isEnabled != enabled { field.isEnabled = enabled }
    }

    func shake() {}

    static func tokens(_ value: Value) -> [LoomInputToken] {
        (value.asList ?? []).enumerated().map { index, item in
            if case let .record(r) = item {
                return LoomInputToken(id: Int64(r["id"]?.asInt ?? index), title: r["title"]?.text ?? r["name"]?.text ?? "")
            }
            return LoomInputToken(id: Int64(index), title: item.text)
        }
    }

    static func measure(_ element: Element, maxWidth: CGFloat, theme: LoomTheme) -> CGSize {
        let width = maxWidth.isFinite ? maxWidth : 200
        return CGSize(width: width, height: LoomTokenizedView.height(titles: tokens(element.style.steps).map(\.title), width: width, font: titleFont(theme)))
    }

    private static func titleFont(_ theme: LoomTheme) -> LoomFont {
        theme.nativeFonts["tokenTitle"] ?? .systemFont(ofSize: 14)
    }

    private static func key(_ e: Element, _ theme: LoomTheme) -> Key {
        let accent = theme.color(nil, default: "accent")
        return Key(background: theme.color(e.style.background, default: "card"), surface: theme.color(nil, default: "surface"), text: theme.color(e.style.foreground, default: "text"),
                   secondary: theme.color(nil, default: "secondary"), accentText: theme.color(nil, default: "accentText"), accent: accent,
                   accentSelect: theme.colors["accentSelect"] ?? accent, red: theme.color(nil, default: "red"), title: e.style.placeholder, font: titleFont(theme), isDark: theme.isDark)
    }

    private static func style(_ key: Key, _ theme: LoomTheme) -> LoomTokenizedView.Style {
        let clearColor = key.accentText.native.withAlphaComponent(0.7).cgColor
        let themeImage = theme.images?("icon.searchClear")
        let imageScale = themeImage != nil ? theme.resolvedImageScale(fallback: 2) : 2
        return LoomTokenizedView.Style(background: key.background, grayBackground: key.surface, textColor: key.text, grayTextColor: key.secondary,
                                       underSelectColor: key.accentText, accentColor: key.accent, accentSelectColor: key.accentSelect, redColor: key.red,
                                       clearImage: tinted(themeImage, color: clearColor), placeholder: key.title, font: key.font, imageScale: imageScale)
    }

    private static func tinted(_ image: CGImage?, color: CGColor) -> CGImage {
        let w = image?.width ?? 26, h = image?.height ?? 26
        guard let ctx = LoomRasterSpace.context(width: w, height: h) else {
            preconditionFailure("failed to allocate bitmap context for token clear icon")
        }
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.interpolationQuality = .high
        if let image {
            ctx.clip(to: rect, mask: image)
            ctx.setFillColor(color)
            ctx.fill(rect)
        } else {
            ctx.setFillColor(color)
            ctx.fillEllipse(in: rect.insetBy(dx: 2, dy: 2))
            ctx.setBlendMode(.clear)
            ctx.setLineWidth(3)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: w / 2 - 5, y: h / 2 - 5)); ctx.addLine(to: CGPoint(x: w / 2 + 5, y: h / 2 + 5))
            ctx.move(to: CGPoint(x: w / 2 + 5, y: h / 2 - 5)); ctx.addLine(to: CGPoint(x: w / 2 - 5, y: h / 2 + 5))
            ctx.strokePath()
        }
        guard let rendered = ctx.makeImage() else {
            preconditionFailure("failed to render token clear icon")
        }
        return rendered
    }
}
