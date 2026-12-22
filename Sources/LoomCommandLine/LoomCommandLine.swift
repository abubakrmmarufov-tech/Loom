import AppKit
import LoomCompiler
import LoomCore
import LoomUI
import LoomFuzz
import LoomTools

public struct LoomCommandLine {
    public struct Host {
        public var profile: LoomHostProfile
        public var command: String
        public var overridesFolderName: String
        public var stringsPath: String?
        public var preludeFlags: [String]

        public init(profile: LoomHostProfile = .current, command: String = "loomc", overridesFolderName: String = "Loom Screens", stringsPath: String? = nil, preludeFlags: [String] = ["--host-prelude"]) {
            self.profile = profile
            self.command = command
            self.overridesFolderName = overridesFolderName
            self.stringsPath = stringsPath
            self.preludeFlags = preludeFlags
        }
    }

    let args: [String]
    var host: Host

    public static func main(_ arguments: [String] = CommandLine.arguments, host: Host = Host()) -> Never {
        var command = LoomCommandLine(args: arguments, host: host)
        command.run()
    }

    private func option(_ name: String) -> String? {
        args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
    }

    private func options(_ name: String) -> [String] {
        args.indices.compactMap { args[$0] == name && $0 + 1 < args.count ? args[$0 + 1] : nil }
    }

    private var usage: String {
        let command = host.command
        let flags = host.preludeFlags.map { "[\($0)]" }.joined(separator: " ")
        return """
        usage:
          \(command) input.loom [-o output.loomb] \(flags) [--profile <dir>] [--prelude <file.loom>] [--library <manifest.json>]... [--dump] [--skip-modules]
          \(command) export-profile <dir>         writes the host profile (prelude, prelude docs, library manifests, profile.json) as data
          \(command) docs [topic|Name|search text|id]  embedded documentation: start, state, lists, overlays, testing, …; one view or modifier; a ranked search in English; one section by id
          \(command) tools                        the agent tools as JSON schemas
          \(command) tool <name> ['<json args>']  runs one agent tool, prints JSON (e.g. \(command) tool loom_render '{"id":"\(host.profile.tooling.exampleScreenID)"}')
          \(command) fuzz [--seconds N] [--seed S] [--targets decoder,compiler,vm,runtime,json,regex,date,modelPayload,audioPayload,gltf] [--out dir]
                                             fuzzes in child processes; saves the input of every crash or hang, exits 1 on any
        options for docs/tool: --repo <checkout root> --overrides <dir> --out <render dir>

        """
    }

    private func repositoryRoot() -> URL? {
        if let r = option("--repo") { return URL(fileURLWithPath: r) }
        return host.profile.tooling.repositoryRoot(from: URL(fileURLWithPath: FileManager.default.currentDirectoryPath), levels: 8)
    }

