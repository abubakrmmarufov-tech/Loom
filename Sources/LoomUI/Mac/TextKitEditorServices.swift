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
        unmark()
        guard textServices.canReturn else { return false }
        return edit(.other, replacing: selection, with: text, checks: true)
    }
}
