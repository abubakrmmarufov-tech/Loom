import LoomCore
import XCTest
@testable import LoomUI

final class SegmentedControlInputTests: XCTestCase {
    private var now = 10.0

    private func layout(_ labels: [String], _ size: MetalGlassSegmentSize) -> MetalGlassSegmentedLayout {
        MetalGlassSegmentedLayout(labels: labels, advances: labels.map { Double($0.count) * 8 }, size: size)
    }

    private func input(selected: Int = 0, frameGrid: MetalGlassSegmentedLens.FrameGrid? = nil, lead: Double? = nil, stall: Bool? = nil) -> LoomGlassSegmentedInput {
        LoomGlassSegmentedInput(labels: ["Day", "Week"], size: .large, selected: selected, measure: layout) { [unowned self] in
            LoomGlassReplayClock(time: now, frameGrid: frameGrid, platterPressLead: lead, hidStallRepeat: stall)
        }
    }

    private func middle(_ input: LoomGlassSegmentedInput, _ index: Int) -> CGPoint {
        CGPoint(x: input.model.layout.pillFrames[index].midX, y: input.model.layout.pillFrames[index].midY)
    }

    func testATapSelectsAndTheValueThatFollowsMovesNothing() {
        let input = input()
        input.press(at: middle(input, 1))
        now += 0.1
        XCTAssertEqual(input.release(at: middle(input, 1)), 1)
        XCTAssertNil(input.release(at: middle(input, 1)))
        XCTAssertFalse(input.configure(labels: ["Day", "Week"], size: .large, selected: 1, dark: false, key: true))
        XCTAssertTrue(input.configure(labels: ["Day", "Week"], size: .large, selected: 0, dark: false, key: true))
        XCTAssertEqual(input.model.selected, 0)
    }

    func testAValueDoesNotMoveAPressedControl() {
        let input = input()
        input.press(at: middle(input, 0))
        XCTAssertFalse(input.configure(labels: ["Day", "Week"], size: .large, selected: 1, dark: true, key: false))
        XCTAssertTrue(input.dark)
        XCTAssertFalse(input.key)
        input.cancel()
        XCTAssertFalse(input.model.pressing)
    }

    func testNewLabelsAreMeasuredAndKeepTheSelection() {
        let input = input(selected: 1)
        let width = input.model.layout.controlSize.width
        XCTAssertFalse(input.configure(labels: ["Morning", "Evening"], size: .large, selected: nil, dark: false, key: true))
        XCTAssertGreaterThan(input.model.layout.controlSize.width, width)
        XCTAssertEqual(input.model.selected, 1)
        XCTAssertFalse(input.configure(labels: ["Morning", "Evening"], size: .extraLarge, selected: 0, dark: false, key: true))
        XCTAssertEqual(input.size, .extraLarge)
        XCTAssertEqual(input.model.selected, 0)
    }

    func testAnAnimatedSelectionSettles() {
        let input = input()
        input.select(1, animated: true)
        now += 0.05
        XCTAssertTrue(input.isAnimating)
        now += 5
        XCTAssertFalse(input.isAnimating)
        XCTAssertEqual(input.frame(at: now, in: .zero).state.rect.midX, input.model.layout.pillFrames[1].midX, accuracy: 0.01)
    }

    func testAReplayedClockSetsTheTimingOfTheLens() {
        let grid = MetalGlassSegmentedLens.FrameGrid(origin: 9, period: 1.0 / 120)
        let input = input(frameGrid: grid, lead: 0.02, stall: true)
        input.press(at: middle(input, 0))
        XCTAssertEqual(input.model.frameGrid?.origin, 9)
        XCTAssertEqual(input.model.latency.releaseStallFrames, 0)
        XCTAssertEqual(input.model.platterPressLead, 0.02)
        XCTAssertTrue(input.model.hidStallRepeat)
        XCTAssertEqual(input.modelTime(), 10)
    }

    func testWithoutAReplayTheScreenTellsTheTime() {
        let frames = LoomScreenFrames()
        frames.hostTime = { 42 }
        let input = LoomGlassSegmentedInput(labels: ["Day"], size: .large, selected: 0, frames: frames, measure: layout)
        XCTAssertEqual(input.modelTime(), 42)
        XCTAssertNil(input.model.frameGrid)
    }

    func testPointsAreMeasuredFromTheCentredControl() {
        let input = input()
        let control = input.model.layout.controlSize
        let host = CGSize(width: control.width + 20, height: control.height + 10)
        XCTAssertEqual(input.localPoint(CGPoint(x: 30, y: 9), hostSize: host), CGPoint(x: 20, y: 4))
        XCTAssertEqual(input.frame(at: now, in: CGRect(origin: CGPoint(x: 5, y: 6), size: host)).origin, CGPoint(x: 15, y: 11))
    }

    func testAnUnchangedFrameIsDrawnOnce() {
        var pacing = LoomGlassSegmentedPacing()
        func step(_ signature: Int = 1, still: Bool = false, active: Bool = false, output: Bool = true) -> LoomGlassSegmentedPacing.Step {
            pacing.step(signature: signature, isStill: still, isActive: active, hasOutput: output)
        }
        XCTAssertEqual(step(), .draw)
        pacing.begin(signature: 1)
        XCTAssertEqual(step(), .reuse)
        XCTAssertEqual(step(2), .draw)
        XCTAssertEqual(step(active: true), .draw)
        XCTAssertEqual(step(output: false), .draw)
        XCTAssertEqual(step(still: true), .draw)
        pacing.isDirty = true
        XCTAssertEqual(step(), .draw)
    }

    func testAtMostTwoFramesWaitForTheGPU() {
        var pacing = LoomGlassSegmentedPacing()
        pacing.submit()
        XCTAssertEqual(pacing.step(signature: 1, isStill: false, isActive: true, hasOutput: true), .draw)
        pacing.submit()
        XCTAssertEqual(pacing.step(signature: 1, isStill: false, isActive: true, hasOutput: true), .wait)
        XCTAssertEqual(pacing.step(signature: 1, isStill: true, isActive: true, hasOutput: true), .draw)
        pacing.complete()
        XCTAssertFalse(pacing.isFinished(isAnimating: false))
        pacing.complete()
        XCTAssertTrue(pacing.isFinished(isAnimating: false))
        XCTAssertFalse(pacing.isFinished(isAnimating: true))
        pacing.finish()
        XCTAssertEqual(pacing.draws, 1)
    }
}
