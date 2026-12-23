import Foundation
import LoomCore

public struct LoomCompletionItem: Equatable {
    public enum Kind: Equatable {
        case view, component, modifier, token, state, keyword, function, string, value
        case pure, action, source, async, library, timer, type, field, enumCase

        public var badgeText: String {
            switch self {
            case .view: return "view"
            case .component: return "comp"
            case .modifier: return "mod"
            case .token: return "token"
            case .state: return "state"
            case .keyword: return "key"
            case .function: return "stdlib"
            case .string: return "str"
            case .value: return "val"
            case .pure: return "pure"
            case .action: return "action"
            case .source: return "source"
            case .async: return "async"
            case .library: return "lib"
            case .timer: return "timer"
            case .type: return "type"
            case .field: return "field"
            case .enumCase: return "enum"
            }
        }
    }

    public let label: String
    public let insert: String
    public let detail: String
    public let kind: Kind
    public let signature: String
    public let summary: String
    public let access: LoomAccess?
    public let permission: String?
    public let doc: LoomDocEntry?
    public let retriggerCompletion: Bool

    public init(label: String, insert: String, detail: String, kind: Kind, signature: String? = nil, summary: String? = nil, access: LoomAccess? = nil, permission: String? = nil, doc: LoomDocEntry? = nil, retriggerCompletion: Bool = false) {
        self.label = label
        self.insert = insert
        self.detail = detail
        self.kind = kind
        self.signature = signature ?? label
        self.summary = summary ?? detail
        self.access = access
        self.permission = permission
        self.doc = doc
        self.retriggerCompletion = retriggerCompletion
    }
}

private final class LoomDocumentSymbolCache {
    private let lock = NSLock()
    private var entry: (symbols: DocumentSymbols, tokens: CompletionTokenSnapshot)?
    private var memberEntry: (probe: String, offset: Int, result: TypeCompletion)?
    private var withoutCallables: String?

    func members(for probe: String, at offset: Int) -> TypeCompletion? {
        lock.lock()
        let cached = memberEntry
        lock.unlock()
        guard let cached, cached.offset == offset, LoomCompiler.identicalSource(cached.probe, probe) else { return nil }
        return cached.result
    }

    func storeMembers(_ result: TypeCompletion, for probe: String, at offset: Int) {
        lock.lock()
        memberEntry = (probe, offset, result)
        lock.unlock()
    }

    func symbols(for source: String, localCallablesOnly: Bool = false) -> DocumentSymbols? {
        lock.lock()
        defer { lock.unlock() }

        if let entry, LoomCompiler.identicalSource(entry.symbols.source, source) { return entry.symbols }
        if localCallablesOnly {
            if let withoutCallables, LoomCompiler.identicalSource(withoutCallables, source) { return nil }
            let text = source as NSString
            if text.range(of: "func", options: .literal).location == NSNotFound,
               text.range(of: "component", options: .literal).location == NSNotFound,
               source.utf8.count <= LoomRuntimeLimits.sourceBytes {
                withoutCallables = source
                return nil
            }
        }
        let tokens = CompletionTokenSnapshot.scan(source, previousSource: entry?.symbols.source, previous: entry?.tokens)
        let symbols = DocumentSymbols.scan(source, tokens: tokens.tokens)
        withoutCallables = nil
        entry = (symbols, tokens)
        return symbols
    }
}

public struct LoomCompletionData {
    private var documentSymbolCache: LoomDocumentSymbolCache?
    package var indexScope: LoomCompletionScope?

    public var prelude: String? {
        didSet { resetDocumentCache() }
    }
    public var colorTokens: [String]
    public var fontStyles: [String]
    public var images: [String]
    public var localizationKeys: [String]
    public var moduleResolver: LoomModuleResolver?
    public var sourceID: String? {
        didSet { resetDocumentCache() }
    }
    public var libraries: [LoomLibrary] = LoomLibraries.standard.libraries.values.sorted { $0.name < $1.name } {
        didSet { resetDocumentCache() }
    }
    public var trust: LoomTrust = .app {
        didSet { resetDocumentCache() }
    }
    public var grantedPermissions: Set<String>?
    public var pluginExtensionPoints: [LoomDocEntry] = []
    public var hints: LoomCompletionHints = LoomHostProfile.current.tooling.completion

    public init(prelude: String? = nil, colorTokens: [String] = [], fontStyles: [String] = [], images: [String] = [], localizationKeys: [String] = [], libraries: [LoomLibrary]? = nil, trust: LoomTrust = .app, grantedPermissions: Set<String>? = nil) {
        self.prelude = prelude
        self.colorTokens = colorTokens
        self.fontStyles = fontStyles
        self.images = images
        self.localizationKeys = localizationKeys
        if let libraries { self.libraries = libraries }
        self.trust = trust
        self.grantedPermissions = grantedPermissions
    }

    package mutating func enableDocumentSymbolCaching() {
        documentSymbolCache = LoomDocumentSymbolCache()
    }

    private mutating func resetDocumentCache() {
        if documentSymbolCache != nil { enableDocumentSymbolCaching() }
    }

    func typedMembers(for probe: String, at offset: Int, resolve: (_ resources: ((String) -> String?)?) -> TypeCompletion?) -> TypeCompletion? {
        guard let documentSymbolCache, moduleResolver == nil, probe.utf8.count <= LoomRuntimeLimits.sourceBytes else { return resolve(nil) }
        if let result = documentSymbolCache.members(for: probe, at: offset) { return result }
        var usedResource = false
        let result = resolve { _ in
            usedResource = true
            return nil
        }
        if let result, !usedResource { documentSymbolCache.storeMembers(result, for: probe, at: offset) }
        return result
    }

    fileprivate func localCallables(in source: String) -> DocumentSymbols? {
        guard let documentSymbolCache else { return DocumentSymbols.scan(source) }
        return documentSymbolCache.symbols(for: source, localCallablesOnly: true)
    }

    fileprivate func documentSymbols(for source: String) -> DocumentSymbols {
        documentSymbolCache?.symbols(for: source) ?? DocumentSymbols.scan(source)
    }

    func allows(_ function: LoomFunction, permission: String?) -> Bool {
        guard trust.allows(function.access) else { return false }
        if trust == .user, let grants = grantedPermissions, let permission, !permission.isEmpty {
            return grants.contains(permission)
        }
        return true
    }

    func allows(access: LoomAccess, permission: String?) -> Bool {
        guard trust.allows(access) else { return false }
        if trust == .user, let grants = grantedPermissions, let permission, !permission.isEmpty {
            return grants.contains(permission)
        }
        return true
    }
}

public enum LoomCompletion {
    static let colorModifiers: Set<String> = ["color", "fill", "background", "foreground", "tint", "pressColor", "hoverColor", "ripple", "hoverTint", "pressTint", "border", "borderColor", "offTint", "disabledTint"]
    static let alignValues = ["leading", "center", "trailing", "top", "bottom", "stretch"]
    static let justifyValues = ["start", "center", "end", "spaceBetween"]
    static let transitionValues = ["fade", "pop", "slide", "bounce", "slideLeading", "grow", "springGrow", "grow|shrink", "springGrow|springShrink", "softGrow|softShrink"]
    static let animationCurves = ["spring", "bouncy", "smooth", "snappy", "interactive", "easeIn", "easeOut", "easeInOut", "linear"]
    static let weightValues = ["regular", "medium", "semibold", "bold", "heavy", "light"]
    static let fontDesignValues = ["default", "rounded", "serif", "monospaced", "app"]
    static let anchorValues = ["center", "leading", "trailing", "top", "bottom", "topLeading", "topTrailing", "bottomLeading", "bottomTrailing"]
    static let imageCalls: Set<String> = ["Image", "RowIcon", "ImageButton", "BarBack", "BarImageButton", "GlassButton", "hoverImage", "pressImage", "cancelIcon", "checkmark"]
    static let cursorNames = ["arrow", "pointingHand", "iBeam", "iBeamVertical", "crosshair", "openHand", "closedHand", "resizeLeftRight", "resizeUpDown", "resizeLeft", "resizeRight", "resizeUp", "resizeDown", "operationNotAllowed", "dragCopy", "dragLink", "contextualMenu"]
    static let accessibilityRoles = ["button", "checkBox", "radioButton", "staticText", "link", "image", "slider", "levelIndicator", "progressIndicator", "group", "sensitive", "none"]

