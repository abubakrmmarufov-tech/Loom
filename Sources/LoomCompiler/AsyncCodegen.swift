import LoomCore

extension ExprAST {
    var containsAwait: Bool {
        switch self {
        case .awaitCall:
            return true
        case .literal, .ident, .binding, .enumCase:
            return false
        case let .interpolation(parts), let .list(parts):
            return parts.contains(where: \.containsAwait)
        case let .record(fields):
            return fields.contains { $0.1.containsAwait }
        case let .unary(_, x):
            return x.containsAwait
        case let .binary(_, a, b):
            return a.containsAwait || b.containsAwait
        case let .ternary(c, a, b):
            return c.containsAwait || a.containsAwait || b.containsAwait
        case let .field(b, _, _):
            return b.containsAwait
        case let .index(b, i):
            return b.containsAwait || i.containsAwait
        case let .call(_, args, _):
            return args.contains(where: \.containsAwait)
        case let .lambda(_, b, _):
            return b.containsAwait
        }
    }
}

extension Codegen {
    struct CPSContext {
        var nextAction: Int32 = -1
        var catchAction: Int32 = -1
        var catchLocal: Int32 = -1
        var animDuration: Int32 = 0
        var returnTarget: Int32 = -1
        var returnLocal: Int32 = -1
        var helperDepth = 0
        var inTimer = false
        var mutationChecked = false
    }

    func needsCPS(_ stmts: [StmtAST]) -> Bool {
        for s in stmts {
            if stmtNeedsCPS(s) { return true }
        }
        return false
    }

    func stmtNeedsCPS(_ s: StmtAST) -> Bool {
        switch s {
        case .awaitStmt, .forEach, .tryCatch, .callAction, .returnStmt:
            return true
        case let .local(_, e, _, _, _), let .assign(_, e, _), let .compound(_, _, e, _), let .append(_, e, _), let .remove(_, e, _):
            return containsAwait(e)
        case let .setIndex(_, i, e, _):
            return containsAwait(i) || containsAwait(e)
        case let .setField(_, i, _, e, _):
            return i.map(containsAwait) == true || containsAwait(e)
        case let .emit(_, args), let .host(_, args, _):
            return args.contains(where: containsAwait)
        case let .animate(_, inner):
            return needsCPS(inner)
        case let .ifElse(c, t, o):
            return containsAwait(c) || needsCPS(t) || needsCPS(o)
        case let .timer(_, key, delay, _, body, _):
            return containsAwait(delay) || key.map(containsAwait) == true || needsCPS(body)
        case .toggle, .cancelTimer:
            return false
        }
    }

    func containsAwait(_ e: ExprAST) -> Bool { e.containsAwait }

    mutating func nextTemp(_ prefix: String) -> String {
        let n = asyncTempCounter
        asyncTempCounter += 1
        return "$\(prefix)\(n)"
    }

    mutating func lowerOperands(_ operands: [ExprAST]) throws -> ([StmtAST], [ExprAST]) {
        guard let lastAwait = operands.lastIndex(where: containsAwait) else { return ([], operands) }
        var steps: [StmtAST] = []
        var values: [ExprAST] = []
        for (index, operand) in operands.enumerated() {
            let (prelude, value) = try lowerExpr(operand)
            steps += prelude
            if index < lastAwait {
                switch value {
                case .literal, .enumCase:
                    values.append(value)
                case let .ident(name, _) where name.hasPrefix("$"):
                    values.append(value)
                default:
                    let loc = Location(line: 0, column: 0)
                    let temporary = nextTemp("operand")
                    loweredExpressions[temporary] = operand
                    steps.append(.local(temporary, value, mutable: false, loc))
                    values.append(.ident(temporary, loc))
                }
            } else {
                values.append(value)
            }
        }
        return (steps, values)
    }

    mutating func lowerAwaitArguments(_ args: [ExprAST], _ timeout: ExprAST?) throws -> ([StmtAST], [ExprAST], ExprAST?) {
        guard let timeout else {
            let (steps, values) = try lowerOperands(args)
            return (steps, values, nil)
        }
        let (steps, values) = try lowerOperands(args + [timeout])
        return (steps, Array(values.dropLast()), values.last)
    }

