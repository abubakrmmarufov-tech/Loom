import AppKit
import LoomCore
import LoomCompiler
@_spi(LoomTools) import LoomUI

struct EditorPalette {
    let text, keyword, view, string, number, comment, enumCase, binding, symbol: NSColor

    static func current(dark: Bool) -> EditorPalette {
        func c(_ hex: UInt32) -> NSColor { EditorDesign.color(hex) }
        return dark
            ? EditorPalette(text: c(0xE5E9F0), keyword: c(0xF472B6), view: c(0x67D8FF), string: c(0xFF8E7A), number: c(0xE9D27B), comment: c(0x707D8F), enumCase: c(0xC099FF), binding: c(0xFFB463), symbol: c(0x8E9BB0))
            : EditorPalette(text: c(0x1B1F27), keyword: c(0xA626A4), view: c(0x0E6BA8), string: c(0xC43326), number: c(0x175CD3), comment: c(0x7B8794), enumCase: c(0x6D28D9), binding: c(0xB45309), symbol: c(0x52606D))
    }

    func color(_ kind: LoomToken.Kind) -> NSColor {
        switch kind {
        case .keyword: return keyword
        case .view: return view
        case .string, .interpolation: return string
        case .number: return number
        case .comment: return comment
        case .enumCase: return enumCase
        case .binding: return binding
        case .symbol: return symbol
        case .identifier: return text
        }
    }
}

struct CodeDiagnosticMark: Equatable {
    let line: Int
    let column: Int
    let range: NSRange
    let message: String
    let isError: Bool
    let hasQuickFix: Bool
}

final class CodeMinimapView: NSView {
    static let defaultWidth = EditorMinimap.defaultWidth

    weak var textView: LoomCodeTextView?
    weak var scrollView: NSScrollView?
    var diagnostics: [CodeDiagnosticMark] = [] { didSet { needsDisplay = true } }
    private var renderedImage: CGImage?
    private var renderedLines = 0
    private var renderedDark: Bool?
    private var pendingRender: DispatchWorkItem?
    private var dragging = false

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityRole(.scrollBar)
        setAccessibilityLabel("Code minimap")
        setAccessibilityIdentifier("editor.minimap")
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        pendingRender?.cancel()
    }

    private var isDark: Bool { effectiveAppearance.loomIsDark }

    func scheduleRender(immediate: Bool = false) {
        pendingRender?.cancel()
        guard !isHidden else { return }
        if immediate {
            rebuildBitmap()
            return
        }
        let work = DispatchWorkItem { [weak self] in self?.rebuildBitmap() }
        pendingRender = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: work)
    }

    func syncViewport() {
        guard !isHidden else { return }
        needsDisplay = true
    }

    @available(macOS 10.14, *)
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if renderedDark != isDark { scheduleRender(immediate: true) }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = abs(newSize.width - frame.width) > 1
        super.setFrameSize(newSize)
        if changed && !isHidden { scheduleRender() }
    }

    private func rebuildBitmap() {
        pendingRender = nil
        guard !isHidden, let tv = textView else { return }
        let dark = isDark
        renderedDark = dark
        let raster = EditorMinimap.Raster(text: tv.string, boundsWidth: bounds.width)
        renderedLines = raster.lineCount
        guard let ctx = CGContext(data: nil, width: raster.pixelWidth, height: raster.pixelHeight,
                                  bitsPerComponent: 8, bytesPerRow: raster.pixelWidth * 4,
                                  space: EditorDesign.sRGBColorSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.scaleBy(x: raster.scaleX, y: raster.scaleY)
        ctx.translateBy(x: 0, y: CGFloat(raster.logicalHeight))
        ctx.scaleBy(x: 1, y: -1)
        let palette = EditorPalette.current(dark: dark)
        let normalColor = palette.text.withAlphaComponent(0.32).cgColor
        let keywordColor = palette.keyword.withAlphaComponent(0.55).cgColor
        let viewColor = palette.view.withAlphaComponent(0.58).cgColor
        let stringColor = palette.string.withAlphaComponent(0.52).cgColor
        let commentColor = palette.comment.withAlphaComponent(0.35).cgColor

        raster.forEachRow { rect, role in
            let color: CGColor
            switch role {
            case .normal: color = normalColor
            case .keyword: color = keywordColor
            case .view: color = viewColor
            case .string: color = stringColor
            case .comment: color = commentColor
            }
            ctx.setFillColor(color)
            ctx.fill(rect)
        }
        renderedImage = ctx.makeImage()
        needsDisplay = true
    }

    private var minimapLayout: EditorMinimap.Layout {
        EditorMinimap.Layout(renderedLines: renderedLines, bounds: bounds.size)
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = isDark
        EditorDesign.editorBackground(dark: dark).setFill()
        dirtyRect.fill()

        EditorDesign.separator(dark: dark).setFill()
        NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()

        let layout = minimapLayout
        if let image = renderedImage, let ctx = NSGraphicsContext.current?.cgContext {
            ctx.saveGState()
            ctx.interpolationQuality = .low
            let target = CGRect(x: 0, y: 0, width: bounds.width, height: layout.contentHeight)
            ctx.translateBy(x: 0, y: target.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: target.width, height: target.height))
            ctx.restoreGState()
        }

        for mark in diagnostics {
            guard let rect = layout.diagnosticRect(line: mark.line) else { continue }
            (mark.isError ? EditorDesign.error(dark: dark) : EditorDesign.warning(dark: dark)).withAlphaComponent(0.85).setFill()
            rect.fill()
        }

        guard let scroll = scrollView, let doc = scroll.documentView else { return }
        let sliderRect = layout.sliderRect(documentHeight: doc.bounds.height, visible: scroll.documentVisibleRect)
        EditorDesign.accent(dark: dark).withAlphaComponent(dark ? 0.18 : 0.12).setFill()
        NSBezierPath(roundedRect: sliderRect, xRadius: 3, yRadius: 3).fill()
        EditorDesign.accent(dark: dark).withAlphaComponent(dark ? 0.36 : 0.28).setStroke()
        let border = NSBezierPath(roundedRect: sliderRect.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
        border.lineWidth = 1
        border.stroke()
    }

    private func scrollTo(point: NSPoint) {
        guard let scroll = scrollView, let doc = scroll.documentView else { return }
        let targetY = minimapLayout.scrollOffset(pointY: point.y, documentHeight: doc.bounds.height,
                                                 visibleHeight: scroll.documentVisibleRect.height)
        doc.scroll(NSPoint(x: 0, y: targetY))
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        dragging = true
        scrollTo(point: convert(event.locationInWindow, from: nil))
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging else { return }
        scrollTo(point: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        dragging = false
    }
}

struct LineOffsetIndex {
    private(set) var starts: [Int] = [0]
    private(set) var totalLength = 0
    private(set) var mayContainNonASCII = false

    var lineCount: Int { starts.count }

    mutating func rebuild(_ text: String) {
        let utf16 = text.utf16
        totalLength = utf16.count
        starts.removeAll(keepingCapacity: true)
        starts.append(0)
        mayContainNonASCII = false
        var offset = 0
        for codeUnit in utf16 {
            offset += 1
            if codeUnit == 10 {
                starts.append(offset)
            } else if codeUnit > 127 {
                mayContainNonASCII = true
            }
        }
    }

    mutating func applyEdit(range: NSRange, replacement: String, newLength: Int) -> Bool {
        let replacementUnits = replacement.utf16
        guard !replacementUnits.contains(10) else { return false }
        let replacementLength = replacementUnits.count
        guard totalLength - range.length + replacementLength == newLength else { return false }
        let lineIndex = line(forOffset: range.location) - 1
        let nextStart = lineIndex + 1 < starts.count ? starts[lineIndex + 1] : totalLength + 1
        guard NSMaxRange(range) < nextStart else { return false }
        let delta = replacementLength - range.length
        totalLength = newLength
        if !mayContainNonASCII { mayContainNonASCII = replacementUnits.contains { $0 > 127 } }
        if delta != 0 {
            for i in (lineIndex + 1)..<starts.count { starts[i] += delta }
        }
        return true
    }

    func line(forOffset offset: Int) -> Int {
        guard !starts.isEmpty else { return 1 }
        let clamped = max(0, min(offset, totalLength))
        var low = 0
        var high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) >> 1
            if starts[mid] <= clamped {
                low = mid
            } else {
                high = mid - 1
            }
        }
        return low + 1
    }

    func lineAndColumn(forOffset offset: Int) -> (line: Int, column: Int) {
        let lineNum = line(forOffset: offset)
        let start = starts[min(lineNum - 1, starts.count - 1)]
        return (lineNum, max(1, offset - start + 1))
    }

    func offset(forLine line: Int) -> Int {
        guard !starts.isEmpty else { return 0 }
        let idx = max(0, min(line - 1, starts.count - 1))
        return starts[idx]
    }
}

