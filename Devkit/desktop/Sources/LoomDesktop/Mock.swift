import Foundation
import LoomCore

struct Scenario {
    var state: [String: Value] = [:]
    var update: [String: Value] = [:]
    var libraries: [String: Value] = [:]
    var strings: [String: Value] = [:]
    var theme: String?
    var rightToLeft = false
    var width: Double?
    var height: Double?

    init(_ file: URL?, name: String?) throws {
        guard let file else {
            if let name { throw Failure("no mock file for scenario \(name)") }
            return
        }
        guard var fields = LoomJSON.decodeUTF8(try Data(contentsOf: file), maxBytes: 64 << 20, maxNodes: 2_000_000, maxDepth: 48)?.fields else {
            throw Failure("\(file.path): expected a JSON object")
        }
        var variants = fields.removeValue(forKey: "scenarios")?.fields ?? [:]
        apply(fields)
        if let value = variants.removeValue(forKey: "default") {
            guard let defaults = value.fields else { throw Failure("default scenario in \(file.lastPathComponent) must be an object") }
            apply(defaults)
        }
        guard let name, name != "default" else { return }
        guard let variant = variants[name]?.fields else {
            let available = ["default"] + variants.keys.sorted()
            throw Failure("no scenario \(name) in \(file.lastPathComponent); available: \(available.joined(separator: ", "))")
        }
        apply(variant)
    }

    private mutating func apply(_ fields: [String: Value]) {
        func merge(_ old: Value, _ new: Value) -> Value {
            guard let a = old.fields, let b = new.fields else { return new }
            return .record(a.merging(b, uniquingKeysWith: merge))
        }
        state.merge(fields["state"]?.fields ?? [:], uniquingKeysWith: merge)
        update.merge(fields["update"]?.fields ?? [:], uniquingKeysWith: merge)
        libraries.merge(fields["libraries"]?.fields ?? [:]) { $1 }
        strings.merge(fields["strings"]?.fields ?? [:]) { $1 }
        theme = fields["theme"]?.asString ?? theme
        if let direction = fields["direction"]?.asString { rightToLeft = direction == "rtl" }
        width = fields["width"]?.asDouble ?? width
        height = fields["height"]?.asDouble ?? height
    }
}

extension Value {
    var fields: [String: Value]? {
        guard case let .record(record) = self else { return nil }
        return Dictionary(uniqueKeysWithValues: record.map { ($0.key, $0.value) })
    }

    static func record(_ fields: [String: Value]) -> Value { .record(LoomRecord(fields)) }
}

final class Clock {
    private final class Entry {
        let due: Double
        let order: Int
        var work: (() -> Void)?

        init(_ due: Double, _ order: Int, _ work: @escaping () -> Void) {
            self.due = due
            self.order = order
            self.work = work
        }
    }

    private static let longestFrame = 0.1

    var uptime: () -> Double = { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }
    private var advanced = 0.0
    private var visibleBeforeResume = 0.0
    private var visibleSince = 0.0
    var frameTime: Double { visibleBeforeResume + (advanced - visibleSince) }
    private var advancedAt: Double?
    var now: Double { advanced + (advancedAt.map { uptime() - $0 } ?? 0) }
    private var entries: [Entry] = []
    private var order = 0

    var next: Double? {
        entries.removeAll { $0.work == nil }
        return entries.map(\.due).min()
    }

    @discardableResult
    func schedule(_ delay: Double, _ work: @escaping () -> Void) -> () -> Void {
        order += 1
        let entry = Entry(now + max(0, delay), order, work)
        entries.append(entry)
        return { [weak entry] in entry?.work = nil }
    }

    func advance(to time: Double, resumingFrames: Bool = false) {
        let time = max(advanced, time)
        if resumingFrames {
            visibleBeforeResume = frameTime
            visibleSince = time
        }
        advanced = time
        advancedAt = uptime()
        let due = entries.filter { $0.due <= advanced }.sorted { ($0.due, $0.order) < ($1.due, $1.order) }
        entries.removeAll { $0.due <= advanced }
        for entry in due { entry.work?() }
    }

    func timer(_ kind: LoomTimerKind, _ seconds: Double, _ fire: @escaping () -> Void) -> () -> Void {
        guard kind == .every else { return schedule(seconds, fire) }
        let interval = max(0.01, seconds)
        var due = now + interval
        var cancel: () -> Void = {}
        var stopped = false
        func arm() {
            cancel = schedule(due - now) { [self] in
                let late = now - due, passed = Int(late / interval) + 1
                due += Double(passed) * interval
                arm()
                for _ in 0..<(late > Self.longestFrame ? 1 : passed) where !stopped { fire() }
            }
        }
        arm()
        return {
            stopped = true
            cancel()
        }
    }