    public static func complete(_ source: String, cursor: Int, data: LoomCompletionData) -> (range: NSRange, items: [LoomCompletionItem]) {
        let ns = source as NSString
        let cursor = max(0, min(cursor, ns.length))
        let context = cursorContext(ns, cursor)
        let inString = context == .string
        var start = cursor
        while start > 0, let scalar = Unicode.Scalar(ns.character(at: start - 1)),
              isIdentScalar(scalar) || (scalar == "." && inString) {
            start -= 1
        }
        let partial = ns.substring(with: NSRange(location: start, length: cursor - start))
        let range = NSRange(location: start, length: cursor - start)
        let before = start > 0 ? Character(Unicode.Scalar(ns.character(at: start - 1)) ?? " ") : " "

        if context == .comment { return (range, []) }

        if inString {
            let strStart = stringStartBefore(ns, cursor)
            let prefix = lineBefore(ns, strStart)
            if prefix.range(of: #"\b(?:context|input)\.point\s*(?:==|!=)\s*$"#, options: .regularExpression) != nil {
                let points = data.pluginExtensionPoints.filter { $0.access.map(data.trust.allows) != false }.map { entry in
                    LoomCompletionIndex.IndexedItem(.init(label: entry.name, insert: entry.name, detail: entry.summary, kind: .string, signature: entry.signature, doc: entry))
                }
                return (range, LoomCompletionIndex.rank(points, partial: partial))
            }
            let call = enclosingCallInfo(ns, strStart)
            let items = stringCompletions(call: call, partial: partial, data: data)
            return (range, items)
        }

        let symbols = data.documentSymbols(for: source)

        if before == "$" {
            let pool = symbols.states.map { s -> LoomCompletionIndex.IndexedItem in
                let entry = symbols.stateDoc(s)
                return .init(LoomCompletionItem(label: s.name, insert: s.name, detail: entry.summary, kind: .state, signature: entry.signature, summary: entry.summary, doc: entry))
            }
            return (range, LoomCompletionIndex.rank(pool, partial: partial))
        }

        let index = LoomCompletionIndex.shared(for: data)
        let linePrefix = lineBefore(ns, start)
        let trimmedLinePrefix = linePrefix.trimmingCharacters(in: .whitespaces)

        if trimmedLinePrefix == "import" {
            let corePriority = data.hints.libraryRanks
            let allowed = index.sortedLibraries.filter { lib in
                lib.functions.contains(where: { data.allows($0.function, permission: $0.permission) })
            }.sorted { a, b in
                let ai = symbols.importedLibraries.contains(a.library.name)
                let bi = symbols.importedLibraries.contains(b.library.name)
                if ai != bi { return !ai }
                let pa = corePriority[a.library.name] ?? 100
                let pb = corePriority[b.library.name] ?? 100
                if pa != pb { return pa < pb }
                return a.library.name < b.library.name
            }
            let pool = allowed.map(\.importItem)
            return (range, LoomCompletionIndex.rank(pool, partial: partial, limit: max(500, pool.count)))
        }

        if wordBefore(ns, start > 0 && before == " " ? start - 1 : start) == "slot" {
            return (range, rankLegacy(slotNames(source), partial))
        }

        let scope = symbols.scope(at: start)
        let afterAwait = symbols.isAfterAwait(at: start, dotted: before == ".")

        if before == "." {
            return (range, dotCompletions(source: source, ns: ns, range: range, partial: partial, scope: scope, afterAwait: afterAwait, symbols: symbols, index: index, data: data))
        }

        if afterAwait {
            guard scope == .action else { return (range, []) }
            return (range, awaitBareCompletions(partial: partial, symbols: symbols, index: index, data: data))
        }

        if scope == .typeAnnotation {
            var pool = index.builtinTypes
            for name in symbols.types.keys.sorted() {
                if let entry = symbols.typeDoc(name) {
                    pool.append(.init(LoomCompletionItem(label: name, insert: name, detail: entry.summary, kind: .type, signature: entry.signature, summary: entry.summary, doc: entry)))
                }
            }
            for name in symbols.enums.keys.sorted() {
                if let entry = symbols.enumDoc(name) {
                    pool.append(.init(LoomCompletionItem(label: name, insert: name, detail: entry.summary, kind: .type, signature: entry.signature, summary: entry.summary, doc: entry)))
                }
            }
            return (range, LoomCompletionIndex.rank(pool, partial: partial))
        }

        if scope == .source {
            var pool: [LoomCompletionIndex.IndexedItem] = []
            for libName in symbols.importedLibraries.sorted() {
                guard let lib = index.librariesByName[libName], lib.hasSource else { continue }
                let hasAllowed = lib.functions.contains { $0.function.kind == .source && data.allows($0.function, permission: $0.permission) }
                if hasAllowed { pool.append(lib.bareItem) }
            }
            return (range, LoomCompletionIndex.rank(pool, partial: partial))
        }

        if let call = enclosingCallInfo(ns, start), call.activeLabel == nil {
            let labels = LoomDocCatalog.physicsLabels(for: call.callee)
            if !labels.isEmpty {
                let preceding = previousNonSpace(ns, start)
                if preceding == "(" || preceding == "," {
                    let items = labels.sorted().compactMap { label -> LoomCompletionIndex.IndexedItem? in
                        guard let doc = LoomDocCatalog.physicsLabel(call.callee, label) else { return nil }
                        return .init(LoomCompletionItem(label: label, insert: label + ": ", detail: doc.summary, kind: .field,
                                                        signature: doc.signature, summary: doc.summary, doc: doc))
                    }
                    return (range, LoomCompletionIndex.rank(items, partial: partial))
                }
            }
        }

        return (range, bareCompletions(start: start, partial: partial, scope: scope, symbols: symbols, index: index, data: data))
    }

    private static func stringCompletions(call: CallContext?, partial: String, data: LoomCompletionData) -> [LoomCompletionItem] {
        guard let call else { return [] }
        if let lib = data.libraries.last(where: { call.callee.hasPrefix($0.name + ".") }),
           let fn = lib.functions.first(where: { $0.name == call.callee && data.allows($0, permission: LoomDocCatalog.extractPermission(from: $0)) }) {
            let position = call.activeLabel.flatMap { fn.parameters.firstIndex(of: $0) } ?? call.argIndex
            if fn.parameters.indices.contains(position), fn.parameterTypes.indices.contains(position) {
                let type = fn.parameterTypes[position]
                let choices = type.components(separatedBy: " | ").compactMap { option -> String? in
                    guard option.first == "\"", option.last == "\"", option.count > 1 else { return nil }
                    return String(option.dropFirst().dropLast())
                }
                if !choices.isEmpty { return rankValues(choices, detail: fn.parameters[position], partial: partial) }
            }
        }
        switch call.callee {
        case "l10n", "tr", "l10nPlural":
            return LoomCompletionIndex.shared(for: data).stringCompletions(partial: partial, localization: true)
        case let c where imageCalls.contains(c):
            return LoomCompletionIndex.shared(for: data).stringCompletions(partial: partial, localization: false)
        case "formatDate":
            return rankValues(["short", "medium", "long", "full", "time", "dateTime", "shortDateTime", "longDateTime", "mediumDateTime", "dateTimeSeconds", "d MMM yyyy", "MMMM d"], detail: "date style or template", partial: partial)
        case "cursor":
            return rankValues(cursorNames, detail: "cursor", partial: partial)
        case "accessibility":
            return rankValues(accessibilityRoles, detail: "accessibility role", partial: partial)
        case "contentTransition":
            return rankValues(["push", "pushUp", "pushNumeric", "fade", "textMorph", "stream", "pushFromLeft", "pushFromRight", "moveInFromTop", "flip"], detail: "content transition", partial: partial)
        default:
            guard let choices = data.hints.stringChoices[call.callee] else { return [] }
            return rankValues(choices.values, detail: choices.detail, partial: partial)
        }
    }

