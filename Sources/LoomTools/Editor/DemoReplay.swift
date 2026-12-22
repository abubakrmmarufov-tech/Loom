import AppKit
@_spi(LoomTools) import LoomCore
@_spi(LoomTools) import LoomUI

final class DemoReplay {
    enum Step {
        case tap(String)
        case key(String)
        case scroll(String, Double)
        case set(String, Value)

        var code: String {
            switch self {
            case let .tap(id): return "tap(\(Value.string(id).literal))"
            case let .key(key): return "key(\(Value.string(key).literal))"
            case let .scroll(id, delta): return "scroll(\(delta), id: \(Value.string(id).literal))"
            case let .set(slot, value): return "set(\(slot): \(value.literal))"
            }
        }

        func apply(_ view: LoomView, runtime: LoomRuntime) -> Bool {
            switch self {
            case let .tap(id):
                return view.element(id: id).map { view.automationTap($0) } ?? false
            case let .key(key):
                return view.automationKey(key)
            case let .scroll(id, delta):
                guard let element = view.element(id: id), element.kind.isScroll else { return false }
                if element.kind == .hscroll { view.scroll(element, byX: delta) } else { view.scroll(element, by: delta) }
            case let .set(slot, value):
                runtime.set(slot, value)
            }
            return true
        }
    }

    private var monitor: Any?
    private var generation = 0
    private var pressedID: String?
    private var scrollStarts: [String: CGPoint] = [:]
    private weak var view: LoomView?
    private weak var runtime: LoomRuntime?
    private var document: Document?
    private var startingState: [String: Value] = [:]
    private var endingState: [String: Value] = [:]
    private(set) var steps: [Step] = []
    var onChange: (() -> Void)?
    private(set) var recording = false

    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

    func start(_ view: LoomView) {
        stop()
        self.view = view
        runtime = view.runtime
        document = view.runtime.document
        startingState = Self.state(view.runtime)
        endingState = startingState
        scrollStarts = Dictionary(view.elements(where: { $0.kind.isScroll && !$0.style.id.isEmpty }).map { ($0.style.id, $0.scrollOffset) }, uniquingKeysWith: { first, _ in first })
        steps = []
        recording = true
        view.onFieldSubmit = { [weak self] element in
            guard !element.style.id.isEmpty, !element.style.secure else { return }
            self?.append(.tap(element.style.id))
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .scrollWheel, .keyDown]) { [weak self] event in
            self?.record(event)
            return event
        }
        onChange?()
    }

    func stop() {
        generation += 1
        guard recording else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        view?.onFieldSubmit = nil
        pressedID = nil
        recording = false
        if let runtime { endingState = Self.state(runtime) }
        onChange?()
    }

    func append(_ step: Step) {
        guard recording, steps.count < 500 else { return }
        if case let .scroll(id, delta) = step, case let .scroll(lastID, lastDelta) = steps.last,
           lastID == id, lastDelta.sign == delta.sign {
            steps[steps.count - 1] = .scroll(id, lastDelta + delta)
        } else if case let .set(slot, value) = step, case let .set(previous, _) = steps.last, previous == slot {
            steps[steps.count - 1] = .set(slot, value)
        } else {
            steps.append(step)
        }
        onChange?()
    }

    func record(_ event: NSEvent) {
        guard let view, let runtime, view.runtime === runtime, event.window === view.window, !view.isHiddenOrHasHiddenAncestor else { return }
        let point = view.convert(event.locationInWindow, from: nil)
        switch event.type {
        case .leftMouseDown:
            pressedID = view.bounds.contains(point) ? view.developerTapTarget(at: point)?.style.id : nil
        case .leftMouseDragged:
            pressedID = nil
        case .leftMouseUp:
            let previous = pressedID
            pressedID = nil
            guard view.bounds.contains(point), let id = previous, view.developerTapTarget(at: point)?.style.id == id else { return }
            append(.tap(id))
        case .scrollWheel:
            guard view.bounds.contains(point),
                  let element = view.deepestRenderedElement(at: point, where: { $0.kind.isScroll && !$0.style.id.isEmpty && ($0.kind != .hscroll || $0.style.pager || $0.contentSize.width > $0.frame.width) }) else { return }
            let distance = LoomLayerScrolling.wheelDistance(event, strip: element.kind == .hscroll ? element : nil)
            if distance != 0 { append(.scroll(element.style.id, distance)) }
        case .keyDown:
            if let id = view.focusedFieldId, let element = view.element(id: id), !element.style.secure, element.style.secretField.isEmpty,
               let binding = element.style.binding, runtime.document.state.indices.contains(Int(binding)) {
                let slot = runtime.document.state[Int(binding)].name
                guard !runtime.secretSlotNames.contains(slot) else { return }
                let before = runtime.value(of: slot)
                let revision = generation
                let recorded = steps.count
                let isReturn = event.keyCode == 36 || event.keyCode == 76
                DispatchQueue.main.async { [weak self, weak runtime] in
                    guard let self, self.generation == revision, let value = runtime?.value(of: slot), value != before, !(isReturn && self.steps.count != recorded) else { return }
                    self.append(.set(slot, value))
                }
            } else if view.window?.firstResponder === view {
                let keys: [UInt16: String] = [48: "tab", 49: "space", 36: "return", 76: "enter", 53: "escape", 123: "left", 124: "right", 125: "down", 126: "up", 51: "delete"]
                guard let key = keys[event.keyCode] else { return }
                let flags: [(NSEvent.ModifierFlags, String)] = [(.shift, "shift"), (.command, "cmd"), (.control, "ctrl"), (.option, "option")]
                append(.key((flags.filter { event.modifierFlags.contains($0.0) }.map(\.1) + [key]).joined(separator: "+")))
            }
        default:
            break
        }
    }

    func play(_ view: LoomView) throws {
        stop()
        guard !steps.isEmpty else { throw LoomToolError("Record at least one interaction first") }
        let runtime = view.runtime
        guard runtime.document == document else { throw LoomToolError("The preview source changed since recording") }
        runtime.cancelScheduledActions()
        runtime.cancelPendingAwaits()
        view.focus(nil)
        for (key, value) in startingState { runtime.set(key, value) }
        view.updateNow()
        for (id, offset) in scrollStarts {
            guard let element = view.element(id: id) else { continue }
            if element.kind == .hscroll { view.scroll(element, byX: offset.x - element.scrollOffset.x) }
            else { view.scroll(element, by: offset.y - element.scrollOffset.y) }
        }
        for (index, step) in steps.enumerated() {
            guard step.apply(view, runtime: runtime) else { throw LoomToolError("Step \(index + 1) could not run: \(step.code)") }
            view.updateNow()
        }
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
            return "scroll(to: \(position), id: \(Value.string(id).literal))"
        }
        return "test \"Recorded Demo interactions\" {\n" + (setup + initialScroll + steps.map(\.code) + checks).map { "    " + $0 }.joined(separator: "\n") + "\n}\n"
    }

    private static func state(_ runtime: LoomRuntime) -> [String: Value] {
        let sourceSlots = Set(runtime.document.sources.map { Int($0.slot) })
        let redactor = runtime.redactor()
        return Dictionary(uniqueKeysWithValues: runtime.document.state.enumerated().compactMap { index, slot in
            guard !sourceSlots.contains(index), !redactor.slots.contains(slot.name), let value = runtime.value(of: slot.name),
                  value == redactor.value(value), value.literal.utf8.count <= 4096 else { return nil }
            return (slot.name, value)
        })
    }
}
