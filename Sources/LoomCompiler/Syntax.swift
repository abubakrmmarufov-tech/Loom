import LoomCore

public struct CompileError: Error, CustomStringConvertible {
    public let message: String
    public let line: Int
    public let column: Int
    public var file: String? = nil
    public var strict = false
    var isLocated = false
    package internal(set) var isViewlessModule = false
    public var description: String { "\(line):\(column): \(message)" }
}

struct Location { var line: Int; var column: Int; var offset: Int = 0 }

enum TokenKind: Equatable {
    case ident(String)
    case number(Double, isInt: Bool)
    case string(String)
    case symbol(String)
    case eof
}

struct Token {
    var kind: TokenKind
    var loc: Location
    var end: Int = 0
    var contentLine: Int = 0
    var interpolations: [Location] = []
    var integerMagnitude: UInt? = nil
}

struct Lexer {
    struct RestartPoint {
        let offset: Int
        let line: Int
        let tokenIndex: Int
    }

    private struct Characters: RandomAccessCollection {
        private static let table = (UInt8(0)...127).map { Character(Unicode.Scalar($0)) }
        let codes: [UInt8]
        private let characters: [Character]
        let startIndex = 0
        let endIndex: Int

        init(_ source: some StringProtocol) {
            var extraBytes = 0
            for byte in source.utf8 where byte >= 128 || byte == UInt8(ascii: "\r") {
                extraBytes += 1
                if extraBytes > 128 { break }
            }
            if extraBytes == 0 {
                codes = Array(source.utf8)
                characters = Self.table
                endIndex = codes.count
            } else if extraBytes <= 128, source.utf8.count >= 512, let compact = Self.compact(source) {
                codes = compact.codes
                characters = compact.table
                endIndex = codes.count
            } else {
                codes = []
                var expanded: [Character] = []
                for character in source {
                    if let pieces = Self.delimiterPieces(character) {
                        expanded.append(contentsOf: pieces)
                    } else {
                        expanded.append(character)
                    }
                }
                characters = expanded
                endIndex = expanded.count
            }
        }

        private static func compact(_ source: some StringProtocol) -> (codes: [UInt8], table: [Character])? {
            var codes = Array(source.utf8)
            var table = Self.table
            func special(_ byte: UInt8) -> Bool { byte >= 128 || byte == UInt8(ascii: "\r") }
            guard let first = codes.firstIndex(where: special), let last = codes.lastIndex(where: special) else { return (codes, table) }
            var input = Swift.max(0, first - 1)
            var boundary = source.startIndex
            var boundaryOffset = 0
            var output = input
            while input <= last {
                let byte = codes[input]
                if !special(byte) && (input + 1 == codes.count || codes[input + 1] < 128) {
                    codes[output] = byte
                    input += 1
                } else {
                    boundary = source.utf8.index(boundary, offsetBy: input - boundaryOffset)
                    boundaryOffset = input
                    let character = source[boundary]
                    let length = character.utf8.count
                    if length == 1 {
                        codes[output] = byte
                    } else if let pieces = delimiterPieces(character) {
                        guard output + pieces.count <= input + length else { return nil }
                        for (offset, piece) in pieces.enumerated() {
                            if let ascii = piece.asciiValue {
                                codes[output + offset] = ascii
                            } else {
                                guard let code = UInt8(exactly: table.count) else { return nil }
                                codes[output + offset] = code
                                table.append(piece)
                            }
                        }
                        output += pieces.count - 1
                    } else {
                        guard let code = UInt8(exactly: table.count) else { return nil }
                        codes[output] = code
                        table.append(character)
                    }
                    input += length
                }
                output += 1
            }
            codes.removeSubrange(output..<input)
            return (codes, table)
        }

        static func delimiterPieces(_ character: Character) -> [Character]? {
            let scalars = character.unicodeScalars
            guard scalars.count > 1, let first = scalars.first, first == "\"" || first == ")" else { return nil }
            return [Character(first)] + Array(String(String.UnicodeScalarView(scalars.dropFirst())))
        }

        func byte(at index: Int) -> UInt8? {
            if codes.isEmpty { return characters[index].asciiValue }
            let code = codes[index]
            return code < 128 ? code : nil
        }

