import Foundation
import LoomCore

struct CompletionTokenSnapshot {
    let tokens: [Token]
    private let restartPoints: [Lexer.RestartPoint]

    static func scan(_ source: String, previousSource: String? = nil, previous: Self? = nil) -> Self {
        if let previousSource, let previous, !previous.restartPoints.isEmpty {
            var unchangedLength = 0
            for (old, new) in zip(previousSource.utf16, source.utf16) {
                guard old == new else { break }
                unchangedLength += 1
            }
            if let pointIndex = previous.restartPoints.lastIndex(where: { $0.offset <= unchangedLength }) {
                let point = previous.restartPoints[pointIndex]
                let utf16Index = source.utf16.index(source.utf16.startIndex, offsetBy: point.offset)
                if let index = String.Index(utf16Index, within: source) {
                    var lexer = Lexer(source[index...], offsetBase: point.offset, line: point.line, recordRestartPoints: true)
                    do {
                        let suffix = try lexer.tokens()
                        var tokens: [Token] = []
                        tokens.reserveCapacity(point.tokenIndex + suffix.count)
                        tokens.append(contentsOf: previous.tokens.prefix(point.tokenIndex))
                        tokens.append(contentsOf: suffix)
                        var points: [Lexer.RestartPoint] = []
                        if let suffixPoints = lexer.restartPoints {
                            points.reserveCapacity(pointIndex + 1 + suffixPoints.count)
                            points.append(contentsOf: previous.restartPoints.prefix(pointIndex + 1))
                            for suffixPoint in suffixPoints {
                                points.append(Lexer.RestartPoint(offset: suffixPoint.offset, line: suffixPoint.line, tokenIndex: point.tokenIndex + suffixPoint.tokenIndex))
                            }
                        }
                        return Self(tokens: tokens, restartPoints: points)
                    } catch {
                        return Self(tokens: LoomSyntax.lexerPartial(source), restartPoints: [])
                    }
                }
            }
        }

        var lexer = Lexer(source, recordRestartPoints: true)
        do {
            let tokens = try lexer.tokens()
            return Self(tokens: tokens, restartPoints: lexer.restartPoints ?? [])
        } catch {
            return Self(tokens: LoomSyntax.lexerPartial(source), restartPoints: [])
        }
    }
}

struct DocumentSymbols {
    enum CursorScope: Equatable {
        case topLevel
        case view
        case action
        case scene3D
        case textSpans
        case source
        case typeAnnotation
        case typeBody
    }

    struct StateInfo {
        let name: String
        let typeName: String?
        let sourceCall: String?
        let range: NSRange
    }

    struct FunctionInfo {
        let name: String
        let params: [LoomParameterDoc]
        let returnType: String?
        let isAsync: Bool
        let range: NSRange
    }

    struct ComponentInfo {
        let name: String
        let params: [LoomParameterDoc]
        let range: NSRange
    }

    struct HandlerInfo {
        let name: String
        let params: [String]
        let range: NSRange
    }

    struct LocalInfo {
        let name: String
        let typeName: String?
        let range: NSRange
        let scopeStart: Int
        var scopeEnd: Int
        var declaration: (tokenIndex: Int, isAction: Bool)? = nil
    }

    struct BraceFrame {
        let scope: CursorScope
        let startOffset: Int
        var endOffset: Int
    }

    let source: String
    let tokens: [Token]
    let importedLibraries: Set<String>
    let moduleAliases: [String: String]
    let unaliasedModules: [String]
    let states: [StateInfo]
    let functions: [FunctionInfo]
    let components: [ComponentInfo]
    let handlers: [HandlerInfo]
    let types: [String: (fields: [(String, String)], range: NSRange)]
    let enums: [String: (cases: [String], range: NSRange)]
    let locals: [LocalInfo]
    let frames: [BraceFrame]

    private static let actionModifiers = Set(Codegen.actionModifierNames).union(["onMove", "action"])

