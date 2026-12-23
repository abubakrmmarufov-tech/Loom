import Foundation
import LoomCore

extension LoomElementSource {
    public static func edit(_ source: String, _ operation: [String: String]) throws -> String {
        let tree = try LoomElementSource(source)
        let result = try tree.edit(operation)
        guard result != source, result.utf8.count <= 2 << 20 else { throw tree.problem("No change or result too large") }
        _ = try LoomElementSource(result)
        return result
    }

    private func text(_ range: Range<Int>) -> String { source.substring(with: NSRange(range)) }

    private var lineEnding: String {
        (source as String).first { $0 == "\n" || $0 == "\r\n" }.map(String.init) ?? "\n"
    }

    private func indent(_ position: Int) -> String {
        let start = source.lineRange(for: NSRange(location: position, length: 0)).location
        return String(text(start..<position).prefix { $0 == " " || $0 == "\t" })
    }

    func indent(_ node: Node) -> String { indent(node.range.lowerBound) }

    func reindent(_ node: Node, range: Range<Int>? = nil, to prefix: String) -> String {
        let original = indent(node), range = range ?? node.range
        guard prefix != original else { return text(range) }
        let strings = tokens.filter {
            guard case .string = $0.kind else { return false }
            return range.contains($0.loc.offset)
        }
        var offset = range.lowerBound
        return text(range).unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map(String.init).enumerated().map { i, line in
            let start = offset
            offset += line.utf16.count + 1
            if i == 0 || line.isEmpty || line == "\r" || strings.contains(where: { $0.loc.offset < start && start < $0.end }) { return line }
            return prefix + (line.hasPrefix(original) ? String(line.dropFirst(original.count)) : line)
        }.joined(separator: "\n")
    }

    private func modifierBounds(_ node: Node) throws -> [Int] {
        let dots = try modifierRanges(node).map(\.lowerBound)
        func lineEnd(_ start: Int) -> Int {
            var position = start
            while let comment = comments.first(where: { $0.0 >= position }), text(position..<comment.0).allSatisfy({ $0 == " " || $0 == "\t" }) { position = comment.1 }
            return position
        }
        let bounds = dots.map { dot in lineEnd(tokens.last { $0.end <= dot }?.end ?? dot) }
        guard let last = bounds.last, let dot = dots.last else { return [node.range.upperBound] }
        let isOnItsOwnLine = text(last..<dot).contains(where: \.isNewline)
        return bounds + [isOnItsOwnLine ? lineEnd(node.range.upperBound) : node.range.upperBound]
    }

    func modifierTexts(_ node: Node, indentedBy prefix: String) throws -> [String] {
        let bounds = try modifierBounds(node)
        return zip(bounds, bounds.dropFirst()).map { reindent(node, range: $0..<$1, to: prefix) }
    }

    func replacingModifier(at index: Int, of target: Node, with item: String) throws -> String {
        var modifiers = try modifierTexts(target, indentedBy: indent(target))
        modifiers[index] = item
        return try joining(modifiers, of: target, bounds: modifierBounds(target))
    }

    private func joining(_ modifiers: [String], of target: Node, bounds: [Int]) throws -> String {
        let range = target.range, padding = indent(range.lowerBound)
        let head = range.lowerBound..<(bounds.first ?? range.upperBound), tail = bounds.last ?? range.upperBound
        let view = modifiers.reduce(text(head)) { separating($0, from: $1, indent: padding + "    ") + $1 }
        let line = source.lineRange(for: NSRange(location: tail, length: 0))
        let closed = separating(view, from: text(tail..<(line.location + line.length)), indent: padding)
        let result = try replace([(range.lowerBound..<tail, closed)])
        let end = LoomSyntax.lexed(view).tokens.last { $0.kind != .eof }?.end ?? 0
        guard try LoomElementSource(result).spans[range.lowerBound] == range.lowerBound + end else { throw problem("Expected a modifier") }
        return result
    }

