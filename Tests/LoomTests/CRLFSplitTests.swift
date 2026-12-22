import XCTest
import LoomCompiler
import LoomCore

final class CRLFSplitTests: XCTestCase {
    private func split(_ text: String, _ delimiter: String = "\r\n") throws -> Value? {
        let source = #"""
        state output = []
        on run(body, delimiter) { output = split(body, delimiter) }
        Text("x")
        """#
        let runtime = LoomRuntime(document: try LoomCompiler.compile(source), trust: .app)
        XCTAssertTrue(runtime.handle("run", [.string(text), .string(delimiter)]))
        return runtime.value(of: "output")
    }

    func testCRLFSeparatorsPreserveEmptyFieldsAndBareLineEndings() throws {
        XCTAssertEqual(try split(""), [""])
        XCTAssertEqual(try split("\r\n"), ["", ""])
        XCTAssertEqual(try split("\r\n\r\n"), ["", "", ""])
        XCTAssertEqual(try split("\r\na\nb\r\r\nc\r\n"), ["", "a\nb\r", "c", ""])
        XCTAssertEqual(try split("a\nb\rc"), ["a\nb\rc"])
        XCTAssertEqual(try split("a\r\nb\n", "\n"), ["a\r", "b", ""])
        XCTAssertEqual(try split("a, b, ", ", "), ["a", "b", ""])
    }

    func testCRLFSplitKeepsExactUTF8() throws {
        let result = try split("cafe\u{301}\r\nCafé\r\n昭和 🗺️\r\n")
        let expected = ["cafe\u{301}", "Café", "昭和 🗺️", ""].map { Data($0.utf8) }
        XCTAssertEqual(result?.asList?.compactMap { $0.asString.map { Data($0.utf8) } }, expected)
    }

    func testSingleByteSeparatorCountsEmptyFieldsTowardsTheLimit() throws {
        let admitted = String(repeating: " ", count: VM.collectionLimit - 1)
        XCTAssertEqual(try split(admitted, " ")?.asList?.count, VM.collectionLimit)
        XCTAssertEqual(try split(admitted + " ", " "), .null)
    }

    func testCRLFSplitKeepsStringAndCollectionLimits() throws {
        let admitted = String(repeating: "\r\n", count: VM.collectionLimit - 1)
        XCTAssertEqual(try split(admitted)?.asList?.count, VM.collectionLimit)
        XCTAssertEqual(try split(admitted + "\r\n"), .null)
        XCTAssertEqual(try split(String(repeating: "n", count: VM.stringLimit + 1)), .null)
        XCTAssertEqual(try split("a\r\nb", ""), .null)
    }
}
