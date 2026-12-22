import AppKit
import LoomCompiler
import LoomCore

public struct LoomCodeDiagnostic: Equatable {
    public let line: Int
    public let column: Int
    public let message: String
    public let isError: Bool

    public init(line: Int, column: Int, message: String, isError: Bool = true) {
        self.line = line
        self.column = column
        self.message = message
        self.isError = isError
    }
}

public struct LoomCodeToken: Equatable {
    public enum Kind: String {
        case keyword, view, string, number, comment, symbol, enumCase, binding, interpolation
        case library, member, state, key, literal
    }

    public let kind: Kind
    public let range: NSRange
}

public final class LoomCodeEditorView: NSView, NSTextViewDelegate, NSTextStorageDelegate {
    public enum Language {
        case loom
        case json
        case plain
    }

    public var onChange: ((String) -> Void)?
    public var onSave: (() -> Void)?
    public var completion = LoomCompletionData() {
        didSet {
            completionScope = nil
            libraryNames = Set(completion.libraries.map(\.name))
            highlight()
        }
    }
    public var jsonCompletions: [LoomCompletionItem] = []
    public var fallbackUndoManager: UndoManager? {
        get { codeView.fallbackUndo }
        set { codeView.fallbackUndo = newValue }
    }
    private let textUndo = UndoManager()
    public private(set) var language: Language = .loom {
        didSet {
            if language != .loom { completionScope = nil }
            codeView.usesLoomCompletions = language == .loom
        }
    }
    private var completionScope: LoomCompletionScope?
    private var libraryNames: Set<String> = []

    private let scroll = NSScrollView()
    private let codeView: LoomCodeTextView
    private let ruler: LineNumberRuler
    private var diagnostics: [LoomCodeDiagnostic] = []
    private var settingText = false
    private var pendingJSONEdit: PendingJSONEdit = .none
    private var jsonLinesAreIndependent = true
    private var pendingEdit: NSRange?
    private var highlightedTokens: [LoomCodeToken] = []
    private var highlightedLength = 0

    private enum PendingJSONEdit {
        case none
        case single(range: NSRange, delta: Int)
        case multiple
    }

    public override init(frame frameRect: NSRect) {
        if #available(macOS 13.0, *) {
            codeView = LoomCodeTextView(usingTextLayoutManager: false)
        } else {
            codeView = LoomCodeTextView(frame: .zero)
        }
        ruler = LineNumberRuler(textView: codeView, scrollView: scroll)
        super.init(frame: frameRect)
        configureCode()
        scroll.frame = bounds
        scroll.autoresizingMask = [.width, .height]
        scroll.documentView = codeView
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        ruler.ruleThickness = 40
        ruler.onClickDiagnosticLine = { [weak self] line in self?.reveal(line: line, column: 1) }
        addSubview(scroll)
        NotificationCenter.default.addObserver(self, selector: #selector(codeScrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    @objc private func codeScrolled() {
        codeView.hidePopovers()
    }