    func insertingModifier(at index: Int, of prior: Node, from old: LoomElementSource, into target: Node) throws -> String {
        var following = Dictionary(grouping: prior.modifiers.dropFirst(index + 1), by: \.name).mapValues(\.count)
        var position = target.modifiers.count
        for i in target.modifiers.indices.reversed() {
            let name = target.modifiers[i].name
            guard let count = following[name], count > 0 else { continue }
            following[name] = count - 1
            position = i
        }
        let item = try old.modifierTexts(prior, indentedBy: indent(target))[index]
        let point = try modifierBounds(target)[position]
        let prefix = target.range.lowerBound..<point
        let line = source.lineRange(for: NSRange(location: point, length: 0))
        let padding = indent(prefix.lowerBound)
        let view = separating(text(prefix), from: item, indent: padding + "    ") + item
        let next = text(point..<(line.location + line.length))
        let closed = separating(view, from: next, indent: position < target.modifiers.count ? padding + "    " : padding)
        return try replace([(prefix, closed)])
    }

    private func separating(_ code: String, from next: String, indent: String) -> String {
        guard let comment = LoomSyntax.lexed(code).comments.last, comment.1 == code.utf16.count,
              (code as NSString).substring(with: NSRange(location: comment.0, length: 2)) == "//",
              !next.prefix(while: { !$0.isNewline }).allSatisfy(\.isWhitespace) else { return code }
        return code + lineEnding + indent
    }

    private func replace(_ changes: [(Range<Int>, String)]) throws -> String {
        let result = NSMutableString(string: source as String)
        var bound = source.length
        for (range, replacement) in changes.sorted(by: { $0.0.lowerBound > $1.0.lowerBound }) {
            guard range.lowerBound >= 0, range.upperBound <= bound else { throw problem("Overlapping edits") }
            result.replaceCharacters(in: NSRange(range), with: replacement)
            bound = range.lowerBound
        }
        return result as String
    }

    private func identifier(_ name: String) throws -> String {
        var lexer = Lexer(name)
        let parts = try lexer.tokens()
        guard parts.count == 2, parts[0].kind == .ident(name) else { throw problem("Expected an identifier") }
        return name
    }