enum LoomCodeInlineColor: Equatable {
    case token(String)
    case hex(String)
}

private enum LoomCodeLineScanner {
    private static let colorModifiers: [[UInt8]] = [
        Array("color".utf8),
        Array("background".utf8),
        Array("fill".utf8),
        Array("tint".utf8),
        Array("border".utf8),
    ]
    private static let colorKeyword: [UInt8] = Array("color".utf8)
    private static let imageCallNames: [[UInt8]] = [
        Array("Image".utf8),
        Array("RowIcon".utf8),
    ]
    private static let nameKeyword: [UInt8] = Array("name".utf8)

    static func colorTokens(in line: String, limit: Int) -> [LoomCodeInlineColor] {
        guard limit > 0, !line.isEmpty else { return [] }
        let utf8 = line.utf8
        let end = utf8.endIndex
        var result: [LoomCodeInlineColor] = []
        var cur = utf8.startIndex
        while cur < end && result.count < limit {
            switch utf8[cur] {
            case 46:
                if let (name, next) = scanModifierColor(in: line, utf8: utf8, from: cur) {
                    result.append(.token(name))
                    cur = next
                    continue
                }
            case 99:
                if let (name, next) = scanNamedColor(in: line, utf8: utf8, from: cur) {
                    result.append(.token(name))
                    cur = next
                    continue
                }
            case 34:
                if let (hex, next) = scanHexLiteral(in: utf8, from: cur) {
                    result.append(.hex(hex))
                    cur = next
                    continue
                }
            default:
                break
            }
            utf8.formIndex(after: &cur)
        }
        return result
    }

    static func imageCalls(in line: String, limit: Int) -> [String] {
        guard limit > 0, !line.isEmpty else { return [] }
        let utf8 = line.utf8
        let end = utf8.endIndex
        var result: [String] = []
        var cur = utf8.startIndex
        while cur < end && result.count < limit {
            let byte = utf8[cur]
            if (byte == 73 || byte == 82), let (name, next) = scanImageCall(in: line, utf8: utf8, from: cur) {
                result.append(name)
                cur = next
                continue
            }
            utf8.formIndex(after: &cur)
        }
        return result
    }

    private static func matchBytes(_ target: [UInt8], in utf8: String.UTF8View, at start: String.UTF8View.Index) -> String.UTF8View.Index? {
        var cur = start
        let end = utf8.endIndex
        for expected in target {
            guard cur < end, utf8[cur] == expected else { return nil }
            utf8.formIndex(after: &cur)
        }
        return cur
    }

    private static func skipWhitespace(in text: String, utf8: String.UTF8View, from start: String.UTF8View.Index) -> String.UTF8View.Index {
        var cur = start
        let end = utf8.endIndex
        while cur < end {
            let byte = utf8[cur]
            if byte == 32 || (byte >= 9 && byte <= 13) {
                utf8.formIndex(after: &cur)
                continue
            }
            if byte >= 128, let scalarIdx = cur.samePosition(in: text.unicodeScalars),
               text.unicodeScalars[scalarIdx].properties.isWhitespace {
                let nextScalar = text.unicodeScalars.index(after: scalarIdx)
                cur = nextScalar.samePosition(in: utf8) ?? end
                continue
            }
            break
        }
        return cur
    }

