struct LoomSearch {
    private static let predicate: [Instr] = [
        .local(1), .push(.string("")), .binary(.eq), .shortCircuit(.or, 8),
        .local(0), .call(.lower, 1), .local(1), .call(.contains, 2)
    ]
    private static let filterLimit = 4
    private var filters: [Int: Filter] = [:]

    mutating func eval(_ index: Int, slots: [Value], locals: ValueBuffer, program: [Expr], work: inout Int) -> Value? {
        let code = program[index].code
        guard code.count == 2, case let .slot(slot) = code[0], case let .each(.filter, body, base) = code[1],
              slots.indices.contains(Int(slot)), case let .list(items) = slots[Int(slot)] else { return nil }
        let filter: Filter
        if let cached = filters[index] {
            filter = cached
        } else {
            guard program.indices.contains(Int(body)),
                  let compiled = Filter(program[Int(body)].code, item: Int32(base), program: program) else { return nil }
            if filters.count >= Self.filterLimit { filters.removeAll(keepingCapacity: true) }
            filters[index] = compiled
            filter = compiled
        }
        var steps = code.count
        guard case let .string(query) = filter.query.value(slots, locals, &steps),
              let hits = filter.run(items, query, &steps) else { return nil }
        work += steps
        return hits
    }

    private final class Filter {
        let query: Operand
        let fields: [LoomFieldSite]

        init?(_ code: [Instr], item: Int32, program: [Expr]) {
            guard code.count == 4 || code.count == 9,
                  case .local(item) = code[0], case let .field(first) = code[1],
                  let query = Operand(code[2]), query.isLoopInvariant(before: Int(item)),
                  case let .apply(fn, 2) = code[3], program.indices.contains(Int(fn)),
                  program[Int(fn)].code == LoomSearch.predicate else { return nil }
            if case .constant = query { return nil }
            self.query = query
            if code.count == 4 {
                fields = [first]
            } else {
                guard case .shortCircuit(.or, 9) = code[4], case .local(item) = code[5],
                      case let .field(second) = code[6], code[7] == code[2], code[8] == code[3] else { return nil }
                fields = [first, second]
            }
        }

        private struct Cell {
            let source: String
            let lower: String
        }

        private static let cellLimit = 8192
        private static let byteLimit = 1 << 20
        private static let fieldCallSteps = 4 + 1
        private static let emptyQuerySteps = 4
        private var cells: [Cell?] = []
        private var bytes = 0

        private func lower(_ text: String, at index: Int) -> String? {
            let old = cells[index]
            if let old, LoomText.identical(old.source, text) { return old.lower }
            guard case let .string(lower) = LoomText.lower(.string(text)) else { return nil }
            if let old { bytes -= old.source.utf8.count + old.lower.utf8.count }
            let size = text.utf8.count + lower.utf8.count
            if bytes + size <= Self.byteLimit {
                cells[index] = Cell(source: text, lower: lower)
                bytes += size
            } else {
                cells[index] = nil
            }
            return lower
        }

        func run(_ items: [Value], _ query: String, _ steps: inout Int) -> Value? {
            guard items.count <= Self.cellLimit / fields.count else { return nil }
            let rowSteps = 1 + (fields.count - 1)
            if query.isEmpty {
                for item in items {
                    guard case .record = item else { return nil }
                }
                steps += items.count * (rowSteps + Self.fieldCallSteps + Self.emptyQuerySteps)
                return .list(items)
            }
            let count = items.count * fields.count
            if cells.count != count {
                cells = Array(repeating: nil, count: count)
                bytes = 0
            }
            let queryCost = query.utf8.count >> 5
            let callCost = Self.fieldCallSteps + LoomSearch.predicate.count + 2 * queryCost
            var hits: [Value] = []
            for (row, item) in items.enumerated() {
                guard case let .record(record) = item else { return nil }
                steps += rowSteps
                for (column, field) in fields.enumerated() {
                    guard case let .string(text) = field.read(record),
                          let folded = lower(text, at: row * fields.count + column) else { return nil }
                    steps += callCost + (text.utf8.count >> 5) + (folded.utf8.count >> 5)
                    guard steps <= LoomRuntimeLimits.appExpressionSteps else { return nil }
                    if LoomText.contains(folded, query) {
                        hits.append(item)
                        break
                    }
                }
            }
            return .list(hits)
        }
    }
}
