@testable import LoomUI
import XCTest

final class TextServicePolicyTests: XCTestCase {
    private let rich = "public.rtf"
    private let plain = "public.utf8-plain-text"

    private func makePolicy(enabled: Bool = true, editable: Bool = true, selection: Bool = true) -> LoomTextServicePolicy {
        LoomTextServicePolicy(isEnabled: enabled, isEditable: editable, hasSelection: selection)
    }

    func testEachDirectionNeedsItsOwnEditorState() {
        let cases: [(enabled: Bool, editable: Bool, selection: Bool, sends: Bool, returns: Bool, both: Bool)] = [
            (true, true, true, true, true, true),
            (true, true, false, false, true, false),
            (true, false, true, true, false, false),
            (true, false, false, false, false, false),
            (false, true, true, false, false, false),
            (false, true, false, false, false, false),
            (false, false, true, false, false, false),
            (false, false, false, false, false, false)
        ]
        for item in cases {
            let policy = makePolicy(enabled: item.enabled, editable: item.editable, selection: item.selection)
            for type in [rich, plain] {
                XCTAssertEqual(policy.accepts(sendType: type, returnType: nil), item.sends, "\(item)")
                XCTAssertEqual(policy.accepts(sendType: nil, returnType: type), item.returns, "\(item)")
                XCTAssertEqual(policy.accepts(sendType: type, returnType: type), item.both, "\(item)")
            }
            XCTAssertEqual(policy.formats(toSend: [rich, plain]).isEmpty, !item.sends, "\(item)")
            XCTAssertEqual(policy.canReturn, item.returns, "\(item)")
        }
    }

    func testARequestNeedsATypeAndEveryTypeItNamesMustBeSupported() {
        let policy = makePolicy()
        XCTAssertFalse(policy.accepts(sendType: nil, returnType: nil))
        XCTAssertTrue(policy.accepts(sendType: rich, returnType: plain))
        XCTAssertTrue(policy.accepts(sendType: plain, returnType: rich))
        for type in ["public.tiff", "public.html", "NSStringPboardType", "PUBLIC.RTF", ""] {
            XCTAssertFalse(policy.accepts(sendType: type, returnType: nil), type)
            XCTAssertFalse(policy.accepts(sendType: nil, returnType: type), type)
            XCTAssertFalse(policy.accepts(sendType: type, returnType: plain), type)
            XCTAssertFalse(policy.accepts(sendType: plain, returnType: type), type)
        }
    }

    func testRichTextIsSentBeforePlainTextInAnyRequestOrder() {
        let policy = makePolicy()
        XCTAssertEqual(LoomTextServiceFormat.allCases.map(\.rawValue), [rich, plain])
        XCTAssertEqual(policy.formats(toSend: [rich, plain]), [.richText, .plainText])
        XCTAssertEqual(policy.formats(toSend: [plain, "public.tiff", rich, plain]), [.richText, .plainText])
    }

    func testOnlyRequestedFormatsAreSent() {
        let policy = makePolicy(editable: false)
        XCTAssertEqual(policy.formats(toSend: [plain]), [.plainText])
        XCTAssertEqual(policy.formats(toSend: [rich]), [.richText])
        XCTAssertEqual(policy.formats(toSend: ["public.tiff"]), [])
        XCTAssertEqual(policy.formats(toSend: []), [])
    }
}