        subscript(index: Int) -> Character {
            characters[codes.isEmpty ? index : Int(codes[index])]
        }
    }

    private let chars: Characters
    var i = 0
    var line = 1
    var col = 1
    var u16 = 0
    var comments: [(Int, Int)] = []
    var produced: [Token] = []
    var warnings: [CompileError] = []
    private(set) var spanningStrings: [Location] = []
    private(set) var unclosedComment: Location?
    private(set) var restartPoints: [RestartPoint]?
    private var lastRestartOffset: Int?
    private let skipsInvalidCharacters: Bool

    init(_ source: some StringProtocol, offsetBase: Int = 0, line: Int = 1, recordRestartPoints: Bool = false, skipsInvalidCharacters: Bool = false) {
        chars = Characters(source)
        u16 = offsetBase
        self.line = line
        self.skipsInvalidCharacters = skipsInvalidCharacters
        restartPoints = recordRestartPoints ? [] : nil
        lastRestartOffset = offsetBase > 0 ? offsetBase : nil
    }

    private func symbol(_ byte: UInt8) -> String? {
        func follows(_ expected: Character, at offset: Int = 1) -> Bool {
            i + offset < chars.count && chars[i + offset] == expected
        }
        switch byte {
        case UInt8(ascii: "{"): return "{"
        case UInt8(ascii: "}"): return "}"
        case UInt8(ascii: "("): return "("
        case UInt8(ascii: ")"): return ")"
        case UInt8(ascii: "["): return "["
        case UInt8(ascii: "]"): return "]"
        case UInt8(ascii: ","): return ","
        case UInt8(ascii: ":"): return ":"
        case UInt8(ascii: "/"): return "/"
        case UInt8(ascii: "%"): return "%"
        case UInt8(ascii: "$"): return "$"
        case UInt8(ascii: "."): return follows(".") && follows(".", at: 2) ? "..." : "."
        case UInt8(ascii: "&"): return follows("&") ? "&&" : nil
        case UInt8(ascii: "|"): return follows("|") ? "||" : nil
        case UInt8(ascii: "="):
            if follows(">") { return "=>" }
            return follows("=") ? "==" : "="
        case UInt8(ascii: "!"): return follows("=") ? "!=" : "!"
        case UInt8(ascii: "<"): return follows("=") ? "<=" : "<"
        case UInt8(ascii: ">"): return follows("=") ? ">=" : ">"
        case UInt8(ascii: "+"): return follows("=") ? "+=" : "+"
        case UInt8(ascii: "-"):
            if follows(">") { return "->" }
            return follows("=") ? "-=" : "-"
        case UInt8(ascii: "*"): return follows("=") ? "*=" : "*"
        case UInt8(ascii: "?"):
            if follows(".") { return "?." }
            return follows("?") ? "??" : "?"
        default: return nil
        }
    }

    func isPercentEnd(_ from: Int) -> Bool {
        var j = from
        while j < chars.count {
            switch chars[j] {
            case ")", ",", "]", "}", ":", ";", "\n", "\r\n":
                return true
            case let c where c.isWhitespace:
                j += 1
            case "/" where j + 1 < chars.count:
                if chars[j + 1] == "/" { return true }
                guard chars[j + 1] == "*" else { return false }
                j += 2
                while j + 1 < chars.count, chars[j] != "*" || chars[j + 1] != "/" { j += 1 }
                guard j + 1 < chars.count else { return false }
                j += 2
            default:
                return false
            }
        }
        return true
    }

    mutating func advance(allowRestart: Bool = false) {
        let newline: Bool
        if chars.codes.isEmpty || chars.codes[i] >= 128 {
            let c = chars[i]
            u16 += c.utf16.count
            newline = c == "\n" || c == "\r\n"
        } else {
            u16 += 1
            newline = chars.codes[i] == UInt8(ascii: "\n")
        }
        if newline {
            line += 1
            col = 1
            if allowRestart, restartPoints != nil, lastRestartOffset.map({ u16 - $0 >= 256 }) != false {
                restartPoints?.append(RestartPoint(offset: u16, line: line, tokenIndex: produced.count))
                lastRestartOffset = u16
            }
        } else {
            col += 1
        }
        i += 1
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    }

