import LoomCore

extension Codegen {
    static let glassWaveLabels: Set<String> = ["level", "max", "crests", "amplitude", "travel", "rest", "colors", "flat", "animated", "seed", "disc"]

    func glassWaveFields(_ args: [Arg], _ loc: Location) throws -> [(String, ExprAST)] {
        var fields: [(String, ExprAST)] = []
        var seen: Set<String> = []
        for a in args {
            let loc = a.loc ?? loc
            guard case let .expr(e) = a.value, let label = a.label else {
                throw error("GlassWave takes labelled values (\(Codegen.glassWaveLabels.sorted().joined(separator: ", ")))", loc)
            }
            guard Codegen.glassWaveLabels.contains(label) else {
                throw error("unknown GlassWave argument \(label) (\(Codegen.glassWaveLabels.sorted().joined(separator: ", ")))", loc)
            }
            guard seen.insert(label).inserted else { throw error("GlassWave argument \(label) is given twice", loc) }
            fields.append((label, e))
        }
        return fields
    }
}