    private static func dotCompletions(source: String, ns: NSString, range: NSRange, partial: String, scope: DocumentSymbols.CursorScope, afterAwait: Bool, symbols: DocumentSymbols, index: LoomCompletionIndex, data: LoomCompletionData) -> [LoomCompletionItem] {
        let dotPos = range.location - 1
        let chain = dottedChainBefore(ns, dotPos)

        if let root = chain.first {
            if let lib = index.librariesByName[root] {
                let shadowedByLocal = chain.count == 1 && (symbols.hasLocalOrState(named: root, at: dotPos) || symbols.enums[root] != nil || symbols.moduleAliases[root] != nil)
                if !shadowedByLocal {
                    guard symbols.importedLibraries.contains(root) else { return [] }
                    return libraryDotCompletions(lib: lib, chain: chain, partial: partial, scope: scope, afterAwait: afterAwait, data: data)
                }
            }
            if chain.count == 1, let moduleItems = moduleMembers(symbols, alias: root, data: data) {
                return rankLegacy(moduleItems, partial)
            }
            if chain.count == 1, let enumCases = symbols.enums[root]?.cases, !symbols.hasLocalOrState(named: root, at: dotPos) {
                let pool = enumCases.map { c -> LoomCompletionIndex.IndexedItem in
                    let entry = LoomDocEntry(name: c, qualifiedName: "\(root).\(c)", category: "Enum · \(root)", kind: .enumCase, signature: "\(root).\(c)", summary: "Case \(c) of enum \(root).", sourceLocation: symbols.enums[root].map { .document($0.range) })
                    return .init(LoomCompletionItem(label: c, insert: c, detail: root, kind: .enumCase, signature: "\(root).\(c)", summary: entry.summary, doc: entry))
                }
                return LoomCompletionIndex.rank(pool, partial: partial)
            }
            if chain.count == 1, let typeName = symbols.variableType(named: root, at: dotPos),
               let fields = symbols.recordFields(forType: typeName) {
                let pool = fields.map { fieldName, fieldType -> LoomCompletionIndex.IndexedItem in
                    let entry = LoomDocEntry(name: fieldName, qualifiedName: "\(typeName).\(fieldName)", category: "Type · \(typeName)", kind: .field, signature: "\(fieldName): \(fieldType)", returnType: fieldType, summary: "Field \(fieldName) of \(typeName).", sourceLocation: symbols.types[typeName].map { .document($0.range) })
                    return .init(LoomCompletionItem(label: fieldName, insert: fieldName, detail: fieldType, kind: .field, signature: "\(fieldName): \(fieldType)", summary: entry.summary, doc: entry))
                }
                return LoomCompletionIndex.rank(pool, partial: partial)
            }
        }

        if let prev = previousNonSpace(ns, dotPos), ["(", ":", ",", "=", "?", "[", "{"].contains(prev) {
            return leadingDotCompletions(ns: ns, dotPos: dotPos, partial: partial, symbols: symbols, index: index) {
                typedMembers(source, replacing: range, data: data, tokens: symbols.tokens)
            }
        }

        if let typed = typedMembers(source, replacing: range, data: data, tokens: symbols.tokens) {
            return rankLegacy(typed, partial)
        }

        if let root = chain.first, chain.count == 1 {
            if symbols.hasLocalOrState(named: root, at: dotPos) {
                return valueDotCompletions(partial: partial, scope: scope, index: index)
            }
            if root.first?.isUppercase == true {
                return LoomCompletionIndex.rank(scope == .scene3D ? index.modifiers3D : index.modifiers, partial: partial)
            }
            return valueDotCompletions(partial: partial, scope: scope, index: index)
        }

        if let prev = previousNonSpace(ns, dotPos), prev == "}" || prev == ")" {
            if let callName = receiverCallName(ns, closingAt: dotPos - 1) {
                if callName == "for" || callName == "ForEach" {
                    let onMove = index.modifiers.filter { $0.item.label == "onMove" }
                    return LoomCompletionIndex.rank(onMove, partial: partial)
                }
                if callName == "Span" {
                    return LoomCompletionIndex.rank(index.spanModifiers, partial: partial)
                }
                if ["Mesh", "Light", "Voxels", "Terrain", "Model", "GlyphGrass", "NavGrid", "Particles3D", "Panel3D"].contains(callName) || scope == .scene3D {
                    return LoomCompletionIndex.rank(index.modifiers3D, partial: partial)
                }
                if callName.first?.isLowercase == true && index.modifierDocs[callName] == nil && (Builtin.named(callName) != nil || EachOp.named(callName) != nil) {
                    return valueDotCompletions(partial: partial, scope: scope, index: index)
                }
            }
            return LoomCompletionIndex.rank(scope == .scene3D ? index.modifiers3D : index.modifiers, partial: partial)
        }

        return LoomCompletionIndex.rank(index.modifiers, partial: partial)
    }

    private static func libraryDotCompletions(lib: LoomCompletionIndex.IndexedLibrary, chain: [String], partial: String, scope: DocumentSymbols.CursorScope, afterAwait: Bool, data: LoomCompletionData) -> [LoomCompletionItem] {
        func kindAllowed(_ kind: LoomFunction.Kind) -> Bool {
            if afterAwait {
                return scope == .action && kind == .async
            }
            switch scope {
            case .source:
                return kind == .source
            case .action:
                return kind == .action || kind == .pure || kind == .async
            case .topLevel:
                return kind == .pure || kind == .source
            case .view, .scene3D, .textSpans, .typeAnnotation, .typeBody:
                return kind == .pure
            }
        }

        if afterAwait && scope != .action { return [] }

        if chain.count >= 2 {
            let groupName = chain.dropFirst().joined(separator: ".")
            guard let group = lib.groups[groupName] else { return [] }
            let functions = group.functions.filter { kindAllowed($0.function.kind) && data.allows($0.function, permission: $0.permission) }
            return LoomCompletionIndex.rank(functions, partial: partial, label: \.leaf) { $0.completion(named: $0.leaf.name) }
        }

        enum Candidate {
            case group(LoomCompletionIndex.IndexedGroup)
            case function(LoomCompletionIndex.IndexedFunction, LoomCompletionIndex.SearchLabel)

            var search: LoomCompletionIndex.SearchLabel {
                switch self {
                case let .group(group): return group.item.search
                case let .function(_, search): return search
                }
            }

            var item: LoomCompletionItem {
                switch self {
                case let .group(group): return group.item.item
                case let .function(function, search): return function.completion(named: search.name)
                }
            }
        }

        var pool: [Candidate] = []
        for name in lib.sortedGroupNames {
            guard let group = lib.groups[name] else { continue }
            let hasValid = group.functions.contains { kindAllowed($0.function.kind) && data.allows($0.function, permission: $0.permission) }
            if hasValid { pool.append(.group(group)) }
        }
        for function in lib.functions {
            guard kindAllowed(function.function.kind), data.allows(function.function, permission: function.permission) else { continue }
            if function.group == nil || !partial.isEmpty {
                let search = lib.sortedGroupNames.isEmpty ? function.leaf : function.short
                pool.append(.function(function, search))
            }
        }
        return LoomCompletionIndex.rank(pool, partial: partial, label: \.search, make: \.item)
    }

    private static func awaitBareCompletions(partial: String, symbols: DocumentSymbols, index: LoomCompletionIndex, data: LoomCompletionData) -> [LoomCompletionItem] {
        var pool = symbols.functions.filter(\.isAsync).map { fn in
            let doc = symbols.functionDoc(fn)
            return LoomCompletionIndex.IndexedItem(.init(label: fn.name, insert: doc.insertTemplate ?? fn.name, detail: doc.summary, kind: .async, signature: doc.signature, summary: doc.summary, doc: doc))
        }
        for libName in symbols.importedLibraries.sorted() {
            guard let lib = index.librariesByName[libName], lib.hasAsync else { continue }
            let allowed = lib.functions.filter { $0.function.kind == .async && data.allows($0.function, permission: $0.permission) }
            guard !allowed.isEmpty else { continue }
            for fn in allowed {
                pool.append(.init(fn.completion(named: fn.function.name)))
            }
        }
        return LoomCompletionIndex.rank(pool, partial: partial)
    }

