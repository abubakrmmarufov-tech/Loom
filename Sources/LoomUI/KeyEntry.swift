import AppKit
import LoomCore

extension LoomView {
    public var focusesKeyEntry: Bool {
        guard let responder = window?.firstResponder as? LoomKeyFieldResponder else { return false }
        return responder.field is KeyEntryLayer && responder.view === self
    }

    func keyEntry(at p: CGPoint) -> KeyEntryLayer? {
        guard renderer.keyEntriesCount > 0, let e = hit(runtime.root, p, { $0.kind == .keyEntry })?.0 else { return nil }
        return e.renderObject as? KeyEntryLayer
    }

    func keyEntryMouseDown(_ event: NSEvent, _ p: CGPoint) -> Bool {
        guard let entry = keyEntry(at: p) else { return false }
        entry.view = self
        let wasFocused = entry.isFocused
        if !wasFocused, window?.makeFirstResponder(entry.responder) != true { return true }
        keyEntryTracking = entry
        entry.pointer("click", event, at: entry.convert(p, from: content), wasFocused: wasFocused)
        return true
    }

    func keyEntryMouseDragged(_ event: NSEvent) -> Bool {
        guard let entry = keyEntryTracking else { return false }
        if entry.isFocused { entry.pointer("drag", event, at: entry.convert(convert(event.locationInWindow, from: nil), from: content), wasFocused: true) }
        return true
    }

    func keyEntryMouseUp() -> Bool {
        guard keyEntryTracking != nil else { return false }
        keyEntryTracking = nil
        return true
    }

    func keyEntryCursor(at p: CGPoint) -> NSCursor? {
        keyEntry(at: p) != nil ? .iBeam : nil
    }

    func keyFieldSubmitted(_ e: Element, _ text: String) {
        if !e.style.secretField.isEmpty {
            performSecretSubmit(e, text)
            return
        }
        guard let a = e.style.onTap else { return }
        runtime.perform(action: a, on: e, arguments: [.string(text)])
    }

    func moveFocus(from entry: KeyEntryLayer, forward: Bool) {
        if let element = focusables().first(where: { $0.renderObject === entry }) {
            focused = element
        }
        moveFocus(forward: forward)
    }
}

final class LoomKeyEntryResponder: LoomKeyFieldResponder {
    private var entry: KeyEntryLayer? { field as? KeyEntryLayer }

    override func insertText(_ insertString: Any) {
        entry?.insert(insertString)
    }

    override func doCommand(by selector: Selector) {
        if entry?.perform(selector) == false { nextResponder?.doCommand(by: selector) }
    }

    override func selectAll(_ sender: Any?) {
        entry?.selectAll()
    }

    @objc func copy(_ sender: Any?) {
        entry?.copySelection()
    }

    @objc func cut(_ sender: Any?) {
        entry?.cutSelection()
    }

    @objc func paste(_ sender: Any?) {
        entry?.pasteText()
    }

    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        entry?.validate(item.action) ?? false
    }
}

final class KeyEntryLayer: LoomLayer, LoomKeyFieldLayer {
    weak var view: LoomView?
    let responder = LoomKeyEntryResponder()
    private(set) lazy var accessibilityEntry = LoomKeyEntryAccessibility(entry: self)

    private(set) var text = ""
    private(set) var selection = 0..<0
    private(set) var label = ""
    private(set) var spoken = ""
    private(set) var locked = false

    override init() {
        super.init()
        responder.field = self
    }

    override init(layer: Any) { super.init(layer: layer) }

    required init?(coder: NSCoder) { fatalError() }

    var acceptsFocus: Bool { true }
    var isFocused: Bool { view?.window?.firstResponder === responder }

    static func selection(_ value: Value) -> Range<Int> {
        guard case let .list(items) = value, let first = items.first?.asInt else { return 0..<0 }
        let last = items.count > 1 ? items[1].asInt ?? first : first
        return min(first, last)..<max(first, last)
    }

