import AppKit
import LoomCompiler
import LoomCore
@testable import LoomTools
@testable import LoomUI
import XCTest

final class DemoReplaySubmitTests: XCTestCase {
    func testReturnInATextFieldIsReplayedAndExported() throws {
        let source = """
        state draft = ""
        state sent: [string] = []
        VStack {
            TextField("Message", text: $draft).id("composer").onTap { sent = sent + [draft]; draft = "" }
        }
        """
        _ = NSApplication.shared
        let view = LoomView(document: try LoomCompiler.compile(source), frame: NSRect(x: 0, y: 0, width: 400, height: 220))
        view.updateNow()
        let field = try XCTUnwrap(view.textField(for: try XCTUnwrap(view.element(id: "composer"))))
        let replay = DemoReplay()
        replay.start(view)
        view.runtime.set("draft", .string("Hello"))
        replay.append(.set("draft", .string("Hello")))
        view.updateNow()
        XCTAssertTrue(view.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
        replay.stop()

        XCTAssertEqual(replay.steps.map(\.code), [#"set(draft: "Hello")"#, #"tap("composer")"#])
        try replay.play(view)
        XCTAssertEqual(view.runtime.value(of: "sent"), .list([.string("Hello")]))

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("loom-submit-replay-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try source.write(to: folder.appendingPathComponent("submit.loom"), atomically: true, encoding: .utf8)
        let test = folder.appendingPathComponent("submit.test.loom")
        try XCTUnwrap(replay.test).write(to: test, atomically: true, encoding: .utf8)
        let report = try LoomDeveloperTools().test(test)
        XCTAssertEqual(report.passed, 1, report.tests.compactMap(\.error).joined(separator: "\n"))
    }
}
