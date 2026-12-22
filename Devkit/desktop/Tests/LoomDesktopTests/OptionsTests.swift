import Foundation
import XCTest
@testable import LoomDesktop

final class OptionsTests: XCTestCase {
    func testDarkMockDoesNotOverrideAnExplicitThemeName() throws {
        XCTAssertEqual(try Options(["screen.loom"]).resolvedTheme(mockTheme: "dark"), "Night")
        XCTAssertEqual(try Options(["screen.loom"]).resolvedTheme(mockTheme: nil), "Day")
        XCTAssertEqual(try Options(["screen.loom", "--theme", "Day"]).resolvedTheme(mockTheme: "dark"), "Day")
        XCTAssertEqual(try Options(["screen.loom", "--theme", "themes.json:Custom"]).resolvedTheme(mockTheme: "dark"), "Custom")
        XCTAssertEqual(try Options(["screen.loom", "--theme", "themes.json"]).resolvedTheme(mockTheme: "dark"), "Night")
    }

    func testThemeOptionUsedAsInputTextKeepsTheFixtureTheme() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let screen = folder.appendingPathComponent("fixture.loom").path
        try Data(#"{"fixture":{"theme":"Night"}}"#.utf8).write(to: folder.appendingPathComponent("desktop.json"))

        for option in ["--type", "--commit", "--preedit"] {
            let options = try Options([screen, option, "--theme"])
            XCTAssertEqual(options.resolvedTheme(mockTheme: nil), "Night", option)
        }
        XCTAssertEqual(try Options([screen, "--type", "--theme", "--theme", "Day"]).resolvedTheme(mockTheme: nil), "Day")
        XCTAssertEqual(try Options([screen, "--theme", "themes.json"]).resolvedTheme(mockTheme: nil), "Day")
    }

    func testCustomMockDoesNotInheritFixtureScenario() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let screen = folder.appendingPathComponent("fixture.loom").path
        let customMock = folder.appendingPathComponent("custom.json").path
        try Data(#"{"fixture":{"mock":"bundled.json","scenario":"user"}}"#.utf8)
            .write(to: folder.appendingPathComponent("desktop.json"))
        try Data("{}".utf8).write(to: folder.appendingPathComponent("fixture.mock.json"))

        let defaults = try Options([screen])
        XCTAssertEqual(defaults.mock?.lastPathComponent, "bundled.json")
        XCTAssertEqual(defaults.scenario, "user")

        let adjacent = try Options([screen, "--scenario", "member"])
        XCTAssertEqual(adjacent.mock?.lastPathComponent, "fixture.mock.json")
        XCTAssertEqual(adjacent.scenario, "member")

        let custom = try Options([screen, "--mock", customMock])
        XCTAssertEqual(custom.mock?.lastPathComponent, "custom.json")
        XCTAssertNil(custom.scenario)

        let customScenario = try Options([screen, "--mock", customMock, "--scenario", "preview"])
        XCTAssertEqual(customScenario.mock?.lastPathComponent, "custom.json")
        XCTAssertEqual(customScenario.scenario, "preview")
    }

    func testPreeditKeepsAtSignsInMarkedText() throws {
        let cases: [(argument: String, text: String, start: UInt32, end: UInt32)] = [
            ("@", "@", .max, .max),
            ("name@example.com", "name@example.com", .max, .max),
            ("name@1,missing,2", "name@1,missing,2", .max, .max),
            ("name@example.com@5,8", "name@example.com", 5, 8),
            ("@0,0", "", 0, 0),
        ]
        for sample in cases {
            let options = try Options(["demo.loom", "--preedit", sample.argument])
            guard case let .preedit(text, start, end)? = options.steps.first else {
                XCTFail("Missing preedit step for \(sample.argument)")
                continue
            }
            XCTAssertEqual(text, sample.text, sample.argument)
            XCTAssertEqual(start, sample.start, sample.argument)
            XCTAssertEqual(end, sample.end, sample.argument)
        }
    }

    func testBenchFrameCountDefaultsOnlyWhenOmitted() throws {
        let args = ["demo.loom", "--bench", "chat-fling-live", "--json", "out.json"]
        XCTAssertEqual(try Options(args).frames, 240)
        XCTAssertEqual(try Options(args + ["--frames", "3"]).frames, 3)
        for value in ["", "typo", "1.5", "0", "-1", String(Int.max) + "0"] {
            XCTAssertThrowsError(try Options(args + ["--frames", value]), value)
        }
    }
}