    func reset() {
        if isFocused { view?.window?.makeFirstResponder(nil) }
        if view?.keyEntryTracking === self { view?.keyEntryTracking = nil }
        text = ""
        selection = 0..<0
        label = ""
        spoken = ""
        locked = false
    }

    override func configure(_ e: Element, theme: LoomTheme) {
        let style = e.style
        configure(text: style.text, selection: KeyEntryLayer.selection(style.markers), label: style.accessibilityLabel, spoken: style.accessibilityValue.asString ?? "", locked: style.disabled)
    }

    func configure(text: String, selection: Range<Int>, label: String, spoken: String, locked: Bool) {
        let count = text.count
        let clamped = min(max(0, selection.lowerBound), count)..<min(max(0, selection.upperBound), count)
        let textChanged = text != self.text
        let selectionChanged = clamped != self.selection
        self.text = text
        self.selection = clamped
        self.label = label
        self.spoken = spoken
        self.locked = locked
        guard isFocused else { return }
        if textChanged { NSAccessibility.post(element: accessibilityEntry, notification: .valueChanged) }
        if textChanged || selectionChanged { NSAccessibility.post(element: accessibilityEntry, notification: .selectedTextChanged) }
    }

    private func send(_ fields: [String: Value]) {
        guard let view, let e = owner else { return }
        view.nativeChanged(e, .record(fields))
    }

    func submit() {
        guard let view, let e = owner else { return }
        view.keyFieldSubmitted(e, text)
    }

    func becameFocused() -> Bool {
        send(["kind": .string("focus"), "focused": .bool(true)])
        return true
    }

    func resignedFocus() {
        send(["kind": .string("focus"), "focused": .bool(false)])
    }

    func pointer(_ kind: String, _ event: NSEvent, at point: CGPoint, wasFocused: Bool) {
        guard !locked else { return }
        send([
            "kind": .string(kind),
            "x": .double(Double(point.x)),
            "y": .double(Double(point.y)),
            "clicks": .int(event.clickCount),
            "shift": .bool(event.modifierFlags.contains(.shift)),
            "wasFocused": .bool(wasFocused),
        ])
    }

    func keyDown(_ event: NSEvent) -> Bool {
        if event.keyCode == 48 {
            moveFocus(forward: !event.modifierFlags.contains(.shift))
            return true
        }
        guard !locked, !isBusy else { return true }
        if event.keyCode == 115 || event.keyCode == 119 {
            command(event.keyCode == 115 ? "home" : "end", shift: event.modifierFlags.contains(.shift))
            return true
        }
        responder.interpretKeyEvents([event])
        return true
    }

    func insert(_ insertString: Any) {
        let string = (insertString as? NSAttributedString)?.string ?? (insertString as? String) ?? ""
        guard !string.isEmpty, !locked else { return }
        send(["kind": .string("insert"), "text": .string(string)])
    }