    private static func isIdentifierStart(_ byte: UInt8) -> Bool {
        (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
    }

    private static func isIdentifierContinue(_ byte: UInt8) -> Bool {
        isIdentifierStart(byte) || (byte >= 48 && byte <= 57) || byte == 95
    }

    private static func isHexDigit(_ byte: UInt8) -> Bool {
        (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 70) || (byte >= 97 && byte <= 102)
    }

    private static func scanIdentifier(in utf8: String.UTF8View, from start: String.UTF8View.Index) -> (String, String.UTF8View.Index)? {
        let end = utf8.endIndex
        guard start < end, isIdentifierStart(utf8[start]) else { return nil }
        var cur = utf8.index(after: start)
        while cur < end, isIdentifierContinue(utf8[cur]) {
            utf8.formIndex(after: &cur)
        }
        return (String(decoding: utf8[start..<cur], as: UTF8.self), cur)
    }

    private static func scanModifierColor(in text: String, utf8: String.UTF8View, from dotIdx: String.UTF8View.Index) -> (String, String.UTF8View.Index)? {
        let end = utf8.endIndex
        let afterDot = utf8.index(after: dotIdx)
        var afterName: String.UTF8View.Index?
        for modifier in colorModifiers {
            if let matched = matchBytes(modifier, in: utf8, at: afterDot) {
                afterName = matched
                break
            }
        }
        guard let afterName else { return nil }
        let openParen = skipWhitespace(in: text, utf8: utf8, from: afterName)
        guard openParen < end, utf8[openParen] == 40 else { return nil }
        var cur = utf8.index(after: openParen)
        while cur < end {
            let byte = utf8[cur]
            if byte == 41 || byte == 10 { return nil }
            if byte == 46 {
                let identStart = utf8.index(after: cur)
                if let match = scanIdentifier(in: utf8, from: identStart) {
                    return match
                }
            }
            utf8.formIndex(after: &cur)
        }
        return nil
    }

    private static func scanNamedColor(in text: String, utf8: String.UTF8View, from start: String.UTF8View.Index) -> (String, String.UTF8View.Index)? {
        let end = utf8.endIndex
        guard let afterColor = matchBytes(colorKeyword, in: utf8, at: start) else { return nil }
        let colonIdx = skipWhitespace(in: text, utf8: utf8, from: afterColor)
        guard colonIdx < end, utf8[colonIdx] == 58 else { return nil }
        let dotIdx = skipWhitespace(in: text, utf8: utf8, from: utf8.index(after: colonIdx))
        guard dotIdx < end, utf8[dotIdx] == 46 else { return nil }
        return scanIdentifier(in: utf8, from: utf8.index(after: dotIdx))
    }

    private static func scanHexLiteral(in utf8: String.UTF8View, from quoteIdx: String.UTF8View.Index) -> (String, String.UTF8View.Index)? {
        let end = utf8.endIndex
        let hashIdx = utf8.index(after: quoteIdx)
        guard hashIdx < end, utf8[hashIdx] == 35 else { return nil }
        var cur = utf8.index(after: hashIdx)
        var digits = 0
        while cur < end, isHexDigit(utf8[cur]) {
            digits += 1
            if digits > 8 { return nil }
            utf8.formIndex(after: &cur)
        }
        guard (digits == 6 || digits == 8), cur < end, utf8[cur] == 34 else { return nil }
        return (String(decoding: utf8[hashIdx..<cur], as: UTF8.self), utf8.index(after: cur))
    }

    private static func scanImageCall(in text: String, utf8: String.UTF8View, from start: String.UTF8View.Index) -> (String, String.UTF8View.Index)? {
        let end = utf8.endIndex
        var afterName: String.UTF8View.Index?
        for callName in imageCallNames {
            if let matched = matchBytes(callName, in: utf8, at: start) {
                afterName = matched
                break
            }
        }
        guard let afterName else { return nil }
        let openParen = skipWhitespace(in: text, utf8: utf8, from: afterName)
        guard openParen < end, utf8[openParen] == 40 else { return nil }
        var cur = skipWhitespace(in: text, utf8: utf8, from: utf8.index(after: openParen))
        if let afterLabel = matchBytes(nameKeyword, in: utf8, at: cur) {
            let colonIdx = skipWhitespace(in: text, utf8: utf8, from: afterLabel)
            if colonIdx < end, utf8[colonIdx] == 58 {
                cur = skipWhitespace(in: text, utf8: utf8, from: utf8.index(after: colonIdx))
            }
        }
        guard cur < end, utf8[cur] == 34 else { return nil }
        let valueStart = utf8.index(after: cur)
        cur = valueStart
        while cur < end {
            let byte = utf8[cur]
            if byte == 34 {
                guard cur > valueStart else { return nil }
                return (String(decoding: utf8[valueStart..<cur], as: UTF8.self), utf8.index(after: cur))
            }
            if byte == 10 || byte == 92 { return nil }
            utf8.formIndex(after: &cur)
        }
        return nil
    }
}

final class LoomCodeTextView: NSTextView {
    var usesLoomCompletions = true
    var completionProvider: ((String, Int) -> (NSRange, [LoomCompletionItem]))?
    var completionData: (() -> LoomCompletionData?)?
    var signatureProvider: ((String, Int) -> LoomSignatureHelp?)?
    var docProvider: ((String, Int) -> (NSRange, LoomDocEntry)?)?
    var themeProvider: (() -> LoomTheme)?
    var imageResolver: ((String) -> NSImage?)?
    var onSave: (() -> Void)?
    var onFormat: (() -> Void)?
    var onToggleLibrary: (() -> Void)?
    var onJumpToRange: ((NSRange) -> Void)?
    var onJumpToDoc: ((LoomDocEntry) -> Void)?
    var onKeyCommand: ((NSEvent) -> Bool)?
    weak var fallbackUndo: UndoManager?
    let popup = CompletionPopup()
    let docPopover = DocPopover()
    let signaturePopover = SignatureHelpPopover()
    var lineIndex = LineOffsetIndex()
    var editingLanguage: LoomCodeEditorView.Language = .loom
    var diagnosticMarks: [CodeDiagnosticMark] = [] {
        didSet {
            if diagnosticMarks != oldValue { needsDisplay = true }
        }
    }
    private var suppressCompletion = false
    private var hoverTracking: NSTrackingArea?
    private var pendingHover: DispatchWorkItem?
    private var hoveredRange: NSRange?
    private var linkHighlightRange: NSRange?
    private var matchedBrackets: (Int, Int)?
    private var imagePreviewCache: [String: NSImage] = [:]
    private var lastCacheDark: Bool?

    private var undoTarget: UndoManager? {
        if let own = undoManager, own.canUndo { return own }
        return fallbackUndo ?? undoManager
    }

    private var redoTarget: UndoManager? {
        if let own = undoManager, own.canRedo { return own }
        return fallbackUndo ?? undoManager
    }

    @objc func undo(_ sender: Any?) {
        undoTarget?.undo()
    }