    private func isNumber(at index: Int) -> Bool {
        chars.byte(at: index).map(Lexer.isDigit) ?? chars[index].isNumber
    }

    private static func isIdentifierStart(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "@")...UInt8(ascii: "Z"), UInt8(ascii: "_"), UInt8(ascii: "a")...UInt8(ascii: "z"): return true
        default: return false
        }
    }

    static func isIdentifierPart(_ character: Character) -> Bool {
        guard let byte = character.asciiValue else { return character.isLetter || character.isNumber }
        return isIdentifierPart(byte)
    }

    private static func isIdentifierPart(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "@")...UInt8(ascii: "Z"), UInt8(ascii: "_"), UInt8(ascii: "a")...UInt8(ascii: "z"): return true
        default: return false
        }
    }

    private enum InterpolationRegion {
        case expression(Int)
        case quotedString
        case rawString
        case lineComment
        case blockComment
    }

    private var atRawQuote: Bool {
        i + 2 < chars.count && chars[i] == "\"" && chars[i + 1] == "\"" && chars[i + 2] == "\""
    }

    private mutating func scanInterpolation() -> Bool {
        var regions: [InterpolationRegion] = [.expression(1)]
        while i < chars.count, let region = regions.last {
            let character = chars[i]
            let next = i + 1 < chars.count ? chars[i + 1] : nil
            switch region {
            case let .expression(depth):
                switch character {
                case "(": regions[regions.count - 1] = .expression(depth + 1)
                case ")" where depth > 1: regions[regions.count - 1] = .expression(depth - 1)
                case ")":
                    regions.removeLast()
                    if regions.isEmpty { return true }
                case "\"" where atRawQuote:
                    regions.append(.rawString)
                    advance(); advance()
                case "\"": regions.append(.quotedString)
                case "/" where next == "/":
                    regions.append(.lineComment)
                    advance()
                case "/" where next == "*":
                    regions.append(.blockComment)
                    advance()
                default: break
                }
            case .quotedString:
                if character == "\\", let next {
                    if next == "(" { regions.append(.expression(1)) }
                    advance()
                } else if character == "\"" {
                    regions.removeLast()
                }
            case .rawString:
                if atRawQuote {
                    regions.removeLast()
                    advance(); advance()
                }
            case .lineComment:
                if character == "\n" || character == "\r\n" { regions.removeLast() }
            case .blockComment:
                if character == "*", next == "/" {
                    regions.removeLast()
                    advance()
                }
            }
            advance()
        }
        return false
    }

    private mutating func shortInteger() -> UInt? {
        var end = i
        var value: UInt = 0
        while end < chars.codes.count {
            let byte = chars.codes[end]
            guard Self.isDigit(byte) else {
                if byte >= 128 || byte == UInt8(ascii: ".") || byte == UInt8(ascii: "_") || byte == UInt8(ascii: "%") { return nil }
                break
            }
            let (times, multiplyOverflow) = value.multipliedReportingOverflow(by: 10)
            let (sum, addOverflow) = times.addingReportingOverflow(UInt(byte - UInt8(ascii: "0")))
            guard !multiplyOverflow, !addOverflow else { return nil }
            value = sum
            end += 1
        }
        guard end > i else { return nil }
        col += end - i
        u16 += end - i
        i = end
        return value
    }

    private mutating func identifier() -> String {
        let start = i
        var s = ""
        while i < chars.codes.count && Lexer.isIdentifierPart(chars.codes[i]) { i += 1 }
        if i > start {
            s = String(decoding: chars.codes[start..<i], as: UTF8.self)
        }
        if i == start || (i < chars.codes.count && chars.codes[i] >= 128) {
            while i < chars.count && Lexer.isIdentifierPart(chars[i]) {
                s.append(chars[i])
                i += 1
            }
            u16 += s.utf16.count
        } else {
            u16 += i - start
        }
        col += i - start
        return s
    }

    private mutating func appendPlainText(to text: inout String) {
        let start = i
        while i < chars.codes.count {
            let byte = chars.codes[i]
            if byte >= 128 || byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "\\") || byte == UInt8(ascii: "\n") { break }
            i += 1
        }
        if i > start {
            text.append(String(decoding: chars.codes[start..<i], as: UTF8.self))
            u16 += i - start
            col += i - start
        }
    }

    mutating func tokens() throws -> [Token] {
        produced = []
        produced.reserveCapacity(chars.count / 3 + 1)
        while true {
            let byte = skipTrivia()
            let loc = Location(line: line, column: col, offset: u16)
            guard i < chars.count else {
                produced.append(Token(kind: .eof, loc: loc, end: u16))
                return produced
            }
            if byte.map(Lexer.isIdentifierStart) ?? chars[i].isLetter {
                let s = identifier()
                produced.append(Token(kind: .ident(s), loc: loc, end: u16))
            } else if byte.map(Lexer.isDigit) ?? chars[i].isNumber {
                if let value = shortInteger() {
                    produced.append(Token(kind: .number(Double(value), isInt: true), loc: loc, end: u16, integerMagnitude: value))
                    continue
                }
                var s = ""
                var isInt = true
                while i < chars.count, isNumber(at: i) || chars[i] == "_" || (chars[i] == "." && isInt && i + 1 < chars.count && isNumber(at: i + 1)) {
                    if chars[i] == "." { isInt = false }
                    if chars[i] != "_" { s.append(chars[i]) }
                    advance()
                }
                guard let v = Double(s) else {
                    if skipsInvalidCharacters { continue }
                    throw CompileError(message: "bad number \(s)", line: loc.line, column: loc.column)
                }
                if i < chars.count, chars[i] == "%", isPercentEnd(i + 1) {
                    advance()
                    produced.append(Token(kind: .string(s + "%"), loc: loc, end: u16))
                    continue
                }
                produced.append(Token(kind: .number(v, isInt: isInt), loc: loc, end: u16, integerMagnitude: isInt ? UInt(s) : nil))
            } else if byte == UInt8(ascii: "\""), atRawQuote {
                advance(); advance(); advance()
                if i < chars.count, chars[i] == "\n" || chars[i] == "\r\n" { advance() }
                let contentLine = line
                var s = ""
                while true {
                    guard i < chars.count else { throw CompileError(message: "unterminated \"\"\" string", line: loc.line, column: loc.column) }
                    if atRawQuote {
                        advance(); advance(); advance()
                        break
                    }
                    s.append(chars[i] == "\u{1}" || chars[i] == "\u{2}" ? " " : chars[i])
                    advance()
                }
                produced.append(Token(kind: .string(s), loc: loc, end: u16, contentLine: contentLine))
            } else if byte == UInt8(ascii: "\"") {
                advance()
                var s = ""
                var interpolations: [Location] = []
                while true {
                    appendPlainText(to: &s)
                    guard i < chars.count else { throw CompileError(message: "unterminated string", line: loc.line, column: loc.column) }
                    let ch = chars[i]
                    if ch == "\"" { advance(); break }
                    if ch == "\\" && i + 1 < chars.count {
                        let n = chars[i + 1]
                        let escapeLine = line, escapeColumn = col
                        advance(); advance()
                        switch n {
                        case "n": s.append("\n")
                        case "t": s.append("\t")
                        case "(":
                            interpolations.append(Location(line: line, column: col, offset: u16))
                            let start = i
                            guard scanInterpolation() else { throw CompileError(message: "unterminated string", line: loc.line, column: loc.column) }
                            s.append("\u{1}")
                            for index in start..<i { s.append(chars[index]) }
                            s.append("\u{2}")
                            advance()
                        default:
                            if n.isASCII, n.isLetter || n.isNumber {
                                let code = n.unicodeScalars.first?.value ?? 0
                                warnings.append(CompileError(message: "\\\(n) is not a string escape: the backslash is dropped and the text keeps \"\(n)\". For a regular expression write \\\\\(n); for a character by its code use fromCodepoints([\(code)])", line: escapeLine, column: escapeColumn))
                            }
                            s.append(n)
                        }
                        continue
                    }
                    s.append(ch)
                    advance()
                    if ch == "\n" || ch == "\r\n", spanningStrings.last?.offset != loc.offset { spanningStrings.append(loc) }
                }
                produced.append(Token(kind: .string(s), loc: loc, end: u16, interpolations: interpolations))
            } else {
                guard let byte, let match = symbol(byte) else {
                    if skipsInvalidCharacters {
                        advance()
                        continue
                    }
                    throw CompileError(message: "unexpected character '\(chars[i])'", line: loc.line, column: loc.column)
                }
                let length = match.utf8.count
                i += length
                col += length
                u16 += length
                produced.append(Token(kind: .symbol(match), loc: loc, end: u16))
            }
        }
    }

    mutating func skipTrivia() -> UInt8? {
        while i < chars.count {
            if let byte = chars.byte(at: i) {
                switch byte {
                case UInt8(ascii: " "):
                    let start = i
                    if chars.codes.isEmpty {
                        repeat { i += 1 } while i < chars.count && chars[i] == " "
                    } else {
                        repeat { i += 1 } while i < chars.codes.count && chars.codes[i] == UInt8(ascii: " ")
                    }
                    col += i - start
                    u16 += i - start
                    continue
                case 9...13, UInt8(ascii: ";"):
                    advance(allowRestart: true)
                    continue
                case UInt8(ascii: "/"): break
                default: return byte
                }
            } else {
                let character = chars[i]
                guard character.isWhitespace || character == ";" else { return nil }
                advance(allowRestart: true)
                continue
            }
            guard i + 1 < chars.count else { return UInt8(ascii: "/") }
            if chars[i + 1] == "/" {
                let start = u16
                while i < chars.count && chars[i] != "\n" && chars[i] != "\r\n" { advance() }
                comments.append((start, u16))
                continue
            }
            if chars[i + 1] == "*" {
                let start = u16
                let opening = Location(line: line, column: col, offset: u16)
                advance(); advance()
                while i + 1 < chars.count && !(chars[i] == "*" && chars[i + 1] == "/") { advance() }
                if i + 1 < chars.count {
                    advance(); advance()
                } else {
                    if i < chars.count { advance() }
                    restartPoints = nil
                    unclosedComment = opening
                }
                comments.append((start, u16))
                continue
            }
            return UInt8(ascii: "/")
        }
        return nil
    }
}

