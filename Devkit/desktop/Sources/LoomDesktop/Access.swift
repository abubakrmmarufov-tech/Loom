import CLoomHost
import Foundation
import LoomCore

struct Access {
    enum Role: UInt32 {
        case group, button, checkBox, radioButton, text, link, image, slider, progress, meter, field, area, search, secret, radioGroup, row, menuItem, tabGroup, tab, toggle

        init?(named name: String) {
            switch name {
            case "button", "buttonWithChildren": self = .button
            case "checkBox", "checkbox": self = .checkBox
            case "switch": self = .toggle
            case "radioButton", "radio": self = .radioButton
            case "staticText", "staticTextValue", "text": self = .text
            case "link": self = .link
            case "image": self = .image
            case "slider": self = .slider
            case "levelIndicator": self = .meter
            case "progressIndicator": self = .progress
            case "group", "groupWithChildren": self = .group
            case "row": self = .row
            case "menuItem": self = .menuItem
            case "tabGroup": self = .tabGroup
            default: return nil
            }
        }

        var holdsState: Bool { self == .checkBox || self == .radioButton || self == .toggle }
    }

    enum Action: UInt32 { case press, menu, increment, decrement, focus, edit, reveal, named }

    struct Allowed: OptionSet {
        let rawValue: UInt32
        static let press = Allowed(rawValue: 1 << 5), menu = Allowed(rawValue: 1 << 6), adjust = Allowed(rawValue: 1 << 7)
        static let focus = Allowed(rawValue: 1 << 9), edit = Allowed(rawValue: 1 << 11), reveal = Allowed(rawValue: 1 << 12)
    }

    struct Node {
        let element: Element
        weak var screen: Screen?
        var part: UInt32 = 0
        var role: Role
        var frame = CGRect.zero
        var label = ""
        var value = ""
        var help = ""
        var enabled = true
        var focused = false
        var on: Bool?
        var selected: Bool?
        var range: (value: Double, low: Double, high: Double)?
        var allowed: Allowed = []
        var names: [String] = []
        var link: String?

        var id: UInt64 { UInt64(UInt(bitPattern: ObjectIdentifier(element))) }

        var waiting: Node {
            var node = self
            node.enabled = false
            node.allowed = []
            node.names = []
            return node
        }

        func send() {
            var flags = allowed.rawValue
            if !enabled { flags |= 1 }
            if let on { flags |= on ? 6 : 2 }
            if let selected { flags |= selected ? 24 : 8 }
            if range != nil { flags |= 1 << 8 }
            if focused { flags |= 1 << 10 }
            loom_access_node(id, part, LoomAccessNode(x: Float(frame.minX), y: Float(frame.minY), w: Float(frame.width), h: Float(frame.height), role: role.rawValue, flags: flags,
                                                      value: range?.value ?? 0, low: range?.low ?? 0, high: range?.high ?? 0), Self.clean(label), Self.clean(value), Self.clean(help))
            for name in names { loom_access_action(Self.clean(name)) }
        }

        private static func clean(_ text: String) -> String {
            text.utf8.contains(0) ? text.replacingOccurrences(of: "\0", with: "") : text
        }
    }

    let screen: Screen
    let type: Typesetter
    let field: Field?
    let texts: FieldTexts
    let place: (Element) -> Affine
    let embedded: (Element) -> Screen?

    func nodes(_ root: Element) -> [Node] {
        var found: [Node] = []
        visit(root, &found)
        prefix(&found)
        return found
    }

    private func visit(_ e: Element, _ found: inout [Node]) {
        let s = e.style
        if s.hidden || s.accessibilityRole == "none" || s.accessibilityRole == "sensitive" { return }
        let start = found.count
        defer {
            if s.busy {
                for i in start..<found.count { found[i] = found[i].waiting }
            }
        }
        if let inner = embedded(e) { return found.append(contentsOf: inner.accessNodes()) }
        if e.kind == .segments { return found.append(contentsOf: segments(e)) }
        let rich = rich(e)
        if let role = role(e, rich) {
            var node = describe(e, role, rich)
            node.frame = place(e).bounds(CGRect(origin: .zero, size: e.frame.size))
            node.selected = s.accessibilitySelected
            node.focused = field?.element === e
            node.allowed.formUnion(allowed(e))
            if s.onAccessibilityAction != nil, !s.disabled { node.names = Self.names(e) }
            node.link = single(e, rich)
            if node.link != nil, !s.disabled { node.allowed.insert(.press) }
            found.append(node)
            if node.link == nil, Self.linked(rich) { found.append(contentsOf: links(e)) }
            guard s.accessibilityRole.hasSuffix("WithChildren") else { return }
        }
        for c in e.children where e.hostsChosenAlternative(c) { visit(c, &found) }
    }