    static func scan(_ source: String, tokens cachedTokens: [Token]? = nil) -> DocumentSymbols {
        let tokens: [Token]
        if let cachedTokens {
            tokens = cachedTokens
        } else {
            var lexer = Lexer(source)
            tokens = (try? lexer.tokens()) ?? LoomSyntax.lexerPartial(source)
        }
        let ns = source as NSString
        var importedLibraries = Set<String>()
        var moduleAliases: [String: String] = [:]
        var unaliasedModules: [String] = []
        var states: [StateInfo] = []
        var functions: [FunctionInfo] = []
        var components: [ComponentInfo] = []
        var handlers: [HandlerInfo] = []
        var types: [String: (fields: [(String, String)], range: NSRange)] = [:]
        var enums: [String: (cases: [String], range: NSRange)] = [:]
        var locals: [LocalInfo] = []
        var completedFrames: [BraceFrame] = []
        var openFrames: [BraceFrame] = []

        func tokenRange(_ t: Token) -> NSRange {
            NSRange(location: t.loc.offset, length: max(1, t.end - t.loc.offset))
        }

        func readTypeString(from startIdx: Int) -> (String, Int) {
            var idx = startIdx
            guard idx < tokens.count else { return ("", idx) }
            let startOff = tokens[idx].loc.offset
            var bracketDepth = 0
            var endOff = startOff
            while idx < tokens.count {
                switch tokens[idx].kind {
                case .symbol("["):
                    bracketDepth += 1
                    endOff = tokens[idx].end
                    idx += 1
                case .symbol("]"):
                    bracketDepth = max(0, bracketDepth - 1)
                    endOff = tokens[idx].end
                    idx += 1
                case .symbol("?"):
                    endOff = tokens[idx].end
                    idx += 1
                case .symbol(":"):
                    if bracketDepth > 0 {
                        endOff = tokens[idx].end
                        idx += 1
                    } else {
                        return (LoomTokenScan.trimmedSlice(in: ns, start: startOff, end: endOff) ?? "", idx)
                    }
                case .ident:
                    endOff = tokens[idx].end
                    idx += 1
                    if idx + 1 < tokens.count, tokens[idx].kind == .symbol("."), case .ident = tokens[idx + 1].kind {
                        endOff = tokens[idx + 1].end
                        idx += 2
                    }
                    if bracketDepth == 0 {
                        if idx < tokens.count, tokens[idx].kind == .symbol("?") {
                            endOff = tokens[idx].end
                            idx += 1
                        }
                        return (LoomTokenScan.trimmedSlice(in: ns, start: startOff, end: endOff) ?? "", idx)
                    }
                default:
                    return (LoomTokenScan.trimmedSlice(in: ns, start: startOff, end: endOff) ?? "", idx)
                }
            }
            return (LoomTokenScan.trimmedSlice(in: ns, start: startOff, end: endOff) ?? "", idx)
        }

        var functionBodies = Set<Int>()

        func classifyBrace(at braceIndex: Int) -> (CursorScope, [(String, String?, NSRange)]) {
            let parentScope = openFrames.last?.scope ?? .topLevel
            if parentScope == .action || functionBodies.contains(braceIndex) { return (.action, []) }
            var j = braceIndex - 1
            if j >= 0, [.symbol("("), .symbol(","), .symbol(":")].contains(tokens[j].kind) {
                let spreadsRecord = braceIndex + 1 < tokens.count && tokens[braceIndex + 1].kind == .symbol("...")
                return (spreadsRecord ? parentScope : .action, [])
            }
            var pendingParams: [(String, String?, NSRange)] = []
            if j >= 0 && tokens[j].kind == .symbol(")") {
                var depth = 1
                let closeIdx = j
                j -= 1
                while j >= 0 && depth > 0 {
                    if tokens[j].kind == .symbol(")") { depth += 1 }
                    else if tokens[j].kind == .symbol("(") { depth -= 1 }
                    j -= 1
                }
                let openIdx = j + 1
                if j >= 0, case let .ident(head) = tokens[j].kind {
                    let prevIsDot = j > 0 && tokens[j - 1].kind == .symbol(".")
                    if prevIsDot && actionModifiers.contains(head) { return (.action, []) }
                    if ["withAnimation", "animate", "after", "every", "debounce", "throttle"].contains(head) { return (.action, []) }
                    if head == "Button" {
                        let hasUnlabelled = hasUnlabelledArg(tokens: tokens, open: openIdx, close: closeIdx)
                        return (hasUnlabelled ? .action : .view, [])
                    }
                    if head == "Scene3D" { return (.scene3D, []) }
                    if head == "Text" { return (.textSpans, []) }
                    if j > 0 && tokens[j - 1].kind == .ident("on") {
                        var k = openIdx + 1
                        while k < closeIdx {
                            if case let .ident(p) = tokens[k].kind { pendingParams.append((p, nil, tokenRange(tokens[k]))) }
                            k += 1
                        }
                        return (.action, pendingParams)
                    }
                    if j > 0 && tokens[j - 1].kind == .ident("component") {
                        var k = openIdx + 1
                        while k < closeIdx {
                            if case let .ident(p) = tokens[k].kind {
                                let pRange = tokenRange(tokens[k])
                                var pType: String?
                                if k + 1 < closeIdx && tokens[k + 1].kind == .symbol(":") {
                                    let (t, nextK) = readTypeString(from: k + 2)
                                    if !t.isEmpty { pType = t }
                                    k = nextK
                                } else {
                                    k += 1
                                }
                                if k < closeIdx && tokens[k].kind == .symbol("=") {
                                    k = LoomTokenScan.readDefaultValue(in: tokens, from: k + 1, source: ns).nextIndex
                                }
                                pendingParams.append((p, pType, pRange))
                                while k < closeIdx && tokens[k].kind != .symbol(",") { k += 1 }
                            }
                            k += 1
                        }
                        return (.view, pendingParams)
                    }
                    if j > 0 && tokens[j - 1].kind == .ident("func") {
                        var k = openIdx + 1
                        while k < closeIdx {
                            if case let .ident(p) = tokens[k].kind {
                                let pRange = tokenRange(tokens[k])
                                var pType: String?
                                if k + 1 < closeIdx && tokens[k + 1].kind == .symbol(":") {
                                    let (t, nextK) = readTypeString(from: k + 2)
                                    if !t.isEmpty { pType = t }
                                    k = nextK
                                } else {
                                    k += 1
                                }
                                pendingParams.append((p, pType, pRange))
                                while k < closeIdx && tokens[k].kind != .symbol(",") { k += 1 }
                            }
                            k += 1
                        }
                        return (.action, pendingParams)
                    }
                }
                return (.view, [])
            }
            if j >= 0, case let .ident(head) = tokens[j].kind {
                if j > 0 && tokens[j - 1].kind == .symbol(".") && actionModifiers.contains(head) { return (.action, []) }
                if ["withAnimation", "animate"].contains(head) { return (.action, []) }
                if j > 0 && tokens[j - 1].kind == .ident("on") { return (.action, []) }
                if j > 0 && (tokens[j - 1].kind == .ident("type") || tokens[j - 1].kind == .ident("enum")) { return (.typeBody, []) }
                if head == "Text" { return (.textSpans, []) }
                if head == "Scene3D" { return (.scene3D, []) }
            }
            return (.view, [])
        }

        func hasUnlabelledArg(tokens: [Token], open: Int, close: Int) -> Bool {
            let k = open + 1
            guard k < close else { return false }
            if case .ident = tokens[k].kind, k + 1 < close, tokens[k + 1].kind == .symbol(":") {
                return false
            }
            return true
        }

        func startsLoopKey(at index: Int) -> Bool {
            guard tokens[index].kind == .ident("key") || tokens[index].kind == .ident("id") else { return false }
            switch tokens[index - 1].kind {
            case .ident, .number, .string, .symbol(")"), .symbol("]"): return true
            default: return false
            }
        }

        func lambdaParameters(before arrow: Int) -> [Int] {
            guard arrow > 0 else { return [] }
            if case .ident = tokens[arrow - 1].kind { return [arrow - 1] }
            guard tokens[arrow - 1].kind == .symbol(")") else { return [] }
            var parameters: [Int] = []
            var index = arrow - 2
            while index >= 0, tokens[index].kind != .symbol("(") {
                if case .ident = tokens[index].kind { parameters.append(index) } else if tokens[index].kind != .symbol(",") { return [] }
                index -= 1
            }
            return index >= 0 ? parameters.reversed() : []
        }

        func lambdaEnd(after arrow: Int) -> Int {
            var depth = 0
            var index = arrow + 1
            while index < tokens.count {
                switch tokens[index].kind {
                case .symbol("("), .symbol("["), .symbol("{"): depth += 1
                case .symbol(")"), .symbol("]"), .symbol("}"):
                    if depth == 0 { return tokens[index].loc.offset }
                    depth -= 1
                case .symbol(",") where depth == 0: return tokens[index].loc.offset
                case .ident where depth == 0 && index > arrow + 1 && tokens[index].loc.line > tokens[index - 1].loc.line:
                    if case .symbol(let previous) = tokens[index - 1].kind, ![")", "]", "}"].contains(previous) { break }
                    return tokens[index].loc.offset
                default: break
                }
                index += 1
            }
            return ns.length
        }

        var i = 0
        while i < tokens.count {
            let tok = tokens[i]
            if tok.kind == .symbol("=>") {
                let end = lambdaEnd(after: i)
                for parameter in lambdaParameters(before: i) {
                    guard case let .ident(name) = tokens[parameter].kind else { continue }
                    locals.append(LocalInfo(name: name, typeName: nil, range: tokenRange(tokens[parameter]), scopeStart: tok.end, scopeEnd: end))
                }
            }
            if tok.kind == .ident("catch"), i + 2 < tokens.count, case let .ident(name) = tokens[i + 1].kind, tokens[i + 2].kind == .symbol("{") {
                locals.append(LocalInfo(name: name, typeName: nil, range: tokenRange(tokens[i + 1]), scopeStart: tokens[i + 2].loc.offset, scopeEnd: ns.length))
            }
            if tok.kind == .symbol("{") {
                let (scope, params) = classifyBrace(at: i)
                openFrames.append(BraceFrame(scope: scope, startOffset: tok.loc.offset, endOffset: ns.length))
                for (pname, ptype, prange) in params {
                    locals.append(LocalInfo(name: pname, typeName: ptype, range: prange, scopeStart: tok.loc.offset, scopeEnd: ns.length))
                }
                i += 1
                continue
            }
            if tok.kind == .symbol("}") {
                if var frame = openFrames.popLast() {
                    frame.endOffset = tok.end
                    completedFrames.append(frame)
                }
                i += 1
                continue
            }

            let atTop = openFrames.isEmpty

            if atTop, tok.kind == .ident("import") {
                if i + 1 < tokens.count {
                    if case let .ident(name) = tokens[i + 1].kind {
                        if i + 3 < tokens.count, tokens[i + 2].kind == .ident("from"), case let .string(path) = tokens[i + 3].kind {
                            moduleAliases[name] = path
                            i += 4
                            continue
                        }
                        importedLibraries.insert(name)
                        i += 2
                        continue
                    } else if case let .string(path) = tokens[i + 1].kind {
                        unaliasedModules.append(path)
                        i += 2
                        continue
                    }
                }
            }

            if atTop, tok.kind == .ident("type"), i + 2 < tokens.count, case let .ident(name) = tokens[i + 1].kind, tokens[i + 2].kind == .symbol("{") {
                let nameRange = tokenRange(tokens[i + 1])
                var fields: [(String, String)] = []
                var j = i + 3
                while j < tokens.count && tokens[j].kind != .symbol("}") {
                    if case let .ident(fname) = tokens[j].kind, j + 1 < tokens.count, tokens[j + 1].kind == .symbol(":") {
                        let (ftype, nextJ) = readTypeString(from: j + 2)
                        fields.append((fname, ftype.isEmpty ? "any" : ftype))
                        j = nextJ
                        if j < tokens.count && tokens[j].kind == .symbol(",") { j += 1 }
                    } else {
                        j += 1
                    }
                }
                types[name] = (fields, nameRange)
                i = min(j + 1, tokens.count)
                continue
            }

            if atTop, tok.kind == .ident("enum"), i + 2 < tokens.count, case let .ident(name) = tokens[i + 1].kind, tokens[i + 2].kind == .symbol("{") {
                let nameRange = tokenRange(tokens[i + 1])
                var cases: [String] = []
                var inPayload = false
                var j = i + 3
                while j < tokens.count && tokens[j].kind != .symbol("}") {
                    switch tokens[j].kind {
                    case .symbol("("): inPayload = true
                    case .symbol(")"), .symbol(","): inPayload = false
                    case let .ident(cname) where !inPayload: cases.append(cname)
                    default: break
                    }
                    j += 1
                }
                enums[name] = (cases, nameRange)
                i = min(j + 1, tokens.count)
                continue
            }

            if atTop, (tok.kind == .ident("state") || tok.kind == .ident("let") || tok.kind == .ident("var")),
               i + 1 < tokens.count, case let .ident(name) = tokens[i + 1].kind {
                let nameRange = tokenRange(tokens[i + 1])
                var j = i + 2
                var typeName: String?
                if j < tokens.count && tokens[j].kind == .symbol(":") {
                    let (t, nextJ) = readTypeString(from: j + 1)
                    if !t.isEmpty { typeName = t }
                    j = nextJ
                }
                var sourceCall: String?
                var scanJ = j
                while scanJ < tokens.count && tokens[scanJ].loc.line == tok.loc.line {
                    if tokens[scanJ].kind == .ident("from"), scanJ + 1 < tokens.count {
                        var parts: [String] = []
                        var k = scanJ + 1
                        while k < tokens.count {
                            if case let .ident(seg) = tokens[k].kind {
                                parts.append(seg)
                                k += 1
                                if k < tokens.count && tokens[k].kind == .symbol(".") { k += 1 } else { break }
                            } else {
                                break
                            }
                        }
                        if !parts.isEmpty { sourceCall = parts.joined(separator: ".") }
                        break
                    }
                    scanJ += 1
                }
                states.append(StateInfo(name: name, typeName: typeName, sourceCall: sourceCall, range: nameRange))
                i = j
                continue
            }

            var parameterList = i + 2
            if atTop, tok.kind == .ident("func"), parameterList < tokens.count, tokens[parameterList].kind == .symbol("<") {
                var close = parameterList + 1
                while close + 1 < tokens.count, case .ident = tokens[close].kind, tokens[close + 1].kind == .symbol(",") { close += 2 }
                if close + 2 < tokens.count, case .ident = tokens[close].kind, tokens[close + 1].kind == .symbol(">") { parameterList = close + 2 }
            }

            if atTop, tok.kind == .ident("func"), parameterList < tokens.count, case let .ident(name) = tokens[i + 1].kind, tokens[parameterList].kind == .symbol("(") {
                let nameRange = tokenRange(tokens[i + 1])
                let isAsync = i > 0 && tokens[i - 1].kind == .ident("async")
                var params: [LoomParameterDoc] = []
                var parameterLocals: [(String, String?, NSRange)] = []
                var j = parameterList + 1
                while j < tokens.count && tokens[j].kind != .symbol(")") {
                    if case let .ident(pname) = tokens[j].kind {
                        let parameterRange = tokenRange(tokens[j])
                        j += 1
                        var ptype: String?
                        if j < tokens.count && tokens[j].kind == .symbol(":") {
                            let (t, nextJ) = readTypeString(from: j + 1)
                            if !t.isEmpty { ptype = t }
                            j = nextJ
                        }
                        params.append(LoomParameterDoc(name: pname, type: ptype))
                        parameterLocals.append((pname, ptype, parameterRange))
                        if j < tokens.count && tokens[j].kind == .symbol(",") { j += 1 }
                    } else {
                        j += 1
                    }
                }
                if j < tokens.count && tokens[j].kind == .symbol(")") { j += 1 }
                var retType: String?
                if j < tokens.count && tokens[j].kind == .symbol("->") {
                    let (t, nextJ) = readTypeString(from: j + 1)
                    if !t.isEmpty { retType = t }
                    j = nextJ
                }
                functions.append(FunctionInfo(name: name, params: params, returnType: retType, isAsync: isAsync, range: nameRange))
                if j < tokens.count, tokens[j].kind == .symbol("{") {
                    functionBodies.insert(j)
                    let bodyStart = tokens[j].loc.offset
                    for (name, type, range) in parameterLocals {
                        locals.append(LocalInfo(name: name, typeName: type, range: range, scopeStart: bodyStart, scopeEnd: ns.length))
                    }
                }
                i = j
                continue
            }

            if atTop, tok.kind == .ident("component"), i + 1 < tokens.count, case let .ident(name) = tokens[i + 1].kind {
                let nameRange = tokenRange(tokens[i + 1])
                var params: [LoomParameterDoc] = []
                var j = i + 2
                if j < tokens.count && tokens[j].kind == .symbol("(") {
                    j += 1
                    while j < tokens.count && tokens[j].kind != .symbol(")") {
                        if case let .ident(pname) = tokens[j].kind {
                            j += 1
                            var ptype: String?
                            if j < tokens.count && tokens[j].kind == .symbol(":") {
                                let (t, nextJ) = readTypeString(from: j + 1)
                                if !t.isEmpty { ptype = t }
                                j = nextJ
                            }
                            var defVal: String?
                            if j < tokens.count && tokens[j].kind == .symbol("=") {
                                let (value, nextJ) = LoomTokenScan.readDefaultValue(in: tokens, from: j + 1, source: ns)
                                defVal = value
                                j = nextJ
                            }
                            params.append(LoomParameterDoc(name: pname, type: ptype, defaultValue: defVal, optional: defVal != nil))
                            if j < tokens.count && tokens[j].kind == .symbol(",") { j += 1 }
                        } else {
                            j += 1
                        }
                    }
                    if j < tokens.count && tokens[j].kind == .symbol(")") { j += 1 }
                }
                components.append(ComponentInfo(name: name, params: params, range: nameRange))
                i = j
                continue
            }

            if atTop, tok.kind == .ident("on"), i + 1 < tokens.count, case let .ident(name) = tokens[i + 1].kind {
                let nameRange = tokenRange(tokens[i + 1])
                var params: [String] = []
                var j = i + 2
                if j < tokens.count && tokens[j].kind == .symbol("(") {
                    j += 1
                    while j < tokens.count && tokens[j].kind != .symbol(")") {
                        if case let .ident(pname) = tokens[j].kind { params.append(pname) }
                        j += 1
                    }
                }
                handlers.append(HandlerInfo(name: name, params: params, range: nameRange))
                i += 2
                continue
            }

            if !atTop, (tok.kind == .ident("let") || tok.kind == .ident("var")),
               i + 1 < tokens.count, case let .ident(name) = tokens[i + 1].kind {
                let frame = openFrames.last
                locals.append(LocalInfo(name: name, typeName: nil, range: tokenRange(tokens[i + 1]), scopeStart: frame?.startOffset ?? 0, scopeEnd: ns.length,
                                        declaration: (i, frame?.scope == .action)))
                i += 2
                continue
            }

            if (tok.kind == .ident("for") || tok.kind == .ident("ForEach")),
               i + 1 < tokens.count, case let .ident(itemName) = tokens[i + 1].kind {
                var idxName: String?
                var j = i + 2
                if j + 1 < tokens.count && tokens[j].kind == .symbol(","), case let .ident(idx) = tokens[j + 1].kind {
                    idxName = idx
                    j += 2
                }
                var elemType: String?
                if j + 1 < tokens.count && tokens[j].kind == .ident("in"), case let .ident(collName) = tokens[j + 1].kind {
                    if let collType = states.first(where: { $0.name == collName })?.typeName,
                       collType.hasPrefix("["), collType.hasSuffix("]"), !collType.contains(":") {
                        elemType = String(collType.dropFirst().dropLast())
                    }
                }
                var braceJ = j
                var keyStart: Int?
                while braceJ < tokens.count && tokens[braceJ].kind != .symbol("{") {
                    if keyStart == nil, braceJ > j + 1, startsLoopKey(at: braceJ) { keyStart = tokens[braceJ].end }
                    braceJ += 1
                }
                let bodyStart = braceJ < tokens.count ? tokens[braceJ].loc.offset : nil
                for (start, end) in [(keyStart, bodyStart ?? ns.length), (bodyStart, ns.length)] {
                    guard let start else { continue }
                    locals.append(LocalInfo(name: itemName, typeName: elemType, range: tokenRange(tokens[i + 1]), scopeStart: start, scopeEnd: end))
                    if let idxName {
                        locals.append(LocalInfo(name: idxName, typeName: "int", range: tokenRange(tokens[i + 3]), scopeStart: start, scopeEnd: end))
                    }
                }
            }

            i += 1
        }

        if !locals.isEmpty {
            var endByStart: [Int: Int] = [:]
            endByStart.reserveCapacity(completedFrames.count)
            for frame in completedFrames { endByStart[frame.startOffset] = frame.endOffset }
            for index in locals.indices {
                if let end = endByStart[locals[index].scopeStart] { locals[index].scopeEnd = end }
            }
        }
        let allFrames = completedFrames + openFrames
        return DocumentSymbols(
            source: source,
            tokens: tokens,
            importedLibraries: importedLibraries,
            moduleAliases: moduleAliases,
            unaliasedModules: unaliasedModules,
            states: states,
            functions: functions,
            components: components,
            handlers: handlers,
            types: types,
            enums: enums,
            locals: locals,
            frames: allFrames
        )
    }

