import Foundation

struct KUndo {
    var slot: Int32
    var index: Int
    var field: Int
    var old: Value
}

struct KHome {
    var local: Int32
    var reg: Int32
    var shadow: Int32
    var scalar: Bool
    var live: Bool
}

struct KLog {
    var undo: [KUndo] = []
    var dirty: [Int32] = []
    var changed = false
    var started = false
    var looped = false
    var exhausted = false
    var iterSteps = 0

    mutating func reset() {
        undo.removeAll(keepingCapacity: true)
        dirty.removeAll(keepingCapacity: true)
        changed = false
        started = false
        looped = false
        exhausted = false
        iterSteps = 0
    }

    @inline(__always)
    mutating func touch(_ slot: Int32) {
        if !dirty.contains(slot) { dirty.append(slot) }
    }
}

final class KLoopRun {
    var log = KLog()
    var asteps = 0
    var work = 0
    var iterations = 0
    let limit: Int
    let start: Int

    var undo: [KUndo] { log.undo }
    var dirty: [Int32] { log.dirty }
    var changed: Bool { log.changed }
    var started: Bool { log.started }

    init(limit: Int, start: Int) {
        self.limit = limit
        self.start = start
    }

    func reset() {
        log.reset()
        asteps = 0
        work = 0
        iterations = 0
    }

    @inline(never)
    static func head(_ r: KLoopRun, _ log: inout KLog, _ st: inout Int, _ cost: Int, _ steps: Int) -> Bool {
        if log.looped {
            r.asteps += Swift.max(1, log.iterSteps)
            r.work += st - r.start
            r.iterations += 1
        }
        log.looped = true
        log.started = true
        log.iterSteps = 0
        if !log.undo.isEmpty { log.undo.removeAll(keepingCapacity: true) }
        st = r.start
        if r.asteps + steps > r.limit { return false }
        if r.start + cost > VM.stepLimit { return false }
        st = r.start + cost
        return true
    }
}

final class KLoop {
    let kernel: Kernel
    let homes: [KHome]
    let localCount: Int
    var runs = 0
    var deopts = 0

    init(kernel: Kernel, homes: [KHome], localCount: Int) {
        self.kernel = kernel
        self.homes = homes
        self.localCount = localCount
    }

    static func header(_ actions: [Action], _ h: Int) -> (cond: Int32, body: [ActionOp], index: Int32, step: Int32)? {
        guard h >= 0, h < actions.count, actions[h].ops.count == 1, case let .ifElse(cond, then, _) = actions[h].ops[0],
              case let .jump(step)? = then.last, step >= 0, Int(step) < actions.count, Int(step) != h else { return nil }
        let ops = actions[Int(step)].ops
        guard ops.count == 2, case let .setLocal(index, inc) = ops[0], case let .jump(back) = ops[1], Int(back) == h else { return nil }
        return (cond, Array(then.dropLast()), index, inc)
    }

    static func build(_ h: Int, _ actions: [Action], _ program: [Expr], _ locals: [Value], _ slots: [Value], speculate: Bool) -> KLoop? {
        guard let (cond, body, index, inc) = header(actions, h) else { return nil }
        var written: Set<Int32> = [index]
        var volatile: Set<Int32> = []
        func scan(_ ops: [ActionOp]) -> Bool {
            for op in ops {
                switch op {
                case let .setLocal(i, _): written.insert(i)
                case let .setIndex(s, _, _), let .setField(s, _, _, _): volatile.insert(s)
                case let .ifElse(_, t, o): if !scan(t) || !scan(o) { return false }
                default: return false
                }
            }
            return true
        }
        guard scan(body), written.allSatisfy({ $0 >= 0 && Int($0) < LoomRuntimeLimits.actionLocals }) else { return nil }
        for s in volatile {
            guard s >= 0, Int(s) < slots.count, case .list = slots[Int(s)] else { return nil }
        }
        var c = KCompiler(program: program, speculate: speculate)
        c.looping = true
        c.volatileSlots = volatile
        return c.compileLoop(cond: cond, body: body, index: index, inc: inc, written: written.sorted(), locals: locals)
    }

