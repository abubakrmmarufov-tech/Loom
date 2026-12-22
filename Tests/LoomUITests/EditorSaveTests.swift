import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomUI
@testable import LoomTools

final class EditorSaveTests: XCTestCase {
    override func setUp() {
        super.setUp()
        LoomCompilation.useInProcessCompiler()
    }

    func testSaveReportsAnOverrideTheScreenWouldRefuse() throws {
        let (editor, written) = try makeEditor(#"""
        import host
        VStack { Text("Artist").onTap { host.search("") } }
        """#)
        editor.save()
        XCTAssertTrue(editor.statusText.hasPrefix("not applied: "), editor.statusText)
        XCTAssertTrue(editor.statusText.contains("host.search needs app access"), editor.statusText)
        XCTAssertFalse(FileManager.default.fileExists(atPath: written.path))
    }

    func testSaveReportsAnOverrideThatCannotBeWritten() throws {
        let (editor, written) = try makeEditor(#"Text("Artist")"#)
        LoomScreenResolver.lockedScreen = { _ in true }
        defer { LoomScreenResolver.lockedScreen = nil }
        editor.save()
        XCTAssertEqual(editor.statusText, "not applied: player is a locked screen and can't be changed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: written.path))
    }

    private func makeEditor(_ source: String) throws -> (LoomEditorView, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("loom-save-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let bundled = root.appendingPathComponent("player.loom")
        try source.write(to: bundled, atomically: true, encoding: .utf8)
        let overrides = root.appendingPathComponent("overrides")
        var resolver = LoomScreenResolver(directory: overrides, prelude: nil)
        resolver.libraries = OverrideAccessTests.libraries()
        var context = LoomUIContext(theme: .light, localize: { $0 })
        context.libraries = resolver.libraries
        var config = try XCTUnwrap(LoomEditorConfiguration.bundledScreen(id: "player", bundledURL: bundled, resolver: resolver, context: context, completion: LoomCompletionData()))
        let suite = "EditorSaveTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        config.layoutStore = LoomEditorLayoutStore(defaults: defaults)
        return (LoomEditorView(config), overrides.appendingPathComponent("player.loom"))
    }
}
