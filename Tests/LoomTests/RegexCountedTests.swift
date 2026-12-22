import Foundation
import XCTest
@testable import LoomCore

final class RegexCountedTests: XCTestCase {
    func testCountsOnAtomsAndGroups() {
        XCTAssertEqual(LoomRegex.findAll("code 0042 or 1234", pattern: "[0-9]{4}"), ["0042", "1234"])
        XCTAssertEqual(LoomRegex.extract("abababc", pattern: "(ab){2,4}abc"), "abababc")
        XCTAssertEqual(LoomRegex.extract("ababab", pattern: "(ab){2,}"), "ababab")
        XCTAssertEqual(LoomRegex.extract("🦊🐱🦁", pattern: ".{2}"), "🦊🐱")
        XCTAssertEqual(LoomRegex.extract("42Жαβ1", pattern: "\\p{L}{2,3}"), "Жαβ")
        XCTAssertEqual(LoomRegex.matches("{{}}", pattern: "^\\{{2}\\}{2}$"), true)
        XCTAssertEqual(LoomRegex.matches("ab", pattern: "^a{2,}b$"), false)
    }

    func testCapturesKeepTheirNumbersAndLastIteration() {
        let cache = LoomRegex.ProgramCache()
        let pattern = "([a-z](\\d)){2,3}([A-Z])"
        for (group, value) in ["a1b2c3Z", "c3", "3", "Z"].enumerated() {
            XCTAssertEqual(LoomRegex.extract("a1b2c3Z", pattern: pattern, group: group, cache: cache), value)
        }
        XCTAssertEqual(LoomRegex.findAll("b", pattern: "(a){0}(b)", group: 1), [])
        XCTAssertEqual(LoomRegex.extract("b", pattern: "(a){0}(b)", group: 2), "b")
        XCTAssertEqual(LoomRegex.extract("aaa", pattern: "(a){1,3}a", group: 1), "a")
        XCTAssertEqual(LoomRegex.extract("aabb", pattern: "((a|b){2}){2}", group: 1), "bb")
    }

    func testNullableAndZeroWidthCounts() {
        XCTAssertEqual(LoomRegex.findAll("ab", pattern: "a{0}"), ["", "", ""])
        XCTAssertEqual(LoomRegex.matches("", pattern: "^(a?){3,}$"), true)
        XCTAssertEqual(LoomRegex.matches("aaa", pattern: "^a{0,}$"), true)
        XCTAssertEqual(LoomRegex.matches("", pattern: "^(){0,2}$"), true)
        XCTAssertEqual(LoomRegex.matches("ab", pattern: "a{01}b{1,1}"), true)
        XCTAssertEqual(LoomRegex.extract("0c_c", pattern: #"((x{0}|.)*)"#), "")
        XCTAssertEqual(LoomRegex.extract("az", pattern: #"(a?|.)*"#), "a")
        XCTAssertEqual(LoomRegex.extract("bz", pattern: #"(a?|.)*"#), "")
        XCTAssertEqual(LoomRegex.extract("0z", pattern: #"(a?|.)*z"#), "0z")
        XCTAssertNil(LoomRegex.extract("0", pattern: #"(a?|.)*z"#))
    }

    func testRejectsIncompleteReversedAndOversizedCounts() {
        for invalid in ["{2}", "a{}", "a{,2}", "a{1", "a{2,1}", "a{1,,}", "a{1,2,}", "a{2}*", "a+{2}",
                        "a{2}{3}", "^{1}", "a{-1}", "a{２}", "a{ 1}", "a{99999999999999999999999}",
                        "a{129}", "(a{12}){12}", "(){100}", "🦊{33}", "(a{0,40}){2}"] {
            XCTAssertNil(LoomRegex.matches("a", pattern: invalid), invalid)
            XCTAssertNil(LoomRegex.findAll("a", pattern: invalid), invalid)
            XCTAssertNil(LoomRegex.filter(invalid), invalid)
        }
        XCTAssertEqual(LoomRegex.matches(String(repeating: "a", count: 128), pattern: "a{128}"), true)
    }

    func testExpressionChargesExpandedWork() {
        let expanded = String(repeating: "a", count: 64)
        XCTAssertEqual(LoomRegex.evaluationCost(inputBytes: 64, pattern: "a{64}"),
                       LoomRegex.evaluationCost(inputBytes: 64, pattern: expanded))
        XCTAssertEqual(LoomRegex.evaluationCost(inputBytes: 10, pattern: "(a{8}){4}"), 11 * 41)
        XCTAssertEqual(LoomRegex.evaluationCost(inputBytes: 1024, pattern: "a{64}"), 0)
        XCTAssertEqual(LoomRegex.evaluationCost(inputBytes: 8, pattern: "a{0}"), 9 * 5)
    }

    func testBudgetSurvivesCacheHitsAndFiltering() {
        let cache = LoomRegex.ProgramCache()
        let digits = String(repeating: "1", count: 64)
        let large = String(repeating: digits, count: 16)
        let pattern = "1{64}"
        XCTAssertEqual(LoomRegex.matches(digits, pattern: pattern, cache: cache), true)
        XCTAssertNil(LoomRegex.matches(large, pattern: pattern, cache: cache))
        XCTAssertEqual(LoomRegex.extract(digits, pattern: pattern, cache: cache), digits)
        XCTAssertNil(LoomRegex.extract(large, pattern: pattern, cache: cache))
        XCTAssertNil(LoomRegex.matches(large, pattern: pattern))
        XCTAssertTrue(LoomTextFilter.allows(pattern, digits))
        XCTAssertFalse(LoomTextFilter.allows(pattern, large))
        XCTAssertTrue(LoomTextFilter.allows("[0-9]{2}", "1234"))
        XCTAssertFalse(LoomTextFilter.allows("[0-9]{2}", "123"))
    }

    func testSmallLanguagesAgainstFoundationAndExpandedForms() throws {
        let cases = [("a{0,3}b", "a?a?a?b"), ("(a|b){2,4}a", "(a|b)(a|b)(a|b)?(a|b)?a"),
                     ("(ab){1,}", "(ab)+"), ("a{2,}b{0,2}", "aa+b?b?"),
                     ("(a?b){2}", "(a?b)(a?b)"), ("(aa|a){1,3}b", "(aa|a)(aa|a)?(aa|a)?b")]
        for (pattern, expanded) in cases {
            let reference = try NSRegularExpression(pattern: pattern)
            for bits in 1..<128 {
                let input = String(String(bits, radix: 2).dropFirst().map { $0 == "1" ? "a" : "b" })
                let match = reference.firstMatch(in: input, range: NSRange(input.startIndex..., in: input))
                let expected = match.map { (input as NSString).substring(with: $0.range) }
                XCTAssertEqual(LoomRegex.extract(input, pattern: pattern), expected, "\(pattern) on \(input)")
                XCTAssertEqual(LoomRegex.matches(input, pattern: pattern), expected != nil)
                XCTAssertEqual(LoomRegex.findAll(input, pattern: pattern), LoomRegex.findAll(input, pattern: expanded))
            }
        }
    }
}
