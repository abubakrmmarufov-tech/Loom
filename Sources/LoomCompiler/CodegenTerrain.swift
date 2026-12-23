import LoomCore

extension Codegen {
    mutating func terrainArguments(_ args: [Arg], _ scope: Scope, _ loc: Location) throws -> ExprAST {
        let cap = LoomTerrainLimits.cells(trust)
        var fields: [(String, ExprAST)] = []
        var size: [Int]?
        var gridSize: [Int]?
        func number(_ v: Value?, _ range: ClosedRange<Double>, integer: Bool = false) -> Bool {
            guard let d = v?.asDouble, d.isFinite, range.contains(d) else { return false }
            return !integer || d == d.rounded()
        }
        for arg in args {
            let loc = arg.loc ?? loc
            guard let k = arg.label, case let .expr(e) = arg.value,
                  ["size", "cell", "height", "style", "step", "colors", "steep"].contains(k),
                  !fields.contains(where: { $0.0 == k }) else {
                throw error("Terrain takes size:, cell:, height:, style:, step:, colors: and steep: once each", loc)
            }
            fields.append((k, e))
            if k == "height" {
                let params: [(String, ExprAST)]
                if case let .record(fields) = e {
                    params = fields
                } else if let value = try constant(e, scope) {
                    guard case let .record(record) = value else { throw error("Terrain height takes .noise(...), .flat(h) or .grid(rows)", loc) }
                    params = record.map { ($0.0, .literal($0.1)) }
                } else {
                    continue
                }
                guard let kindExpr = params.first(where: { $0.0 == "case" })?.1 else { throw error("Terrain height needs a source", loc) }
                guard let kindValue = try constant(kindExpr, scope) else { continue }
                let kind = kindValue.asString ?? ""
                let labels = kind == "noise" ? ["seed", "amplitude", "scale", "octaves"] : ["_0"]
                guard ["noise", "flat", "grid"].contains(kind),
                      Set(params.map { $0.0 }).count == params.count,
                      params.allSatisfy({ $0.0 == "case" || labels.contains($0.0) }),
                      kind == "noise" || params.count == 2 else { throw error("Terrain height takes .noise(seed:, amplitude:, scale:, octaves:), .flat(h) or .grid(rows)", loc) }
                for (label, expr) in params where label != "case" {
                    guard let v = try constant(expr, scope) else {
                        if kind == "grid", case let .list(rows) = expr {
                            guard (2...cap + 1).contains(rows.count) else { throw error("Terrain grid exceeds its row limit", loc) }
                            var columns: Int?
                            for row in rows {
                                guard case let .list(cells) = row else { continue }
                                guard (2...cap + 1).contains(cells.count), columns == nil || columns == cells.count else {
                                    throw error("Terrain grid needs rectangular rows within its column limit", loc)
                                }
                                columns = cells.count
                                for cell in cells {
                                    if let h = try constant(cell, scope), !number(h, LoomTerrainLimits.elevation) { throw error("Terrain grid height is out of range", loc) }
                                }
                            }
                            if let columns { gridSize = [columns - 1, rows.count - 1] }
                        }
                        continue
                    }
                    let valid: Bool
                    switch label {
                    case "seed": valid = number(v, Double(Int32.min)...Double(Int32.max), integer: true)
                    case "amplitude": valid = number(v, LoomTerrainLimits.amplitude)
                    case "scale": valid = number(v, LoomTerrainLimits.wavelength)
                    case "octaves": valid = number(v, 1...Double(LoomTerrainLimits.octaves.upperBound), integer: true)
                    case "_0" where kind == "grid":
                        guard let rows = v.asList, let columns = rows.first?.asList?.count,
                              (2...cap + 1).contains(rows.count), (2...cap + 1).contains(columns),
                              rows.allSatisfy({ row in
                                  guard let values = row.asList, values.count == columns else { return false }
                                  return values.allSatisfy { number($0, LoomTerrainLimits.elevation) }
                              }) else { throw error("Terrain grid needs rectangular rows of finite heights with 2…\(cap + 1) samples per side", loc) }
                        gridSize = [columns - 1, rows.count - 1]
                        valid = true
                    default: valid = number(v, LoomTerrainLimits.elevation)
                    }
                    if !valid { throw error("Terrain \(kind) argument \(label) is out of range", loc) }
                }
                continue
            }
            guard let v = try constant(e, scope) else {
                if case let .list(items) = e {
                    if k == "colors" {
                        guard items.count <= LoomTerrainLimits.stops else { throw error("Terrain takes at most 16 colour stops", loc) }
                        for item in items {
                            guard case let .list(pair) = item else { continue }
                            guard pair.count == 2 else { throw error("Terrain color stops are [height, hex color] pairs", loc) }
                            if let h = try constant(pair[0], scope), !number(h, LoomTerrainLimits.elevation) { throw error("Terrain color stop height is out of range", loc) }
                            if let c = try constant(pair[1], scope), Self.hexColor(c) == nil { throw error("Terrain color stop needs a hex color", loc) }
                        }
                    }
                    if k == "size" {
                        guard items.count == 2 else { throw error("Terrain size is [xCells, zCells]", loc) }
                        for item in items {
                            if let d = try constant(item, scope), !number(d, 1...Double(cap), integer: true) {
                                throw error("Terrain size exceeds the cell limit", loc)
                            }
                        }
                    }
                }
                continue
            }
            switch k {
            case "size":
                guard let dims = v.asList, dims.count == 2, dims.allSatisfy({ number($0, 1...Double(cap), integer: true) }) else {
                    throw error("Terrain size is [xCells, zCells], each 1…\(cap) at \(trust.name) trust", loc)
                }
                size = dims.compactMap(\.asInt)
            case "cell", "step":
                guard number(v, LoomTerrainLimits.spacing) else { throw error("Terrain \(k) must be 0.01…100", loc) }
            case "style":
                guard ["smooth", "blocks"].contains(v.asString ?? "") else { throw error("Terrain style is .smooth or .blocks", loc) }
            case "colors":
                guard let stops = v.asList, stops.count <= LoomTerrainLimits.stops, stops.allSatisfy({ stop in
                    guard let pair = stop.asList, pair.count == 2 else { return false }
                    return number(pair[0], LoomTerrainLimits.elevation) && Self.hexColor(pair[1]) != nil
                }) else { throw error("Terrain colors takes up to 16 [height, hex color] pairs", loc) }
            case "steep":
                guard Self.hexColor(v) != nil else { throw error("Terrain steep takes a hex color", loc) }
            default: break
            }
        }
        if let size, let gridSize, size != gridSize { throw error("Terrain grid needs one more sample than cells on each axis", loc) }
        return .record(fields)
    }
}
