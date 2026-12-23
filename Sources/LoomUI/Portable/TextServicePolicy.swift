enum LoomTextServiceFormat: String, CaseIterable {
    case richText = "public.rtf"
    case plainText = "public.utf8-plain-text"
}

struct LoomTextServicePolicy {
    let isEnabled: Bool
    let isEditable: Bool
    let hasSelection: Bool

    var canSend: Bool { isEnabled && hasSelection }
    var canReturn: Bool { isEnabled && isEditable }

    func accepts(sendType: String?, returnType: String?) -> Bool {
        guard sendType != nil || returnType != nil else { return false }
        if let sendType, !canSend || LoomTextServiceFormat(rawValue: sendType) == nil { return false }
        if let returnType, !canReturn || LoomTextServiceFormat(rawValue: returnType) == nil { return false }
        return true
    }

    func formats(toSend types: [String]) -> [LoomTextServiceFormat] {
        guard canSend else { return [] }
        return LoomTextServiceFormat.allCases.filter { types.contains($0.rawValue) }
    }
}
