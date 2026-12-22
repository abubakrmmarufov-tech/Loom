import AppKit

extension LoomTextKitEditor: NSDraggingSource {
    public func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        switch context {
        case .withinApplication: return isEditable ? [.copy, .move] : .copy
        default: return isEditable ? [.copy, .delete] : .copy
        }
    }

    public func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        finishTextDrag(operation: operation)
    }

    func finishTextDrag(operation: NSDragOperation) {
        defer { draggedRange = nil }
        guard operation.contains(.move) || operation.contains(.delete), let range = draggedRange, NSMaxRange(range) <= textStorage.length else { return }
        _ = edit(.other, replacing: range, with: NSAttributedString(), checks: true)
    }
}

extension LoomTextKitEditor {
    public var draggedTypes: [NSPasteboard.PasteboardType] {
        isEditable ? [.rtf, .string] : []
    }

    func pointInSelection(_ point: CGPoint) -> Bool {
        guard selection.length > 0 else { return false }
        layoutManager.ensureLayout(for: textContainer)
        return selectionRects().contains { $0.contains(point) }
    }

    func beginTextDrag(range: NSRange, event: NSEvent) {
        guard let view else { return }
        draggedRange = range
        let text = exportedText(in: range)
        let frame = accessibilityRect(for: range)
        let item = NSDraggingItem(pasteboardWriter: text)
        let image = NSImage(size: frame.size, flipped: true) { bounds in
            text.draw(in: bounds)
            return true
        }
        item.setDraggingFrame(frame, contents: image)
        view.beginDraggingSession(with: [item], event: event, source: self)
    }

    public func dragOperation(_ info: NSDraggingInfo, at point: NSPoint) -> NSDragOperation? {
        dropOperation(pasteboard: info.draggingPasteboard, at: point, fromSelf: (info.draggingSource as AnyObject?) === self,
                      allowed: info.draggingSourceOperationMask)
    }

    public func performDrop(_ info: NSDraggingInfo, at point: NSPoint) -> Bool? {
        performDrop(pasteboard: info.draggingPasteboard, at: point, fromSelf: (info.draggingSource as AnyObject?) === self,
                    allowed: info.draggingSourceOperationMask)
    }

    public func endDrag() {
        guard dropCaretIndex != nil else { return }
        dropCaretIndex = nil
        refreshSelection()
    }

    public func dropOperation(pasteboard: NSPasteboard, at point: NSPoint, fromSelf: Bool, allowed: NSDragOperation) -> NSDragOperation? {
        guard isEditable, pasteboard.availableType(from: [.rtf, .string]) != nil else { return nil }
        let index = self.index(at: point)
        if fromSelf, let dragged = draggedRange, index > dragged.location, index < NSMaxRange(dragged) {
            endDrag()
            return []
        }
        if dropCaretIndex != index {
            dropCaretIndex = index
            refreshSelection()
        }
        if fromSelf, allowed.contains(.move) { return .move }
        if allowed.contains(.copy) { return .copy }
        return allowed.contains(.generic) ? .generic : []
    }

    public func performDrop(pasteboard: NSPasteboard, at point: NSPoint, fromSelf: Bool, allowed: NSDragOperation) -> Bool? {
        guard let operation = dropOperation(pasteboard: pasteboard, at: point, fromSelf: fromSelf, allowed: allowed) else { return nil }
        endDrag()
        guard !operation.isEmpty else { return false }
        unmark()
        var index = self.index(at: point)
        let inserted: NSAttributedString
        let succeeded: Bool
        if operation == .move, let dragged = draggedRange, NSMaxRange(dragged) <= textStorage.length {
            inserted = textStorage.attributedSubstring(from: dragged)
            draggedRange = nil
            succeeded = editAsOneStep {
                guard edit(.other, replacing: dragged, with: NSAttributedString(), checks: true) else { return false }
                if index >= NSMaxRange(dragged) { index -= dragged.length }
                if edit(.other, replacing: NSRange(location: index, length: 0), with: inserted, checks: true) { return true }
                _ = edit(.other, replacing: NSRange(location: dragged.location, length: 0), with: inserted, checks: false)
                setSelection(dragged, user: false)
                return false
            }
        } else {
            guard let text = readText(from: pasteboard, rich: allowsRichPaste) else { return false }
            inserted = text
            succeeded = edit(.other, replacing: NSRange(location: index, length: 0), with: text, checks: true)
        }
        guard succeeded else { return false }
        setSelection(NSRange(location: index, length: inserted.length), user: true)
        if let view, view.window?.firstResponder !== view { view.window?.makeFirstResponder(view) }
        return true
    }
}
