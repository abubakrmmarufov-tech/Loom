import AppKit
import LoomCompiler
import LoomCore

public struct LoomScenario {
    public var state: [String: Value] = [:]
    public var update: [String: Value] = [:]
    public var libraries: [String: Value] = [:]
    public var strings: [String: Value] = [:]
    public var actions: [Value] = []
    public var theme: String?
    public var direction: String?
    public var width: Double?
    public var height: Double?

    public init() {}

    func validate(document: Document, registry: LoomLibraries) throws {
        let unknown = Set(state.keys).union(update.keys).subtracting(document.state.map(\.name))
        if let slot = unknown.sorted().first { throw LoomToolError("unknown scenario state slot \(slot)") }
        for action in actions { try Self.validateAction(action) }
        for (name, response) in libraries.sorted(by: { $0.key < $1.key }) {
            guard registry.function(name) != nil else { throw LoomToolError("unknown mocked library function \(name)") }
            try Self.validateResponse(response, for: name)
        }
    }

    static let testCommands = ["scenario", "set", "tap", "select", "menu", "type", "focus", "key", "scroll", "swipe", "move", "handle", "advance", "expect", "expectEvent", "expectCall"]
    static let actionCommands: Set<String> = Set(testCommands).subtracting(["scenario"])
    static let testSetupCommands: Set<String> = ["scenario", "fixture"]

    static func unknownTestCommand(_ name: String) -> String {
        "unknown test command \(name); commands: \(testCommands.joined(separator: ", "))"
    }

