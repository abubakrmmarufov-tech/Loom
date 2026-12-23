import Foundation

public struct LoomElementIndex {
    public typealias Row = [String: Any]
    let rows: [Row]
    let frames: [CGRect]
    let parents: [Int]
    let children: [Int: [Int]]

    public init(_ rows: [Row]) {
        self.rows = rows
        frames = rows.map { row in
            guard let f = LoomElementDiff.numbers(row["frame"]), f.count == 4 else { return .zero }
            return CGRect(x: f[0].doubleValue, y: f[1].doubleValue, width: f[2].doubleValue, height: f[3].doubleValue)
        }
        var stack = [Int](), parents = [Int]()
        for (i, row) in rows.enumerated() {
            let depth = max(0, row["depth"] as? Int ?? 0)
            while stack.count > depth { stack.removeLast() }
            parents.append(stack.last ?? -1)
            stack.append(i)
        }
        self.parents = parents
        children = Dictionary(grouping: rows.indices, by: { parents[$0] })
    }

    func ancestors(_ i: Int) -> [Int] {
        var indices = [Int](), parent = parents[i]
        while parent >= 0 { indices.append(parent); parent = parents[parent] }
        return indices
    }

    func overlaps(_ i: Int, _ j: Int) -> Bool {
        guard i != j, rows[i]["visible"] as? Bool == true, rows[j]["visible"] as? Bool == true else { return false }
        let intersection = frames[i].intersection(frames[j])
        return intersection.width > 0 && intersection.height > 0
    }

    func matchesName(_ i: Int, _ value: String) -> Bool {
        let row = rows[i]
        return row["id"] as? String == value || row["path"] as? String == value || row["kind"] as? String == value ||
            (row["components"] as? [String] ?? []).contains { $0.hasPrefix(value + "@") || $0 == value }
    }

    struct Invalid: Error, CustomStringConvertible { let description: String }

    static func comparison(_ text: String) -> (operation: String, range: Range<String.Index>)? {
        text.indices.lazy.compactMap { start in
            ["!=", "<=", ">=", "=", "~", "<", ">"].first { text[start...].hasPrefix($0) }.map { ($0, start..<text.index(start, offsetBy: $0.count)) }
        }.first
    }

    static func clauses(_ selector: String) -> [String] {
        var found: [String] = []
        for piece in selector.components(separatedBy: " and ") {
            guard let last = found.last, let operation = comparison(last) else { found.append(piece); continue }
            let value = last[operation.range.upperBound...].trimmingCharacters(in: .whitespaces)
            let isOpen = value.hasPrefix("\"") && (value.count == 1 || !value.hasSuffix("\""))
            if isOpen { found[found.count - 1] = last + " and " + piece } else { found.append(piece) }
        }
        return found
    }

    func predicate(_ raw: String) throws -> (Int) -> Bool {
        let expression = raw.trimmingCharacters(in: .whitespaces)
        let comparison = Self.comparison(expression)
        let operation = comparison?.operation
        let parts = comparison.map { [String(expression[..<$0.range.lowerBound]), String(expression[$0.range.upperBound...])] } ?? [expression]
        if let operation, let value = parts.last?.trimmingCharacters(in: .whitespaces), !value.hasPrefix("\""), value.contains(operation) {
            throw Invalid(description: "Invalid comparison " + raw)
        }
        let key = parts[0].trimmingCharacters(in: .whitespaces)
        let target = parts.count == 2 ? parts[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"")) : "true"
        let op = operation ?? "="
        if let axis = ["x", "y", "width", "height"].firstIndex(of: key) {
            guard let value = Double(target), value.isFinite, op != "~" else { throw Invalid(description: "Expected a number after " + key) }
            return { i in
                let f = frames[i]
                let number = Double([f.minX, f.minY, f.width, f.height][axis])
                switch op {
                case "<": return number < value
                case "<=": return number <= value
                case ">": return number > value
                case ">=": return number >= value
                case "!=": return number != value
                default: return number == value
                }
            }
        }
        guard ["=", "!=", "~"].contains(op) else { throw Invalid(description: "Unsupported comparison " + raw) }
        let flags = ["visible", "selected", "focused", "disabled", "tappable", "hoverable", "hovered", "pressed", "offscreen", "clipped", "truncated", "secure"]
        let field = key.hasPrefix("state.") ? String(key.dropFirst(6)) : key
        let style = key == "color" ? "foreground" : key.hasPrefix("style.") ? String(key.dropFirst(6)) : nil
        guard flags.contains(field) || style != nil || ["id", "path", "role", "text", "label", "kind", "component", "ancestor", "parent", "overlaps"].contains(key) else {
            throw Invalid(description: "Unknown selector " + raw)
        }
        return { i in
            let row = rows[i]
            let invert = op == "!="
            switch key {
            case "ancestor": return ancestors(i).contains { matchesName($0, target) } != invert
            case "parent": return (parents[i] >= 0 && matchesName(parents[i], target)) != invert
            case "component": return ((row["components"] as? [String] ?? []).contains { $0.hasPrefix(target + "@") || $0 == target }) != invert
            case "overlaps": return (children[parents[i]] ?? []).contains { j in
                (target == "true" || matchesName(j, target)) && overlaps(i, j)
            } != invert
            default: break
            }
            var value: Any? = row[field]
            if field == "truncated" { value = (row["measurement"] as? Row)?["truncated"] }
            if field == "clipped" { value = row["clippedBy"] != nil }
            if let style { value = (row["style"] as? Row)?[style] }
            if flags.contains(field) { value = (value as? Bool == true) ? "true" : "false" }
            let actual = value.map { String(describing: $0) } ?? ""
            if op == "~" { return actual.localizedCaseInsensitiveContains(target) }
            if style != nil && target.hasPrefix("#") {
                return (LoomElementDiff.channels(actual) == LoomElementDiff.channels(target) && LoomElementDiff.channels(target) != nil) != invert
            }
            return (actual == target) != invert
        }
    }

    public func query(_ selector: String, tokens: Int = 2000) throws -> Row {
        let clauses = Self.clauses(selector)
        guard clauses.count <= 16, selector.utf8.count <= 2048 else { throw Invalid(description: "Selector too long") }
        let filters = try clauses.map(predicate)
        var budget = min(64000, max(256, tokens)) * 3 - 80
        var matches = [Row](), count = 0
        for i in rows.indices where filters.allSatisfy({ $0(i) }) {
            count += 1
            guard budget > 0 else { continue }
            let entry = rows[i].filter { ["id", "kind", "role", "path", "frame", "text", "source", "components", "skin", "clippedBy", "measurement"].contains($0.key) }
            budget -= try JSONSerialization.data(withJSONObject: entry).count + 1
            if budget >= 0 { matches.append(entry) }
        }
        return ["count": count, "matches": matches, "more": count > matches.count || rows.last?["more"] as? Bool == true]
    }
}
