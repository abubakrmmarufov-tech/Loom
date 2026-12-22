import LoomCore

extension Codegen {
    func closure(_ expression: ExprAST, in scope: Scope) -> (expression: ExprAST, scope: Scope)? {
        if case .lambda = expression { return (expression, scope) }
        guard case let .ident(name, _) = expression else { return nil }
        return closure(named: name, in: scope)
    }

    func closure(named name: String, in scope: Scope) -> (expression: ExprAST, scope: Scope)? {
        guard let (body, caller) = scope.lookupParam(name), case .lambda = body else { return nil }
        return (body, caller)
    }

    mutating func emitHigherOrder(_ name: String, _ args: [ExprAST], _ scope: Scope, _ code: inout [Instr], loc: Location) throws {
        let symbol = modules?.symbol(name, module: scope.module) ?? name
        guard let function = pureDeclaration(symbol), let types = file.functionTypes[symbol],
              function.params.count == args.count else { throw error("wrong number of arguments for \(name)", loc) }
        let generics = try genericBindings(types, parameters: function.params, arguments: args, scope: scope, loc: loc)
        var boundClosures: [String: (ExprAST, Scope)] = [:]
        var values: [ExprAST] = []
        var names: [String] = []
        for (parameter, argument) in zip(function.params, args) {
            if let annotation = types.parameters[parameter] {
                if annotation == .named("fn") {
                    guard let closure = closure(argument, in: scope) else { throw error("\(parameter) expects a closure", loc) }
                    boundClosures[parameter] = (closure.expression, closure.scope)
                    continue
                }
                try requireType(argument, substitute(annotation, generics: types.generics, bindings: generics), scope: scope, loc: loc)
            }
            values.append(argument)
            names.append(parameter)
        }
        let declaration = Scope(parent: nil, module: modules?.origins[symbol] ?? 0)
        let unbound = types.generics.subtracting(generics.keys)
        let lets = (file.funcBindings[symbol] ?? []).map { binding -> PureBinding in
            let type = binding.type.flatMap { substitute($0, generics: unbound, bindings: [:]) == $0 ? substitute($0, generics: types.generics, bindings: generics) : nil }
            return PureBinding(name: binding.name, type: type, value: binding.value, loc: binding.loc)
        }
        try emitScopedCall(values, parameters: names, body: function.body, lets: lets, caller: scope, closureScope: declaration, bindings: boundClosures, code: &code, loc: loc)
    }

    mutating func emitScopedCall(_ args: [ExprAST], parameters: [String], body: ExprAST, lets: [PureBinding] = [], caller: Scope, closureScope: Scope, bindings: [String: (ExprAST, Scope)], code: inout [Instr], loc: Location) throws {
        guard expansionDepth < 32, caller.localCount + Int32(EachOp.map.frame) <= Self.maxLocals else { throw error("closure expands too deeply", loc) }
        expansionDepth += 1
        defer { expansionDepth -= 1 }
        let frame = Scope(parent: closureScope)
        frame.localCount = caller.localCount
        frame.bindLocal("$arguments")
        frame.localCount = caller.localCount + Int32(EachOp.map.frame)
        let bodyScope = Scope(parent: frame)
        bodyScope.params = bindings
        for (index, name) in parameters.enumerated() {
            bodyScope.params[name] = (.index(.ident("$arguments", loc), .literal(.int(index))), frame)
            bodyScope.localTypes[name] = typeOf(args[index], caller)
        }
        for arg in args { try emit(arg, caller, &code) }
        code.append(.makeList(UInt16(args.count)))
        code.append(.makeList(1))
        let ref = try lets.isEmpty ? exprRef(body, bodyScope) : framedExprRef(lets, body: body, scope: bodyScope, loc: loc)
        noteLambda(ref, "closure call", loc, module: caller.module)
        code.append(.each(.map, ref, UInt8(caller.localCount)))
        code.append(.push(.int(0)))
        code.append(.index)
    }

    private mutating func framedExprRef(_ lets: [PureBinding], body: ExprAST, scope: Scope, loc: Location) throws -> Int32 {
        let size = Int(scope.localCount) + lets.count
        guard size <= 64 else { throw error("closure expands too deeply", loc) }
        var code: [Instr] = [.frame(UInt8(size))]
        do {
            try emitPureBindings(lets[...], body: body, resultType: nil, generics: [], scope: scope, loc: loc, code: &code)
        } catch let error as CompileError {
            throw Self.located(error, in: scope.module, of: modules)
        }
        return internExpr(code)
    }
}