    mutating func lowerExpr(_ e: ExprAST) throws -> ([StmtAST], ExprAST) {
        guard containsAwait(e) else { return ([], e) }
        switch e {
        case let .awaitCall(name, args, timeout, loc):
            let (steps, loweredArgs, loweredTimeout) = try lowerAwaitArguments(args, timeout)
            var pre = steps
            let tmp = nextTemp("aw")
            pre.append(.local(tmp, .awaitCall(name: name, args: loweredArgs, timeout: loweredTimeout, loc: loc), mutable: false, loc))
            return (pre, .ident(tmp, loc))
        case let .binary(op, a, b) where (op == .and || op == .or || op == .coalesce) && containsAwait(b):
            let (preA, aPure) = try lowerExpr(a)
            let loc = Location(line: 0, column: 0)
            let tmp = nextTemp("sc")
            loweredExpressions[tmp] = e
            var pre = preA
            pre.append(.local(tmp, aPure, mutable: true, loc))
            let cond: ExprAST
            switch op {
            case .and: cond = .ident(tmp, loc)
            case .or: cond = .unary(.not, .ident(tmp, loc))
            case .coalesce: cond = .binary(.eq, .ident(tmp, loc), .literal(.null))
            default: cond = .literal(.bool(false))
            }
            pre.append(.ifElse(cond, [.assign(tmp, b, loc)], []))
            return (pre, .ident(tmp, loc))
        case let .ternary(c, a, b) where containsAwait(a) || containsAwait(b):
            let (preC, cPure) = try lowerExpr(c)
            let loc = Location(line: 0, column: 0)
            let tmp = nextTemp("sc")
            var pre = preC
            pre.append(.local(tmp, .literal(.null), mutable: true, loc))
            pre.append(.ifElse(cPure, [.assign(tmp, a, loc)], [.assign(tmp, b, loc)]))
            return (pre, .ident(tmp, loc))
        case let .lambda(_, _, loc):
            throw error("await is not allowed inside a lambda", loc)
        case let .unary(op, x):
            let (p, lx) = try lowerExpr(x)
            return (p, .unary(op, lx))
        case let .binary(op, a, b):
            let (steps, values) = try lowerOperands([a, b])
            return (steps, .binary(op, values[0], values[1]))
        case let .ternary(c, a, b):
            let (pc, lc) = try lowerExpr(c)
            return (pc, .ternary(lc, a, b))
        case let .field(base, name, fieldLoc):
            let (p, lb) = try lowerExpr(base)
            return (p, .field(lb, name, fieldLoc))
        case let .index(base, idx):
            let (steps, values) = try lowerOperands([base, idx])
            return (steps, .index(values[0], values[1]))
        case let .interpolation(parts):
            let (steps, values) = try lowerOperands(parts)
            return (steps, .interpolation(values))
        case let .list(items):
            let (steps, values) = try lowerOperands(items)
            return (steps, .list(values))
        case let .record(fields):
            let (steps, values) = try lowerOperands(fields.map { $0.1 })
            return (steps, .record(Array(zip(fields.map { $0.0 }, values))))
        case let .call(name, args, loc):
            let (steps, values) = try lowerOperands(args)
            return (steps, .call(name, values, loc))
        case .literal, .ident, .binding, .enumCase:
            return ([], e)
        }
    }

    mutating func makeAction(_ rawOps: [ActionOp], animDuration: Int32, exclusive: Bool = false) -> Action {
        if animDuration > 0 && !rawOps.isEmpty {
            if rawOps.count == 1, case .jump = rawOps[0] {
                return Action(ops: rawOps, exclusive: exclusive)
            }
            return Action(ops: [.animate(duration: animDuration, ops: rawOps)], exclusive: exclusive)
        }
        return Action(ops: rawOps, exclusive: exclusive)
    }

    struct CPSWorkItem {
        let action: Int32
        let statements: ArraySlice<StmtAST>
        let scope: Scope
        let context: CPSContext
    }

    func isAwaitGroup(_ name: String) -> Bool {
        (name == "all" || name == "race") && resolvedActionFunctions[name] == nil
    }

