import Foundation
import LoomCore

public struct LoomElementSource {
    let source: NSString
    let tokens: [Token]
    let comments: [(Int, Int)]
    let file: FileAST
    let spans: [Int: Int]
    let nameOffsets: Set<Int>
    let valueOffsets: Set<Int>

    public init(_ source: String) throws {
        self.source = source as NSString
        var lexer = Lexer(source)
        tokens = try lexer.tokens()
        comments = lexer.comments
        var parser = Parser(tokens, recordsViewSpans: true)
        file = try parser.file()
        spans = parser.spans
        nameOffsets = Set(parser.nameOffsets)
        valueOffsets = Set(parser.valueOffsets)
    }

    struct Node {
        let name: String
        let range: Range<Int>
        let modifiers: [Modifier]
        let children: [ViewAST]
    }

    func node(_ id: String) throws -> Node {
        let found = nodes(id)
        guard found.count == 1 else { throw problem("Expected one literal id \(id), found \(found.count)") }
        return found[0]
    }

    func nodes(_ id: String) -> [Node] {
        var found = [Node]()
        func walk(_ views: [ViewAST]) {
            for view in views {
                switch view {
                case let .call(name, args, children, _, modifiers, location):
                    let ids = args.filter { $0.label == "id" } + modifiers.filter { $0.name == "id" }.flatMap(\.args)
                    if id == "@\(location.line):\(location.column)" || id == "@\(name)" || ids.contains(where: { if case let .expr(.literal(.string(value))) = $0.value { return value == id }; return false }),
                       let end = spans[location.offset] {
                        found.append(Node(name: name, range: location.offset..<end, modifiers: modifiers, children: children ?? []))
                    }
                    walk(children ?? [])
                    for modifier in modifiers { walk(modifier.views ?? []) }
                case let .conditional(_, yes, no): walk(yes); walk(no ?? [])
                case let .forEach(_, _, _, _, body, _, _), let .inlineFor(_, _, _, body, _): walk(body)
                case let .slot(_, _, body, _): walk(body ?? [])
                default: break
                }
            }
        }
        walk(file.roots)
        for component in file.components.values { walk(component.body) }
        return found
    }

    func namesAround(_ node: Node) -> [String] {
        var found = [String]()
        func walk(_ views: [ViewAST], _ outer: [String]) {
            var names = outer
            for view in views {
                switch view {
                case let .call(_, _, children, _, modifiers, location):
                    if location.offset == node.range.lowerBound { found = names }
                    walk(children ?? [], names)
                    for case let .slot(_, arguments, body?, _) in children ?? [] {
                        walk(body, names + arguments.compactMap { if case let .ident(name, _) = $0 { return name }; return nil })
                    }
                    for modifier in modifiers { walk(modifier.views ?? [], names) }
                case let .conditional(_, yes, no): walk(yes, names); walk(no ?? [], names)
                case let .forEach(item, index, _, _, body, _, _), let .inlineFor(item, index, _, body, _):
                    walk(body, names + [item, index].compactMap { $0 })
                case let .slot(_, _, body, _): walk(body ?? [], names)
                case let .local(name, _, _, _): names.append(name)
                case .content: break
                }
            }
        }
        walk(file.roots, [])
        for component in file.components.values { walk(component.body, component.params.map(\.0)) }
        return found
    }

    func problem(_ message: String) -> CompileError { CompileError(message: message, line: 1, column: 1) }

    func modifierRanges(_ node: Node) throws -> [Range<Int>] {
        let starts = try node.modifiers.map { modifier -> Int in
            guard let i = tokens.firstIndex(where: { $0.loc.offset == modifier.loc.offset }), i > 0,
                  tokens[i - 1].kind == .symbol(".") else { throw problem("Unknown modifier position") }
            return tokens[i - 1].loc.offset
        }
        return zip(starts, starts.dropFirst() + [node.range.upperBound]).map { $0..<$1 }
    }

    func range(_ node: Node, property: String?) throws -> Range<Int> {
        guard let property else { return node.range }
        let ranges = try modifierRanges(node)
        if property == "content" { return node.range.lowerBound..<(ranges.first?.lowerBound ?? node.range.upperBound) }
        let indices = node.modifiers.indices.filter { node.modifiers[$0].name == property }
        guard indices.count < 2 else { throw problem("Ambiguous .\(property)") }
        return indices.first.map { ranges[$0] } ?? node.range.upperBound..<node.range.upperBound
    }

    public func restoring(_ id: String, property: String?, from prior: String) throws -> String {
        let old = try LoomElementSource(prior)
        let a = try old.node(id), b = try node(id)
        guard a.name == b.name else { throw problem("Element kind changed") }
        let previous = try old.range(a, property: property)
        let current = try range(b, property: property)
        let before = a.modifiers.firstIndex { $0.name == property }, after = b.modifiers.firstIndex { $0.name == property }
        if after == nil, let before { return try insertingModifier(at: before, of: a, from: old, into: b) }
        let result: String
        if let after {
            result = try replacingModifier(at: after, of: b, with: before.map { try old.modifierTexts(a, indentedBy: indent(b))[$0] } ?? "")
        } else {
            result = source.replacingCharacters(in: NSRange(current), with: old.reindent(a, range: previous, to: indent(b)))
        }
        guard result != source as String else { throw problem("Nothing to restore") }
        return result
    }
}
