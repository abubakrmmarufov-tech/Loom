#if canImport(AppKit)
import Foundation
import LoomCore
import LoomTools
import XCTest

final class CommandCheckLocalizationTests: XCTestCase {
    func testCheckValidatesLocalizationWhenAHostCatalogIsAvailable() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("loom-check-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }

        let previous = LoomHostProfile.current
        defer { LoomHostProfile.current = previous }
        LoomHostProfile.current = previous.with(tooling: LoomHostTooling(stringsPath: "Localizable.strings"))

        let screen = folder.appendingPathComponent("fixture.loom")
        try #"Text(l10n("Fixture.Title"))"#.write(to: screen, atomically: true, encoding: .utf8)
        try #"{"width": 320, "height": 240}"#.write(
            to: folder.appendingPathComponent("fixture.mock.json"), atomically: true, encoding: .utf8
        )

        let command = LoomDeveloperCommand(currentDirectory: folder)
        let arguments = ["check", "fixture.loom", "--repo", folder.path]
        XCTAssertTrue(command.run(arguments).ok)

        let strings = folder.appendingPathComponent("Localizable.strings")
        try #""Fixture.Other" = "Other";"#.write(to: strings, atomically: true, encoding: .utf8)
        let missing = command.run(arguments)
        XCTAssertFalse(missing.ok)
        XCTAssertTrue(missing.message.contains("fixture.loom:1 unknown localization key Fixture.Title"))

        try #""Fixture.Title" = "Title";"#.write(to: strings, atomically: true, encoding: .utf8)
        XCTAssertTrue(command.run(arguments).ok)

        try #"export component FixtureTitle() { Text(l10n("Fixture.Module")) }"#.write(
            to: folder.appendingPathComponent("lib.loom"), atomically: true, encoding: .utf8
        )
        let module = command.run(["check", "lib.loom", "--repo", folder.path])
        XCTAssertFalse(module.ok)
        XCTAssertTrue(module.message.contains("lib.loom:1 unknown localization key Fixture.Module"))
    }
}
#endif