indirect enum ExprAST {
    case literal(Value)
    case ident(String, Location)
    case binding(String, Location)
    case enumCase(String, Location)
    case interpolation([ExprAST])
    case list([ExprAST])
    case record([(String, ExprAST)])
    case unary(UnaryOp, ExprAST)
    case binary(BinaryOp, ExprAST, ExprAST)
    case ternary(ExprAST, ExprAST, ExprAST)
    case field(ExprAST, String, Location? = nil)
    case index(ExprAST, ExprAST)
    case call(String, [ExprAST], Location)
    case lambda([String], ExprAST, Location)
    case awaitCall(name: String, args: [ExprAST], timeout: ExprAST?, loc: Location)
}

indirect enum StmtAST {
    case assign(String, ExprAST, Location)
    case compound(String, BinaryOp, ExprAST, Location)
    case toggle(String, Location)
    case append(String, ExprAST, Location)
    case remove(String, ExprAST, Location)
    case setField(String, ExprAST?, String, ExprAST, Location)
    case setIndex(String, ExprAST, ExprAST, Location)
    case emit(String, [ExprAST])
    case animate(Double, [StmtAST])
    case timer(LoomTimerKind, ExprAST?, ExprAST, TimerBinding, [StmtAST], Location)
    case cancelTimer(String, Location)
    case ifElse(ExprAST, [StmtAST], [StmtAST])
    case host(String, [ExprAST], Location)
    case local(String, ExprAST, mutable: Bool, Location, LoomType? = nil)
    case awaitStmt(name: String, args: [ExprAST], timeout: ExprAST?, loc: Location)
    case forEach(item: String, index: String?, items: ExprAST, body: [StmtAST], loc: Location)
    case tryCatch(body: [StmtAST], error: String?, catchBody: [StmtAST], loc: Location)
    case callAction(name: String, args: [ExprAST], loc: Location)
    case returnStmt(ExprAST?, Location)
}

