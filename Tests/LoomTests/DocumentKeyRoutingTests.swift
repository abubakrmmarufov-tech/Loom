import LoomCore
import XCTest

final class DocumentKeyRoutingTests: XCTestCase {
    func testDesktopNamesUseTheDocumentVocabulary() {
        let keys = ["enter": "return", "backspace": "delete", "delete": "forwardDelete", "pageup": "pageUp", "pagedown": "pageDown"]
        for (key, name) in keys { XCTAssertEqual(LoomDocumentKey(rawValue: key)?.name, name) }
        for key in ["left", "right", "up", "down", "home", "end", "escape", "space"] {
            XCTAssertEqual(LoomDocumentKey(rawValue: key)?.name, key)
        }
        XCTAssertNil(LoomDocumentKey(rawValue: "tab"))
        XCTAssertNil(LoomDocumentKey(rawValue: "x"))
    }

    func testModifierOrderIsStableForSimultaneousKeys() {
        for mask in 0..<16 {
            let value = LoomDocumentKey.modifiers(shift: mask & 1 != 0, command: mask & 8 != 0,
                                                  option: mask & 4 != 0, control: mask & 2 != 0)
            let ordered = [(1, "shift"), (8, "cmd"), (4, "option"), (2, "ctrl")]
            XCTAssertEqual(value, .list(ordered.filter { mask & $0.0 != 0 }.map { .string($0.1) }))
        }
    }

    func testShortcutsLeaveOrdinaryAndComposingTextWithTheField() {
        XCTAssertEqual(LoomDocumentKey.shortcut(tab: true, command: false, control: false, characters: nil), "tab")
        XCTAssertEqual(LoomDocumentKey.shortcut(tab: false, command: true, control: false, characters: "A"), "a")
        XCTAssertEqual(LoomDocumentKey.shortcut(tab: false, command: false, control: true, characters: "5"), "5")
        XCTAssertNil(LoomDocumentKey.shortcut(tab: false, command: false, control: false, characters: "a"))
        for text: String? in [nil, "", "ab", "ש", "é", "😀", "-", " "] {
            XCTAssertNil(LoomDocumentKey.shortcut(tab: false, command: true, control: false, characters: text))
        }
    }

    func testOnlyFocusedControlsWithTheirOwnArrowActionTakeIt() {
        for name in ["space", "return", "escape"] {
            XCTAssertFalse(LoomDocumentKey.focusTakes(name, kind: nil, vertical: false))
            XCTAssertTrue(LoomDocumentKey.focusTakes(name, kind: .toggle, vertical: false))
        }
        for name in ["left", "right"] {
            XCTAssertTrue(LoomDocumentKey.focusTakes(name, kind: .stepSlider, vertical: false))
            XCTAssertTrue(LoomDocumentKey.focusTakes(name, kind: .slider, vertical: false))
            XCTAssertFalse(LoomDocumentKey.focusTakes(name, kind: .button, vertical: false))
        }
        for name in ["up", "down"] {
            XCTAssertFalse(LoomDocumentKey.focusTakes(name, kind: .stepSlider, vertical: true))
            XCTAssertFalse(LoomDocumentKey.focusTakes(name, kind: .slider, vertical: false))
            XCTAssertTrue(LoomDocumentKey.focusTakes(name, kind: .slider, vertical: true))
        }
    }
}
