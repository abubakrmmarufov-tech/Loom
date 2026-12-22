import XCTest
@testable import LoomDesktop

final class OptionsTests: XCTestCase {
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
}
