import AppKit
import LoomCore

extension LoomView {
    public var focusesCodeField: Bool {
        guard let responder = window?.firstResponder as? LoomKeyFieldResponder else { return false }
        return responder.field is CodeFieldLayer && responder.view === self
    }

    var codeFieldDigitName: String {
        let key = "VoiceOver.Common.DigitOf"
        let s = runtime.environment?.localized(key) ?? key
        return s == key ? "Digit %d of %d" : s
    }

    func codeField(at p: CGPoint) -> (CodeFieldLayer, Int)? {
        guard renderer.codeFieldsCount > 0, let e = hit(runtime.root, p, { $0.kind == .codeField })?.0, let layer = e.renderObject as? CodeFieldLayer else { return nil }
        guard let index = layer.cell(at: layer.convert(p, from: content)) else { return nil }
        return (layer, index)
    }

    func codeFieldMouseDown(_ p: CGPoint) -> Bool {
        guard let (layer, index) = codeField(at: p) else { return false }
        layer.view = self
        layer.focus(index)
        return true
    }

    func codeFieldEdited(_ field: CodeFieldLayer, _ e: Element, kind: String) {
        if !editedKeyFields.contains(where: { $0 === field }) { editedKeyFields.append(field) }
        nativeChanged(e, .record(["code": .string(field.code), "kind": .string(kind)]))
    }

}

final class LoomCodeFieldResponder: LoomKeyFieldResponder {
    @objc func paste(_ sender: Any?) {
        (field as? CodeFieldLayer)?.paste()
    }
}

final class CodeFieldLayer: LoomLayer, LoomKeyFieldLayer {
    struct Style: Equatable {
        var text: CGColor
        var locked: CGColor
        var fill: CGColor
        var accent: CGColor

        init(_ theme: LoomTheme) {
            text = theme.color(nil, default: "text")
            locked = theme.color(nil, default: "secondary")
            fill = theme.color(nil, default: "surface")
            accent = theme.color(nil, default: "accent")
        }
    }

    static let cell: CGFloat = 40
    static let gap: CGFloat = 8
    static let inset: CGFloat = 10
    static let font: LoomFont = {
        if #available(macOS 10.15, *) { return .monospacedSystemFont(ofSize: 24, weight: .medium) }
        return LoomFont.named("Menlo-Regular", size: 24) ?? .systemFont(ofSize: 24)
    }()

    weak var view: LoomView?
    let responder = LoomCodeFieldResponder()
    private(set) var palette = Style(.light)
    private(set) var label = ""
    private weak var secret: LoomSecretField?

    private(set) var digits: [Int?] = []
    private(set) var focusedCell: Int?
    private(set) var locked = false
    private(set) var cellLayers: [CALayer] = []
    private var texts: [LoomTimeTextLayer?] = []
    private var axCells: [LoomCodeCellElement] = []
    private(set) lazy var accessibilityGroup = LoomCodeFieldAccessibility(field: self)

    override init() {
        super.init()
        responder.field = self
    }

    override init(layer: Any) { super.init(layer: layer) }

    required init?(coder: NSCoder) { fatalError() }

    override var contentsScale: CGFloat {
        didSet { if contentsScale != oldValue { restyle() } }
    }

    var acceptsFocus: Bool { true }
    var code: String { digits.compactMap { $0 }.map(String.init).joined() }
    var isComplete: Bool { !digits.isEmpty && digits.allSatisfy { $0 != nil } }
    var isFocused: Bool { view?.window?.firstResponder === responder }
    var digitName: String { view?.codeFieldDigitName ?? "Digit %d of %d" }
    private var firstEmpty: Int? { digits.firstIndex { $0 == nil } }
    private var scale: CGFloat { max(1, contentsScale) }

    func reset() {
        if isFocused { view?.window?.makeFirstResponder(nil) }
        secret?.detach(self)
        secret = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for cell in cellLayers { cell.removeFromSuperlayer() }
        CATransaction.commit()
        cellLayers = []
        texts = []
        digits = []
        axCells = []
        focusedCell = nil
        locked = false
        label = ""
    }

    override func configure(_ e: Element, theme: LoomTheme) {
        let palette = Style(theme)
        if palette != self.palette {
            self.palette = palette
            restyle()
        }
        label = e.style.accessibilityLabel
        let code = e.style.secretField.isEmpty ? e.style.text : self.code
        configure(count: max(1, e.style.columns), locked: e.style.disabled, code: code, animated: !digits.isEmpty)
        let name = e.style.secretField
        if !name.isEmpty, let view {
            let field = view.secretField(name)
            if field !== secret || !field.isAttached(self) {
                secret = field
                field.attach(self)
            }
        }
    }

