import Foundation
import LoomCompiler

public enum LoomFuzzDriver {
    public struct Failure {
        public let target: LoomFuzz.Target
        public let seed: UInt64
        public let iteration: Int
        public let kind: String
        public let input: URL?
    }

    public static func child(target: LoomFuzz.Target, seed: UInt64, start: Int, count: Int) {
        let completionSession = target == .compiler ? LoomCompletionSession() : nil
        defer { withExtendedLifetime(completionSession) {} }
        for i in start..<(start + count) {
            FileHandle.standardOutput.write(Data("\(i)\n".utf8))
            autoreleasepool { LoomFuzz.run(target, seed: seed, iteration: i) }
        }
        FileHandle.standardOutput.write(Data("done\n".utf8))
    }

    public static func run(executable: URL, extraArguments: [String] = [], targets: [LoomFuzz.Target], seconds: Double, seed: UInt64, out: URL, caseTimeout: Double = 10, batch: Int = 400, log: (String) -> Void) -> [Failure] {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var failures: [Failure] = []
        let share = seconds / Double(max(1, targets.count))
        for target in targets {
            let end = Date().addingTimeInterval(share)
            let effectiveBatch = target == .modelPayload ? max(batch, 5000) : (target == .gltf ? max(batch, 1000) : batch)
            var next = 0
            var cases = 0
            while Date() < end {
                let outcome = spawn(executable, arguments: ["fuzz-run", target.rawValue, String(seed), String(next), String(effectiveBatch)] + extraArguments, caseTimeout: caseTimeout, until: end)
                if outcome.failure == "spawn" {
                    failures.append(Failure(target: target, seed: seed, iteration: next, kind: "spawn", input: nil))
                    log("SPAWN \(target.rawValue): could not start \(executable.path)")
                    return failures
                }
                cases += max(0, outcome.last - next + 1)
                if let kind = outcome.failure {
                    let iteration = max(next, outcome.last)
                    let input = save(target, seed: seed, iteration: iteration, kind: kind, out: out)
                    failures.append(Failure(target: target, seed: seed, iteration: iteration, kind: kind, input: input))
                    log("\(kind.uppercased()) \(target.rawValue) seed \(seed) iteration \(iteration)\(input.map { " -> \($0.path)" } ?? "")")
                    next = iteration + 1
                } else if outcome.finished {
                    next += effectiveBatch
                } else {
                    next = outcome.last + 1
                }
            }
            log("\(target.rawValue): \(cases) cases, \(failures.filter { $0.target == target }.count) failures")
        }
        return failures
    }

    struct Outcome {
        var last: Int
        var finished: Bool
        var failure: String?
    }

    static func spawn(_ executable: URL, arguments: [String], caseTimeout: Double, until end: Date) -> Outcome {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let start = Int(arguments[3]) ?? 0
        let lock = NSLock()
        var last = start - 1
        var finished = false
        var progress = Date()
        var buffer = Data()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            lock.lock()
            defer { lock.unlock() }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 10) {
                let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex...newline)
                if line == "done" { finished = true } else if let i = Int(line) { last = i }
                progress = Date()
            }
        }
        do { try process.run() } catch { return Outcome(last: start - 1, finished: false, failure: "spawn") }
        var hung = false
        var stopped = false
        while process.isRunning {
            usleep(20_000)
            lock.lock()
            let quiet = Date().timeIntervalSince(progress)
            lock.unlock()
            if quiet > caseTimeout {
                hung = true
                kill(process.processIdentifier, SIGKILL)
                break
            }
            if Date() > end.addingTimeInterval(caseTimeout) {
                stopped = true
                kill(process.processIdentifier, SIGKILL)
                break
            }
        }
        process.waitUntilExit()
        pipe.fileHandleForReading.readabilityHandler = nil
        let rest = pipe.fileHandleForReading.readDataToEndOfFile()
        lock.lock()
        buffer.append(rest)
        for line in String(decoding: buffer, as: UTF8.self).split(separator: "\n") {
            if line == "done" { finished = true } else if let i = Int(line) { last = i }
        }
        let outcome = Outcome(last: last, finished: finished, failure: hung ? "hang" : (stopped || (finished && process.terminationStatus == 0) ? nil : "crash"))
        lock.unlock()
        return outcome
    }

    static func save(_ target: LoomFuzz.Target, seed: UInt64, iteration: Int, kind: String, out: URL) -> URL? {
        let ext: String
        switch target {
        case .decoder: ext = "loomb"
        case .compiler, .runtime: ext = "loom"
        case .vm, .json, .regex, .date: ext = "txt"
        case .modelPayload: ext = "lmp"
        case .audioPayload: ext = "tga"
        case .gltf: ext = "glb"
        }
        let url = out.appendingPathComponent("\(kind)-\(target.rawValue)-\(seed)-\(iteration).\(ext)")
        do {
            try LoomFuzz.input(target, seed: seed, iteration: iteration).write(to: url)
            return url
        } catch {
            return nil
        }
    }
}
