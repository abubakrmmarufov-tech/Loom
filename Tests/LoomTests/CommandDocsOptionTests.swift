#if canImport(AppKit)
import Foundation
import XCTest

final class CommandDocsOptionTests: XCTestCase {
    func testOptionsBeforeTheTopicDoNotHideIt() throws {
        let executable = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("loomc")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: executable.path), "loomc is not built beside the test bundle")
        let folder = FileManager.default.temporaryDirectory.path
        func docs(_ arguments: [String]) throws -> String {
            let process = Process()
            let output = Pipe()
            process.executableURL = executable
            process.arguments = ["docs"] + arguments
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
        }
        let topic = try docs(["Toggle", "--repo", folder])
        XCTAssertTrue(topic.contains("### Toggle"), topic)
        XCTAssertEqual(try docs(["--repo", folder, "Toggle"]), topic)
        XCTAssertEqual(try docs(["--out", folder, "Toggle", "--repo", folder]), topic)
        XCTAssertTrue(try docs(["--repo", folder]).hasPrefix("topics: "))
    }
}
#endif
