@testable import LoomDesktop
import CLoomHost
import LoomCompiler
import XCTest

final class DoubleClickTests: XCTestCase {
    private static var screen: Screen?
    private static var copied: [String] = []

    private static func selectBothHalves(of offsets: [Int]) {
        guard let screen else { return }
        var session: UInt32?
        screen.onFieldSync = { field, _ in session = field?.session }
        screen.down(CGPoint(x: 100, y: 50), button: 0, clicks: 1, modifiers: 0)
        screen.up(CGPoint(x: 100, y: 50), button: 0, clicks: 1, modifiers: 0)
        guard let session else { return }
        for offset in offsets {
            guard let start = screen.caret(session, offset..<offset), let end = screen.caret(session, offset + 1..<offset + 1) else { return }
            for part in [0.25, 0.75] {
                let point = CGPoint(x: start.minX + (end.minX - start.minX) * part, y: start.midY)
                screen.down(point, button: 0, clicks: 2, modifiers: 0)
                screen.up(point, button: 0, clicks: 2, modifiers: 0)
                screen.key("c", modifiers: 16)
            }
        }
    }

    func testBothHalvesOfALetterSelectItsWord() throws {
        let document = try LoomCompiler.compile("""
        state note = "one two, three"
        VStack { TextField("Note", text: $note).fillWidth() }
        """)
        let size = CGSize(width: 300, height: 100), copy = Screen.copy
        let image = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        DoubleClickTests.screen = try Screen(document: document, title: "", size: size, state: [:])
        DoubleClickTests.copied = []
        Screen.copy = { DoubleClickTests.copied.append($0); return true }
        defer {
            Screen.copy = copy
            DoubleClickTests.screen = nil
            try? FileManager.default.removeItem(at: image)
        }
        let captured = loom_host_capture(image.path, Float(size.width), Float(size.height), 1, { width, height, scale, time in
            DoubleClickTests.screen?.frame(CGSize(width: Double(width), height: Double(height)), scale: Double(scale), time: time)
        }, { _, _, _, _, _, _ in }, { _, _, _, _, _ in }, { _, _, _ in }, { _ in
            DoubleClickTests.selectBothHalves(of: [0, 2, 3, 4, 6, 9])
            return false
        })
        XCTAssertTrue(captured)
        XCTAssertEqual(DoubleClickTests.copied, ["one", "one", "one", "one", " ", " ", "two", "two", "two", "two", "three", "three"])
    }
}