    private static func validateAction(_ action: Value) throws {
        guard let fields = action.fixtureFields, fields.count == 1, let (name, value) = fields.first else {
            throw LoomToolError("each scenario action is one command, such as {\"tap\": \"id\"}, {\"key\": \"down\"} or {\"handle\": {\"name\": \"move\", \"args\": [2, 5]}}; actions: \(actionCommands.sorted().joined(separator: ", "))")
        }
        guard actionCommands.contains(name) else {
            throw LoomToolError("unknown scenario action \(name); actions: \(actionCommands.sorted().joined(separator: ", "))")
        }
        let shape: Bool
        switch name {
        case "set": shape = value.fixtureFields != nil
        case "handle": shape = value.asString != nil || (value.fixtureFields.map { $0["name"]?.asString != nil && Set($0.keys).isSubset(of: ["name", "args"]) && ($0["args"] == nil || $0["args"]?.asList != nil) } ?? false)
        case "tap", "focus", "key", "menu": shape = value.asString != nil
        case "type", "swipe", "select", "move": shape = value.asList?.count == 2
        case "scroll", "advance": shape = value.asDouble != nil || value.asList?.first?.asDouble != nil
        case "expect":
            if case let .string(source) = value { _ = try LoomFixtureExpression.parse(source) }
            shape = true
        default: shape = true
        }
        guard shape else {
            let forms = ["set": "{\"set\": {\"slot\": value}}", "handle": "{\"handle\": \"name\"} or {\"handle\": {\"name\": \"name\", \"args\": […]}}",
                         "type": "{\"type\": [\"id\", \"text\"]}", "swipe": "{\"swipe\": [\"row-id\", \"option-id\"]}", "select": "{\"select\": [\"id\", 1]}",
                         "move": "{\"move\": [\"row-id\", 2]}", "expect": "{\"expect\": \"a test expression\"}",
                         "scroll": "{\"scroll\": 180}", "advance": "{\"advance\": 25}"]
            throw LoomToolError("scenario action \(name) has the wrong form; write \(forms[name] ?? "{\"\(name)\": \"id\"}")")
        }
    }

    private static func validateResponse(_ response: Value, for name: String, allowSequence: Bool = true) throws {
        guard let fields = response.fixtureFields else { return }
        if let sequence = fields["sequence"] {
            guard allowSequence, fields.count == 1, let replies = sequence.asList else {
                throw LoomToolError("\(name): sequence must be a list of responses")
            }
            for reply in replies { try validateResponse(reply, for: name, allowSequence: false) }
            return
        }
        func records(_ field: String, multiple: Bool) throws -> [[String: Value]] {
            guard let value = fields[field] else { return [] }
            let items = multiple ? value.asList : [value]
            guard let items else { throw LoomToolError("\(name): \(field) must be a list of records") }
            let records = items.compactMap(\.fixtureFields)
            guard records.count == items.count else { throw LoomToolError("\(name): \(field) must be records") }
            return records
        }
        func validateDelay(_ value: Value?) throws {
            if let value, !(0...3_600_000).contains(value.asDouble ?? .nan) {
                throw LoomToolError("\(name): delayMs is out of range")
            }
        }
        try validateDelay(fields["delayMs"])
        for reply in try records("reply", multiple: false) + records("replies", multiple: true) {
            guard let handler = reply["handler"]?.asString, !handler.isEmpty else { throw LoomToolError("\(name): reply requires a handler") }
            if let args = reply["args"], args.asList == nil { throw LoomToolError("\(name): reply args must be a list") }
            try validateDelay(reply["delayMs"])
        }
        for publication in try records("publish", multiple: true) {
            guard publication["value"] != nil else { throw LoomToolError("\(name): publication requires a value") }
            try validateDelay(publication["delayMs"])
        }
    }

    fileprivate mutating func apply(_ values: [String: Value]) throws {
        func fields(_ key: String) throws -> [String: Value] {
            guard let value = values[key] else { return [:] }
            guard case let .record(record) = value else { throw LoomToolError("\(key) must be a record") }
            return Dictionary(uniqueKeysWithValues: record.map { ($0.key, $0.value) })
        }
        if let unknown = Set(values.keys).subtracting(["state", "update", "libraries", "strings", "actions", "theme", "direction", "width", "height"]).sorted().first {
            throw LoomToolError("unknown scenario field \(unknown)")
        }
        func merge(_ old: Value, _ new: Value) -> Value {
            guard case let .record(a) = old, case let .record(b) = new else { return new }
            var result = Dictionary(uniqueKeysWithValues: a.map { ($0.key, $0.value) })
            for (key, value) in b { result[key] = result[key].map { merge($0, value) } ?? value }
            return .record(result)
        }
        state.merge(try fields("state"), uniquingKeysWith: merge)
        update.merge(try fields("update"), uniquingKeysWith: merge)
        libraries.merge(try fields("libraries")) { _, new in new }
        strings.merge(try fields("strings")) { _, new in new }
        guard strings.values.allSatisfy({ $0.asString != nil }) else { throw LoomToolError("strings must contain strings") }
        if let value = values["actions"] {
            guard let list = value.asList else { throw LoomToolError("actions must be a list") }
            actions = list
        }
        if let value = values["theme"] {
            guard let name = value.asString, ["light", "dark"].contains(name) else { throw LoomToolError("theme must be light or dark") }
            theme = name
        }
        if let value = values["direction"] {
            guard let name = value.asString, ["ltr", "rtl"].contains(name) else { throw LoomToolError("direction must be ltr or rtl") }
            direction = name
        }
        if let value = values["width"] { width = try Self.dimension(value, name: "width") }
        if let value = values["height"] { height = try Self.dimension(value, name: "height") }
    }

    private static func dimension(_ value: Value, name: String) throws -> Double {
        guard let number = value.asDouble, (1...2048).contains(number) else { throw LoomToolError("\(name) must be between 1 and 2048") }
        return number
    }
}

public struct LoomScenarioFile {
    private let scenarios: [String: LoomScenario]

    public init() {
        scenarios = ["default": LoomScenario()]
    }

    private init(_ scenarios: [String: LoomScenario]) {
        self.scenarios = scenarios
    }

    public var names: [String] { ["default"] + scenarios.keys.filter { $0 != "default" }.sorted() }

    public func resolve(_ name: String?) throws -> LoomScenario {
        let name = name ?? "default"
        guard let scenario = scenarios[name] else {
            throw LoomToolError("unknown scenario \(name). Available: \(names.joined(separator: ", "))")
        }
        return scenario
    }

    public static func loadIfPresent(beside screen: URL) throws -> Self? {
        let stem = screen.deletingPathExtension()
        guard ["mock.json", "mock.loom"].contains(where: { FileManager.default.fileExists(atPath: stem.appendingPathExtension($0).path) }) else { return nil }
        return try load(beside: screen)
    }

