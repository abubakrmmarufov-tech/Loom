@testable import LoomDesktop
import XCTest

final class StringsTests: XCTestCase {
    func testLocalizedStringsWithWindowsLineEndings() throws {
        let lines = [#""First" = "One\nTwo";"#, #""Last" = "東京";"#]
        let expected = ["First": "One\nTwo", "Last": "東京"]
        for ending in ["\n", "\r\n"] {
            let text = lines.joined(separator: ending)
            XCTAssertEqual(try Environment.parse(text), expected)
            XCTAssertEqual(try Environment.parse(text + ending), expected)
        }
        XCTAssertThrowsError(try Environment.parse(lines.joined(separator: "\r\n\"invalid\"\r\n")))
    }

    func testEscapedBackslashesDoNotBecomeNewlines() throws {
        let lines = [
            #""Directory" = "C:\\new";"#,
            #""\\name" = "say \"hello\"\nagain";"#,
            #""Unknown" = "\q";"#,
            #""Ending" = "C:\\";"#,
            #""Single" = "C:\";"#,
            #""Unicode" = "\\n東京";"#,
        ]
        let expected = [
            "Directory": #"C:\new"#,
            #"\name"#: "say \"hello\"\nagain",
            "Unknown": #"\q"#,
            "Ending": "C:\\",
            "Single": "C:\\",
            "Unicode": #"\n東京"#,
        ]
        for ending in ["\n", "\r\n"] {
            let text = lines.joined(separator: ending)
            XCTAssertEqual(try Environment.parse(text), expected)
            XCTAssertEqual(try Environment.parse(text + ending), expected)
        }
    }
}
