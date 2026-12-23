import Foundation
import LoomCore
import LoomUI

extension LoomPhysicsPlugin {
    static func isLetters(_ body: Value) -> Bool {
        guard case let .record(r) = body else { return false }
        return r["letters"]?.isTruthy == true
    }

    public var activeLetterSets: Int { letterSets.count }

    public var letterBodies: Int { letterSets.reduce(0) { $0 + $1.ids.count } }

    func letterSet(_ id: String) -> Int? {
        if let k = letterSets.firstIndex(where: { $0.element.style.id == id }) { return k }
        guard let view, let host = letterHosts.values.first(where: { $0.element.style.id == id }) else { return nil }
        let e = host.element
        guard case let .record(r) = e.style.body, let letters = view.beginLetters(e) else { return nil }
        guard bodies.count + letterBodies + letters.count <= config.maxBodies else {
            letters.end()
            return nil
        }
        let s = config.scale
        let hertz = clamp(r["hertz"], 5, 0.5...30)
        let damping = clamp(r["damping"], 0.55, 0...10)
        let gravityScale = clamp(r["gravityScale"], 1, -100...100)
        let catchAfter = Double(clamp(r["catchAfter"], 1.2, 0...10))
        let collide = r["collide"]?.isTruthy ?? false
        var sd = P2ShapeDef()
        sd.density = clamp(r["density"], 1, 0.001...1000)
        sd.friction = clamp(r["friction"], 0.6, 0...10)
        sd.restitution = clamp(r["restitution"], 0, 0...1.5)
        sd.events = false
        sd.categoryBits = LoomPhysicsPlugin.letterCategory
        sd.maskBits = collide ? ~LoomPhysicsPlugin.letterCategory : 0
        var bd = P2BodyDef(type: .dynamic)
        bd.gravityScale = gravityScale
        bd.linearDamping = clamp(r["linearDamping"], 0, 0...1000)
        bd.angularDamping = clamp(r["angularDamping"], 0.05, 0...1000)
        var ids: [Int32] = []
        var rest: [CGPoint] = []
        ids.reserveCapacity(letters.count)
        rest.reserveCapacity(letters.count)
        for f in letters.frames {
            let c = CGPoint(x: host.origin.x + f.midX, y: host.origin.y + f.midY)
            let p = V2(Float(c.x), Float(c.y)) / s
            bd.position = p
            let id = world.createBody(bd)
            world.addShape(id, .box(halfWidth: max(Float(f.width) / s / 2, 0.001), halfHeight: max(Float(f.height) / s / 2, 0.001), center: .zero, angle: 0, radius: 0), sd)
            ids.append(id)
            rest.append(c)
        }
        letterSets.append(LetterSet(element: e, letters: letters, ids: ids, joints: [Int32](repeating: -1, count: ids.count), rest: rest, origin: host.origin, started: clock, spring: LetterSpring(hertz: hertz, damping: damping, catchAfter: catchAfter, gravityScale: gravityScale)))
        return letterSets.count - 1
    }

    func syncLetters() {
        var k = letterSets.count - 1
        while k >= 0 {
            let set = letterSets[k]
            if !set.letters.isActive || letterHosts[ObjectIdentifier(set.element)]?.origin != set.origin { endLetters(at: k) }
            k -= 1
        }
    }

