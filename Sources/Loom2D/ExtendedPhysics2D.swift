import Foundation
import LoomCore
import LoomSIMD

protocol PhysicsBodyLayer: AnyObject {
    var opacity: Float { get set }
}

extension LoomPhysicsPlugin {
    func eventID(_ body: Int32) -> String {
        if let i = byBody[body] { return bodies[i].element.style.id }
        if let t = game.tileBodies[body], t < game.tilemaps.count { return game.tilemaps[t].element?.style.id ?? "" }
        return ""
    }

    func reportsContact(_ a: Int32, _ b: Int32) -> Bool {
        guard !eventPairs.isEmpty else { return true }
        let ca = byBody[a].map { bodies[$0].category } ?? 1, cb = byBody[b].map { bodies[$0].category } ?? 1
        return LoomPhysicsMaterial.pairMatches(eventPairs, ca, cb)
    }

    func fieldAcceleration(_ point: SIMD3<Float>, velocity: SIMD3<Float>, gravity: SIMD3<Float>, category: UInt32) -> SIMD3<Float> {
        fields.reduce(.zero) { $0 + $1.acceleration(at: point, velocity: velocity, gravity: gravity, category: category) }
    }

    func applyFields() {
        let s = config.scale
        for b in bodies where world.bodyType(b.id) == .dynamic && world.isAwake(b.id) {
            let p = world.position(b.id) * s, v = world.linearVelocity(b.id) * s, g = world.gravity * (s * b.gravityScale)
            let a = fieldAcceleration(SIMD3(p.x, p.y, 0), velocity: SIMD3(v.x, v.y, 0), gravity: SIMD3(g.x, g.y, 0), category: b.category)
            if simd_length_squared(a) > 0.0001 { world.applyForce(b.id, V2(a.x, a.y) * (world.mass(b.id) / s)) }
        }
    }

    func collectPhysicsNotes(_ notes: inout [(String, [Value])]) {
        func append(_ event: String, _ args: @autoclosure () -> [Value]) {
            if notes.count < Self.maxEventsPerFrame && handlers.contains(event) { notes.append((event, args())) }
        }
        if handlers.contains("physicsContactEnd") {
            for event in world.contactEndEvents where reportsContact(event.bodyA, event.bodyB) {
                append("physicsContactEnd", [.string(eventID(event.bodyA)), .string(eventID(event.bodyB))])
            }
        }
        if handlers.contains("physicsSensorExit") || handlers.contains("physicsSensorEnter") {
            for (name, list) in [("physicsSensorEnter", world.sensorBeginEventsList), ("physicsSensorExit", world.sensorEndEventsList)] {
                for event in list {
                    let first = world.isSensor(event.shapeA)
                    let sensor = tileSensorID(first ? event.shapeA : event.shapeB, first ? event.bodyA : event.bodyB) ?? eventID(first ? event.bodyA : event.bodyB)
                    append(name, [.string(sensor), .string(eventID(first ? event.bodyB : event.bodyA))])
                }
            }
        }
        if handlers.contains("physicsContactBegin") {
            for event in world.contactBeginEvents where reportsContact(event.bodyA, event.bodyB) {
                append("physicsContactBegin", [.string(eventID(event.bodyA)), .string(eventID(event.bodyB)), .double(Double(world.contactImpulse(event)))])
            }
        }
        if handlers.contains("physicsContactImpulse") || hasBreakableBodies {
            var broken: [Int32: Float] = [:]
            world.visitContactImpulses { a, b, impulse in
                if reportsContact(a, b) { append("physicsContactImpulse", [.string(eventID(a)), .string(eventID(b)), .double(Double(impulse))]) }
                for id in [a, b] {
                    guard let i = byBody[id], bodies[i].breakImpulse > 0, impulse >= bodies[i].breakImpulse else { continue }
                    broken[id] = max(broken[id] ?? 0, impulse)
                }
            }
            for (id, impulse) in broken.sorted(by: { $0.key < $1.key }) {
                guard let i = byBody[id] else { continue }
                let element = bodies[i].element
                append("physicsBreak", [.string(element.style.id), .string("body"), .double(Double(impulse))])
                brokenBodies[ObjectIdentifier(element)] = element.style.body
                remove(at: i)
                (element.renderObject as? PhysicsBodyLayer)?.opacity = 0
            }
        }
        if handlers.contains("physicsWake") || handlers.contains("physicsSleep") {
            for i in bodies.indices where bodies[i].dynamic {
                let now = world.isAwake(bodies[i].id)
                if now != bodies[i].awakeLast {
                    append(now ? "physicsWake" : "physicsSleep", [.string(bodies[i].element.style.id)])
                    bodies[i].awakeLast = now
                }
            }
        }
        if hasBreakableJoints {
            for i in records.indices.reversed() where records[i].breakImpulse > 0 {
                let record = records[i]
                let impulse = record.joints.map { world.jointImpulse($0) }.max() ?? record.coupling?.impulse ?? 0
                if impulse >= record.breakImpulse {
                    append("physicsBreak", [.string(eventID(record.owner)), .string("joint"), .double(Double(impulse))])
                    if let owner = byBody[record.owner] { bodies[owner].brokenJoints.insert(record.slot) }
                    destroy(at: i)
                }
            }
        }
    }