    private static func leadingDotCompletions(ns: NSString, dotPos: Int, partial: String, symbols: DocumentSymbols, index: LoomCompletionIndex, typed: () -> [LoomCompletionItem]?) -> [LoomCompletionItem] {
        if let expectedEnum = symbols.expectedEnumName(beforeDotAt: dotPos), let cases = symbols.enums[expectedEnum]?.cases {
            let bare = typed().map { Set($0.map(\.label)) }
            let pool = cases.filter { bare?.contains($0) ?? true }.map { c -> LoomCompletionIndex.IndexedItem in
                let entry = LoomDocEntry(name: c, qualifiedName: "\(expectedEnum).\(c)", category: "Enum · \(expectedEnum)", kind: .enumCase, signature: ".\(c)", summary: "Case .\(c) of enum \(expectedEnum).")
                return .init(LoomCompletionItem(label: c, insert: c, detail: expectedEnum, kind: .enumCase, signature: ".\(c)", summary: entry.summary, doc: entry))
            }
            return LoomCompletionIndex.rank(pool, partial: partial)
        }
        let isComparison = symbols.isComparison(beforeDotAt: dotPos)
        if isComparison, let cases = typed() { return rankLegacy(cases, partial) }
        let context = enclosingCallInfo(ns, dotPos)
        let call = context?.callee
        let fieldCall = call == nil ? enclosingCallInfo(ns, dotPos, throughList: true)?.callee : nil
        if call == "joint", context?.activeLabel == "color" { return LoomCompletionIndex.rank(index.colorTokens, partial: partial) }
        if let call, ["body", "body3d", "joint", "joint3d"].contains(call) {
            let labels: Set<String>
            switch call {
            case "body": labels = Codegen.bodyTypes.union(["box", "circle", "capsule", "rounded"])
            case "body3d": labels = Codegen.body3DTypes.union(Codegen.body3DShapes)
            case "joint": labels = Codegen.jointKinds
            default: labels = Codegen.joint3DKinds
            }
            let pool = context?.activeLabel == "material" ? Codegen.physicsMaterials : labels
            return physicsKinds(pool, call: call, label: context?.activeLabel, partial: partial)
        }
        if fieldCall == "Physics" || fieldCall == "Scene3D" {
            return physicsKinds(Codegen.fieldKinds, call: "fields", label: nil, partial: partial)
        }
        if let call, colorModifiers.contains(call) {
            return LoomCompletionIndex.rank(index.colorTokens, partial: partial)
        } else if call == "font" {
            let weights = weightValues.map { w -> LoomCompletionIndex.IndexedItem in
                let e = LoomDocEntry(name: w, qualifiedName: ".\(w)", category: "Font Weight", kind: .token, signature: ".\(w)", summary: "Font weight .\(w).")
                return .init(LoomCompletionItem(label: w, insert: w, detail: "font weight", kind: .token, signature: ".\(w)", summary: e.summary, doc: e))
            }
            return LoomCompletionIndex.rank(index.fontStyles + weights, partial: partial)
        } else if call == "weight" || call == "fontWeight" || (call == "symbol" && context?.activeLabel == "weight") {
            return rankValues(weightValues, detail: "font weight", partial: partial)
        } else if call == "frame", ["maxWidth", "maxHeight"].contains(context?.activeLabel) {
            return rankValues(["infinity"], detail: "size", partial: partial)
        } else if call == "layoutDirection" {
            return rankValues(["leftToRight", "rightToLeft"], detail: "layout direction", partial: partial)
        } else if call == "ZStack" {
            return rankValues(anchorValues, detail: "alignment", partial: partial)
        } else if call == "ScrollView", context?.activeLabel == "anchor" {
            return rankValues(["bottom"], detail: "scroll anchor", partial: partial)
        } else if call == "fontDesign" {
            return rankValues(fontDesignValues, detail: "font design", partial: partial)
        } else if call == "justify" {
            return rankValues(justifyValues, detail: "justify", partial: partial)
        } else if call == "transition" {
            return rankValues(transitionValues, detail: "transition", partial: partial)
        } else if call == "animation" || call == "colorAnimation" {
            return rankValues(animationCurves, detail: "animation curve", partial: partial)
        } else if call == "markdown" {
            return rankValues(["rich", "links", "medium"], detail: "markdown mode", partial: partial)
        } else if call == "anchor" {
            return rankValues(anchorValues, detail: "anchor point", partial: partial)
        } else if call == "Terrain", context?.activeLabel == "style" {
            return rankValues(["smooth", "blocks"], detail: "terrain style", partial: partial)
        } else if call == "Terrain", context?.activeLabel == "height" {
            let sources = [("noise", "seed:, amplitude:, scale:, octaves:"), ("flat", "height"), ("grid", "rows")].map { name, arguments in
                LoomCompletionIndex.IndexedItem(LoomCompletionItem(label: name, insert: name + "(", detail: "terrain height source", kind: .value, signature: ".\(name)(\(arguments))"))
            }
            return LoomCompletionIndex.rank(sources, partial: partial)
        } else if call == "Mesh" {
            return rankValues(["box", "sphere", "plane", "cylinder"], detail: "mesh shape", partial: partial)
        } else if call == "Light" {
            return rankValues(["directional", "ambient", "point"], detail: "light kind", partial: partial)
        } else if call == "material" {
            let mats = ["lambert", "unlit", "pbr", "glyphs", "water"].map { m -> LoomCompletionIndex.IndexedItem in
                let e = LoomDocEntry(name: m, qualifiedName: ".\(m)", category: "3D Material", kind: .value, signature: ".\(m)(...)", summary: "3D shading material .\(m).")
                return .init(LoomCompletionItem(label: m, insert: m + "(", detail: "material", kind: .value, signature: e.signature, summary: e.summary, doc: e))
            }
            return LoomCompletionIndex.rank(mats, partial: partial)
        } else if call == "Panel3D" {
            return rankValues(["layers", "texture", "auto", "front", "back"], detail: "panel option", partial: partial)
        } else if call == "Scene3D" {
            let cams = ["perspective", "ortho", "follow"].map { c -> LoomCompletionIndex.IndexedItem in
                let e = LoomDocEntry(name: c, qualifiedName: ".\(c)", category: "3D Camera", kind: .value, signature: ".\(c)(...)", summary: "3D camera projection .\(c).")
                return .init(LoomCompletionItem(label: c, insert: c + "(", detail: "camera", kind: .value, signature: e.signature, summary: e.summary, doc: e))
            }
            return LoomCompletionIndex.rank(cams, partial: partial)
        } else if call == "truncation" || call == "lineBreak" {
            return rankValues(["tail", "middle", "head", "balance", "clip"], detail: "truncation", partial: partial)
        } else if call == "ScrollView" || call == "Scroll" || call == "List" {
            return rankValues(["horizontal", "vertical"], detail: "axis", partial: partial)
        } else if call == "Chart" || call == "ChartPreview" || call == "ChartLegend" {
            return rankValues(["line", "area", "stackedArea", "bars", "stackedBars", "percent", "step", "pie", "glass", "classic", "glassFill", "auto", "day", "hour", "minutes5", "timeOfDay"], detail: "chart", partial: partial)
        } else if let call, ["align", "alignment", "alignSelf", "textAlign", "VStack", "HStack"].contains(call) {
            let list = alignValues + (call == "textAlign" ? ["natural"] : []) + (call == "HStack" || call == "align" || call == "alignment" ? ["firstBaseline"] : [])
            return rankValues(list, detail: "alignment", partial: partial)
        }
        if !isComparison, let cases = typed() { return rankLegacy(cases, partial) }
        var fallback = index.colorTokens
        for a in alignValues {
            let e = LoomDocEntry(name: a, qualifiedName: ".\(a)", category: "Alignment", kind: .value, signature: ".\(a)", summary: "Alignment value .\(a).")
            fallback.append(.init(LoomCompletionItem(label: a, insert: a, detail: "value", kind: .value, signature: ".\(a)", summary: e.summary, doc: e)))
        }
        return LoomCompletionIndex.rank(fallback, partial: partial)
    }

    private static func valueDotCompletions(partial: String, scope: DocumentSymbols.CursorScope, index: LoomCompletionIndex) -> [LoomCompletionItem] {
        var pool: [LoomCompletionIndex.IndexedItem] = []
        if scope == .action {
            let cancelEntry = LoomDocCatalog.cancelTimerEntry
            pool.append(.init(LoomCompletionItem(label: "cancel", insert: "cancel()", detail: cancelEntry.summary, kind: .timer, signature: cancelEntry.signature, summary: cancelEntry.summary, doc: cancelEntry)))
            let actionMethods: [(String, String, String)] = [
                ("toggle", "toggle()", "Flips a boolean state slot or mutable variable."),
                ("append", "append()", "Appends an item to a list state slot or variable."),
                ("remove", "remove(at: )", "Removes the element at index from a list."),
            ]
            for (name, insert, summary) in actionMethods {
                let entry = LoomDocEntry(name: name, qualifiedName: ".\(name)", category: "Actions", kind: .action, signature: ".\(insert)", summary: summary, insertTemplate: insert)
                pool.append(.init(LoomCompletionItem(label: name, insert: insert, detail: summary, kind: .action, signature: entry.signature, summary: summary, doc: entry)))
            }
        }
        let props: [(String, String, String)] = [
            ("count", "int", "Number of items in a list or characters in a string."),
            ("isEmpty", "bool", "True when the list or string is empty."),
            ("first", "any?", "First element of a list, or nil."),
            ("last", "any?", "Last element of a list, or nil."),
            ("upper", "string", "Uppercase copy of a string."),
            ("lower", "string", "Lowercase copy of a string."),
        ]
        for (name, type, summary) in props {
            let entry = LoomDocEntry(name: name, qualifiedName: ".\(name)", category: "Properties", kind: .field, signature: ".\(name) -> \(type)", returnType: type, summary: summary)
            pool.append(.init(LoomCompletionItem(label: name, insert: name, detail: type, kind: .field, signature: entry.signature, summary: summary, doc: entry)))
        }
        pool.append(contentsOf: index.stdlibMethods)
        var seen = Set<String>()
        pool = pool.filter { seen.insert($0.item.label).inserted }
        return LoomCompletionIndex.rank(pool, partial: partial)
    }