    func run(_ slots: inout [Value], _ locals: inout [Value], _ env: LoomEnvironment?, _ program: [Expr], _ r: KLoopRun) -> Bool {
        runs &+= 1
        let ok = kernel.runLoop(self, &slots, &locals, env, program, r)
        if !ok { deopts &+= 1 }
        return ok
    }
}

enum KLoopStore {
    @inline(never)
    static func element(_ base: Value, _ key: Value) -> Value {
        if case let .list(l) = base, case let .int(k) = key { return k >= 0 && k < l.count ? l[k] : .null }
        return VM.subscriptValue(base, key)
    }

    @inline(never)
    static func elementField(_ base: Value, _ key: Value, _ cache: inout UInt64, _ names: [String], _ n: Int32) -> Value {
        if case let .list(l) = base, case let .int(k) = key {
            guard k >= 0, k < l.count else { return .null }
            return KMath.field(l[k], &cache, names, n)
        }
        guard n >= 0, Int(n) < names.count else { return .null }
        return VM.field(VM.subscriptValue(base, key), names[Int(n)])
    }

    @inline(never)
    static func elementFieldS(_ base: Value, _ key: Value, _ cache: inout UInt64, _ names: [String], _ n: Int32) -> KS? {
        if case let .list(l) = base, case let .int(k) = key {
            guard k >= 0, k < l.count else { return .null }
            return KMath.fieldS(l[k], &cache, names, n)
        }
        return KS(elementField(base, key, &cache, names, n))
    }

    @inline(__always)
    static func shallow(_ x: Value) -> Int? {
        switch x {
        case let .record(r): return r.values.contains { $0.isCollection } ? nil : r.values.count + 1
        case let .list(l): return l.contains { $0.isCollection } ? nil : l.count + 1
        default: return nil
        }
    }

    @inline(__always)
    static func width(_ x: Value) -> Int {
        switch x {
        case let .record(r): return r.count
        case let .list(l): return l.count
        default: return -1
        }
    }

    static func grows(_ x: Value, _ old: Value) -> Bool {
        guard x.isCollection else { return false }
        if let n = shallow(x), width(old) + 1 >= n { return false }
        return LoomRuntimeLimits.itemNodes(x) > LoomRuntimeLimits.itemNodes(old)
    }

    @inline(never)
    static func storeIndex(_ slots: inout [Value], _ slot: Int32, _ key: Value, _ x: Value, _ log: inout KLog) -> Bool {
        let p = Int(slot)
        guard p >= 0, p < slots.count, case .list = slots[p] else { return false }
        guard let k = key.asInt else { return true }
        var whole = Value.null
        swap(&whole, &slots[p])
        guard case var .list(l) = whole else {
            slots[p] = whole
            return false
        }
        whole = .null
        guard k >= 0, k < l.count, l[k] != x else {
            slots[p] = .list(l)
            return true
        }
        let grows = KLoopStore.grows(x, l[k])
        var old = x
        swap(&old, &l[k])
        slots[p] = .list(l)
        if grows, !LoomRuntimeLimits.admits(slots[p]) {
            revert(&slots, KUndo(slot: slot, index: k, field: -1, old: old))
            return true
        }
        log.undo.append(KUndo(slot: slot, index: k, field: -1, old: old))
        log.touch(slot)
        return true
    }