    func configure(count: Int, locked: Bool, code: String, animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if count != digits.count {
            rebuild(count)
            layoutCells()
        }
        if locked != self.locked {
            self.locked = locked
            restyle()
        }
        if code != self.code { apply(code: code, animated: animated) }
        CATransaction.commit()
    }

    private func rebuild(_ count: Int) {
        while cellLayers.count > count {
            cellLayers.removeLast().removeFromSuperlayer()
            texts.removeLast()
        }
        while cellLayers.count < count {
            let cell = CALayer()
            cell.anchorPoint = .zero
            cell.cornerRadius = 10
            if #available(macOS 10.15, *) { cell.cornerCurve = .continuous }
            cell.masksToBounds = true
            cell.borderWidth = 1
            cell.delegate = LoomActionlessDelegate.shared
            addSublayer(cell)
            cellLayers.append(cell)
            texts.append(nil)
        }
        digits = Array(digits.prefix(count)) + Array(repeating: nil, count: max(0, count - digits.count))
        if let f = focusedCell, f >= count { focusedCell = count - 1 }
        axCells = (0..<count).map { LoomCodeCellElement(field: self, index: $0) }
        restyle()
        setNeedsLayout()
    }

    private func apply(code: String, animated: Bool) {
        let incoming = code.compactMap { $0.wholeNumberValue }
        for i in digits.indices {
            set(i, i < incoming.count ? incoming[i] : nil, animated: animated)
        }
        if focusedCell != nil { focusedCell = firstEmpty ?? digits.count - 1 }
        restyle()
    }

