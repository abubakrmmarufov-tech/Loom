import AppKit
import LoomCore

extension LoomView {
    static let geometryOscillationWindow: CFTimeInterval = 0.25

    static func number(_ v: CGFloat) -> Value {
        guard v.isFinite else { return .int(0) }
        return v == v.rounded() && abs(v) < 1e15 ? .int(Int(v)) : .double(Double(v))
    }

    private static let geometryKeys = ["height", "rootX", "rootY", "width"]
    private static let scrollGeometryKeys = [
        "contentHeight", "contentWidth", "fromBottom", "fromTrailing", "height", "rootX", "rootY", "width", "x", "y"
    ]

    static func geometryValue(_ e: Element) -> Value {
        var origin = e.frame.origin
        var parent = e.layoutParent
        while let x = parent {
            origin.x += x.frame.minX
            origin.y += x.frame.minY
            parent = x.layoutParent
        }
        let height = number(e.frame.height)
        let rootX = number(origin.x)
        let rootY = number(origin.y)
        let width = number(e.frame.width)
        guard e.kind.isScroll else {
            return .record(LoomRecord(shape: LoomShape.of(sorted: geometryKeys), values: [height, rootX, rootY, width]))
        }
        let x = e.leadingScrollOffset(e.scrollOffset.x)
        return .record(LoomRecord(shape: LoomShape.of(sorted: scrollGeometryKeys), values: [
            number(e.contentSize.height), number(e.contentSize.width),
            number(max(0, e.maxScrollOffset - e.scrollOffset.y)),
            number(max(0, e.contentSize.width - e.frame.width - x)),
            height, rootX, rootY, width, number(x), number(e.scrollOffset.y)
        ]))
    }

    static func offsetValue(_ e: Element) -> Value {
        number(e.kind == .hscroll ? e.leadingScrollOffset(e.scrollOffset.x) : e.scrollOffset.y)
    }

    @discardableResult
    func publishGeometry(scrolled: Element? = nil, guardsOscillation: Bool = false) -> Bool {
        guard runtime.hasGeometryBindings else { return false }
        var changed = false
        var pruning = false
        var events: [(Element, Int32)] = []
        let now = guardsOscillation ? CACurrentMediaTime() : 0
        for target in runtime.geometryTargets {
            guard let e = target.element else { pruning = true; continue }
            if let scrolled, e !== scrolled { continue }
            guard e.parent != nil || e === runtime.root, !e.style.hidden, !e.isInactiveAlternative else { continue }
            var wrote = false
            if let slot = e.style.scrollBinding, runtime.set(slot: Int(slot), LoomView.offsetValue(e)) { wrote = true }
            if let slot = e.style.geometryBinding, publish(LoomView.geometryValue(e), to: slot, target: target, now: now, guardsOscillation: guardsOscillation) { wrote = true }
            guard wrote else { continue }
            changed = true
            if let action = e.style.onChange { events.append((e, action)) }
        }
        if pruning { runtime.pruneGeometryTargets() }
        for (e, action) in events { runtime.perform(action: action, on: e, arguments: [e.kind.isScroll ? LoomView.offsetValue(e) : LoomView.geometryValue(e)]) }
        return changed
    }

    private func publish(_ value: Value, to slot: Int32, target: LoomGeometryTarget, now: CFTimeInterval, guardsOscillation: Bool) -> Bool {
        guard value != target.published else { return false }
        if guardsOscillation, value == target.previous, now - target.previousAt < LoomView.geometryOscillationWindow { return false }
        target.previous = target.published
        target.previousAt = now
        target.published = value
        return runtime.set(slot: Int(slot), value)
    }
}