    static let commands: [String: (name: String, shift: Bool)] = [
        "deleteBackward:": ("deleteBackward", false),
        "deleteBackwardByDecomposingPreviousCharacter:": ("deleteBackward", false),
        "deleteForward:": ("deleteForward", false),
        "deleteWordBackward:": ("deleteToStart", false),
        "deleteToBeginningOfLine:": ("deleteToStart", false),
        "deleteToBeginningOfParagraph:": ("deleteToStart", false),
        "deleteWordForward:": ("deleteToEnd", false),
        "deleteToEndOfLine:": ("deleteToEnd", false),
        "deleteToEndOfParagraph:": ("deleteToEnd", false),
        "moveLeft:": ("left", false),
        "moveBackward:": ("left", false),
        "moveRight:": ("right", false),
        "moveForward:": ("right", false),
        "moveLeftAndModifySelection:": ("left", true),
        "moveBackwardAndModifySelection:": ("left", true),
        "moveRightAndModifySelection:": ("right", true),
        "moveForwardAndModifySelection:": ("right", true),
        "moveUp:": ("home", false),
        "moveWordLeft:": ("home", false),
        "moveWordBackward:": ("home", false),
        "moveToBeginningOfLine:": ("home", false),
        "moveToLeftEndOfLine:": ("home", false),
        "moveToBeginningOfParagraph:": ("home", false),
        "moveToBeginningOfDocument:": ("home", false),
        "scrollToBeginningOfDocument:": ("home", false),
        "moveUpAndModifySelection:": ("home", true),
        "moveWordLeftAndModifySelection:": ("home", true),
        "moveWordBackwardAndModifySelection:": ("home", true),
        "moveToBeginningOfLineAndModifySelection:": ("home", true),
        "moveToLeftEndOfLineAndModifySelection:": ("home", true),
        "moveParagraphBackwardAndModifySelection:": ("home", true),
        "moveToBeginningOfDocumentAndModifySelection:": ("home", true),
        "moveDown:": ("end", false),
        "moveWordRight:": ("end", false),
        "moveWordForward:": ("end", false),
        "moveToEndOfLine:": ("end", false),
        "moveToRightEndOfLine:": ("end", false),
        "moveToEndOfParagraph:": ("end", false),
        "moveToEndOfDocument:": ("end", false),
        "scrollToEndOfDocument:": ("end", false),
        "moveDownAndModifySelection:": ("end", true),
        "moveWordRightAndModifySelection:": ("end", true),
        "moveWordForwardAndModifySelection:": ("end", true),
        "moveToEndOfLineAndModifySelection:": ("end", true),
        "moveToRightEndOfLineAndModifySelection:": ("end", true),
        "moveParagraphForwardAndModifySelection:": ("end", true),
        "moveToEndOfDocumentAndModifySelection:": ("end", true),
    ]

    func perform(_ selector: Selector) -> Bool {
        let name = NSStringFromSelector(selector)
        switch name {
        case "insertNewline:", "insertLineBreak:", "insertNewlineIgnoringFieldEditor:":
            submit()
        case "insertTab:", "insertTabIgnoringFieldEditor:":
            moveFocus(forward: true)
        case "insertBacktab:":
            moveFocus(forward: false)
        case "selectAll:":
            selectAll()
        case "cancelOperation:":
            return false
        default:
            guard let command = KeyEntryLayer.commands[name], !locked else { return true }
            self.command(command.name, shift: command.shift)
        }
        return true
    }

    private func command(_ name: String, shift: Bool) {
        send(["kind": .string("command"), "name": .string(name), "shift": .bool(shift)])
    }

    private func moveFocus(forward: Bool) {
        view?.moveFocus(from: self, forward: forward)
    }

    func selectAll() {
        guard !locked else { return }
        command("selectAll", shift: false)
    }

    var selectedText: String {
        let characters = Array(text)
        guard selection.lowerBound < selection.upperBound, selection.upperBound <= characters.count else { return "" }
        return String(characters[selection])
    }

    func copySelection() {
        let selected = selectedText
        guard !selected.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(selected, forType: .string)
    }

    func cutSelection() {
        guard !locked, !isBusy, !selectedText.isEmpty else { return }
        copySelection()
        command("cut", shift: false)
    }

    func pasteText() {
        guard !locked, !isBusy, let string = NSPasteboard.general.string(forType: .string) else { return }
        send(["kind": .string("paste"), "text": .string(string)])
    }

    func validate(_ action: Selector?) -> Bool {
        switch action {
        case #selector(LoomKeyEntryResponder.copy(_:)): return !selectedText.isEmpty
        case #selector(LoomKeyEntryResponder.cut(_:)): return !locked && !selectedText.isEmpty
        case #selector(LoomKeyEntryResponder.paste(_:)): return !locked && NSPasteboard.general.string(forType: .string) != nil
        case #selector(NSResponder.selectAll(_:)): return !locked && !text.isEmpty
        default: return true
        }
    }

    func setText(_ string: String) {
        guard !locked else { return }
        send(["kind": .string("set"), "text": .string(string)])
    }

    func select(_ range: NSRange) {
        guard !locked else { return }
        let characters = characterRange(range)
        send(["kind": .string("select"), "start": .int(characters.lowerBound), "end": .int(characters.upperBound)])
    }