    public static func load(beside screen: URL) throws -> Self {
        let stem = screen.deletingPathExtension()
        let json = stem.appendingPathExtension("mock.json")
        let loom = stem.appendingPathExtension("mock.loom")
        let files = [json, loom].filter { FileManager.default.fileExists(atPath: $0.path) }
        guard let file = files.first else { return Self() }
        guard files.count == 1 else { throw LoomToolError("use one mock file for \(screen.lastPathComponent)") }
        do {
            var base: [String: Value] = [:]
            var variants: [String: [String: Value]] = [:]
            if file == json {
                guard var input = try LoomToolJSON.read(json).fixtureFields else {
                    throw LoomToolError("expected a scenario object")
                }
                if let value = input.removeValue(forKey: "scenarios") {
                    guard let named = value.fixtureFields else { throw LoomToolError("scenarios must be named objects") }
                    variants = try named.mapValues { value in
                        guard let fields = value.fixtureFields else { throw LoomToolError("scenarios must be named objects") }
                        return fields
                    }
                }
                base = input
            } else {
                let source = try String(contentsOf: loom, encoding: .utf8)
                for block in try LoomFixtureBlock.parse(source, keyword: "scenario") {
                    var fields: [String: Value] = [:]
                    var libraries: [String: Value] = [:]
                    for step in block.steps {
                        let arguments = try step.arguments.map { try ($0.label, $0.expression.constant()) }
                        switch step.name {
                        case "state", "update", "strings":
                            let additions: [String: Value]
                            if arguments.count == 1, arguments[0].0 == nil, let record = arguments[0].1.fixtureFields {
                                additions = record
                            } else {
                                guard !arguments.isEmpty, arguments.allSatisfy({ $0.0 != nil }) else {
                                    throw LoomToolError("line \(step.line): expected named arguments or a record")
                                }
                                additions = Dictionary(uniqueKeysWithValues: arguments.compactMap { label, value in
                                    label.map { ($0, value) }
                                })
                            }
                            let previous = fields[step.name]?.fixtureFields ?? [:]
                            fields[step.name] = .record(previous.merging(additions) { _, latest in latest })
                        case "library":
                            guard arguments.count == 2, let name = arguments[0].1.asString else { throw LoomToolError("line \(step.line): expected a library name and response") }
                            libraries[name] = arguments[1].1
                        default:
                            guard arguments.count == 1 else { throw LoomToolError("line \(step.line): expected one argument") }
                            fields[step.name] = arguments[0].1
                        }
                    }
                    if !libraries.isEmpty { fields["libraries"] = .record(libraries) }
                    variants[block.name] = fields
                }
            }
            var original = LoomScenario()
            try original.apply(base)
            if let defaults = variants.removeValue(forKey: "default") { try original.apply(defaults) }
            var scenarios = ["default": original]
            for (name, override) in variants.sorted(by: { $0.key < $1.key }) {
                var scenario = original
                try scenario.apply(override)
                scenarios[name] = scenario
            }
            return Self(scenarios)
        } catch {
            throw LoomToolError("\(file.path): \(error)")
        }
    }
}

extension Value {
    var fixtureFields: [String: Value]? {
        guard case let .record(record) = self else { return nil }
        return Dictionary(uniqueKeysWithValues: record.map { ($0.key, $0.value) })
    }
}

final class LoomMockSession {
    struct Call {
        let name: String
        let arguments: [Value]
    }

    private struct Delivery {
        let due: Double
        let order: UInt64
        let run: () -> Void
        let timer: TimerHandle?

        func precedes(_ other: Delivery) -> Bool {
            due < other.due || (due == other.due && order < other.order)
        }
    }

    private final class TimerHandle {
        var cancelled = false
    }

    private final class Subscription {
        var cancelled = false
    }

    private(set) var calls: [Call] = []
    private(set) var errors: [String] = []
    private var cursors: [String: Int] = [:]
    private var pending: [Delivery] = []
    private var nextOrder: UInt64 = 0
    private var time: Double = 0
    private var automatic = false
    private let recordCalls: Bool

    init(recordCalls: Bool = true) {
        self.recordCalls = recordCalls
    }