    mutating func awaitGroup(_ name: String, args: [ExprAST], timeout: ExprAST?, result: Int32, resume: Int32, scope: Scope, context: CPSContext, loc: Location) throws -> ActionOp {
        guard (2...8).contains(args.count) else { throw error("await \(name) takes two to eight library async calls", loc) }
        let branches = try args.map { branch in
            guard case let .call(function, args, callLocation) = branch, function.contains("."), !args.contains(where: containsAwait) else {
                throw error("expected a library async call in await \(name)", loc)
            }
            let index = try hostFunction(function, args.count, kind: .async, callLocation, module: scope.module)
            return LoomAwaitBranch(function: index, args: try args.map { try exprRef($0, scope) })
        }
        let timeoutRef = try timeout.map { try exprRef($0, scope) } ?? -1
        return .awaitGroup(race: name == "race", branches: branches, timeout: timeoutRef, resultLocal: result, resume: resume, catchLocal: context.catchLocal, onError: context.catchAction)
    }

    static let maxGeneratedActions = 4096

    mutating func reserveAction() throws -> Int32 {
        guard generatedActionCount < Self.maxGeneratedActions else {
            throw error("more than \(Self.maxGeneratedActions) generated actions", nil)
        }
        generatedActionCount += 1
        actions.append(Action(ops: []))
        return Int32(actions.count - 1)
    }

    mutating func addCPSAction(_ ops: [ActionOp], animDuration: Int32) throws -> Int32 {
        let action = try reserveAction()
        actions[Int(action)] = makeAction(ops, animDuration: animDuration)
        return action
    }

    mutating func enqueueAction(_ statements: ArraySlice<StmtAST>, _ scope: Scope, _ ctx: CPSContext) throws -> Int32 {
        let action = try reserveAction()
        pendingCPSActions.append(CPSWorkItem(action: action, statements: statements, scope: scope, context: ctx))
        return action
    }

    private func writesLocal(_ op: ActionOp) -> Bool {
        switch op {
        case .setLocal: return true
        case let .animate(_, body): return body.contains(where: writesLocal)
        case let .ifElse(_, then, otherwise): return then.contains(where: writesLocal) || otherwise.contains(where: writesLocal)
        default: return false
        }
    }

    mutating func compileAsyncAction(_ stmts: [StmtAST], _ scope: Scope, exclusive: Bool) throws -> Int32 {
        let entry = try enqueueAction(stmts[...], scope, CPSContext())
        while let item = pendingCPSActions.popLast() {
            let ops = try compileCPSRaw(item.statements, item.scope, item.context)
            let action = makeAction(ops, animDuration: item.context.animDuration, exclusive: item.action == entry && exclusive)
            if item.action == entry && !action.usesV7 && ops.contains(where: writesLocal) {
                let body = try addCPSAction(ops, animDuration: item.context.animDuration)
                actions[Int(entry)] = Action(ops: [.jump(action: body)])
            } else {
                actions[Int(item.action)] = action
            }
        }
        return entry
    }

    mutating func compileTail(_ tail: ArraySlice<StmtAST>, _ scope: Scope, _ ctx: CPSContext) throws -> Int32 {
        guard !tail.isEmpty else { return ctx.nextAction }
        return try enqueueAction(tail, scope, ctx)
    }

    mutating func compileLowered(_ steps: [StmtAST], _ scope: Scope, _ tail: ArraySlice<StmtAST>, _ ctx: CPSContext, mutationChecked: Bool = false) throws -> [ActionOp] {
        var inner = ctx
        inner.mutationChecked = mutationChecked
        inner.nextAction = try compileTail(tail, scope, ctx)
        return try compileCPSRaw(steps[...], Scope(parent: scope), inner)
    }

    mutating func compileLoweredLocal(_ name: String, _ mutable: Bool, _ declaredType: LoomType?, _ steps: [StmtAST], _ value: ExprAST, _ scope: Scope, _ tail: ArraySlice<StmtAST>, _ ctx: CPSContext, _ loc: Location) throws -> [ActionOp] {
        guard scope.localCount < Self.maxLocals else { throw error("more than \(Self.maxLocals) locals in scope", loc) }
        let after = Scope(parent: scope)
        after.bindLocal(name, mutable: mutable, isLet: !mutable)
        if let declaredType { after.localTypes[name] = declaredType }
        var inner = ctx
        inner.nextAction = try compileTail(tail, after, ctx)
        let working = Scope(parent: scope)
        let destination = nextTemp("result")
        working.bindLocal(destination, mutable: true)
        return try compileCPSRaw((steps + [.assign(destination, value, loc)])[...], working, inner)
    }

