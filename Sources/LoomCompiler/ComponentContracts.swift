import Foundation
import LoomCore

public enum LoomComponentContracts {
    public static let maximumBuiltInUses = 2

    public static func implementation(_ source: String, contract definition: String, base: String) throws -> String {
        var original = Lexer(definition)
        var proposed = Lexer(source)
        let baseTokens = try original.tokens()
        let proposedTokens = try proposed.tokens()
        guard let end = Self.bodyBraceIndices(in: baseTokens)?.open, end < proposedTokens.count,
              zip(baseTokens[...end], proposedTokens[...end]).allSatisfy({ $0.kind == $1.kind }) else {
            throw failure("Keep the contract's parameters and defaults exactly")
        }
        var parser = Parser(proposedTokens)
        let file = try parser.file()
        guard file.components.count == 1, file.roots.isEmpty, file.imports.isEmpty, file.moduleImports.isEmpty, file.title.isEmpty,
              file.types.isEmpty, file.state.isEmpty, file.meta.isEmpty, file.shaders.isEmpty, file.handlers.isEmpty,
              file.functions.isEmpty, file.actionFunctions.isEmpty, file.gameAssets.isEmpty, file.voxels.isEmpty, file.sources.isEmpty else {
            throw failure("Write exactly one component: no state, on, func, import, meta or root views")
        }
        var contractParser = Parser(baseTokens)
        guard let component = file.components.values.first else { throw failure("Missing component") }
        let single = try contractParser.file().components.values.first.map { Self.isSingleView($0.body) } ?? false
        if single && !Self.isSingleView(component.body) {
            throw failure("Keep one root view, as the built-in \(component.name) has: callers put modifiers on it")
        }
        guard let body = Self.body(of: base) else { throw failure("Invalid base component") }
        let uses = Self.builtInCalls(proposedTokens, in: source)
        guard uses.count <= maximumBuiltInUses else { throw failure("Use BuiltIn() at most \(maximumBuiltInUses) times") }
        var text = source
        if single, uses.count == 1, let range = uses.first, let root = component.body.last,
           case .call("BuiltIn", _, nil, nil, _, _) = root {
            text.replaceSubrange(range, with: body + "\n")
            return text
        }
        for range in uses.reversed() {
            text.replaceSubrange(range, with: "Group {\n" + body + "\n}")
        }
        return text
    }

    public static func probe(_ contract: LoomComponentContract) throws -> (String, [StateSlot]) {
        var probe = ""
        var sampleState: [StateSlot] = []
        if contract.sample.contains("$") {
            var lexer = Lexer(contract.sample)
            let tokens = try lexer.tokens()
            var seen = Set<String>()
            for (token, next) in zip(tokens, tokens.dropFirst()) where token.kind == .symbol("$") {
                guard case let .ident(name) = next.kind, seen.insert(name).inserted else { continue }
                sampleState.append(StateSlot(name: name, initial: .string("")))
                probe += "state \(name) = \"\"\n"
            }
        }
        probe += contract.name + "(" + contract.sample + ")"
        return (probe, sampleState)
    }

    public static func check(_ contract: LoomComponentContract, prelude: LoomCompiler.PreparedPrelude) throws {
        let (probe, sampleState) = try probe(contract)
        let document: Document
        do {
            document = try LoomCompiler.compile(probe, prelude: prelude, libraries: LoomLibraries(), trust: .user)
        } catch {
            throw failure("\(contract.name) doesn't compile with the contract's sample props: \(error)")
        }
        if let problem = contract.violation(in: document, sampleState: sampleState) { throw failure(problem) }
    }

    static func isSingleView(_ body: [ViewAST]) -> Bool {
        let roots = body.filter { if case .local = $0 { return false }; return true }
        guard roots.count == 1, case let .call(name, _, _, _, _, _) = roots[0] else { return false }
        return name != "Group"
    }

    static func body(of definition: String) -> String? {
        var lexer = Lexer(definition)
        guard let tokens = try? lexer.tokens(), let braces = bodyBraceIndices(in: tokens) else { return nil }
        let start = String.Index(utf16Offset: tokens[braces.open].end, in: definition)
        let end = String.Index(utf16Offset: tokens[braces.close].loc.offset, in: definition)
        guard start <= end else { return nil }
        return String(definition[start..<end])
    }

    static func bodyBraceIndices(in tokens: [Token]) -> (open: Int, close: Int)? {
        var depth = 0
        var open: Int?
        for (index, token) in tokens.enumerated() {
            switch token.kind {
            case .symbol("("), .symbol("["):
                if open == nil { depth += 1 }
            case .symbol(")"), .symbol("]"):
                if open == nil {
                    guard depth > 0 else { return nil }
                    depth -= 1
                }
            case .symbol("{"):
                if open == nil, depth == 0 {
                    open = index
                    depth = 1
                } else {
                    depth += 1
                }
            case .symbol("}"):
                guard depth > 0 else { return nil }
                depth -= 1
                if let open, depth == 0 { return (open, index) }
            default:
                break
            }
        }
        return nil
    }