    func startLiveDelivery() {
        automatic = true
        let deliveries = pending.sorted { $0.order < $1.order }
        pending.removeAll()
        for delivery in deliveries { schedule(max(0, delivery.due - time), delivery.run) }
    }

    func libraries(_ registry: LoomLibraries, document: Document, responses: [String: Value]) -> LoomLibraries {
        let libraries = LoomLibraries().merged(with: registry)
        let unimplemented = Set(registry.unimplemented)
        for name in document.functions {
            let scripted = responses[name]
            let missing = unimplemented.contains(name)
            let isClock = name.hasPrefix("time.") || name == "motion.reduced"
            for function in registry.functions(named: name) {
                switch function.kind {
                case .pure where scripted != nil || missing:
                    libraries.implement(name) { [weak self] arguments in
                        self?.response(name, arguments, scripted)?.value ?? .null
                    }
                case .pure where recordCalls:
                    libraries.implement(name) { [weak self] arguments in
                        self?.record(name, arguments)
                        return registry.callPure(name, arguments)
                    }
                case .action where scripted != nil || missing:
                    libraries.implementAction(name) { [weak self] arguments, call in
                        guard let self, let response = self.response(name, arguments, scripted) else { return }
                        for reply in response.replies {
                            guard let handler = reply["handler"]?.asString, !handler.isEmpty,
                                  let delay = self.delay(reply["delayMs"], name) else {
                                self.errors.append("\(name): reply requires a handler and a valid delay")
                                continue
                            }
                            let args = reply["args"]?.asList ?? []
                            self.schedule(delay) { call.send(handler == "$event" ? arguments.first?.text ?? "" : handler, args) }
                        }
                    }
                case .action where recordCalls:
                    libraries.implementAction(name) { [weak self] arguments, call in
                        self?.record(name, arguments)
                        registry.callAction(name, arguments, call)
                    }
                case .source where scripted != nil || missing || isClock:
                    libraries.implementSource(name) { [weak self] arguments, _, emit in
                        let subscription = Subscription()
                        guard let self, let response = self.response(name, arguments, scripted) else { return {} }
                        if let value = response.value { emit(value) }
                        for publication in response.publications {
                            guard let value = publication["value"], let delay = self.delay(publication["delayMs"], name) else {
                                self.errors.append("\(name): publication requires a value and a valid delay")
                                continue
                            }
                            self.schedule(delay) { if !subscription.cancelled { emit(value) } }
                        }
                        return { subscription.cancelled = true }
                    }
                case .async where scripted == nil && name == "time.sleep":
                    libraries.implementAsync(name) { [weak self] arguments, call in
                        guard let self else { return }
                        self.record(name, arguments)
                        let milliseconds = arguments.first?.asDouble ?? 0
                        guard milliseconds.isFinite && milliseconds > 0 else { return call.reply(.bool(true)) }
                        self.schedule(min(3_600_000, milliseconds)) { call.reply(.bool(true)) }
                    }
                case .async where scripted != nil || missing:
                    libraries.implementAsync(name) { [weak self] arguments, call in
                        guard let self else { return }
                        let response = self.response(name, arguments, scripted)
                        self.schedule(self.delay(response?.delay, name) ?? 0) {
                            if let failure = response?.failure { call.fail(failure) } else { call.reply(response?.value ?? .null) }
                        }
                    }
                default:
                    break
                }
            }
        }
        return libraries
    }

    struct Response {
        var value: Value?
        var failure: Value?
        var delay: Value?
        var replies: [[String: Value]] = []
        var publications: [[String: Value]] = []
    }

    private func record(_ name: String, _ arguments: [Value]) {
        if recordCalls { calls.append(Call(name: name, arguments: arguments)) }
    }

    private func response(_ name: String, _ arguments: [Value], _ script: Value?) -> Response? {
        record(name, arguments)
        guard var value = script else { return nil }
        if case let .record(record) = value, let sequence = record["sequence"] {
            let index = cursors[name, default: 0]
            guard let replies = sequence.asList, index < replies.count else {
                errors.append("\(name): mock responses exhausted at call \(index + 1)")
                return nil
            }
            value = replies[index]
            cursors[name] = index + 1
        }
        return Self.parse(value)
    }