    func scope(at offset: Int) -> CursorScope {
        let ns = source as NSString
        let line = LoomCompletion.lineBefore(ns, offset)
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("state ") || trimmed.hasPrefix("let ") || trimmed.hasPrefix("var ") {
            if let fromRange = line.range(of: " from "), line[fromRange.upperBound...].firstIndex(of: "(") == nil {
                return .source
            }
            if !line.contains("="), let colon = line.lastIndex(of: ":"), line[colon...].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == ":" || $0 == " " || $0 == "[" || $0 == "]" || $0 == "?" }) {
                return .typeAnnotation
            }
        }
        if trimmed.hasPrefix("func ") || trimmed.hasPrefix("async func ") || trimmed.hasPrefix("component ") {
            let declaration = LoomSyntax.lexerPartial(line).map(\.kind)
            let binding = declaration[Self.bindingStart(in: declaration)...]
            if binding.contains(where: { $0 == .symbol(":") || $0 == .symbol("->") }), !binding.contains(where: { $0 == .symbol("=") || $0 == .symbol("{") }) {
                return .typeAnnotation
            }
        }

        var deepest: BraceFrame?
        for frame in frames where frame.startOffset < offset && offset <= frame.endOffset {
            if let current = deepest {
                if (frame.endOffset - frame.startOffset) <= (current.endOffset - current.startOffset) {
                    deepest = frame
                }
            } else {
                deepest = frame
            }
        }
        if let deepest {
            if deepest.scope == .typeBody {
                if let colon = line.lastIndex(of: ":"), !line[colon...].contains(",") {
                    return .typeAnnotation
                }
            }
            return deepest.scope
        }
        return .topLevel
    }

    private static func bindingStart(in declaration: [TokenKind]) -> Int {
        if let local = declaration.lastIndex(where: { $0 == .ident("let") || $0 == .ident("var") }) { return local }
        var parameter = 0
        var depth = 0
        for (index, kind) in declaration.enumerated() {
            switch kind {
            case .symbol("{") where depth == 0: return index
            case .symbol("("), .symbol("["), .symbol("{"): depth += 1
            case .symbol(")"), .symbol("]"), .symbol("}"):
                depth -= 1
                if depth == 0 { return index }
            case .symbol(",") where depth == 1: parameter = index
            default: break
            }
        }
        return parameter
    }

    func isAfterAwait(at location: Int, dotted: Bool) -> Bool {
        var anchor = location
        if dotted {
            let ns = source as NSString
            let dotPos = location - 1
            let chain = LoomCompletion.dottedChainBefore(ns, dotPos)
            if !chain.isEmpty {
                anchor = dotPos - (chain.joined(separator: ".") as NSString).length
            }
        }
        guard var i = tokens.lastIndex(where: { $0.end <= anchor }) else { return false }
        if tokens[i].kind == .symbol(")") {
            var depth = 1
            while i > 0 && depth > 0 {
                i -= 1
                switch tokens[i].kind {
                case .symbol(")"): depth += 1
                case .symbol("("): depth -= 1
                default: break
                }
            }
            guard depth == 0, i > 0 else { return false }
            i -= 1
        }
        return tokens[i].kind == .ident("await")
    }

    func localsInScope(at offset: Int) -> [LocalInfo] {
        locals.filter { $0.scopeStart <= offset && offset <= $0.scopeEnd && $0.range.location <= offset }
    }

    func localForDocumentation(named name: String, at offset: Int) -> LocalInfo? {
        var parser: Parser?
        for local in localsInScope(at: offset).reversed() where local.name == name {
            guard let declaration = local.declaration, offset >= NSMaxRange(local.range) else { return local }
            var probe = parser ?? localDeclarationParser()
            parser = probe
            probe.p = declaration.tokenIndex
            if declaration.isAction {
                if case .timer? = try? probe.statement(), isInBlock(openedAfter: local, at: offset) { return local }
            } else {
                _ = try? probe.view()
            }
            if offset >= probe.loc.offset { return local }
        }
        return nil
    }

    private func isInBlock(openedAfter local: LocalInfo, at offset: Int) -> Bool {
        frames.contains { local.range.location < $0.startOffset && $0.startOffset < offset && offset < $0.endOffset }
    }

    private func localDeclarationParser() -> Parser {
        var parser = Parser(tokens)
        if let last = tokens.last, last.kind != .eof {
            var end = last.loc
            end.offset = last.end
            parser.tokens.append(Token(kind: .eof, loc: end, end: end.offset))
        }
        parser.imports = importedLibraries
        parser.moduleAliases = Set(moduleAliases.keys)
        parser.enumNames = Set(enums.keys)
        return parser
    }

    func hasLocalOrState(named name: String, at offset: Int) -> Bool {
        states.contains { $0.name == name } || localsInScope(at: offset).contains { $0.name == name }
    }

    func variableType(named name: String, at offset: Int) -> String? {
        if let local = localsInScope(at: offset).last(where: { $0.name == name }) { return local.typeName }
        return states.first(where: { $0.name == name })?.typeName
    }

    func recordFields(forType raw: String) -> [(String, String)]? {
        let clean = raw.hasSuffix("?") ? String(raw.dropLast()) : raw
        return types[clean]?.fields
    }

    func expectedEnumName(beforeDotAt dotPos: Int) -> String? {
        let ns = source as NSString
        let line = LoomCompletion.lineBefore(ns, dotPos)
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if !isComparison(beforeDotAt: dotPos), trimmed.hasPrefix("state ") || trimmed.hasPrefix("let ") || trimmed.hasPrefix("var ") {
            if let colon = trimmed.firstIndex(of: ":"), let eq = trimmed.firstIndex(of: "="), colon < eq {
                let candidate = trimmed[trimmed.index(after: colon)..<eq].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "?"))
                if enums[candidate] != nil { return candidate }
            }
        }
        if trimmed.hasSuffix("=") {
            let target = trimmed.dropLast()
            if let last = target.last, !"=!<>+-*/".contains(last) {
                let lhs = target.trimmingCharacters(in: .whitespaces)
                let ident = String(lhs.reversed().prefix { $0.isLetter || $0.isNumber || $0 == "_" }.reversed())
                if !lhs.dropLast(ident.count).hasSuffix("."), let type = variableType(named: ident, at: dotPos) {
                    let clean = type.hasSuffix("?") ? String(type.dropLast()) : type
                    if enums[clean] != nil { return clean }
                }
            }
        }
        for op in ["==", "!="] where trimmed.hasSuffix(op) {
            let lhs = trimmed.dropLast(op.count).trimmingCharacters(in: .whitespaces)
            let ident = String(lhs.reversed().prefix { $0.isLetter || $0.isNumber || $0 == "_" }.reversed())
            if !lhs.dropLast(ident.count).hasSuffix("."), let type = variableType(named: ident, at: dotPos) {
                let clean = type.hasSuffix("?") ? String(type.dropLast()) : type
                if enums[clean] != nil { return clean }
            }
        }
        return nil
    }

    func isComparison(beforeDotAt dotPos: Int) -> Bool {
        let line = LoomCompletion.lineBefore(source as NSString, dotPos).trimmingCharacters(in: .whitespaces)
        return line.hasSuffix("==") || line.hasSuffix("!=")
    }

    func stateDoc(_ s: StateInfo) -> LoomDocEntry {
        var sig = "state \(s.name)"
        if let t = s.typeName { sig += ": \(t)" }
        if let src = s.sourceCall { sig += " from \(src)(...)" }
        let summary = s.sourceCall.map { "State slot fed by \($0)." } ?? (s.typeName.map { "State slot of type \($0)." } ?? "Document state slot.")
        return LoomDocEntry(name: s.name, qualifiedName: s.name, category: "This Document", kind: .state, signature: sig, returnType: s.typeName, summary: summary, insertTemplate: s.name, sourceLocation: .document(s.range))
    }

    func localDoc(_ l: LocalInfo) -> LoomDocEntry {
        let sig = l.typeName.map { "let \(l.name): \($0)" } ?? "let \(l.name)"
        let summary = l.typeName.map { "Local value of type \($0)." } ?? "Local variable or parameter in scope."
        return LoomDocEntry(name: l.name, qualifiedName: l.name, category: "This Document", kind: .state, signature: sig, returnType: l.typeName, summary: summary, insertTemplate: l.name, sourceLocation: .document(l.range))
    }

    func functionDoc(_ f: FunctionInfo) -> LoomDocEntry {
        let pSig = f.params.map(\.displayLabel).joined(separator: ", ")
        var sig = "\(f.isAsync ? "async " : "")func \(f.name)(\(pSig))"
        if let r = f.returnType { sig += " -> \(r)" }
        let insert = "\(f.name)(\(f.params.map { "\($0.name): " }.joined(separator: ", ")))"
        return LoomDocEntry(name: f.name, qualifiedName: f.name, category: "This Document", kind: f.isAsync ? .async : .pure, signature: sig, parameters: f.params, returnType: f.returnType, summary: "Document helper function.", insertTemplate: insert, sourceLocation: .document(f.range))
    }

    func componentDoc(_ c: ComponentInfo) -> LoomDocEntry {
        let pSig = c.params.map(\.displayLabel).joined(separator: ", ")
        let sig = "\(c.name)(\(pSig))"
        let insertArgs = c.params.map { "\($0.name): " }.joined(separator: ", ")
        let insert = c.params.isEmpty ? "\(c.name)()" : "\(c.name)(\(insertArgs))"
        return LoomDocEntry(name: c.name, qualifiedName: c.name, category: "This Document", kind: .component, signature: sig, parameters: c.params, summary: "Document component.", insertTemplate: insert, sourceLocation: .document(c.range))
    }

    func handlerDoc(_ h: HandlerInfo) -> LoomDocEntry {
        let sig = "on \(h.name)(\(h.params.joined(separator: ", ")))"
        return LoomDocEntry(name: h.name, qualifiedName: h.name, category: "This Document", kind: .action, signature: sig, parameters: h.params.map { LoomParameterDoc(name: $0) }, summary: "Document event handler.", sourceLocation: .document(h.range))
    }

    func typeDoc(_ name: String) -> LoomDocEntry? {
        guard let info = types[name] else { return nil }
        let fieldsStr = info.fields.map { "\($0.0): \($0.1)" }.joined(separator: ", ")
        let sig = "type \(name) { \(fieldsStr) }"
        return LoomDocEntry(name: name, qualifiedName: name, category: "This Document", kind: .type, signature: sig, returnShape: "{ \(fieldsStr) }", summary: "Document record type with \(info.fields.count) field\(info.fields.count == 1 ? "" : "s").", insertTemplate: name, sourceLocation: .document(info.range))
    }

    func enumDoc(_ name: String) -> LoomDocEntry? {
        guard let info = enums[name] else { return nil }
        let casesStr = info.cases.joined(separator: ", ")
        let sig = "enum \(name) { \(casesStr) }"
        return LoomDocEntry(name: name, qualifiedName: name, category: "This Document", kind: .type, signature: sig, returnShape: casesStr, summary: "Document enum with cases: \(casesStr).", insertTemplate: name, sourceLocation: .document(info.range))
    }

    func allDocEntries() -> [LoomDocEntry] {
        var out: [LoomDocEntry] = []
        out += components.map(componentDoc)
        out += functions.map(functionDoc)
        out += states.map(stateDoc)
        out += types.keys.sorted().compactMap(typeDoc)
        out += enums.keys.sorted().compactMap(enumDoc)
        out += handlers.map(handlerDoc)
        return out
    }
}

