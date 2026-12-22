import XCTest
@testable import LoomCore

final class LinkScannerTests: XCTestCase {
    private func scanned(_ text: String) -> [String] {
        LoomLinkScanner.ranges(in: Array(text.utf16)).map { (text as NSString).substring(with: $0) }
    }

    private func detected(_ text: String, mentions: Bool = false, hashtags: Bool = false, commands: Bool = false) -> [String] {
        detectedTextLinks(in: text, mentions: mentions, hashtags: hashtags, commands: commands).map(\.text)
    }

    func testAddressesWithASchemeAreLinkedWhole() {
        let cases: [(String, [String])] = [
            ("https://telegram.org", ["https://telegram.org"]),
            ("see http://example.com/a/b?c=d&e=f#g now", ["http://example.com/a/b?c=d&e=f#g"]),
            ("HTTPS://Example.Com/Path", ["HTTPS://Example.Com/Path"]),
            ("ftp://files.example.com/a.zip", ["ftp://files.example.com/a.zip"]),
            ("tg://resolve?domain=durov&start=1", ["tg://resolve?domain=durov&start=1"]),
            ("http://localhost:8080/x", ["http://localhost:8080/x"]),
            ("https://a.com https://b.com", ["https://a.com", "https://b.com"]),
            ("смотриhttps://example.com/путь", ["https://example.com/путь"]),
            ("https://example.com/文档/👍", ["https://example.com/文档/👍"]),
            ("https://例え.jp/a", ["https://例え.jp/a"]),
            ("https://", []),
            ("https:// example", []),
        ]
        for (text, expected) in cases { XCTAssertEqual(scanned(text), expected, text) }
    }

    func testDomainsWithoutASchemeNeedAKnownZone() {
        let cases: [(String, [String])] = [
            ("telegram.org", ["telegram.org"]),
            ("open t.me/durov please", ["t.me/durov"]),
            ("EXAMPLE.COM and Example.com", ["EXAMPLE.COM", "Example.com"]),
            ("example.com:8080/x", ["example.com:8080/x"]),
            ("example.com:soon", ["example.com"]),
            ("my_files.example.com", ["my_files.example.com"]),
            ("пример.рф/страница", ["пример.рф/страница"]),
            ("例え.jp/ページ", ["例え.jp/ページ"]),
            ("日本語.jp", ["日本語.jp"]),
            ("𐓘𐓻𐓣.com", ["𐓘𐓻𐓣.com"]),
            ("詳見example.com", ["example.com"]),
            ("詳見𐓘𐓻𐓣.com", ["𐓘𐓻𐓣.com"]),
            ("www.example.unknownzone/a", ["www.example.unknownzone/a"]),
            ("my_example.com", ["my_example.com"]),
            ("Example.Com", ["Example.Com"]),
            ("wait...example.com", ["example.com"]),
            ("example.com...", ["example.com"]),
            ("report.pdf README.md script.sh user.name", []),
            ("version 1.2.3 costs 4.50", []),
            ("the end.It was late, at 10.am", []),
            ("-example.com", ["example.com"]),
            ("example-.com", []),
        ]
        for (text, expected) in cases { XCTAssertEqual(scanned(text), expected, text) }
    }

    func testPunctuationAroundALinkStaysOutside() {
        let cases: [(String, [String])] = [
            ("Go to https://example.com.", ["https://example.com"]),
            ("https://example.com/a, https://example.com/b!", ["https://example.com/a", "https://example.com/b"]),
            ("(https://example.com/a)", ["https://example.com/a"]),
            ("(see https://en.wikipedia.org/wiki/Swift_(language))", ["https://en.wikipedia.org/wiki/Swift_(language)"]),
            ("[example.com]", ["example.com"]),
            ("\"https://example.com/a\"", ["https://example.com/a"]),
            ("«example.com/a»", ["example.com/a"]),
            ("<https://example.com/a>", ["https://example.com/a"]),
            ("https://example.com/a…", ["https://example.com/a"]),
            ("详见 example.com/docs，请查看", ["example.com/docs"]),
            ("‘https://example.com/a’", ["https://example.com/a"]),
        ]
        for (text, expected) in cases { XCTAssertEqual(scanned(text), expected, text) }
    }

    func testMixedCaseTONLinksKeepTheirSpellingAndRanges() {
        let links = ["MyWallet.ToN", "TG://?id=AbC", "tC://?domain=Alice"]
        let text = "🌍 " + links.joined(separator: ", ") + "."
        let found = detectedTextLinks(in: text).sorted { $0.range.location < $1.range.location }
        XCTAssertEqual(found.map(\.text), links)
        XCTAssertEqual(found.map(\.range), links.map { (text as NSString).range(of: $0) })
    }

