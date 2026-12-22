import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class TransitionSideCurveTests: XCTestCase {
    private func make(_ transition: String, animation: String = ".animation(duration: 0.25, curve: \"easeOut\")") throws -> LoomView {
        let view = LoomView(document: try LoomCompiler.compile("""
        state shown = false
        ZStack(alignment: .topLeading) {
            Rect().frame(width: 40, height: 40).fill(.red)
            if shown {
                Rect().frame(width: 40, height: 40).fill(.blue).transition("\(transition)")\(animation).id("overlay")
            }
        }
        """), frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        view.trust = .app
        view.structuralAnimation = 0
        view.updateNow()
        return view
    }

    private func appear(_ view: LoomView) throws -> CABasicAnimation {
        view.runtime.set("shown", .bool(true))
        view.updateNow()
        let layer = try XCTUnwrap(view.element(id: "overlay")?.renderObject as? LoomLayer)
        return try XCTUnwrap(layer.animation(forKey: "appear") as? CABasicAnimation)
    }

    private func retire(_ view: LoomView) throws -> CABasicAnimation {
        view.runtime.set("shown", .bool(true))
        view.updateNow()
        let layer = try XCTUnwrap(view.element(id: "overlay")?.renderObject as? LoomLayer)
        view.runtime.set("shown", .bool(false))
        view.updateNow()
        return try XCTUnwrap(layer.animation(forKey: "retire") as? CABasicAnimation)
    }

    func testTheSideParsesItsDurationAndCurve() {
        let plain = Renderer.timed("fade/0.25")
        XCTAssertEqual(plain.kind, "fade")
        XCTAssertEqual(plain.duration, 0.25)
        XCTAssertNil(plain.curve)
        let curved = Renderer.timed("fade/0.3/spring")
        XCTAssertEqual(curved.kind, "fade")
        XCTAssertEqual(curved.duration, 0.3)
        XCTAssertEqual(curved.curve, "spring")
        XCTAssertNil(Renderer.timed("fade/0.3/bogus").curve)
        XCTAssertEqual(Renderer.timed("fade/0.3/bogus").duration, 0.3)
        XCTAssertEqual(Renderer.timed("grow@0.9/0.2/easeOut").kind, "grow@0.9")
        XCTAssertNil(Renderer.timed("fade").duration)
    }

    func testTheCurveIsReadBeforeTheBlurSuffix() {
        XCTAssertEqual(Renderer.sideCurve("fade/0.4/easeIn+blur6"), "easeIn")
        XCTAssertNil(Renderer.sideCurve("fade/0.4+blur6/0.15"))
        XCTAssertNil(Renderer.sideCurve("fade"))
    }

    func testASideWithoutACurveKeepsTheOwnersTimingAndTheDefaultForItsDuration() throws {
        let view = try make("fade|fade")
        let out = try retire(view)
        XCTAssertEqual(out.duration, 0.25)
        XCTAssertEqual(out.timingFunction, CAMediaTimingFunction(name: .easeOut))
        let timed = try make("fade|fade/0.4")
        let timedOut = try retire(timed)
        XCTAssertEqual(timedOut.duration, 0.4)
        XCTAssertEqual(timedOut.timingFunction, CAMediaTimingFunction(name: .easeInEaseOut))
    }

    func testTheExitSideTakesItsOwnCurve() throws {
        let view = try make("fade/0.25/easeOut|fade/0.4/easeIn")
        let out = try retire(view)
        XCTAssertFalse(out is CASpringAnimation)
        XCTAssertEqual(out.duration, 0.4)
        XCTAssertEqual(out.timingFunction, CAMediaTimingFunction(name: .easeIn))
        XCTAssertEqual(out.toValue as? Float, 0)
    }

    func testTheExitSideSpringPlaysTheOverdampedSpringInTheSideDuration() throws {
        let view = try make("fade/0.25/easeOut|fade/0.25/spring")
        let out = try retire(view)
        let spring = try XCTUnwrap(out as? CASpringAnimation)
        XCTAssertEqual(spring.mass, 3)
        XCTAssertEqual(spring.stiffness, 1000)
        XCTAssertEqual(spring.damping, 500)
        XCTAssertEqual(spring.duration, 0.5)
        XCTAssertEqual(Double(spring.speed), 2, accuracy: 0.001)
        XCTAssertEqual(spring.keyPath, "opacity")
        XCTAssertEqual(spring.toValue as? Float, 0)
    }

    func testTheAppearSideTakesItsOwnCurveBeforeTheViewsAnimation() throws {
        let view = try make("fade/0.3/linear|fade/0.25/spring")
        let a = try appear(view)
        XCTAssertFalse(a is CASpringAnimation)
        XCTAssertEqual(a.duration, 0.3)
        XCTAssertEqual(a.timingFunction, CAMediaTimingFunction(name: .linear))
        XCTAssertEqual(a.fromValue as? Float, 0)
    }

    func testTheAppearSideKeepsTheViewsCurveWithoutItsOwn() throws {
        let view = try make("fade|fade/0.25/spring")
        let a = try appear(view)
        XCTAssertEqual(a.duration, 0.25)
        XCTAssertEqual(a.timingFunction, CAMediaTimingFunction(name: .easeOut))
    }

    func testASideWithoutACurveKeepsTheViewsCubicBezier() throws {
        let view = try make("fade|fade", animation: ".animation(duration: 0.25, curve: cubicBezier(0.5, 0, 0.25, 1))")
        let out = try retire(view)
        let timing = try XCTUnwrap(out.timingFunction)
        var first: [Float] = [0, 0], second: [Float] = [0, 0]
        timing.getControlPoint(at: 1, values: &first)
        timing.getControlPoint(at: 2, values: &second)
        XCTAssertEqual(first, [0.5, 0])
        XCTAssertEqual(second, [0.25, 1])
    }
}