extension LoomCompletion {
    private static func mayCheckTypes(_ tokens: [Token]) -> Bool {
        guard tokens.last?.kind == .eof else { return true }
        var inFunctionHeader = false
        for i in tokens.indices.dropLast() {
            switch tokens[i].kind {
            case .ident("type"), .ident("enum"):
                if case .ident = tokens[i + 1].kind { return true }
            case .ident("import"), .ident("from"):
                if case .string = tokens[i + 1].kind { return true }
            case .ident("state"), .ident("var"), .ident("let"):
                if i + 2 < tokens.count, tokens[i + 2].kind == .symbol(":") { return true }
            case .ident("func"): inFunctionHeader = true
            case .symbol(")"): inFunctionHeader = false
            case .symbol(":"), .symbol("<"):
                if inFunctionHeader { return true }
            case .symbol("->"): return true
            default: break
            }
        }
        return false
    }

    static func typedMembers(_ source: String, replacing range: NSRange, data: LoomCompletionData, tokens: [Token] = []) -> [LoomCompletionItem]? {
        guard source.contains("type") || source.contains("enum") else { return nil }
        if data.moduleResolver == nil, data.prelude == nil, !mayCheckTypes(tokens) { return nil }
        let ns = source as NSString
        var nameEnd = NSMaxRange(range)
        while nameEnd < ns.length, let scalar = Unicode.Scalar(ns.character(at: nameEnd)), isIdentScalar(scalar) { nameEnd += 1 }
        let name = NSRange(location: range.location, length: nameEnd - range.location)
        let probe = ns.replacingCharacters(in: name, with: TypeCompletion.marker)
        let resolved = data.typedMembers(for: probe, at: range.location) { resources in
            resolveTypedMembers(probe, source: ns, offset: range.location, data: data, resources: resources)
        }
        guard let result = resolved else { return nil }
        return result.fields.map { name, detail in
            let kind: LoomCompletionItem.Kind = result.isEnum ? .enumCase : .field
            let entry = LoomDocEntry(name: name, qualifiedName: name, category: result.isEnum ? "Enum" : "Record Field", kind: result.isEnum ? .enumCase : .field, signature: result.isEnum ? ".\(name)" : "\(name): \(detail)", returnType: result.isEnum ? nil : detail, summary: result.isEnum ? "Case \(name) of \(detail)." : "Field \(name): \(detail).")
            return LoomCompletionItem(label: name, insert: name, detail: detail, kind: kind, signature: entry.signature, summary: entry.summary, doc: entry)
        }
    }

