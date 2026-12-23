import Foundation
import XCTest
import LoomCoreAnimation

final class ResidualCurveTests: XCTestCase {
    func testBezierHoldsItsEndsAndTheLinearDiagonal() {
        XCTAssertEqual(LoomResidualCurve.bezier(-1, 0.42, 0, 0.58, 1), 0)
        XCTAssertEqual(LoomResidualCurve.bezier(2, 0.42, 0, 0.58, 1), 1)
        XCTAssertEqual(LoomResidualCurve.bezier(0.5, 0.42, 0, 0.58, 1), 0.5, accuracy: 1e-6)
        for x in stride(from: 0.1, through: 0.9, by: 0.1) {
            XCTAssertEqual(LoomResidualCurve.bezier(x, 1.0 / 3, 1.0 / 3, 2.0 / 3, 2.0 / 3), x, accuracy: 1e-6)
        }
    }

    func testSpringSolvesItsEquationOfMotion() {
        let m = 1.0, k = 170.0, v0 = 3.0, h = 1e-4
        for c in [12.0, 2 * k.squareRoot()] {
            let left = { (t: Double) in 1 - LoomResidualCurve.spring(mass: m, stiffness: k, damping: c, velocity: v0, at: t) }
            XCTAssertEqual(left(0), 1, accuracy: 1e-12)
            XCTAssertEqual((left(h) - left(0)) / h, -v0, accuracy: 0.05)
            for t in [0.05, 0.2, 0.5] {
                let speed = (left(t + h) - left(t - h)) / (2 * h)
                let acceleration = (left(t + h) - 2 * left(t) + left(t - h)) / (h * h)
                XCTAssertEqual(m * acceleration + c * speed + k * left(t), 0, accuracy: 1e-2)
            }
        }
    }

    func testSpringWithoutMassOrStiffnessIsSettled() {
        XCTAssertEqual(LoomResidualCurve.spring(mass: 0, stiffness: 170, damping: 12, velocity: 0, at: 0.1), 1)
        XCTAssertEqual(LoomResidualCurve.spring(mass: 1, stiffness: 0, damping: 12, velocity: 0, at: 0.1), 1)
    }
}
