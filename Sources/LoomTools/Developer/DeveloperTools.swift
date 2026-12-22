import AppKit
import LoomCompiler
@_spi(LoomTools) import LoomCore
@_spi(LoomTools) import LoomUI

public struct LoomTestReport: Encodable {
    public struct Result: Encodable {
        public let file: String
        public let name: String
        public let scenario: String?
        public let line: Int
        public let error: String?
        public var passed: Bool { error == nil }
    }

    public let tests: [Result]
    public var passed: Int { tests.filter(\.passed).count }
    public var failed: Int { tests.count - passed }

    private enum CodingKeys: String, CodingKey { case tests, passed, failed }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(tests, forKey: .tests)
        try container.encode(passed, forKey: .passed)
        try container.encode(failed, forKey: .failed)
    }
}

public final class LoomDeveloperTools {
    public let root: URL?
    let registry: LoomLibraries
    let strings: [String: String]
    let profile: LoomHostProfile
    public let trust: LoomTrust
    private lazy var prelude = Result { [profile] in try LoomCompiler.PreparedPrelude(profile.prelude ?? "") }
    private lazy var icons = profile.iconTable.flatMap { try? LoomIconSet(bytes: Array($0)) }
    private lazy var themes: [(name: String, theme: LoomTheme)] =
        root.flatMap { [profile] root in profile.tooling.themeDirectory.map { LoomTheme.importThemes(from: root.appendingPathComponent($0)) } } ?? []

    public init(root: URL? = nil, libraries: [LoomLibrary] = [], profile: LoomHostProfile = .current, trust: LoomTrust = .app) {
        self.root = root
        self.profile = profile
        self.trust = trust
        registry = profile.libraries()
        for library in libraries where registry.libraries[library.name] == nil {
            registry.declare(library)
        }
        strings = root.flatMap { root in profile.tooling.stringsPath.map { LoomDirectoryHost.loadStrings(root.appendingPathComponent($0)) } } ?? [:]
    }

    public func test(_ path: URL, filter: String? = nil, scenario selected: String? = nil, screenSource: String? = nil) throws -> LoomTestReport {
        let files = try Self.testFiles(path)
        guard !files.isEmpty else { throw LoomToolError("no .test.loom files in \(path.path)") }
        var results: [LoomTestReport.Result] = []
        for file in files {
            do {
                let source = try String(contentsOf: file, encoding: .utf8)
                let blocks = try LoomFixtureBlock.parse(source, keyword: "test")
                guard !blocks.isEmpty else { throw LoomToolError("expected at least one test") }
                let cases = blocks.filter { test in filter.map { $0.isEmpty || test.name.localizedCaseInsensitiveContains($0) } ?? true }
                if cases.isEmpty { continue }
                let screen = file.deletingPathExtension().deletingPathExtension().appendingPathExtension("loom")
                let registry = try fixtureRegistry(for: screen)
                let doc: Document
                do {
                    doc = try compileFixtureScreen(screen, source: screenSource, registry: registry)
                } catch let error as CompileError {
                    results.append(.init(file: error.file ?? screen.path, name: "\(file.lastPathComponent) did not run, the screen does not compile",
                                         scenario: selected, line: error.line, error: error.message))
                    continue
                }
                let scenarios = try LoomScenarioFile.load(beside: screen)
                results += run(cases, file: file.path, selected: selected, scenarios: scenarios) {
                    try self.makeSession(doc, scenario: $0, registry: registry)
                }
            } catch {
                results.append(.init(file: file.path, name: file.lastPathComponent, scenario: selected,
                                     line: (error as? CompileError)?.line ?? 1, error: String(describing: error)))
            }
        }
        guard !results.isEmpty else { throw LoomToolError("no tests matched \(filter ?? "the selection")") }
        return LoomTestReport(tests: results)
    }

    private func fixtureRegistry(for screen: URL) throws -> LoomLibraries {
        let manifest = screen.deletingPathExtension().appendingPathExtension("libraries.json")
        guard FileManager.default.fileExists(atPath: manifest.path) else { return registry }
        let library = try LoomLibraryManifest.load(manifest)
        guard registry.libraries[library.name] == nil else { return registry }
        let local = LoomLibraries().merged(with: registry)
        local.declare(library)
        return local
    }

