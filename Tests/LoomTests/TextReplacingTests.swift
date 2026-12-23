import Foundation
import XCTest
@testable import LoomCore

final class TextReplacingTests: XCTestCase {
    private let libs = LoomLibraries.standard

    private static let corpus: [(String, String, String)] = [
        ("a\n\n\n\nb", "\n\n\n", "\n\n"),
        ("\r\n\n\n\n", "\n\n\n", "\n\n"),
        ("\n\r\n\n\n", "\n\n\n", "\n\n"),
        ("cafe\u{301} café", "é", "e"),
        ("cafe\u{301}", "e", "E"),
        ("e\u{301}\u{302}", "e\u{301}", "x"),
        ("👨‍👩‍👧 👨", "👨", "M"),
        ("🇺🇸🇺🇸", "🇸🇺", "X"),
        ("Ǆ", "D", "d"),
        ("ﬁ", "fi", "F"),
        ("abc", "", "x"),
        ("", "a", "b"),
        ("aaaa", "aa", "a"),
        ("x\u{2028}y", "\u{2028}", "\n"),
        ("ÅÅ", "A\u{30A}", "a"),
        ("한글", "ㅎ", "h"),
        ("a\r\n\n\n\nb", "\n\n\n", "\n\n"),
        ("a\r\n\n\nb", "\n\n\n", "\n\n"),
    ]

    func testReplacingMatchesFoundationWithoutOptions() {
        for (text, target, replacement) in Self.corpus {
            #if os(Linux) || os(Windows)
            let expected = target.isEmpty ? text : text.split(separator: target, omittingEmptySubsequences: false).joined(separator: replacement)
            #else
            let expected = target.isEmpty ? text : text.replacingOccurrences(of: target, with: replacement)
            #endif
            XCTAssertEqual(libs.callPure("text.replacing", [.string(text), .string(target), .string(replacement)]), .string(expected), "\(text.debugDescription) \(target.debugDescription)")
        }
    }

    #if os(Linux) || os(Windows)
    func testReplacingKeepsCharactersWhole() {
        for (text, target, replacement, expected) in [
            ("🇺🇸🇺🇸", "🇸🇺", "X", "🇺🇸🇺🇸"),
            ("👨‍👩‍👧 👨", "👨", "M", "👨‍👩‍👧 M"),
            ("a\r\nb\nc", "\n", " ", "a\r\nb c"),
            ("a\r\nb", "\r\n", " ", "a b"),
            ("cafe\u{301} e", "e", "E", "cafe\u{301} E"),
            ("cafe\u{301} café", "é", "e", "cafe cafe"),
        ] {
            let value = libs.callPure("text.replacing", [.string(text), .string(target), .string(replacement)])
            XCTAssertTrue(value.text.utf8.elementsEqual(expected.utf8), "\(text.debugDescription) \(target.debugDescription) \(value.text.debugDescription)")
        }
    }
    #endif

    func testFindMatchesFoundationRangeOf() {
        for (text, target, _) in Self.corpus {
            #if os(Linux) || os(Windows)
            let start = text.indices.first { text[$0...].hasPrefix(target) }
            let expected: Value = target.isEmpty ? .null : start.map { .int($0.utf16Offset(in: text)) } ?? .null
            #else
            let expected: Value = target.isEmpty ? .null : text.range(of: target).map { .int(text.utf16.distance(from: text.utf16.startIndex, to: $0.lowerBound)) } ?? .null
            #endif
            XCTAssertEqual(libs.callPure("text.find", [.string(text), .string(target)]), expected, "\(text.debugDescription) \(target.debugDescription)")
        }
        XCTAssertEqual(libs.callPure("text.find", [.string("a\r\n\n\nb"), .string("\n\n\n")]), .null)
        XCTAssertEqual(libs.callPure("text.find", [.string("a\r\n\n\n\nb"), .string("\n\n\n")]), .int(3))
        XCTAssertEqual(libs.callPure("text.find", [.string("👨‍👩‍👧 👨"), .string("👨")]), .int(9))
        XCTAssertEqual(libs.callPure("text.find", [.string("🇺🇸🇺🇸"), .string("🇸🇺")]), .null)
    }

    func testReplacingRejectsOversizedInput() {
        let big = String(repeating: "a", count: 65_537)
        XCTAssertEqual(libs.callPure("text.replacing", [.string(big), .string("a"), .string("b")]), .null)
        XCTAssertEqual(libs.callPure("text.replacing", [.string(String(repeating: "a", count: 40_000)), .string("a"), .string("bb")]), .null)
        XCTAssertEqual(libs.callPure("text.replacing", [.int(1), .string("a"), .string("b")]), .null)
    }
}