enum ArgValue {
    case expr(ExprAST)
    case action([StmtAST])
}

struct Arg {
    var label: String?
    var value: ArgValue
    var loc: Location? = nil

    var isUnlabelledValue: Bool {
        guard label == nil, case let .expr(value) = value else { return false }
        if case .binding = value { return false }
        return true
    }
}

struct Modifier {
    var name: String
    var args: [Arg]
    var loc: Location
    var views: [ViewAST]? = nil
}

indirect enum ViewAST {
    case call(name: String, args: [Arg], children: [ViewAST]?, trailingAction: [StmtAST]?, modifiers: [Modifier], loc: Location)
    case conditional(ExprAST, [ViewAST], [ViewAST]?)
    case forEach(item: String, index: String?, items: ExprAST, key: ExprAST?, body: [ViewAST], modifiers: [Modifier], loc: Location)
    case inlineFor(item: String, index: String?, items: ExprAST, body: [ViewAST], loc: Location)
    case local(String, ExprAST, Location, LoomType? = nil)
    case content
    case slot(String, [ExprAST], [ViewAST]?, Location)
}

struct ComponentAST {
    var name: String
    var params: [(String, ExprAST?)]
    var body: [ViewAST]
    var paramTypes: [String: LoomType] = [:]
    var loc: Location
}

