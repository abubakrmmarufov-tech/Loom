import Foundation
import LoomCore

private struct ModuleFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

struct ModuleImport {
    let path: String
    let alias: String?
    let loc: Location
}

package final class ModuleParseCache {
    private struct Entry {
        let input: LoomModuleSource
        let file: FileAST
        let size: Int

        func matches(_ input: LoomModuleSource) -> Bool {
            LoomCompiler.identicalSource(self.input.id, input.id)
        }
    }

    private let lock = NSLock()
    private var entries: [Entry] = []

    package init() {}

    func parse(_ input: LoomModuleSource, using parseModule: (String) throws -> FileAST = FileAST.parseModule) throws -> FileAST {
        let sourceSize = input.text.utf8.count
        let idSize = input.id.utf8.count
        guard sourceSize <= 128 * 1024, idSize <= 1024 else { return try parseModule(input.text) }

        lock.lock()
        if let index = entries.firstIndex(where: { $0.matches(input) }),
           LoomCompiler.identicalSource(entries[index].input.text, input.text) {
            let entry = entries.remove(at: index)
            entries.append(entry)
            lock.unlock()
            return entry.file
        }
        lock.unlock()

        let file = try parseModule(input.text)
        let size = sourceSize + idSize
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll { $0.matches(input) }
        var retainedBytes = entries.reduce(size) { $0 + $1.size }
        while entries.count >= 16 || retainedBytes > 512 * 1024 {
            retainedBytes -= entries.removeFirst().size
        }
        entries.append(Entry(input: input, file: file, size: size))
        return file
    }
}

struct ModuleGraph {
    static let sourceLimit = 1_048_576
    static let totalLimit = 4 * sourceLimit

    var visible: [Int: [String: String]] = [:]
    var visibleTypes: [Int: [String: String]] = [:]
    var origins: [String: Int] = [:]
    var sources: [Int: String] = [:]
    var imports: [Int: Set<String>] = [:]
    var constants: [String: (ExprAST, Location)] = [:]
    var orderedConstants: [String] = []
    var prelude: [String: ComponentAST] = [:]

    func symbol(_ name: String, module: Int) -> String {
        visible[module]?[name] ?? (module == 0 ? name : "@\(module).\(name)")
    }

    func typeSymbol(_ name: String, module: Int) -> String {
        visibleTypes[module]?[name] ?? name
    }

    static let preludeModule = -1

    func preludeConstant(_ name: String) -> String? {
        visible[ModuleGraph.preludeModule]?[name]
    }

    mutating func addPreludeConstants(_ entries: [(name: String, value: ExprAST, loc: Location)]) {
        var added: [String] = []
        for entry in entries {
            let key = "@prelude.\(entry.name)"
            constants[key] = (entry.value, entry.loc)
            origins[key] = ModuleGraph.preludeModule
            visible[ModuleGraph.preludeModule, default: [:]][entry.name] = key
            added.append(key)
            for module in [0] + Array(sources.keys) where visible[module]?[entry.name] == nil {
                visible[module, default: [:]][entry.name] = key
            }
        }
        orderedConstants = added + orderedConstants
    }

    struct Linker {
        let resolver: LoomModuleResolver
        var graph = ModuleGraph()
        var ids: [String: Int] = [:]
        var stack: [String] = []
        var loaded: [Int: (symbols: [String: String], types: [String: String])] = [:]
        var entry: FileAST
        var parseModule: ((LoomModuleSource) throws -> FileAST)?
        var totalBytes = 0
        var edges = 0
        var texts: [String] = []

        mutating func link(rootID: String?) throws -> (FileAST, ModuleGraph) {
            if let rootID { stack.append(rootID) }
            let root = entry
            try connect(root, id: 0, sourceID: rootID)
            return (entry, graph)
        }

        private func remap(_ type: LoomType, table: [String: String], generics: Set<String> = []) -> LoomType {
            switch type {
            case let .named(name):
                if !generics.isEmpty, generics.contains(name) { return type }
                return .named(table[name] ?? name)
            case let .list(element):
                return .list(remap(element, table: table, generics: generics))
            case let .dictionary(key, value):
                return .dictionary(remap(key, table: table, generics: generics), remap(value, table: table, generics: generics))
            case let .optional(wrapped):
                return .optional(remap(wrapped, table: table, generics: generics))
            case .null, .unknown:
                return type
            }
        }

        private func remap(_ decl: TypeDeclaration, table: [String: String]) -> TypeDeclaration {
            let shape: TypeDeclaration.Shape
            switch decl.shape {
            case let .record(fields):
                shape = .record(fields.mapValues { remap($0, table: table) })
            case let .enumeration(cases):
                shape = .enumeration(cases)
            }
            let payloads = decl.payloads.mapValues { remap($0, table: table) }
            return TypeDeclaration(shape: shape, loc: decl.loc, payloads: payloads, orderedCases: decl.orderedCases)
        }