    static func names(_ e: Element) -> [String] {
        let names = e.style.accessibilityActions
        return names.isEmpty ? [e.style.accessibilityAction] : names
    }

    private func allowed(_ e: Element) -> Allowed {
        let s = e.style
        var allowed: Allowed = [.reveal]
        if s.onMenu != nil { allowed.insert(.menu) }
        if Field.takes(e), !s.disabled { return allowed.union(Field.secret(e) ? .focus : [.focus, .edit]) }
        if s.onAccessibilityPress != nil ? !s.disabled : Screen.interactive(e) && e.kind != .slider { allowed.insert(.press) }
        let slides = e.kind == .stepSlider || (e.kind == .slider && (s.binding != nil || s.onChange != nil))
        if !s.disabled, slides || s.onAccessibilityAdjust != nil { allowed.insert(.adjust) }
        if !s.disabled, slides { allowed.insert(.edit) }
        return allowed
    }

    private func role(_ e: Element, _ rich: LoomParsedSpans?) -> Role? {
        let s = e.style
        if let role = Role(named: s.accessibilityRole) { return role }
        switch e.kind {
        case .text:
            if e.layoutParent?.kind == .button || e.layoutParent?.style.onTap != nil { return nil }
            if s.onAccessibilityPress != nil || s.onTap != nil { return .button }
            return words(e, rich).isEmpty ? nil : single(e, rich) == nil ? .text : .link
        case .button: return .button
        case .toggle: return .toggle
        case .slider, .stepSlider: return .slider
        case .progress: return .progress
        case .image: return !s.checkmark.isEmpty ? .checkBox : s.onTap != nil ? .button : s.accessibilityLabel.isEmpty ? nil : .image
        case .textField: return Field.secret(e) ? .secret : Field.multiline(e) ? .area : .field
        case .searchField: return .search
        case .tokenField, .codeField: return Field.secret(e) ? .secret : .field
        default: return s.onTap != nil || s.onAccessibilityPress != nil ? .button : s.onAccessibilityAdjust != nil ? .slider : nil
        }
    }

    private func rich(_ e: Element) -> LoomParsedSpans? {
        e.kind != .text || (e.style.markdown.isEmpty && e.style.spans.isNull) ? nil : e.textRuns
    }

    private static func linked(_ rich: LoomParsedSpans?) -> Bool { rich?.rich.runs.contains { $0.link != nil } ?? false }

    private func words(_ e: Element, _ rich: LoomParsedSpans?) -> String {
        let text = rich?.string ?? e.style.rawText
        return Self.bare(text.isEmpty ? e.style.counter + (e.style.counterCount ?? "") : text)
    }

