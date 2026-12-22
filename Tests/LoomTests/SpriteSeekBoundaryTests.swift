import LoomGame
import XCTest

final class SpriteSeekBoundaryTests: XCTestCase {
    func testSeekAtTheEndOfAClipMatchesItsPlaybackBoundary() {
        let end = 29.0 / 25
        for loop in [false, true] {
            let clip = LoomSpriteClip(name: "walk", frames: (0..<29).map(Int32.init), fps: 25, loop: loop)
            let sheet = LoomSpriteSheet(image: "walk", frameWidth: 8, frameHeight: 8, columns: 29, clips: [clip])
            var player = LoomSpriteAnimator()
            player.seek((5.0 / 25).nextDown, sheet: sheet)
            XCTAssertEqual(player.frame(in: sheet), 4)
            XCTAssertGreaterThan(player.time, 0)
            XCTAssertLessThan(player.time, 1.0 / 25)

            player.seek(end.nextDown, sheet: sheet)
            XCTAssertEqual(player.frame(in: sheet), 28)
            XCTAssertFalse(player.finished)

            player.seek(end, sheet: sheet)
            XCTAssertEqual(player.frame(in: sheet), loop ? 0 : 28)
            XCTAssertEqual(player.finished, !loop)
            XCTAssertEqual(player.time, 0)
        }
    }
}
