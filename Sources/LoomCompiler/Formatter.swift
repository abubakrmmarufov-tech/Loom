import Foundation

public enum LoomFormatter {
    private static let wrappingSymbols: Set<String> = ["+", "-", "*", "/", "%", "==", "!=", "<", "<=", ">", ">=", "&&", "||", "??", "?", ":", "=", "+=", "-=", "*=", "=>", "->"]

    public static func format(_ source: String, indent: String = "    ") -> String {
        format(source, indent: indent, trackingLine: 1).text
    }

    package static func format(_ source: String, indent: String = "    ", trackingLine: Int) -> (text: String, line: Int) {
        let (tokens, comments) = LoomSyntax.lexed(source)
        var verbatim = comments.map { (range: $0.0..<$0.1, isComment: true) }
        for token in tokens {
            guard case .string = token.kind else { continue }
            verbatim.append((token.loc.offset..<token.end, false))
        }
        verbatim.sort { $0.range.lowerBound < $1.range.lowerBound }
        var verbatimIndex = 0
        var enteredIndex = -1
        var movedIndent = (from: "", to: "")
        var tokenIndex = 0
        var level = 0
        var statementLevel = 0
        var open: [(level: Int, isBlock: Bool)] = []
        func passTokens(until end: Int) {
            while tokenIndex < tokens.count, tokens[tokenIndex].loc.offset < end {
                switch tokens[tokenIndex].kind {
                case .symbol("{"):
                    if open.last?.isBlock != false { level = min(level, statementLevel) }
                    open.append((level, true))
                case .symbol("("), .symbol("["):
                    open.append((level, false))
                case .symbol("}"), .symbol(")"), .symbol("]"):
                    level = min(level, open.popLast()?.level ?? 0)
                default:
                    break
                }
                tokenIndex += 1
            }
        }

        var out: [(text: String, ending: String)] = []
        var location = 0
        let lines = source.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var blank = 0
        var outputLine = trackingLine
        for (index, line) in lines.enumerated() {
            if index + 1 == trackingLine { outputLine = out.count + 1 }
            let hasEnding = index < lines.count - 1
            let hasCRLF = hasEnding && line.hasSuffix("\r")
            let ending = hasEnding ? (hasCRLF ? "\r\n" : "\n") : ""
            let raw = hasCRLF ? String(line.dropLast()) : line
            let length = raw.utf16.count
            let lineEnd = location + length
            let nextLocation = lineEnd + ending.utf16.count
            while verbatimIndex < verbatim.count, verbatim[verbatimIndex].range.upperBound <= location {
                verbatimIndex += 1
            }
            if verbatimIndex < verbatim.count, location > verbatim[verbatimIndex].range.lowerBound {
                blank = 0
                if enteredIndex != verbatimIndex {
                    enteredIndex = verbatimIndex
                    let (range, isComment) = verbatim[verbatimIndex]
                    var position = location
                    let inside = lines[index...].prefix { line in
                        defer { position += line.utf16.count + 1 }
                        return position < range.upperBound
                    }
                    let movesAsAWhole = isComment && inside.allSatisfy { $0.hasPrefix(movedIndent.from) || $0.allSatisfy(\.isWhitespace) }
                    if !movesAsAWhole { movedIndent = ("", "") }
                }
                let moves = raw.hasPrefix(movedIndent.from) && !raw.allSatisfy(\.isWhitespace)
                out.append((moves ? movedIndent.to + raw.dropFirst(movedIndent.from.count) : raw, ending))
                passTokens(until: lineEnd)
                location = nextLocation
                continue
            }
            while verbatimIndex < verbatim.count, verbatim[verbatimIndex].range.upperBound <= lineEnd {
                verbatimIndex += 1
            }
            let opensVerbatim = verbatimIndex < verbatim.count && verbatim[verbatimIndex].range.lowerBound < lineEnd
            let trimmed = opensVerbatim ? String(raw.drop(while: \.isWhitespace)) : raw.trimmingCharacters(in: .whitespaces)
            level = open.last.map { $0.level + 1 } ?? 0
            statementLevel = level
            if tokenIndex < tokens.count {
                switch tokens[tokenIndex].kind {
                case .symbol("}"), .symbol(")"), .symbol("]"):
                    if tokens[tokenIndex].loc.offset < lineEnd { level = open.last?.level ?? 0 }
                case .symbol("."), .symbol("?."):
                    if tokenIndex > 0, endsExpression(tokens[tokenIndex - 1]) { level += 1 }
                    statementLevel = level
                default:
                    if open.last?.isBlock != false, continuesExpression(tokens, at: tokenIndex) { level += 1 }
                }
            }
            if trimmed.isEmpty {
                blank += 1
                if blank <= 1 { out.append(("", ending)) }
            } else {
                blank = 0
                let leading = String(repeating: indent, count: level)
                if opensVerbatim { movedIndent = (String(raw.prefix(while: \.isWhitespace)), leading) }
                out.append((leading + trimmed, ending))
            }
            passTokens(until: lineEnd)
            location = nextLocation
        }
        while out.last?.text == "" && out.count > 1 { out.removeLast() }
        guard let last = out.last else { return ("", 1) }
        let finalEnding = source.utf8.last == 10 ? last.ending : ""
        let text = out.dropLast().map { $0.text + $0.ending }.joined() + last.text + finalEnding
        return (text, outputLine)
    }

    private static func endsExpression(_ token: Token) -> Bool {
        switch token.kind {
        case .ident, .number, .string, .symbol(")"), .symbol("]"), .symbol("}"): return true
        default: return false
        }
    }

    private static func continuesExpression(_ tokens: [Token], at index: Int) -> Bool {
        guard index > 0 else { return false }
        let deciding = endsExpression(tokens[index - 1]) ? tokens[index] : tokens[index - 1]
        guard case let .symbol(symbol) = deciding.kind else { return false }
        return wrappingSymbols.contains(symbol)
    }
}
