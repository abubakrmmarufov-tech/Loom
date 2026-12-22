import AppKit
import LoomCore

@MainActor
final class LoomAllowFilter {
    var pattern = ""
    private var pending: (text: NSString, range: NSRange)?
    private var restoring = false

    func willChange(_ textView: NSTextView, _ affectedCharRange: NSRange, _ replacementString: String?) {
        guard !restoring, replacementString != nil, !pattern.isEmpty else { return }
        if let before = pending, textView.hasMarkedText()
            || before.range.length > 0 && affectedCharRange == NSRange(location: before.range.location, length: 0) { return }
        var current = textView.string
        current.makeContiguousUTF8()
        let text = current as NSString
        if textView.hasMarkedText() {
            let marked = textView.markedRange()
            pending = (text.replacingCharacters(in: marked, with: "") as NSString, NSRange(location: marked.location, length: 0))
        } else {
            pending = (text, affectedCharRange)
        }
    }

    func didChange(_ notification: Notification) -> Bool {
        guard !restoring else { return false }
        guard let before = pending, let editor = notification.object as? NSTextView else { return true }
        guard !editor.hasMarkedText() else { return false }
        pending = nil
        let after = editor.string as NSString
        let length = after.length - before.text.length + before.range.length
        guard length > 0 else { return true }
        let inserted = NSRange(location: before.range.location, length: length)
        guard !LoomTextFilter.allows(pattern, after.substring(with: inserted)) else { return true }
        restoring = true
        defer { restoring = false }
        editor.insertText(before.text.substring(with: before.range), replacementRange: inserted)
        editor.setSelectedRange(before.range)
        return false
    }

    func finishComposition(_ editor: NSText) -> Bool {
        guard let editor = editor as? NSTextView else { return false }
        if editor.hasMarkedText() {
            willChange(editor, editor.markedRange(), "")
            guard pending != nil else { return false }
            editor.unmarkText()
            editor.inputContext?.discardMarkedText()
        }
        return pending != nil && didChange(Notification(name: NSText.didChangeNotification, object: editor))
    }
}

final class LoomTextInputField: NSTextField, NSTextViewDelegate {
    let filter = LoomAllowFilter()

    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        filter.willChange(textView, affectedCharRange, replacementString)
        return true
    }

    override func textDidChange(_ notification: Notification) {
        if filter.didChange(notification) { super.textDidChange(notification) }
    }

    override func textShouldEndEditing(_ textObject: NSText) -> Bool {
        if filter.finishComposition(textObject) {
            super.textDidChange(Notification(name: NSText.didChangeNotification, object: textObject))
        }
        return super.textShouldEndEditing(textObject)
    }
}

final class LoomSecureTextInputField: NSSecureTextField, NSTextViewDelegate {
    let filter = LoomAllowFilter()

    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        filter.willChange(textView, affectedCharRange, replacementString)
        return true
    }

    override func textDidChange(_ notification: Notification) {
        if filter.didChange(notification) { super.textDidChange(notification) }
    }

    override func textShouldEndEditing(_ textObject: NSText) -> Bool {
        if filter.finishComposition(textObject) {
            super.textDidChange(Notification(name: NSText.didChangeNotification, object: textObject))
        }
        return super.textShouldEndEditing(textObject)
    }
}