    func wakeDeformables() {
        for model in deformables where model.body.sleeping {
            queueDeformableWake(model)
            model.body.wake()
        }
    }

    func queueDeformableWake(_ model: P2Deformable) {
        guard handlers.contains("physicsWake"), pendingPhysicsNotes.count < Self.maxEventsPerFrame else { return }
        pendingPhysicsNotes.append(("physicsWake", [.string(model.element?.style.id ?? "")]))
    }

    func performDeformable(_ name: String, _ args: [Value]) -> Bool {
        guard !deformables.isEmpty, let id = args.first?.asString,
              let model = deformables.first(where: { $0.element?.style.id == id }),
              ["p2d.push", "p2d.velocity", "p2d.place"].contains(name), args.count >= 3 else { return false }
        let p = SIMD3(clamp(args[1], 0, -100_000...100_000), clamp(args[2], 0, -100_000...100_000), 0)
        if model.body.sleeping { queueDeformableWake(model) }
        if name == "p2d.place" {
            model.body.move(by: p - model.body.center)
        } else {
            model.body.kick(p, replacing: name == "p2d.velocity")
        }
        model.dirty = true
        return true
    }

    func queryExtended(_ name: String, _ args: [Value]) -> Value? {
        func number(_ i: Int) -> Float? {
            guard let v = args.finiteFloat(at: i), abs(v) <= 100_000 else { return nil }
            return v
        }
        switch name {
        case "p2d.body":
            guard let id = args.first?.asString, let model = deformables.first(where: { $0.element?.style.id == id }) else { return nil }
            let p = model.body.center
            return .record(["x": .double(Double(p.x)), "y": .double(Double(p.y)), "measure": .double(Double(model.body.measure)),
                            "restMeasure": .double(Double(model.body.restMeasure)), "sleeping": .bool(model.body.sleeping)])
        case "p2d.pointQuery":
            guard !deformables.isEmpty, let x = number(0), let y = number(1),
                  let id = hitDeformable(SIMD3(x, y, 0))?.element?.style.id else { return nil }
            return .string(id)
        case "p2d.regionQuery":
            guard let x = number(0), let y = number(1), let x2 = number(2), let y2 = number(3) else { return Value.null }
            var result = world.region(V2(x, y) / config.scale, V2(x2, y2) / config.scale).map(eventID).filter { !$0.isEmpty }
            let bounds = CGRect(x: CGFloat(min(x, x2)), y: CGFloat(min(y, y2)), width: CGFloat(abs(x2 - x)), height: CGFloat(abs(y2 - y)))
            for model in deformables {
                if let id = model.element?.style.id, !id.isEmpty, model.drawing.path?.boundingBox.intersects(bounds) == true { result.append(id) }
            }
            return .list(Set(result).sorted().prefix(64).map(Value.string))
        default:
            return nil
        }
    }
}

struct P2Coupling {
    enum Kind { case gear, pulley(V2, V2) }
    var kind: Kind
    var ratio: Float
    var reference: Float
    var angleA: Float = 0
    var angleB: Float = 0
    var impulse: Float = 0
}

extension LoomPhysicsPlugin {
    func solveCouplings(_ h: Float) {
        for i in records.indices {
            guard var c = records[i].coupling else { continue }
            let a = records[i].target, b = records[i].owner
            guard world.isAwake(a) || world.isAwake(b) else { continue }
            switch c.kind {
            case .gear:
                let a1 = world.angle(a), b1 = world.angle(b)
                let tau = 2 * Float.pi
                c.reference += (a1 - c.angleA).remainder(dividingBy: tau) + c.ratio * (b1 - c.angleB).remainder(dividingBy: tau)
                (c.angleA, c.angleB) = (a1, b1)
                let ia = world.inertia(a), ib = world.inertia(b)
                let weight = (ia > 0 ? 1 / ia : 0) + (ib > 0 ? c.ratio * c.ratio / ib : 0)
                guard weight > 0 else { continue }
                let speed = world.angularVelocity(a) + c.ratio * world.angularVelocity(b)
                let impulse = -(speed + min(max(c.reference * 0.16 / h, -20), 20)) / weight
                world.applyAngularImpulse(a, impulse)
                world.applyAngularImpulse(b, impulse * c.ratio)
                c.impulse = abs(impulse)
            case let .pulley(guideA, guideB):
                let da = world.position(a) - guideA, db = world.position(b) - guideB
                let la = length(da), lb = length(db)
                guard la > 0.001, lb > 0.001 else { continue }
                let ua = da / la, ub = db / lb
                let ma = world.mass(a), mb = world.mass(b)
                let weight = (ma > 0 ? 1 / ma : 0) + (mb > 0 ? c.ratio * c.ratio / mb : 0)
                guard weight > 0 else { continue }
                let speed = dot(world.linearVelocity(a), ua) + c.ratio * dot(world.linearVelocity(b), ub)
                let error = la + c.ratio * lb - c.reference
                let impulse = -(speed + min(max(error * 0.16 / h, -20), 20)) / weight
                world.applyLinearImpulse(a, ua * impulse)
                world.applyLinearImpulse(b, ub * (impulse * c.ratio))
                c.impulse = abs(impulse)
            }
            records[i].coupling = c
        }
    }
}