    private static func resolveTypedMembers(_ probe: String, source: NSString, offset: Int, data: LoomCompletionData, resources: ((String) -> String?)?) -> TypeCompletion? {
        let libraries = LoomLibraries(data.libraries)
        func complete(_ text: String) -> TypeCompletion? {
            do {
                _ = try LoomCompiler.compile(text, prelude: data.prelude, libraries: libraries, trust: data.trust, resources: resources, modules: data.moduleResolver, sourceID: data.sourceID)
                return nil
            } catch let result as TypeCompletion {
                return result
            } catch {
                return nil
            }
        }
        if let exact = complete(probe) { return exact }
        let prefix = source.substring(to: offset) + TypeCompletion.marker
        var lexer = Lexer(prefix)
        guard let tokens = try? lexer.tokens() else { return nil }
        var closers: [String] = []
        var openConditionals = [0]
        for (i, token) in tokens.enumerated() {
            switch token.kind {
            case .symbol("("), .symbol("["), .symbol("{"):
                closers.append(token.kind == .symbol("(") ? ")" : token.kind == .symbol("[") ? "]" : "}")
                openConditionals.append(0)
            case .symbol(")"), .symbol("]"), .symbol("}"):
                if !closers.isEmpty {
                    closers.removeLast()
                    openConditionals.removeLast()
                }
            case .symbol("?") where i + 1 < tokens.count && startsConditionalValue(tokens[i + 1], after: token):
                openConditionals[openConditionals.count - 1] += 1
            case .symbol(":"):
                openConditionals[openConditionals.count - 1] = max(0, openConditionals[openConditionals.count - 1] - 1)
            default: break
            }
        }
        let end = closers.reversed().joined()
        if let typed = complete(prefix + end) { return typed }
        guard let open = openConditionals.last, open > 0 else { return nil }
        return complete(prefix + String(repeating: " : nil", count: open) + end)
    }