    private func edit(_ op: [String: String]) throws -> String {
        func field(_ key: String) throws -> String {
            guard let value = op[key], !value.isEmpty else { throw problem("Missing " + key) }
            return value
        }
        let action = try field("op")
        if action == "rename" { return try rename(identifier(field("from")), identifier(field("toName"))) }
        let element: String
        if action == "replace", let raw = op["offset"], let start = Int(raw) {
            guard let end = spans[start], let loc = tokens.first(where: { $0.loc.offset == start })?.loc,
                  text(start..<end) == op["old"] else { throw problem("Expected one complete view at this position") }
            element = "@\(loc.line):\(loc.column)"
        } else { element = try field("element") }
        if action == "restore" { return try restoring(element, property: op["property"], from: field("prior")) }
        let target = try node(element)
        let padding = indent(target.range.lowerBound)
        let range = target.range
        switch action {
        case "set", "remove":
            return try parameter(target, label: field("parameter"), value: action == "set" ? field("value") : nil, modifier: op["modifier"])
        case "addModifier", "removeModifier", "reorderModifier":
            let bounds = try action == "addModifier" ? modifierRanges(target).map(\.lowerBound) + [range.upperBound] : modifierBounds(target)
            var modifiers = zip(bounds, bounds.dropFirst()).map { text($0..<$1) }
            let item: String
            if action == "addModifier" {
                let value = try field("value")
                item = value.hasPrefix(".") ? value : "." + value
            } else {
                let name = try field("modifier")
                let indices = target.modifiers.indices.filter { target.modifiers[$0].name == name }
                guard indices.count == 1, let index = indices.first else { throw problem("Expected a unique modifier " + name) }
                item = modifiers.remove(at: index)
            }
            if action != "removeModifier" {
                let index = try op["index"].map { raw -> Int in
                    guard let index = Int(raw), (0...modifiers.count).contains(index) else { throw problem("Invalid modifier index") }
                    return index
                } ?? modifiers.count
                modifiers.insert(item, at: index)
            }
            return try joining(modifiers, of: target, bounds: bounds)
        case "replace":
            let value = try field("value")
            let fragment = try LoomElementSource(value)
            guard fragment.file.roots.count == 1, fragment.spans[0] == value.utf16.count else { throw problem("Expected a single view call") }
            return try replace([(range, value)])
        case "wrap":
            let container = try field("container")
            let newline = lineEnding
            let replacement = container + " {" + newline + padding + "    " + reindent(target, to: padding + "    ") + newline + padding + "}"
            return try replace([(range, replacement)])
        case "unwrap":
            guard target.children.count == 1, case let .call(_, _, _, _, _, loc) = target.children[0], let end = spans[loc.offset],
                  let open = tokens.last(where: { $0.end <= loc.offset }), let close = tokens.first(where: { $0.loc.offset >= end }) else { throw problem("Unwrap needs exactly one child call") }
            let child = Node(name: "", range: loc.offset..<end, modifiers: [], children: [])
            let content = reindent(child, range: open.end..<close.loc.offset, to: padding).trimmingCharacters(in: .whitespacesAndNewlines)
            let line = source.lineRange(for: NSRange(location: range.upperBound, length: 0))
            return try replace([(range, separating(content, from: text(range.upperBound..<(line.location + line.length)), indent: padding))])
        case "move":
            let offset: Int, newIndent: String, insertion: String
            if let before = op["before"] {
                offset = try node(before).range.lowerBound
                newIndent = indent(offset)
                insertion = reindent(target, to: newIndent) + lineEnding + newIndent
            } else {
                let parent = try node(field("destination"))
                let body = try self.range(parent, property: "content")
                guard let last = tokens.last(where: { body.contains($0.loc.offset) }), last.kind == .symbol("}") else {
                    throw problem("Destination needs a child block")
                }
                offset = last.loc.offset
                let closing = indent(parent.range.lowerBound)
                newIndent = closing + "    "
                insertion = "    " + reindent(target, to: newIndent) + lineEnding + closing
            }
            guard !range.contains(offset) else { throw problem("Cannot move a node into itself") }
            let line = source.lineRange(for: NSRange(range))
            let whole = line.location..<(line.location + line.length)
            let remove = text(whole).trimmingCharacters(in: .whitespacesAndNewlines) == text(range) ? whole : range
            return try replace([(remove, ""), (offset..<offset, insertion)])
        case "extract":
            let name = try identifier(field("component"))
            guard file.components[name] == nil else { throw problem("Duplicate component") }
            guard nodes("@" + name).isEmpty else { throw problem("The document already uses a view named " + name) }
            let names = try namesRead(in: target)
            let header = "component " + name + "(" + names.joined(separator: ", ") + ") {"
            let component = [header, "    " + reindent(target, to: "    "), "}", "", ""].joined(separator: lineEnding)
            let hasContent = tokens.contains { range.contains($0.loc.offset) && $0.kind == .ident("content") && !nameOffsets.contains($0.loc.offset) }
            let call = name + "(" + names.map { $0 + ": " + $0 }.joined(separator: ", ") + ")" + (hasContent ? " { content }" : "")
            let result = try replace([(range, call)])
            guard let start = file.roots.compactMap({ item -> Int? in
                if case let .call(_, _, _, _, _, location) = item { return location.offset }
                return nil
            }).first, start <= range.lowerBound else { throw problem("Extract from a root call or its children") }
            return (result as NSString).replacingCharacters(in: NSRange(location: start, length: 0), with: component)
        default: throw problem("Unknown edit operation " + action)
        }
    }

    private func namesRead(in target: Node) throws -> [String] {
        let words = tokens.indices.filter { target.range.contains(tokens[$0].loc.offset) }
        return try namesAround(target).reduce(into: []) { names, name in
            let isRead = try words.contains {
                try nameOffsets.contains(tokens[$0].loc.offset) && refers(to: name, tokens, at: $0) || interpolation(tokens[$0], refersTo: name)
            }
            if isRead, !names.contains(name) { names.append(name) }
        }
    }