    private static func bareCompletions(start: Int, partial: String, scope: DocumentSymbols.CursorScope, symbols: DocumentSymbols, index: LoomCompletionIndex, data: LoomCompletionData) -> [LoomCompletionItem] {
        var pool: [LoomCompletionIndex.IndexedItem] = []

        for local in symbols.localsInScope(at: start) {
            let entry = symbols.localDoc(local)
            pool.append(.init(LoomCompletionItem(label: local.name, insert: local.name, detail: entry.summary, kind: .state, signature: entry.signature, summary: entry.summary, doc: entry)))
        }
        for state in symbols.states {
            let entry = symbols.stateDoc(state)
            pool.append(.init(LoomCompletionItem(label: state.name, insert: state.name, detail: entry.summary, kind: .state, signature: entry.signature, summary: entry.summary, doc: entry)))
        }
        for fn in symbols.functions where !fn.isAsync {
            let entry = symbols.functionDoc(fn)
            pool.append(.init(LoomCompletionItem(label: fn.name, insert: fn.name + "()", detail: entry.summary, kind: .pure, signature: entry.signature, summary: entry.summary, doc: entry)))
        }

        if scope == .action {
            pool.append(contentsOf: index.timers)
            for libName in symbols.importedLibraries.sorted() {
                guard let lib = index.librariesByName[libName] else { continue }
                let hasUsable = lib.functions.contains { ($0.function.kind == .action || $0.function.kind == .pure || $0.function.kind == .async) && data.allows($0.function, permission: $0.permission) }
                if hasUsable { pool.append(lib.bareItem) }
            }
            pool.append(contentsOf: moduleAliasItems(symbols))
            for enumName in symbols.enums.keys.sorted() {
                if let entry = symbols.enumDoc(enumName) {
                    pool.append(.init(LoomCompletionItem(label: enumName, insert: enumName, detail: entry.summary, kind: .type, signature: entry.signature, summary: entry.summary, doc: entry)))
                }
            }
            pool.append(contentsOf: index.actionKeywords)
            for item in unaliasedModuleItems(symbols, data: data) where item.kind != .component {
                pool.append(.init(item))
            }
            pool.append(contentsOf: index.stdlib)
        } else {
            for comp in symbols.components {
                let entry = symbols.componentDoc(comp)
                let args = comp.params.map { "\($0.name): " }.joined(separator: ", ")
                let insert = comp.params.isEmpty ? "\(comp.name)()" : "\(comp.name)(\(args))"
                pool.append(.init(LoomCompletionItem(label: comp.name, insert: insert, detail: entry.summary, kind: .component, signature: entry.signature, summary: entry.summary, doc: entry)))
            }
            for item in unaliasedModuleItems(symbols, data: data) {
                pool.append(.init(item))
            }
            pool.append(contentsOf: index.preludeComponents)
            pool.append(contentsOf: scope == .scene3D ? index.views3D : index.views)
            for libName in symbols.importedLibraries.sorted() {
                guard let lib = index.librariesByName[libName] else { continue }
                let hasUsable = lib.functions.contains { fn in
                    let kindOK = scope == .topLevel || fn.function.kind == .pure
                    return kindOK && data.allows(fn.function, permission: fn.permission)
                }
                if hasUsable { pool.append(lib.bareItem) }
            }
            pool.append(contentsOf: moduleAliasItems(symbols))
            for enumName in symbols.enums.keys.sorted() {
                if let entry = symbols.enumDoc(enumName) {
                    pool.append(.init(LoomCompletionItem(label: enumName, insert: enumName, detail: entry.summary, kind: .type, signature: entry.signature, summary: entry.summary, doc: entry)))
                }
            }
            pool.append(contentsOf: index.topLevelKeywords)
            pool.append(contentsOf: index.stdlib)
        }

        var seen = Set<String>()
        pool = pool.filter { seen.insert($0.item.label).inserted }
        return LoomCompletionIndex.rank(pool, partial: partial)
    }

    private static func moduleAliasItems(_ symbols: DocumentSymbols) -> [LoomCompletionIndex.IndexedItem] {
        symbols.moduleAliases.keys.sorted().map { alias in
            let entry = LoomDocEntry(name: alias, qualifiedName: alias, category: "Module", kind: .library, signature: "import \(alias) from \"\(symbols.moduleAliases[alias] ?? "")\"", summary: "Imported module \(alias).")
            return .init(LoomCompletionItem(label: alias, insert: alias + ".", detail: entry.summary, kind: .library, signature: entry.signature, summary: entry.summary, doc: entry, retriggerCompletion: true))
        }
    }

    private static func rankValues(_ values: [String], detail: String, partial: String) -> [LoomCompletionItem] {
        let pool = values.map { v -> LoomCompletionIndex.IndexedItem in
            let entry = LoomDocEntry(name: v, qualifiedName: ".\(v)", category: detail.capitalized, kind: .value, signature: ".\(v)", summary: "\(detail.capitalized) option \(v).")
            return .init(LoomCompletionItem(label: v, insert: v, detail: detail, kind: .value, signature: ".\(v)", summary: entry.summary, doc: entry))
        }
        return LoomCompletionIndex.rank(pool, partial: partial)
    }

    static func rankLegacy(_ items: [LoomCompletionItem], _ partial: String) -> [LoomCompletionItem] {
        LoomCompletionIndex.rank(items.map { .init($0) }, partial: partial)
    }

    package static func isIdentScalar(_ scalar: Unicode.Scalar) -> Bool {
        CharacterSet.alphanumerics.contains(scalar) || scalar == "_"
    }

    static func wordBefore(_ ns: NSString, _ dot: Int) -> String {
        var s = dot
        while s > 0, let scalar = Unicode.Scalar(ns.character(at: s - 1)), isIdentScalar(scalar) { s -= 1 }
        return ns.substring(with: NSRange(location: s, length: max(0, dot - s)))
    }

    static func dottedChainBefore(_ ns: NSString, _ dot: Int) -> [String] {
        var parts: [String] = []
        var end = dot
        while end > 0 {
            var s = end
            while s > 0, let scalar = Unicode.Scalar(ns.character(at: s - 1)), isIdentScalar(scalar) { s -= 1 }
            guard s < end else { break }
            parts.append(ns.substring(with: NSRange(location: s, length: end - s)))
            if s > 0 && ns.character(at: s - 1) == 46 {
                end = s - 1
            } else {
                break
            }
        }
        return parts.reversed()
    }

    static func receiverCallName(_ ns: NSString, closingAt index: Int) -> String? {
        var i = index
        while i >= 0, ns.character(at: i) == 32 || ns.character(at: i) == 9 { i -= 1 }
        guard i >= 0 else { return nil }
        let closeChar = ns.character(at: i)
        if closeChar == 125 {
            var depth = 0
            while i >= 0 {
                let c = ns.character(at: i)
                if c == 125 { depth += 1 }
                else if c == 123 {
                    depth -= 1
                    if depth == 0 {
                        i -= 1
                        break
                    }
                }
                i -= 1
            }
            while i >= 0, ns.character(at: i) == 32 || ns.character(at: i) == 9 || ns.character(at: i) == 10 { i -= 1 }
            if i >= 0 && ns.character(at: i) == 41 {
                return receiverCallName(ns, closingAt: i)
            }
            let line = lineBefore(ns, i + 1).trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("for ") || line.hasPrefix("ForEach ") { return "for" }
            let word = wordBefore(ns, i + 1)
            return word.isEmpty ? nil : word
        }
        if closeChar == 41 {
            var depth = 0
            while i >= 0 {
                let c = ns.character(at: i)
                if c == 41 { depth += 1 }
                else if c == 40 {
                    depth -= 1
                    if depth == 0 {
                        let word = wordBefore(ns, i)
                        return word.isEmpty ? nil : word
                    }
                }
                i -= 1
            }
        }
        return nil
    }

    static func lineBefore(_ ns: NSString, _ index: Int) -> String {
        var s = index
        while s > 0 && ns.character(at: s - 1) != 10 { s -= 1 }
        return ns.substring(with: NSRange(location: s, length: max(0, index - s)))
    }

    static func previousNonSpace(_ ns: NSString, _ index: Int) -> Character? {
        var i = index - 1
        while i >= 0 {
            let c = Character(Unicode.Scalar(ns.character(at: i)) ?? " ")
            if !c.isWhitespace { return c }
            i -= 1
        }
        return nil
    }

    private enum ScanRegion {
        case code
        case interpolation(Int)
        case quotedString
        case rawString
        case lineComment
        case blockComment

        var endsAtLineBreak: Bool {
            switch self {
            case .rawString, .blockComment: return false
            case .code, .interpolation, .quotedString, .lineComment: return true
            }
        }
    }

    private enum CursorContext {
        case code
        case string
        case comment
    }

    private static func cursorContext(_ ns: NSString, _ cursor: Int) -> CursorContext {
        let limit = max(0, min(cursor, ns.length))
        var stack: [ScanRegion] = [.code]
        var i = 0
        while i < limit {
            let c = ns.character(at: i)
            let next: unichar = i + 1 < limit ? ns.character(at: i + 1) : 0
            if c == 10, stack[stack.count - 1].endsAtLineBreak {
                stack = [.code]
                i += 1
                continue
            }
            switch stack[stack.count - 1] {
            case .code:
                if c == 47 && next == 47 {
                    stack.append(.lineComment)
                    i += 2
                    continue
                }
                if c == 47 && next == 42 {
                    stack.append(.blockComment)
                    i += 2
                    continue
                }
                if c == 34 {
                    if i + 2 < limit && next == 34 && ns.character(at: i + 2) == 34 {
                        stack.append(.rawString)
                        i += 3
                        continue
                    }
                    stack.append(.quotedString)
                }
            case let .interpolation(depth):
                if c == 47 && next == 47 {
                    stack.append(.lineComment)
                    i += 2
                    continue
                }
                if c == 47 && next == 42 {
                    stack.append(.blockComment)
                    i += 2
                    continue
                }
                if c == 34 {
                    if i + 2 < limit && next == 34 && ns.character(at: i + 2) == 34 {
                        stack.append(.rawString)
                        i += 3
                        continue
                    }
                    stack.append(.quotedString)
                } else if c == 40 {
                    stack[stack.count - 1] = .interpolation(depth + 1)
                } else if c == 41 {
                    if depth > 1 {
                        stack[stack.count - 1] = .interpolation(depth - 1)
                    } else {
                        stack.removeLast()
                    }
                }
            case .quotedString:
                if c == 92 {
                    if i + 1 < limit {
                        if next == 40 { stack.append(.interpolation(1)) }
                        i += next == 10 ? 1 : 2
                        continue
                    }
                } else if c == 34 {
                    stack.removeLast()
                }
            case .rawString:
                if c == 34 && i + 2 < limit && next == 34 && ns.character(at: i + 2) == 34 {
                    stack.removeLast()
                    i += 3
                    continue
                }
            case .lineComment:
                break
            case .blockComment:
                if c == 42 && next == 47 {
                    stack.removeLast()
                    i += 2
                    continue
                }
            }
            i += 1
        }
        switch stack[stack.count - 1] {
        case .quotedString, .rawString: return .string
        case .lineComment, .blockComment: return .comment
        case .code, .interpolation: return .code
        }
    }