    private final class Ticks {
        static let earliestShareOfPeriod = 0.9
        let period: Double
        let tick: (Double) -> Void
        var last: Double?
        var cancel: () -> Void = {}

        init(_ maxFps: Double, since start: Double?, _ tick: @escaping (Double) -> Void) {
            period = maxFps.isFinite && maxFps > 0 ? Self.earliestShareOfPeriod / maxFps : 0
            last = start
            self.tick = tick
        }
    }

    func frames(maxFps: Double, since start: Double?, _ tick: @escaping (Double) -> Void) -> () -> Void {
        let ticks = Ticks(maxFps, since: start, tick)
        scheduleNext(ticks)
        return { ticks.cancel() }
    }

    private func scheduleNext(_ ticks: Ticks) {
        ticks.cancel = schedule(ticks.period) { [weak self] in
            guard let self else { return }
            let time = self.frameTime
            let passed = ticks.last.map { time - $0 } ?? 0
            ticks.last = time
            self.scheduleNext(ticks)
            ticks.tick(passed)
        }
    }
}

protocol ScreenLibraries: AnyObject {
    func libraries(_ registry: LoomLibraries, for document: Document) -> LoomLibraries
}

final class Mock: ScreenLibraries {
    private struct Response {
        var value: Value?
        var failure: Value?
        var delay = 0.0
        var replies: [[String: Value]] = []
        var publications: [[String: Value]] = []

        init(_ script: Value) {
            guard let fields = script.fields, ["value", "reply", "replies", "publish", "error"].contains(where: { fields[$0] != nil }) else {
                value = script
                return
            }
            value = fields["value"]
            failure = fields["error"]
            delay = (fields["delayMs"]?.asDouble ?? 0) / 1000
            replies = [fields["reply"]].compactMap { $0?.fields } + (fields["replies"]?.asList ?? []).compactMap(\.fields)
            publications = (fields["publish"]?.asList ?? []).compactMap(\.fields)
        }
    }

    private let scripts: [String: Value]
    private let clock: Clock
    private var cursors: [String: Int] = [:]

    init(_ scripts: [String: Value], clock: Clock) {
        self.scripts = scripts
        self.clock = clock
    }

    private func respond(_ name: String, _ arguments: [Value]) -> Response? {
        guard var script = scripts[name] else {
            Log.note("mock call: \(name)")
            return nil
        }
        if let replies = script.fields?["sequence"]?.asList {
            let index = cursors[name, default: 0]
            cursors[name] = index + 1
            guard let reply = index < replies.count ? replies[index] : replies.last else { return nil }
            script = reply
        } else if let table = script.fields?["byArgument"]?.fields {
            return table[arguments.first?.text ?? ""].map(Response.init)
        }
        return Response(script)
    }

    func libraries(_ registry: LoomLibraries, for document: Document) -> LoomLibraries {
        let result = LoomLibraries().merged(with: registry)
        let missing = Set(registry.unimplemented)
        for name in document.functions where scripts[name] != nil || missing.contains(name) {
            for function in registry.functions(named: name) {
                switch function.kind {
                case .pure:
                    result.implement(name) { [weak self] in self?.respond(name, $0)?.value ?? .null }
                case .action:
                    result.implementAction(name) { [weak self] arguments, call in
                        guard let self, let response = self.respond(name, arguments) else { return }
                        for reply in response.replies {
                            guard let handler = reply["handler"]?.asString else { continue }
                            self.clock.schedule((reply["delayMs"]?.asDouble ?? 0) / 1000) {
                                call.send(handler == "$event" ? arguments.first?.text ?? "" : handler, reply["args"]?.asList ?? [])
                            }
                        }
                    }
                case .source:
                    result.implementSource(name) { [weak self] arguments, _, emit in
                        guard let self, let response = self.respond(name, arguments) else { return {} }
                        if let value = response.value { emit(value) }
                        let cancels = response.publications.compactMap { publication in
                            publication["value"].map { value in self.clock.schedule((publication["delayMs"]?.asDouble ?? 0) / 1000) { emit(value) } }
                        }
                        return { cancels.forEach { $0() } }
                    }
                case .async:
                    result.implementAsync(name) { [weak self] arguments, call in
                        guard let self else { return }
                        let response = self.respond(name, arguments)
                        self.clock.schedule(response?.delay ?? 0) {
                            if let failure = response?.failure { call.fail(failure) } else { call.reply(response?.value ?? .null) }
                        }
                    }
                }
            }
        }
        return result
    }
}