    private static func bare(_ text: String) -> String {
        let solid = { (c: Unicode.Scalar) in (33...126).contains(c.value) || c.properties.isAlphabetic }
        guard let first = text.unicodeScalars.first, let last = text.unicodeScalars.last, !solid(first) || !solid(last) else { return text }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func explicit(_ e: Element) -> String { e.style.accessibilityValue == .null ? "" : e.style.accessibilityValue.text }

    private static let chevrons: Set<Character> = [">", "›", "→", "❯"]

    private static func trimmed(_ text: String) -> String {
        var result = bare(text)
        while let last = result.last, chevrons.contains(last), result.count > 1 {
            result.removeLast()
            result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return result
    }

    private func describe(_ e: Element, _ role: Role, _ rich: LoomParsedSpans?) -> Node {
        let s = e.style
        var node = Node(element: e, screen: screen, role: role, label: s.accessibilityLabel, value: Self.explicit(e), help: s.accessibilityHelp, enabled: !s.disabled)
        switch e.kind {
        case .text:
            if s.accessibilityRole == "staticTextValue" {
                if node.value.isEmpty { node.value = words(e, rich) }
            } else if node.label.isEmpty {
                node.label = words(e, rich)
            }
        case .toggle:
            node.on = s.value != 0
        case .image where !s.checkmark.isEmpty:
            node.on = s.value != 0
        case .slider, .progress:
            let low = e.kind == .slider ? s.minValue : 0, high = e.kind == .slider ? s.maxValue : 1
            node.range = (s.value, low, high)
        case .stepSlider:
            let options = SegmentOption.read(s.steps).map(\.title), index = Int(s.value.rounded())
            node.range = (s.value, 0, Double(max(0, s.stepCount - 1)))
            if node.value.isEmpty, options.indices.contains(index) { node.value = options[index] }
        case .textField, .searchField, .tokenField, .codeField:
            if node.label.isEmpty { node.label = s.placeholder }
            if !Field.secret(e) { node.value = field?.element === e ? field?.edit.text ?? "" : texts.text(e) }
        default:
            gather(e, &node)
        }
        if node.role == .text, !node.value.isEmpty {
            node.label = node.label.isEmpty || node.label == node.value ? node.value : "\(node.label), \(node.value)"
            node.value = ""
        }
        return node
    }

    private func gather(_ e: Element, _ node: inout Node) {
        var parts: [String] = []
        var state: (role: Role, on: Bool)?
        var help = ""
        func walk(_ x: Element) {
            for c in x.children where !c.style.hidden && x.hostsChosenAlternative(c) && !["none", "sensitive"].contains(c.style.accessibilityRole) {
                let s = c.style
                if state == nil {
                    if let role = Role(named: s.accessibilityRole), role.holdsState {
                        state = (role, s.accessibilityValue == .null && !s.checkmark.isEmpty ? s.value != 0 : s.accessibilityValue.isTruthy)
                    } else if c.kind == .toggle || (c.kind == .image && !s.checkmark.isEmpty) {
                        state = (c.kind == .toggle ? .toggle : .checkBox, s.value != 0)
                    }
                }
                if help.isEmpty { help = s.accessibilityHelp }
                if !s.accessibilityLabel.isEmpty {
                    parts.append(s.accessibilityLabel)
                } else if c.kind == .text {
                    let text = words(c, rich(c))
                    if !text.isEmpty { parts.append(text) }
                } else {
                    walk(c)
                }
            }
        }
        if !e.style.accessibilityRole.hasSuffix("WithChildren") { walk(e) }
        if Role(named: e.style.accessibilityRole) == nil, let state { node.role = state.role }
        if node.label.isEmpty, !parts.isEmpty { node.label = parts.removeFirst() } else { parts = [] }
        while let last = parts.last, last.allSatisfy(Self.chevrons.contains) { parts.removeLast() }
        let rest = Self.trimmed(parts.joined(separator: ", "))
        if node.role.holdsState {
            let given = e.style.accessibilityValue
            node.on = given == .null ? state?.on ?? false : given.isTruthy
            node.value = given.asString ?? rest
        } else if node.value.isEmpty {
            node.value = rest
        }
        node.label = Self.trimmed(node.label)
        if node.help.isEmpty { node.help = help }
    }

    private func segments(_ e: Element) -> [Node] {
        let s = e.style, pose = place(e), frames = Painter.segmentFrames(e, type)
        return zip(SegmentOption.read(s.steps), frames).enumerated().map { index, item in
            Node(element: e, screen: screen, part: UInt32(index), role: .radioButton, frame: pose.bounds(item.1), label: item.0.title, help: s.accessibilityHelp, enabled: !s.disabled,
                 on: index == Int(s.value), allowed: s.disabled ? [.reveal] : [.press, .reveal])
        }
    }

    private func single(_ e: Element, _ rich: LoomParsedSpans?) -> String? {
        guard e.style.onTap == nil, let rich else { return nil }
        let runs = rich.rich.runs.filter { $0.link != nil }
        guard runs.count == 1, let run = runs.first else { return nil }
        let text = rich.string as NSString
        guard run.location >= 0, run.location + run.length <= text.length else { return nil }
        let part = text.substring(with: NSRange(location: run.location, length: run.length)).trimmingCharacters(in: .whitespacesAndNewlines)
        return part == text.trimmingCharacters(in: .whitespacesAndNewlines) ? run.link : nil
    }

    private func links(_ e: Element) -> [Node] {
        let pose = place(e)
        return type.links(e).enumerated().map { index, link in
            Node(element: e, screen: screen, part: UInt32(index + 1), role: .link, frame: pose.bounds(link.frame), label: link.text,
                 enabled: !e.style.disabled, allowed: e.style.disabled ? [.reveal] : [.press, .reveal], link: link.target)
        }
    }

    private func prefix(_ nodes: inout [Node]) {
        let named = nodes.indices.filter { ![.text, .link, .group].contains(nodes[$0].role) && nodes[$0].part == 0 && !nodes[$0].label.isEmpty }
        let counts = Dictionary(named.map { (nodes[$0].label, 1) }, uniquingKeysWith: +)
        for i in named where i > 0 && counts[nodes[i].label, default: 0] > 1 && nodes[i - 1].role == .text {
            nodes[i].label = "\(nodes[i - 1].label), \(nodes[i].label)"
        }
    }
}

extension Screen {
    func describe() {
        guard loom_access_active() else { return }
        let nodes = accessNodes()
        described = Dictionary(nodes.map { (Described(id: $0.id, part: $0.part), $0) }, uniquingKeysWith: { first, _ in first })
        for node in nodes { node.send() }
    }

    func perform(_ id: UInt64, part: UInt32, action: UInt32, value: Double, text: String) {
        guard let action = Access.Action(rawValue: action), let node = described[Described(id: id, part: part)], let owner = node.screen else { return }
        if action == .focus || action == .edit { release(except: owner) }
        owner.perform(node, action, value: value, text: text)
    }
}