    public func test(fixture file: URL, document: Document, registry: LoomLibraries, trust: LoomTrust = .app,
                     invoke: (name: String, arguments: [Value])? = nil, filter: String? = nil, context: ((LoomScenario) -> LoomUIContext)? = nil) throws -> LoomTestReport {
        let source = try String(contentsOf: file, encoding: .utf8)
        let blocks = try LoomFixtureBlock.parse(source, keyword: "test")
        guard !blocks.isEmpty else { throw LoomToolError("expected at least one test") }
        let cases = blocks.filter { test in filter.map { $0.isEmpty || test.name.localizedCaseInsensitiveContains($0) } ?? true }
        let screen = file.deletingPathExtension().deletingPathExtension().appendingPathExtension("loom")
        let scenarios = try LoomScenarioFile.load(beside: screen)
        let results = run(cases, file: file.path, selected: nil, scenarios: scenarios) { scenario in
            let session = try LoomDeveloperSession(document, context: context?(scenario) ?? self.context(for: scenario), registry: registry, scenario: scenario,
                                                   diagnostics: nil, recordCalls: true, trust: trust)
            if let invoke {
                _ = session.view.runtime.handle(invoke.name, invoke.arguments)
                session.settle()
            }
            return session
        }
        guard !results.isEmpty else { throw LoomToolError("no tests matched \(filter ?? "the selection")") }
        return LoomTestReport(tests: results)
    }

    private func run(_ cases: [LoomFixtureBlock], file: String, selected: String?, scenarios: LoomScenarioFile,
                     session make: (LoomScenario) throws -> LoomDeveloperSession) -> [LoomTestReport.Result] {
        let reduceMotion = LoomAccessibilityDisplay.reduceMotion
        let reduceTransparency = LoomAccessibilityDisplay.reduceTransparency
        LoomAccessibilityDisplay.reduceMotion = { false }
        LoomAccessibilityDisplay.reduceTransparency = { false }
        defer {
            LoomAccessibilityDisplay.reduceMotion = reduceMotion
            LoomAccessibilityDisplay.reduceTransparency = reduceTransparency
        }
        var results: [LoomTestReport.Result] = []
        for test in cases {
            var line = test.line
            var scenario = selected
            do {
                var steps = test.steps[...]
                if let first = steps.first, LoomScenario.testSetupCommands.contains(first.name) {
                    line = first.line
                    let args = try FixtureArgs(first)
                    scenario = try args.string(0)
                    try args.validate(1)
                    steps.removeFirst()
                }
                let session = try make(scenarios.resolve(scenario))
                try session.playScenario()
                for step in steps {
                    line = step.line
                    try session.execute(step)
                }
                results.append(.init(file: file, name: test.name, scenario: scenario, line: line, error: nil))
            } catch {
                results.append(.init(file: file, name: test.name, scenario: scenario, line: line, error: String(describing: error)))
            }
        }
        return results
    }

    public static func testFiles(_ path: URL) throws -> [URL] {
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path.path, isDirectory: &directory) else { throw LoomToolError("file not found: \(path.path)") }
        if !directory.boolValue {
            let file = path.lastPathComponent.hasSuffix(".test.loom") ? path : path.deletingPathExtension().appendingPathExtension("test.loom")
            guard FileManager.default.fileExists(atPath: file.path) else { throw LoomToolError("missing test file: \(file.path)") }
            return [file]
        }
        let walk = FileManager.default.enumerator(at: path, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
        var files: [URL] = []
        while let file = walk?.nextObject() as? URL {
            if ["submodules", "third-party", "node_modules"].contains(file.lastPathComponent) { walk?.skipDescendants() }
            if file.lastPathComponent.hasSuffix(".test.loom") { files.append(file) }
        }
        return files.sorted { $0.path < $1.path }
    }

    struct ShotSummary {
        let png: String
        let width: Int
        let height: Int
        let scenario: String
        let theme: String
        let layers: Int

        var dictionary: [String: Any] {
            ["png": png, "width": width, "height": height, "scenario": scenario, "theme": theme, "layers": layers]
        }
    }

    public func shot(_ screen: URL, scenario name: String? = nil, dark: Bool = false, to output: URL) throws -> [String: Any] {
        try shotSummary(screen, scenario: name, dark: dark, to: output).dictionary
    }