    @inline(never)
    static func storeField(_ slots: inout [Value], _ slot: Int32, _ key: Value, _ x: Value, _ name: String, _ cache: inout UInt64, _ log: inout KLog) -> Bool {
        let p = Int(slot)
        guard p >= 0, p < slots.count, case .list = slots[p] else { return false }
        guard let k = key.asInt else { return true }
        var whole = Value.null
        swap(&whole, &slots[p])
        guard case var .list(l) = whole else {
            slots[p] = whole
            return false
        }
        whole = .null
        guard k >= 0, k < l.count, case .record = l[k] else {
            slots[p] = .list(l)
            return true
        }
        var item = Value.null
        swap(&item, &l[k])
        guard case var .record(rec) = item else {
            l[k] = item
            slots[p] = .list(l)
            return false
        }
        item = .null
        let c = cache
        var at: Int?
        if UInt32(truncatingIfNeeded: c >> 32) == rec.shape.id, UInt32(truncatingIfNeeded: c) != UInt32.max {
            at = Int(UInt32(truncatingIfNeeded: c))
        } else if let i = rec.shape.index(of: name) {
            if rec.shape.id != UInt32.max {
                cache = UInt64(rec.shape.id) << 32 | UInt64(i)
            }
            at = i
        }
        if let i = at, i < 0 || i >= rec.values.count { at = nil }
        var undo: KUndo
        var grows = false
        if let at {
            let before = rec.values[at]
            if before == x {
                l[k] = .record(rec)
                slots[p] = .list(l)
                return true
            }
            grows = KLoopStore.grows(x, before)
            rec.putValue(x, at: at)
            undo = KUndo(slot: slot, index: k, field: at, old: before)
        } else {
            let before = Value.record(rec)
            grows = x.isCollection
            rec[name] = x
            undo = KUndo(slot: slot, index: k, field: -1, old: before)
        }
        l[k] = .record(rec)
        slots[p] = .list(l)
        if grows, !LoomRuntimeLimits.admits(slots[p]) {
            revert(&slots, undo)
            return true
        }
        log.undo.append(undo)
        log.touch(slot)
        return true
    }

    @inline(__always)
    static func takeRecord(_ target: inout Value, _ shape: LoomShape, _ n: Int) -> LoomRecord? {
        var old = Value.null
        swap(&old, &target)
        guard case let .record(rec) = old else {
            target = old
            return nil
        }
        old = .null
        guard rec.shape === shape || (rec.shape.id != UInt32.max && rec.shape.id == shape.id), rec.count == n, rec.values.count == n else {
            target = .record(rec)
            return nil
        }
        return rec
    }

    @inline(__always)
    static func putScalar(_ rec: inout LoomRecord, _ j: Int, _ x: KS, _ k: Int, _ log: inout KLog, _ slot: Int32) -> Bool {
        guard j >= 0, j < rec.values.count, !KLoopStore.same(rec.values[j], x) else { return false }
        log.undo.append(KUndo(slot: slot, index: k, field: j, old: rec.values[j]))
        rec.putValue(x.value, at: j)
        return true
    }

    @inline(__always)
    static func putBoxed(_ rec: inout LoomRecord, _ j: Int, _ x: Value, _ k: Int, _ log: inout KLog, _ slot: Int32) -> Bool {
        guard j >= 0, j < rec.values.count, rec.values[j] != x else { return false }
        log.undo.append(KUndo(slot: slot, index: k, field: j, old: rec.values[j]))
        rec.putValue(x, at: j)
        return true
    }

    @available(macOS 10.14.4, *)
    @inline(never)
    static func recordInto(_ target: inout Value, _ shape: LoomShape, _ n: Int, _ start: Int, _ operands: [Int32], _ s: borrowing KRegisterBuffer<KS>, _ v: borrowing KRegisterBuffer<Value>, _ k: Int, _ log: inout KLog, slot: Int32 = -1) -> Bool {
        var old = Value.null
        swap(&old, &target)
        guard case var .record(rec) = old else {
            target = old
            return false
        }
        old = .null
        guard rec.shape === shape || (rec.shape.id != UInt32.max && rec.shape.id == shape.id), rec.count == n, rec.values.count == n, start >= 0, start + n <= operands.count else {
            target = .record(rec)
            return false
        }
        var changed = false
        var j = 0
        while j < n {
            let o = operands[start + j]
            if o < 0 {
                let x = s[Int(-1 - o)]
                if !KLoopStore.same(rec.values[j], x) {
                    log.undo.append(KUndo(slot: slot, index: k, field: j, old: rec.values[j]))
                    rec.putValue(x.value, at: j)
                    changed = true
                }
            } else {
                let x = v[Int(o)]
                if rec.values[j] != x {
                    log.undo.append(KUndo(slot: slot, index: k, field: j, old: rec.values[j]))
                    rec.putValue(x, at: j)
                    changed = true
                }
            }
            j += 1
        }
        if changed {
            if slot < 0 { log.changed = true } else { log.touch(slot) }
        }
        target = .record(rec)
        return true
    }