    private func restyle() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let focused = (isFocused || becoming) && !locked ? focusedCell : nil
        for (i, cell) in cellLayers.enumerated() {
            cell.backgroundColor = palette.fill
            cell.borderColor = focused == i ? palette.accent : CGColor.clear
            if let t = texts[i], let d = digits[i] {
                t.configure(string: "\(d)", color: locked ? palette.locked : palette.text, fill: nil, scale: scale)
            }
        }
        CATransaction.commit()
    }

    private var origin: CGPoint {
        let n = CGFloat(cellLayers.count)
        let width = n * CodeFieldLayer.cell + max(0, n - 1) * CodeFieldLayer.gap + CodeFieldLayer.inset * 2
        return CGPoint(x: ((bounds.width - width) / 2).rounded() + CodeFieldLayer.inset, y: ((bounds.height - CodeFieldLayer.cell) / 2).rounded())
    }

    func cellFrame(_ i: Int) -> CGRect {
        let o = origin
        return CGRect(x: o.x + CGFloat(i) * (CodeFieldLayer.cell + CodeFieldLayer.gap), y: o.y, width: CodeFieldLayer.cell, height: CodeFieldLayer.cell)
    }

    private func textFrame(_ t: LoomTimeTextLayer) -> CGRect {
        let size = t.measure()
        return CGRect(x: ((CodeFieldLayer.cell - size.width) / 2).rounded(), y: 7, width: size.width, height: size.height)
    }

    override func layoutSublayers() {
        super.layoutSublayers()
        if let last = cellLayers.last, sublayers?.last !== last {
            for cell in cellLayers { addSublayer(cell) }
        }
        layoutCells()
    }

    private func layoutCells() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, cell) in cellLayers.enumerated() {
            let f = cellFrame(i)
            cell.bounds = CGRect(origin: .zero, size: f.size)
            cell.position = f.origin
            if let t = texts[i] {
                let tf = textFrame(t)
                t.bounds = CGRect(origin: .zero, size: tf.size)
                t.position = tf.origin
            }
        }
        CATransaction.commit()
    }

    private func set(_ i: Int, _ digit: Int?, animated: Bool) {
        guard i < digits.count, digits[i] != digit else { return }
        digits[i] = digit
        if let old = texts[i] {
            texts[i] = nil
            remove(old, animated: animated)
        }
        guard let digit else { return }
        let t = LoomTimeTextLayer()
        t.font = CodeFieldLayer.font
        t.anchorPoint = .zero
        t.configure(string: "\(digit)", color: locked ? palette.locked : palette.text, fill: nil, scale: scale)
        let f = textFrame(t)
        t.bounds = CGRect(origin: .zero, size: f.size)
        t.position = f.origin
        cellLayers[i].addSublayer(t)
        texts[i] = t
        if animated { appear(t, frame: f) }
    }

    private func appear(_ t: LoomTimeTextLayer, frame f: CGRect) {
        let alpha = CABasicAnimation(keyPath: "opacity")
        alpha.fromValue = 0
        alpha.toValue = 1
        alpha.duration = 0.2
        alpha.timingFunction = CAMediaTimingFunction(name: .easeOut)
        t.add(alpha, forKey: "opacity")
        let move = CABasicAnimation(keyPath: "position")
        move.fromValue = NSValue(point: CGPoint(x: f.minX, y: f.minY + 5))
        move.toValue = NSValue(point: f.origin)
        move.duration = 0.2
        move.timingFunction = CAMediaTimingFunction(name: .easeOut)
        t.add(move, forKey: "position")
        let spring = CASpringAnimation(keyPath: "transform")
        spring.mass = 5
        spring.stiffness = 900
        spring.damping = 88
        spring.duration = spring.settlingDuration
        spring.timingFunction = CAMediaTimingFunction(name: .linear)
        spring.fromValue = NSValue(caTransform3D: CodeFieldLayer.scaled(0.1, f.size, scale))
        spring.toValue = NSValue(caTransform3D: CodeFieldLayer.scaled(1, f.size, scale))
        spring.isRemovedOnCompletion = true
        spring.fillMode = .forwards
        spring.speed = Float(spring.duration / 0.2)
        t.add(spring, forKey: "transform")
    }

    private func remove(_ t: LoomTimeTextLayer, animated: Bool) {
        guard animated else {
            t.removeFromSuperlayer()
            return
        }
        let from = t.presentation()?.opacity ?? t.opacity
        let alpha = CABasicAnimation(keyPath: "opacity")
        alpha.fromValue = from
        alpha.toValue = 0
        alpha.duration = 0.2
        alpha.timingFunction = CAMediaTimingFunction(name: .easeOut)
        alpha.isRemovedOnCompletion = false
        alpha.fillMode = .forwards
        alpha.delegate = LoomAnimationCompletion { [weak t] _ in t?.removeFromSuperlayer() }
        t.add(alpha, forKey: "opacity")
        let shrink = CABasicAnimation(keyPath: "transform")
        shrink.fromValue = NSValue(caTransform3D: CodeFieldLayer.scaled(1, t.bounds.size, scale))
        shrink.toValue = NSValue(caTransform3D: CodeFieldLayer.scaled(0.01, t.bounds.size, scale))
        shrink.duration = 0.2
        shrink.timingFunction = CAMediaTimingFunction(name: .easeOut)
        shrink.isRemovedOnCompletion = false
        shrink.fillMode = .forwards
        t.add(shrink, forKey: "transform")
    }

    static func scaled(_ s: CGFloat, _ size: CGSize, _ scale: CGFloat) -> CATransform3D {
        let cx = floor(size.width / 2 * scale) / scale, cy = floor(size.height / 2 * scale) / scale
        var t = CATransform3DTranslate(CATransform3DIdentity, cx, cy, 0)
        t = CATransform3DScale(t, s, s, 1)
        return CATransform3DTranslate(t, -cx, -cy, 0)
    }

    func cell(at point: CGPoint) -> Int? {
        cellLayers.indices.first { cellFrame($0).contains(point) }
    }

    func focus(_ index: Int) {
        guard cellLayers.indices.contains(index), responder.acceptsFirstResponder else { return }
        if isFocused {
            guard focusedCell != index else { return }
            focusedCell = index
            restyle()
            NSAccessibility.post(element: axCells[index], notification: .focusedUIElementChanged)
        } else {
            focusedCell = index
            if view?.window?.makeFirstResponder(responder) != true { focusedCell = nil }
        }
    }

    private var becoming = false

    func becameFocused() -> Bool {
        if focusedCell == nil { focusedCell = firstEmpty ?? max(0, digits.count - 1) }
        becoming = true
        restyle()
        becoming = false
        return true
    }

    func resignedFocus() {
        focusedCell = nil
        restyle()
    }

    private static let digitKeys: [UInt16: Int] = [29: 0, 18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9, 82: 0, 83: 1, 84: 2, 85: 3, 86: 4, 87: 5, 88: 6, 89: 7, 91: 8, 92: 9]

    func keyDown(_ event: NSEvent) -> Bool {
        guard !locked else {
            if event.keyCode == 48 { view?.moveFocus(from: self, forward: !event.modifierFlags.contains(.shift)) }
            return true
        }
        if isBusy, event.keyCode != 48 { return true }
        if !event.modifierFlags.intersection([.command, .control]).isEmpty { return false }
        if let d = CodeFieldLayer.digitKeys[event.keyCode] {
            type(d)
            return true
        }
        switch event.keyCode {
        case 51: delete()
        case 48: move(right: !event.modifierFlags.contains(.shift), wrap: true)
        case 124: move(right: true, wrap: true)
        case 123: move(right: false, wrap: true)
        case 36, 76: invoke()
        default:
            guard event.characters?.isEmpty == false else { return true }
            if let i = focusedCell, i < cellLayers.count { LoomView.addShake(to: cellLayers[i]) }
            NSSound.beep()
        }
        return true
    }

    private func edited(_ kind: String) {
        if let view, let e = owner { view.codeFieldEdited(self, e, kind: kind) }
    }

    private func submit() {
        if let view, let e = owner { view.keyFieldSubmitted(e, code) }
    }

    func type(_ digit: Int) {
        guard let i = focusedCell, i < digits.count else { return }
        set(i, digit, animated: true)
        edited("type")
        advance(from: i)
    }

    func delete() {
        guard let i = focusedCell, i < digits.count else { return }
        let had = digits[i] != nil
        set(i, nil, animated: true)
        if had { edited("delete") }
        if i > 0 { focus(i - 1) }
    }

    private func advance(from i: Int) {
        if i < digits.count - 1 {
            focus(i + 1)
        } else if let e = firstEmpty {
            focus(e)
        }
        if isComplete, i == digits.count - 1 { submit() }
    }

    func move(right: Bool, wrap: Bool) {
        let count = cellLayers.count
        guard count > 0 else { return }
        let current = focusedCell ?? 0
        if right {
            focus(current + 1 < count ? current + 1 : 0)
            if isComplete, current == count - 1 { submit() }
        } else {
            focus(current > 0 ? current - 1 : count - 1)
        }
    }

    func invoke() {
        guard !locked else { return }
        if isComplete {
            submit()
        } else {
            focusAndShakeEmpty()
        }
    }

    func focusAndShakeEmpty() {
        guard let i = firstEmpty else { return }
        focus(i)
        LoomView.addShake(to: cellLayers[i])
    }

    func setSecretText(_ text: String) {
        configure(count: digits.count, locked: locked, code: text, animated: true)
    }

    func paste() {
        guard !locked, !isBusy, let items = NSPasteboard.general.pasteboardItems else { return }
        for item in items {
            let digits = (item.string(forType: .string) ?? "").compactMap { $0.wholeNumberValue }
            guard !digits.isEmpty else { continue }
            insert(digits)
            return
        }
    }

    func insert(_ values: [Int]) {
        guard values.count == digits.count, !locked else { return }
        for (i, v) in values.enumerated() { set(i, v, animated: true) }
        edited("paste")
        focus(digits.count - 1)
        submit()
    }

    func isCellFocused(_ index: Int) -> Bool { isFocused && focusedCell == index }

    func screenFrame(_ index: Int) -> CGRect {
        guard index < cellLayers.count, let view else { return .zero }
        return view.screenRect(cellFrame(index), in: self)
    }

    var screenFrame: CGRect {
        view?.screenRect(bounds, in: self) ?? .zero
    }

    func cellValue(_ index: Int) -> String {
        guard index < digits.count, let d = digits[index] else { return "" }
        return "\(d)"
    }

    var accessibilityCells: [LoomCodeCellElement] { axCells }
}