    static func builtInCalls(_ tokens: [Token], in source: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        for i in tokens.indices.dropLast(2) where tokens[i].kind == .ident("BuiltIn") {
            guard tokens[i + 1].kind == .symbol("("), tokens[i + 2].kind == .symbol(")") else { continue }
            let start = String.Index(utf16Offset: tokens[i].loc.offset, in: source)
            let end = String.Index(utf16Offset: tokens[i + 2].end, in: source)
            ranges.append(start..<end)
            if ranges.count > maximumBuiltInUses { break }
        }
        return ranges
    }

    static func failure(_ message: String) -> CompileError {
        CompileError(message: message, line: 1, column: 1)
    }
}

public struct LoomSkinLayer {
    public var id: String
    public var official: Bool
    public var components: [String: String]
    public var versions: [String: Int]

    public init(id: String, official: Bool, components: [String: String], versions: [String: Int]) {
        self.id = id
        self.official = official
        self.components = components
        self.versions = versions
    }
}

public struct LoomSkinComposition: Equatable {
    public var prelude: String
    public var protectedPrelude: String?
    public var failures: [String: String]
    public var implementations: [String: String]
    public var probes = 0
    public var preludeParses = 0
}

public enum LoomSkinComposer {
    public static func compose(prelude base: String, protectedPrelude protectedBase: String, contracts: [String: LoomComponentContract],
                               definition: (String) -> String?, layers: [LoomSkinLayer], checksOfficialLayers: Bool = true,
                               legacy: (String, String) throws -> String) -> LoomSkinComposition {
        var text = LoomPreludeComposition(base)
        var protectedText = LoomPreludeComposition(protectedBase)
        var protectedChanged = false
        var prepared: LoomCompiler.PreparedPrelude?
        var protectedPrepared: LoomCompiler.PreparedPrelude?
        var current = [String: String]()
        var failures = [String: String]()
        var implementations = [String: String]()
        var probes = 0
        var preludeParses = 0
        func parsed(_ ready: LoomCompiler.PreparedPrelude?, _ text: LoomPreludeComposition) throws -> LoomCompiler.PreparedPrelude {
            if let ready { return ready }
            preludeParses += 1
            return try LoomCompiler.PreparedPrelude(text.text)
        }
        for (position, layer) in layers.enumerated() {
            let prefix = position == layers.count - 1 ? "component." : "component." + layer.id + "."
            let checks = checksOfficialLayers || !layer.official
            for name in layer.components.keys.sorted() {
                guard let source = layer.components[name] else { continue }
                do {
                    guard let original = definition(name) else {
                        throw LoomComponentContracts.failure("Unknown component \(name). Read the contracts with loom docs skins.")
                    }
                    guard let contract = contracts[name] else {
                        let replacement = try legacy(name, source)
                        if let ready = prepared { prepared = try ready.appending(replacement) }
                        text = text.appending(replacement, declaring: name)
                        continue
                    }
                    guard let version = layer.versions[name] else {
                        throw LoomComponentContracts.failure("Name the contract version of \(name) in manifest.contracts (the app has \(contract.version))")
                    }
                    guard version == contract.version else {
                        throw LoomComponentContracts.failure("\(name) implements contract version \(version), the app has \(contract.version)")
                    }
                    guard !contract.protected || layer.official else {
                        throw LoomComponentContracts.failure("\(name) frames protected screens, so only official skins implement it")
                    }
                    let resolved = try LoomComponentContracts.implementation(source, contract: original, base: current[name] ?? original)
                    if checks {
                        let candidate = try parsed(prepared, text).appending(resolved)
                        probes += 1
                        try LoomComponentContracts.check(contract, prelude: candidate)
                        if contract.protected {
                            let protectedCandidate = try parsed(protectedPrepared, protectedText).appending(resolved)
                            probes += 1
                            try LoomComponentContracts.check(contract, prelude: protectedCandidate)
                            protectedPrepared = protectedCandidate
                        }
                        prepared = candidate
                    } else {
                        let candidate = try prepared?.appending(resolved)
                        if contract.protected, let ready = protectedPrepared { protectedPrepared = try ready.appending(resolved) }
                        prepared = candidate
                    }
                    text = text.appending(resolved, declaring: name)
                    if contract.protected {
                        protectedText = protectedText.appending(resolved, declaring: name)
                        protectedChanged = true
                    }
                    current[name] = resolved
                    implementations[name] = layer.id
                } catch {
                    failures[prefix + name] = String(describing: error)
                }
            }
        }
        return LoomSkinComposition(prelude: text.text, protectedPrelude: protectedChanged ? protectedText.text : nil, failures: failures, implementations: implementations,
                                   probes: probes, preludeParses: preludeParses)
    }
}