    @available(macOS 10.14.4, *)
    @inline(never)
    static func storeRecord(_ slots: inout [Value], _ slot: Int32, _ key: Value, _ shape: LoomShape, _ n: Int, _ start: Int, _ operands: [Int32], _ s: borrowing KRegisterBuffer<KS>, _ v: borrowing KRegisterBuffer<Value>, _ log: inout KLog) -> Bool? {
        let p = Int(slot)
        guard p >= 0, p < slots.count, case .list = slots[p] else { return false }
        guard let k = key.asInt else { return true }
        var whole = Value.null
        swap(&whole, &slots[p])
        guard case var .list(l) = whole else {
            slots[p] = whole
            return false
        }
        whole = .null
        guard k >= 0, k < l.count else {
            slots[p] = .list(l)
            return true
        }
        let done = KLoopStore.recordInto(&l[k], shape, n, start, operands, s, v, k, &log, slot: slot)
        slots[p] = .list(l)
        return done ? true : nil
    }

    @inline(__always)
    static func same(_ v: Value, _ x: KS) -> Bool {
        switch x.tag {
        case KS.tDouble:
            if case let .double(d) = v { return d == x.d }
            return false
        case KS.tInt:
            if case let .int(i) = v { return i == x.i }
            return false
        case KS.tBool:
            if case let .bool(b) = v { return b == (x.bits != 0) }
            return false
        default:
            if case .null = v { return true }
            return false
        }
    }

    @inline(never)
    static func elementSet(_ target: inout Value, _ x: Value, _ k: Int, _ log: inout KLog) {
        guard target != x else { return }
        var old = x
        swap(&old, &target)
        log.undo.append(KUndo(slot: -1, index: k, field: -1, old: old))
        log.changed = true
    }

    @inline(never)
    static func revertElement(_ target: inout Value, _ u: KUndo) {
        if u.field < 0 {
            target = u.old
            return
        }
        var item = Value.null
        swap(&item, &target)
        if case var .record(rec) = item {
            item = .null
            if u.field < rec.values.count { rec.putValue(u.old, at: u.field) }
            item = .record(rec)
        }
        target = item
    }

    @inline(never)
    static func revert(_ slots: inout [Value], _ u: KUndo) {
        let p = Int(u.slot)
        guard p >= 0, p < slots.count else { return }
        var whole = Value.null
        swap(&whole, &slots[p])
        guard case var .list(l) = whole else {
            slots[p] = whole
            return
        }
        whole = .null
        if u.index >= 0, u.index < l.count { revertElement(&l[u.index], u) }
        slots[p] = .list(l)
    }
}

extension Kernel {
    func runLoop(_ loop: KLoop, _ slots: inout [Value], _ locals: inout [Value], _ env: LoomEnvironment?, _ program: [Expr], _ r: KLoopRun) -> Bool {
        guard #available(macOS 10.14.4, *) else { return false }
        var (regs, f) = frame(slots: [], locals: ValueBuffer(locals), env: env, program: program, loop: r)
        swap(&f.slots, &slots)
        swap(&f.log, &r.log)
        var st = r.start
        let completed = execute(&regs, &f, &st)
        f.locals = .empty
        swap(&f.slots, &slots)
        if completed {
            for h in loop.homes {
                let at = Int(h.local)
                guard at >= 0, at < locals.count, h.reg >= 0, Int(h.reg) < (h.scalar ? regs.s.count : regs.v.count) else { continue }
                if h.scalar {
                    locals[at] = regs.s[Int(h.reg)].value
                } else {
                    var x = Value.null
                    swap(&x, &regs.v[Int(h.reg)])
                    locals[at] = x
                }
            }
        } else if f.log.started {
            for u in f.log.undo.reversed() { KLoopStore.revert(&slots, u) }
            f.log.undo.removeAll()
            for h in loop.homes where h.live {
                let at = Int(h.local)
                guard at >= 0, at < locals.count, h.shadow >= 0, Int(h.shadow) < (h.scalar ? regs.s.count : regs.v.count) else { continue }
                if h.scalar {
                    locals[at] = regs.s[Int(h.shadow)].value
                } else {
                    var x = Value.null
                    swap(&x, &regs.v[Int(h.shadow)])
                    locals[at] = x
                }
            }
        }
        swap(&f.log, &r.log)
        recycle(&regs, &f)
        return completed
    }
}

