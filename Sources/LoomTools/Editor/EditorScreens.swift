import Foundation
import LoomCompiler
import LoomCore
import LoomUI

extension LoomEditorConfiguration {
    public static func bundledScreen(id: String, bundledURL: URL, binaryURL: URL? = nil, resolver: LoomScreenResolver, context: LoomUIContext, completion: LoomCompletionData, themes: [(name: String, theme: LoomTheme)] = [], state: [String: Value] = [:]) -> LoomEditorConfiguration? {
        guard let bundledSource = try? resolver.baselineText(for: id, bundledURL: bundledURL) else { return nil }
        let binaryURL = binaryURL ?? bundledURL.deletingPathExtension().appendingPathExtension("loomb")
        #if DEBUG
        let sourceURL = LoomLiveRegistry.shared?.sourceURL(for: id) ?? bundledURL
        let checkoutSource = try? String(contentsOf: sourceURL, encoding: .utf8)
        #else
        let sourceURL = bundledURL
        let checkoutSource: String? = nil
        #endif
        let bundledModules = resolver.baselineModules(for: id, bundledURL: sourceURL)
        let bundledID = sourceURL.standardizedFileURL.resolvingSymlinksInPath().path
        let bundled: Document?
        if let active = LoomScreenResolver.versioning?.baselineDocument {
            bundled = active(id)
        } else {
            bundled = (try? Document(data: Data(contentsOf: binaryURL), limits: .bundled)) ?? (try? LoomCompilation.document(bundledSource, prelude: resolver.prelude, libraries: resolver.libraries, trust: .app, modules: bundledModules, sourceID: bundledID))
        }
        guard let bundled else { return nil }
        let overrideURL = resolver.overrideURL(id: id)
        let overridden = overrideURL.flatMap { $0.pathExtension == "loom" ? try? String(contentsOf: $0, encoding: .utf8) : nil }
        let save: ((String) throws -> Void)? = resolver.directory.flatMap { _ in
            guard bundled.meta["sensitive"]?.isTruthy != true else { return nil }
            return { text in
                let candidate = try resolver.compileOverride(id: id, data: Data(text.utf8))
                if let problem = resolver.overrideLibraries.violation(candidate, trust: resolver.documentTrust) { throw LoomOverrideError(problem) }
                try resolver.writeOverride(id: id, source: text, baseSource: bundledSource)
            }
        }
        let origin = overrideURL.map { resolver.signature(of: $0) == .signed ? " (override)" : " (unsigned override)" } ?? ""
        var config = LoomEditorConfiguration(
            title: id + origin,
            source: overridden ?? checkoutSource ?? bundledSource,
            context: context,
            prelude: resolver.effectivePrelude,
            completion: completion,
            initialState: state,
            themes: themes,
            validate: { LoomScreenResolver.contractViolation($0, against: bundled) },
            save: save,
            revertSource: { checkoutSource ?? bundledSource }
        )
        let overrideFile = resolver.directory?.appendingPathComponent(id + ".loom")
        config.scenarioFile = overrideFile.flatMap { try? LoomScenarioFile.loadIfPresent(beside: $0) }
            ?? (try? LoomScenarioFile.loadIfPresent(beside: sourceURL))
        config.trust = overridden == nil ? .app : resolver.documentTrust
        if overridden != nil, resolver.refusesSensitive { config.context.libraries = config.context.libraries.refusingSensitive() }
        config.moduleResolver = overridden == nil ? bundledModules : resolver.overrideModuleResolver(for: id, bundledURL: sourceURL)
        config.sourceID = overridden == nil ? bundledID : overrideURL?.standardizedFileURL.resolvingSymlinksInPath().path
        return config
    }

    public static func chatFile(name: String, source: String, bundledScreens: [String: URL], resolver: LoomScreenResolver, context: LoomUIContext, completion: LoomCompletionData, themes: [(name: String, theme: LoomTheme)] = []) -> LoomEditorConfiguration {
        var previewContext = LoomUIContext(theme: context.theme, localize: { $0 })
        previewContext.libraries = context.libraries
        var config = LoomEditorConfiguration(title: name, source: source, context: previewContext, prelude: resolver.prelude, completion: completion, themes: themes)
        config.trust = .untrusted
        return config
    }
}
