import XCTest
import LoomSIMD
@testable import Loom3DPhysics

final class HingeOrientationTests: XCTestCase {
    private func makeHinge(limit: Float?) -> (world: P3World, arm: Int32, joint: Int32) {
        var definition = P3WorldDef()
        definition.gravity = .zero
        let world = P3World(definition)
        world.watchdog.enabled = false
        let anchor = world.createBody(P3BodyDef(type: .static))
        let arm = world.createBody(P3BodyDef(type: .dynamic))
        world.addShape(arm, .box(halfExtents: V3(1, 0.1, 0.1)))
        var hinge = P3JointDef(type: .hinge, bodyA: anchor, bodyB: arm)
        hinge.worldAxis = V3(0, 0, 1)
        if let limit {
            hinge.enableLimit = true
            hinge.lower = -limit
            hinge.upper = limit
        }
        return (world, arm, world.createJoint(hinge))
    }

    private func turn(_ angle: Float, opposite: Bool) -> Quat {
        let rotation = simd_quatf(angle: angle, axis: V3(0, 0, 1))
        return opposite ? Quat(vector: -rotation.vector) : rotation
    }

    func testHingeStaysAtRestInsideItsLimitsForBothQuaternionSigns() {
        for opposite in [false, true] {
            let (world, arm, joint) = makeHinge(limit: 0.5)
            world.setTransform(arm, position: .zero, rotation: turn(0.2, opposite: opposite))
            XCTAssertEqual(world.hingeAngle(joint), 0.2, accuracy: 1e-4)
            for _ in 0..<30 { world.step(1 / 60) }
            XCTAssertEqual(world.hingeAngle(joint), 0.2, accuracy: 1e-3)
            XCTAssertLessThan(simd_length(world.angularVelocity(arm)), 1e-3)
        }
    }

    func testHingeAngleDoesNotDependOnEarlierOrientations() {
        for limit in [nil, 1.5] as [Float?] {
            let (world, arm, joint) = makeHinge(limit: limit)
            for opposite in [false, true, false] {
                for angle in [3, -0.2, 1, -1, 3, -1] as [Float] {
                    world.setTransform(arm, position: .zero, rotation: turn(angle, opposite: opposite))
                    XCTAssertEqual(world.hingeAngle(joint), angle, accuracy: 1e-4)
                }
            }
        }
    }

    func testHalfTurnLimitsChooseTheirOwnSide() {
        let (world, arm, _) = makeHinge(limit: nil)
        var hinge = P3JointDef(type: .hinge, bodyA: world.createBody(P3BodyDef(type: .static)), bodyB: arm)
        hinge.worldAxis = V3(0, 0, 1)
        hinge.enableLimit = true
        hinge.lower = -.pi
        hinge.upper = 0
        let joint = world.createJoint(hinge)
        for opposite in [false, true] {
            world.setTransform(arm, position: .zero, rotation: turn(.pi / 2, opposite: opposite))
            XCTAssertEqual(world.hingeAngle(joint), .pi / 2, accuracy: 1e-4)
            world.setTransform(arm, position: .zero, rotation: Quat(ix: 0, iy: 0, iz: opposite ? 1 : -1, r: 0))
            XCTAssertEqual(world.hingeAngle(joint), -.pi, accuracy: 1e-4)
        }
    }

    func testReferenceOrientationReadsZeroOutsideTheLimits() {
        let (world, arm, _) = makeHinge(limit: nil)
        var hinge = P3JointDef(type: .hinge, bodyA: world.createBody(P3BodyDef(type: .static)), bodyB: arm)
        hinge.worldAxis = V3(0, 0, 1)
        hinge.enableLimit = true
        hinge.lower = -2 * .pi
        hinge.upper = -0.5
        let joint = world.createJoint(hinge)
        for opposite in [false, true] {
            world.setTransform(arm, position: .zero, rotation: turn(-1, opposite: opposite))
            XCTAssertEqual(world.hingeAngle(joint), -1, accuracy: 1e-4)
            world.setTransform(arm, position: .zero, rotation: turn(-6.28, opposite: opposite))
            XCTAssertEqual(world.hingeAngle(joint), -6.28, accuracy: 1e-4)
            world.setTransform(arm, position: .zero, rotation: turn(0, opposite: opposite))
            XCTAssertEqual(world.hingeAngle(joint), 0, accuracy: 1e-4)
        }
    }

    func testHalfATurnReadsTheSameForBothQuaternionSigns() {
        for limit in [nil, 0.5] as [Float?] {
            let angles = ([1, -1] as [Float]).map { z -> Float in
                let (world, arm, joint) = makeHinge(limit: limit)
                world.setTransform(arm, position: .zero, rotation: Quat(ix: 0, iy: 0, iz: z, r: 0))
                return world.hingeAngle(joint)
            }
            XCTAssertEqual(abs(angles[0]), .pi, accuracy: 1e-4)
            XCTAssertEqual(angles[0], angles[1], accuracy: 1e-4)
        }
    }

    func testSignOnlyTeleportKeepsAnAccumulatedTurn() {
        let (world, arm, joint) = makeHinge(limit: nil)
        world.setAngularVelocity(arm, V3(0, 0, 3.5))
        for _ in 0..<60 { world.step(1 / 60) }
        let angle = world.hingeAngle(joint)
        XCTAssertGreaterThan(angle, .pi)
        world.setTransform(arm, position: world.position(arm), rotation: Quat(vector: -world.rotation(arm).vector))
        XCTAssertEqual(world.hingeAngle(joint), angle, accuracy: 1e-4)
        for _ in 0..<8 {
            world.setTransform(arm, position: .zero, rotation: world.rotation(arm))
            XCTAssertEqual(world.hingeAngle(joint), angle, accuracy: 1e-4)
        }
    }

    func testHingesOnOneBodyChooseTheirTurnsIndependently() {
        let (world, arm, joint) = makeHinge(limit: nil)
        var hinge = P3JointDef(type: .hinge, bodyA: world.createBody(P3BodyDef(type: .static)), bodyB: arm)
        hinge.worldAxis = V3(0, 0, 1)
        hinge.enableLimit = true
        hinge.lower = -2
        hinge.upper = 4
        let wide = world.createJoint(hinge)
        for opposite in [false, true] {
            world.setTransform(arm, position: .zero, rotation: turn(3.5, opposite: opposite))
            XCTAssertEqual(world.hingeAngle(joint), 3.5 - 2 * .pi, accuracy: 1e-4)
            XCTAssertEqual(world.hingeAngle(wide), 3.5, accuracy: 1e-4)
            world.setTransform(arm, position: .zero, rotation: turn(-2, opposite: opposite))
            XCTAssertEqual(world.hingeAngle(joint), -2, accuracy: 1e-4)
            XCTAssertEqual(world.hingeAngle(wide), -2, accuracy: 1e-4)
        }
    }
}
