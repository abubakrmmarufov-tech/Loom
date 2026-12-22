import AppKit
import LoomBenchScenes

public struct BenchCommand {
    private let executable: String
    private let arguments: [String]
    private var options = LayoutBench.Options()

    public init(_ arguments: [String]) {
        executable = Bundle.main.executablePath ?? arguments.first ?? ""
        self.arguments = Array(arguments.dropFirst())
        options.runs = max(1, Int(value("--runs") ?? "") ?? 5)
        options.frames = max(1, Int(value("--frames") ?? "") ?? 240)
        if arguments.contains("--work-only") {
            options.warmsUp = false
            options.paced = false
        }
        if arguments.contains("--unpaced") { options.paced = false }
        options.snapshots = value("--snapshots").map { URL(fileURLWithPath: $0) }
    }

    private static let usage = """
    swift run LoomLayoutBench [--backend ca|gpui] [--scenario name[,name]] [--json out.json] [--compare base.json]
                              [--runs 5] [--frames 240] [--check base.json] [--snapshots folder]
                              [--loop seconds] [--work-only] [--unpaced] [--list]
                              [--present inertia|touches]
    """

    private func value(_ name: String) -> String? {
        guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    private static func complain(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

    public func run() -> Int32 {
        if arguments.contains("--help") { print(Self.usage); return 0 }
        if arguments.contains("--list") {
            for scenario in Scenario.all { print(scenario.name.padding(toLength: 24, withPad: " ", startingAt: 0) + scenario.summary) }
            return 0
        }
        guard LayoutBench.isOptimized || arguments.contains("--work-only") else { return relaunchOptimized() }
        let backend = value("--backend") ?? "ca"
        guard ["ca", "gpui"].contains(backend) else { Self.complain(Self.usage); return 2 }
        do {
            if let fling = value("--present") { return try presentTimes(fling, backend: backend) }
            let scenarios = try value("--scenario").map { try $0.split(separator: ",").map { try Scenario.named(String($0)) } } ?? Scenario.all
            if arguments.contains("--child") { return try measureChild(scenarios) }
            return try measureAll(scenarios, backend: backend)
        } catch {
            Self.complain("\(error)")
            return 1
        }
    }

    private func presentTimes(_ name: String, backend: String) throws -> Int32 {
        guard let fling = PresentFling(rawValue: name) else { Self.complain(Self.usage); return 2 }
        if backend == "gpui", !LayoutBench.usesMirror { throw LayoutBenchError.unavailable("the GPUI renderer did not load") }
        let report = try PresentBench().measure(fling, runs: options.runs)
        print(String(decoding: try JSONEncoder().encode(report), as: UTF8.self))
        return 0
    }

    private func relaunchOptimized() -> Int32 {
        Self.complain("LoomLayoutBench measures optimised builds: building one with LOOM_BENCH=1 in .build/bench")
        let command = ["swift", "run", "-c", "release", "--package-path", Self.packageRoot.path, "--scratch-path", Self.packageRoot.appendingPathComponent(".build/bench").path, "LoomLayoutBench"]
        return (try? Self.launch("/usr/bin/env", command + arguments, environment: ["LOOM_BENCH": "1"])) ?? 1
    }

    static var packageRoot: URL { (0..<4).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() } }

    @discardableResult
    private static func launch(_ path: String, _ arguments: [String], environment: [String: String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    private func environment(for backend: String) throws -> [String: String] {
        guard backend == "gpui" else { return ["LOOM_BACKEND": "ca"] }
        let bundle = ProcessInfo.processInfo.environment["LOOM_GPUI_BUNDLE"] ?? Self.packageRoot.appendingPathComponent("Devkit/gpui/target/LoomGPUI.bundle").path
        guard FileManager.default.fileExists(atPath: bundle) else { throw LayoutBenchError.unavailable("no GPUI bundle at \(bundle): run bash Devkit/gpui/build.sh or set LOOM_GPUI_BUNDLE") }
        return ["LOOM_BACKEND": "gpui", "LOOM_GPUI_BUNDLE": bundle]
    }

    private func measureChild(_ scenarios: [Scenario]) throws -> Int32 {
        let bench = LayoutBench(options)
        if value("--backend") == "gpui", !LayoutBench.usesMirror { throw LayoutBenchError.unavailable("the GPUI renderer did not load") }
        if let seconds = value("--loop").flatMap(Double.init) {
            for scenario in scenarios { try bench.loop(scenario, seconds: seconds) }
            return 0
        }
        var report = Self.report(backend: value("--backend") ?? "ca", options)
        for scenario in scenarios { report.scenarios[scenario.name] = try bench.measure(scenario) }
        if let path = value("--json") { try report.write(to: URL(fileURLWithPath: path)) }
        return 0
    }

    private func measureAll(_ scenarios: [Scenario], backend: String) throws -> Int32 {
        let environment = try environment(for: backend)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("loom-layout-bench-\(getpid())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var report = Self.report(backend: backend, options)
        var failures: Int32 = 0
        let kept = ["--runs", "--frames", "--snapshots", "--loop"].flatMap { name in value(name).map { [name, $0] } ?? [] } + ["--work-only", "--unpaced"].filter(arguments.contains)
        print("\(backend), \(options.runs) runs of \(options.frames) frames at \(Stage.framesPerSecond) Hz, load \(String(format: "%.1f", report.machine.load))")
        print(BenchReport.header)
        for scenario in scenarios {
            let file = folder.appendingPathComponent(scenario.name + ".json")
            let status = try Self.launch(executable, ["--child", "--backend", backend, "--scenario", scenario.name, "--json", file.path] + kept, environment: environment)
            if value("--loop") != nil { continue }
            guard status == 0, let result = try? BenchReport.load(file).scenarios[scenario.name] else {
                Self.complain("\(scenario.name) failed with status \(status)")
                failures += 1
                continue
            }
            report.scenarios[scenario.name] = result
            print(BenchReport.line(scenario.name, result))
            fflush(stdout)
        }
        if backend == "gpui", !report.scenarios.isEmpty { print("\n" + report.mirrorStages) }
        if let path = value("--json") { try report.write(to: URL(fileURLWithPath: path)) }
        if let path = value("--compare") { print("\n" + report.comparison(with: try BenchReport.load(URL(fileURLWithPath: path)))) }
        if let path = value("--check") {
            let excesses = report.excesses(over: try BenchReport.load(URL(fileURLWithPath: path)))
            excesses.forEach { Self.complain($0) }
            failures += Int32(excesses.count)
        }
        return failures == 0 ? 0 : 1
    }

    private static func report(backend: String, _ options: LayoutBench.Options) -> BenchReport {
        var load = [0.0, 0, 0]
        getloadavg(&load, 3)
        let machine = Machine(model: text("machdep.cpu.brand_string"), cores: ProcessInfo.processInfo.activeProcessorCount, system: ProcessInfo.processInfo.operatingSystemVersionString,
                              load: Spread.rounded(load[0]), scale: Double(NSScreen.main?.backingScaleFactor ?? 1), optimized: LayoutBench.isOptimized)
        return BenchReport(backend: backend, commit: revision(), machine: machine, runs: options.runs, frames: options.frames)
    }

    private static func text(_ name: String) -> String { output("/usr/sbin/sysctl", ["-n", name]) }

    private static func revision() -> String { output("/usr/bin/git", ["-C", packageRoot.path, "rev-parse", "--short", "HEAD"]) }

    private static func output(_ path: String, _ arguments: [String]) -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
