import XCTest
import LoomSIMD
@testable import Loom3DPhysics

final class SlowKinematicTests: XCTestCase {
    private func platform(_ world: P3World) -> Int32 {
        let body = world.createBody(P3BodyDef(type: .kinematic))
        world.addShape(body, .box(halfExtents: V3(1, 0.5, 1)))
        return body
    }

    private func run(_ world: P3World, seconds: Int) {
        for _ in 0..<(seconds * 60) { world.step(1 / 60) }
    }

    func testSlowPlatformKeepsMovingWithItsRider() {
        let world = P3World()
        let lift = platform(world)
        let rider = world.createBody(P3BodyDef(position: V3(0, 1, 0)))
        world.addShape(rider, .box(halfExtents: V3(0.5, 0.5, 0.5)))
        world.setLinearVelocity(lift, V3(0, 0.04, 0))
        run(world, seconds: 5)
        XCTAssertEqual(world.position(lift).y, 0.2, accuracy: 0.005)
        XCTAssertEqual(world.position(rider).y, world.position(lift).y + 1, accuracy: 0.03)
    }

    func testSlowTurntableKeepsTurning() {
        let world = P3World()
        let table = platform(world)
        world.setAngularVelocity(table, V3(0, 0.01, 0))
        run(world, seconds: 10)
        XCTAssertEqual(2 * asin(world.rotation(table).imag.y), 0.1, accuracy: 0.002)
        XCTAssertTrue(world.isAwake(table))
    }

    func testMotionTooSmallToMoveThePlatformFallsAsleep() {
        let world = P3World()
        let table = world.createBody(P3BodyDef(type: .kinematic, position: V3(1, 1, 1), rotation: Quat(ix: 0.52786213, iy: 0.287923, iz: 0.5383152, r: 0.59049016)))
        world.addShape(table, .box(halfExtents: V3(1, 0.5, 1)))
        world.setLinearVelocity(table, V3(1e-8, 0, 0))
        world.setAngularVelocity(table, V3(1e-8, 0, 0))
        run(world, seconds: 2)
        XCTAssertFalse(world.isAwake(table))
        XCTAssertTrue(world.isSleeping)
    }

    func testStoppedPlatformFallsAsleep() {
        let world = P3World()
        let lift = platform(world)
        world.setLinearVelocity(lift, V3(0, 0.04, 0))
        run(world, seconds: 2)
        world.setLinearVelocity(lift, .zero)
        run(world, seconds: 2)
        XCTAssertFalse(world.isAwake(lift))
        XCTAssertTrue(world.isSleeping)
    }
}