    func shotSummary(_ screen: URL, scenario name: String? = nil, dark: Bool = false, rightToLeft: Bool = false, to output: URL) throws -> ShotSummary {
        var scenario = try LoomScenarioFile.load(beside: screen).resolve(name)
        if rightToLeft { scenario.direction = "rtl" }
        let document = try compile(screen)
        return try shotSummary(document, scenario: scenario, name: name ?? "default", dark: dark, to: output)
    }

    func shotSummary(_ document: Document, scenario: LoomScenario, name: String, dark: Bool, to output: URL) throws -> ShotSummary {
        var scenario = scenario
        if dark { scenario.theme = "dark" }
        return try LoomView.withSoftwareSnapshot {
            let session = try makeSession(document, scenario: scenario)
            try session.playScenario()
            let view = session.view
            guard let data = view.snapshotPNG(scale: 2, drawsNativeControls: true) else { throw LoomToolError("failed to capture PNG") }
            try data.write(to: output, options: .atomic)
            if ProcessInfo.processInfo.environment["LOOM_SHOT_TREE"] == "1" {
                let rows = view.inspectionRows()
                let tree = LoomElementDiff.snapshot(rows)
                let issues = LoomElementIndex(rows).validate(safeArea: view.bounds, dark: view.theme.isDark)
                try JSONSerialization.data(withJSONObject: issues, options: [.sortedKeys]).write(to: output.appendingPathExtension("layout"), options: .atomic)
                try JSONSerialization.data(withJSONObject: tree, options: [.sortedKeys]).write(to: output.appendingPathExtension("json"), options: .atomic)
            }
            return ShotSummary(
                png: output.path,
                width: Int(view.bounds.width * 2),
                height: Int(view.bounds.height * 2),
                scenario: name,
                theme: scenario.theme ?? "light",
                layers: view.metrics.liveLayers
            )
        }
    }

    public func validateLayout(_ screen: URL, scenario name: String?, width: Double?, inset: Double) throws -> [[String: Any]] {
        let document = try compile(screen)
        var scenario = try LoomScenarioFile.load(beside: screen).resolve(name)
        guard (1...4096).contains(width ?? 1), (0...1024).contains(inset) else { throw LoomToolError("Invalid width or inset") }
        if let width { scenario.width = width }
        return try ["light", "dark"].flatMap { theme -> [[String: Any]] in
            scenario.theme = theme
            let session = try makeSession(document, scenario: scenario)
            try session.playScenario()
            let view = session.view
            return view.layoutFindings(safeArea: view.bounds.insetBy(dx: inset, dy: inset)).map { issue in
                var issue = issue
                issue["theme"] = theme
                return issue
            }
        }
    }

    public func tree(_ screen: URL, scenario name: String? = nil, element: String? = nil, question: String? = nil, tokens: Int? = nil, width: Double? = nil, analysis: Bool = false) throws -> [[String: Any]] {
        var scenario = try LoomScenarioFile.load(beside: screen).resolve(name)
        if let width {
            guard (1...4096).contains(width) else { throw LoomToolError("width must be 1...4096") }
            scenario.width = width
        }
        let document = try compile(screen)
        let session = try makeSession(document, scenario: scenario)
        try session.playScenario()
        var rows = analysis ? session.view.inspectionRows() : session.view.agentTree(limit: 5000, details: true, element: element, question: question, tokens: tokens ?? 8000)
        if let element, rows.isEmpty { throw LoomToolError("No element \(element) within the budget") }
        if !profile.skinImplementations.isEmpty {
            for i in rows.indices {
                for call in rows[i]["components"] as? [String] ?? [] {
                    guard let name = call.split(separator: "@").first.map(String.init), let skin = profile.skinImplementations[name] else { continue }
                    rows[i]["skin"] = "\(skin)/components/\(name).loom"
                    break
                }
            }
        }
        return rows
    }

    public static func describeTree(_ elements: [[String: Any]]) -> String {
        elements.map { item in
            let depth = item["depth"] as? Int ?? 0
            var line = String(repeating: "  ", count: depth) + (item["kind"] as? String ?? "?")
            if let id = item["id"] as? String { line += " #" + id }
            if let f = item["frame"] as? [Int], f.count == 4 { line += " (\(f[0]), \(f[1]), \(f[2])×\(f[3]))" }
            if let text = item["text"] as? String { line += " \"" + text + "\"" }
            if item["tappable"] as? Bool == true { line += " tappable" }
            return line
        }.joined(separator: "\n")
    }

