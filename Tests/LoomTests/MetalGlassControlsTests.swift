import Foundation
import LoomCore
import XCTest

final class MetalGlassControlsTests: XCTestCase {
    func testSpringSettlesAndRetargetsFromVelocity() {
        var v = MetalGlassSpringValue(0)
        v.retarget(1, spring: .move, at: 0)
        XCTAssertEqual(v.value(at: 0), 0)
        XCTAssertGreaterThan(v.velocity(at: 0.05), 0)
        XCTAssertEqual(v.value(at: 2), 1, accuracy: 1e-6)
        let mid = v.value(at: 0.1), vel = v.velocity(at: 0.1)
        v.retarget(0, spring: .drop, at: 0.1)
        XCTAssertEqual(v.value(at: 0.1), mid, accuracy: 1e-12)
        XCTAssertEqual(v.velocity(at: 0.1), vel, accuracy: 1e-9)
        var u = MetalGlassSpringValue(1)
        u.retarget(0, spring: .flexPress, at: 0)
        XCTAssertLessThan((0..<200).map { u.value(at: Double($0) / 400) }.min() ?? 0, 0)
    }

    func testLayoutFollowsTheNativeRules() {
        let l = MetalGlassSegmentedLayout(labels: ["A", "Medium", "Much Longer Label"], advances: [8.6, 49.4, 117.2], size: .extraLarge)
        XCTAssertEqual(l.pillFrames[0].width, 28)
        XCTAssertEqual(l.textWidths[1], 51.5)
        XCTAssertEqual(l.pillFrames[1].minX, 4 + 28 + 5)
        XCTAssertEqual(l.controlSize.height, 36)
        XCTAssertEqual(l.pressedFrame(0, selected: 1).minX, l.pillFrames[0].minX - 1)
        XCTAssertEqual(l.pressedFrame(2, selected: 1).maxX, l.pillFrames[2].maxX + 2)
        XCTAssertEqual(l.lifted(l.pillFrames[1]).height, 28 * 1.5 + 2, accuracy: 1e-12)
        XCTAssertEqual(MetalGlassSegmentSize(name: "large"), .large)
        XCTAssertNil(MetalGlassSegmentSize(name: "huge"))
    }

    func testClickLiftsMovesAndSelectsOnRelease() {
        let l = MetalGlassSegmentedLayout(labels: ["One", "Two", "Three"], advances: [24, 25, 36], size: .extraLarge)
        let m = MetalGlassSegmentedLens(layout: l, selected: 0)
        var picked: [Int] = []
        m.onSelectionChange = { picked.append($0) }
        m.mouseDown(x: Double(l.pillFrames[2].midX), time: 10)
        XCTAssertEqual(m.state(at: 10.01).p, 0)
        XCTAssertGreaterThan(m.state(at: 10.2).p, 0.5)
        XCTAssertTrue(m.state(at: 10.2).lifted)
        m.mouseUp(x: Double(l.pillFrames[2].midX), time: 10.3)
        XCTAssertEqual(m.releasedSelection, 2)
        XCTAssertEqual(m.state(at: 10.303).selected, 0)
        let end = m.state(at: 12)
        XCTAssertEqual(end.selected, 2)
        XCTAssertEqual(picked, [2])
        XCTAssertEqual(end.p, 0)
        XCTAssertFalse(end.lifted)
        XCTAssertFalse(end.animating)
        XCTAssertEqual(end.rect, l.pillFrames[2])
    }

    func testHoverOverTheSelectedSegmentDoublesThePill() {
        let l = MetalGlassSegmentedLayout(labels: ["One", "Two", "Three"], advances: [24, 25, 36], size: .extraLarge)
        let m = MetalGlassSegmentedLens(layout: l, selected: 0)
        let x0 = Double(l.pillFrames[0].midX), x2 = Double(l.pillFrames[2].midX)
        XCTAssertEqual(m.state(at: 0.9).pillLayers, 1)
        XCTAssertTrue(m.pointerMoved(x: x0, time: 1))
        XCTAssertFalse(m.pointerMoved(x: x0 + 1, time: 1.01))
        XCTAssertEqual(m.state(at: 1.1).pillLayers, 2)
        XCTAssertFalse(m.state(at: 1.1).lifted)
        XCTAssertFalse(m.state(at: 1.1).animating)
        XCTAssertTrue(m.pointerMoved(x: x2, time: 1.2))
        XCTAssertEqual(m.state(at: 1.3).pillLayers, 1)
        m.mouseDown(x: x2, time: 2)
        XCTAssertEqual(m.state(at: 2.5).pillLayers, 1)
        m.mouseUp(x: x2, time: 3)
        XCTAssertEqual(m.state(at: 4).pillLayers, 2)
        XCTAssertTrue(m.pointerExited(time: 4.1))
        XCTAssertEqual(m.state(at: 4.2).pillLayers, 1)
        m.mouseDown(x: x2, time: 5)
        XCTAssertEqual(m.state(at: 5.5).pillLayers, 2)
        m.mouseUp(x: x2, time: 6)
        XCTAssertEqual(m.state(at: 7).pillLayers, 1)
    }

