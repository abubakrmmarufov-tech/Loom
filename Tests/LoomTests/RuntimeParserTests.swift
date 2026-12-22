import Foundation
import XCTest
@testable import LoomCompiler
@testable import LoomCore

final class RuntimeParserTests: XCTestCase {
    func testMetadataJSONChecksDuplicateKeysSeparatorsAndNumberKinds() {
        func decode(_ text: String, unique: Bool = false, strict: Bool = false) -> Value? {
            LoomJSON.decodeUTF8(Data(text.utf8), maxBytes: 4096, maxNodes: 64, uniqueKeys: unique, strict: strict)
        }
        for text in [#"{"a":1,"a":2}"#, #"{"a":1,"\u0061":2}"#, #"{"x":{"b":[],"b":null}}"#, #"[{"k":1,"k":1}]"#] {
            XCTAssertNil(decode(text, unique: true), text)
        }
        XCTAssertEqual(decode(#"{"a":1,"a":2}"#, unique: false), .record(LoomRecord(["a": .int(1)])))
        XCTAssertNotNil(decode(#"{"a":{"a":1},"b":[{"a":1},{"a":2}]}"#, unique: true))
        for text in [#"[1, ]"#, #"{"a":[],}"#, #"[{"a":1,"\u0061":2}]"#] {
            XCTAssertNil(decode(text, strict: true))
            XCTAssertNotNil(LoomJSON.parse(text))
        }
        XCTAssertEqual(decode("[{},[],1,1.0,1e0,-0.0]", strict: true), .list([.record([:]), .list([]), .int(1), .double(1), .double(1), .double(0)]))
    }

    func testJSONKeepsExactIntegersAndDecodesUnicode() {
        let json = #"{"n":9223372036854775807.0,"values":[-9.223372036854775808e18,1e-9,1.0002e4],"value":"A\u0000\uD83D\uDE42\\\t"}"#
        let expected = Value.record([
            "n": .int(Int.max),
            "values": .list([.int(Int.min), .double(1e-9), .int(10002)]),
            "value": .string("A\0🙂\\\t")
        ])
        XCTAssertEqual(LoomJSON.parse(json), expected)
        XCTAssertEqual(LoomJSON.parse("\u{feff}" + json), expected)
        XCTAssertEqual(LoomJSON.parse(#"{"a":1,"a":2,}"#), .record(["a": .int(1)]))
    }

    func testJSONIntegerTokensAtTheNativeRangeAndInDecimalForms() {
        for token in ["0", "-0", "-9", "42", "1234567890123456789", "-9223372036854775808", "9223372036854775807",
                      "-9223372036854775809", "9223372036854775808", "18446744073709551615", "18446744073709551616", "1.25", "10e-3"] {
            XCTAssertEqual(LoomJSON.parse(token), Int(token).map(Value.int) ?? Double(token).map(Value.double), token)
        }
        XCTAssertEqual(LoomJSON.parse("18446744073709551610e-1"), .int(1_844_674_407_370_955_161))
        XCTAssertEqual(LoomJSON.parse("-0.0e-5"), .int(0))
    }

    func testJSONRejectsIncompleteBytesAndKeepsRuntimeBudget() {
        let valid = Data(#"["\uFEFF","å",true,null,-1.25e4,{"a":"\n"}]"#.utf8)
        for size in 0..<valid.count {
            guard let text = String(data: valid.prefix(size), encoding: .utf8) else { continue }
            XCTAssertNil(LoomJSON.parse(text), text)
        }
        for text in ["000", "-01", "9223372036854775807e", "9223372036854775807.", #"01"#, #"-"#, #"1."#,
                     #"1e-"#, #""\uD83D\u0023""#, #""\uDC00""#, #"[0,,]"#, #"[0]{}"#, #"1e999"#] {
            XCTAssertNil(LoomJSON.parse(text), text)
        }
        for index in valid.indices {
            for byte: UInt8 in 0...255 {
                var mutation = valid
                mutation[index] = byte
                guard let text = String(data: mutation, encoding: .utf8) else { continue }
                XCTAssertEqual(LoomJSON.parse(text), LoomJSON.decodeUTF8(mutation, maxBytes: 256, maxNodes: 64))
            }
        }
    }

    func testGIDsRefuseMalformedAndOverBudgetRuns() {
        func decode(_ bytes: [UInt8], count: Int = 1) -> [UInt32]? {
            LoomGIDPayload.decode(Data(bytes).base64EncodedString(), count: count)
        }
        XCTAssertEqual(decode([2, 255, 255, 255, 255, 15], count: 2), [UInt32.max, UInt32.max])
        XCTAssertEqual(decode([1, 0, 2, 12], count: 3), [0, 12, 12])
        XCTAssertEqual(decode([1, 255, 255, 255, 255, 15, 2, 0, 1, 128, 1], count: 4), [UInt32.max, 0, 0, 128])
        XCTAssertNil(decode([1, 7, 1, 128], count: 2))
        for bytes: [UInt8] in [[], [0, 1], [2, 1], [1, 128], [1, 128, 128, 128, 128, 16], [1, 3, 1, 4], [1, 0, 0]] {
            XCTAssertNil(decode(bytes))
        }
        XCTAssertNil(LoomGIDPayload.decode("AAA=", count: Int.max))
    }

    func testTextFilterKeepsDistinctUnicodePatternSpellings() {
        for (first, second) in [("\u{00E9}", "e\u{0301}"), ("o\u{0308}", "\u{00F6}")] {
            for _ in 0..<2 {
                XCTAssertTrue(LoomTextFilter.allows(first, first))
                XCTAssertTrue(LoomTextFilter.allows(second, second))
                XCTAssertFalse(LoomTextFilter.allows(first, second))
                XCTAssertFalse(LoomTextFilter.allows(second, first))
            }
        }
    }

    func testTextFilterAcceptsOnlyCompleteRepeats() {
        XCTAssertTrue(LoomTextFilter.allows("ab|c", "abcab"))
        XCTAssertFalse(LoomTextFilter.allows("ab|c", "abca"))
        XCTAssertFalse(LoomTextFilter.allows("[0-9]*", "a"))
        XCTAssertTrue(LoomTextFilter.allows("[", "unchanged"))
        XCTAssertTrue(LoomTextFilter.allows("[0-9]", "42\n"))
        XCTAssertTrue(LoomTextFilter.allows("[#0-9a-fA-F]", "#a1F"))
        XCTAssertFalse(LoomTextFilter.allows("[#0-9a-fA-F]", "#g"))
        XCTAssertTrue(LoomTextFilter.allows("[^\\n\\r]", "one line"))
        XCTAssertFalse(LoomTextFilter.allows("[^\\n\\r]", "two\nlines"))
        XCTAssertTrue(LoomTextFilter.allows("[0-9.,]", "1,5.0"))
        XCTAssertFalse(LoomTextFilter.allows("[0-9.]", "1,5"))
    }

    func testLongConditionalChainsAreRefused() {
        let chain = (0..<100_000).map { "x == \($0) ? \($0) : " }.joined()
        XCTAssertThrowsError(try LoomCompiler.compile("state x = 1\nText(str(" + chain + "0))")) { error in
            XCTAssertEqual((error as? CompileError)?.message, "more than 1024 chained conditionals in one expression")
        }
        let short = (0..<200).map { "x == \($0) ? \($0) : " }.joined()
        XCTAssertNoThrow(try LoomCompiler.compile("state x = 1\nText(str(" + short + "0))"))
    }
}