    public static let standaloneTheme = LoomThemeVocabulary(colors: Array(LoomTheme.light.colors.keys) + Array(LoomTheme.dark.colors.keys),
                                                             fonts: Array(LoomTheme.light.fontSizes.keys) + Array(LoomTheme.dark.fontSizes.keys))

    var themeVocabulary: LoomThemeVocabulary? {
        themes.isEmpty && profile.name == LoomHostProfile.engine.name ? Self.standaloneTheme : nil
    }

    func compileFixtureScreen(_ file: URL, source text: String? = nil, registry: LoomLibraries) throws -> Document {
        let source = try text ?? String(contentsOf: file, encoding: .utf8)
        do {
            return try compile(file, source: source, registry: registry)
        } catch let error as CompileError where error.isViewlessModule {
            return try compile(file, source: source + "\nSpacer()\n", registry: registry)
        }
    }

    func compile(_ file: URL, source: String? = nil, registry: LoomLibraries? = nil, localizationReferences: (([(key: String, line: Int)]) -> Void)? = nil,
                 warnings: ((CompileError) -> Void)? = nil) throws -> Document {
        let text = try source ?? String(contentsOf: file, encoding: .utf8)
        let document = try LoomCompiler.compile(text, prelude: prelude.get(), libraries: registry ?? self.registry, trust: trust,
                                                resources: LoomSVG.fileResolver(base: file.deletingLastPathComponent()),
                                                modules: LoomModules.fileResolver(root: file.deletingLastPathComponent()),
                                                theme: themeVocabulary, warnings: warnings, localizationReferences: localizationReferences)
        let folder = file.deletingLastPathComponent()
        document.symbols?.assignRootFile(file.lastPathComponent, directories: [folder.path, folder.resolvingSymlinksInPath().path])
        return document
    }

    func makeSession(_ document: Document, scenario: LoomScenario, registry: LoomLibraries? = nil,
                     diagnostics: LoomDiagnostics? = nil, recordCalls: Bool = true, profiler: LoomProfiler? = nil) throws -> LoomDeveloperSession {
        return try LoomDeveloperSession(document, context: context(for: scenario), registry: registry ?? self.registry, scenario: scenario,
                                        diagnostics: diagnostics, recordCalls: recordCalls, trust: trust, profiler: profiler)
    }

    func context(for scenario: LoomScenario) -> LoomUIContext {
        let dark = scenario.theme == "dark"
        let names = dark ? ["dark", "night"] : ["light", "day"]
        var theme = themes.first { names.contains($0.name.lowercased()) }?.theme ?? (dark ? .dark : .light)
        if let icons { theme.icons = icons }
        let strings = self.strings
        return LoomUIContext(theme: theme, localize: { strings[$0] ?? $0 })
    }
}

struct FixtureArgs {
    let name: String
    let positional: [Value]
    let named: [String: Value]

    init(_ name: String, _ positional: [Value] = [], named: [String: Value] = [:]) {
        self.name = name
        self.positional = positional
        self.named = named
    }

    init(_ step: LoomFixtureStep, functions: Set<String> = [], resolve: (String, [Value]) throws -> Value = { name, _ in
        throw LoomToolError("expected a constant, got \(name)")
    }) throws {
        var positional: [Value] = []
        var named: [String: Value] = [:]
        for arg in step.arguments {
            let value = try arg.expression.evaluate(functions: functions, resolve: resolve)
            if let label = arg.label { named[label] = value } else { positional.append(value) }
        }
        self.init(step.name, positional, named: named)
    }

    func validate(_ count: Int, _ labels: Set<String> = []) throws {
        guard positional.count == count, Set(named.keys).isSubset(of: labels) else {
            throw LoomToolError("\(name) expects \(count) positional arguments\(labels.isEmpty ? "" : " and optional " + labels.sorted().joined(separator: ", "))")
        }
    }

    func string(_ index: Int) throws -> String {
        guard positional.indices.contains(index), let value = positional[index].asString else {
            throw LoomToolError("\(name) argument \(index + 1) must be a string")
        }
        return value
    }

    func number(_ index: Int) throws -> Double {
        guard positional.indices.contains(index), let value = positional[index].asDouble, value.isFinite else {
            throw LoomToolError("\(name) argument \(index + 1) must be a finite number")
        }
        return value
    }
}

final class LoomDeveloperSession {
    let view: LoomView
    private(set) var prepareMs = 0.0
    let mocks: LoomMockSession
    let scenario: LoomScenario
    var onEvent: ((String, [Value]) -> Void)?
    private(set) var events: [LoomMockSession.Call] = []