    private func parameter(_ target: Node, label: String, value: String?, modifier: String?) throws -> String {
        var start = target.range.lowerBound
        if let modifier {
            let matches = target.modifiers.filter { $0.name == modifier }
            guard matches.count == 1, let match = matches.first else { throw problem("Expected a unique modifier " + modifier) }
            start = match.loc.offset
        }
        let qualifier = modifier == nil && target.name.contains(".") ? 2 : 0
        guard let index = tokens.firstIndex(where: { $0.loc.offset == start }).map({ $0 + qualifier }), index + 1 < tokens.count else { throw problem("No call") }
        let positional = Int(label)
        let addition = try positional == nil ? identifier(label) + ": " + (value ?? "") : value ?? ""
        let open = index + 1
        let isAction = value.map { LoomSyntax.lexed($0).tokens.first?.kind == .symbol("{") } ?? false
        if tokens[open].kind != .symbol("(") {
            guard value != nil, positional == nil || positional == 0 else { throw problem("No arguments") }
            if isAction, positional == 0, modifier != nil, let block = actionBlock(at: open) { return try replace([(block, addition)]) }
            let point = tokens[index].end
            return try replace([(point..<point, "(" + addition + ")")])
        }
        var depth = 0, first = open + 1, arguments = [Range<Int>]()
        for i in tokens.indices.dropFirst(first) {
            let kind = tokens[i].kind
            if depth == 0 && (kind == .symbol(",") || kind == .symbol(")")) {
                if i > first { arguments.append(first..<i) }
                first = i + 1
                if kind == .symbol(",") { continue }
                for (position, span) in arguments.enumerated() {
                    let key = span.lowerBound
                    let named = span.count > 1 && tokens[key + 1].kind == .symbol(":")
                    guard positional == position || (named && tokens[key].kind == .ident(label)) else { continue }
                    let end = tokens[span.upperBound - 1].end
                    if let value {
                        let offset = tokens[key + (named ? 2 : 0)].loc.offset
                        return try replace([(offset..<end, value)])
                    }
                    if position + 1 < arguments.count {
                        return try replace([(tokens[key].loc.offset..<tokens[arguments[position + 1].lowerBound].loc.offset, "")])
                    }
                    let offset = position == 0 ? tokens[key].loc.offset : tokens[arguments[position - 1].upperBound - 1].end
                    return try replace([(offset..<tokens[i].loc.offset, "")])
                }
                guard value != nil, positional == nil || positional == arguments.count else { throw problem("Parameter is absent") }
                let hasTitle = arguments.contains { $0.count < 2 || tokens[$0.lowerBound + 1].kind != .symbol(":") }
                if isAction, positional != nil, modifier != nil || target.name == "Button" && hasTitle, let block = actionBlock(at: i + 1) {
                    return try replace([(block, addition)])
                }
                let point = arguments.last.map { tokens[$0.upperBound - 1].end } ?? tokens[open].end
                let divider = arguments.isEmpty ? "" : ", "
                return try replace([(point..<point, divider + addition)])
            }
            switch kind {
            case .symbol("("), .symbol("["), .symbol("{"): depth += 1
            case .symbol(")"), .symbol("]"), .symbol("}"): depth -= 1
            default: break
            }
        }
        throw problem("Unclosed argument list")
    }

    private func actionBlock(at brace: Int) -> Range<Int>? {
        guard tokens[brace].kind == .symbol("{") else { return nil }
        var depth = 0
        let end = tokens[brace...].first {
            if $0.kind == .symbol("{") { depth += 1 }
            if $0.kind == .symbol("}") { depth -= 1 }
            return depth == 0
        }
        return end.map { tokens[brace].loc.offset..<$0.end }
    }

    private func rename(_ old: String, _ new: String) throws -> String {
        let parameters = file.components.values.flatMap { $0.params.map { $0.0 } } + file.handlers.flatMap(\.params) + file.actionFunctions.values.flatMap(\.params)
        let isAnnotatedParameter = file.functionTypes.values.contains { $0.parameters[old] != nil }
        guard let declaration = file.state.first(where: { $0.0 == old })?.2.offset, file.components[old] == nil, !isAnnotatedParameter, !parameters.contains(old), !parameters.contains(new),
              !tokens.contains(where: { $0.kind == .ident(new) }) else { throw problem("Unknown state, shadowing or name conflict") }
        let declared = declaredNameOffsets()
        var changes = [(Range<Int>, String)]()
        var events = [Set<String>()]
        for (index, token) in tokens.enumerated() {
            if token.kind == .symbol("{") { events.append(events[events.count - 1].union(eventValues(at: index))) }
            if token.kind == .symbol("}") { events.removeLast() }
            if try interpolation(token, refersTo: old) { throw problem("Rename would leave an interpolation unresolved") }
            guard index > 0, index + 1 < tokens.count, nameOffsets.contains(token.loc.offset), !declared.contains(token.loc.offset), refers(to: old, tokens, at: index) else { continue }
            let passed = events[events.count - 1], isValue = valueOffsets.contains(token.loc.offset)
            if isValue, passed.contains(old) { continue }
            let isRead = isValue || ["+=", "-=", "*=", "["].contains { tokens[index + 1].kind == .symbol($0) }
            guard tokens[index + 1].kind != .symbol("=>"), tokens[index - 1].kind != .ident("let") || token.loc.offset == declaration,
                  !isRead || passed.isDisjoint(with: [old, new]) else { throw problem("Shadowed binding") }
            changes.append((token.loc.offset..<token.end, new))
        }
        return try replace(changes)
    }