extension KCompiler {
    mutating func compileLoop(cond: Int32, body: [ActionOp], index: Int32, inc: Int32, written: [Int32], locals: [Value]) -> KLoop? {
        do {
            var env = KEnv(vals: [], root: true, size: nil)
            loopIndex = index
            for l in written {
                let current = Int(l) < locals.count ? locals[Int(l)] : .null
                let scalar = speculate && KCompiler.isScalar(current)
                let reg = scalar ? try newS() : try newV()
                let shadow = scalar ? try newS() : try newV()
                homeIndex[l] = homes.count
                homes.append(KHome(local: l, reg: reg, shadow: shadow, scalar: scalar, live: false))
                while env.vals.count <= Int(l) { env.vals.append(nil) }
                env.vals[Int(l)] = scalar ? .s(reg) : .v(reg)
            }
            for h in homes { try emit(KI(op: h.scalar ? .localS : .localV, d: h.reg, a: h.local)) }
            let entry = code
            code = []
            nest = 1
            memo.append([:])
            cost = 0
            let k = try expression(cond, env)
            let (sc, reg) = try condition(k)
            let exit = code.count
            try emit(KI(op: sc ? .jmpF : .jmpFV, a: 0, b: reg))
            memo[memo.count - 1] = [:]
            later = localReads([.setLocal(index: index, expr: inc), .setLocal(index: index, expr: cond)][...])
            pendingSteps = 5
            var steps = 5 + (try actions(body, &env))
            steps += try actions([.setLocal(index: index, expr: inc)], &env)
            try flushSteps()
            let back = code.count
            try emit(KI(op: .jmp, a: 0))
            let loopBody = code
            let iterationCost = cost
            code = prologue
            try relocate(entry, by: code.count)
            let head = code.count
            try emit(KI(op: .lhead, a: 0, c: Int32(Swift.min(iterationCost, Int(Int32.max))), e: Int32(Swift.min(steps, Int(Int32.max)))))
            for n in homes.indices where liveIn.contains(homes[n].local) || !assigned.contains(homes[n].local) {
                homes[n].live = true
                let h = homes[n]
                try emit(KI(op: h.scalar ? .smov : .vmov, d: h.shadow, a: h.reg))
            }
            let start = code.count
            try relocate(loopBody, by: start)
            let end = code.count
            code[start + exit].a = Int32(end)
            code[start + back].a = Int32(head)
            code[head].a = Int32(end)
            try emit(KI(op: .ret))
            guard code.count <= Kernel.codeLimit, !code.contains(where: { $0.op == .applyV || $0.op == .hostV }) else { return nil }
            guard let kernel = Kernel(code: code, consts: consts, names: names, caches: Int(caches), shapes: literals.map { $0.shape }, operands: operands, callees: [], sInit: sInit,
                                      values: Int(values), lists: Int(lists), result: 0, baseCost: 0, usesEnvironment: usesEnvironment, columns: Int(columns), memos: Int(memos)) else { return nil }
            return KLoop(kernel: kernel, homes: homes, localCount: Int((written.max() ?? 0) + 1))
        } catch {
            return nil
        }
    }

    mutating func expression(_ e: Int32, _ env: KEnv) throws -> KV {
        guard e >= 0, Int(e) < program.count else { throw KFail() }
        var scope = env
        let code0 = program[Int(e)].code
        return try run(code0, 0, code0.count, &scope)
    }

    mutating func flushSteps() throws {
        guard pendingSteps > 0 else { return }
        try emit(KI(op: .astep, c: Int32(pendingSteps)))
        pendingSteps = 0
    }

