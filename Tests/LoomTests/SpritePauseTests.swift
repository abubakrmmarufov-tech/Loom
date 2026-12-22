import LoomGame
import XCTest

final class SpritePauseTests: XCTestCase {
    func testPausedSpriteDoesNotCrossAFrameBoundaryOrEmitEvents() {
        let clip = LoomSpriteClip(name: "walk", frames: [4, 5], fps: 10,
                                  events: [LoomSpriteEvent(frame: 1, name: "step")])
        let sheet = LoomSpriteSheet(image: "walk", frameWidth: 8, frameHeight: 8, columns: 6, clips: [clip])
        for speed: Float in [0, -1] {
            var animator = LoomSpriteAnimator()
            animator.seek((0.1 as Double).nextDown, sheet: sheet)
            animator.speed = speed
            let frozen = animator
            var events: [String] = []
            XCTAssertFalse(animator.advance(1.0 / 60, sheet: sheet, event: { _, name in events.append(name) }, ended: { _ in }))
            XCTAssertEqual(animator, frozen)
            XCTAssertTrue(events.isEmpty)
            animator.speed = 1
            XCTAssertTrue(animator.advance(1.0 / 60, sheet: sheet, event: { _, name in events.append(name) }, ended: { _ in }))
            XCTAssertEqual(animator.frame(in: sheet), 5)
            XCTAssertEqual(events, ["step"])
        }
    }

    func testPausedSpriteKeepsBacklogWithoutDeliveringEvents() {
        let clip = LoomSpriteClip(name: "fast", frames: [4, 5, 6], fps: 240,
                                  events: [LoomSpriteEvent(frame: 1, name: "step")])
        let sheet = LoomSpriteSheet(image: "walk", frameWidth: 8, frameHeight: 8, columns: 6, clips: [clip])
        var animator = LoomSpriteAnimator()
        animator.advance(3, sheet: sheet, event: { _, _ in }, ended: { _ in })
        XCTAssertGreaterThan(animator.time, 1.0 / 240)
        animator.speed = 0
        let frozen = animator
        var events: [String] = []
        XCTAssertFalse(animator.advance(1.0 / 60, sheet: sheet, event: { _, name in events.append(name) }, ended: { _ in }))
        XCTAssertEqual(animator, frozen)
        XCTAssertTrue(events.isEmpty)
    }
}