    @objc func redo(_ sender: Any?) {
        redoTarget?.redo()
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)):
            let target = undoTarget
            (item as? NSMenuItem)?.title = target?.undoMenuItemTitle ?? "Undo"
            return target?.canUndo == true
        case #selector(redo(_:)):
            let target = redoTarget
            (item as? NSMenuItem)?.title = target?.redoMenuItemTitle ?? "Redo"
            return target?.canRedo == true
        default:
            return super.validateUserInterfaceItem(item)
        }
    }

    static let pairs: [Character: Character] = ["(": ")", "[": "]", "{": "}"]
    static let closers: Set<Character> = [")", "]", "}"]
    static let ignoredBracket = NSAttributedString.Key("LoomIgnoredBracket")
    private static let openToCloseUTF16: [unichar: unichar] = [40: 41, 91: 93, 123: 125]
    private static let closeToOpenUTF16: [unichar: unichar] = [41: 40, 93: 91, 125: 123]

    deinit {
        pendingHover?.cancel()
        popup.hide()
        docPopover.hide()
        signaturePopover.hide()
    }

    var isDarkAppearance: Bool { effectiveAppearance.loomIsDark }

    static func codeFont() -> NSFont {
        (LoomFont.loomMonospaced(ofSize: 12.5, weight: .regular) as NSFont)
    }

    static func codeParagraphStyle() -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 19
        style.maximumLineHeight = 19
        return style
    }

    func configure() {
        popup.onAccept = { [weak self] item in self?.accept(item) }
        setAccessibilityRole(.textArea)
        setAccessibilityLabel("Loom code editor")
        setAccessibilityIdentifier("editor.code")
        applyEditorAppearance()
    }

    func applyEditorAppearance() {
        let dark = isDarkAppearance
        backgroundColor = EditorDesign.editorBackground(dark: dark)
        insertionPointColor = EditorDesign.accent(dark: dark)
        selectedTextAttributes = [
            .backgroundColor: EditorDesign.accent(dark: dark).withAlphaComponent(dark ? 0.30 : 0.18),
        ]
        if lastCacheDark != dark {
            lastCacheDark = dark
            imagePreviewCache.removeAll()
        }
        needsDisplay = true
    }

    func refreshInlineImagePreviews() {
        imagePreviewCache.removeAll()
        needsDisplay = true
    }

    @available(macOS 10.14, *)
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyEditorAppearance()
    }

    func rebuildLineIndex() {
        lineIndex.rebuild(string)
    }

    func updateBracketMatch() {
        let next = findMatchingBrackets()
        if next?.0 != matchedBrackets?.0 || next?.1 != matchedBrackets?.1 {
            matchedBrackets = next
            needsDisplay = true
        }
    }

    static func scanInlineColorTokens(in lineText: String, limit: Int = 3) -> [LoomCodeInlineColor] {
        LoomCodeLineScanner.colorTokens(in: lineText, limit: limit)
    }

    static func scanInlineImageCalls(in lineText: String, limit: Int = 2) -> [String] {
        LoomCodeLineScanner.imageCalls(in: lineText, limit: limit)
    }

    func findMatchingBrackets() -> (Int, Int)? {
        let sel = selectedRange()
        guard sel.length == 0 else { return nil }
        let ns = string as NSString
        let len = ns.length
        guard len > 1 else { return nil }
        let candidates = [sel.location - 1, sel.location].filter { $0 >= 0 && $0 < len }
        let maxScan = 4096
        let storage = textStorage
        func ignoresBracket(at index: Int) -> Bool {
            storage?.attribute(Self.ignoredBracket, at: index, effectiveRange: nil) != nil
        }
        for idx in candidates {
            let ch = ns.character(at: idx)
            if let close = Self.openToCloseUTF16[ch], !ignoresBracket(at: idx) {
                var depth = 1
                let limit = min(len - 1, idx + maxScan)
                var i = idx + 1
                while i <= limit {
                    let cur = ns.character(at: i)
                    if cur == ch, !ignoresBracket(at: i) { depth += 1 }
                    else if cur == close, !ignoresBracket(at: i) {
                        depth -= 1
                        if depth == 0 { return (idx, i) }
                    }
                    i += 1
                }
            } else if let open = Self.closeToOpenUTF16[ch], !ignoresBracket(at: idx) {
                var depth = 1
                let limit = max(0, idx - maxScan)
                var i = idx - 1
                while i >= limit {
                    let cur = ns.character(at: i)
                    if cur == ch, !ignoresBracket(at: i) { depth += 1 }
                    else if cur == open, !ignoresBracket(at: i) {
                        depth -= 1
                        if depth == 0 { return (i, idx) }
                    }
                    i -= 1
                }
            }
        }
        return nil
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let lm = layoutManager, let tc = textContainer else { return }
        let dark = isDarkAppearance
        let sel = selectedRange()
        if sel.length == 0, let line = lineRect(at: sel.location) {
            let band = NSRect(x: 0, y: line.minY, width: bounds.width, height: line.height)
            if band.intersects(rect) {
                EditorDesign.currentLine(dark: dark).setFill()
                band.fill()
            }
        }
        let nsLen = (string as NSString).length
        if let pair = matchedBrackets, pair.0 < nsLen, pair.1 < nsLen {
            let fill = EditorDesign.bracketFill(dark: dark)
            let stroke = EditorDesign.bracketBorder(dark: dark)
            for pos in [pair.0, pair.1] {
                let glyph = lm.glyphIndexForCharacter(at: pos)
                if glyph < lm.numberOfGlyphs {
                    var box = lm.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: tc)
                    box.origin.x += textContainerOrigin.x
                    box.origin.y += textContainerOrigin.y
                    if box.intersects(rect) {
                        let rounded = box.insetBy(dx: -1, dy: 1)
                        let path = NSBezierPath(roundedRect: rounded, xRadius: 3, yRadius: 3)
                        fill.setFill()
                        path.fill()
                        stroke.setStroke()
                        path.lineWidth = 1
                        path.stroke()
                    }
                }
            }
        }
        drawDiagnosticSquiggles(in: rect, lm: lm, tc: tc, dark: dark)
    }

    private func drawDiagnosticSquiggles(in rect: NSRect, lm: NSLayoutManager, tc: NSTextContainer, dark: Bool) {
        guard !popup.isVisible, !diagnosticMarks.isEmpty else { return }
        let length = (string as NSString).length
        for mark in diagnosticMarks {
            guard mark.range.location >= 0, mark.range.location < length else { continue }
            let clamped = NSRange(location: mark.range.location, length: max(1, min(mark.range.length, length - mark.range.location)))
            let glyphRange = lm.glyphRange(forCharacterRange: clamped, actualCharacterRange: nil)
            guard glyphRange.length > 0 else { continue }
            var box = lm.boundingRect(forGlyphRange: glyphRange, in: tc)
            box.origin.x += textContainerOrigin.x
            box.origin.y += textContainerOrigin.y
            let waveRect = NSRect(x: box.minX, y: box.maxY - 3, width: max(10, box.width), height: 4)
            guard waveRect.intersects(rect) else { continue }
            let color = mark.isError ? EditorDesign.error(dark: dark) : EditorDesign.warning(dark: dark)
            color.setStroke()
            let path = NSBezierPath()
            path.lineWidth = 1.25
            let step: CGFloat = 3.0
            let amp: CGFloat = 1.5
            let baseY = box.maxY - 1.5
            var x = box.minX
            var up = true
            path.move(to: NSPoint(x: x, y: baseY))
            while x < box.maxX {
                let nextX = min(box.maxX, x + step)
                path.line(to: NSPoint(x: nextX, y: baseY + (up ? -amp : amp)))
                up.toggle()
                x = nextX
            }
            path.stroke()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawInlineDecorations(in: dirtyRect)
    }

    private func drawInlineDecorations(in dirtyRect: NSRect) {
        guard let lm = layoutManager, let tc = textContainer else { return }
        let ns = string as NSString
        guard ns.length > 0 else { return }
        let dark = isDarkAppearance
        let visibleGlyphs = lm.glyphRange(forBoundingRect: dirtyRect, in: tc)
        guard visibleGlyphs.length > 0 else { return }
        let visibleChars = lm.characterRange(forGlyphRange: visibleGlyphs, actualGlyphRange: nil)
        let theme = themeProvider?() ?? (dark ? .dark : .light)

        var diagnosticsByLine: [Int: CodeDiagnosticMark] = [:]
        if !popup.isVisible {
            for mark in diagnosticMarks where mark.line > 0 {
                if let existing = diagnosticsByLine[mark.line] {
                    if !existing.isError && mark.isError { diagnosticsByLine[mark.line] = mark }
                } else {
                    diagnosticsByLine[mark.line] = mark
                }
            }
        }

        var offset = ns.lineRange(for: NSRange(location: visibleChars.location, length: 0)).location
        let maxOffset = min(ns.length, NSMaxRange(visibleChars))
        while offset < maxOffset {
            let lineRange = ns.lineRange(for: NSRange(location: offset, length: 0))
            let lineText = ns.substring(with: lineRange)
            let lineNumber = lineIndex.line(forOffset: lineRange.location)
            let contentEnd = lineRange.location + lineText.trimmingCharacters(in: .newlines).utf16.count
            let endChar = max(lineRange.location, min(contentEnd > 0 ? contentEnd - 1 : lineRange.location, ns.length - 1))
            let endGlyph = lm.glyphIndexForCharacter(at: endChar)
            var used = lm.lineFragmentUsedRect(forGlyphAt: endGlyph, effectiveRange: nil)
            used.origin.x += textContainerOrigin.x
            used.origin.y += textContainerOrigin.y
            var cursorX = used.maxX + 12

            var swatches: [(NSColor, String)] = []
            for token in Self.scanInlineColorTokens(in: lineText) {
                switch token {
                case let .token(name):
                    if let cg = theme.colors[name], let c = NSColor(cgColor: cg) {
                        swatches.append((c, "." + name))
                    }
                case let .hex(hex):
                    if let c = EditorDesign.parseHexColor(hex) {
                        swatches.append((c, hex))
                    }
                }
            }
            for (swatchColor, _) in swatches {
                guard cursorX + 14 < bounds.width - 12 else { break }
                let box = NSRect(x: cursorX, y: used.midY - 5.5, width: 11, height: 11)
                let path = NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3)
                swatchColor.setFill()
                path.fill()
                NSColor.labelColor.withAlphaComponent(dark ? 0.35 : 0.22).setStroke()
                path.lineWidth = 0.75
                path.stroke()
                cursorX += 15
            }

            for name in Self.scanInlineImageCalls(in: lineText) {
                guard cursorX + 18 < bounds.width - 12 else { break }
                if let preview = resolvePreviewImage(name, dark: dark) {
                    let pill = NSRect(x: cursorX, y: used.midY - 7.5, width: 17, height: 15)
                    let bg = NSBezierPath(roundedRect: pill, xRadius: 3.5, yRadius: 3.5)
                    EditorDesign.surface(dark: dark).setFill()
                    bg.fill()
                    EditorDesign.separator(dark: dark).setStroke()
                    bg.lineWidth = 0.75
                    bg.stroke()
                    preview.draw(in: pill.insetBy(dx: 2.5, dy: 1.5))
                    cursorX += 21
                }
            }

            if let mark = diagnosticsByLine[lineNumber], cursorX + 48 < bounds.width - 8 {
                let tint = mark.isError ? EditorDesign.error(dark: dark) : EditorDesign.warning(dark: dark)
                let glyph = mark.isError ? "⊗" : "▲"
                let maxWidth = bounds.width - cursorX - 10
                let labelText = "\(glyph) \(mark.message)" as NSString
                let para = NSMutableParagraphStyle()
                para.lineBreakMode = .byTruncatingTail
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 10.5, weight: .medium),
                    .foregroundColor: tint,
                    .paragraphStyle: para,
                ]
                let measured = labelText.size(withAttributes: attrs)
                let pillWidth = min(maxWidth, measured.width + 14)
                let pill = NSRect(x: cursorX, y: used.midY - 8, width: pillWidth, height: 16)
                let path = NSBezierPath(roundedRect: pill, xRadius: 4, yRadius: 4)
                tint.withAlphaComponent(dark ? 0.16 : 0.11).setFill()
                path.fill()
                tint.withAlphaComponent(dark ? 0.35 : 0.25).setStroke()
                path.lineWidth = 0.75
                path.stroke()
                labelText.draw(in: NSRect(x: pill.minX + 7, y: pill.minY + 1.5, width: pill.width - 14, height: 14), withAttributes: attrs)
            }

            let next = NSMaxRange(lineRange)
            if next <= offset { break }
            offset = next
        }
    }

    private func resolvePreviewImage(_ rawName: String, dark: Bool) -> NSImage? {
        let name = rawName.hasPrefix("sf:") ? String(rawName.dropFirst(3)) : rawName
        if let cached = imagePreviewCache[name] { return cached }
        var resolved: NSImage?
        if let custom = imageResolver?(rawName) ?? imageResolver?(name) {
            resolved = custom
        } else if let themeImg = themeProvider?().images?(name) {
            resolved = NSImage(cgImage: themeImg, size: NSSize(width: themeImg.width, height: themeImg.height))
        } else if #available(macOS 11.0, *), !name.isEmpty,
                  name.utf8.allSatisfy({ ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 46 }),
                  let sym = NSImage(systemSymbolName: name, accessibilityDescription: nil) {
            let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
            let configured = sym.withSymbolConfiguration(config) ?? sym
            let tinted = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
                EditorDesign.text(dark: dark).set()
                configured.draw(in: rect)
                rect.fill(using: .sourceAtop)
                return true
            }
            resolved = tinted
        }
        if let resolved {
            if imagePreviewCache.count >= 128 { imagePreviewCache.removeAll() }
            imagePreviewCache[name] = resolved
        }
        return resolved
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = hoverTracking { removeTrackingArea(t) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTracking = area
    }

    private func char(at index: Int) -> Character? {
        let ns = string as NSString
        guard index >= 0, index < ns.length, let scalar = Unicode.Scalar(ns.character(at: index)) else { return nil }
        return Character(scalar)
    }

    private func characterOffset(at windowPoint: NSPoint) -> Int? {
        guard let lm = layoutManager, let tc = textContainer else { return nil }
        let viewPoint = convert(windowPoint, from: nil)
        let containerPoint = NSPoint(x: viewPoint.x - textContainerOrigin.x, y: viewPoint.y - textContainerOrigin.y)
        guard containerPoint.x >= 0, containerPoint.y >= 0 else { return nil }
        let glyphIndex = lm.glyphIndex(for: containerPoint, in: tc, fractionOfDistanceThroughGlyph: nil)
        guard glyphIndex < lm.numberOfGlyphs else { return nil }
        let glyphRect = lm.boundingRect(forGlyphRange: NSRange(location: glyphIndex, length: 1), in: tc)
        guard glyphRect.insetBy(dx: -4, dy: -2).contains(containerPoint) else { return nil }
        let charIndex = lm.characterIndexForGlyph(at: glyphIndex)
        return charIndex < (string as NSString).length ? charIndex : nil
    }

    private func screenAnchor(for range: NSRange) -> NSRect {
        let ns = string as NSString
        let clamped = NSRange(location: max(0, min(range.location, ns.length)), length: max(0, min(range.length, max(0, ns.length - max(0, range.location)))))
        return firstRect(forCharacterRange: clamped, actualRange: nil)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let jumpModifier = flags.contains(.command) || flags.contains(.option)

        guard let offset = characterOffset(at: event.locationInWindow) else {
            clearLinkHighlight()
            pendingHover?.cancel()
            hoveredRange = nil
            if !docPopover.contains(screenPoint: NSEvent.mouseLocation) {
                docPopover.hide()
            }
            return
        }

        if jumpModifier {
            if let (range, _) = docProvider?(string, offset) {
                setLinkHighlight(range)
                NSCursor.pointingHand.set()
            } else {
                clearLinkHighlight()
            }
        } else {
            clearLinkHighlight()
        }

        guard !popup.isVisible else {
            docPopover.hide()
            return
        }

        if let current = hoveredRange, NSLocationInRange(offset, current), docPopover.isVisible {
            return
        }
        pendingHover?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.showHoverDoc(at: offset)
        }
        pendingHover = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        clearLinkHighlight()
        pendingHover?.cancel()
        hoveredRange = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self else { return }
            if !self.docPopover.contains(screenPoint: NSEvent.mouseLocation) {
                self.docPopover.hide()
            }
        }
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if !flags.contains(.command) && !flags.contains(.option) {
            clearLinkHighlight()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if (flags.contains(.command) || flags.contains(.option)), let offset = characterOffset(at: event.locationInWindow) {
            if jumpAt(offset: offset) {
                clearLinkHighlight()
                return
            }
        }
        popup.hide()
        docPopover.hide()
        super.mouseDown(with: event)
    }

    private func diagnosticHover(at offset: Int) -> (NSRange, LoomDocEntry)? {
        for mark in diagnosticMarks where NSLocationInRange(offset, mark.range) {
            let title = mark.isError ? "Compile Error" : "Compiler Warning"
            let sig = "Line \(mark.line), Column \(mark.column)"
            let hint = mark.hasQuickFix ? "A quick fix is available in the Diagnostics panel." : nil
            let entry = LoomDocEntry(name: title, qualifiedName: title, category: "Diagnostics", kind: .keyword,
                                     signature: sig, summary: mark.message, detail: mark.message, example: hint)
            return (mark.range, entry)
        }
        return nil
    }

    private func previewAttachment(for doc: LoomDocEntry, range: NSRange) -> DocPreviewAttachment? {
        let theme = themeProvider?() ?? (isDarkAppearance ? .dark : .light)
        if doc.kind == .token, let cg = theme.colors[doc.name] {
            let lightHex = LoomTheme.light.colors[doc.name].map(EditorDesign.hexString)
            let darkHex = LoomTheme.dark.colors[doc.name].map(EditorDesign.hexString)
            let subtitle = [lightHex.map { "Day \($0)" }, darkHex.map { "Night \($0)" }].compactMap { $0 }.joined(separator: "  ·  ")
            return .color(NSColor(cgColor: cg) ?? .labelColor, title: "." + doc.name, detail: subtitle.isEmpty ? EditorDesign.hexString(cg) : subtitle)
        }
        let ns = string as NSString
        if NSMaxRange(range) <= ns.length {
            let slice = ns.substring(with: range).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            if let hexColor = EditorDesign.parseHexColor(slice) {
                return .color(hexColor, title: slice, detail: "Literal color")
            }
            if doc.kind == .string, let img = resolvePreviewImage(slice, dark: isDarkAppearance) {
                return .image(img, title: slice)
            }
        }
        return nil
    }

    @discardableResult
    func showHoverDoc(at offset: Int) -> LoomDocEntry? {
        guard let window = window else { return nil }
        if let (range, diag) = diagnosticHover(at: offset) {
            hoveredRange = range
            let anchor = screenAnchor(for: range)
            docPopover.show(diag, range: range, anchor: anchor, parent: window, preview: nil)
            return diag
        }
        guard let (range, doc) = docProvider?(string, offset) else {
            docPopover.hide()
            hoveredRange = nil
            return nil
        }
        hoveredRange = range
        let anchor = screenAnchor(for: range)
        let preview = previewAttachment(for: doc, range: range)
        docPopover.show(doc, range: range, anchor: anchor, parent: window, preview: preview)
        return doc
    }

    func hideHoverDoc() {
        pendingHover?.cancel()
        hoveredRange = nil
        docPopover.hide()
    }

    @discardableResult
    func jumpAt(offset: Int) -> Bool {
        guard let (_, doc) = docProvider?(string, offset) else { return false }
        popup.hide()
        docPopover.hide()
        signaturePopover.hide()
        if case let .document(declRange)? = doc.sourceLocation {
            onJumpToRange?(declRange)
            return true
        }
        onJumpToDoc?(doc)
        return true
    }

    private func setLinkHighlight(_ range: NSRange) {
        guard linkHighlightRange != range else { return }
        clearLinkHighlight()
        let ns = string as NSString
        guard let lm = layoutManager, NSMaxRange(range) <= ns.length else { return }
        lm.addTemporaryAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, forCharacterRange: range)
        lm.addTemporaryAttribute(.foregroundColor, value: NSColor.linkColor, forCharacterRange: range)
        linkHighlightRange = range
    }

    private func clearLinkHighlight() {
        guard let range = linkHighlightRange, let lm = layoutManager else {
            linkHighlightRange = nil
            return
        }
        let ns = string as NSString
        if NSMaxRange(range) <= ns.length {
            lm.removeTemporaryAttribute(.underlineStyle, forCharacterRange: range)
        }
        linkHighlightRange = nil
    }

    private func canTriggerCompletion(at cursor: Int) -> Bool {
        guard usesLoomCompletions else { return true }
        let source = string as NSString
        guard cursor > 0, cursor <= source.length, let scalar = Unicode.Scalar(source.character(at: cursor - 1)) else { return false }
        return scalar == "." || scalar == "$" || scalar == "\"" || LoomCompletion.isIdentScalar(scalar)
    }

    func refreshCompletion(force: Bool) {
        guard let provider = completionProvider, let window = window, !suppressCompletion else { return }
        let caret = selectedRange()
        guard caret.length == 0 else {
            popup.hide()
            return
        }
        guard force || canTriggerCompletion(at: caret.location) else {
            popup.hide()
            refreshSignatureHelp(forceShow: false)
            return
        }
        let (range, items) = provider(string, caret.location)
        let partial = (string as NSString).substring(with: range)
        let before = char(at: range.location - 1)
        let trigger = (before == "." && !(char(at: range.location - 2)?.isNumber ?? false)) || before == "$" || (before == "\"" && LoomCompletion.isInString(string, at: caret.location))
        let exact = items.count == 1 && items[0].label == partial
        if items.isEmpty || exact || (!force && partial.isEmpty && !trigger) {
            popup.hide()
            refreshSignatureHelp(forceShow: false)
            return
        }
        docPopover.hide()
        signaturePopover.hide()
        let anchor = firstRect(forCharacterRange: NSRange(location: range.location, length: 0), actualRange: nil)
        popup.show(items: Array(items.prefix(300)), range: range, partial: partial, anchor: anchor, parent: window)
    }

    func refreshSignatureHelp(forceShow: Bool = false, resolving resolve: ((String, Int) -> LoomSignatureHelp?)? = nil) {
        guard let provider = resolve ?? signatureProvider, let window = window else {
            signaturePopover.hide()
            return
        }
        if popup.isVisible && !forceShow {
            signaturePopover.hide()
            return
        }
        let caret = selectedRange()
        guard caret.length == 0, let help = provider(string, caret.location) else {
            signaturePopover.hide()
            return
        }
        let anchor = firstRect(forCharacterRange: NSRange(location: caret.location, length: 0), actualRange: nil)
        signaturePopover.show(help, anchor: anchor, parent: window)
    }

    func hidePopovers() {
        popup.hide()
        docPopover.hide()
        signaturePopover.hide()
    }

    func hideCompletionIfCaretLeft() {
        guard popup.isVisible else { return }
        let caret = selectedRange().location
        if caret < popup.range.location || caret > NSMaxRange(popup.range) + 1 { popup.hide() }
    }

    func insertLibraryImport(_ library: String, preserving selection: NSRange) -> NSRange {
        let source = string as NSString
        var position = 0
        var insertion = 0
        var separator = "\n"
        var needsLeadingSeparator = false
        while position < source.length {
            var end = 0
            var contentsEnd = 0
            source.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: position, length: 0))
            let line = source.substring(with: NSRange(location: position, length: contentsEnd - position)).trimmingCharacters(in: .whitespaces)
            if end > contentsEnd {
                separator = source.substring(with: NSRange(location: contentsEnd, length: end - contentsEnd))
            }
            if line.hasPrefix("import ") {
                insertion = end
                needsLeadingSeparator = contentsEnd == end
            } else if !line.isEmpty && !line.hasPrefix("//") {
                break
            }
            position = end
        }
        let declaration = (needsLeadingSeparator ? separator : "") + "import " + library + separator
        insertText(declaration, replacementRange: NSRange(location: insertion, length: 0))
        var caret = selection
        if insertion <= caret.location { caret.location += declaration.utf16.count }
        return caret
    }

    func insertSnippet(_ text: String, replacementRange: NSRange? = nil) {
        let range = replacementRange ?? selectedRange()
        popup.hide()
        docPopover.hide()
        suppressCompletion = true
        insertText(text, replacementRange: range)
        suppressCompletion = false
        placeCaretInsideInserted(text, startLocation: range.location)
        refreshSignatureHelp(forceShow: false)
    }

    private func placeCaretInsideInserted(_ text: String, startLocation: Int) {
        let ns = text as NSString
        let openParen = ns.range(of: "(")
        let openQuote = ns.range(of: "\"\"")
        if openQuote.location != NSNotFound && (openParen.location == NSNotFound || openQuote.location < openParen.location + 2) {
            setSelectedRange(NSRange(location: startLocation + openQuote.location + 1, length: 0))
            return
        }
        if openParen.location != NSNotFound, text.hasSuffix(")") {
            let firstArg = ns.range(of: ": ", range: NSRange(location: openParen.location, length: ns.length - openParen.location))
            let offset = firstArg.location != NSNotFound ? firstArg.location + 2 : openParen.location + 1
            setSelectedRange(NSRange(location: startLocation + offset, length: 0))
            return
        }
        let brace = ns.range(of: "{  }")
        if brace.location != NSNotFound {
            setSelectedRange(NSRange(location: startLocation + brace.location + 2, length: 0))
        }
    }

    private func accept(_ item: LoomCompletionItem) {
        let prefix = popup.range
        let caret = selectedRange()
        guard caret.length == 0, caret.location == NSMaxRange(prefix) else {
            popup.hide()
            return
        }
        let (range, text) = completionData?()?.completionEdit(for: item, in: string, prefix: prefix) ?? (prefix, item.insert)
        popup.hide()
        docPopover.hide()
        suppressCompletion = true
        insertText(text, replacementRange: range)
        suppressCompletion = false
        placeCaretInsideInserted(text, startLocation: range.location)
        if item.retriggerCompletion {
            refreshCompletion(force: true)
        } else {
            refreshSignatureHelp(forceShow: false)
        }
    }

    func type(_ text: String) {
        for character in text {
            if character == "\n" {
                pressReturn()
            } else {
                insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
            }
        }
    }

    func pressReturn() {
        doCommand(by: #selector(insertNewline(_:)))
    }

    override func doCommand(by selector: Selector) {
        if popup.isVisible {
            switch selector {
            case #selector(moveUp(_:)):
                return popup.move(-1)
            case #selector(moveDown(_:)):
                return popup.move(1)
            case #selector(insertNewline(_:)), #selector(insertTab(_:)):
                if let item = popup.selected { accept(item) }
                return
            case #selector(cancelOperation(_:)):
                return popup.hide()
            default:
                popup.hide()
            }
        } else if selector == #selector(cancelOperation(_:)) {
            if docPopover.isVisible || signaturePopover.isVisible {
                docPopover.hide()
                signaturePopover.hide()
                return
            }
        }
        super.doCommand(by: selector)
    }

    override func complete(_ sender: Any?) {
        refreshCompletion(force: true)
    }

    private enum PairingContext {
        case code, quoted, literal
    }

    private func pairingContext(at offset: Int) -> PairingContext {
        let source = string
        if editingLanguage == .plain { return LoomCompletion.isInString(source, at: offset) ? .quoted : .code }
        let json = editingLanguage == .json
        let text = source as NSString
        guard offset > 0, offset <= text.length else { return .code }
        let bytes = Array(text.substring(to: offset).utf8)
        var quoted = false
        var interpolations = [Int]()
        var i = 0
        while i < bytes.count {
            let byte = bytes[i]
            i += 1
            if quoted {
                if byte == 92 {
                    guard i < bytes.count else { return .literal }
                    if !json && bytes[i] == 40 {
                        interpolations.append(1)
                        quoted = false
                    }
                    i += 1
                } else if byte == 34 || (json && (byte == 10 || byte == 13)) {
                    quoted = false
                }
                continue
            }
            switch byte {
            case 34:
                if !json && i + 1 < bytes.count && bytes[i] == 34 && bytes[i + 1] == 34 {
                    i += 2
                    while i + 2 < bytes.count && !(bytes[i] == 34 && bytes[i + 1] == 34 && bytes[i + 2] == 34) { i += 1 }
                    guard i + 2 < bytes.count else {
                        let preceding = bytes[i...].reversed().prefix { $0 == 34 }.count
                        let start = offset - preceding
                        if start + 3 <= text.length && text.substring(with: NSRange(location: start, length: 3)) == "\"\"\"" {
                            return .quoted
                        }
                        return .literal
                    }
                    i += 3
                } else {
                    quoted = true
                }
            case 47 where !json && i < bytes.count:
                if bytes[i] == 47 {
                    while i < bytes.count && bytes[i] != 10 { i += 1 }
                    guard i < bytes.count else { return .literal }
                    i += 1
                } else if bytes[i] == 42 {
                    i += 1
                    while i + 1 < bytes.count && !(bytes[i] == 42 && bytes[i + 1] == 47) { i += 1 }
                    guard i + 1 < bytes.count else { return .literal }
                    i += 2
                }
            case 40 where !interpolations.isEmpty:
                interpolations[interpolations.count - 1] += 1
            case 41 where !interpolations.isEmpty:
                interpolations[interpolations.count - 1] -= 1
                if interpolations.last == 0 {
                    interpolations.removeLast()
                    quoted = true
                }
            default: break
            }
        }
        return quoted ? .quoted : .code
    }

    override func insertText(_ insert: Any, replacementRange: NSRange) {
        docPopover.hide()
        guard !suppressCompletion, let s = insert as? String, s.count == 1, let c = s.first, replacementRange.location == NSNotFound, selectedRange().length == 0 else {
            super.insertText(insert, replacementRange: replacementRange)
            return
        }
        let caret = selectedRange().location
        let next = char(at: caret)
        let closer = Self.closers.contains(c)
        let freeAfter = next.map { $0.isWhitespace || Self.closers.contains($0) || $0 == "," || $0 == "." } ?? true
        let needsContext = (closer && editingLanguage != .plain && (next == c || char(at: caret - 1) == " "))
            || (c == "\"" && (next == c || freeAfter)) || (Self.pairs[c] != nil && freeAfter)
        let context = needsContext ? pairingContext(at: caret) : .code
        if next == c && ((closer && context == .code) || (c == "\"" && context == .quoted)) {
            setSelectedRange(NSRange(location: caret + 1, length: 0))
        } else if context == .code, let close = Self.pairs[c], freeAfter {
            super.insertText(String(c) + String(close), replacementRange: replacementRange)
            setSelectedRange(NSRange(location: caret + 1, length: 0))
        } else if c == "\"" && context == .code && freeAfter {
            super.insertText("\"\"", replacementRange: replacementRange)
            setSelectedRange(NSRange(location: caret + 1, length: 0))
        } else if closer && context == .code {
            let ns = string as NSString
            let line = ns.lineRange(for: NSRange(location: caret, length: 0))
            let head = ns.substring(with: NSRange(location: line.location, length: caret - line.location))
            if !head.isEmpty, head.allSatisfy({ $0 == " " }) {
                let keep = max(0, head.count - 4)
                super.insertText(String(repeating: " ", count: keep) + s, replacementRange: NSRange(location: line.location, length: head.count))
            } else {
                super.insertText(insert, replacementRange: replacementRange)
            }
        } else {
            super.insertText(insert, replacementRange: replacementRange)
        }
        refreshCompletion(force: false)
    }

    override func deleteBackward(_ sender: Any?) {
        let sel = selectedRange()
        if sel.length == 0, let before = char(at: sel.location - 1), let after = char(at: sel.location),
           Self.pairs[before] == after || (before == "\"" && after == "\""),
           editingLanguage != .loom || before != "\"" || char(at: sel.location + 1) != "\"",
           editingLanguage == .plain || pairingContext(at: sel.location - 1) == .code {
            insertText("", replacementRange: NSRange(location: sel.location - 1, length: 2))
        } else {
            super.deleteBackward(sender)
        }
        if popup.isVisible { refreshCompletion(force: false) }
        else { refreshSignatureHelp(forceShow: false) }
    }

    override func insertNewline(_ sender: Any?) {
        let ns = string as NSString
        let caret = selectedRange().location
        let lineRange = ns.lineRange(for: NSRange(location: caret, length: 0))
        let end = NSMaxRange(lineRange)
        let boundary = end > 0 && ns.character(at: end - 1) == 10 ? end : lineRange.location
        let newline = boundary >= 2 && ns.character(at: boundary - 2) == 13 && ns.character(at: boundary - 1) == 10 ? "\r\n" : "\n"
        let line = ns.substring(with: NSRange(location: lineRange.location, length: caret - lineRange.location))
        let indent = String(line.prefix { $0 == " " || $0 == "\t" })
        let opens = line.trimmingCharacters(in: .whitespaces).last.map { Self.pairs[$0] != nil } == true
            && (editingLanguage == .plain || pairingContext(at: caret) == .code)
        if opens, let next = char(at: caret), LoomCodeTextView.closers.contains(next) {
            let prefix = newline + indent + "    "
            insertText(prefix + newline + indent, replacementRange: selectedRange())
            setSelectedRange(NSRange(location: caret + prefix.utf16.count, length: 0))
        } else {
            insertText(newline + indent + (opens ? "    " : ""), replacementRange: selectedRange())
        }
    }

    override func insertTab(_ sender: Any?) {
        insertText("    ", replacementRange: selectedRange())
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers ?? ""
        if flags == .command && key == "s" { return onSave?() ?? () }
        if flags == .command && key == "/" { return toggleComment() }
        if flags == [.command, .shift] && key.lowercased() == "l" { return onToggleLibrary?() ?? () }
        if flags == .control && key == "i" { return onFormat?() ?? () }
        if flags == .control && key == " " { return refreshCompletion(force: true) }
        if onKeyCommand?(event) == true { return }
        super.keyDown(with: event)
    }

    override var string: String {
        willSet { layoutManager?.allowsNonContiguousLayout = false }
    }

    override func shouldChangeText(inRanges ranges: [NSValue], replacementStrings: [String]?) -> Bool {
        guard super.shouldChangeText(inRanges: ranges, replacementStrings: replacementStrings) else { return false }
        let reuse = canReuseLayout(in: ranges, replacements: replacementStrings)
        if layoutManager?.allowsNonContiguousLayout != reuse { layoutManager?.allowsNonContiguousLayout = reuse }
        return true
    }

    private func canReuseLayout(in ranges: [NSValue], replacements: [String]?) -> Bool {
        guard lineIndex.mayContainNonASCII, window != nil, !hasMarkedText(),
              ranges.count == 1, let range = ranges.first?.rangeValue,
              let replacement = replacements?.first, !replacement.contains(where: \.isNewline) else { return false }
        let viewport = visibleRect
        guard viewport.minY <= textContainerInset.height, viewport.maxY < bounds.maxY else { return false }
        let text = string as NSString
        guard range.location >= 0, range.length >= 0, range.location <= text.length - range.length else { return false }
        return text.rangeOfCharacter(from: .newlines, options: [], range: range).location == NSNotFound
    }

    override func resignFirstResponder() -> Bool {
        popup.hide()
        signaturePopover.hide()
        return super.resignFirstResponder()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            pendingHover?.cancel()
            hidePopovers()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    func toggleComment() {
        let ns = string as NSString
        let lines = ns.lineRange(for: selectedRange())
        let text = ns.substring(with: lines)
        var linesWithEndings: [(Substring, Substring)] = []
        var start = text.startIndex
        for index in text.indices where text[index].isNewline {
            let next = text.index(after: index)
            linesWithEndings.append((text[start..<index], text[index..<next]))
            start = next
        }
        if start < text.endIndex {
            linesWithEndings.append((text[start...], ""))
        }
        let filled = linesWithEndings.map { $0.0 }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let commented = !filled.isEmpty && filled.allSatisfy { $0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        let indent = filled.map { $0.prefix { $0 == " " }.count }.min() ?? 0
        var replaced = ""
        for (line, ending) in linesWithEndings {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                replaced += line
            } else if commented, let marker = line.range(of: "//") {
                let tail = line[marker.upperBound...]
                replaced += line[..<marker.lowerBound]
                replaced += tail.first == " " ? tail.dropFirst() : tail
            } else {
                let index = line.index(line.startIndex, offsetBy: indent)
                replaced += line[..<index] + "// " + line[index...]
            }
            replaced += ending
        }
        insertText(replaced, replacementRange: lines)
        setSelectedRange(NSRange(location: lines.location, length: (replaced as NSString).length))
    }

    func lineRect(at location: Int) -> NSRect? {
        guard let lm = layoutManager, let tc = textContainer else { return nil }
        let ns = string as NSString
        lm.ensureLayout(for: tc)
        var rect: NSRect
        if location >= ns.length, !lm.extraLineFragmentRect.isEmpty {
            rect = lm.extraLineFragmentRect
        } else {
            let glyph = lm.glyphIndexForCharacter(at: min(location, max(0, ns.length - 1)))
            rect = lm.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        }
        rect.origin.x += textContainerOrigin.x
        rect.origin.y += textContainerOrigin.y
        return rect
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize.width != frame.width, let layout = layoutManager, layout.allowsNonContiguousLayout {
            layout.allowsNonContiguousLayout = false
            if let textContainer { layout.ensureLayout(for: textContainer) }
        }
        super.setFrameSize(newSize)
        needsDisplay = true
    }
}