final class LoomCodeFieldAccessibility: NSAccessibilityElement {
    weak var field: CodeFieldLayer?

    init(field: CodeFieldLayer) {
        self.field = field
        super.init()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? {
        guard let label = field?.label, !label.isEmpty else { return nil }
        return label
    }
    override func accessibilityValue() -> Any? { field?.code }
    override func accessibilityChildren() -> [Any]? { field?.accessibilityCells }
    override func accessibilityFrame() -> NSRect { field?.screenFrame ?? .zero }
    override func accessibilityParent() -> Any? { field?.view }
}

final class LoomCodeCellElement: NSAccessibilityElement {
    weak var field: CodeFieldLayer?
    let index: Int

    init(field: CodeFieldLayer, index: Int) {
        self.field = field
        self.index = index
        super.init()
    }

    override func accessibilityParent() -> Any? { field?.accessibilityGroup }
    override func accessibilityRole() -> NSAccessibility.Role? { .textField }
    override func accessibilityLabel() -> String? {
        guard let field else { return nil }
        return String(format: field.digitName, index + 1, field.digits.count)
    }
    override func accessibilityValue() -> Any? { field?.cellValue(index) }
    override func accessibilityFrame() -> NSRect { field?.screenFrame(index) ?? .zero }
    override func isAccessibilityFocused() -> Bool { field?.isCellFocused(index) ?? false }
    override func setAccessibilityFocused(_ focused: Bool) {
        if focused { field?.focus(index) }
    }
}
