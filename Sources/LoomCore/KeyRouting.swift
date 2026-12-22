public enum LoomDocumentKey: String {
    case left, right, up, down, home, end, escape, space, enter, backspace, delete
    case pageUp = "pageup"
    case pageDown = "pagedown"

    public var name: String {
        switch self {
        case .enter: return "return"
        case .backspace: return "delete"
        case .delete: return "forwardDelete"
        case .pageUp: return "pageUp"
        case .pageDown: return "pageDown"
        default: return rawValue
        }
    }

    public static func modifiers(shift: Bool, command: Bool, option: Bool, control: Bool) -> Value {
        var list: [Value] = []
        if shift { list.append("shift") }
        if command { list.append("cmd") }
        if option { list.append("option") }
        if control { list.append("ctrl") }
        return .list(list)
    }

    package static func shortcut(tab: Bool, command: Bool, control: Bool, characters: @autoclosure () -> String?) -> String? {
        if tab { return "tab" }
        guard command || control, let characters = characters()?.lowercased(), characters.count == 1,
              let scalar = characters.unicodeScalars.first, ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) else { return nil }
        return characters
    }

    package static func focusTakes(_ name: String, kind: NodeKind?, vertical: Bool) -> Bool {
        guard let kind else { return false }
        switch name {
        case "space", "return", "escape": return true
        case "left", "right": return kind == .slider || kind == .stepSlider
        case "up", "down": return kind == .slider && vertical
        default: return false
        }
    }
}