    init(_ document: Document, context: LoomUIContext, registry: LoomLibraries, scenario: LoomScenario,
         diagnostics: LoomDiagnostics?, recordCalls: Bool, trust: LoomTrust = .app, frame overrideFrame: CGRect? = nil,
         profiler: LoomProfiler? = nil, trace: LoomRecording? = nil, willOpen: () -> Void = {}) throws {
        let start = CACurrentMediaTime()
        self.scenario = scenario
        mocks = LoomMockSession(recordCalls: recordCalls)
        var context = context
        context.profiler = profiler
        let baseLocalize = context.localize
        context.localize = { scenario.strings[$0]?.asString ?? baseLocalize($0) }
        try scenario.validate(document: document, registry: registry)
        context.libraries = mocks.libraries(registry, document: document, responses: scenario.libraries)
        func dimension(_ name: String, _ override: Double?, fallback: Double) -> Double {
            if let override { return override }
            if let value = document.meta[name]?.asDouble, (1...2048).contains(value) { return value }
            return fallback
        }
        let frame = overrideFrame ?? CGRect(x: 0, y: 0, width: dimension("width", scenario.width, fallback: 400),
                                            height: dimension("height", scenario.height, fallback: 700))
        let make = {
            LoomView(document: document, context: context, initialState: scenario.state, frame: frame,
                     trust: trust, startsSources: false, rendersInitially: false)
        }
        willOpen()
        view = diagnostics.map { $0.withRecording(make) } ?? make()
        view.userInterfaceLayoutDirection = scenario.direction == "rtl" ? .rightToLeft : .leftToRight
        view.shapesOffMain = false
        view.routesKeys = true
        view.onEmit = { [weak self] name, args in
            self?.events.append(.init(name: name, arguments: args))
            self?.onEvent?(name, args)
        }
        view.runtime.developerTimerClock = { [weak mocks] kind, seconds, fire in
            mocks?.scheduleTimer(kind, seconds: seconds, fire: fire)
        }
        try trace?.attach(view)
        view.runtime.activateSources()
        prepareMs = (CACurrentMediaTime() - start) * 1000
        view.updateNow()
    }

    func settle() {
        RunLoop.current.run(mode: .default, before: Date.distantPast)
        view.updateNow()
    }

    func playScenario() throws {
        try mocks.advance(0, settle: settle)
        for action in scenario.actions {
            guard let fields = action.fixtureFields, fields.count == 1, let (name, value) = fields.first else {
                throw LoomToolError("each scenario action must contain one command")
            }
            let args: FixtureArgs
            if name == "expect", case let .string(source) = value {
                args = FixtureArgs(name, [try expectationValue(LoomFixtureExpression.parse(source))])
            } else if name == "set", let values = value.fixtureFields {
                args = FixtureArgs(name, named: values)
            } else if name == "handle", let fields = value.fixtureFields {
                guard let handler = fields["name"], Set(fields.keys).isSubset(of: ["name", "args"]) else {
                    throw LoomToolError("a handle action is {\"handle\": \"name\"} or {\"handle\": {\"name\": \"name\", \"args\": […]}}")
                }
                args = FixtureArgs(name, [handler], named: fields["args"].map { ["args": $0] } ?? [:])
            } else {
                args = FixtureArgs(name, value.asList ?? [value])
            }
            try execute(args)
        }
        try checkRuntime()
    }

    func startLiveDelivery() {
        mocks.startLiveDelivery()
    }

    func execute(_ step: LoomFixtureStep) throws {
        if step.name == "expect", step.arguments.count == 1, let argument = step.arguments.first, argument.label == nil {
            try execute(FixtureArgs(step.name, [expectationValue(argument.expression)]))
        } else {
            try execute(FixtureArgs(step, functions: functionNames, resolve: resolve))
        }
    }

    private var functionNames: Set<String> {
        Set((view.runtime.document.symbols?.documentFunctions ?? [:]).keys)
    }

    private func expectationValue(_ expression: LoomFixtureExpression) throws -> Value {
        let functions = functionNames
        let value = try expression.evaluate(functions: functions, resolve: resolve)
        if !value.isTruthy {
            let reason = (try? expression.failure(functions: functions, resolve: resolve)) ?? "\(expression.source) is \(value.text)"
            throw LoomToolError("expectation failed: \(reason)")
        }
        return value
    }

