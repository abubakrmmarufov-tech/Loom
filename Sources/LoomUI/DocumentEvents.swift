import AppKit
import LoomCore

extension LoomView {
    static let liveScrollHandler = "liveScroll"
    static let windowInputHandler = "windowInput"

    func reportLiveScroll(_ e: Element, started: Bool) {
        guard e.kind == .scroll, runtime.hasHandler(Self.liveScrollHandler) else { return }
        let offset = e.scrollOffset.y
        if started {
            documentLiveScroll = e
            documentLiveScrollOffset = offset
        } else {
            guard documentLiveScroll === e else { return }
            documentLiveScroll = nil
        }
        reportDocumentEvent(Self.liveScrollHandler, [.string(started ? "began" : "ended"), .double(Double(offset)), scrollIdentifier(e), .double(CACurrentMediaTime())], now: true)
    }

    func reportLiveScrollStep(_ e: Element, now: Bool = true) {
        let offset = e.scrollOffset.y
        guard offset != documentLiveScrollOffset else { return }
        documentLiveScrollOffset = offset
        reportDocumentEvent(Self.liveScrollHandler, [.string("changed"), .double(Double(offset)), scrollIdentifier(e), .double(CACurrentMediaTime())], now: now)
    }

    private func reportDocumentEvent(_ name: String, _ arguments: [Value], now: Bool) {
        guard runtime.handle(name, arguments), now, runtime.hasPendingChanges else { return }
        updateNow()
    }

    private func scrollIdentifier(_ e: Element) -> Value {
        e.style.id.isEmpty ? .null : .string(e.style.id)
    }

    func removeWindowInputMonitor() {
        if let monitor = windowInputMonitor { NSEvent.removeMonitor(monitor) }
        windowInputMonitor = nil
    }

    func updateWindowInputMonitor() {
        let needed = window != nil && runtime.trust == .app && runtime.hasHandler(Self.windowInputHandler)
        if needed, windowInputMonitor == nil {
            windowInputMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, let window = self.window, event.window === window, self.runtime.trust == .app else { return event }
                self.reportWindowInput(event, in: window)
                return event
            }
        } else if !needed {
            removeWindowInputMonitor()
        }
    }

    func reportWindowInput(_ event: NSEvent, in window: NSWindow) {
        let kind: String
        switch event.type {
        case .scrollWheel: kind = "scroll"
        case .leftMouseDown: kind = event.modifierFlags.contains(.control) ? "menu" : "press"
        default: kind = "menu"
        }
        let scroll = event.type == .scrollWheel
        let phase = !scroll ? "" : event.phase.contains(.began) ? "began" : event.phase.contains(.ended) ? "ended"
            : event.phase.contains(.cancelled) ? "cancelled" : event.phase.isEmpty ? "" : "changed"
        reportDocumentEvent(Self.windowInputHandler, [
            .string(kind), .double(scroll ? Double(event.scrollingDeltaX) : 0), .double(scroll ? Double(event.scrollingDeltaY) : 0),
            .string(phase), .bool(scroll && event.hasPreciseScrollingDeltas), .bool(windowInputIsOver(event, in: window)),
            .bool(scroll && !event.momentumPhase.isEmpty),
        ], now: true)
    }

    private func windowInputIsOver(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard bounds.contains(convert(event.locationInWindow, from: nil)), let content = window.contentView,
              let hit = content.hitTest(content.convert(event.locationInWindow, from: nil)) else { return false }
        return hit.isDescendant(of: self)
    }
}
