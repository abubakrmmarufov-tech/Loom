import AppKit
import LoomCore

public protocol LoomSecretInput: LoomNativeTextInput {
    var secretText: String { get }
    func setSecretText(_ text: String)
    func submitSecretText()
}

public final class LoomSecretField {
    public var onSubmit: ((String) -> Void)?
    public var onAttach: (() -> Void)?
    private weak var inputOwner: LoomView?
    private weak var input: LoomSecretInput?
    private weak var cells: CodeFieldLayer?

    public init() {}

    public var isAttached: Bool { input != nil || cells != nil }

    public var text: String { input?.secretText ?? cells?.code ?? "" }

    public func set(_ text: String) {
        if let input { input.setSecretText(text) } else { cells?.setSecretText(text) }
    }

    public func clear() {
        guard !text.isEmpty else { return }
        set("")
    }

    public func submit() {
        if let input { input.submitSecretText() } else { cells?.invoke() }
    }

    @discardableResult
    public func focus() -> Bool {
        guard let owner = cells?.view ?? inputOwner, !owner.isPassivePreview,
              let window = cells?.view?.window ?? input?.view.window,
              let responder = cells?.responder ?? input?.responder else { return false }
        return window.firstResponder === responder || window.makeFirstResponder(responder)
    }

    func attach(_ input: LoomSecretInput, in owner: LoomView) {
        inputOwner = owner
        self.input = input
        cells = nil
        onAttach?()
    }

    func attach(_ field: CodeFieldLayer) {
        cells = field
        input = nil
        inputOwner = nil
        onAttach?()
    }

    func isAttached(_ field: CodeFieldLayer) -> Bool { cells === field }

    func detach(_ field: CodeFieldLayer) {
        if cells === field { cells = nil }
    }
}

extension LoomView {
    public func bindSecretField(_ name: String, _ field: LoomSecretField) {
        secretFields[name] = field
        for (id, control) in natives {
            guard let input = control as? LoomSecretInput, let e = renderer.controls[id], e.style.secretField == name else { continue }
            field.attach(input, in: self)
        }
        for (id, input) in fallbackSecrets {
            guard let e = renderer.controls[id], e.style.secretField == name else { continue }
            field.attach(input, in: self)
        }
        for (_, e) in renderer.controls where e.kind == .codeField && e.style.secretField == name {
            guard let cells = e.renderObject as? CodeFieldLayer else { continue }
            cells.view = self
            field.attach(cells)
        }
    }

    public func secretField(_ name: String) -> LoomSecretField {
        if let field = secretFields[name] { return field }
        let field = LoomSecretField()
        bindSecretField(name, field)
        return field
    }

    func attachSecretField(_ e: Element, _ control: LoomNativeControl) {
        let name = e.style.secretField
        guard !name.isEmpty, let input = control as? LoomSecretInput else { return }
        secretField(name).attach(input, in: self)
    }

    func secretEdit(_ value: Value) -> Value {
        switch value {
        case let .record(fields):
            if let code = fields["code"] {
                return .record(["kind": fields["kind"] ?? .string("type"), "length": .int(code.text.utf16.count)])
            }
            if let text = fields["text"] {
                return .record(["kind": .string("type"), "length": .int(text.text.utf16.count)])
            }
            return .record(["kind": .string("type"), "length": .int(0)])
        default:
            return .record(["kind": .string("type"), "length": .int(value.text.utf16.count)])
        }
    }

    func performSecretEdit(_ e: Element, _ value: Value) {
        guard let action = e.style.onChange else { return }
        runtime.perform(action: action, on: e, arguments: [secretEdit(value)])
    }

    func performSecretSubmit(_ e: Element, _ text: String) {
        secretFields[e.style.secretField]?.onSubmit?(text)
        if let action = e.style.onTap { runtime.perform(action: action, on: e) }
    }
}

final class LoomFieldSecretInput: LoomSecretInput {
    let field: NSTextField
    private weak var owner: LoomView?
    private weak var element: Element?
    var onSubmit: ((String) -> Void)?

    init(field: NSTextField, owner: LoomView, element: Element) {
        self.field = field
        self.owner = owner
        self.element = element
    }

    var view: NSView { field }

    var responder: NSResponder? { field }

    func update(_ element: Element, theme: LoomTheme, animated: Bool) {}

    func shake() {
        NSSound.beep()
    }

    var secretText: String { field.stringValue }

    func setSecretText(_ text: String) {
        field.stringValue = text
    }

    func submitSecretText() {
        guard let owner, let element else { return }
        owner.performSecretSubmit(element, field.stringValue)
    }
}

extension LoomView {
    func attachFallbackSecret(_ e: Element, _ field: NSTextField, id: ObjectIdentifier) {
        guard !e.style.secretField.isEmpty else { return }
        let input = LoomFieldSecretInput(field: field, owner: self, element: e)
        fallbackSecrets[id] = input
        secretField(e.style.secretField).attach(input, in: self)
    }

    @_spi(LoomTools) public func automationTypeSecret(_ input: String, into element: Element) -> Bool {
        guard automationVisible(element), !element.style.disabled, element.kind == .textField || element.kind == .codeField else { return false }
        if element.kind == .codeField {
            guard let cells = element.renderObject as? CodeFieldLayer else { return false }
            cells.setSecretText(cells.code + input)
            performSecretEdit(element, .record(["code": .string(cells.code), "kind": .string("type")]))
            return true
        }
        let control: LoomSecretInput? = (materialize(element) as? LoomSecretInput) ?? fallbackSecrets[ObjectIdentifier(element)]
        guard let control else { return false }
        let text = control.secretText + input
        control.setSecretText(text)
        performSecretEdit(element, .string(control.secretText))
        return true
    }
}

public enum LoomTextContentType {
    public static func apply(_ name: String, to field: NSTextField) {
        guard #available(macOS 11.0, *) else { return }
        let type: NSTextContentType?
        switch name {
        case "username": type = .username
        case "password": type = .password
        case "oneTimeCode": type = .oneTimeCode
        default: type = nil
        }
        if field.contentType != type { field.contentType = type }
    }
}

enum LoomSecureField {
    static func configure(_ field: NSTextField, secure: Bool) {
        let value = field.stringValue
        let enabled = field.isEnabled
        let cell: NSTextFieldCell = secure ? NSSecureTextFieldCell(textCell: value) : NSTextFieldCell(textCell: value)
        cell.isEditable = true
        cell.isSelectable = true
        cell.isEnabled = enabled
        cell.isBordered = false
        cell.drawsBackground = false
        cell.focusRingType = .none
        cell.usesSingleLineMode = true
        cell.isScrollable = true
        field.cell = cell
    }
}
