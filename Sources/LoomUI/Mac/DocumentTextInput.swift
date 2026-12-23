import AppKit

public protocol LoomDocumentTextInput: AnyObject {
    var selection: NSRange { get }
    var markedRange: NSRange { get }
    var markedAttributes: [NSAttributedString.Key] { get }
    var undoManager: UndoManager? { get }
    var accessibility: LoomEditorAccessibility { get }
    func insert(_ text: String, replacing range: NSRange)
    func mark(_ text: String, selecting selection: NSRange, replacing range: NSRange)
    func unmark()
    func substring(in proposedRange: NSRange) -> (text: NSAttributedString, range: NSRange)?
    func rect(for proposedRange: NSRange) -> (rect: NSRect, range: NSRange)?
    func index(at point: NSPoint) -> Int
    func setAccessibilityLabel(_ label: String?)
    func accessibilitySelect(_ range: NSRange)
    func accessibilityRange(at point: NSPoint) -> NSRange
    func accessibilityRect(for range: NSRange) -> NSRect
    func handleKey(_ event: NSEvent) -> Bool
    func allowsCommand(_ action: Selector) -> Bool?
    func validateItem(_ item: NSValidatedUserInterfaceItem) -> Bool?
    var draggedTypes: [NSPasteboard.PasteboardType] { get }
    func dragOperation(_ info: NSDraggingInfo, at point: NSPoint) -> NSDragOperation?
    func performDrop(_ info: NSDraggingInfo, at point: NSPoint) -> Bool?
    func endDrag()
    func acceptsService(sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Bool
    func writeSelection(to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool
    func readSelection(from pasteboard: NSPasteboard) -> Bool
    func performCommand(_ action: Selector, sender: Any?) -> Bool
    func menu(for event: NSEvent) -> NSMenu?
    func acceptsFirstMouse(_ event: NSEvent?) -> Bool?
}

public extension LoomDocumentTextInput {
    func setAccessibilityLabel(_ label: String?) {}
    var markedAttributes: [NSAttributedString.Key] { [] }
    func handleKey(_ event: NSEvent) -> Bool { false }
    func validateItem(_ item: NSValidatedUserInterfaceItem) -> Bool? { nil }
    var draggedTypes: [NSPasteboard.PasteboardType] { [] }
    func dragOperation(_ info: NSDraggingInfo, at point: NSPoint) -> NSDragOperation? { nil }
    func performDrop(_ info: NSDraggingInfo, at point: NSPoint) -> Bool? { nil }
    func endDrag() {}
    func acceptsService(sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Bool { false }
    func writeSelection(to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool { false }
    func readSelection(from pasteboard: NSPasteboard) -> Bool { false }
    func menu(for event: NSEvent) -> NSMenu? { nil }
    func acceptsFirstMouse(_ event: NSEvent?) -> Bool? { nil }
}

extension LoomView: NSServicesMenuRequestor {
    public override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        if let documentTextInput, documentTextInput.acceptsService(sendType: sendType, returnType: returnType) { return self }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    public func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        documentTextInput?.writeSelection(to: pboard, types: types) ?? false
    }

    public func readSelection(from pboard: NSPasteboard) -> Bool {
        documentTextInput?.readSelection(from: pboard) ?? false
    }
}

extension LoomTextKitEditor {
    private static let textTransferTypes = LoomTextServiceFormat.allCases.map { NSPasteboard.PasteboardType($0.rawValue) }

    static func registerServiceTypes() {
        let types = textTransferTypes
        NSApp?.registerServicesMenuSendTypes(types, returnTypes: types)
    }

    public func acceptsService(sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Bool {
        textServices.accepts(sendType: sendType?.rawValue, returnType: returnType?.rawValue)
    }

    public func writeSelection(to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let (text, formats) = serviceSelection(for: types.map(\.rawValue)) else { return false }
        pasteboard.declareTypes(formats.map { NSPasteboard.PasteboardType($0.rawValue) }, owner: nil)
        var wrote = false
        for format in formats {
            switch format {
            case .richText:
                if let data = text.rtf(from: NSRange(location: 0, length: text.length), documentAttributes: [:]) {
                    wrote = pasteboard.setData(data, forType: .rtf) || wrote
                }
            case .plainText:
                wrote = pasteboard.setString(text.string, forType: .string) || wrote
            }
        }
        return wrote
    }

    public func readSelection(from pasteboard: NSPasteboard) -> Bool {
        guard textServices.canReturn else { return false }
        if let pasteboardHandler, pasteboardHandler(pasteboard) { return true }
        guard let text = readText(from: pasteboard, rich: allowsRichPaste) else { return false }
        return replaceSelection(withServiceReply: text)
    }
}

extension LoomTextKitEditor: NSDraggingSource {
    public func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        switch context {
        case .withinApplication: return isEditable ? [.copy, .move] : .copy
        default: return isEditable ? [.copy, .delete] : .copy
        }
    }

    public func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        finishTextDrag(operation: operation)
    }

    func finishTextDrag(operation: NSDragOperation) {
        defer { draggedRange = nil }
        let movedAway = operation.contains(.move) || operation.contains(.delete)
        guard let range = LoomTextDrop.removedAtTheEnd(draggedRange, movedAway: movedAway, length: textStorage.length) else { return }
        _ = edit(.other, replacing: range, with: NSAttributedString(), checks: true)
    }
}

extension LoomTextKitEditor {
    public var draggedTypes: [NSPasteboard.PasteboardType] {
        isEditable ? Self.textTransferTypes : []
    }

    func pointInSelection(_ point: CGPoint) -> Bool {
        guard selection.length > 0 else { return false }
        layoutManager.ensureLayout(for: textContainer)
        return selectionRects().contains { $0.contains(point) }
    }

    func beginTextDrag(range: NSRange, event: NSEvent) {
        guard let view else { return }
        draggedRange = range
        let text = exportedText(in: range)
        let frame = accessibilityRect(for: range)
        let item = NSDraggingItem(pasteboardWriter: text)
        let image = NSImage(size: frame.size, flipped: true) { bounds in
            text.draw(in: bounds)
            return true
        }
        item.setDraggingFrame(frame, contents: image)
        view.beginDraggingSession(with: [item], event: event, source: self)
    }

    public func dragOperation(_ info: NSDraggingInfo, at point: NSPoint) -> NSDragOperation? {
        dropOperation(pasteboard: info.draggingPasteboard, at: point, fromSelf: (info.draggingSource as AnyObject?) === self,
                      allowed: info.draggingSourceOperationMask)
    }

    public func performDrop(_ info: NSDraggingInfo, at point: NSPoint) -> Bool? {
        performDrop(pasteboard: info.draggingPasteboard, at: point, fromSelf: (info.draggingSource as AnyObject?) === self,
                    allowed: info.draggingSourceOperationMask)
    }

    public func dropOperation(pasteboard: NSPasteboard, at point: NSPoint, fromSelf: Bool, allowed: NSDragOperation) -> NSDragOperation? {
        guard isEditable, pasteboard.availableType(from: Self.textTransferTypes) != nil else { return nil }
        let index = self.index(at: point)
        let offer = LoomTextDropOffer(copy: allowed.contains(.copy), move: allowed.contains(.move), generic: allowed.contains(.generic))
        switch dropAction(at: index, offer: offer, fromSelf: fromSelf) {
        case .none: return []
        case .copy: return .copy
        case .move: return .move
        case .generic: return .generic
        }
    }

    public func performDrop(pasteboard: NSPasteboard, at point: NSPoint, fromSelf: Bool, allowed: NSDragOperation) -> Bool? {
        guard let operation = dropOperation(pasteboard: pasteboard, at: point, fromSelf: fromSelf, allowed: allowed) else { return nil }
        endDrag()
        guard !operation.isEmpty else { return false }
        unmark()
        let action: LoomTextDropAction = operation == .move ? .move : .copy
        let inserted = insertDrop(at: index(at: point), action: action, in: textStorage) {
            readText(from: pasteboard, rich: allowsRichPaste)
        }
        guard inserted else { return false }
        if let view, view.window?.firstResponder !== view { view.window?.makeFirstResponder(view) }
        return true
    }
}

extension LoomView: NSTextInputClient, NSUserInterfaceValidations {
    public override var inputContext: NSTextInputContext? {
        guard documentTextInput != nil else { return nil }
        if let documentInputContext { return documentInputContext }
        let context = NSTextInputContext(client: self)
        documentInputContext = context
        return context
    }

    public override var canBecomeKeyView: Bool {
        documentTextInput == nil ? super.canBecomeKeyView : acceptsFirstResponder
    }

    public override var undoManager: UndoManager? {
        documentTextInput?.undoManager ?? super.undoManager
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        documentTextInput?.menu(for: event) ?? super.menu(for: event)
    }

    public func insertText(_ string: Any, replacementRange: NSRange) {
        guard let text = Self.inputText(string) else { return }
        documentTextInput?.insert(text, replacing: replacementRange)
    }

    public func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard let text = Self.inputText(string) else { return }
        documentTextInput?.mark(text, selecting: selectedRange, replacing: replacementRange)
    }

    private static func inputText(_ raw: Any) -> String? {
        (raw as? String) ?? (raw as? NSAttributedString)?.string
    }

    public func unmarkText() { documentTextInput?.unmark() }
    public func hasMarkedText() -> Bool { markedRange().location != NSNotFound }
    public func markedRange() -> NSRange { documentTextInput?.markedRange ?? NSRange(location: NSNotFound, length: 0) }
    public func selectedRange() -> NSRange { documentTextInput?.selection ?? NSRange(location: NSNotFound, length: 0) }
    public func validAttributesForMarkedText() -> [NSAttributedString.Key] { documentTextInput?.markedAttributes ?? [] }

    public func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard let result = documentTextInput?.substring(in: range) else { return nil }
        actualRange?.pointee = result.range
        return result.text
    }