    func testDragTracksThePointerAndPicksTheSegmentUnderTheLens() {
        let l = MetalGlassSegmentedLayout(labels: ["One", "Two", "Three"], advances: [24, 25, 36], size: .extraLarge)
        let m = MetalGlassSegmentedLens(layout: l, selected: 0)
        let x0 = Double(l.pillFrames[0].midX), x2 = Double(l.pillFrames[2].midX)
        m.mouseDown(x: x0, time: 0)
        for i in 1...20 { m.mouseDragged(x: x0 + (x2 - x0) * Double(i) / 20, time: 0.3 + Double(i) * 0.01) }
        XCTAssertEqual(m.state(at: 0.52).rect.midX, l.lifted(l.pillFrames[0]).midX + x2 - x0, accuracy: 1)
        m.mouseUp(x: x2, time: 0.55)
        XCTAssertEqual(m.state(at: 3).selected, 2)
    }

    func testSteppedSpringClockReadsTheMiddleOfEach300HzStep() {
        var v = MetalGlassSpringValue(0, spring: .move)
        v.retarget(10, spring: .move, at: 1, quantum: 1.0 / 300)
        var c = MetalGlassSpringValue(0, spring: .move)
        c.retarget(10, spring: .move, at: 1)
        XCTAssertEqual(v.value(at: 1.001), c.value(at: 1 + 0.5 / 300), accuracy: 1e-12)
        XCTAssertEqual(v.value(at: 1.003), c.value(at: 1 + 0.5 / 300), accuracy: 1e-12)
        XCTAssertEqual(v.value(at: 1.004), c.value(at: 1 + 1.5 / 300), accuracy: 1e-12)
        let mid = v.value(at: 1.05)
        v.retarget(0, spring: .move, at: 1.05, quantum: 1.0 / 300)
        XCTAssertEqual(v.value(at: 1.05), c.value(at: 1.05), accuracy: 1e-12)
        XCTAssertNotEqual(mid, c.value(at: 1.05))
    }

    func testDragStretchesTheLensAboutItsLeadingSideAndReleasesFromRest() {
        let l = MetalGlassSegmentedLayout(labels: ["One", "Two", "Three"], advances: [24, 25, 36], size: .extraLarge)
        let m = MetalGlassSegmentedLens(layout: l, selected: 0)
        m.mouseDown(x: 30, time: 0)
        XCTAssertFalse(m.state(at: 0.3).clonesGrouped)
        var widest = 1.0
        var t = 0.3
        while t < 0.5 {
            m.mouseDragged(x: 30 + (t - 0.3) * 600, time: t)
            let st = m.state(at: t + 0.004)
            widest = max(widest, Double(st.lensScale.width))
            XCTAssertTrue(st.clonesGrouped)
            t += 1.0 / 120
        }
        XCTAssertGreaterThan(widest, 1.05)
        let st = m.state(at: 0.5)
        XCTAssertLessThan(Double(st.lensScale.height), 1)
        m.mouseUp(x: 150, time: 0.5)
        let rest = m.state(at: 2)
        XCTAssertEqual(Double(rest.lensScale.width), 1)
        XCTAssertFalse(rest.lifted)
        XCTAssertFalse(rest.clonesGrouped)
        XCTAssertEqual(rest.selected, 2)
    }

    func testThePressedFrameMovesTheOtherWayBelowExtraLarge() {
        for (size, sign) in [(MetalGlassSegmentSize.extraLarge, 1.0), (.large, -1), (.regular, -1)] {
            let l = MetalGlassSegmentedLayout(labels: ["One", "Two", "Three"], advances: [24, 25, 36], size: size)
            func shift(_ i: Int, _ selected: Int) -> [Double] {
                let r = l.pressedFrame(i, selected: selected), f = l.pillFrames[i]
                return [Double(r.minX - f.minX), Double(r.maxX - f.maxX)]
            }
            let xl = size == .extraLarge
            XCTAssertEqual(shift(1, 0), [sign, 0])
            XCTAssertEqual(shift(2, 0), [sign, xl ? 2 : 0])
            XCTAssertEqual(shift(0, 1), [-sign, 0])
            XCTAssertEqual(shift(2, 1), [0, xl ? 2 : 0])
            XCTAssertEqual(shift(0, 2), [-sign, xl ? -2 : 0])
            XCTAssertEqual(shift(1, 2), [0, xl ? -2 : 0])
            XCTAssertEqual(shift(1, 1), [0, 0])
        }
    }