        private func remap(_ view: ViewAST, table: [String: String]) -> ViewAST {
            switch view {
            case let .local(name, expr, loc, type):
                return .local(name, expr, loc, type.map { remap($0, table: table) })
            case let .conditional(cond, then, otherwise):
                return .conditional(cond, then.map { remap($0, table: table) }, otherwise?.map { remap($0, table: table) })
            case let .forEach(item, index, items, key, body, modifiers, loc):
                return .forEach(item: item, index: index, items: items, key: key, body: body.map { remap($0, table: table) }, modifiers: modifiers, loc: loc)
            case let .inlineFor(item, index, items, body, loc):
                return .inlineFor(item: item, index: index, items: items, body: body.map { remap($0, table: table) }, loc: loc)
            case let .call(name, args, children, trailing, modifiers, loc):
                let remappedModifiers = modifiers.map { modifier in
                    var copy = modifier
                    copy.views = modifier.views?.map { remap($0, table: table) }
                    return copy
                }
                return .call(name: name, args: args, children: children?.map { remap($0, table: table) }, trailingAction: trailing, modifiers: remappedModifiers, loc: loc)
            case let .slot(name, args, fallback, loc):
                return .slot(name, args, fallback?.map { remap($0, table: table) }, loc)
            case .content:
                return .content
            }
        }

        mutating func connect(_ file: FileAST, id: Int, sourceID: String?) throws {
            var own: [String: String] = [:]
            let singleCalls = id == 0 ? [:] : file.actionFunctions.filter { $0.value.isSingleCall }
            let functionNames = file.functions.map(\.name) + Array(singleCalls.keys)
            let declarations = file.components.values.map { ($0.name, $0.loc) } + file.functions.map { ($0.name, $0.loc) }
                + singleCalls.values.map { ($0.name, $0.loc) } + file.state.map { ($0.0, $0.2) }
            for (name, loc) in declarations.sorted(by: { ($0.0, $0.1.offset) < ($1.0, $1.1.offset) }) {
                let linked = id == 0 ? name : "@\(id).\(name)"
                guard own.updateValue(linked, forKey: name) == nil || id == 0 else {
                    throw CompileError(message: "duplicate declaration \(name)", line: loc.line, column: loc.column, file: sourceID)
                }
                graph.origins[linked] = id
            }
            var ownTypes: [String: String] = [:]
            for name in file.types.keys.sorted() {
                let linked = id == 0 ? name : "@\(id).\(name)"
                ownTypes[name] = linked
            }
            var visible = own
            var visibleTypes = ownTypes
            for dependency in file.moduleImports {
                do {
                    let exports = try load(dependency.path, importer: sourceID)
                    for (name, linked) in exports.symbols.sorted(by: { $0.key < $1.key }) {
                        let exposed = dependency.alias.map { "\($0).\(name)" } ?? name
                        guard visible.updateValue(linked, forKey: exposed) == nil else {
                            throw ModuleFailure("duplicate imported declaration \(exposed)")
                        }
                    }
                    for (name, linked) in exports.types.sorted(by: { $0.key < $1.key }) {
                        let exposed = dependency.alias.map { "\($0).\(name)" } ?? name
                        guard visibleTypes.updateValue(linked, forKey: exposed) == nil else {
                            throw ModuleFailure("duplicate imported type \(exposed)")
                        }
                        if id == 0, let decl = entry.types[linked] {
                            guard entry.types[exposed] == nil else {
                                throw ModuleFailure("duplicate imported type \(exposed)")
                            }
                            entry.types[exposed] = decl
                        }
                    }
                } catch let error as CompileError where error.file != nil {
                    throw error
                } catch {
                    throw CompileError(message: "\(dependency.path): \(error)", line: dependency.loc.line,
                                       column: dependency.loc.column, file: id == 0 ? nil : sourceID)
                }
            }
            graph.visible[id] = visible
            graph.visibleTypes[id] = visibleTypes
            graph.imports[id] = file.imports
            loaded[id] = (own, ownTypes)
            guard id != 0 else { return }
            for (name, decl) in file.types {
                guard let key = ownTypes[name] else { continue }
                entry.types[key] = remap(decl, table: visibleTypes)
            }
            for (name, component) in file.components {
                guard let key = own[name] else { continue }
                var remapped = component
                remapped.paramTypes = component.paramTypes.mapValues { remap($0, table: visibleTypes) }
                remapped.body = component.body.map { remap($0, table: visibleTypes) }
                entry.components[key] = remapped
            }
            for function in file.functions {
                guard let key = own[function.name] else { continue }
                entry.functions.append((key, function.params, function.body, function.loc))
                if let bindings = file.funcBindings[function.name] {
                    let generics = file.functionTypes[function.name]?.generics ?? []
                    entry.funcBindings[key] = bindings.map {
                        PureBinding(name: $0.name, type: $0.type.map { remap($0, table: visibleTypes, generics: generics) }, value: $0.value, loc: $0.loc)
                    }
                }
            }
            for (name, action) in singleCalls {
                guard let key = own[name] else { continue }
                entry.actionFunctions[key] = action
            }
            for name in functionNames {
                guard let key = own[name] else { continue }
                let types = file.functionTypes[name]
                let generics = types?.generics ?? []
                if let types {
                    entry.functionTypes[key] = FunctionTypes(
                        parameters: types.parameters.mapValues { remap($0, table: visibleTypes, generics: generics) },
                        result: types.result.map { remap($0, table: visibleTypes, generics: generics) },
                        generics: generics
                    )
                }
            }
            for (name, expr, loc) in file.state {
                guard let key = own[name] else { continue }
                graph.constants[key] = (expr, loc)
                graph.orderedConstants.append(key)
            }
        }