    required init?(coder: NSCoder) { fatalError() }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { completionScope = nil }
    }

    private var indexedCompletion: LoomCompletionData {
        guard window != nil else { return completion }
        if completionScope == nil { completionScope = LoomCompletionScope() }
        var data = completion
        data.indexScope = completionScope
        return data
    }

    public var text: String { codeView.string }

    public var isEditable: Bool {
        get { codeView.isEditable }
        set { codeView.isEditable = newValue }
    }

    public func setText(_ text: String, language: Language) {
        guard text != codeView.string || language != self.language else { return }
        self.language = language
        codeView.editingLanguage = language
        settingText = true
        codeView.hidePopovers()
        codeView.string = text
        codeView.setSelectedRange(NSRange(location: 0, length: 0))
        textUndo.removeAllActions()
        settingText = false
        diagnostics = []
        highlight()
        syncDiagnostics()
    }

    public func setDiagnostics(_ diagnostics: [LoomCodeDiagnostic]) {
        guard diagnostics != self.diagnostics else { return }
        self.diagnostics = diagnostics
        syncDiagnostics()
    }

    public func reveal(line: Int, column: Int) {
        let range = LoomSyntax.range(codeView.string, line: line, column: column)
        codeView.setSelectedRange(NSRange(location: range.location, length: 0))
        codeView.scrollRangeToVisible(range)
        window?.makeFirstResponder(codeView)
    }

    public func focus() {
        window?.makeFirstResponder(codeView)
    }

    public var changedLines: Set<Int> {
        get { ruler.changedLines }
        set { ruler.changedLines = newValue }
    }

    public static func changedLines(from old: String, to new: String) -> Set<Int> {
        struct Lines {
            let text: String
            let ends: [String.Index]

            init(_ source: String) {
                var text = source
                text.makeContiguousUTF8()
                let bytes = text.utf8
                var ends: [String.Index] = []
                var start = bytes.startIndex
                while let newline = bytes[start...].firstIndex(of: 10) {
                    ends.append(newline)
                    start = bytes.index(after: newline)
                }
                ends.append(bytes.endIndex)
                self.text = text
                self.ends = ends
            }

            var count: Int { ends.count }

            subscript(line: Int) -> Substring {
                let start = line == 0 ? text.startIndex : text.utf8.index(after: ends[line - 1])
                return text[start..<ends[line]]
            }
        }

        let before = Lines(old)
        let after = Lines(new)
        var prefix = 0
        while prefix < before.count, prefix < after.count, before[prefix] == after[prefix] { prefix += 1 }
        guard prefix < before.count || prefix < after.count else { return [] }
        var suffix = 0
        while suffix < before.count - prefix, suffix < after.count - prefix, before[before.count - 1 - suffix] == after[after.count - 1 - suffix] { suffix += 1 }
        let first = min(prefix + 1, after.count)
        let last = max(first, after.count - suffix)
        return Set(first...last)
    }

    public func insert(_ template: String, importing library: String? = nil) {
        guard codeView.isEditable else { return }
        var caret = codeView.selectedRange()
        if let library, !library.isEmpty, !Self.imports(codeView.string, library) {
            caret = codeView.insertLibraryImport(library, preserving: caret)
        }
        window?.makeFirstResponder(codeView)
        codeView.insertSnippet(template, replacementRange: caret)
    }

    private static func imports(_ source: String, _ library: String) -> Bool {
        source.split(whereSeparator: { $0.isNewline }).contains { line in
            line.trimmingCharacters(in: .whitespaces) == "import \(library)"
        }
    }

    public func textDidChange(_ notification: Notification) {
        guard !settingText else { return }
        if !highlightJSONEdit() && !highlightEdit() { highlight() }
        diagnostics = []
        syncDiagnostics()
        codeView.updateBracketMatch()
        onChange?(codeView.string)
    }

    public func textStorage(_ textStorage: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions,
                            range: NSRange, changeInLength delta: Int) {
        guard mask.contains(.editedCharacters) else { return }
        pendingEdit = pendingEdit.map { NSUnionRange($0, range) } ?? range
        guard language == .json else { return }
        if case .none = pendingJSONEdit {
            pendingJSONEdit = .single(range: range, delta: delta)
        } else {
            pendingJSONEdit = .multiple
        }
    }

    public func undoManager(for view: NSTextView) -> UndoManager? {
        textUndo
    }

    public func textViewDidChangeSelection(_ notification: Notification) {
        codeView.updateBracketMatch()
        codeView.hideCompletionIfCaretLeft()
    }

    @available(macOS 10.14, *)
    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        codeView.applyEditorAppearance()
        highlight()
        ruler.needsDisplay = true
    }

    private func configureCode() {
        let font = LoomCodeTextView.codeFont()
        let para = LoomCodeTextView.codeParagraphStyle()
        codeView.configure()
        codeView.font = font
        codeView.defaultParagraphStyle = para
        codeView.typingAttributes = [.font: font, .foregroundColor: EditorDesign.text(dark: codeView.isDarkAppearance), .paragraphStyle: para]
        codeView.isAutomaticQuoteSubstitutionEnabled = false
        codeView.isAutomaticDashSubstitutionEnabled = false
        codeView.isAutomaticTextReplacementEnabled = false
        codeView.isAutomaticSpellingCorrectionEnabled = false
        codeView.isContinuousSpellCheckingEnabled = false
        codeView.isGrammarCheckingEnabled = false
        codeView.isRichText = false
        codeView.allowsUndo = true
        codeView.usesFindBar = true
        codeView.isIncrementalSearchingEnabled = true
        codeView.textContainerInset = NSSize(width: 6, height: 8)
        codeView.isVerticallyResizable = true
        codeView.isHorizontallyResizable = false
        codeView.autoresizingMask = [.width]
        codeView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        codeView.textContainer?.widthTracksTextView = true
        codeView.delegate = self
        codeView.textStorage?.delegate = self
        codeView.setAccessibilityIdentifier("loomdev.code")
        codeView.completionData = { [weak self] in self?.language == .loom ? self?.completion : nil }
        codeView.completionProvider = { [weak self] text, cursor in
            guard let self else { return (NSRange(location: cursor, length: 0), []) }
            return self.completions(text, cursor: cursor)
        }
        codeView.signatureProvider = { [weak self] text, cursor in
            guard let self, self.language == .loom else { return nil }
            return LoomCompletion.signatureHelp(text, cursor: cursor, data: self.indexedCompletion)
        }
        codeView.docProvider = { [weak self] text, offset in
            guard let self, self.language == .loom else { return nil }
            return LoomCompletion.documentation(text, at: offset, data: self.indexedCompletion)
        }
        codeView.onSave = { [weak self] in self?.onSave?() }
    }

    public func completions(_ text: String, cursor: Int) -> (range: NSRange, items: [LoomCompletionItem]) {
        switch language {
        case .loom:
            let result = LoomCompletion.complete(text, cursor: cursor, data: indexedCompletion)
            return (result.range, result.items)
        case .json:
            return Self.jsonCompletions(text, cursor: cursor, items: jsonCompletions)
        case .plain:
            return (NSRange(location: cursor, length: 0), [])
        }
    }

    static func jsonCompletions(_ text: String, cursor: Int, items: [LoomCompletionItem]) -> (range: NSRange, items: [LoomCompletionItem]) {
        let ns = text as NSString
        guard cursor >= 0, cursor <= ns.length else {
            return (NSRange(location: max(0, min(cursor, ns.length)), length: 0), [])
        }
        var i = cursor
        while i > 0 {
            let unit = ns.character(at: i - 1)
            if unit == 10 || unit == 13 { break }
            i -= 1
        }
        var start: Int?
        while i < cursor {
            let unit = ns.character(at: i)
            i += 1
            if unit == 34 {
                start = start == nil ? i : nil
            } else if unit == 92, start != nil {
                i += 1
            }
        }
        guard let start else { return (NSRange(location: cursor, length: 0), []) }
        let range = NSRange(location: start, length: cursor - start)
        let prefix = ns.substring(with: range).lowercased()
        return (range, prefix.isEmpty ? items : items.filter { $0.label.lowercased().hasPrefix(prefix) })
    }

    public static func classify(_ text: String, language: Language, libraries: Set<String> = []) -> [LoomCodeToken] {
        switch language {
        case .plain: return []
        case .json: return classifyJSON(text)
        case .loom: return classifyLoom(text, libraries: libraries)
        }
    }

    static func classifyLoom(_ text: String, libraries: Set<String>) -> [LoomCodeToken] {
        let ns = text as NSString
        var states = Set<String>()
        if let regex = try? NSRegularExpression(pattern: "\\bstate\\s+([A-Za-z_][A-Za-z0-9_]*)") {
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) where match.numberOfRanges > 1 {
                states.insert(ns.substring(with: match.range(at: 1)))
            }
        }
        var out: [LoomCodeToken] = []
        for token in LoomSyntax.tokens(text) {
            let kind: LoomCodeToken.Kind
            switch token.kind {
            case .keyword: kind = .keyword
            case .view: kind = .view
            case .string: kind = .string
            case .interpolation: kind = .interpolation
            case .number: kind = .number
            case .comment: kind = .comment
            case .symbol: kind = .symbol
            case .enumCase:
                let end = NSMaxRange(token.range)
                let next = end < ns.length ? ns.character(at: end) : 0
                let beforeDot = token.range.location > 1 ? ns.character(at: token.range.location - 2) : 0
                let chained = (beforeDot >= 48 && beforeDot <= 57) || (beforeDot >= 65 && beforeDot <= 90) || (beforeDot >= 97 && beforeDot <= 122) || beforeDot == 95 || beforeDot == 41 || beforeDot == 34
                kind = next == 40 || chained ? .member : .enumCase
            case .binding: kind = .binding
            case .identifier:
                let name = ns.substring(with: token.range)
                let end = NSMaxRange(token.range)
                let next = end < ns.length ? ns.character(at: end) : 0
                let previous = token.range.location > 0 ? ns.character(at: token.range.location - 1) : 0
                if next == 46, libraries.contains(name) { kind = .library }
                else if previous == 46 { kind = .member }
                else if states.contains(name) { kind = .state }
                else { continue }
            }
            out.append(LoomCodeToken(kind: kind, range: token.range))
        }
        return out
    }

    static func classifyJSON(_ text: String) -> [LoomCodeToken] {
        let chars = Array(text.utf16)
        var out: [LoomCodeToken] = []
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == 34 {
                var j = i + 1
                while j < chars.count, chars[j] != 34, chars[j] != 10 {
                    j += chars[j] == 92 ? 2 : 1
                }
                let end = j < chars.count && chars[j] == 34 ? j + 1 : min(j, chars.count)
                var k = end
                while k < chars.count, chars[k] == 32 || chars[k] == 9 { k += 1 }
                let isKey = k < chars.count && chars[k] == 58
                out.append(LoomCodeToken(kind: isKey ? .key : .string, range: NSRange(location: i, length: end - i)))
                i = end
            } else if c == 45 || (48...57).contains(c) {
                var j = i + 1
                while j < chars.count, (48...57).contains(chars[j]) || chars[j] == 46 || chars[j] == 101 || chars[j] == 69 || chars[j] == 43 || chars[j] == 45 { j += 1 }
                out.append(LoomCodeToken(kind: .number, range: NSRange(location: i, length: j - i)))
                i = j
            } else if (97...122).contains(c) {
                var j = i
                while j < chars.count, (97...122).contains(chars[j]) { j += 1 }
                let word = String(utf16CodeUnits: Array(chars[i..<j]), count: j - i)
                if ["true", "false", "null"].contains(word) { out.append(LoomCodeToken(kind: .literal, range: NSRange(location: i, length: j - i))) }
                i = j
            } else {
                i += 1
            }
        }
        return out
    }

    static func color(_ kind: LoomCodeToken.Kind, dark: Bool) -> NSColor {
        let palette = EditorPalette.current(dark: dark)
        func c(_ hex: UInt32) -> NSColor { EditorDesign.color(hex) }
        switch kind {
        case .keyword, .literal: return palette.keyword
        case .view: return palette.view
        case .string, .interpolation: return palette.string
        case .number: return palette.number
        case .comment: return palette.comment
        case .symbol: return palette.symbol
        case .enumCase: return palette.enumCase
        case .binding: return palette.binding
        case .library: return dark ? c(0x5DD8FF) : c(0x0B4F79)
        case .member: return dark ? c(0x67B7A4) : c(0x326D74)
        case .state, .key: return dark ? c(0xA167E6) : c(0x6C36A9)
        }
    }

    public func tokens() -> [LoomCodeToken] {
        Self.classify(codeView.string, language: language, libraries: libraryNames)
    }

    private func highlight() {
        pendingJSONEdit = .none
        pendingEdit = nil
        codeView.rebuildLineIndex()
        guard let storage = codeView.textStorage else { return }
        if language == .json { jsonLinesAreIndependent = !storage.string.contains("\\\n") }
        let range = NSRange(location: 0, length: storage.length)
        let all = tokens()
        highlightedTokens = language == .loom ? all : []
        highlightedLength = storage.length
        applyHighlight(all, within: range, storage: storage)
        codeView.updateBracketMatch()
    }

    private func highlightEdit() -> Bool {
        guard language == .loom, let edited = pendingEdit, let storage = codeView.textStorage, !highlightedTokens.isEmpty else { return false }
        pendingEdit = nil
        let delta = storage.length - highlightedLength
        guard NSMaxRange(edited) <= storage.length else { return false }
        codeView.rebuildLineIndex()
        let old = highlightedTokens
        let new = tokens()
        var prefix = 0
        while prefix < old.count && prefix < new.count && old[prefix] == new[prefix] && NSMaxRange(new[prefix].range) <= edited.location { prefix += 1 }
        var suffix = 0
        while suffix < old.count - prefix && suffix < new.count - prefix {
            let a = old[old.count - 1 - suffix], b = new[new.count - 1 - suffix]
            guard a.kind == b.kind, a.range.length == b.range.length, a.range.location + delta == b.range.location,
                  b.range.location >= NSMaxRange(edited) else { break }
            suffix += 1
        }
        var low = min(edited.location, prefix > 0 ? NSMaxRange(new[prefix - 1].range) : 0)
        var high = max(NSMaxRange(edited), new.count - suffix < new.count ? new[new.count - suffix].range.location : storage.length)
        if prefix < new.count - suffix {
            low = min(low, new[prefix].range.location)
            high = max(high, NSMaxRange(new[new.count - suffix - 1].range))
        }
        high = min(high, storage.length)
        highlightedTokens = new
        highlightedLength = storage.length
        guard high > low else { return true }
        let dirty = NSRange(location: low, length: high - low)
        let local = new[prefix..<(new.count - suffix)].compactMap { token -> LoomCodeToken? in
            guard token.range.location >= low, NSMaxRange(token.range) <= high else { return nil }
            return LoomCodeToken(kind: token.kind, range: NSRange(location: token.range.location - low, length: token.range.length))
        }
        applyHighlight(local, within: dirty, storage: storage)
        return true
    }

    private func highlightJSONEdit() -> Bool {
        guard language == .json, jsonLinesAreIndependent, let storage = codeView.textStorage,
              case let .single(edited, delta) = pendingJSONEdit else { return false }
        let index = codeView.lineIndex
        let oldLength = index.totalLength
        guard storage.length == oldLength + delta, edited.location <= oldLength,
              edited.length >= delta, NSMaxRange(edited) <= storage.length else { return false }
        let oldRange = NSRange(location: edited.location, length: edited.length - delta)
        let line = index.line(forOffset: edited.location)
        let start = index.offset(forLine: line)
        let end = line < index.lineCount ? index.offset(forLine: line + 1) : oldLength
        guard NSMaxRange(oldRange) <= end, line == index.lineCount || NSMaxRange(oldRange) < end else { return false }
        let text = storage.string as NSString
        let replacement = text.substring(with: edited)
        let range = NSRange(location: start, length: end + delta - start)
        let changedLine = text.substring(with: range)
        guard !changedLine.contains("\\\n"),
              codeView.lineIndex.applyEdit(range: oldRange, replacement: replacement, newLength: storage.length) else { return false }
        pendingJSONEdit = .none
        applyHighlight(Self.classifyJSON(changedLine), within: range, storage: storage)
        return true
    }

    private func applyHighlight(_ tokens: [LoomCodeToken], within range: NSRange, storage: NSTextStorage) {
        guard range.length > 0 else { return }
        let dark = codeView.isDarkAppearance
        let palette = EditorPalette.current(dark: dark)
        storage.beginEditing()
        storage.removeAttribute(LoomCodeTextView.ignoredBracket, range: range)
        storage.addAttributes([.foregroundColor: palette.text, .font: LoomCodeTextView.codeFont(), .paragraphStyle: LoomCodeTextView.codeParagraphStyle()], range: range)
        for token in tokens where NSMaxRange(token.range) <= range.length {
            let span = NSRange(location: range.location + token.range.location, length: token.range.length)
            storage.addAttribute(.foregroundColor, value: Self.color(token.kind, dark: dark), range: span)
            if token.kind == .string || token.kind == .key || token.kind == .comment || token.kind == .interpolation {
                storage.addAttribute(LoomCodeTextView.ignoredBracket, value: true, range: span)
            }
        }
        storage.endEditing()
        ruler.needsDisplay = true
    }

    private func syncDiagnostics() {
        let located = diagnostics.filter { $0.line > 0 }
        let ranges = LoomSyntax.diagnosticRanges(codeView.string, locations: located.map { ($0.line, max(1, $0.column)) })
        var marks: [CodeDiagnosticMark] = []
        var lines: [Int: Bool] = [:]
        for (diagnostic, range) in zip(located, ranges) {
            marks.append(CodeDiagnosticMark(line: diagnostic.line, column: diagnostic.column, range: range, message: diagnostic.message, isError: diagnostic.isError, hasQuickFix: false))
            lines[diagnostic.line] = (lines[diagnostic.line] ?? false) || diagnostic.isError
        }
        codeView.diagnosticMarks = marks
        ruler.errorLine = marks.first { $0.isError }?.line
        ruler.diagnosticLines = lines
    }
}
