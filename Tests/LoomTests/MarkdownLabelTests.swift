import XCTest
@testable import LoomCore

final class MarkdownLabelTests: XCTestCase {
    func testBalancedLabelAndTargetUseRenderedUTF16Ranges() {
        let source = "📌 **[See [e\u{301} [🐾]] now](wiki(a(b)))**[!](wiki(a(b))) [次](next)"
        let parsed = LoomMarkdown.parse(source)
        XCTAssertEqual(Array(parsed.string.utf8), Array("📌 See [e\u{301} [🐾]] now! 次".utf8))
        XCTAssertEqual(parsed.bold, [NSRange(location: 3, length: 17)])
        XCTAssertEqual(parsed.links.map(\.range), [NSRange(location: 3, length: 18), NSRange(location: 22, length: 1)])
        XCTAssertEqual(parsed.links.map(\.target), ["wiki(a(b))", "next"])
    }

    func testEscapedBracketsDoNotChangeLabelDepth() {
        let source = #"[a \[b [c\]d] **e**](p\)q)"#
        let plain = LoomMarkdown.parse(source)
        XCTAssertEqual(plain.string, "a [b [c]d] e")
        XCTAssertEqual(plain.bold, [NSRange(location: 11, length: 1)])
        XCTAssertEqual(plain.links.map(\.range), [NSRange(location: 0, length: 12)])
        XCTAssertEqual(plain.links.map(\.target), ["p)q"])
        let linksOnly = LoomMarkdown.parse(source, bold: false)
        XCTAssertEqual(linksOnly.string, "a [b [c]d] **e**")
        XCTAssertTrue(linksOnly.bold.isEmpty)
        XCTAssertEqual(linksOnly.links.map(\.range), [NSRange(location: 0, length: 16)])
    }

    func testBackslashesBeforeLettersSurviveInLabelsAndTargets() {
        let parsed = LoomMarkdown.parse(#"[C:\Users\me](file:\\server\share\)x)"#)
        XCTAssertEqual(parsed.string, #"C:\Users\me"#)
        XCTAssertEqual(parsed.links.map(\.target), [#"file:\server\share)x"#])
    }

    func testEscapedOpeningBracketsDoNotStartLinks() {
        for source in [#"\[x](y)"#, #"a\[x](y)"#] {
            let escaped = LoomMarkdown.parse(source)
            XCTAssertEqual(escaped.string, source)
            XCTAssertTrue(escaped.links.isEmpty)
        }

        let unescaped = LoomMarkdown.parse(#"\\[x](y)"#)
        XCTAssertEqual(unescaped.string, #"\\x"#)
        XCTAssertEqual(unescaped.links.map(\.range), [NSRange(location: 2, length: 1)])
        XCTAssertEqual(unescaped.links.map(\.target), ["y"])
    }

    func testEscapedBackslashesCanPrecedeEscapedTerminators() {
        let slashes = String(repeating: "\\", count: 3)
        let source = "[\u{301}x" + slashes + "]y](地" + slashes + ")図)"
        let parsed = LoomMarkdown.parse(source)
        XCTAssertEqual(parsed.string, "\u{301}x\\]y")
        XCTAssertEqual(parsed.links.map(\.range), [NSRange(location: 0, length: 5)])
        XCTAssertEqual(parsed.links.map(\.target), ["地\\)図"])
    }

    func testEvenBackslashesDoNotEscapeBracketsOrTargetEnds() {
        let linked = LoomMarkdown.parse(#"[a\\](x)"#)
        XCTAssertEqual(linked.string, #"a\"#)
        XCTAssertEqual(linked.links.map(\.range), [NSRange(location: 0, length: 2)])
        XCTAssertEqual(linked.links.map(\.target), ["x"])
        XCTAssertEqual(LoomMarkdown.parse(#"[a\\\](x)"#).string, #"[a\\\](x)"#)

        let target = LoomMarkdown.parse(#"[x](a\\))"#)
        XCTAssertEqual(target.string, "x)")
        XCTAssertEqual(target.links.map(\.target), [#"a\"#])
    }

    func testInnerLinkWinsWithoutCapturingSurroundingText() {
        let source = "[broken [outer [ok](a[b]) tail](b) [end](c)"
        for keep in [true, false] {
            var runs: [String] = []
            var targets: [String?] = []
            LoomMarkdown.forEachLinkRun(source, keepUnmatchedBrackets: keep) { label, target in
                runs.append(label)
                targets.append(target)
            }
            let prefix = keep ? ["[broken [outer "] : ["broken ", "outer "]
            XCTAssertEqual(runs, prefix + ["ok", " tail](b) ", "end"])
            XCTAssertEqual(targets, Array(repeating: nil, count: prefix.count) + ["a[b]", nil, "c"])
        }
    }

    func testBoldMarkersStraddlingBothLabelEdges() {
        let parsed = LoomMarkdown.parse("🧭*[*[地図]*](map)*!")
        XCTAssertEqual(parsed.string, "🧭[地図]!")
        XCTAssertEqual(parsed.bold, [NSRange(location: 2, length: 4)])
        XCTAssertEqual(parsed.links.map(\.range), parsed.bold)
        XCTAssertEqual(parsed.links.map(\.target), ["map"])
    }

    func testDeepLabelsAndUnmatchedOpenersDoNotHideLaterLinks() {
        let opens = String(repeating: "[", count: 20_000)
        let label = opens + "x" + String(repeating: "]", count: 20_000)
        let parsed = LoomMarkdown.parse(opens + "[" + label + "](one)[y](two)")
        XCTAssertTrue(parsed.string == opens + label + "y")
        XCTAssertEqual(parsed.links.map(\.range), [NSRange(location: 20_000, length: 40_001), NSRange(location: 60_001, length: 1)])
        XCTAssertEqual(parsed.links.map(\.target), ["one", "two"])
    }

    func testEscapedLeadingBracketDoesNotStartLinkOrSwallowLaterLinks() {
        let plain = LoomMarkdown.parse(#"\[foo](bar)"#)
        XCTAssertEqual(plain.string, #"\[foo](bar)"#)
        XCTAssertTrue(plain.links.isEmpty)

        let even = LoomMarkdown.parse(#"\\[foo](bar)"#)
        XCTAssertEqual(even.string, #"\\foo"#)
        XCTAssertEqual(even.links.map(\.target), ["bar"])

        let rich = LoomRichMarkdown.parse(#"\[a](x [b](c))"#)
        XCTAssertEqual(rich.string, "[a](x b)")
        XCTAssertEqual(rich.links.map(\.target), ["c"])
    }
}