    private func execute(_ args: FixtureArgs) throws {
        switch args.name {
        case "set":
            try args.validate(0, Set(args.named.keys))
            guard !args.named.isEmpty else { throw LoomToolError("set needs at least one state slot") }
            try set(args.named)
        case "tap":
            try args.validate(1, ["x", "y"])
            let id = try args.string(0)
            let element = try existing(id, "tap")
            if element.kind == .segments { throw LoomToolError("cannot tap #\(id): it is a Segments control, and a tap does not say which segment; use select(\"\(id)\", index)") }
            if let problem = view.automationTapProblem(element) { throw LoomToolError("cannot tap #\(id): \(problem)\(duplicates(id))") }
            let point = args.named["x"].flatMap { x in args.named["y"].map { CGPoint(x: x.asDouble ?? 0, y: $0.asDouble ?? 0) } }
            guard view.automationTap(element, at: point) else { throw LoomToolError("cannot tap #\(id)") }
        case "type":
            try args.validate(2)
            let id = try args.string(0)
            let element = try existing(id, "type into")
            if let hidden = view.automationHiddenReason(element) { throw LoomToolError("cannot type into #\(id): \(hidden)\(duplicates(id))") }
            guard element.kind == .textField || element.kind == .searchField || (element.kind == .codeField && !element.style.secretField.isEmpty) else { throw LoomToolError("cannot type into #\(id): it is not a TextField or SearchField") }
            guard !element.style.disabled else { throw LoomToolError("cannot type into #\(id): it is disabled") }
            guard view.automationType(try args.string(1), into: element) else {
                throw LoomToolError("cannot type into #\(id): it has no text: $binding or onChange, or its secret field is not on screen")
            }
        case "menu":
            try args.validate(1, ["x", "y"])
            let id = try args.string(0)
            let element = try existing(id, "open the menu of")
            if let hidden = view.automationHiddenReason(element) { throw LoomToolError("cannot open the menu of #\(id): \(hidden)") }
            let point = args.named["x"].flatMap { x in args.named["y"].map { CGPoint(x: x.asDouble ?? 0, y: $0.asDouble ?? 0) } }
            guard view.automationMenu(element, at: point) else { throw LoomToolError("cannot open the menu of #\(id): neither it nor a view around it has .onMenu { … }") }
        case "focus":
            try args.validate(1)
            let id = try args.string(0)
            let element = try existing(id, "focus")
            if let hidden = view.automationHiddenReason(element) { throw LoomToolError("cannot focus #\(id): \(hidden)") }
            view.focus(element)
        case "key":
            try args.validate(1)
            let key = try args.string(0)
            guard view.automationKey(key) else { throw LoomToolError("unsupported key \(key)") }
        case "scroll":
            let absolute = args.named["to"]
            try args.validate(absolute == nil ? 1 : 0, ["id", "to"])
            let target = args.named["id"]
            let scroll = target == nil ? view.elements(where: { $0.kind.isScroll }, limit: 1).first : target?.asString.flatMap(element)
            guard let scroll, scroll.kind.isScroll else {
                throw LoomToolError("no matching scroll element")
            }
            let horizontal = scroll.kind == .hscroll
            let distance: Double
            if let absolute {
                guard let offset = absolute.asDouble, offset.isFinite else { throw LoomToolError("scroll to must be a finite number") }
                distance = offset - Double(horizontal ? scroll.scrollOffset.x : scroll.scrollOffset.y)
            } else {
                distance = try args.number(0)
            }
            if horizontal { view.scroll(scroll, byX: distance) } else { view.scroll(scroll, by: distance) }
        case "swipe":
            try args.validate(2)
            let id = try args.string(0)
            let option = try args.string(1)
            let found = try existing(id, "swipe")
            var row: Element? = found
            while let candidate = row, candidate.style.onReveal == nil { row = candidate.parent }
            guard let row, let action = row.style.onReveal, case let .record(reveal) = row.style.reveal else {
                throw LoomToolError("cannot swipe #\(id): neither it nor a view around it has .reveal(…) { … }")
            }
            let options = ["leading", "trailing"].flatMap { reveal[$0]?.asList ?? [] }.compactMap { $0.fixtureFields?["id"]?.asString }
            guard options.contains(option) else {
                throw LoomToolError("#\(id) has no swipe action \"\(option)\"; its actions: \(options.joined(separator: ", "))")
            }
            guard !row.style.disabled else { throw LoomToolError("cannot swipe #\(id): the row is disabled") }
            view.runtime.perform(action: action, on: row, arguments: [.string(option)])
        case "select":
            try args.validate(2)
            let id = try args.string(0)
            let element = try existing(id, "select in")
            guard element.kind == .segments else { throw LoomToolError("cannot select in #\(id): it is not a Segments control") }
            if let hidden = view.automationHiddenReason(element) { throw LoomToolError("cannot select in #\(id): \(hidden)") }
            let index = try args.number(1)
            let titles = element.style.steps.asList?.count ?? 0
            guard index == index.rounded(), index >= 0, titles == 0 || Int(index) < titles else {
                throw LoomToolError("cannot select in #\(id): index \(args.positional[1].text) is out of range\(titles > 0 ? "; it has \(titles) segments, from 0" : "")")
            }
            guard view.automationSelect(element, index: Int(index)) else { throw LoomToolError("cannot select in #\(id): it is disabled") }
        case "move":
            let target = args.named["to"] ?? (args.positional.count == 2 ? args.positional[1] : nil)
            guard args.positional.count == (args.named["to"] == nil ? 2 : 1), Set(args.named.keys).isSubset(of: ["to"]),
                  let index = target?.asDouble, index == index.rounded(), abs(index) < 1e9 else {
                throw LoomToolError("move takes a row id and its new index: move(\"row-id\", to: 2)")
            }
            let id = try args.string(0)
            let found = try existing(id, "move")
            if let reason = view.automationMove(found, to: Int(index)) { throw LoomToolError("cannot move #\(id): \(reason)") }
        case "handle":
            try args.validate(1, ["args"])
            let name = try args.string(0)
            guard view.runtime.handle(name, try argumentList(args.named["args"]) ?? []) else { throw LoomToolError("unknown handler \(name)") }
        case "advance":
            try args.validate(1)
            try mocks.advance(args.number(0), settle: settle)
        case "expect":
            try args.validate(1)
            guard args.positional[0].isTruthy else { throw LoomToolError("expectation failed (got \(args.positional[0].text))") }
        case "expectEvent", "expectCall":
            try args.validate(1, ["args", "count"])
            let name = try args.string(0)
            let source = args.name == "expectEvent" ? events : mocks.calls
            let arguments = try argumentList(args.named["args"])
            let matched = source.filter { $0.name == name && (arguments == nil || $0.arguments == arguments) }
            let count = args.named["count"] ?? .int(1)
            guard case let .int(expected) = count, expected >= 0 else { throw LoomToolError("count must be a non-negative integer") }
            guard matched.count == expected else {
                throw LoomToolError("\(args.name) \(name): expected \(expected), got \(matched.count)")
            }
        default:
            throw LoomToolError(LoomScenario.unknownTestCommand(args.name))
        }
        settle()
        try mocks.advance(0, settle: settle)
        try checkRuntime()
    }

