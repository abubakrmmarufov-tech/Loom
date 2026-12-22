import AppKit
import LoomCore

extension LoomView {
    public static func keyName(_ event: NSEvent) -> String? {
        switch event.keyCode {
        case 123: return "left"
        case 124: return "right"
        case 125: return "down"
        case 126: return "up"
        case 53: return "escape"
        case 116: return "pageUp"
        case 121: return "pageDown"
        case 115: return "home"
        case 119: return "end"
        case 36, 76: return "return"
        case 51: return "delete"
        case 117: return "forwardDelete"
        case 49: return "space"
        default: return nil
        }
    }

    public static func keyModifiers(_ flags: NSEvent.ModifierFlags) -> Value {
        var list: [Value] = []
        if flags.contains(.shift) { list.append("shift") }
        if flags.contains(.command) { list.append("cmd") }
        if flags.contains(.option) { list.append("option") }
        if flags.contains(.control) { list.append("ctrl") }
        return .list(list)
    }

    public static func shortcutKeyName(_ event: NSEvent) -> String? {
        if event.keyCode == 48 { return "tab" }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !flags.isDisjoint(with: [.control, .command]), let characters = event.charactersIgnoringModifiers?.lowercased(),
              characters.count == 1, let scalar = characters.unicodeScalars.first,
              ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) else { return nil }
        return characters
    }

    static func fieldKeyName(_ selector: Selector, event: NSEvent?) -> String? {
        switch selector {
        case #selector(NSResponder.moveUp(_:)): return "up"
        case #selector(NSResponder.moveDown(_:)): return "down"
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)): return "tab"
        case #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)): return "pageUp"
        case #selector(NSResponder.scrollPageDown(_:)), #selector(NSResponder.pageDown(_:)): return "pageDown"
        case #selector(NSResponder.cancelOperation(_:)): return "escape"
        default: break
        }
        guard let event else { return nil }
        return event.keyCode == 53 ? "escape" : shortcutKeyName(event)
    }

    func ownKeyEvent(_ event: NSEvent?) -> NSEvent? {
        guard let event, event.type == .keyDown, let window, event.window === window else { return nil }
        return event
    }

    func focusTakesKey(_ name: String) -> Bool {
        guard let e = focused else { return false }
        switch name {
        case "space", "return", "escape": return true
        case "left", "right": return e.kind == .slider || e.kind == .stepSlider
        case "up", "down": return e.kind == .slider && e.style.vertical
        default: return false
        }
    }
}