    private static func startsConditionalValue(_ token: Token, after question: Token) -> Bool {
        switch token.kind {
        case .ident: return token.loc.line == question.loc.line
        case .number, .string: return true
        case let .symbol(symbol): return [".", "(", "[", "-", "!"].contains(symbol)
        case .eof: return false
        }
    }

    private static func importTokens(_ symbols: DocumentSymbols) -> [Token] {
        guard symbols.source.contains("import") else { return [] }
        if symbols.tokens.last?.kind == .eof { return symbols.tokens }
        var lexer = Lexer(symbols.source)
        return (try? lexer.tokens()) ?? lexer.produced
    }

    static func moduleMembers(_ symbols: DocumentSymbols, alias: String, data: LoomCompletionData) -> [LoomCompletionItem]? {
        guard !alias.isEmpty else { return nil }
        let tokens = importTokens(symbols)
        for i in tokens.indices.dropLast(3) where tokens[i].kind == .ident("import") {
            guard tokens[i + 1].kind == .ident(alias), tokens[i + 2].kind == .ident("from"),
                  let path = moduleImportPath(tokens[i + 3]) else { continue }
            return loadModuleItems(path: path, alias: alias, resolve: data.moduleResolver, sourceID: data.sourceID)
        }
        return nil
    }

    static func unaliasedModuleItems(_ symbols: DocumentSymbols, data: LoomCompletionData) -> [LoomCompletionItem] {
        let tokens = importTokens(symbols)
        var out: [LoomCompletionItem] = []
        for i in tokens.indices.dropLast() where tokens[i].kind == .ident("import") {
            guard let path = moduleImportPath(tokens[i + 1]) else { continue }
            out += loadModuleItems(path: path, alias: nil, resolve: data.moduleResolver, sourceID: data.sourceID)
        }
        return out
    }

