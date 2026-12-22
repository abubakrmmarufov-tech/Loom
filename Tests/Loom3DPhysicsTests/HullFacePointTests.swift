@testable import Loom3DPhysics
import XCTest

final class HullFacePointTests: XCTestCase {
    private func corners() -> [V3] {
        var out: [V3] = []
        for x: Float in [-1, 1] { for y: Float in [-1, 1] { for z: Float in [-1, 1] { out.append(V3(x, y, z)) } } }
        return out
    }

    func testPointsInsideAFaceDoNotNotchTheHull() throws {
        let inner: [[V3]] = [
            [V3(0, 1, 0)],
            [V3(0.3, -1, 0.2)],
            [V3(1, 0.5, 0.5)],
            [V3(0, 1, 0), V3(0.5, 1, 0.5), V3(-0.4, 1, 0.1), V3(0.3, -1, 0.2), V3(-1, 0, 0), V3(0.2, -0.6, 1)],
        ]
        for points in inner {
            for input in [points + corners(), corners() + points] {
                let hull = try XCTUnwrap(P3HullBuilder.hull(input))
                XCTAssertEqual(hull.verts.count, 8)
                XCTAssertEqual(hull.faces.map(\.count), [4, 4, 4, 4, 4, 4])
                XCTAssertEqual(hull.edges.count, 12)
                let mass = P3HullBuilder.mass(hull, density: 1)
                XCTAssertEqual(mass.mass, 8, accuracy: 1e-3)
                XCTAssertEqual(len3(mass.center), 0, accuracy: 1e-3)
            }
        }
    }

    func testAPointInsideATriangularFaceIsDropped() throws {
        let hull = try XCTUnwrap(P3HullBuilder.hull([V3(0.25, 0, 0.25), V3(0, 0, 0), V3(1, 0, 0), V3(0, 1, 0), V3(0, 0, 1)]))
        XCTAssertEqual(hull.verts.count, 4)
        XCTAssertEqual(hull.edges.count, 6)
        XCTAssertEqual(P3HullBuilder.mass(hull, density: 6).mass, 1, accuracy: 1e-3)
    }

    func testABoxRestsOnAHullWithAPointInsideItsTopFace() {
        var def = P3WorldDef()
        def.workers = 1
        let world = P3World(def)
        world.watchdog.enabled = false
        let ground = world.createBody(P3BodyDef(type: .static))
        world.addShape(ground, .hull(points: [V3(0, 1, 0)] + corners()))
        let box = world.createBody(P3BodyDef(type: .dynamic, position: V3(-0.6, 1.1, -0.2)))
        world.addShape(box, .box(halfExtents: V3(repeating: 0.1)))
        for _ in 0..<60 { world.step(1 / 60) }
        XCTAssertEqual(world.position(box).y, 1.1, accuracy: 0.02)
    }
}