    func set(_ values: [String: Value]) throws {
        for (name, value) in values.sorted(by: { $0.key < $1.key }) {
            guard let slot = view.runtime.document.slot(named: name) else { throw LoomToolError("unknown state slot \(name)") }
            view.runtime.set(slot: slot, value)
        }
        view.updateNow()
    }

    private func checkRuntime() throws {
        if let error = mocks.errors.first { throw LoomToolError(error) }
        if let exceeded = view.runtime.exceeded { throw LoomToolError(exceeded) }
    }

    private func argumentList(_ value: Value?) throws -> [Value]? {
        guard let value else { return nil }
        guard let list = value.asList else { throw LoomToolError("args must be a list") }
        return list
    }

    private func existing(_ id: String, _ verb: String) throws -> Element {
        guard let element = element(id) else {
            throw LoomToolError("cannot \(verb) #\(id): no element has this id. Rows of a lazy List exist only near the viewport; scroll(…) first")
        }
        return element
    }

    private func matches(_ id: String) -> [Element] {
        guard let root = view.runtime.root else { return [] }
        var found: [Element] = root.style.id == id ? [root] : []
        root.forEachDescendant { if $0.style.id == id && !$0.isInactiveAlternative { found.append($0) } }
        return found
    }

    private func element(_ id: String) -> Element? {
        guard let root = view.runtime.root else { return nil }
        var first: Element?
        func visit(_ element: Element) -> Element? {
            if element.style.id == id, (element === root || !element.isInactiveAlternative) {
                if first == nil { first = element }
                if !frame(of: element).isEmpty { return element }
            }
            for child in element.children {
                if let found = visit(child) { return found }
            }
            return nil
        }
        let sized = visit(root)
        return sized ?? first
    }

