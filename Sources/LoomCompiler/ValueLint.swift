import LoomCore

extension Codegen {
    static let numberKeys: Set<PropKey> = [
        .spacing, .padding, .paddingH, .paddingV, .paddingTop, .paddingBottom, .paddingLeading, .paddingTrailing,
        .margin, .marginH, .marginV, .marginTop, .marginBottom, .marginLeading, .marginTrailing,
        .cornerRadius, .borderWidth, .opacity, .shadow, .rowSpacing, .minCellWidth, .cellHeight, .offsetX, .offsetY,
        .scale, .scaleX, .scaleY, .rotation, .aspect, .priority, .pressScale, .pressOpacity, .blur, .zIndex,
        .lineHeight, .lineHeightPoints, .firstLineIndent, .kerning, .fontSize,
    ]
    static let lengthKeys: Set<PropKey> = [.width, .height, .minWidth, .maxWidth, .minHeight, .maxHeight]
    static let alignmentKeys: Set<PropKey> = [.align, .alignSelf]
    static let lengthWords: Set<String> = ["infinity", "inf", "fill"]
    static let alignmentWords = ["leading", "trailing", "top", "bottom", "center", "middle", "start", "end", "left", "right", "stretch", "fill", "baseline"]
    static let sideWords: Set<String> = ["horizontal", "vertical", "top", "bottom", "leading", "trailing"]

    mutating func lintValue(_ key: PropKey, _ e: ExprAST, of subject: String, scope: Scope, loc: Location) {
        guard collectsWarnings else { return }
        for leaf in Codegen.valueLeaves(e) {
            guard let problem = Codegen.valueProblem(key, leaf, of: subject) else { continue }
            reportLostInput(problem, at: loc, scope: scope)
        }
    }

    private static func valueLeaves(_ e: ExprAST) -> [ExprAST] {
        switch e {
        case let .ternary(_, a, b), let .binary(.coalesce, a, b): return valueLeaves(a) + valueLeaves(b)
        case .literal, .enumCase, .record, .list: return [e]
        default: return []
        }
    }

    private static func valueProblem(_ key: PropKey, _ leaf: ExprAST, of subject: String) -> String? {
        var word: String?
        var shown = "this value"
        switch leaf {
        case .literal(.null): return nil
        case let .literal(.string(text)): (word, shown) = (text, "\"\(text)\"")
        case let .enumCase(name, _): (word, shown) = (name, ".\(name)")
        case let .record(fields):
            if case let .literal(.string(name))? = fields.first(where: { $0.0 == "case" })?.1 { shown = ".\(name)(…)" }
        case .list: break
        default: return nil
        }
        if key == .font || key == .transition {
            let example = key == .font ? "a style such as .title, or size: and weight: as in .font(size: 14, weight: .bold)" : "a name such as .fade or .slide"
            return word == nil ? "\(subject) takes \(example), so \(shown) has no effect" : nil
        }
        if numberKeys.contains(key) {
            if let word, Value.string(word).asFiniteDouble != nil { return nil }
            let side = word.map(sideWords.contains) == true && (key == .padding || key == .margin) ? "; write \(subject)(\(word ?? ""): 16)" : ""
            return "\(subject) needs a number, so \(shown) has no effect" + side
        }
        if lengthKeys.contains(key) {
            if let word, lengthWords.contains(word) || Double(word) != nil || (word.hasSuffix("%") && (key == .width || key == .height)) { return nil }
            return "\(subject) needs a number or .infinity\(key == .width || key == .height ? " or a percentage such as \"50%\"" : ""), so \(shown) has no effect"
        }
        if alignmentKeys.contains(key) {
            guard let word, !word.isEmpty else { return nil }
            let lowered = word.lowercased()
            return alignmentWords.contains(where: lowered.contains) ? nil : "\(subject) needs an alignment such as .leading, .center or .topTrailing, so \(shown) centres the content"
        }
        return nil
    }
}
