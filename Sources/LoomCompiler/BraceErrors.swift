import LoomCore

extension Parser {
    private struct OpenBrace {
        let loc: Location
        let indent: Int
    }

    private func readBraces() -> (open: [OpenBrace], unclosed: Location?, surplus: Location?, indent: Int) {
        var open: [OpenBrace] = []
        var unclosed: Location?
        var surplus: Location?
        var line = 0
        var indent = 0
        for token in tokens[...p] {
            let startsLine = token.loc.line != line
            if startsLine { (line, indent) = (token.loc.line, token.loc.column) }
            if token.kind == .symbol("{") {
                open.append(OpenBrace(loc: token.loc, indent: indent))
            } else if token.kind == .symbol("}"), let brace = open.popLast(), startsLine {
                if indent < brace.indent, unclosed == nil { unclosed = brace.loc }
                if indent > brace.indent, surplus == nil { surplus = token.loc }
            }
        }
        return (open, unclosed, surplus, indent)
    }

    private var declarationKeyword: String? {
        guard p + 1 < tokens.count, case .ident = tokens[p + 1].kind, case let .ident(keyword) = tok.kind else { return nil }
        let follows: [String]
        switch keyword {
        case "state", "meta": follows = ["=", ":"]
        case "func": follows = ["(", "<"]
        case "component", "on": follows = ["(", "{"]
        case "type", "enum": follows = ["{"]
        default: return nil
        }
        return follows.contains { isSymbol($0, at: 2) } ? keyword : nil
    }

    mutating func unclosedBrace() -> CompileError {
        let braces = readBraces()
        let brace = braces.unclosed ?? braces.open.last?.loc ?? loc
        foundUnclosedBrace = true
        return CompileError(message: "expected '}': this { is never closed", line: brace.line, column: brace.column)
    }

    func surplusBrace() -> CompileError {
        let brace = readBraces().surplus ?? loc
        return CompileError(message: "unexpected '}': every { is already closed", line: brace.line, column: brace.column)
    }

    mutating func checkBlockContinues() throws {
        guard tok.kind != .eof else { throw unclosedBrace() }
        guard let keyword = declarationKeyword else { return }
        let braces = readBraces()
        guard braces.indent == loc.column, let block = braces.open.last, braces.indent <= block.indent else {
            throw error("\(keyword) belongs at the top level of the document, outside views, components and actions")
        }
        throw unclosedBrace()
    }
}
