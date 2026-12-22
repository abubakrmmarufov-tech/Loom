import Foundation

struct LoomByteKey: Hashable {
    var text: String

    static func == (lhs: Self, rhs: Self) -> Bool {
        LoomText.identical(lhs.text, rhs.text)
    }

    func hash(into hasher: inout Hasher) {
        var hash = 5381
        var count = 0
        for byte in text.utf8 {
            hash = ((hash << 5) &+ hash) &+ Int(byte)
            count += 1
        }
        hasher.combine(count)
        hasher.combine(hash)
    }
}

enum LoomSearch {
    struct FilterMemo {
        var source: Value = .null
        var query = ""
        var hits: Value = .null
        var filled = false
    }

    static let lock = NSLock()
    static var chatMemo = FilterMemo()
    static var messageMemo = FilterMemo()
    static func eval(_ expr: Expr, slots: [Value], locals: ValueBuffer, program: [Expr]) -> Value? {
        if let value = filter(expr, slots: slots, locals: locals, program: program) { return value }
        return nil
    }

    static var lowered: [LoomByteKey: String] = [:]

    static func lowerText(_ value: Value) -> String {
        let text = value.text
        let key = LoomByteKey(text: text)
        lock.lock()
        if let hit = lowered[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()
        let result = LoomText.lower(value).text
        lock.lock()
        if lowered.count >= 8192 { lowered.removeAll(keepingCapacity: true) }
        lowered[key] = result
        lock.unlock()
        return result
    }

    static func note(_ expr: Expr, slots: [Value], locals: ValueBuffer, program: [Expr], result: Value) {
        let code = expr.code
        guard code.count == 2, case let .slot(slot) = code[0], case let .each(.filter, body, base) = code[1] else { return }
        guard body >= 0, Int(body) < program.count, isSearchBody(program[Int(body)], program) else { return }
        guard slot >= 0, Int(slot) < slots.count, base >= 1, let queryValue = locals.at(0), case let .string(query) = queryValue else { return }
        let fields = searchFields(program[Int(body)])
        guard !fields.isEmpty else { return }
        remember(fields.count == 1, source: slots[Int(slot)], query: query, hits: result)
    }

    static func filter(_ expr: Expr, slots: [Value], locals: ValueBuffer, program: [Expr]) -> Value? {
        let code = expr.code
        guard code.count == 2, case let .slot(slot) = code[0], case let .each(.filter, body, base) = code[1] else { return nil }
        guard body >= 0, Int(body) < program.count, isSearchBody(program[Int(body)], program) else { return nil }
        guard slot >= 0, Int(slot) < slots.count, case let .list(items) = slots[Int(slot)] else { return nil }
        guard base >= 1, let queryValue = locals.at(0), case let .string(query) = queryValue else { return nil }
        let fields = searchFields(program[Int(body)])
        guard !fields.isEmpty else { return nil }
        if query.isEmpty {
            let hits = Value.list(items)
            remember(fields.count == 1, source: slots[Int(slot)], query: query, hits: hits)
            return hits
        }
        lock.lock()
        let memo = fields.count == 1 ? messageMemo : chatMemo
        let same = memo.filled && sameSource(memo.source, slots[Int(slot)])
        let grow = same && extends(query, memo.query)
        let previous = memo.hits.asList ?? []
        lock.unlock()
        guard grow, previous.count * 3 < items.count else { return nil }
        var out: [Value] = []
        out.reserveCapacity(previous.count)
        for item in previous where matches(item, fields, query) { out.append(item) }
        let hits = Value.list(out)
        remember(fields.count == 1, source: slots[Int(slot)], query: query, hits: hits)
        return hits
    }

    static func sameSource(_ cached: Value, _ current: Value) -> Bool {
        cached == current
    }

    static func remember(_ messages: Bool, source: Value, query: String, hits: Value) {
        let stored = FilterMemo(source: source, query: query, hits: hits, filled: true)
        lock.lock()
        if messages { messageMemo = stored } else { chatMemo = stored }
        lock.unlock()
    }

    static func matches(_ item: Value, _ fields: [String], _ query: String) -> Bool {
        for field in fields {
            let lowered = lowerText(VM.field(item, field))
            if LoomText.contains(lowered, query) { return true }
        }
        return false
    }

    static func extends(_ query: String, _ previous: String) -> Bool {
        guard !previous.isEmpty, query.utf8.count >= previous.utf8.count else { return false }
        return query.utf8.starts(with: previous.utf8)
    }

    static func isSearchBody(_ body: Expr, _ program: [Expr]) -> Bool {
        !searchFields(body).isEmpty && body.code.contains { instr in
            if case let .apply(fn, 2) = instr, fn >= 0, Int(fn) < program.count { return isMatches(program[Int(fn)]) }
            return false
        }
    }

    static func searchFields(_ body: Expr) -> [String] {
        body.code.compactMap { instr in
            if case let .field(site) = instr { return site.name }
            return nil
        }
    }

    static func isMatches(_ expr: Expr) -> Bool {
        let code = expr.code
        return code.contains { if case .call(.lower, 1) = $0 { return true }; return false }
            && code.contains { if case .call(.contains, 2) = $0 { return true }; return false }
            && code.contains { if case .push(.string("")) = $0 { return true }; return false }
    }
}