    mutating func compileCPSRaw(_ stmts: ArraySlice<StmtAST>, _ scope: Scope, _ ctx: CPSContext) throws -> [ActionOp] {
        var ops: [ActionOp] = []
        var scope = scope
        var tail = stmts
        while let s = tail.popFirst() {
            if !ctx.mutationChecked { try checkStateMutation(s, scope: scope) }
            switch s {
            case let .local(name, .awaitCall(fnName, args, timeout, callLoc), mutable, loc, declaredType):
                guard !ctx.inTimer else { throw error("await is not allowed in a timer", callLoc) }
                let declaredType = linkedType(declaredType, scope)
                if let declaredType { try validateType(declaredType, loc) }
                if args.contains(where: containsAwait) || timeout.map(containsAwait) == true {
                    let (pre, loweredArgs, loweredTimeout) = try lowerAwaitArguments(args, timeout)
                    let call = ExprAST.awaitCall(name: fnName, args: loweredArgs, timeout: loweredTimeout, loc: callLoc)
                    ops += try compileLoweredLocal(name, mutable, declaredType, pre, call, scope, tail, ctx, loc)
                    return ops
                }
                guard scope.localCount < Self.maxLocals else { throw error("more than \(Self.maxLocals) locals in scope", loc) }
                let inner = Scope(parent: scope)
                let resSlot = inner.localCount
                inner.bindLocal(name, mutable: mutable, isLet: !mutable)
                if let declaredType { inner.localTypes[name] = declaredType }
                if isAwaitGroup(fnName) {
                    let resume = try compileTail(tail, inner, ctx)
                    ops.append(try awaitGroup(fnName, args: args, timeout: timeout, result: resSlot, resume: resume, scope: scope, context: ctx, loc: callLoc))
                    return ops
                }
                if fnName.contains(".") {
                    let fnIdx = try hostFunction(fnName, args.count, kind: .async, callLoc, module: scope.module)
                    let argRefs = try args.map { try exprRef($0, scope) }
                    let timeoutRef = try timeout.map { try exprRef($0, scope) } ?? -1
                    let resumeIdx = try compileTail(tail, inner, ctx)
                    ops.append(.awaitHost(function: fnIdx, args: argRefs, timeout: timeoutRef, resultLocal: resSlot, resume: resumeIdx, catchLocal: ctx.catchLocal, onError: ctx.catchAction))
                    return ops
                }
                if timeout != nil { throw error("timeout: applies to library async functions", callLoc) }
                ops += try inlineActionCall(name: fnName, args: args, resultSlot: resSlot, afterScope: inner, tail: tail, callerScope: scope, ctx: ctx, loc: callLoc, awaited: true)
                return ops

            case let .awaitStmt(fnName, args, timeout, loc):
                guard !ctx.inTimer else { throw error("await is not allowed in a timer", loc) }
                if args.contains(where: containsAwait) || timeout.map(containsAwait) == true {
                    let (pre, loweredArgs, loweredTimeout) = try lowerAwaitArguments(args, timeout)
                    let call = StmtAST.awaitStmt(name: fnName, args: loweredArgs, timeout: loweredTimeout, loc: loc)
                    ops += try compileLowered(pre + [call], scope, tail, ctx)
                    return ops
                }
                if isAwaitGroup(fnName) {
                    let resume = try compileTail(tail, scope, ctx)
                    ops.append(try awaitGroup(fnName, args: args, timeout: timeout, result: -1, resume: resume, scope: scope, context: ctx, loc: loc))
                    return ops
                }
                if fnName.contains(".") {
                    let fnIdx = try hostFunction(fnName, args.count, kind: .async, loc, module: scope.module)
                    let argRefs = try args.map { try exprRef($0, scope) }
                    let timeoutRef = try timeout.map { try exprRef($0, scope) } ?? -1
                    let resumeIdx = try compileTail(tail, scope, ctx)
                    ops.append(.awaitHost(function: fnIdx, args: argRefs, timeout: timeoutRef, resultLocal: -1, resume: resumeIdx, catchLocal: ctx.catchLocal, onError: ctx.catchAction))
                    return ops
                }
                if timeout != nil { throw error("timeout: applies to library async functions", loc) }
                ops += try inlineActionCall(name: fnName, args: args, resultSlot: -1, afterScope: scope, tail: tail, callerScope: scope, ctx: ctx, loc: loc, awaited: true)
                return ops

            case let .callAction(fnName, args, loc):
                if args.contains(where: containsAwait) {
                    let (pre, loweredArgs) = try lowerOperands(args)
                    ops += try compileLowered(pre + [.callAction(name: fnName, args: loweredArgs, loc: loc)], scope, tail, ctx)
                    return ops
                }
                ops += try inlineActionCall(name: fnName, args: args, resultSlot: -1, afterScope: scope, tail: tail, callerScope: scope, ctx: ctx, loc: loc, awaited: false)
                return ops

            case let .returnStmt(expr, loc):
                if let e = expr {
                    guard ctx.helperDepth > 0 else { throw error("only functions can return a value", loc) }
                    if containsAwait(e) {
                        let (pre, pe) = try lowerExpr(e)
                        ops += try compileCPSRaw((pre + [.returnStmt(pe, loc)])[...], scope, ctx)
                        return ops
                    }
                    if ctx.returnLocal >= 0 {
                        ops.append(.setLocal(index: ctx.returnLocal, expr: try exprRef(e, scope)))
                    }
                }
                if ctx.returnTarget >= 0 {
                    ops.append(.jump(action: ctx.returnTarget))
                }
                return ops

            case let .local(name, e, mutable, loc, declaredType):
                let declaredType = linkedType(declaredType, scope)
                if let declaredType {
                    try validateType(declaredType, loc)
                    if !containsAwait(e) { try requireType(e, declaredType, scope: scope, loc: loc) }
                }
                if let target = closure(e, in: scope) {
                    guard !mutable else { throw error("a closure needs an immutable let binding", loc) }
                    let inner = Scope(parent: scope)
                    inner.params[name] = (target.expression, target.scope)
                    inner.lets.insert(name)
                    scope = inner
                    continue
                }
                if containsAwait(e) {
                    let (pre, pe) = try lowerExpr(e)
                    ops += try compileLoweredLocal(name, mutable, declaredType, pre, pe, scope, tail, ctx, loc)
                    return ops
                }
                guard scope.localCount < Self.maxLocals else { throw error("more than \(Self.maxLocals) locals in scope", loc) }
                let slotIdx = scope.localCount
                ops.append(.setLocal(index: slotIdx, expr: try exprRef(e, scope)))
                let inner = Scope(parent: scope)
                inner.bindLocal(name, mutable: mutable, isLet: !mutable && loc.line > 0)
                if let declaredType { inner.localTypes[name] = declaredType }
                else if checksTypes { inner.localTypes[name] = inferredLocalType(loweredExpressions[name] ?? e, mutable: mutable, scope) }
                scope = inner

            case let .timer(kind, key, delay, binding, body, loc):
                guard !containsAwait(delay), key.map(containsAwait) != true else { throw error("await is not allowed in a timer", loc) }
                let slotIdx = scope.localCount
                let timer = try timerOperation(kind, key: key, delay: delay, binding: binding, body: body, scope: &scope, context: ctx, loc: loc)
                if case let .timer(timerKind, keyRef, delayRef, .bind, inner) = timer {
                    ops.append(.setLocal(index: slotIdx, expr: try exprRef(.literal(.null), scope)))
                    ops.append(.timer(kind: timerKind, key: keyRef, delay: delayRef, target: .local(slotIdx), ops: inner))
                } else {
                    ops.append(timer)
                }

            case let .cancelTimer(name, loc):
                ops.append(.cancelTimer(expr: try exprRef(.ident(name, loc), scope)))

            case let .assign(name, e, loc):
                if containsAwait(e) {
                    let (pre, pe) = try lowerExpr(e)
                    ops += try compileLowered(pre + [.assign(name, pe, loc)], scope, tail, ctx, mutationChecked: true)
                    return ops
                }
                if let local = scope.lookupMutable(name) {
                    ops.append(.setLocal(index: local, expr: try exprRef(e, scope)))
                } else if scope.lookupLocal(name) != nil && slots[name] == nil {
                    throw error("\(name) is a let; declare it with var to change it", loc)
                } else {
                    ops.append(.set(slot: try slot(name, loc, scope: scope), expr: try exprRef(e, scope)))
                }

            case let .compound(name, op, e, loc):
                if containsAwait(e) {
                    let (pre, pe) = try lowerExpr(e)
                    ops += try compileLowered(pre + [.compound(name, op, pe, loc)], scope, tail, ctx, mutationChecked: true)
                    return ops
                }
                if let local = scope.lookupMutable(name) {
                    ops.append(.setLocal(index: local, expr: try exprRef(.binary(op, .ident(name, loc), e), scope)))
                } else if scope.lookupLocal(name) != nil && slots[name] == nil {
                    throw error("\(name) is a let; declare it with var to change it", loc)
                } else {
                    ops.append(.set(slot: try slot(name, loc, scope: scope), expr: try exprRef(.binary(op, .ident(name, loc), e), scope)))
                }

            case let .toggle(name, loc):
                ops.append(.toggle(slot: try changedSlot(name, loc, scope: scope)))

            case let .append(name, e, loc):
                if containsAwait(e) {
                    let (pre, pe) = try lowerExpr(e)
                    ops += try compileLowered(pre + [.append(name, pe, loc)], scope, tail, ctx, mutationChecked: true)
                    return ops
                }
                ops.append(.append(slot: try changedSlot(name, loc, scope: scope), expr: try exprRef(e, scope)))

            case let .remove(name, e, loc):
                if containsAwait(e) {
                    let (pre, pe) = try lowerExpr(e)
                    ops += try compileLowered(pre + [.remove(name, pe, loc)], scope, tail, ctx)
                    return ops
                }
                ops.append(.remove(slot: try changedSlot(name, loc, scope: scope), index: try exprRef(e, scope)))

            case let .setIndex(name, i, e, loc):
                if containsAwait(i) || containsAwait(e) {
                    let (pre, values) = try lowerOperands([i, e])
                    ops += try compileLowered(pre + [.setIndex(name, values[0], values[1], loc)], scope, tail, ctx, mutationChecked: true)
                    return ops
                }
                ops.append(.setIndex(slot: try changedSlot(name, loc, scope: scope), index: try exprRef(i, scope), expr: try exprRef(e, scope)))

            case let .setField(name, i, f, e, loc):
                if i.map(containsAwait) == true || containsAwait(e) {
                    let (pre, values) = try lowerOperands(i.map { [$0, e] } ?? [e])
                    let loweredIndex = i.map { _ in values[0] }
                    let loweredValue = values[values.count - 1]
                    ops += try compileLowered(pre + [.setField(name, loweredIndex, f, loweredValue, loc)], scope, tail, ctx, mutationChecked: true)
                    return ops
                }
                ops.append(.setField(slot: try changedSlot(name, loc, scope: scope), index: try fieldIndexRef(i, scope), field: f, expr: try exprRef(e, scope)))

            case let .emit(name, args):
                if args.contains(where: containsAwait) {
                    let (pre, out) = try lowerOperands(args)
                    ops += try compileLowered(pre + [.emit(name, out)], scope, tail, ctx)
                    return ops
                }
                ops.append(.emit(name: name, args: try args.map { try exprRef($0, scope) }))

            case let .host(name, args, loc):
                if args.contains(where: containsAwait) {
                    let (pre, out) = try lowerOperands(args)
                    ops += try compileLowered(pre + [.host(name, out, loc)], scope, tail, ctx)
                    return ops
                }
                let index = try hostFunction(name, args.count, kind: .action, loc, module: scope.module)
                ops.append(.host(function: index, args: try args.map { try exprRef($0, scope) }))

            case let .ifElse(cond, thenStmts, elseStmts):
                if containsAwait(cond) {
                    let (pre, pc) = try lowerExpr(cond)
                    ops += try compileLowered(pre + [.ifElse(pc, thenStmts, elseStmts)], scope, tail, ctx)
                    return ops
                }
                if let folded = try foldedBranch(cond, thenStmts, elseStmts, scope) {
                    var branchCtx = ctx
                    let leaves = needsCPS(folded)
                    branchCtx.nextAction = leaves ? try compileTail(tail, scope, ctx) : -1
                    ops += try compileCPSRaw(folded[...], Scope(parent: scope), branchCtx)
                    if leaves { return ops }
                } else if !needsCPS(thenStmts) && !needsCPS(elseStmts) {
                    var inlineCtx = ctx
                    inlineCtx.nextAction = -1
                    let tOps = try compileCPSRaw(thenStmts[...], Scope(parent: scope), inlineCtx)
                    let oOps = try compileCPSRaw(elseStmts[...], Scope(parent: scope), inlineCtx)
                    ops.append(.ifElse(cond: try exprRef(cond, scope), then: tOps, otherwise: oOps))
                } else {
                    let joinIdx = try compileTail(tail, scope, ctx)
                    var branchCtx = ctx
                    branchCtx.nextAction = joinIdx
                    let tOps = try compileCPSRaw(thenStmts[...], Scope(parent: scope), branchCtx)
                    let oOps = try compileCPSRaw(elseStmts[...], Scope(parent: scope), branchCtx)
                    ops.append(.ifElse(cond: try exprRef(cond, scope), then: tOps, otherwise: oOps))
                    return ops
                }

            case let .forEach(item, indexName, itemsExpr, body, loc):
                if containsAwait(itemsExpr) {
                    let (pre, pi) = try lowerExpr(itemsExpr)
                    ops += try compileLowered(pre + [.forEach(item: item, index: indexName, items: pi, body: body, loc: loc)], scope, tail, ctx)
                    return ops
                }
                let needed: Int32 = indexName == nil ? 3 : 4
                guard scope.localCount + needed <= Self.maxLocals else { throw error("more than \(Self.maxLocals) locals in scope", loc) }
                let afterIdx = try compileTail(tail, scope, ctx)
                let loopScope = Scope(parent: scope)
                let listName = nextTemp("list")
                let idxName = nextTemp("idx")
                let listSlot = loopScope.localCount
                loopScope.bindLocal(listName, mutable: false)
                let idxSlot = loopScope.localCount
                loopScope.bindLocal(idxName, mutable: true)
                let itemSlot = loopScope.localCount
                loopScope.bindLocal(item, mutable: false, isLet: true)
                var idxVarSlot: Int32 = -1
                if let indexName = indexName {
                    idxVarSlot = loopScope.localCount
                    loopScope.bindLocal(indexName, mutable: false, isLet: true)
                }
                let headerIdx = try reserveAction()
                let incExpr = try exprRef(.binary(.add, .ident(idxName, loc), .literal(.int(1))), loopScope)
                let stepIdx = try addCPSAction([.setLocal(index: idxSlot, expr: incExpr), .jump(action: headerIdx)], animDuration: ctx.animDuration)
                var bodyCtx = ctx
                bodyCtx.nextAction = stepIdx
                let bodyOps = try compileCPSRaw(body[...], Scope(parent: loopScope), bodyCtx)
                let condExpr = try exprRef(.binary(.lt, .ident(idxName, loc), .call("count", [.ident(listName, loc)], loc)), loopScope)
                var enterOps: [ActionOp] = [
                    .setLocal(index: itemSlot, expr: try exprRef(.index(.ident(listName, loc), .ident(idxName, loc)), loopScope))
                ]
                if idxVarSlot >= 0 {
                    enterOps.append(.setLocal(index: idxVarSlot, expr: try exprRef(.ident(idxName, loc), loopScope)))
                }
                enterOps += bodyOps
                let exitOps: [ActionOp] = afterIdx >= 0 ? [.jump(action: afterIdx)] : []
                actions[Int(headerIdx)] = makeAction([.ifElse(cond: condExpr, then: enterOps, otherwise: exitOps)], animDuration: ctx.animDuration)
                ops.append(.setLocal(index: listSlot, expr: try exprRef(itemsExpr, scope)))
                ops.append(.setLocal(index: idxSlot, expr: try exprRef(.literal(.int(0)), scope)))
                ops.append(.jump(action: headerIdx))
                return ops

            case let .tryCatch(body, errName, catchBody, loc):
                let afterIdx = try compileTail(tail, scope, ctx)
                let catchScope = Scope(parent: scope)
                var catchLocal: Int32 = -1
                if let errName = errName {
                    guard catchScope.localCount < Self.maxLocals else { throw error("more than \(Self.maxLocals) locals in scope", loc) }
                    catchLocal = catchScope.localCount
                    catchScope.bindLocal(errName, mutable: false, isLet: true)
                }
                var catchCtx = ctx
                catchCtx.nextAction = afterIdx
                let catchIdx = try enqueueAction(catchBody[...], catchScope, catchCtx)
                var tryCtx = ctx
                tryCtx.nextAction = afterIdx
                tryCtx.catchAction = catchIdx
                tryCtx.catchLocal = catchLocal
                ops += try compileCPSRaw(body[...], Scope(parent: scope), tryCtx)
                return ops

            case let .animate(duration, inner):
                let dMs = Int32(max(0, min(60_000, duration * 1000)))
                if !needsCPS(inner) {
                    var inlineCtx = ctx
                    inlineCtx.nextAction = -1
                    let innerOps = try compileCPSRaw(inner[...], Scope(parent: scope), inlineCtx)
                    ops.append(.animate(duration: dMs, ops: innerOps))
                } else {
                    let afterIdx = try compileTail(tail, scope, ctx)
                    var animCtx = ctx
                    animCtx.nextAction = afterIdx
                    animCtx.animDuration = dMs
                    let entryIdx = try enqueueAction(inner[...], Scope(parent: scope), animCtx)
                    ops.append(.jump(action: entryIdx))
                    return ops
                }
            }
        }
        if ctx.nextAction >= 0 {
            ops.append(.jump(action: ctx.nextAction))
        }
        return ops
    }