final class LineNumberRuler: NSRulerView {
    weak var textView: LoomCodeTextView?
    var errorLine: Int? { didSet { needsDisplay = true } }
    var diagnosticLines: [Int: Bool] = [:] { didSet { needsDisplay = true } }
    var changedLines: Set<Int> = [] { didSet { if changedLines != oldValue { needsDisplay = true } } }
    var onClickDiagnosticLine: ((Int) -> Void)?

    init(textView: LoomCodeTextView, scrollView: NSScrollView) {
        self.textView = textView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        ruleThickness = 50
        clientView = textView
    }

    required init(coder: NSCoder) { fatalError() }

    private var isDark: Bool { effectiveAppearance.loomIsDark }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
        let dark = isDark
        EditorDesign.gutterBackground(dark: dark).setFill()
        bounds.fill()
        EditorDesign.separator(dark: dark).setFill()
        NSRect(x: ruleThickness - 1, y: 0, width: 1, height: bounds.height).fill()

        let ns = tv.string as NSString
        let visible = tv.visibleRect
        let glyphs = lm.glyphRange(forBoundingRect: visible, in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var line = tv.lineIndex.line(forOffset: chars.location)
        let caretLine = tv.lineIndex.line(forOffset: tv.selectedRange().location)
        let regularFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        let activeFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        var index = tv.lineIndex.offset(forLine: line)

        while true {
            guard let lineRect = tv.lineRect(at: index) else { break }
            let r = convert(lineRect, from: tv)
            let isCaret = line == caretLine
            let diagIsError = diagnosticLines[line] ?? (line == errorLine ? true : nil)

            if isCaret {
                EditorDesign.currentLine(dark: dark).setFill()
                NSRect(x: 0, y: r.minY, width: ruleThickness - 1, height: r.height).fill()
                EditorDesign.accent(dark: dark).setFill()
                NSRect(x: 0, y: r.minY + 1, width: 2.5, height: max(4, r.height - 2)).fill()
            }

            if changedLines.contains(line) {
                EditorDesign.accent(dark: dark).setFill()
                NSRect(x: ruleThickness - 5, y: r.minY, width: 3, height: r.height).fill()
            }

            if let isError = diagIsError {
                let markerColor = isError ? EditorDesign.error(dark: dark) : EditorDesign.warning(dark: dark)
                markerColor.setFill()
                let dot = NSRect(x: 6, y: r.midY - 3.5, width: 7, height: 7)
                NSBezierPath(ovalIn: dot).fill()
            }

            let color: NSColor
            if let isError = diagIsError {
                color = isError ? EditorDesign.error(dark: dark) : EditorDesign.warning(dark: dark)
            } else if isCaret {
                color = EditorDesign.text(dark: dark)
            } else {
                color = EditorDesign.muted(dark: dark)
            }
            let label = "\(line)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: isCaret ? activeFont : regularFont, .foregroundColor: color]
            let size = label.size(withAttributes: attrs)
            label.draw(at: NSPoint(x: ruleThickness - size.width - 9, y: r.midY - size.height / 2), withAttributes: attrs)

            guard index < ns.length else { break }
            let lineRange = ns.lineRange(for: NSRange(location: index, length: 0))
            index = NSMaxRange(lineRange)
            line += 1
            if index > NSMaxRange(chars) || (index >= ns.length && ns.character(at: ns.length - 1) != 10) { break }
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
        let local = convert(event.locationInWindow, from: nil)
        let tvPoint = tv.convert(local, from: self)
        let containerPoint = NSPoint(x: 0, y: max(0, tvPoint.y - tv.textContainerOrigin.y))
        let glyph = lm.glyphIndex(for: containerPoint, in: tc)
        let charIdx = lm.characterIndexForGlyph(at: glyph)
        let line = tv.lineIndex.line(forOffset: charIdx)
        if diagnosticLines[line] != nil || line == errorLine {
            onClickDiagnosticLine?(line)
        }
    }
}