    static func browserModuleEntries(_ symbols: DocumentSymbols, data: LoomCompletionData) -> [LoomDocEntry] {
        let tokens = importTokens(symbols)
        var unaliasedPaths: [String] = []
        var pathsByAlias: [String: String] = [:]
        for i in tokens.indices.dropLast() where tokens[i].kind == .ident("import") {
            if let path = moduleImportPath(tokens[i + 1]) {
                unaliasedPaths.append(path)
            } else if i + 3 < tokens.count, case let .ident(alias) = tokens[i + 1].kind,
                      !alias.isEmpty, symbols.moduleAliases[alias] != nil, pathsByAlias[alias] == nil,
                      tokens[i + 2].kind == .ident("from"), let path = moduleImportPath(tokens[i + 3]) {
                pathsByAlias[alias] = path
            }
        }
        var entries = unaliasedPaths.flatMap { loadModuleItems(path: $0, alias: nil, resolve: data.moduleResolver, sourceID: data.sourceID).compactMap(\.doc) }
        for alias in pathsByAlias.keys.sorted() {
            if let path = pathsByAlias[alias] {
                entries += loadModuleItems(path: path, alias: alias, resolve: data.moduleResolver, sourceID: data.sourceID).compactMap(\.doc)
            }
        }
        return entries
    }