    private func makeHost() -> LoomDirectoryHost {
        let root = repositoryRoot()
        lazy var bundledScreens = root.map { LoomDirectoryHost.repositoryScreens(root: $0) } ?? [:]
        let overrides = option("--overrides").map { URL(fileURLWithPath: $0) } ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(host.overridesFolderName)
        let out = option("--out").map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory.appendingPathComponent("loom-renders")
        let themeDirs = [overrides.appendingPathComponent("theme")] + (root.flatMap { root in host.profile.tooling.themeDirectory.map { [root.appendingPathComponent($0)] } } ?? [])
        let themeDir = themeDirs.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("themes.json").path) }
        let exported = themeDir.map { LoomTheme.importThemes(from: $0) } ?? []
        var themes: [(name: String, theme: LoomTheme)] = exported.isEmpty ? [("Light", .light), ("Dark", .dark)] : exported
        if let bytes = host.profile.iconTable, let icons = try? LoomIconSet(bytes: Array(bytes)) {
            for index in themes.indices { themes[index].theme.icons = icons }
        }
        let stringsPath = host.stringsPath
        let strings = root.flatMap { root in stringsPath.map { LoomDirectoryHost.loadStrings(root.appendingPathComponent($0)) } } ?? [:]
        let first = themes[0].theme
        var context = LoomUIContext(theme: first, localize: { strings[$0] ?? $0 })
        context.libraries = host.profile.libraries()
        let directoryHost = LoomDirectoryHost(
            bundled: { bundledScreens },
            overrides: overrides,
            renderDirectory: out,
            prelude: host.profile.prelude,
            vocabulary: .init(colors: first.colors.keys.sorted(), fonts: first.fontSizes.keys.sorted(), images: themeDir.map { LoomTheme.exportedImageNames(in: $0) } ?? []),
            context: { context },
            themes: { themes },
            strings: { strings }
        )
        directoryHost.onDemo = { source, title, id in
            let app = NSApplication.shared
            app.setActivationPolicy(.regular)
            directoryHost.onDemo = nil
            directoryHost.demo(source: source, title: title, id: id)
            app.activate(ignoringOtherApps: true)
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { _ in
                DispatchQueue.main.async { if !NSApp.windows.contains(where: { $0.isVisible }) { exit(0) } }
            }
            app.run()
        }
        return directoryHost
    }

    private mutating func applyPreludeOptions() -> Bool {
        let preludeFile = option("--prelude")
        let manifests = options("--library")
        if let directory = option("--profile") {
            do {
                host.profile = try LoomHostProfileFile.load(URL(fileURLWithPath: directory)).with(tooling: host.profile.tooling)
            } catch {
                FileHandle.standardError.write(Data("\(directory): \(error)\n".utf8))
                exit(1)
            }
            LoomHostProfile.current = host.profile
            if preludeFile == nil && manifests.isEmpty { return true }
        }
        guard preludeFile != nil || !manifests.isEmpty else { return host.preludeFlags.contains(where: args.contains) }
        let base = host.profile
        let prelude: String?
        if let preludeFile {
            guard let text = try? String(contentsOfFile: preludeFile, encoding: .utf8) else {
                FileHandle.standardError.write(Data("\(preludeFile): cannot read the prelude\n".utf8))
                exit(1)
            }
            prelude = text
        } else {
            prelude = base.prelude
        }
        var declared: [LoomLibrary] = []
        for manifest in manifests {
            do {
                declared.append(try LoomLibraryManifest.load(URL(fileURLWithPath: manifest)))
            } catch {
                FileHandle.standardError.write(Data("\(manifest): \(error)\n".utf8))
                exit(1)
            }
        }
        host.profile = LoomHostProfile(name: base.name, prelude: { prelude }, preludeDocs: { base.preludeDocs }, docs: base.docs, libraries: {
            let libraries = base.libraries()
            for library in declared where libraries.libraries[library.name] == nil { libraries.declare(library) }
            return libraries
        }, tooling: base.tooling, iconTable: base.iconTable)
        LoomHostProfile.current = host.profile
        return true
    }

    private mutating func run() -> Never {
        LoomHostProfile.current = host.profile
        LoomCompilation.useInProcessCompiler()
        let developerCLI = ProcessInfo.processInfo.environment["LOOM_DEVELOPER_CLI"] == "1"
        let developerCommand = args.count > 1 && LoomDeveloperCommand.commands.contains(args[1]) &&
            (args[1] != "docs" || args.contains("--json") || args.dropFirst(2).first == "cli")
        if developerCLI || developerCommand {
            let result = LoomDeveloperCommand(program: developerCLI ? "loom" : host.command).run(Array(args.dropFirst()))
            if args.contains("--json") {
                print(String(decoding: result.json, as: UTF8.self))
            } else if result.ok || ["test", "check"].contains(args.dropFirst().first ?? "") {
                print(result.message)
            } else {
                FileHandle.standardError.write(Data((result.message + "\n").utf8))
            }
            exit(result.ok ? 0 : 1)
        }

        guard args.count >= 2 else {
            FileHandle.standardError.write(usage.data(using: .utf8)!)
            exit(2)
        }

        switch args[1] {
        case "docs":
            _ = applyPreludeOptions()
            LoomDocs.repositoryRoot = repositoryRoot()
            let directoryHost = makeHost()
            let words = args.dropFirst(2).prefix { !$0.hasPrefix("--") }
            let topic = words.isEmpty ? nil : words.joined(separator: " ")
            let result = LoomAgentTools(host: directoryHost).call("loom_docs", topic.map { ["topic": $0] } ?? [:])
            if let text = result["text"] as? String {
                print(text)
            } else if let error = result["error"] as? String {
                FileHandle.standardError.write(Data((error + "\n").utf8))
            } else {
                print("topics: \(LoomDocs.topics.joined(separator: ", "))")
            }
            exit(result["ok"] as? Bool == true ? 0 : 1)
        case "tools":
            let specs: [[String: Any]] = LoomAgentTools.specs.map { spec in
                var properties: [String: Any] = [:]
                for p in spec.parameters { properties[p.name] = ["type": p.type, "description": p.description] }
                return ["name": spec.name, "description": spec.description, "input_schema": ["type": "object", "properties": properties, "required": spec.required]]
            }
            let data = try! JSONSerialization.data(withJSONObject: specs, options: [.prettyPrinted, .sortedKeys])
            print(String(decoding: data, as: UTF8.self))
            exit(0)
        case "tool":
            guard args.count >= 3 else {
                FileHandle.standardError.write(usage.data(using: .utf8)!)
                exit(2)
            }
            let json = args.count > 3 && !args[3].hasPrefix("--") ? args[3] : "{}"
            let output = LoomAgentTools(host: makeHost()).callJSON(args[2], json)
            print(output)
            exit(output.contains("\"ok\" : true") ? 0 : 1)
        case "export-profile":
            guard args.count >= 3 else {
                FileHandle.standardError.write(usage.data(using: .utf8)!)
                exit(2)
            }
            do {
                try LoomHostProfileFile.write(host.profile, to: URL(fileURLWithPath: args[2]))
                print("\(args[2]): \(host.profile.name) profile")
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("\(args[2]): \(error)\n".utf8))
                exit(1)
            }
        case "fuzz":
            guard let targets = option("--targets").map({ LoomFuzz.Target.list($0) }) ?? LoomFuzz.Target.allCases else {
                FileHandle.standardError.write(Data("--targets takes a comma-separated list of \(LoomFuzz.Target.allCases.map { $0.rawValue }.joined(separator: ", "))\n".utf8))
                exit(2)
            }
            let seed = option("--seed").flatMap { UInt64($0) } ?? UInt64(Date().timeIntervalSince1970)
            let out = URL(fileURLWithPath: option("--out") ?? FileManager.default.temporaryDirectory.appendingPathComponent("loom-fuzz").path)
            let executable = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
            let extra = repositoryRoot().map { ["--repo", $0.path] } ?? []
            if targets.contains(.decoder), let root = repositoryRoot() {
                LoomFuzz.extraCorpus = LoomDirectoryHost.repositoryScreens(root: root).values.sorted { $0.path < $1.path }.compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            }
            print("fuzzing \(targets.map { $0.rawValue }.joined(separator: ", ")) with seed \(seed); failures go to \(out.path)")
            let failures = LoomFuzzDriver.run(executable: executable, extraArguments: extra, targets: targets, seconds: option("--seconds").flatMap { Double($0) } ?? 60, seed: seed, out: out, log: { print($0); fflush(stdout) })
            exit(failures.isEmpty ? 0 : 1)
        case "fuzz-run":
            guard args.count >= 6, let target = LoomFuzz.Target(rawValue: args[2]), let seed = UInt64(args[3]), let start = Int(args[4]), let count = Int(args[5]) else { exit(2) }
            if target == .compiler || target == .runtime, let root = repositoryRoot(), let corpus = host.profile.tooling.fuzzCorpusDirectory {
                let fixtures = root.appendingPathComponent(corpus)
                LoomFuzz.regressionSources = ((try? FileManager.default.contentsOfDirectory(at: fixtures, includingPropertiesForKeys: nil)) ?? [])
                    .filter { $0.pathExtension == "loom" }.sorted { $0.path < $1.path }
                    .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            }
            if target == .decoder, let root = repositoryRoot() {
                LoomFuzz.extraCorpus = LoomDirectoryHost.repositoryScreens(root: root).values.sorted { $0.path < $1.path }.compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            }
            LoomFuzzDriver.child(target: target, seed: seed, start: start, count: count)
            exit(0)
        default:
            break
        }

        let outputFlags = self.args.dropFirst(2).indices.filter { self.args[$0] == "-o" }
        let output: URL?
        if let index = outputFlags.first {
            guard outputFlags.count == 1, index + 1 < self.args.count, !self.args[index + 1].isEmpty,
                  !self.args[index + 1].hasPrefix("-") else {
                FileHandle.standardError.write(Data("-o requires exactly one output path\n".utf8))
                exit(2)
            }
            output = URL(fileURLWithPath: self.args[index + 1])
        } else {
            output = nil
        }

        let usesPrelude = applyPreludeOptions()
        let args = self.args
        do {
            let source = try String(contentsOfFile: args[1], encoding: .utf8)
            let input = URL(fileURLWithPath: args[1]).standardizedFileURL.resolvingSymlinksInPath()
            let base = input.deletingLastPathComponent()
            var moduleRoot = base
            while moduleRoot.path != "/", moduleRoot.lastPathComponent != "Loom" {
                moduleRoot.deleteLastPathComponent()
            }
            if moduleRoot.path == "/" { moduleRoot = base }
            let modules = LoomModules.fileResolver(root: moduleRoot)
            var doc: Document
            do {
                let theme = repositoryRoot() == nil && host.profile.name == LoomHostProfile.engine.name ? LoomDeveloperTools.standaloneTheme : nil
                doc = try LoomCompiler.compile(source, prelude: usesPrelude ? host.profile.prelude : nil, libraries: usesPrelude ? host.profile.libraries() : nil, trust: .app, resources: LoomSVG.fileResolver(base: base), modules: modules, sourceID: input.path, theme: theme, warnings: { FileHandle.standardError.write("\($0.file ?? args[1]):\($0) (warning)\n".data(using: .utf8)!) })
            } catch let error as CompileError where error.isViewlessModule && args.contains("--skip-modules") {
                print("\(args[1]): module")
                exit(0)
            }
            try LoomShaderBuild.embedLibrary(&doc, file: args[1])
            let data = doc.encoded()
            do {
                _ = try Document(data: data, limits: .bundled)
            } catch {
                FileHandle.standardError.write("\(args[1]): does not decode with the bundled limits (maxDepth \(DecodeLimits.bundled.maxDepth)): \(error)\n".data(using: .utf8)!)
                exit(1)
            }
            if let output {
                try data.write(to: output)
            }
            if args.contains("--dump") {
                print("title: \(doc.title)")
                for (i, s) in doc.state.enumerated() { print("state[\(i)] \(s.name) = \(s.initial.text)") }
                for (i, e) in doc.exprs.enumerated() { print("expr[\(i)] deps=\(e.deps.slots) \(e.code)") }
                for (i, a) in doc.actions.enumerated() { print("action[\(i)] \(a.ops)") }
                for (i, n) in doc.nodes.enumerated() { print("node[\(i)] \(n.kind) children=\(n.children) props=\(n.props.map { "\($0.key)=\($0.value)" })") }
            }
            print("\(args[1]): \(doc.nodes.count) nodes, \(doc.exprs.count) exprs, \(doc.actions.count) actions, \(data.count) bytes")
            exit(0)
        } catch let error as CompileError {
            let excerpt = error.file == nil ? (try? String(contentsOfFile: args[1], encoding: .utf8)).flatMap { error.excerpt(in: $0) } : nil
            FileHandle.standardError.write("\(error.file ?? args[1]):\(error)\n\(excerpt.map { $0 + "\n" } ?? "")".data(using: .utf8)!)
            exit(1)
        } catch {
            FileHandle.standardError.write("\(args[1]):\(error)\n".data(using: .utf8)!)
            exit(1)
        }
    }
}
