import Foundation
import XCTest
@testable import WindowsClipboard

final class FakeOwner: ClipboardOwner {
    var sequence: UInt32 = 0
    var offers: [Format: [UInt8]] = [:]
    var contention = 0
    var opens = 0
    var closes = 0
    var reads = 0
    var reportedSize: Int?
    var fail: Format?
    var onRead: (() -> Void)?

    func open(writing: Bool) -> Bool {
        opens += 1
        return opens > contention
    }

    func close() -> UInt32? {
        closes += 1
        return sequence
    }

    func empty() -> Bool {
        sequence &+= 1
        offers = [:]
        return true
    }

    func size(_ format: Format) -> Int { reportedSize ?? offers[format]?.count ?? 0 }

    func read(_ format: Format, count: Int) -> [UInt8]? {
        reads += 1
        onRead?()
        return offers[format]
    }

    func publish(_ format: Format, bytes: [UInt8]) -> Bool {
        guard fail != format else { return false }
        offers[format] = bytes
        return true
    }
}

final class ClipboardTests: XCTestCase {
    func testUnicodeAndContention() {
        let owner = FakeOwner(), value = "Grüße 👩🏾‍💻\nمرحبا 你好"
        owner.contention = 2
        let board = Clipboard(owner)
        XCTAssertTrue(board.copy(value))
        XCTAssertEqual(owner.opens, 3)
        XCTAssertEqual(owner.closes, 1)
        XCTAssertEqual(board.changeCount, 1)
        XCTAssertEqual(board.text, value)
        XCTAssertEqual(owner.offers[.text]?.suffix(2), [0, 0])
        XCTAssertFalse(board.copy("truncate\0here"))
        owner.contention = 100
        XCTAssertFalse(board.copy("busy"))
        XCTAssertEqual(owner.opens, 9)
        XCTAssertEqual(owner.closes, 2)
        owner.contention = 0
        XCTAssertEqual(board.text, value)
    }

    func testUnicodeTextNormalizesCRAndLF() throws {
        let owner = FakeOwner()
        let board = Clipboard(owner)
        XCTAssertTrue(board.copy("A\rB\r\nC\nD\r\r\n🌍\r"))
        let bytes = try XCTUnwrap(owner.offers[.text])
        XCTAssertEqual(WindowsFormat.string(bytes), "A\r\nB\r\nC\r\nD\r\n\r\n🌍\r\n")
        XCTAssertEqual(board.text, "A\nB\nC\nD\n\n🌍\n")
    }

    func testMalformedTextAndOversizedOwner() {
        let owner = FakeOwner()
        let board = Clipboard(owner)
        for bytes: [UInt8] in [[], [0], [1, 2], [0, 0xd8, 0, 0], [0, 0xdc, 0, 0]] {
            owner.offers[.text] = bytes
            XCTAssertNil(board.text)
        }
        let reads = owner.reads
        owner.reportedSize = Int.max
        XCTAssertNil(board.text)
        XCTAssertEqual(owner.reads, reads)
        owner.reportedSize = 2
        XCTAssertNil(board.text)
    }

    func testCancellationAndLostOwnership() {
        let owner = FakeOwner()
        var cancel = true
        let board = Clipboard(owner, cancelled: { cancel })
        XCTAssertFalse(board.copy("cancel"))
        XCTAssertEqual(owner.opens, 0)
        cancel = false
        XCTAssertTrue(board.copy("live"))
        owner.onRead = { cancel = true }
        XCTAssertNil(board.text)
        cancel = false
        owner.onRead = { [weak owner] in owner?.sequence &+= 1 }
        XCTAssertNil(board.text)
        XCTAssertEqual(owner.opens, owner.closes)
    }

    #if os(Windows)
    func testSystemClipboard() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LOOM_CLIPBOARD_SMOKE"] == "1")
        let board = Clipboard(NativeOwner())
        let value = "東京 🦋\nHello"
        let count = board.changeCount
        XCTAssertTrue(board.copy(value))
        XCTAssertNotEqual(board.changeCount, count)
        XCTAssertEqual(board.text, value)
        let paths = [#"C:\Docs\one 📎.txt"#, #"D:\two.txt"#, #"C:\Docs\one 📎.txt"#]
        XCTAssertTrue(board.copyPaths(paths))
        XCTAssertEqual(board.paths, paths)
        XCTAssertNil(board.text)
        XCTAssertTrue(board.copyURL("https://example.org/#emoji"))
        XCTAssertEqual(board.url, "https://example.org/#emoji")
        XCTAssertEqual(board.text, board.url)
        XCTAssertNil(board.paths)
        let revision = try XCTUnwrap(board.publish([:]))
        XCTAssertEqual(revision, board.changeCount)
        let next = try XCTUnwrap(board.update(.text, bytes: WindowsFormat.text("label"), revision: revision))
        XCTAssertEqual(next, board.changeCount)
        XCTAssertNotNil(board.update(.files, bytes: WindowsFormat.drop(paths), revision: next))
        XCTAssertEqual(board.paths, paths)
        XCTAssertEqual(board.text, "label")
        XCTAssertTrue(board.replace([:]))
        XCTAssertNil(board.text)
    }
    #endif
}