    mutating func assign(_ l: Int32, _ k: KV) throws {
        guard let n = homeIndex[l] else { throw KFail() }
        let h = homes[n]
        if h.scalar {
            let x = try toScalar(k)
            if x != h.reg { try emit(KI(op: .smov, d: h.reg, a: x)) }
        } else {
            let x = try toBox(k)
            if x != h.reg {
                if let last = code.last, last.d == x, last.op == .slotIndexV || last.op == .listIndexV, !homes.contains(where: { $0.reg == x || $0.shadow == x }) {
                    code[code.count - 1].d = h.reg
                } else {
                    try emit(KI(op: .vmov, d: h.reg, a: x))
                }
            }
        }
        assigned.insert(l)
    }

    mutating func fieldName(_ name: String) -> Int32 {
        if let i = nameIndex[name] { return i }
        names.append(name)
        nameIndex[name] = Int32(names.count - 1)
        return Int32(names.count - 1)
    }

    mutating func actions(_ ops: [ActionOp], _ env: inout KEnv) throws -> Int {
        var total = 0
        let outer = later
        defer { later = outer }
        for (at, op) in ops.enumerated() {
            later = outer.union(localReads(ops[(at + 1)...]))
            pendingSteps += 1
            total += 1
            switch op {
            case let .setLocal(l, e):
                let k = try expression(e, env)
                try assign(l, k)
            case let .setIndex(s, i, e):
                let value = try expression(e, env)
                let key = try expression(i, env)
                if case let .rec(lit, items) = value {
                    let shape = literals[Int(lit)]
                    let start = try operandList(shape.source.map { $0 >= 0 && $0 < items.count ? items[$0] : .c(.null) })
                    let ko = try operand(key)
                    let used = Set(operands[Int(start)...])
                    for h in homes where !h.scalar && h.local > loopIndex && assigned.contains(h.local) && !liveIn.contains(h.local) && !later.contains(h.local) && !used.contains(h.reg) && h.reg != ko {
                        try emit(KI(op: .vclear, d: h.reg))
                    }
                    try emit(KI(op: .stRec, d: start, a: s, b: ko, c: lit, e: Int32(shape.source.count)))
                    break
                }
                let fresh = aggregate(value) && !scalarish(value)
                let vo = try operand(value)
                let ko = try operand(key)
                try emit(KI(op: .stIndex, a: s, b: ko, c: vo, e: fresh && vo >= 0 ? 1 : 0))
            case let .setField(s, i, f, e):
                let value = try expression(e, env)
                let key = try expression(i, env)
                let vo = try operand(value)
                let ko = try operand(key)
                try emit(KI(op: .stField, d: newCache(), a: s, b: ko, c: vo, e: fieldName(f)))
            case let .ifElse(c, t, o):
                let k = try expression(c, env)
                let (sc, reg) = try condition(k)
                try flushSteps()
                let skip = code.count
                try emit(KI(op: sc ? .jmpF : .jmpFV, a: 0, b: reg))
                let before = assigned
                let costBefore = cost
                cost = 0
                memo[memo.count - 1] = [:]
                let stepsT = try actions(t, &env)
                try flushSteps()
                let costT = cost
                let assignedT = assigned
                assigned = before
                cost = 0
                let join = code.count
                try emit(KI(op: .jmp, a: 0))
                code[skip].a = Int32(code.count)
                memo[memo.count - 1] = [:]
                let stepsO = try actions(o, &env)
                try flushSteps()
                code[join].a = Int32(code.count)
                assigned = assigned.intersection(assignedT)
                cost = costBefore + 1 + Swift.max(costT, cost)
                total += Swift.max(stepsT, stepsO)
            default:
                throw KFail()
            }
            memo[memo.count - 1] = [:]
        }
        return total
    }
}

extension VM {
    public static func loopKernelListing(document: Document, header: Int, locals: [Value], slots: [Value]) -> String? {
        guard let loop = KLoop.build(header, document.actions, document.exprs, locals, slots, speculate: true) else { return nil }
        let k = loop.kernel
        var out = "registers s\(k.sInit.count) v\(k.values) l\(k.lists) homes \(loop.homes.map { "\($0.local):\($0.scalar ? "s" : "v")\($0.reg)\($0.live ? "*" : "")" }.joined(separator: " "))\n"
        for (n, i) in k.code.enumerated() { out += "\(n) \(i.op) d\(i.d) a\(i.a) b\(i.b) c\(i.c) e\(i.e)\n" }
        return out
    }
}