    private func duplicates(_ id: String) -> String {
        let count = matches(id).count
        return count > 1 ? "; \(count) elements have id \(id) and the first one with a size is used, so give each one its own id" : ""
    }

    private func frame(of element: Element) -> CGRect {
        view.absoluteFrame(element).offsetBy(dx: 0, dy: view.automationPinShift(element))
    }

    private func call(_ name: String, _ values: [Value]) throws -> Value {
        let document = view.runtime.document
        guard let function = document.symbols?.documentFunctions[name] else {
            if document.handlers.contains(where: { $0.name == name }) {
                throw LoomToolError("\(name) is an on handler, and a test expression calls only pure functions; run it with handle(\"\(name)\", args: […]) and expect the state it sets")
            }
            if name.contains(".") {
                throw LoomToolError("\(name) is a library function, and a test expression calls only the document's pure functions; mock it under \"libraries\" in the mock file and call the document function that uses it")
            }
            throw LoomToolError(LoomFixtureExpression.unknownFunction(name))
        }
        switch function {
        case let .pure(index, arity):
            guard values.count == arity else {
                throw LoomToolError("\(name) takes \(arity) argument\(arity == 1 ? "" : "s"), the test passes \(values.count)")
            }
            guard let value = view.runtime.developerCall(function: index, arguments: values) else {
                throw LoomToolError("\(name) could not run in this test")
            }
            return value
        case .action(async: true):
            throw LoomToolError("\(name) is an async func, and a test expression calls only pure functions; mock its library calls in the mock file, run the on handler that awaits it with handle(…), advance(ms), then expect the state it sets")
        case .action(async: false):
            throw LoomToolError("\(name) is an action function (it assigns state, emits or calls actions), and a test expression calls only pure functions; run it through its on handler with handle(…) and expect the state it sets, or move the value it computes into a pure func")
        case .higherOrder:
            throw LoomToolError("\(name) takes a function argument, which a test expression cannot hold; test the pure function that calls it")
        }
    }

    private func resolve(_ name: String, _ values: [Value]) throws -> Value {
        if name == "call" {
            guard (1...2).contains(values.count), let function = values[0].asString else {
                throw LoomToolError("call takes a function name and a list of arguments: call(\"statusText\", [[\"count\": 3]])")
            }
            guard values.count == 1 || values[1].asList != nil else {
                throw LoomToolError("the arguments of call(\"\(function)\", …) must be a list: call(\"\(function)\", [first, second])")
            }
            return try call(function, values.count == 2 ? values[1].asList ?? [] : [])
        }
        if name == "imageSize", !functionNames.contains(name) {
            guard values.count == 1 else { throw LoomToolError("imageSize takes one image name") }
            return values[0].asString.map(view.runtime.imageSizeValue) ?? .null
        }
        guard name == "state" || name == "element" else { return try call(name, values) }
        let args = FixtureArgs(name, values)
        try args.validate(1)
        let id = try args.string(0)
        switch name {
        case "state":
            guard let value = view.runtime.value(of: id) else { throw LoomToolError("unknown state slot \(id)") }
            return value
        case "element":
            guard let element = element(id) else { return .record(["exists": .bool(false), "visible": .bool(false)]) }
            let frame = frame(of: element)
            var texts: [String] = []
            func text(_ element: Element) {
                if !element.style.hidden, !element.style.text.isEmpty { texts.append(element.style.text) }
            }
            text(element)
            if texts.isEmpty { element.forEachDescendant(text) }
            return .record(["exists": .bool(true), "visible": .bool(view.automationVisible(element)),
                            "disabled": .bool(element.style.disabled), "text": .string(texts.joined(separator: " ")),
                            "frame": .record(["x": .double(frame.minX), "y": .double(frame.minY),
                                              "width": .double(frame.width), "height": .double(frame.height)]),
                            "scrollOffset": .double(element.kind == .hscroll ? element.scrollOffset.x : element.scrollOffset.y)])
        default:
            throw LoomToolError("unknown expectation function \(name)")
        }
    }
}