    func testMailAddressesAreLinked() {
        let cases: [(String, [String])] = [
            ("write to first.last+tag@mail.example.com.", ["first.last+tag@mail.example.com"]),
            ("mailto:john@example.com", ["mailto:john@example.com"]),
            ("詳見john@example.com", ["john@example.com"]),
            ("john@𐓘𐓻𐓣.com", ["john@𐓘𐓻𐓣.com"]),
            ("john#tag@𐓘𐓻𐓣.com", ["john#tag@𐓘𐓻𐓣.com"]),
            ("mailto:john%23tag@𐓘𐓻𐓣.com?subject=hi.", ["mailto:john%23tag@𐓘𐓻𐓣.com?subject=hi"]),
            ("John@Example.Com", ["John@Example.Com"]),
            ("john@example", []),
            ("вася@example.unknownzone", ["вася@example.unknownzone"]),
            ("mailto:john@example.com?subject=hi.", ["mailto:john@example.com?subject=hi"]),
            ("@example.com", []),
            ("john@https://example.com", ["https://example.com"]),
        ]
        for (text, expected) in cases { XCTAssertEqual(scanned(text), expected, text) }
    }

    func testHashInMailLocalPartKeepsAdjacentHashtagSeparate() {
        let address = "john#tag@example.com"
        let text = "\(address) #swift"
        XCTAssertEqual(scanned(text), [address])
        #if !canImport(ObjectiveC)
        XCTAssertEqual(detected(text, hashtags: true), [address, "#swift"])
        #endif
    }

    func testMailtoRequiresAnEncodedHashInTheLocalPart() {
        XCTAssertEqual(scanned("mailto:john%23tag@example.com?subject=hi."), ["mailto:john%23tag@example.com?subject=hi"])
        XCTAssertEqual(scanned("mailto:%23john@example.com"), ["mailto:%23john@example.com"])
        XCTAssertEqual(scanned("mailto:john#tag@example.com?subject=hi.test"), [])
        XCTAssertEqual(scanned("MAILTO:john.com#tag@example.com https://example.com/#tag"), ["https://example.com/#tag"])
        XCTAssertEqual(scanned("mailto:#tag@example.com"), [])
    }

    func testInvalidMailtoKeepsAdjacentLinksOutsideItsBrackets() {
        let address = "mailto:john#tag@example.com"
        let url = "https://example.org"
        for text in ["\(address)(\(url))", "[\(address)]\(url)", "{\(address)}\(url)"] {
            XCTAssertEqual(scanned(text), [url], text)
        }
    }

    func testUnsupportedSchemesStayPlain() {
        for text in ["slack://open?x&example.com", "mongodb://a.com:27017,b.com:27017/db", "javascript://example.com"] {
            XCTAssertEqual(scanned(text), [], text)
        }
    }

    func testRangesCountUTF16Units() {
        let text = "👍🏽 привет https://example.com/a и example.org"
        let ranges = LoomLinkScanner.ranges(in: Array(text.utf16))
        XCTAssertEqual(ranges, [(text as NSString).range(of: "https://example.com/a"), (text as NSString).range(of: "example.org")])
    }

    func testLinksTakePriorityOverMentionsAndHashtags() {
        XCTAssertEqual(detected("Check https://t.me/alice/#tag and @bob #swift /start and https://example.com/@carol", mentions: true, hashtags: true, commands: true).sorted(),
                       ["#swift", "/start", "@bob", "https://example.com/@carol", "https://t.me/alice/#tag"])
        XCTAssertEqual(detected("john@example.com", mentions: true), ["john@example.com"])
    }

    func testHashtagsAndCommandsKeepSupplementaryLettersInUTF16Ranges() {
        let text = "😊 #𠮷野家 #東京𠮷! /𠮷 #cafe\u{301}😄 @alice𠮷"
        let links = detectedTextLinks(in: text, mentions: true, hashtags: true, commands: true)
        let expected = ["#𠮷野家", "#東京𠮷", "/𠮷", "#cafe\u{301}", "@alice"]
        XCTAssertEqual(links.map(\.text), expected)
        XCTAssertEqual(links.map(\.range), expected.map { (text as NSString).range(of: $0) })
    }

    func testLinkRunsSplitTextAroundLinks() {
        let runs = textLinkRuns(in: "Site: https://example.com/a, mail john@example.com!")
        XCTAssertEqual(runs.map(\.text), ["Site: ", "https://example.com/a", ", mail ", "john@example.com", "!"])
        XCTAssertEqual(runs.map(\.linked), [false, true, false, true, false])
    }

    func testLongHostileTextScansInLinearTime() {
        for piece in ["a.", "(", "https://a(", "a@", "://", "https://a)", "a.com/", "@a.com", "mailto:", "a&", "www.", "-"] {
            func seconds(_ count: Int) -> Double {
                let units = Array(String(repeating: piece, count: count).utf16)
                let started = ProcessInfo.processInfo.systemUptime
                _ = LoomLinkScanner.ranges(in: units)
                return ProcessInfo.processInfo.systemUptime - started
            }
            _ = seconds(2_000)
            XCTAssertLessThan(seconds(64_000), max(seconds(8_000) * 40, 0.5), piece)
        }
    }
}