    public func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let result = documentTextInput?.rect(for: range) else { return .zero }
        actualRange?.pointee = result.range
        return editorScreenRect(result.rect)
    }

    public func characterIndex(for screenPoint: NSPoint) -> Int {
        guard let documentTextInput else { return NSNotFound }
        guard let window else { return documentTextInput.selection.location }
        return documentTextInput.index(at: convert(window.convertPoint(fromScreen: screenPoint), from: nil))
    }

    public override func doCommand(by selector: Selector) {
        if documentTextInput?.performCommand(selector, sender: nil) == true { return }
        super.doCommand(by: selector)
    }

    public override func tryToPerform(_ action: Selector, with object: Any?) -> Bool {
        if documentTextInput?.performCommand(action, sender: object) == true { return true }
        return super.tryToPerform(action, with: object)
    }

    public func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        guard let action = item.action else { return false }
        guard let documentTextInput else { return true }
        return LoomDocumentTextInputPolicy.validationResult(documentTextInput.validateItem(item), allows: documentTextInput.allowsCommand(action))
    }

    @objc public func cut(_ sender: Any?) { _ = documentTextInput?.performCommand(#selector(cut(_:)), sender: sender) }
    @objc public func paste(_ sender: Any?) { _ = documentTextInput?.performCommand(NSSelectorFromString("paste:"), sender: sender) }
    @objc public func undo(_ sender: Any?) { _ = documentTextInput?.performCommand(#selector(undo(_:)), sender: sender) }
    @objc public func redo(_ sender: Any?) { _ = documentTextInput?.performCommand(#selector(redo(_:)), sender: sender) }

    static let documentTextInputActions = Set(LoomDocumentTextInputPolicy.requiredActionNames.map(NSSelectorFromString))

    static let documentTextInputOptionalActions = Set(LoomDocumentTextInputPolicy.optionalActionNames.map(NSSelectorFromString))

    @objc(delete:) public func deleteSelection(_ sender: Any?) { _ = documentTextInput?.performCommand(NSSelectorFromString("delete:"), sender: sender) }
    @objc public func pasteAsPlainText(_ sender: Any?) { _ = documentTextInput?.performCommand(#selector(pasteAsPlainText(_:)), sender: sender) }
    @objc public func toggleContinuousSpellChecking(_ sender: Any?) { _ = documentTextInput?.performCommand(#selector(toggleContinuousSpellChecking(_:)), sender: sender) }
    @objc public func toggleGrammarChecking(_ sender: Any?) { _ = documentTextInput?.performCommand(#selector(toggleGrammarChecking(_:)), sender: sender) }
    @objc public func toggleAutomaticSpellingCorrection(_ sender: Any?) { _ = documentTextInput?.performCommand(#selector(toggleAutomaticSpellingCorrection(_:)), sender: sender) }
    @objc public func toggleAutomaticQuoteSubstitution(_ sender: Any?) { _ = documentTextInput?.performCommand(#selector(toggleAutomaticQuoteSubstitution(_:)), sender: sender) }
    @objc public func toggleAutomaticDashSubstitution(_ sender: Any?) { _ = documentTextInput?.performCommand(#selector(toggleAutomaticDashSubstitution(_:)), sender: sender) }
    @objc public func toggleAutomaticTextReplacement(_ sender: Any?) { _ = documentTextInput?.performCommand(#selector(toggleAutomaticTextReplacement(_:)), sender: sender) }
    @objc public func checkSpelling(_ sender: Any?) { _ = documentTextInput?.performCommand(#selector(checkSpelling(_:)), sender: sender) }
    @objc public func showGuessPanel(_ sender: Any?) { _ = documentTextInput?.performCommand(#selector(showGuessPanel(_:)), sender: sender) }
    @objc public func ignoreSpelling(_ sender: Any?) { _ = documentTextInput?.performCommand(#selector(ignoreSpelling(_:)), sender: sender) }
    @objc public func changeSpelling(_ sender: Any?) { _ = documentTextInput?.performCommand(#selector(changeSpelling(_:)), sender: sender) }
    @objc public func toggleSmartInsertDelete(_ sender: Any?) { _ = documentTextInput?.performCommand(#selector(toggleSmartInsertDelete(_:)), sender: sender) }
    @objc public func toggleAutomaticLinkDetection(_ sender: Any?) { _ = documentTextInput?.performCommand(#selector(toggleAutomaticLinkDetection(_:)), sender: sender) }
    @objc public func toggleAutomaticDataDetection(_ sender: Any?) { _ = documentTextInput?.performCommand(#selector(toggleAutomaticDataDetection(_:)), sender: sender) }
    @objc public func replaceQuotesInSelection(_ sender: Any?) { _ = documentTextInput?.performCommand(#selector(replaceQuotesInSelection(_:)), sender: sender) }
    @objc public func replaceDashesInSelection(_ sender: Any?) { _ = documentTextInput?.performCommand(#selector(replaceDashesInSelection(_:)), sender: sender) }
    @objc public func replaceTextInSelection(_ sender: Any?) { _ = documentTextInput?.performCommand(#selector(replaceTextInSelection(_:)), sender: sender) }
    @objc public func orderFrontSubstitutionsPanel(_ sender: Any?) { _ = documentTextInput?.performCommand(#selector(orderFrontSubstitutionsPanel(_:)), sender: sender) }
    @objc public func startSpeaking(_ sender: Any?) { _ = documentTextInput?.performCommand(#selector(startSpeaking(_:)), sender: sender) }
    @objc public func stopSpeaking(_ sender: Any?) { _ = documentTextInput?.performCommand(#selector(stopSpeaking(_:)), sender: sender) }
    public override func uppercaseWord(_ sender: Any?) {
        if documentTextInput?.performCommand(#selector(uppercaseWord(_:)), sender: sender) == true { return }
        passToNextResponder(#selector(uppercaseWord(_:)), sender: sender)
    }
    public override func lowercaseWord(_ sender: Any?) {
        if documentTextInput?.performCommand(#selector(lowercaseWord(_:)), sender: sender) == true { return }
        passToNextResponder(#selector(lowercaseWord(_:)), sender: sender)
    }
    public override func capitalizeWord(_ sender: Any?) {
        if documentTextInput?.performCommand(#selector(capitalizeWord(_:)), sender: sender) == true { return }
        passToNextResponder(#selector(capitalizeWord(_:)), sender: sender)
    }

    @objc public func toggleBoldface(_ sender: Any?) { _ = documentTextInput?.performCommand(#selector(toggleBoldface(_:)), sender: sender) }
    @objc public func toggleItalics(_ sender: Any?) { _ = documentTextInput?.performCommand(#selector(toggleItalics(_:)), sender: sender) }
    @objc public func toggleUnderline(_ sender: Any?) { _ = documentTextInput?.performCommand(#selector(toggleUnderline(_:)), sender: sender) }

    private func passToNextResponder(_ action: Selector, sender: Any?) {
        _ = nextResponder?.tryToPerform(action, with: sender)
    }

    public override func selectAll(_ sender: Any?) {
        if documentTextInput?.performCommand(#selector(selectAll(_:)), sender: sender) == true { return }
        passToNextResponder(#selector(selectAll(_:)), sender: sender)
    }

    public override func accessibilityIsIgnored() -> Bool {
        documentTextInput == nil ? super.accessibilityIsIgnored() : false
    }

    public override func accessibilityLabel() -> String? {
        documentTextInput?.accessibility.label ?? super.accessibilityLabel()
    }

    public override func setAccessibilityLabel(_ label: String?) {
        guard let documentTextInput else { super.setAccessibilityLabel(label); return }
        documentTextInput.setAccessibilityLabel(label)
    }

    public override func accessibilityPlaceholderValue() -> String? {
        documentTextInput?.accessibility.placeholder ?? super.accessibilityPlaceholderValue()
    }

    public override func accessibilityValue() -> Any? {
        documentTextInput?.accessibility.value ?? super.accessibilityValue()
    }

    public override func isAccessibilityFocused() -> Bool {
        documentTextInput == nil ? super.isAccessibilityFocused() : window?.firstResponder === self
    }

    public override func setAccessibilityFocused(_ focused: Bool) {
        guard documentTextInput != nil else { super.setAccessibilityFocused(focused); return }
        if focused { window?.makeFirstResponder(self) }
    }

    public override func accessibilityNumberOfCharacters() -> Int {
        documentTextInput?.accessibility.characterCount ?? super.accessibilityNumberOfCharacters()
    }

    public override func accessibilitySelectedTextRange() -> NSRange {
        documentTextInput?.accessibility.selection ?? super.accessibilitySelectedTextRange()
    }

    public override func setAccessibilitySelectedTextRange(_ range: NSRange) {
        guard let documentTextInput else { super.setAccessibilitySelectedTextRange(range); return }
        documentTextInput.accessibilitySelect(range)
    }

    public override func accessibilitySelectedText() -> String? {
        documentTextInput?.accessibility.selectedText ?? super.accessibilitySelectedText()
    }

    public override func accessibilityVisibleCharacterRange() -> NSRange {
        documentTextInput?.accessibility.visibleCharacterRange ?? super.accessibilityVisibleCharacterRange()
    }

    public override func accessibilityInsertionPointLineNumber() -> Int {
        guard let documentTextInput else { return super.accessibilityInsertionPointLineNumber() }
        return accessibilityLine(for: documentTextInput.accessibility.selection.location)
    }

    public override func accessibilityLine(for index: Int) -> Int {
        guard let documentTextInput else { return super.accessibilityLine(for: index) }
        return documentTextInput.accessibility.line(for: index)
    }

    public override func accessibilityRange(forLine line: Int) -> NSRange {
        guard let documentTextInput else { return super.accessibilityRange(forLine: line) }
        return documentTextInput.accessibility.range(forLine: line)
    }

    public override func accessibilityString(for range: NSRange) -> String? {
        guard let documentTextInput else { return super.accessibilityString(for: range) }
        return documentTextInput.accessibility.string(for: range)
    }

    public override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
        guard documentTextInput != nil else { return super.accessibilityAttributedString(for: range) }
        return accessibilityString(for: range).map { NSAttributedString(string: $0) }
    }

    public override func accessibilityRange(for index: Int) -> NSRange {
        guard let documentTextInput else { return super.accessibilityRange(for: index) }
        return documentTextInput.accessibility.characterRange(at: index)
    }

    public override func accessibilityRange(for point: NSPoint) -> NSRange {
        guard let documentTextInput else { return super.accessibilityRange(for: point) }
        guard let window else { return NSRange(location: NSNotFound, length: 0) }
        return documentTextInput.accessibilityRange(at: convert(window.convertPoint(fromScreen: point), from: nil))
    }

    public override func accessibilityFrame(for range: NSRange) -> NSRect {
        guard let documentTextInput else { return super.accessibilityFrame(for: range) }
        guard window != nil else { return .zero }
        return editorScreenRect(documentTextInput.accessibilityRect(for: range))
    }

    private func editorScreenRect(_ rect: NSRect) -> NSRect {
        guard let window else { return rect }
        return window.convertToScreen(convert(rect, to: nil))
    }
}
