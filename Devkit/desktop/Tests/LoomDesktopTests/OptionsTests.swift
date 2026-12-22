import Foundation
import XCTest
@testable import LoomDesktop

final class OptionsTests: XCTestCase {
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
