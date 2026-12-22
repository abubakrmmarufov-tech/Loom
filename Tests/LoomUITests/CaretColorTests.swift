import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@_spi(LoomTools) @testable import LoomUI

final class CaretColorTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() {
        windows.forEach { $0.close() }
        windows = []
        super.tearDown()
    }

    private func field(_ view: LoomView, _ placeholder: String) throws -> NSTextField {
        try XCTUnwrap(view.subviews.compactMap { $0 as? NSTextField }.first { $0.placeholderAttributedString?.string == placeholder })
    }

    func testCaretColorPaintsTheEditedFieldCursorAndFollowsTheTheme() throws {
        let doc = try LoomCompiler.compile("""
        state name = ""
        state code = ""
        VStack(spacing: 0) {
            TextField("Coloured", text: $code).caretColor(.red).fillWidth().id("coloured")
            TextField("Plain", text: $name).fillWidth().id("plain")
        }
        """)
        let view = LoomView(document: try Document(data: doc.encoded()), frame: NSRect(x: 0, y: 0, width: 320, height: 200))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        view.updateNow()
        XCTAssertEqual(view.element(id: "coloured")?.style.caretColor, ColorRef.token("red"))
        XCTAssertNil(view.element(id: "plain")?.style.caretColor)

        let coloured = try field(view, "Coloured")
        XCTAssertTrue(window.makeFirstResponder(coloured))
        let editor = try XCTUnwrap(coloured.currentEditor() as? NSTextView)
        XCTAssertEqual(editor.insertionPointColor.cgColor, view.theme.colorOrNil(.token("red")))

        let plain = try field(view, "Plain")
        XCTAssertTrue(window.makeFirstResponder(plain))
        let plainEditor = try XCTUnwrap(plain.currentEditor() as? NSTextView)
        XCTAssertNotEqual(plainEditor.insertionPointColor.cgColor, view.theme.colorOrNil(.token("red")))
    }

    func testThemeChangeRecoloursTheCursorOfTheFieldBeingEdited() throws {
        let doc = try LoomCompiler.compile("""
        state code = ""
        TextField("Code", text: $code).caretColor(.text).fillWidth()
        """)
        let view = LoomView(document: try Document(data: doc.encoded()), theme: .light, frame: NSRect(x: 0, y: 0, width: 320, height: 200))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        view.updateNow()

        let code = try field(view, "Code")
        XCTAssertTrue(window.makeFirstResponder(code))
        let editor = try XCTUnwrap(code.currentEditor() as? NSTextView)
        XCTAssertEqual(editor.insertionPointColor.cgColor, LoomTheme.light.colorOrNil(.token("text")))

        view.theme = .dark
        XCTAssertEqual(editor.insertionPointColor.cgColor, LoomTheme.dark.colorOrNil(.token("text")))
    }
}