struct ActionFuncAST {
    var name: String
    var params: [String]
    var body: [StmtAST]
    var isAsync: Bool
    var loc: Location
}

struct PureBinding {
    var name: String
    var type: LoomType?
    var value: ExprAST
    var loc: Location
}

typealias PureFunction = (name: String, params: [String], body: ExprAST, loc: Location)

struct FileAST {
    var spans: [Int: Int] = [:]
    var imports: Set<String> = []
    var moduleImports: [ModuleImport] = []
    var constantNames: Set<String> = []
    var types: [String: TypeDeclaration] = [:]
    var stateTypes: [String: LoomType] = [:]
    var functionTypes: [String: FunctionTypes] = [:]
    var funcBindings: [String: [PureBinding]] = [:]
    var handlers: [(name: String, params: [String], body: [StmtAST], exclusive: Bool, loc: Location)] = []
    var sources: [(slot: String, call: String, args: [ExprAST], loc: Location)] = []
    var meta: [(key: String, value: ExprAST, loc: Location)] = []
    var requirements: [(name: String, loc: Location)] = []
    var shaders: [(name: String, source: String, loc: Location)] = []
    var title = ""
    var state: [(String, ExprAST, Location)] = []
    var components: [String: ComponentAST] = [:]
    var functions: [PureFunction] = []
    var actionFunctions: [String: ActionFuncAST] = [:]
    var actionReadings: [String: ActionFuncAST] = [:]
    var voxels: [(name: String, args: [Arg], loc: Location)] = []
    var gameAssets: [(keyword: String, name: String, args: [Arg], loc: Location)] = []
    var roots: [ViewAST] = []
}

extension CompileError {
    public func excerpt(in source: String, width: Int = 96) -> String? {
        CompileError.excerpt(source, line: line, column: column, width: width)
    }

    public static func excerpt(_ source: String, line: Int, column: Int, width: Int = 96) -> String? {
        guard line > 0, column > 0, width >= 16 else { return nil }
        var current = 1
        var text: [Character] = []
        for character in source {
            if character == "\n" || character == "\r\n" {
                if current == line { break }
                current += 1
                continue
            }
            if current == line { text.append(character == "\t" || character == "\r" ? " " : character) }
            if current > line { break }
        }
        guard current == line else { return nil }
        let caret = min(column - 1, text.count)
        var start = 0
        var end = text.count
        if text.count > width {
            start = max(0, caret - width / 2)
            end = min(text.count, start + width)
            start = max(0, end - width)
        }
        let lead = start > 0 ? "…" : ""
        let tail = end < text.count ? "…" : ""
        let number = String(line)
        let gutter = String(repeating: " ", count: number.count)
        let shown = lead + String(text[start..<end]) + tail
        let pad = String(repeating: " ", count: caret - start + lead.count)
        return "\(number) | \(shown)\n\(gutter) | \(pad)^"
    }
}