    static func parse(_ value: Value) -> Response {
        guard case let .record(fields) = value else { return Response(value: value) }
        let failure = fields["error"]
        let result = fields["value"]
        let reply = fields["reply"]
        let replyList = fields["replies"]
        let publish = fields["publish"]
        guard result != nil || reply != nil || replyList != nil || publish != nil else {
            return Response(value: value, failure: failure, delay: failure == nil ? nil : fields["delayMs"])
        }
        var replies = replyList?.asList?.compactMap(\.fixtureFields) ?? []
        if let reply = reply?.fixtureFields { replies.insert(reply, at: 0) }
        return Response(value: result, failure: failure, delay: fields["delayMs"], replies: replies, publications: publish?.asList?.compactMap(\.fixtureFields) ?? [])
    }

    private func delay(_ value: Value?, _ name: String) -> Double? {
        let delay = value.map { $0.asDouble ?? .nan } ?? 0
        guard (0...3_600_000).contains(delay) else {
            errors.append("\(name): delayMs is out of range")
            return nil
        }
        return delay
    }

    private func schedule(_ delay: Double, _ work: @escaping () -> Void) {
        if automatic {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay / 1000, execute: work)
        } else {
            enqueue(delay, run: work)
        }
    }

    func scheduleTimer(_ kind: LoomTimerKind, seconds: Double, fire: @escaping () -> Void) -> (() -> Void)? {
        guard !automatic else { return nil }
        let handle = TimerHandle()
        armTimer(handle, interval: seconds * 1000, repeats: kind == .every, fire: fire)
        return { [weak self] in
            handle.cancelled = true
            if let self, let index = self.pending.firstIndex(where: { $0.timer === handle }) {
                _ = self.removeDelivery(at: index)
            }
        }
    }

    private func armTimer(_ handle: TimerHandle, interval: Double, repeats: Bool, fire: @escaping () -> Void) {
        let run: () -> Void = { [weak self] in
            guard !handle.cancelled else { return }
            if repeats { self?.armTimer(handle, interval: interval, repeats: true, fire: fire) }
            fire()
        }
        if automatic {
            DispatchQueue.main.asyncAfter(deadline: .now() + interval / 1000, execute: run)
        } else {
            enqueue(interval, timer: handle, run: run)
        }
    }

    private func enqueue(_ delay: Double, timer: TimerHandle? = nil, run: @escaping () -> Void) {
        pending.append(Delivery(due: time + delay, order: nextOrder, run: run, timer: timer))
        nextOrder += 1
        siftUp(from: pending.count - 1)
    }

    private func siftUp(from index: Int) {
        var index = index
        while index > 0 {
            let parent = (index - 1) / 2
            guard pending[index].precedes(pending[parent]) else { return }
            pending.swapAt(index, parent)
            index = parent
        }
    }

    private func removeDelivery(at index: Int) -> Delivery {
        pending.swapAt(index, pending.count - 1)
        let removed = pending.removeLast()
        guard index < pending.count else { return removed }
        if index > 0, pending[index].precedes(pending[(index - 1) / 2]) {
            siftUp(from: index)
            return removed
        }
        var parent = index
        while parent < pending.count / 2 {
            let left = parent * 2 + 1
            let right = left + 1
            let child = right < pending.count && pending[right].precedes(pending[left]) ? right : left
            guard pending[child].precedes(pending[parent]) else { break }
            pending.swapAt(parent, child)
            parent = child
        }
        return removed
    }

    func advance(_ milliseconds: Double, settle: () -> Void) throws {
        guard (0...3_600_000).contains(milliseconds) else { throw LoomToolError("advance requires milliseconds between 0 and 3600000") }
        let end = time + milliseconds
        var remaining = 10_000
        while let next = pending.first, next.due <= end {
            guard remaining > 0 else { throw LoomToolError("mock delivery limit exceeded: more than 10000 replies and timer firings in one advance; advance in smaller steps or slow the every(…) timer") }
            remaining -= 1
            let delivery = removeDelivery(at: 0)
            time = delivery.due
            delivery.run()
            settle()
        }
        time = end
    }
}