    private static func moduleImportPath(_ token: Token) -> String? {
        guard case let .string(path) = token.kind, path.utf8.count <= 512 else { return nil }
        if LoomBuiltinModules.names.contains(path) || LoomBuiltinModules.isBuiltin(path) { return path }
        guard (path.hasPrefix("./") || path.hasPrefix("../")), path.hasSuffix(".loom") else { return nil }
        return path
    }

    private static func loadModuleItems(path: String, alias: String?, resolve: LoomModuleResolver?, sourceID: String?) -> [LoomCompletionItem] {
        let file: FileAST
        if LoomBuiltinModules.isBuiltin(path) {
            guard let module = LoomBuiltinModules.source(path), let parsed = try? LoomBuiltinModules.parsed(module) else { return [] }
            file = parsed
        } else {
            guard let module = try? resolve?(path, sourceID), module.text.utf8.count <= ModuleGraph.sourceLimit,
                  let parsed = try? FileAST.parseModule(module.text) else { return [] }
            file = parsed
        }
        let prefix = alias.map { "\($0)." } ?? ""
        let components = file.components.values.map { c -> LoomCompletionItem in
            let params = c.params.map { LoomParameterDoc(name: $0.0, type: c.paramTypes[$0.0]?.description, optional: $0.1 != nil) }
            let sig = "\(prefix)\(c.name)(\(params.map(\.displayLabel).joined(separator: ", ")))"
            let args = c.params.map { "\($0.0): " }.joined(separator: ", ")
            let insert = c.params.isEmpty ? "\(c.name)()" : "\(c.name)(\(args))"
            let doc = LoomDocEntry(name: c.name, qualifiedName: "\(prefix)\(c.name)", category: "Module · \(path)", kind: .component, signature: sig, parameters: params, summary: "Component exported from \(path).", insertTemplate: prefix + insert, sourceLocation: .module(path: path, symbol: c.name))
            return LoomCompletionItem(label: c.name, insert: insert, detail: "component", kind: .component, signature: sig, summary: doc.summary, doc: doc)
        }
        let functions = file.functions.map { f -> LoomCompletionItem in
            let types = file.functionTypes[f.name]
            let params = f.params.map { LoomParameterDoc(name: $0, type: types?.parameters[$0]?.description) }
            var sig = "\(prefix)\(f.name)(\(params.map(\.displayLabel).joined(separator: ", ")))"
            if let ret = types?.result { sig += " -> \(ret.description)" }
            let insert = "\(f.name)(\(params.map { "\($0.name): " }.joined(separator: ", ")))"
            let doc = LoomDocEntry(name: f.name, qualifiedName: "\(prefix)\(f.name)", category: "Module · \(path)", kind: .pure, signature: sig, parameters: params, returnType: types?.result?.description, summary: "Function exported from \(path).", insertTemplate: prefix + insert, sourceLocation: .module(path: path, symbol: f.name))
            return LoomCompletionItem(label: f.name, insert: insert, detail: sig, kind: .pure, signature: sig, summary: doc.summary, doc: doc)
        }
        let constants = file.constantNames.map { name -> LoomCompletionItem in
            let sig = "let \(prefix)\(name)"
            let doc = LoomDocEntry(name: name, qualifiedName: "\(prefix)\(name)", category: "Module · \(path)", kind: .value, signature: sig, summary: "Constant exported from \(path).", insertTemplate: prefix + name, sourceLocation: .module(path: path, symbol: name))
            return LoomCompletionItem(label: name, insert: name, detail: "constant", kind: .value, signature: sig, summary: doc.summary, doc: doc)
        }
        return (components + functions + constants).sorted { $0.label < $1.label }
    }

    static func slotNames(_ source: String) -> [LoomCompletionItem] {
        var lexer = Lexer(source)
        let tokens = (try? lexer.tokens()) ?? lexer.produced
        var names: Set<String> = ["content"]
        for i in tokens.indices.dropLast() where tokens[i].kind == .ident("slot") {
            if case let .ident(name) = tokens[i + 1].kind { names.insert(name) }
        }
        return names.sorted().map { name in
            let doc = LoomDocEntry(name: name, qualifiedName: "slot \(name)", category: "Slots", kind: .keyword, signature: "slot \(name)", summary: "Named component content slot.")
            return LoomCompletionItem(label: name, insert: name, detail: "content slot", kind: .keyword, signature: doc.signature, summary: doc.summary, doc: doc)
        }
    }
}