    func testTransactionsCountDeliveredFrames() throws {
        let all = (0..<20).map { 1 + Double($0) * 0.00625 }
        func start(without lost: Set<Int>) throws -> Double {
            let grid = try XCTUnwrap(MetalGlassSegmentedLens.FrameGrid(targets: all.enumerated().filter { !lost.contains($0.offset) }.map(\.element)))
            return grid.deliveredTarget(after: all[4] + 0.0006, frames: 2)
        }
        XCTAssertEqual(try start(without: []), all[7], accuracy: 1e-9)
        XCTAssertEqual(try start(without: [6]), all[8], accuracy: 1e-9)
        XCTAssertEqual(try start(without: [6, 7]), all[9], accuracy: 1e-9)
        XCTAssertEqual(try start(without: [9]), all[7], accuracy: 1e-9)
        XCTAssertEqual(try start(without: [5]), all[7], accuracy: 1e-9)
    }

    func testDragStretchScalesThePressedSlotByOneAmount() {
        for (size, height) in [(MetalGlassSegmentSize.extraLarge, 36.0), (.large, 28), (.regular, 25)] {
            let l = MetalGlassSegmentedLayout(labels: ["One", "Two", "Three"], advances: [24, 25, 36], size: size)
            let m = MetalGlassSegmentedLens(layout: l, selected: 1)
            let x = Double(l.pillFrames[1].midX), slot = l.slotFrame(1), rest = l.lifted(l.pillFrames[1])
            m.mouseDown(x: x, time: 0)
            _ = m.state(at: 0.5)
            var widest = 0.0
            for i in 1...10 {
                let t = 0.5 + Double(i) * 0.00625
                m.mouseDragged(x: x + Double(i) * 2, time: t)
                let st = m.state(at: t + 0.002)
                let dx = Double(st.lensScale.width - 1) * Double(slot.width), dy = Double(1 - st.lensScale.height) * height
                XCTAssertEqual(dx, dy, accuracy: 1e-9)
                widest = max(widest, dx)
                let right = Double(st.rect.minX) + Double(slot.maxX - rest.minX) * Double(st.lensScale.width)
                XCTAssertEqual(right, Double(slot.maxX) + Double(i) * 2, accuracy: 0.3)
            }
            XCTAssertGreaterThan(widest, 0.5)
            XCTAssertLessThan(widest, 4.3)
        }
    }

    func testDragCentreSnapsToHalfPointsAndClampsHardToTheEndSegments() {
        let l = MetalGlassSegmentedLayout(labels: ["One", "Two", "Three"], advances: [24, 25, 36], size: .extraLarge)
        let m = MetalGlassSegmentedLens(layout: l, selected: 0)
        m.stretchEnabled = false
        m.mouseDown(x: 30, time: 0)
        m.mouseDragged(x: l.controlSize.width + 9, time: 0.4)
        let st = m.state(at: 0.41)
        let hi = l.lifted(l.pressedFrame(l.count - 1, selected: 0)).maxX
        XCTAssertEqual(Double(st.rect.maxX), Double(hi), accuracy: 0.05)
    }

    func testPressGlowLevelsAndScale() {
        XCTAssertEqual(MetalGlassPress.pressedScale(width: 44, height: 44), 1 + 2.5 / 44, accuracy: 1e-12)
        XCTAssertEqual(MetalGlassPress.glowLevels(width: 151.5).little, 0.1132, accuracy: 1e-12)
        var p = MetalGlassPress(width: 200, height: 60)
        p.press(at: CGPoint(x: 100, y: 30), time: 1)
        XCTAssertEqual(p.state(at: 1.001).scale, 1)
        XCTAssertGreaterThan(p.state(at: 1.2).scale, 1.005)
        XCTAssertGreaterThan(p.state(at: 1.2).glowOpacity, 0)
        p.endPress(at: CGPoint(x: 100, y: 30), time: 1.3)
        XCTAssertFalse(p.state(at: 4).active)
    }

    func testTintRuleMatchesTheClosedForm() {
        let m = MetalGlassTintRule.matrix(color: [1, 0.219608, 0.235294, 1], dark: false, clear: false)
        XCTAssertEqual(m[18], 1)
        XCTAssertEqual(m[0] / m[1], 0.2126 / 0.7152, accuracy: 1e-9)
        let gray = MetalGlassTintRule.matrix(color: [0.5, 0.5, 0.5, 1], dark: false, clear: false)
        XCTAssertEqual(gray[1], 0)
        XCTAssertEqual(gray[0], gray[6])
        let nonKey = MetalGlassTintRule.matrix(color: [0.2, 0.78, 0.35, 1], dark: true, clear: false, keyWindow: false)
        XCTAssertEqual(nonKey[4], 0.1)
        XCTAssertEqual(MetalGlassControlScenes.names.count, 13)
        XCTAssertEqual(MetalGlassControlScenes.scene("xl_light_key")?.elements.first?.frame[3], 36)
        XCTAssertNotNil(MetalGlassControlScenes.scene("lens")?.foreground)
    }
}
