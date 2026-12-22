@testable import LoomDesktop
import LoomCompiler
import XCTest

final class SegmentsTests: XCTestCase {
    private func picks(_ modifier: String = "", rightToLeft: Bool, at positions: [CGFloat]) throws -> [String] {
        let document = try LoomCompiler.compile("""
        Segments(titles: ["One", "Two", "Three"], selected: -1).fillWidth()\(modifier).onChange { emit("pick", newValue) }
        """)
        let size = CGSize(width: 306, height: 40)
        let screen = try Screen(document: document, title: "", size: size, state: [:], rightToLeft: rightToLeft)
        var picked = ""
        screen.emitted = { picked = $1.map(\.text).joined(); return true }
        screen.frame(size, scale: 1, time: 0)
        return positions.map { x in
            picked = "none"
            screen.down(CGPoint(x: x, y: 20), button: 0, clicks: 1, modifiers: 0)
            screen.up(CGPoint(x: x, y: 20), button: 0, clicks: 1, modifiers: 0)
            return picked
        }
    }

    func testLeftToRightSegmentsStartOnTheLeft() throws {
        XCTAssertEqual(try picks(rightToLeft: false, at: [1, 4, 102, 104, 202, 204, 302, 305]), ["0", "0", "0", "1", "1", "2", "2", "none"])
    }

    func testRightToLeftSegmentsStartOnTheRight() throws {
        XCTAssertEqual(try picks(rightToLeft: true, at: [305, 302, 204, 202, 104, 102, 4, 1]), ["0", "0", "0", "1", "1", "2", "2", "none"])
    }

    func testSegmentsKeptLeftToRightStartOnTheLeft() throws {
        XCTAssertEqual(try picks(".layoutDirection(.leftToRight)", rightToLeft: true, at: [1, 4, 102, 104, 202, 204, 302, 305]), ["0", "0", "0", "1", "1", "2", "2", "none"])
    }
}