    static func isInsideString(_ ns: NSString, _ cursor: Int) -> Bool {
        cursorContext(ns, cursor) == .string
    }

    static func isInsideComment(_ ns: NSString, _ cursor: Int) -> Bool {
        cursorContext(ns, cursor) == .comment
    }

    static func stringStartBefore(_ ns: NSString, _ cursor: Int) -> Int {
        var i = cursor - 1
        while i >= 0 {
            if ns.character(at: i) == 34 {
                var backslashes = 0
                var j = i - 1
                while j >= 0 && ns.character(at: j) == 92 { backslashes += 1; j -= 1 }
                if backslashes % 2 == 0 { return i }
            }
            i -= 1
        }
        return 0
    }

    struct CallContext {
        let callee: String
        let calleeStart: Int
        let isModifier: Bool
        let argIndex: Int
        let activeLabel: String?
    }

    private static func physicsKinds(_ values: Set<String>, call: String, label: String?, partial: String) -> [LoomCompletionItem] {
        let items = values.sorted().compactMap { value -> LoomCompletionIndex.IndexedItem? in
            guard let doc = LoomDocCatalog.physicsKind(call, label: label, name: value) else { return nil }
            return .init(LoomCompletionItem(label: value, insert: value + (call == "fields" ? "(" : ""), detail: doc.summary,
                                            kind: .enumCase, signature: doc.signature, summary: doc.summary, doc: doc))
        }
        return LoomCompletionIndex.rank(items, partial: partial)
    }

    static func enclosingCallInfo(_ ns: NSString, _ cursor: Int, throughList: Bool = false) -> CallContext? {
        var parenDepth = 0
        var bracketDepth = 0
        var braceDepth = 0
        var commas = 0
        var lastSepPos = cursor
        var inStr = false
        let limit = max(0, cursor - 4096)
        var i = cursor - 1
        while i >= limit {
            let c = ns.character(at: i)
            if c == 34 {
                var backslashes = 0
                var j = i - 1
                while j >= 0 && ns.character(at: j) == 92 { backslashes += 1; j -= 1 }
                if backslashes % 2 == 0 { inStr.toggle() }
                i -= 1
                continue
            }
            if inStr { i -= 1; continue }
            if c == 41 { parenDepth += 1 }
            else if c == 93 { bracketDepth += 1 }
            else if c == 125 { braceDepth += 1 }
            else if c == 91 { if bracketDepth > 0 { bracketDepth -= 1 } else if !throughList { return nil } }
            else if c == 123 { if braceDepth > 0 { braceDepth -= 1 } else { return nil } }
            else if c == 44 && parenDepth == 0 && bracketDepth == 0 && braceDepth == 0 {
                if commas == 0 { lastSepPos = i + 1 }
                commas += 1
            } else if c == 40 {
                if parenDepth == 0 && bracketDepth == 0 && braceDepth == 0 {
                    if commas == 0 { lastSepPos = i + 1 }
                    var end = i
                    while end > 0 && ns.character(at: end - 1) == 32 { end -= 1 }
                    let chain = dottedChainBefore(ns, end)
                    guard !chain.isEmpty else { return nil }
                    let calleeStart = end - chain.joined(separator: ".").utf16.count
                    let isModifier = chain.count == 1 && calleeStart > 0 && ns.character(at: calleeStart - 1) == 46
                    let activeSegment = ns.substring(with: NSRange(location: lastSepPos, length: max(0, cursor - lastSepPos))).trimmingCharacters(in: .whitespacesAndNewlines)
                    var activeLabel: String?
                    if let colon = activeSegment.firstIndex(of: ":") {
                        let candidate = activeSegment[..<colon].trimmingCharacters(in: .whitespaces)
                        if !candidate.isEmpty && candidate.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) {
                            activeLabel = candidate
                        }
                    }
                    let callee = chain.joined(separator: ".")
                    return CallContext(callee: callee, calleeStart: calleeStart, isModifier: isModifier, argIndex: commas, activeLabel: activeLabel)
                }
                if parenDepth > 0 { parenDepth -= 1 }
            }
            i -= 1
        }
        return nil
    }
}

extension LoomCompletion {
    public static func signature(_ source: String, cursor: Int, data: LoomCompletionData) -> String? {
        let ns = source as NSString
        let cursor = max(0, min(cursor, ns.length))
        guard !isInsideComment(ns, cursor) else { return nil }
        let start = isInsideString(ns, cursor) ? stringStartBefore(ns, cursor) : cursor
        guard let ctx = enclosingCallInfo(ns, start) else { return nil }
        let components = LoomSyntax.components(source) + (data.prelude.map { LoomSyntax.components($0) } ?? [])
        if let c = components.first(where: { $0.name == ctx.callee }) {
            return "\(c.name)(" + c.parameters.map { "\($0):" }.joined(separator: " ") + ")"
        }
        if let legacy = viewSignatures[ctx.callee] { return legacy }
        return signatureHelp(source, cursor: cursor, data: data)?.signature
    }

    public static func signatureHelp(_ source: String, cursor: Int, data: LoomCompletionData) -> LoomSignatureHelp? {
        let ns = source as NSString
        let cursor = max(0, min(cursor, ns.length))
        guard !isInsideComment(ns, cursor) else { return nil }
        let probe = isInsideString(ns, cursor) ? stringStartBefore(ns, cursor) : cursor
        guard let ctx = enclosingCallInfo(ns, probe) else { return nil }

        let index = LoomCompletionIndex.shared(for: data)
        let dotted = ctx.callee.contains(".")
        let locals = dotted ? nil : data.localCallables(in: source)
        lazy var symbols = locals ?? data.documentSymbols(for: source)

        var entry: LoomDocEntry?
        if let locals, let docComp = locals.components.first(where: { $0.name == ctx.callee }) {
            entry = locals.componentDoc(docComp)
        } else if let locals, let docFn = locals.functions.first(where: { $0.name == ctx.callee }) {
            entry = locals.functionDoc(docFn)
        } else if Codegen.fieldKinds.contains(ctx.callee), ctx.isModifier,
                  let container = enclosingCallInfo(ns, ctx.calleeStart - 1, throughList: true),
                  ["Physics", "Scene3D"].contains(container.callee) {
            let params = LoomDocCatalog.physicsParameters(ctx.callee)
            entry = LoomDocEntry(name: ctx.callee, qualifiedName: ".\(ctx.callee)", category: "Physics", kind: .enumCase,
                                 signature: ".\(ctx.callee)(" + params.map(\.displayLabel).joined(separator: ", ") + ")",
                                 parameters: params, summary: LoomDocCatalog.physicsKind("fields", label: nil, name: ctx.callee)?.summary ?? "")
        } else if ctx.isModifier, let mod = index.modifierDocs[ctx.callee] {
            entry = mod
        } else if dotted, let libraryName = ctx.callee.split(separator: ".").first,
                  symbols.moduleAliases[String(libraryName)] == nil, let library = index.librariesByName[String(libraryName)] {
            entry = libraryEntry(library, name: ctx.callee, afterAwait: symbols.isAfterAwait(at: ctx.calleeStart, dotted: false), data: data)
        } else if let found = index.doc(named: ctx.callee) {
            if let access = found.access, !data.allows(access: access, permission: found.permission) {
                entry = nil
            } else {
                entry = found
            }
        } else if let mod = index.modifierDocs[ctx.callee] {
            entry = mod
        } else if dotted {
            let parts = ctx.callee.split(separator: ".").map(String.init)
            if parts.count == 2, let members = moduleMembers(symbols, alias: parts[0], data: data),
               let found = members.first(where: { $0.label == parts[1] }) {
                entry = found.doc
            }
        } else {
            entry = unaliasedModuleItems(symbols, data: data).first { $0.label == ctx.callee }?.doc
        }

        guard let doc = entry else { return nil }
        let params = doc.parameters
        var active = ctx.argIndex
        if let label = ctx.activeLabel, let matched = params.firstIndex(where: { $0.name == label }) {
            active = matched
        } else if !params.isEmpty {
            active = min(max(0, active), params.count - 1)
        }
        return LoomSignatureHelp(
            name: doc.qualifiedName,
            signature: doc.signature,
            parameters: params,
            activeParameter: params.isEmpty ? -1 : active,
            summary: doc.summary,
            doc: doc
        )
    }

