import LoomCore

extension Codegen {
    static let storyRingLabels: Set<String> = ["count", "unseen", "active", "close", "live", "rounded", "colors", "closeColors", "liveColors", "seen", "lineWidth", "seenWidth", "spacing", "loading", "loadingColors", "upload"]

    func storyRingFields(_ args: [Arg], _ loc: Location) throws -> [(String, ExprAST)] {
        var fields: [(String, ExprAST)] = []
        var seen: Set<String> = []
        for a in args {
            let loc = a.loc ?? loc
            guard case let .expr(e) = a.value, let label = a.label else {
                throw error("StoryRing takes labelled values (\(Codegen.storyRingLabels.sorted().joined(separator: ", ")))", loc)
            }
            guard Codegen.storyRingLabels.contains(label) else {
                throw error("unknown StoryRing argument \(label) (\(Codegen.storyRingLabels.sorted().joined(separator: ", ")))", loc)
            }
            guard seen.insert(label).inserted else { throw error("StoryRing argument \(label) is given twice", loc) }
            fields.append((label, e))
        }
        return fields
    }
}