    mutating func inlineActionCall(name: String, args: [ExprAST], resultSlot: Int32, afterScope: Scope, tail: ArraySlice<StmtAST>, callerScope: Scope, ctx: CPSContext, loc: Location, awaited: Bool) throws -> [ActionOp] {
        guard let af = resolvedActionFunctions[name] else {
            if userFunctions[name] != nil || Builtin.named(name) != nil || EachOp.named(name) != nil {
                throw error(awaited ? "\(name) is not async; remove `await`" : "\(name) returns a value; use it in an expression", loc)
            }
            throw error("unknown function \(name)", loc)
        }
        if af.isAsync && !awaited {
            throw error("\(name) is async; call it with `await`", loc)
        }
        guard args.count == af.params.count else {
            throw error("\(name) takes \(af.params.count) argument\(af.params.count == 1 ? "" : "s")", loc)
        }
        guard ctx.helperDepth < 32 else { throw error("action function \(name) expands too deeply", loc) }
        let afterIdx = try compileTail(tail, afterScope, ctx)
        var ops: [ActionOp] = []
        let calleeScope = Scope(parent: nil)
        calleeScope.localCount = afterScope.localCount
        if resultSlot >= 0 {
            ops.append(.setLocal(index: resultSlot, expr: try exprRef(.literal(.null), callerScope)))
        }
        guard calleeScope.localCount + Int32(af.params.count) <= Self.maxLocals else { throw error("more than \(Self.maxLocals) locals in scope", loc) }
        let types = file.functionTypes[name]?.parameters ?? [:]
        calleeScope.localTypes = types
        for (param, arg) in zip(af.params, args) {
            if let type = types[param] { try requireType(arg, type, scope: callerScope, loc: loc) }
            let pSlot = calleeScope.localCount
            ops.append(.setLocal(index: pSlot, expr: try exprRef(arg, callerScope)))
            calleeScope.bindLocal(param, mutable: false, isLet: true)
        }
        var calleeCtx = ctx
        calleeCtx.mutationChecked = false
        calleeCtx.nextAction = afterIdx
        calleeCtx.returnTarget = afterIdx
        calleeCtx.returnLocal = resultSlot
        calleeCtx.helperDepth += 1
        if needsCPS(af.body) {
            let body = try enqueueAction(af.body[...], calleeScope, calleeCtx)
            ops.append(.jump(action: body))
        } else {
            ops += try compileCPSRaw(af.body[...], calleeScope, calleeCtx)
        }
        return ops
    }
}
