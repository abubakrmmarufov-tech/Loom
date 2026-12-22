import AppKit
import LoomCore

extension LoomView {
    public static func keyName(_ event: NSEvent) -> String? {
        let key: LoomDocumentKey
        switch event.keyCode {
        case 123: key = .left
        case 124: key = .right
        case 125: key = .down
        case 126: key = .up
        case 53: key = .escape
        case 116: key = .pageUp
        case 121: key = .pageDown
        case 115: key = .home
        case 119: key = .end
        case 36, 76: key = .enter
        case 51: key = .backspace
        case 117: key = .delete
        case 49: key = .space
        default: return nil
        }
        return key.name
    }

    public static func keyModifiers(_ flags: NSEvent.ModifierFlags) -> Value {
        LoomDocumentKey.modifiers(shift: flags.contains(.shift), command: flags.contains(.command),
                                  option: flags.contains(.option), control: flags.contains(.control))
    }

    public static func shortcutKeyName(_ event: NSEvent) -> String? {
        LoomDocumentKey.shortcut(tab: event.keyCode == 48, command: event.modifierFlags.contains(.command),
                                 control: event.modifierFlags.contains(.control), characters: event.charactersIgnoringModifiers)
    }

    static func fieldKeyName(_ selector: Selector, event: NSEvent?) -> String? {
        switch selector {
        case #selector(NSResponder.moveUp(_:)): return "up"
        case #selector(NSResponder.moveDown(_:)): return "down"
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)): return "tab"
        case #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)): return "pageUp"
        case #selector(NSResponder.scrollPageDown(_:)), #selector(NSResponder.pageDown(_:)): return "pageDown"
        case #selector(NSResponder.cancelOperation(_:)): return "escape"
        default: break
        }
        guard let event else { return nil }
        return event.keyCode == 53 ? "escape" : shortcutKeyName(event)
    }

    func ownKeyEvent(_ event: NSEvent?) -> NSEvent? {
        guard let event, event.type == .keyDown, let window, event.window === window else { return nil }
        return event
    }

    func focusTakesKey(_ name: String) -> Bool {
        LoomDocumentKey.focusTakes(name, kind: focused?.kind, vertical: focused?.style.vertical == true)
    }
}

extension LoomView: DocumentEventHost {
    var documentEventTime: Double { CACurrentMediaTime() }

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
        let input: DocumentWindowInput
        switch event.type {
        case .scrollWheel:
            let phase: DocumentWindowInput.Phase = event.phase.contains(.began) ? .began : event.phase.contains(.ended) ? .ended
                : event.phase.contains(.cancelled) ? .cancelled : event.phase.isEmpty ? .none : .changed
            input = .scroll(dx: Double(event.scrollingDeltaX), dy: Double(event.scrollingDeltaY), phase: phase,
                            precise: event.hasPreciseScrollingDeltas, momentum: !event.momentumPhase.isEmpty)
        case .leftMouseDown: input = .primary(control: event.modifierFlags.contains(.control))
        default: input = .context
        }
        reportWindowInput(input, over: windowInputIsOver(event, in: window))
    }

    private func windowInputIsOver(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard bounds.contains(convert(event.locationInWindow, from: nil)), let content = window.contentView,
              let hit = content.hitTest(content.convert(event.locationInWindow, from: nil)) else { return false }
        return hit.isDescendant(of: self)
    }
}
