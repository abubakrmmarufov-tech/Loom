import Foundation

extension LoomTextKitEditor {
    var textServices: LoomTextServicePolicy {
        LoomTextServicePolicy(isEnabled: acceptsTextServices, isEditable: isEditable, hasSelection: selection.length > 0)
    }

    func serviceSelection(for types: [String]) -> (text: NSAttributedString, formats: [LoomTextServiceFormat])? {
        let formats = textServices.formats(toSend: types)
        return formats.isEmpty ? nil : (exportedText(in: selection), formats)
    }

    func replaceSelection(withServiceReply text: NSAttributedString) -> Bool {
        guard textServices.canReturn else { return false }
        guard commitMarkedText(forDeletion: false) else { return false }
        guard textServices.canReturn else { return false }
        return edit(.other, replacing: selection, with: text, checks: true)
    }

    public func endDrag() {
        guard dropCaretIndex != nil else { return }
        dropCaretIndex = nil
        refreshSelection()
    }

    func dropAction(at index: Int, offer: LoomTextDropOffer, fromSelf: Bool) -> LoomTextDropAction {
        if fromSelf, LoomTextDrop.isInside(index, dragged: draggedRange) {
            endDrag()
            return .none
        }
        if dropCaretIndex != index {
            dropCaretIndex = index
            refreshSelection()
        }
        return LoomTextDrop.action(offer: offer, fromSelf: fromSelf)
    }

    func insertDrop(at target: Int, action: LoomTextDropAction, in textStorage: NSAttributedString, read: () -> NSAttributedString?) -> Bool {
        var index = target
        let inserted: NSAttributedString
        let succeeded: Bool
        if let dragged = LoomTextDrop.movable(draggedRange, action: action, length: textStorage.length) {
            inserted = textStorage.attributedSubstring(from: dragged)
            draggedRange = nil
            succeeded = editAsOneStep {
                guard edit(.other, replacing: dragged, with: NSAttributedString(), checks: true) else { return false }
                index = LoomTextDrop.index(index, afterRemoving: dragged)
                if edit(.other, replacing: NSRange(location: index, length: 0), with: inserted, checks: true) { return true }
                _ = edit(.other, replacing: NSRange(location: dragged.location, length: 0), with: inserted, checks: false)
                setSelection(dragged, user: false)
                return false
            }
        } else {
            guard let text = read() else { return false }
            inserted = text
            succeeded = edit(.other, replacing: NSRange(location: index, length: 0), with: text, checks: true)
        }
        guard succeeded else { return false }
        setSelection(NSRange(location: index, length: inserted.length), user: true)
        return true
    }
}