        mutating func load(_ path: String, importer: String?) throws -> (symbols: [String: String], types: [String: String]) {
            edges += 1
            guard edges <= 256, stack.count < 32 else { throw ModuleFailure("too many module imports") }
            let input: LoomModuleSource
            let builtinPath = LoomBuiltinModules.isBuiltin(path)
            if builtinPath {
                guard let builtin = LoomBuiltinModules.source(path) else {
                    throw ModuleFailure("unknown built-in module \(path) (\((LoomBuiltinModules.names + LoomBuiltinModules.hostNames).joined(separator: ", ")))")
                }
                input = builtin
            } else {
                guard path.utf8.count <= 512, (path.hasPrefix("./") || path.hasPrefix("../")), path.hasSuffix(".loom"),
                      !path.contains("\\"), !path.unicodeScalars.contains(where: { $0.value < 32 }) else {
                    throw ModuleFailure("expected a relative .loom module path or a built-in loom: module")
                }
                input = try resolver(path, importer)
            }
            guard !stack.contains(input.id) else { throw ModuleFailure("module import cycle: " + (stack + [input.id]).joined(separator: " → ")) }
            if let id = ids[input.id], let exports = loaded[id] { return exports }
            let size = input.text.utf8.count
            totalBytes += size
            guard ids.count < 64, size <= ModuleGraph.sourceLimit, totalBytes <= ModuleGraph.totalLimit else {
                throw ModuleFailure("module source limit exceeded")
            }
            let id = ids.count + 1
            ids[input.id] = id
            texts.append(input.text)
            graph.sources[id] = input.id
            stack.append(input.id)
            defer { stack.removeLast() }
            let file: FileAST
            do {
                if builtinPath {
                    file = try LoomBuiltinModules.parsed(input)
                } else if let parseModule {
                    file = try parseModule(input)
                } else {
                    file = try FileAST.parseModule(input.text)
                }
            } catch var error as CompileError {
                error.file = input.id
                throw error
            }
            try connect(file, id: id, sourceID: input.id)
            return loaded[id] ?? ([:], [:])
        }
    }
}

extension ActionFuncAST {
    var isSingleCall: Bool {
        guard !isAsync, body.count == 1 else { return false }
        switch body[0] {
        case .host, .callAction: return true
        default: return false
        }
    }
}

extension FileAST {
    static func parseModule(_ source: String) throws -> FileAST {
        var lexer = Lexer(source, offsetBase: LoomCompiler.preludeBase)
        var parser = Parser(try lexer.documentTokens())
        let file = try parser.file()
        guard file.isModule else { throw ModuleFailure("modules may declare types, enums, components, functions and let constants") }
        return file
    }

    var isModule: Bool {
        roots.isEmpty && handlers.isEmpty && sources.isEmpty && meta.isEmpty && requirements.isEmpty && shaders.isEmpty && voxels.isEmpty && gameAssets.isEmpty && title.isEmpty
            && state.allSatisfy { constantNames.contains($0.0) }
            && (!components.isEmpty || !functions.isEmpty || actionFunctions.values.contains { $0.isSingleCall }
                || !state.isEmpty || !types.isEmpty || !moduleImports.isEmpty)
    }
}

extension Codegen {
    mutating func emitModuleConstant(_ name: String, scope: Scope, code: inout [LoomCore.Instr]) throws -> Bool {
        guard let modules else { return false }
        return try emitModuleConstant(key: modules.symbol(name, module: scope.module), name: name, code: &code)
    }

    mutating func emitPreludeConstant(_ name: String, loc: Location, scope: Scope, code: inout [LoomCore.Instr]) throws -> Bool {
        guard loc.offset >= LoomCompiler.preludeBase, scope.module == 0, let key = modules?.preludeConstant(name), !scope.declaresOwn(name) else { return false }
        return try emitModuleConstant(key: key, name: name, code: &code)
    }

    private mutating func emitModuleConstant(key: String, name: String, code: inout [LoomCore.Instr]) throws -> Bool {
        guard let modules else { return false }
        if let value = moduleValues[key] {
            code.append(.push(value))
            return true
        }
        guard let (expression, loc) = modules.constants[key] else { return false }
        guard constantStack.count < 64, constantStack.insert(key).inserted else { throw error("module constant cycle at \(name)", loc) }
        defer { constantStack.remove(key) }
        emittedModuleConstant = true
        try emit(expression, Scope(parent: nil, module: modules.origins[key] ?? 0), &code)
        return true
    }
}

extension LoomCompiler {
    public static func isModuleSource(_ source: String) -> Bool {
        var lexer = Lexer(source)
        guard let tokens = try? lexer.tokens() else { return false }
        var parser = Parser(tokens)
        return (try? parser.file().isModule) == true
    }
}
