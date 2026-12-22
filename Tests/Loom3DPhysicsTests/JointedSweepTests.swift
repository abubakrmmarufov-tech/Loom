import XCTest
import LoomSIMD
@testable import Loom3DPhysics

final class JointedSweepTests: XCTestCase {
    private func distanceAfterOneStep(collideConnected: Bool?) -> Float {
        let world = P3World(P3WorldDef(gravity: .zero))
        let wall = world.createBody(P3BodyDef(type: .static))
        world.addShape(wall, .box(halfExtents: V3(0.1, 1, 1)))
        let bead = world.createBody(P3BodyDef(position: V3(-0.6, 0, 0)))
        world.addShape(bead, .sphere(radius: 0.1))
        if let collideConnected {
            var rail = P3JointDef(type: .slider, bodyA: wall, bodyB: bead)
            rail.worldAxis = V3(1, 0, 0)
            rail.collideConnected = collideConnected
            XCTAssertGreaterThanOrEqual(world.createJoint(rail), 0)
        }
        world.setLinearVelocity(bead, V3(60, 0, 0))
        world.step(1 / 60)
        return world.position(bead).x
    }

    func testFastBodyPassesTheBodyItsJointKeepsItFromTouching() {
        XCTAssertEqual(distanceAfterOneStep(collideConnected: false), 0.4, accuracy: 0.01)
    }

    func testFastBodyStillStopsAtBodiesItCollidesWith() {
        XCTAssertEqual(distanceAfterOneStep(collideConnected: nil), -0.2, accuracy: 0.02)
        XCTAssertEqual(distanceAfterOneStep(collideConnected: true), -0.2, accuracy: 0.02)
    }
}