    public static func documentation(_ source: String, at cursor: Int, data: LoomCompletionData) -> (range: NSRange, doc: LoomDocEntry)? {
        let ns = source as NSString
        let length = ns.length
        guard length > 0 else { return nil }
        let pos = max(0, min(cursor, length - 1))
        if isInsideComment(ns, pos) { return nil }

        if isInsideString(ns, pos) {
            let strStart = stringStartBefore(ns, pos)
            var strEnd = pos
            while strEnd < length && ns.character(at: strEnd) != 34 && ns.character(at: strEnd) != 10 { strEnd += 1 }
            let keyRange = NSRange(location: strStart + 1, length: max(0, strEnd - strStart - 1))
            let key = ns.substring(with: keyRange)
            if let call = enclosingCallInfo(ns, strStart)?.callee {
                if ["l10n", "tr", "l10nPlural"].contains(call) {
                    let doc = LoomDocEntry(name: key, qualifiedName: "l10n(\"\(key)\")", category: "Localization", kind: .string, signature: "l10n(\"\(key)\") -> string", returnType: "string", summary: "Localized string key \"\(key)\".")
                    return (keyRange, doc)
                }
                if imageCalls.contains(call) {
                    let doc = LoomDocEntry(name: key, qualifiedName: key, category: "Images", kind: .string, signature: "Image(\"\(key)\")", summary: "Theme image, SF Symbol, or host image source \"\(key)\".")
                    return (keyRange, doc)
                }
            }
            return nil
        }

        var wordStart = pos
        while wordStart > 0, let s = Unicode.Scalar(ns.character(at: wordStart - 1)), isIdentScalar(s) { wordStart -= 1 }
        var wordEnd = pos
        while wordEnd < length, let s = Unicode.Scalar(ns.character(at: wordEnd)), isIdentScalar(s) { wordEnd += 1 }
        guard wordEnd > wordStart else { return nil }
        let wordRange = NSRange(location: wordStart, length: wordEnd - wordStart)
        let word = ns.substring(with: wordRange)

        let index = LoomCompletionIndex.shared(for: data)
        let symbols = data.documentSymbols(for: source)
        let precedingDot = wordStart > 0 && ns.character(at: wordStart - 1) == 46
        if !precedingDot, ns.substring(from: wordEnd).trimmingCharacters(in: .whitespaces).hasPrefix(":"), let context = enclosingCallInfo(ns, wordStart),
           let doc = LoomDocCatalog.physicsLabel(context.callee, word) { return (wordRange, doc) }
        if precedingDot, let context = enclosingCallInfo(ns, wordStart - 1),
           let doc = LoomDocCatalog.physicsKind(context.callee, label: context.activeLabel, name: word) { return (wordRange, doc) }
        if precedingDot, let context = enclosingCallInfo(ns, wordStart - 1, throughList: true),
           ["Physics", "Scene3D"].contains(context.callee),
           let doc = LoomDocCatalog.physicsKind("fields", label: nil, name: word) { return (wordRange, doc) }
        if precedingDot {
            let prefixChain = dottedChainBefore(ns, wordStart - 1)
            if !prefixChain.isEmpty {
                let fullChain = prefixChain + [word]
                let fullName = fullChain.joined(separator: ".")
                if symbols.moduleAliases[prefixChain[0]] == nil, let lib = index.librariesByName[prefixChain[0]] {
                    let startLoc = max(0, wordEnd - (fullName as NSString).length)
                    if let entry = libraryEntry(lib, name: fullName, afterAwait: symbols.isAfterAwait(at: startLoc, dotted: false), data: data) {
                        return (NSRange(location: startLoc, length: wordEnd - startLoc), entry)
                    }
                    if let group = lib.groups[fullChain.dropFirst().joined(separator: ".")],
                       data.trust.allows(group.minAccess) {
                        let startLoc = wordEnd - (fullName as NSString).length
                        return (NSRange(location: max(0, startLoc), length: wordEnd - max(0, startLoc)), group.entry)
                    }
                }
                if prefixChain.count == 1, let members = moduleMembers(symbols, alias: prefixChain[0], data: data),
                   let member = members.first(where: { $0.label == word }), let doc = member.doc {
                    return (wordRange, doc)
                }
                if prefixChain.count == 1, let enumInfo = symbols.enums[prefixChain[0]], enumInfo.cases.contains(word) {
                    let doc = LoomDocEntry(name: word, qualifiedName: "\(prefixChain[0]).\(word)", category: "Enum · \(prefixChain[0])", kind: .enumCase, signature: "\(prefixChain[0]).\(word)", summary: "Case \(word) of enum \(prefixChain[0]).", sourceLocation: .document(enumInfo.range))
                    return (wordRange, doc)
                }
                if prefixChain.count == 1, let typeName = symbols.variableType(named: prefixChain[0], at: wordStart),
                   let fields = symbols.recordFields(forType: typeName),
                   let field = fields.first(where: { $0.0 == word }) {
                    let doc = LoomDocEntry(name: word, qualifiedName: "\(typeName).\(word)", category: "Type · \(typeName)", kind: .field, signature: "\(word): \(field.1)", returnType: field.1, summary: "Field \(word) of record type \(typeName).", sourceLocation: symbols.types[typeName].map { .document($0.range) })
                    return (wordRange, doc)
                }
            }

            func typedMember() -> LoomDocEntry? {
                typedMembers(source, replacing: wordRange, data: data, tokens: symbols.tokens)?.first { $0.label == word }?.doc
            }
            if readsValue(ns, dotAt: wordStart - 1, chain: prefixChain, symbols: symbols, index: index) {
                if let field = typedMember() { return (wordRange, field) }
                if word == "cancel" { return (wordRange, LoomDocCatalog.cancelTimerEntry) }
                return index.doc(named: word).flatMap { $0.kind == .stdlib ? (wordRange, $0) : nil }
            }
            if let call = enclosingCallInfo(ns, wordStart - 1)?.callee {
                if colorModifiers.contains(call), let tok = index.colorTokens.first(where: { $0.item.label == word })?.item.doc {
                    return (wordRange, tok)
                }
                if call == "font", let tok = index.fontStyles.first(where: { $0.item.label == word })?.item.doc {
                    return (wordRange, tok)
                }
            }
            if word == "cancel" {
                return (wordRange, LoomDocCatalog.cancelTimerEntry)
            }
            if let modDoc = index.modifierDocs[word] {
                return (wordRange, modDoc)
            }
            if let stdDoc = index.doc(named: word), stdDoc.kind == .stdlib {
                return (wordRange, stdDoc)
            }
            return typedMember().map { (wordRange, $0) }
        }

        if let declared = symbols.locals.first(where: { $0.range == wordRange }) {
            return (wordRange, symbols.localDoc(declared))
        }
        if isLabel(ns, wordRange) {
            guard let call = signatureHelp(source, cursor: wordStart, data: data) else { return nil }
            guard let parameter = call.parameters.first(where: { $0.name == word }) else { return index.doc(named: word).map { (wordRange, $0) } }
            let doc = LoomDocEntry(name: word, qualifiedName: word, category: call.name, kind: .field, signature: parameter.displayLabel, returnType: parameter.type, summary: parameter.summary ?? "Parameter \(word) of \(call.name).", sourceLocation: call.doc?.sourceLocation)
            return (wordRange, doc)
        }
        if let docComp = symbols.components.first(where: { $0.name == word }) {
            return (wordRange, symbols.componentDoc(docComp))
        }
        if let docFn = symbols.functions.first(where: { $0.name == word }) {
            return (wordRange, symbols.functionDoc(docFn))
        }
        let namedType = symbols.typeDoc(word) ?? symbols.enumDoc(word)
        if let namedType, symbols.scope(at: wordStart) == .typeAnnotation {
            return (wordRange, namedType)
        }
        if let local = symbols.localForDocumentation(named: word, at: wordStart) {
            return (wordRange, symbols.localDoc(local))
        }
        if let docState = symbols.states.first(where: { $0.name == word }) {
            return (wordRange, symbols.stateDoc(docState))
        }
        if let namedType {
            return (wordRange, namedType)
        }
        if let handler = symbols.handlers.first(where: { $0.name == word }) {
            return (wordRange, symbols.handlerDoc(handler))
        }
        if let lib = index.librariesByName[word], data.trust.allows(lib.minAccess) {
            return (wordRange, lib.entry)
        }
        if let doc = unaliasedModuleItems(symbols, data: data).first(where: { $0.label == word })?.doc {
            return (wordRange, doc)
        }
        if let doc = index.doc(named: word) {
            if let access = doc.access, !data.allows(access: access, permission: doc.permission) {
                return nil
            }
            return (wordRange, doc)
        }
        return nil
    }

