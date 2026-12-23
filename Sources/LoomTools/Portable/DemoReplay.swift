import Foundation
@_spi(LoomTools) import LoomCore

struct DemoReplayLog {
    enum Step {
        case tap(String)
        case key(String)
        case scroll(String, Double)
        case set(String, Value)

        var code: String {
            switch self {
            case let .tap(id): return "tap(\(Value.string(id).literal))"
            case let .key(key): return "key(\(Value.string(key).literal))"
            case let .scroll(id, delta): return "scroll(\(Value.double(delta).literal), id: \(Value.string(id).literal))"
            case let .set(slot, value): return "set(\(slot): \(value.literal))"
            }
        }
    }

    private(set) var scrollStarts: [String: CGPoint] = [:]
    private(set) var startingState: [String: Value] = [:]
    private(set) var endingState: [String: Value] = [:]
    private(set) var steps: [Step] = []
    private(set) var recording = false

    mutating func start(state: [String: Value], scrollStarts: [String: CGPoint]) {
        startingState = state
        endingState = startingState
        self.scrollStarts = scrollStarts
        steps = []
        recording = true
    }

    mutating func stop(state: () -> [String: Value]?) {
        guard recording else { return }
        recording = false
        if let state = state() { endingState = state }
    }

    @discardableResult
    mutating func append(_ step: Step) -> Bool {
        guard recording, steps.count < 500 else { return false }
        if case let .scroll(id, delta) = step, case let .scroll(lastID, lastDelta) = steps.last,
           lastID == id, lastDelta.sign == delta.sign {
            steps[steps.count - 1] = .scroll(id, lastDelta + delta)
        } else if case let .set(slot, value) = step, case let .set(previous, _) = steps.last, previous == slot {
            steps[steps.count - 1] = .set(slot, value)
        } else {
            steps.append(step)
        }
        return true
    }

    var test: String? {
        guard !steps.isEmpty else { return nil }
        let bindings = startingState.keys.sorted()
        let setup = bindings.isEmpty ? [] : ["set(" + bindings.map { "\($0): \(startingState[$0]!.literal)" }.joined(separator: ", ") + ")"]
        let checks = bindings.compactMap { key -> String? in
            guard let end = endingState[key], end != startingState[key] else { return nil }
            return "expect(\(key) == \(end.literal))"
        }
        let initialScroll = scrollStarts.keys.sorted().compactMap { id -> String? in
            guard let offset = scrollStarts[id] else { return nil }
            let position = offset.x == 0 ? offset.y : offset.x
            return "scroll(to: \(Value.double(Double(position)).literal), id: \(Value.string(id).literal))"
        }
        return "test \"Recorded Demo interactions\" {\n" + (setup + initialScroll + steps.map(\.code) + checks).map { "    " + $0 }.joined(separator: "\n") + "\n}\n"
    }

    static func state(_ runtime: LoomRuntime) -> [String: Value] {
        let sourceSlots = Set(runtime.document.sources.map { Int($0.slot) })
        let redactor = runtime.redactor()
        return Dictionary(uniqueKeysWithValues: runtime.document.state.enumerated().compactMap { index, slot in
            guard !sourceSlots.contains(index), !redactor.slots.contains(slot.name), let value = runtime.value(of: slot.name),
                  value == redactor.value(value), value.literal.utf8.count <= 4096 else { return nil }
            return (slot.name, value)
        })
    }
}

extension Value {
    var literal: String {
        switch self {
        case .null: return "nil"
        case let .bool(b): return b ? "true" : "false"
        case let .int(i): return String(i)
        case let .double(d): return Value.plainDecimal(d)
        case let .string(s): return Value.quoted(s)
        case let .list(l): return "[" + l.map { $0.literal }.joined(separator: ", ") + "]"
        case let .record(r): return r.isEmpty ? "[:]" : "[" + r.sorted(by: { $0.key < $1.key }).map { "\(Value.string($0.key).literal): \($0.value.literal)" }.joined(separator: ", ") + "]"
        case let .spans(s): return s.asValueList().literal
        }
    }

    private static func plainDecimal(_ number: Double) -> String {
        let parts = String(number).split(separator: "e")
        guard parts.count == 2, let exponent = Int(parts[1]) else { return String(number) }
        let sign = number < 0 ? "-" : ""
        let digits = parts[0].filter(\.isNumber)
        guard exponent > 0 else { return sign + "0." + String(repeating: "0", count: -exponent - 1) + digits }
        return sign + digits + String(repeating: "0", count: max(0, exponent + 1 - digits.count)) + ".0"
    }

    private static func quoted(_ text: String) -> String {
        var quoted = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar == "\\" || scalar == "\"" || scalar == "\n" { quoted.append("\\") }
            quoted.append(scalar == "\n" ? "n" : scalar)
        }
        return "\"" + String(quoted) + "\""
    }
}