    var screenFrame: CGRect {
        view?.screenRect(bounds, in: self) ?? .zero
    }

    func utf16Range(_ range: Range<Int>) -> NSRange {
        let characters = Array(text)
        let start = String(characters[0..<min(range.lowerBound, characters.count)]).utf16.count
        let length = String(characters[min(range.lowerBound, characters.count)..<min(range.upperBound, characters.count)]).utf16.count
        return NSRange(location: start, length: length)
    }

    func characterRange(_ range: NSRange) -> Range<Int> {
        let utf16 = text.utf16
        let lower = min(max(0, range.location), utf16.count)
        let upper = min(max(lower, range.location + range.length), utf16.count)
        guard let start = utf16.index(utf16.startIndex, offsetBy: lower, limitedBy: utf16.endIndex),
              let end = utf16.index(utf16.startIndex, offsetBy: upper, limitedBy: utf16.endIndex) else { return 0..<0 }
        let from = text.distance(from: text.startIndex, to: start.samePosition(in: text) ?? text.startIndex)
        let to = text.distance(from: text.startIndex, to: end.samePosition(in: text) ?? text.endIndex)
        return from..<max(from, to)
    }

}

final class LoomKeyEntryAccessibility: NSAccessibilityElement {
    weak var entry: KeyEntryLayer?

    init(entry: KeyEntryLayer) {
        self.entry = entry
        super.init()
    }

    private var text: String { entry?.text ?? "" }
    private var locked: Bool { entry?.locked ?? true }

    override func accessibilityParent() -> Any? { entry?.view }
    override func accessibilityFrame() -> NSRect { entry?.screenFrame ?? .zero }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .textField }
    override func accessibilityLabel() -> String? {
        guard let label = entry?.label, !label.isEmpty else { return nil }
        return label
    }
    override func accessibilityValue() -> Any? { text }
    override func accessibilityValueDescription() -> String? {
        guard let spoken = entry?.spoken, !spoken.isEmpty else { return nil }
        return spoken
    }
    override func isAccessibilityEnabled() -> Bool { !locked }
    override func isAccessibilityFocused() -> Bool { entry?.isFocused ?? false }
    override func accessibilityNumberOfCharacters() -> Int { text.utf16.count }
    override func accessibilityInsertionPointLineNumber() -> Int { 0 }
    override func accessibilitySelectedTextRange() -> NSRange { entry.map { $0.utf16Range($0.selection) } ?? NSRange(location: 0, length: 0) }
    override func accessibilitySelectedText() -> String? { entry?.selectedText }
    override func accessibilityVisibleCharacterRange() -> NSRange { NSRange(location: 0, length: text.utf16.count) }
    override func accessibilityString(for range: NSRange) -> String? { (text as NSString).substring(with: NSIntersectionRange(range, NSRange(location: 0, length: text.utf16.count))) }
    override func accessibilityLine(for index: Int) -> Int { 0 }
    override func accessibilityRange(forLine line: Int) -> NSRange { NSRange(location: 0, length: text.utf16.count) }

    override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        if selector == #selector(setAccessibilityValue(_:)) || selector == #selector(setAccessibilitySelectedTextRange(_:)) { return !locked }
        return super.isAccessibilitySelectorAllowed(selector)
    }

    override func setAccessibilityFocused(_ focused: Bool) {
        guard focused, let entry, !entry.isFocused, entry.responder.acceptsFirstResponder else { return }
        entry.view?.window?.makeFirstResponder(entry.responder)
    }

    override func setAccessibilityValue(_ value: Any?) {
        let string = (value as? String) ?? (value as? NSAttributedString)?.string ?? ""
        entry?.setText(string)
    }

    override func setAccessibilitySelectedTextRange(_ range: NSRange) {
        entry?.select(range)
    }

    override func accessibilityPerformConfirm() -> Bool {
        guard let entry, !entry.locked else { return false }
        entry.submit()
        return true
    }
}