    private static func readsValue(_ ns: NSString, dotAt dotPos: Int, chain: [String], symbols: DocumentSymbols, index: LoomCompletionIndex) -> Bool {
        if let root = chain.first { return root.first?.isUppercase != true }
        guard dotPos > 0 else { return false }
        switch ns.character(at: dotPos - 1) {
        case 63, 93: return true
        case 41:
            guard let call = receiverCallName(ns, closingAt: dotPos - 1), index.modifierDocs[call] == nil else { return false }
            return Builtin.named(call) != nil || EachOp.named(call) != nil || symbols.functions.contains { $0.name == call }
        default: return false
        }
    }

    private static func isLabel(_ ns: NSString, _ word: NSRange) -> Bool {
        var next = NSMaxRange(word)
        while next < ns.length, ns.character(at: next) == 32 { next += 1 }
        guard next < ns.length, ns.character(at: next) == 58, let previous = previousNonSpace(ns, word.location) else { return false }
        return ["(", ",", "[", "{"].contains(previous)
    }

    public static func browserSections(source: String, data: LoomCompletionData, query: String = "", filter: LoomBrowserFilter = .all) -> [LoomBrowserSection] {
        var search = LoomBrowserSearch()
        return browserSections(source: source, data: data, query: query, filter: filter, search: &search)
    }

    package static func browserSections(source: String, data: LoomCompletionData, query: String, filter: LoomBrowserFilter, search: inout LoomBrowserSearch) -> [LoomBrowserSection] {
        let index = LoomCompletionIndex.shared(for: data)
        let symbols = data.documentSymbols(for: source)
        let documentEntries = filter == .all ? symbols.allDocEntries() : []
        let moduleEntries = filter == .all ? browserModuleEntries(symbols, data: data) : []
        return index.browserSections(trust: data.trust, importedLibraries: symbols.importedLibraries, documentEntries: documentEntries, moduleEntries: moduleEntries, pluginExtensionPoints: data.pluginExtensionPoints, query: query, filter: filter, search: &search)
    }

    private static func libraryEntry(_ library: LoomCompletionIndex.IndexedLibrary, name: String, afterAwait: Bool, data: LoomCompletionData) -> LoomDocEntry? {
        let matches = library.functions.filter { $0.function.name == name && data.allows($0.function, permission: $0.permission) }
        return matches.first { ($0.function.kind == .async) == afterAwait }?.entry ?? (afterAwait ? nil : matches.first?.entry)
    }

    static let viewSignatures: [String: String] = [
        "VStack": "VStack(spacing: alignment: .leading|.center|.trailing) { … }",
        "HStack": "HStack(spacing: alignment: .top|.center|.bottom) { … }",
        "ZStack": "ZStack(alignment:) { … }",
        "ScrollView": "ScrollView(.vertical|.horizontal, reveal: id) { … }",
        "Pager": "Pager(selection: $page) { pages } .onPage { position, animated }",
        "Text": "Text(\"string \\(expr)\") · Text { Span(\"a\").bold(); Span(\"b\").code() }",
        "Span": "Span(\"text\").bold() .italic() .code() .monospaced() .color(.token, opacity:) .background(.token, opacity:) .strikethrough() .underline() .spoiler() .emoji(\"id\") .image(\"icon.x\") .link(\"url\")",
        "Image": "Image(\"name\")",
        "Toggle": "Toggle(isOn: $slot)",
        "TextField": "TextField(\"placeholder\", text: $slot)",
        "SearchField": "SearchField(\"placeholder\", text: $slot)",
        "Slider": "Slider(value: $slot)",
        "StepSlider": "StepSlider(value: index, steps: [])",
        "Media": "Media(\"lottie:name\").frame(width: 120, height: 120)",
        "Chart": "Chart(type: .line|.area|.stackedArea|.bars|.stackedBars|.percent|.step|.pie, series: [...], x: [...], range: $range, visible: $visible)",
        "ChartPreview": "ChartPreview(type: .line, series: [...], x: [...], range: $range, visible: $visible)",
        "ChartLegend": "ChartLegend(series: [...], visible: $visible)",
        "Button": "Button(\"title\") { actions }",
        "l10n": "l10n(\"Localization.Key\")",
        "emit": "emit(\"event\", args…)",
        "padding": ".padding(n) · .padding(h: v: top: leading: bottom: trailing:)",
        "frame": ".frame(width: height: minWidth: minHeight: maxWidth: maxHeight:)",
        "font": ".font(.style) · .font(size, .weight)",
        "color": ".color(.token, opacity: 0…1) · .color(light: \"#…\", dark: \"#…\") · color(.token, opacity:)",
        "background": ".background(.token, opacity: 0…1) · .background(light: dark:)",
        "hsl": "hsl(hue°, saturation%, lightness%, alpha 0…1)",
        "darker": "darker(colour, amount 0…1 = 0.15)",
        "lighter": "lighter(colour, amount 0…1 = 0.15)",
        "mix": "mix(colourA, colourB, amount of B 0…1 = 0.5)",
        "cornerRadius": ".cornerRadius(n) · .cornerRadius(topLeading: topTrailing: bottomLeading: bottomTrailing:)",
        "margin": ".margin(n) · .margin(h: v: top: leading: bottom: trailing:)",
        "lineHeight": ".lineHeight(multiple) · .lineHeight(points:)",
        "border": ".border(.token, width) · .border(.token, top: bottom: leading: trailing:) · .border(.token, width, dash: [on, off])",
        "alignSelf": ".alignSelf(.leading|.center|.trailing|.top|.bottom)",
        "animation": ".animation(seconds)",
        "colorAnimation": ".colorAnimation(duration: s, curve: \"easeOut\", delay: d)",
        "contentTransition": ".contentTransition(\"push\"|\"pushUp\"|\"pushNumeric\"|\"fade\"|\"textMorph\"|\"stream\")",
        "placeholderLines": ".placeholderLines(0)",
        "contentType": ".contentType(\"password\")",
        "allow": ".allow(\"[0-9.,]\")",
        "rich": ".rich([\"entities\": [], \"transforms\": true])",
        "scale": ".scale(s) · .scale(x: sx, y: sy)",
        "transition": ".transition(.fade|.pop|.slide)",
    ]
}

extension LoomCompletionData {
    package func completionEdit(for item: LoomCompletionItem, in source: String, prefix: NSRange) -> (NSRange, String) {
        let original = (prefix, item.insert)
        let ns = source as NSString
        let cursor = NSMaxRange(prefix)
        guard cursor < ns.length else { return original }
        if prefix.length == 0 {
            guard cursor > 0, let before = Unicode.Scalar(ns.character(at: cursor - 1)), before == "$" || before == "." || before == "(" else { return original }
        }
        let tokens: [Token]
        if let cached = documentSymbolCache?.symbols(for: source), cached.tokens.last?.kind == .eof {
            tokens = cached.tokens
        } else {
            var lexer = Lexer(source)
            tokens = (try? lexer.tokens()) ?? lexer.produced
        }
        var tail = tokens.drop(while: { $0.end <= prefix.location })
        if let token = tail.first, case let .string(value) = token.kind,
           let i = token.interpolations.lastIndex(where: { $0.offset <= prefix.location }) {
            let parts = value.split(separator: "\u{1}", omittingEmptySubsequences: false)
            guard i + 1 < parts.count else { return original }
            let expression = parts[i + 1].prefix(while: { $0 != "\u{2}" })
            var lexer = Lexer(expression, offsetBase: token.interpolations[i].offset)
            let inner = (try? lexer.tokens()) ?? lexer.produced
            tail = inner.drop(while: { $0.end <= prefix.location })
        }
        guard let name = tail.first, name.loc.offset == prefix.location, case let .ident(identifier) = name.kind, name.end >= cursor else { return original }
        let range = NSRange(location: prefix.location, length: name.end - prefix.location)
        let next = tail.dropFirst().first
        if item.insert == item.label { return (range, item.insert) }
        let block = " {  }", hasBlock = next?.kind == .symbol("{") && [.view, .component, .modifier, .timer, .keyword].contains(item.kind)
        if hasBlock, identifier == item.label { return (range, item.label) }
        if item.insert.hasPrefix(item.label + "(") || item.insert.hasPrefix(item.label + block) {
            if next?.kind == .symbol("(") { return (range, item.label) }
            return (range, hasBlock && item.insert.hasSuffix(block) ? String(item.insert.dropLast(block.count)) : item.insert)
        }
        if item.insert == item.label + " " { return (range, ns.substring(from: name.end).hasPrefix(" ") ? item.label : item.insert) }
        if item.insert == item.label + ": ", next?.kind == .symbol(":") { return (range, item.label) }
        if item.retriggerCompletion, item.insert == item.label + ".", identifier == item.label,
           next?.kind == .symbol("."), next?.loc.offset == name.end {
            return (NSRange(location: prefix.location, length: range.length + 1), item.insert)
        }
        return original
    }
}

extension LoomCompletion {
    public static func isInString(_ source: String, at cursor: Int) -> Bool {
        let ns = source as NSString
        return isInsideString(ns, max(0, min(cursor, ns.length)))
    }
}