    func stepLetters(alpha: Float) -> Int {
        let s = CGFloat(config.scale)
        var awake = 0
        var k = letterSets.count - 1
        while k >= 0 {
            defer { k -= 1 }
            guard letterSets[k].letters.isActive else {
                endLetters(at: k)
                continue
            }
            if let from = letterSets[k].snap {
                let u = min(1, (clock - letterSets[k].snapStart) / LoomPhysicsPlugin.letterSnapSeconds)
                if u >= 1 {
                    endLetters(at: k)
                    continue
                }
                let left = CGFloat(pow(1 - u, 3))
                let letters = letterSets[k].letters
                for (i, f) in from.enumerated() { letters.setTransform(i, LoomPhysicsPlugin.letterTransform(f.dx * left, f.dy * left, f.angle * left)) }
                awake += from.count
                continue
            }
            let age = clock - letterSets[k].started
            for (i, id) in letterSets[k].ids.enumerated() where letterSets[k].joints[i] < 0 {
                let y = CGFloat(world.position(id).y) * s
                if (world.linearVelocity(id).y >= 0 && y >= letterSets[k].rest[i].y - LoomPhysicsPlugin.letterCatchBand) || age >= letterSets[k].spring.catchAfter {
                    letterSets[k].joints[i] = catchLetter(id, rest: letterSets[k].rest[i], letterSets[k].spring)
                }
            }
            let set = letterSets[k]
            var maxD: CGFloat = 0, maxA: Float = 0, maxV: Float = 0, maxW: Float = 0
            var caught = true
            for (i, id) in set.ids.enumerated() {
                if set.joints[i] < 0 { caught = false }
                let xf = world.interpolatedTransform(id, alpha: alpha)
                let dx = CGFloat(xf.p.x) * s - set.rest[i].x
                let dy = CGFloat(xf.p.y) * s - set.rest[i].y
                var t = LoomTransform3D.identity
                t.m11 = CGFloat(xf.q.x); t.m12 = CGFloat(xf.q.y)
                t.m21 = -CGFloat(xf.q.y); t.m22 = CGFloat(xf.q.x)
                t.m41 = dx; t.m42 = dy
                set.letters.setTransform(i, t)
                maxD = max(maxD, abs(dx), abs(dy))
                maxA = max(maxA, abs(atan2(xf.q.y, xf.q.x)))
                maxV = max(maxV, length(world.linearVelocity(id)))
                maxW = max(maxW, abs(world.angularVelocity(id)))
            }
            awake += set.ids.count
            let still = caught && maxD < 1 && maxA < .pi / 180 && maxV * Float(s) < 25 && maxW < 30 * .pi / 180
            if (still && age > 0.25) || age > LoomPhysicsPlugin.letterTimeout { beginSnap(k) }
        }
        return awake
    }

    func catchLetter(_ id: Int32, rest: CGPoint, _ spring: LetterSpring) -> Int32 {
        let s = config.scale
        let omega = 2 * Float.pi * spring.hertz
        let sag = world.gravity * spring.gravityScale / (omega * omega)
        var jd = P2JointDef(type: .weld, bodyA: world.groundBody, bodyB: id)
        jd.localAnchorA = V2(Float(rest.x), Float(rest.y)) / s - sag
        jd.localAnchorB = .zero
        jd.referenceAngle = 0
        jd.linearHertz = spring.hertz
        jd.angularHertz = spring.hertz
        jd.dampingRatio = spring.damping
        return world.createJoint(jd)
    }

    func beginSnap(_ k: Int) {
        let s = CGFloat(config.scale)
        var from: [(dx: CGFloat, dy: CGFloat, angle: CGFloat)] = []
        from.reserveCapacity(letterSets[k].ids.count)
        for (i, id) in letterSets[k].ids.enumerated() {
            let p = world.position(id)
            from.append((CGFloat(p.x) * s - letterSets[k].rest[i].x, CGFloat(p.y) * s - letterSets[k].rest[i].y, CGFloat(world.angle(id))))
            world.destroyBody(id)
        }
        letterSets[k].ids = []
        letterSets[k].snap = from
        letterSets[k].snapStart = clock
    }

    static func letterTransform(_ dx: CGFloat, _ dy: CGFloat, _ angle: CGFloat) -> LoomTransform3D {
        var t = LoomTransform3D.identity
        let c = cos(angle), sn = sin(angle)
        t.m11 = c; t.m12 = sn
        t.m21 = -sn; t.m22 = c
        t.m41 = dx; t.m42 = dy
        return t
    }

    func endLetters(at k: Int) {
        let set = letterSets.remove(at: k)
        for id in set.ids { world.destroyBody(id) }
        set.letters.end()
    }

    func endAllLetters() {
        while !letterSets.isEmpty { endLetters(at: letterSets.count - 1) }
    }
}