    private func eventValues(at brace: Int) -> Set<String> {
        var head = brace - 1, depth = 0
        while head > 0, depth > 0 || tokens[head].kind == .symbol(")") || tokens[head].kind == .symbol("(") {
            if tokens[head].kind == .symbol(")") { depth += 1 } else if tokens[head].kind == .symbol("("), depth > 0 { depth -= 1 }
            head -= 1
        }
        guard head > 0, tokens[head - 1].kind == .symbol("."), case let .ident(event) = tokens[head].kind else { return [] }
        let watchesValue = event == "onChange" && head + 1 < brace && tokens[head + 2].kind == .ident("of")
        let scope = Codegen(file: file, includesSourceMap: false).actionScope(watchesValue ? .onChangeOf : Codegen.actionKey(event), Scope(parent: nil))
        return Set(scope.locals.keys).union(event == "onSwipeDrag" ? Codegen.swipeDragFields : [])
    }

    private func declaredNameOffsets() -> Set<Int> {
        var offsets = Set(file.handlers.map(\.loc.offset))
        offsets.formUnion(file.meta.map(\.loc.offset))
        let typeNames = Set(file.types.values.map(\.loc.offset))
        var isInsideType = false
        for (index, token) in tokens.enumerated().dropFirst() {
            if typeNames.contains(token.loc.offset) { isInsideType = true }
            if token.kind == .symbol("}") { isInsideType = false }
            let previous = tokens[index - 1].kind
            if isInsideType, previous == .symbol("{") || previous == .symbol(",") { offsets.insert(token.loc.offset) }
            if previous == .ident("slot") || previous == .ident("shader"), !nameOffsets.contains(tokens[index - 1].loc.offset) { offsets.insert(token.loc.offset) }
            if namesLibrary(at: index) { offsets.insert(token.loc.offset) }
        }
        return offsets
    }

    private func namesLibrary(at index: Int) -> Bool {
        guard case let .ident(name) = tokens[index].kind, file.imports.contains(name) else { return false }
        if tokens[index - 1].kind == .ident("import") { return true }
        var end = index
        while tokens[end + 1].kind == .symbol("."), case .ident = tokens[end + 2].kind { end += 2 }
        return end > index && tokens[end + 1].kind == .symbol("(")
    }

    private func refers(to name: String, _ tokens: [Token], at index: Int) -> Bool {
        guard tokens[index].kind == .ident(name), tokens[index + 1].kind != .symbol("(") else { return false }
        guard index > 0 else { return true }
        if tokens[index - 1].kind == .symbol(".") || tokens[index - 1].kind == .symbol("?.") || tokens[index - 1].kind == .ident("func") { return false }
        if tokens[index + 1].kind == .symbol(":"), case let .symbol(opening) = tokens[index - 1].kind, ["(", ",", "[", "{"].contains(opening) { return false }
        return true
    }

    private func interpolation(_ token: Token, refersTo name: String) throws -> Bool {
        guard !token.interpolations.isEmpty, case let .string(value) = token.kind else { return false }
        return try value.split(separator: "\u{1}", omittingEmptySubsequences: false).dropFirst().contains { part in
            var lexer = Lexer(part.prefix { $0 != "\u{2}" })
            let inner = try lexer.tokens()
            return try inner.indices.contains { try refers(to: name, inner, at: $0) || interpolation(inner[$0], refersTo: name) }
        }
    }
}
