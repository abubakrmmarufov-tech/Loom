import AppKit
import LoomCore
@_spi(LoomTools) import LoomUI

public struct LoomPreviewCheck {
    public let rows: [[String: Any]]
    public let issues: [[String: Any]]
    public let milliseconds: Double

    public init(_ view: LoomView, started: Double) {
        milliseconds = (CACurrentMediaTime() - started) * 1000
        rows = view.inspectionRows()
        issues = LoomElementIndex(rows).validate(safeArea: view.bounds, dark: view.theme.isDark)
    }

    public static func compareSamples(_ samples: [(Document, (LoomTheme) -> LoomUIContext)], themes: [(name: String, theme: LoomTheme)]) throws -> [String: Any] {
        var reports = [[String: Any]]()
        guard !themes.isEmpty, !samples.isEmpty else { throw LoomToolError("Missing sample or themes") }
        for (name, theme) in themes {
            try autoreleasepool {
                let frames = try samples.map { document, makeContext -> LoomPreviewCheck in
                    let context = makeContext(theme)
                    let start = CACurrentMediaTime()
                    let session = try LoomDeveloperSession(document, context: context, registry: context.libraries, scenario: LoomScenario(), diagnostics: nil, recordCalls: false, trust: .user)
                    return LoomPreviewCheck(session.view, started: start)
                }
                guard let candidate = frames.last else { throw LoomToolError("No candidate") }
                var result = candidate.compare(with: frames.dropLast().last)
                if let (document, makeContext) = samples.last {
                    let context = makeContext(theme)
                    let budget = try LoomDeveloperTools(trust: .user).measureBudget(document, file: nil, scenario: LoomScenario(),
                                                                                     registry: context.libraries, trust: .user, preview: context)
                    result["budget"] = budget
                    if budget["passed"] as? Bool != true { result["passed"] = false }
                }
                result["theme"] = name
                reports.append(result)
            }
        }
        return ["passed": reports.allSatisfy { $0["passed"] as? Bool == true }, "previews": reports]
    }

    public func compare(with prior: LoomPreviewCheck?, limit: Double = 500) -> [String: Any] {
        func key(_ row: [String: Any]) -> String { (row["rule"] as? String ?? "") + "/" + (row["element"] as? String ?? "") }
        var remaining = Dictionary(grouping: prior?.issues ?? [], by: key).mapValues(\.count)
        let new = issues.filter { issue in
            let name = key(issue)
            if remaining[name, default: 0] == 0 { return true }
            remaining[name, default: 0] -= 1
            return false
        }
        let passed = new.isEmpty && milliseconds <= limit && rows.last?["more"] == nil
        return ["passed": passed, "newFindings": Array(new.prefix(30)), "firstFrameMs": milliseconds, "limitMs": limit,
                "changes": LoomElementDiff.compare(prior?.rows ?? [], rows)]
    }
}

extension LoomAgentTools {
    private func previewContext(_ dark: Bool) -> LoomUIContext {
        let theme = host.themes.first { $0.theme.isDark == dark }?.theme ?? (dark ? .dark : .light)
        return LoomUIContext(theme: theme, localize: host.context.localize)
    }

    func preview(_ document: Document, _ scenario: LoomScenario, _ dark: Bool) throws -> LoomPreviewCheck {
        let context = previewContext(dark)
        let started = CACurrentMediaTime()
        let session = try LoomDeveloperSession(document, context: context, registry: host.overrideLibraries, scenario: scenario,
                                               diagnostics: nil, recordCalls: true, trust: host.overrideTrust)
        try session.playScenario()
        return LoomPreviewCheck(session.view, started: started)
    }

    func transaction(_ id: String, _ before: String, _ after: String, inspect: ((LoomPreviewCheck) -> Void)? = nil) throws -> [String: Any] {
        let old = try compile(before, id: id, useCurrentSource: true)
        let candidate = try compile(after, id: id, useCurrentSource: false)
        old.symbols?.assignRootFile(id + ".loom")
        candidate.symbols?.assignRootFile(id + ".loom")
        let file = (host as? LoomDirectoryHost)?.screenURL(id)
        let scenario = try file.map { try LoomScenarioFile.load(beside: $0).resolve(nil) } ?? LoomScenario()
        let registry = host.overrideLibraries
        let tools = LoomDeveloperTools(trust: host.overrideTrust)
        var results = [[String: Any]](), failures = [String]()
        var tested = 0
        for dark in [false, true] {
            try autoreleasepool {
                let prior = try preview(old, scenario, dark)
                let next = try preview(candidate, scenario, dark)
                inspect?(next)
                var result = next.compare(with: prior)
                let name = dark ? "dark" : "light"
                result["theme"] = name
                if result["passed"] as? Bool != true { failures.append(name + " layout or first frame budget") }
                results.append(result)
            }
        }
        if let fixture = file?.deletingPathExtension().appendingPathExtension("test.loom"), FileManager.default.fileExists(atPath: fixture.path) {
            let report = try tools.test(fixture: fixture, document: candidate, registry: registry, trust: host.overrideTrust,
                                        context: { self.previewContext($0.theme == "dark") })
            tested = report.tests.count
            failures += report.tests.compactMap { test in test.error.map { test.name + ": " + $0 } }
        }
        let budget = try tools.measureBudget(candidate, file: file, scenario: scenario, registry: registry, trust: host.overrideTrust, preview: previewContext(scenario.theme == "dark"))
        failures += budget["regressions"] as? [String] ?? []
        return ["budget": budget, "passed": failures.isEmpty, "failures": Array(failures.prefix(10)), "tests": tested, "previews": results]
    }
}
