import Foundation
import LoomCore
import LoomTools

extension LoomGallery {
    static let gameBreaker = LoomGalleryPage(id: "game-breaker", title: "Shard Breaker", summary: "2D brick breaker: bounce the comet off the paddle and break every shard. Click the game first; ← → or drag, Space or click, R", source: #"""
title "Shard Breaker"
// Physics(gravity: [0, 0]) · static shards removed on collide · p2d.body reads the ball
import p2d

func shard(i) = ["id": "s\(i)", "x": 16 + (i % 8) * 46, "y": 56 + floor(i / 8) * 24, "hue": 190 + floor(i / 8) * 30]
func clampX(x) = min(352, max(48, x))

state wall = map(range(40), i => shard(i))
state shards = map(range(40), i => shard(i))
state score = 0
state best = 0
state lives = 3
state ready = true
state over = false
state won = false
state target = 200
state steer = 0
state speed = 420

on key(code, down) {
    if code == "left" || code == "a" { steer = down ? -1 : (steer < 0 ? 0 : steer) }
    if code == "right" || code == "d" { steer = down ? 1 : (steer > 0 ? 0 : steer) }
    if down && (code == "space" || code == "up") && ready && !over { ready = false; p2d.velocity("ball", steer * 160 + 90, 0 - speed) }
    if down && code == "r" { shards = wall; score = 0; lives = 3; ready = true; over = false; won = false; speed = 420; p2d.reset() }
}

on tap(x, y) {
    if ready && !over { ready = false; p2d.velocity("ball", (x - target) * 3, 0 - speed) }
}

on drag(id, x, y) { target = clampX(x) }

on tick(dt) {
    target = clampX(target + steer * 560 * dt)
    let p = p2d.body("paddle")
    if p != nil {
        p2d.velocity("paddle", max(-1600, min(1600, (target - p.x) * 18)), 0)
        if ready { p2d.place("ball", p.x, 390); p2d.velocity("ball", 0, 0) }
    }
    if !ready {
        let b = p2d.body("ball")
        if b != nil {
            let vy = (b.vy < 0 ? -1 : 1) * max(abs(b.vy), speed * 0.35)
            let s = sqrt(b.vx * b.vx + vy * vy)
            if s > 1 && (abs(s - speed) > 12 || vy != b.vy) { p2d.velocity("ball", b.vx * speed / s, vy * speed / s) }
        }
    }
}

on collide(a, b, impact) {
    let other = a == "ball" ? b : (b == "ball" ? a : "")
    if other == "paddle" {
        let bp = p2d.body("ball")
        let pp = p2d.body("paddle")
        if bp != nil && pp != nil { p2d.velocity("ball", (bp.x - pp.x) * 9, 0 - abs(bp.vy)) }
    }
    let hit = first(shards, k => k.id == other)
    if hit != nil {
        shards = filter(shards, k => k.id != other)
        score += 10
        speed = min(680, speed + 5)
        p2d.burst(hit.x + 21, hit.y + 9, 14, 280)
        if count(shards) == 0 { over = true; won = true; best = max(best, score); p2d.confetti(160) }
    }
}

on sensor(s, o) {
    if s == "pit" && o == "ball" && !ready && !over {
        lives -= 1
        ready = true
        if lives <= 0 { over = true; best = max(best, score) }
    }
}

VStack(spacing: 10, alignment: .leading) {
    HStack(spacing: 12) {
        VStack(spacing: 2, alignment: .leading) {
            Text("Shard Breaker").font(.title)
            Text("Click the game first · ← → or drag to steer · Space or click to launch · R restarts").font(.caption).color(.secondary)
        }
        Spacer()
        VStack(spacing: 2, alignment: .trailing) {
            Text("\(score)").font(size: 22, weight: "bold").monospaced("digits").id("breaker.score")
            Text("\(lives) ♥ · best \(best)").font(.caption).color(.secondary).monospaced("digits")
        }
        Button("Launch") { if ready && !over { ready = false; p2d.velocity("ball", 90, 0 - speed) } }.id("breaker.launch")
        Button("Restart") { shards = wall; score = 0; lives = 3; ready = true; over = false; won = false; speed = 420; p2d.reset() }.id("breaker.restart")
    }
    Physics(gravity: [0, 0], bounds: false) {
        Rect().fill("#2a3048").frame(width: 400, height: 8).body(.static, friction: 0, restitution: 1)
        Rect().fill("#2a3048").frame(width: 8, height: 440).body(.static, friction: 0, restitution: 1)
        Rect().fill("#2a3048").frame(width: 8, height: 520).offset(x: 392, y: 0).body(.static, friction: 0, restitution: 1)
        for k in shards key k.id {
            Rect().fill(hsl(k.hue, 72, 60)).frame(width: 42, height: 18).cornerRadius(4).offset(x: k.x, y: k.y).body(.static, shape: .box, friction: 0, restitution: 1).id(k.id)
        }
        Rect().fill("#f2f4f8").frame(width: 80, height: 14).cornerRadius(7).offset(x: 160, y: 400).body(.kinematic, shape: .rounded, friction: 0, restitution: 1).id("paddle")
        Circle().fill("#ffd166").frame(width: 14, height: 14).offset(x: 193, y: 383).body(.dynamic, friction: 0, restitution: 1, bullet: true, fixedRotation: true, gravityScale: 0).id("ball")
        Rect().frame(width: 400, height: 10).offset(x: 0, y: 432).body(.static, sensor: true).id("pit")
        if over {
            Text(won ? "Cleared! Press R" : "Game over · press R").font(size: 20, weight: "bold").color("#ffffff").frame(width: 400).offset(x: 0, y: 220)
        }
    }.frame(width: 400, height: 440).background("#141826").cornerRadius(14).clip().id("breaker.field")
}.padding(16)
"""#)

    static let gamePlatformer = LoomGalleryPage(id: "game-platformer", title: "Lantern Leap", summary: "2D platformer: run, jump and light all nine lanterns over the lava. Click the game first; ← → ↑, Space, R", source: #"""
title "Lantern Leap"
// fixedRotation hero · p2d.raycast finds the ground · kinematic mover carries the hero · sensors collect lanterns
import p2d

state ledges = [["id": "g0", "x": 0, "y": 400, "w": 150], ["id": "g1", "x": 250, "y": 400, "w": 150], ["id": "l0", "x": 30, "y": 327, "w": 90], ["id": "l1", "x": 290, "y": 323, "w": 80], ["id": "l2", "x": 170, "y": 255, "w": 80], ["id": "l3", "x": 300, "y": 191, "w": 90], ["id": "l4", "x": 30, "y": 196, "w": 90], ["id": "l5", "x": 150, "y": 128, "w": 80], ["id": "l6", "x": 300, "y": 77, "w": 90], ["id": "l7", "x": 20, "y": 81, "w": 70]]
state all = [["id": "c0", "x": 75, "y": 302], ["id": "c1", "x": 330, "y": 298], ["id": "c2", "x": 210, "y": 230], ["id": "c3", "x": 345, "y": 166], ["id": "c4", "x": 75, "y": 170], ["id": "c5", "x": 190, "y": 102], ["id": "c6", "x": 345, "y": 51], ["id": "c7", "x": 55, "y": 55], ["id": "c8", "x": 200, "y": 349]]
state lanterns = [["id": "c0", "x": 75, "y": 302], ["id": "c1", "x": 330, "y": 298], ["id": "c2", "x": 210, "y": 230], ["id": "c3", "x": 345, "y": 166], ["id": "c4", "x": 75, "y": 170], ["id": "c5", "x": 190, "y": 102], ["id": "c6", "x": 345, "y": 51], ["id": "c7", "x": 55, "y": 55], ["id": "c8", "x": 200, "y": 349]]
state run = 0
state grounded = false
state carry = 0
state moverV = 70
state hx = 40
state time = 0.0
state best = 0
state falls = 0
state done = false

on key(code, down) {
    if code == "left" || code == "a" { run = down ? -1 : (run < 0 ? 0 : run) }
    if code == "right" || code == "d" { run = down ? 1 : (run > 0 ? 0 : run) }
    if code == "up" || code == "w" || code == "space" {
        let h = p2d.body("hero")
        if h != nil {
            if down && grounded { p2d.velocity("hero", h.vx, -760); grounded = false }
            if !down && h.vy < -320 { p2d.velocity("hero", h.vx, -320) }
        }
    }
    if down && code == "r" { lanterns = all; time = 0.0; falls = 0; done = false; run = 0; p2d.reset() }
}

on tap(x, y) {
    let h = p2d.body("hero")
    if h != nil && grounded { p2d.velocity("hero", x < h.x ? -230 : 230, -760); grounded = false }
}
on drag(id, x, y) { run = x < hx - 12 ? -1 : (x > hx + 12 ? 1 : 0) }
on drop(id, x, y, vx, vy) { run = 0 }

on tick(dt) {
    if !done { time += dt }
    let m = p2d.body("mover")
    if m != nil {
        if m.x > 225 { moverV = -70 }
        if m.x < 175 { moverV = 70 }
        p2d.velocity("mover", moverV, 0)
    }
    let h = p2d.body("hero")
    if h != nil {
        hx = h.x
        let ground = p2d.raycast(h.x - 9, h.y, h.x - 9, h.y + 19) ?? p2d.raycast(h.x + 9, h.y, h.x + 9, h.y + 19)
        grounded = ground != nil && h.vy > -50
        carry = ground != nil && ground.id == "mover" ? moverV : 0
        p2d.velocity("hero", run * 230 + carry, h.vy)
    }
}

on sensor(s, o) {
    if o == "hero" && s == "lava" { falls += 1; p2d.place("hero", 40, 380); p2d.velocity("hero", 0, 0) }
    if o == "hero" && substring(s, 0, 1) == "c" {
        let c = first(lanterns, l => l.id == s)
        if c != nil {
            lanterns = filter(lanterns, l => l.id != s)
            p2d.burst(c.x, c.y, 18, 240)
            if count(lanterns) == 0 { done = true; best = best == 0 ? round(time) : min(best, round(time)); p2d.confetti(140) }
        }
    }
}

VStack(spacing: 10, alignment: .leading) {
    HStack(spacing: 12) {
        VStack(spacing: 2, alignment: .leading) {
            Text("Lantern Leap").font(.title)
            Text("Click the game first · ← → run · ↑ or Space jumps (hold for higher) · click jumps toward it, drag to run · R restarts").font(.caption).color(.secondary)
        }
        Spacer()
        VStack(spacing: 2, alignment: .trailing) {
            Text("\(9 - count(lanterns)) / 9").font(size: 22, weight: "bold").monospaced("digits").id("leap.score")
            Text("\(fixed(time, 1)) s · \(falls) falls\(best > 0 ? " · best \(best) s" : "")").font(.caption).color(.secondary).monospaced("digits")
        }
        Button("Restart") { lanterns = all; time = 0.0; falls = 0; done = false; run = 0; p2d.reset() }.id("leap.restart")
    }
    Physics(gravity: [0, 1900], bounds: true) {
        Rect().fill("#ff6b3d").frame(width: 100, height: 14).offset(x: 150, y: 426).body(.static, sensor: true).id("lava")
        for l in ledges key l.id {
            Rect().fill(l.y == 400 ? "#3d5a40" : "#5b7f52").frame(width: l.w, height: l.y == 400 ? 40 : 14).cornerRadius(l.y == 400 ? 0 : 5).offset(x: l.x, y: l.y).body(.static, shape: .box, friction: 0).id(l.id)
        }
        Rect().fill("#b08a5a").frame(width: 60, height: 12).cornerRadius(4).offset(x: 170, y: 357).body(.kinematic, shape: .box, friction: 0).id("mover")
        for c in lanterns key c.id {
            Circle().fill("#ffd166").frame(width: 16, height: 16).shadow(color: "#ffb703", radius: 8).offset(x: c.x - 8, y: c.y - 8).body(.static, sensor: true).id(c.id)
        }
        ZStack {
            HStack(spacing: 5) { Circle().fill("#1b1f2a").frame(width: 5, height: 5); Circle().fill("#1b1f2a").frame(width: 5, height: 5) }.offset(x: run < 0 ? -3 : (run > 0 ? 3 : 0), y: -4)
        }.frame(width: 22, height: 30).background("#e9f0ff").cornerRadius(6).offset(x: 29, y: 360).body(.dynamic, shape: .box, friction: 0, fixedRotation: true).id("hero")
        if done {
            Text("All lanterns lit in \(round(time)) s · press R").font(size: 18, weight: "bold").color("#ffffff").frame(width: 400).offset(x: 0, y: 30)
        }
    }.frame(width: 400, height: 440).background("#1d2540").cornerRadius(14).clip().id("leap.field")
}.padding(16)
"""#)

    static let gameShooter = LoomGalleryPage(id: "game-shooter", title: "Comet Sweep", summary: "2D top-down shooter: clear falling comets, sparks on every hit. Click the game first; arrows/WASD, hold Space, drag, R", source: #"""
title "Comet Sweep"
// Bodies spawn by appending rows · bullets are bullet: true · p2d.burst sparks on every hit
import p2d

func clampX(x) = min(380, max(20, x))
func clampY(y) = min(420, max(260, y))

state rocks = []
state shots = []
state n = 0
state score = 0
state best = 0
state lives = 3
state over = false
state firing = false
state cool = 0.0
state spawn = 0.6
state tx = 200
state ty = 380
state mx = 0
state my = 0

on key(code, down) {
    if code == "left" || code == "a" { mx = down ? -1 : (mx < 0 ? 0 : mx) }
    if code == "right" || code == "d" { mx = down ? 1 : (mx > 0 ? 0 : mx) }
    if code == "up" || code == "w" { my = down ? -1 : (my < 0 ? 0 : my) }
    if code == "down" || code == "s" { my = down ? 1 : (my > 0 ? 0 : my) }
    if code == "space" { firing = down }
    if down && code == "r" { rocks = []; shots = []; score = 0; lives = 3; over = false; spawn = 0.6; tx = 200; ty = 380; p2d.reset() }
}

on tap(x, y) {
    let s = p2d.body("ship")
    if s != nil && !over { n += 1; shots.append(["id": "b\(n)", "x": s.x - 2, "y": s.y - 30]) }
}
on drag(id, x, y) { tx = clampX(x); ty = clampY(y) }

on tick(dt) {
    tx = clampX(tx + mx * 360 * dt)
    ty = clampY(ty + my * 300 * dt)
    let s = p2d.body("ship")
    if s != nil { p2d.velocity("ship", max(-1200, min(1200, (tx - s.x) * 14)), max(-1200, min(1200, (ty - s.y) * 14))) }
    if !over {
        cool = max(0, cool - dt)
        if firing && cool == 0 && s != nil {
            cool = 0.14
            n += 1
            shots.append(["id": "b\(n)", "x": s.x - 2, "y": s.y - 30])
        }
        spawn -= dt
        if spawn <= 0 {
            spawn = max(0.3, 1.0 - score / 600)
            n += 1
            rocks.append(["id": "r\(n)", "x": 20 + random(n * 7, 340), "s": 22 + random(n * 13, 26), "vx": random(n * 5, 120) - 60, "vy": 110 + random(n * 3, 90) + score / 6, "hue": random(n * 11, 360)])
        }
    }
}

on collide(a, b, impact) {
    let rock = substring(a, 0, 1) == "r" ? a : (substring(b, 0, 1) == "r" ? b : "")
    let other = rock == a ? b : a
    if rock != "" && (substring(other, 0, 1) == "b" || other == "ship") {
        let r = p2d.body(rock)
        if r != nil { p2d.burst(r.x, r.y, 22, 340) }
        rocks = filter(rocks, k => k.id != rock)
        if other == "ship" {
            if !over {
                lives -= 1
                if lives <= 0 { over = true; best = max(best, score) }
            }
        } else {
            shots = filter(shots, k => k.id != other)
            score += 10
        }
    }
}

on sensor(s, o) {
    if s == "edge.top" || s == "edge.bottom" {
        if substring(o, 0, 1) == "b" { shots = filter(shots, k => k.id != o) }
        if substring(o, 0, 1) == "r" { rocks = filter(rocks, k => k.id != o) }
    }
}

VStack(spacing: 10, alignment: .leading) {
    HStack(spacing: 12) {
        VStack(spacing: 2, alignment: .leading) {
            Text("Comet Sweep").font(.title)
            Text("Click the game first · arrows or WASD fly, hold Space to fire · drag to fly, click to fire · R restarts").font(.caption).color(.secondary)
        }
        Spacer()
        VStack(spacing: 2, alignment: .trailing) {
            Text("\(score)").font(size: 22, weight: "bold").monospaced("digits").id("sweep.score")
            Text("\(lives) ♥ · best \(best)").font(.caption).color(.secondary).monospaced("digits")
        }
        Button("Restart") { rocks = []; shots = []; score = 0; lives = 3; over = false; spawn = 0.6; tx = 200; ty = 380; p2d.reset() }.id("sweep.restart")
    }
    Physics(gravity: [0, 0], bounds: false) {
        for i in range(48) key i {
            Circle().fill("#ffffff", opacity: 0.25 + random(i * 17, 6) * 0.1).frame(width: 1 + random(i * 3, 3), height: 1 + random(i * 3, 3)).offset(x: random(i * 31, 400), y: random(i * 57, 440))
        }
        Rect().frame(width: 400, height: 10).offset(x: 0, y: -80).body(.static, sensor: true).id("edge.top")
        Rect().frame(width: 400, height: 10).offset(x: 0, y: 480).body(.static, sensor: true).id("edge.bottom")
        for r in rocks key r.id {
            Circle().fill(hsl(r.hue, 45, 52)).stroke(hsl(r.hue, 50, 70), width: 2).frame(width: r.s, height: r.s).offset(x: r.x, y: -40).body(.dynamic, shape: .circle, restitution: 0.5, gravityScale: 0, velocity: [r.vx, r.vy], spin: 120).id(r.id)
        }
        for b in shots key b.id {
            Rect().fill("#7df9ff").frame(width: 4, height: 14).cornerRadius(2).offset(x: b.x, y: b.y).body(.dynamic, shape: .box, density: 0.2, bullet: true, fixedRotation: true, gravityScale: 0, velocity: [0, -760]).id(b.id)
        }
        ZStack { Text("▲").font(size: 26, weight: "bold").color(over ? "#555b6e" : "#ffb3c7") }.frame(width: 30, height: 30).offset(x: 185, y: 365).body(.kinematic, shape: .circle).id("ship")
        if over {
            Text("Hull breached · \(score) points · press R").font(size: 18, weight: "bold").color("#ffffff").frame(width: 400).offset(x: 0, y: 200)
        }
    }.frame(width: 400, height: 440).background("#0b1020").cornerRadius(14).clip().id("sweep.field")
}.padding(16)
"""#)

    static let gameTilt = LoomGalleryPage(id: "game-tilt", title: "Grotto Tilt", summary: "3D tilt maze: roll the steel ball home past the pits. Click the game first; arrows/WASD or click a spot, R", source: #"""
title "Grotto Tilt"
// g3d.gravity tilts the world · follow camera · sensor pits and goal · PBR metal ball
import g3d

state walls = [["x": 0, "z": -5.1, "w": 10.4, "d": 0.2], ["x": 0, "z": 5.1, "w": 10.4, "d": 0.2], ["x": -5.1, "z": 0, "w": 0.2, "d": 10.4], ["x": 5.1, "z": 0, "w": 0.2, "d": 10.4], ["x": -2, "z": -3, "w": 6, "d": 0.2], ["x": 2, "z": -1, "w": 6, "d": 0.2], ["x": -2, "z": 1, "w": 6, "d": 0.2], ["x": 2, "z": 3, "w": 6, "d": 0.2]]
state pits = [["id": "pit0", "x": 0.4, "z": -2.45], ["id": "pit1", "x": -0.6, "z": 0.45], ["id": "pit2", "x": 1.6, "z": 2.45]]
state dx = 0
state dz = 0
state tx = 0.0
state tz = 0.0
state time = 0.0
state best = 0.0
state falls = 0
state done = false

on key(code, down) {
    if code == "left" || code == "a" { dx = down ? -1 : (dx < 0 ? 0 : dx) }
    if code == "right" || code == "d" { dx = down ? 1 : (dx > 0 ? 0 : dx) }
    if code == "up" || code == "w" { dz = down ? -1 : (dz < 0 ? 0 : dz) }
    if code == "down" || code == "s" { dz = down ? 1 : (dz > 0 ? 0 : dz) }
    if down && code == "r" { time = 0.0; falls = 0; done = false; dx = 0; dz = 0; g3d.reset() }
}

on tap3d(id, x, y, z) {
    let b = g3d.position("ball")
    if b != nil {
        let ex = x - b[0]
        let ez = z - b[2]
        let l = max(0.01, sqrt(ex * ex + ez * ez))
        dx = ex / l
        dz = ez / l
    }
}

on tick(dt) {
    if !done { time += dt }
    tx = tx + (dx * 14 - tx) * min(1, dt * 6)
    tz = tz + (dz * 14 - tz) * min(1, dt * 6)
    g3d.gravity(sin(tx * 0.01745) * 16, -9.8, sin(tz * 0.01745) * 16)
}

on sensor3d(s, o) {
    if o == "ball" && s == "goal" && !done { done = true; best = best == 0 ? round(time * 10) / 10 : min(best, round(time * 10) / 10) }
    if o == "ball" && substring(s, 0, 3) == "pit" { falls += 1; g3d.place("ball", -4, 0.5, -4) }
}

VStack(spacing: 10, alignment: .leading) {
    HStack(spacing: 12) {
        VStack(spacing: 2, alignment: .leading) {
            Text("Grotto Tilt").font(.title)
            Text("Click the game first · arrows or WASD tilt the grotto (gravity follows) · click a spot to tilt towards it · R restarts").font(.caption).color(.secondary)
        }
        Spacer()
        VStack(spacing: 2, alignment: .trailing) {
            Text(done ? "Home in \(fixed(time, 1)) s" : "\(fixed(time, 1)) s").font(size: 22, weight: "bold").monospaced("digits").id("tilt.time")
            Text("\(falls) falls\(best > 0 ? " · best \(best) s" : "") · tilt \(round(tx)), \(round(tz))").font(.caption).color(.secondary).monospaced("digits")
        }
        Button("Restart") { time = 0.0; falls = 0; done = false; dx = 0; dz = 0; g3d.reset() }.id("tilt.restart")
    }
    Scene3D(camera: .follow("ball", offset: [0, 9.5, 5.5], smoothing: 0.35, fov: 50), background: "#141a24", fog: [14, 30]) {
        Light(.ambient, intensity: 0.45)
        Light(.directional, intensity: 0.9, direction: [-0.35, -1, -0.45])
        Light(.point, color: "#7cf3c4", intensity: 1.4, range: 4).position([4, 1.2, 4])
        Mesh(.box).size([10.4, 0.4, 10.4]).position([0, -0.2, 0]).material(.pbr("#3b4558", roughness: 0.8)).body3d(.static, friction: 0.6).id("floor")
        for w, i in walls key i {
            Mesh(.box).size([w.w, 0.6, w.d]).position([w.x, 0.3, w.z]).material(.pbr("#8c6f56", roughness: 0.6)).body3d(.static, friction: 0.3)
        }
        for p in pits key p.id {
            Mesh(.cylinder).size([0.8, 0.02, 0.8]).position([p.x, 0.01, p.z]).material(.unlit("#05070b")).castShadow(false)
            Mesh(.box).size([0.5, 0.3, 0.5]).position([p.x, 0.15, p.z]).visible(false).body3d(.static, sensor: true).id(p.id)
        }
        Mesh(.cylinder).size([1.1, 0.04, 1.1]).position([4, 0.02, 4]).material(.unlit("#7cf3c4")).castShadow(false)
        Mesh(.box).size([0.8, 0.4, 0.8]).position([4, 0.2, 4]).visible(false).body3d(.static, sensor: true).id("goal")
        Mesh(.sphere).size(0.6).position([-4, 0.4, -4]).material(.pbr("#e8edf5", roughness: 0.15, metalness: 0.8)).body3d(.dynamic, density: 2, friction: 0.5, restitution: 0.2, linearDamping: 0.15).id("ball")
    }.frame(width: 600, height: 400).cornerRadius(14).clip().id("tilt.scene")
}.padding(16)
"""#)

    static let gameStack = LoomGalleryPage(id: "game-stack", title: "Slab Stacker", summary: "3D physics stacking: drop sliding slabs onto a real tower. Click the game first; Space, ↓ or click, R", source: #"""
title "Slab Stacker"
// Bodies spawn by appending rows · on collide3d with the ground ends the round · follow camera on an animated marker
import g3d

state slabs = []
state n = 0
state top = 0.5
state sx = 0.0
state sz = 0.0
state over = false
state best = 0
state fallen = ""

on key(code, down) {
    if down && (code == "space" || code == "down" || code == "return") && !over {
        n += 1
        slabs.append(["id": "s\(n)", "x": sx, "y": top + 0.3, "z": sz, "hue": (n * 37) % 360])
        top += 0.5
    }
    if down && code == "r" { slabs = []; n = 0; top = 0.5; over = false; fallen = ""; g3d.reset() }
}

on tap3d(id, x, y, z) {
    if !over {
        n += 1
        slabs.append(["id": "s\(n)", "x": sx, "y": top + 0.3, "z": sz, "hue": (n * 37) % 360])
        top += 0.5
    }
}

on tick(dt) {
    if !over {
        let t = g3d.time()
        let swing = 1.7 * sin(t * (1.4 + n * 0.07))
        sx = n % 2 == 0 ? swing : 0
        sz = n % 2 == 0 ? 0 : swing
    }
}

on collide3d(a, b, speed) {
    let slab = a == "ground" ? b : (b == "ground" ? a : "")
    if substring(slab, 0, 1) == "s" && !over { over = true; fallen = slab; best = max(best, n - 1) }
}

VStack(spacing: 10, alignment: .leading) {
    HStack(spacing: 12) {
        VStack(spacing: 2, alignment: .leading) {
            Text("Slab Stacker").font(.title)
            Text("Click the game first · Space, ↓ or a click drops the sliding slab · the tower is real physics: overhangs tip · R restarts").font(.caption).color(.secondary)
        }
        Spacer()
        VStack(spacing: 2, alignment: .trailing) {
            Text("\(over ? n - 1 : n)").font(size: 22, weight: "bold").monospaced("digits").id("stack.score")
            Text(over ? "a slab hit the ground · best \(best)" : "best \(best)").font(.caption).color(.secondary)
        }
        Button("Drop") { if !over { n += 1; slabs.append(["id": "s\(n)", "x": sx, "y": top + 0.3, "z": sz, "hue": (n * 37) % 360]); top += 0.5 } }.id("stack.drop")
        Button("Restart") { slabs = []; n = 0; top = 0.5; over = false; fallen = ""; g3d.reset() }.id("stack.restart")
    }
    Scene3D(camera: .follow("eye", offset: [6.5, 4.5, 8.5], smoothing: 0.45, fov: 42), background: "#f3ead9", fog: [16, 40]) {
        Light(.ambient, intensity: 0.55)
        Light(.directional, intensity: 0.85, direction: [-0.5, -1, -0.3])
        Mesh(.plane).size([40, 1, 40]).color("#d9c8a6").body3d(.static, friction: 0.9).id("ground")
        Mesh(.box).size([2.4, 0.5, 2.4]).position([0, 0.25, 0]).material(.pbr("#6b5b4a", roughness: 0.7)).body3d(.static, friction: 0.9).id("base")
        for s in slabs key s.id {
            Mesh(.box).size([2.2, 0.5, 2.2]).position([s.x, s.y, s.z]).material(.pbr(hsl(s.hue, 55, 58), roughness: 0.5)).body3d(.dynamic, density: 1, friction: 0.9, restitution: 0.05).id(s.id)
        }
        if !over {
            Mesh(.box).size([2.2, 0.5, 2.2]).position([sx, top + 0.3, sz]).material(.pbr(hsl(((n + 1) * 37) % 360, 55, 58), roughness: 0.5)).castShadow(true)
        }
        Mesh(.box).size(0.1).position([0, top - 0.5, 0]).visible(false).animation(0.4).id("eye")
    }.frame(width: 600, height: 400).cornerRadius(14).clip().id("stack.scene")
}.padding(16)
"""#)

    static let gameGlide = LoomGalleryPage(id: "game-glide", title: "Canyon Glide", summary: "3D fly-through with a follow camera: thread the lit gates, dodge the spires. Click the game first; arrows/WASD, R", source: #"""
title "Canyon Glide"
// on tick flies the glider · .follow camera · streamed gates and g3d.hit spires · distance fog
import g3d

func gate(i) = ["id": "g\(i)", "i": i, "z": 0 - 24 - i * 16, "x": random(i * 7 + 3, 7) - 3, "y": 1.4 + random(i * 5 + 1, 3) * 0.8, "rx": random(i * 13 + 2, 2) == 0 ? -1 : 1]

state gates = map(range(7), i => gate(i))
state px = 0.0
state py = 2.0
state pz = 0.0
state vx = 0.0
state vy = 0.0
state sx = 0
state sy = 0
state speed = 9.0
state score = 0
state best = 0
state over = false

on key(code, down) {
    if code == "left" || code == "a" { sx = down ? -1 : (sx < 0 ? 0 : sx) }
    if code == "right" || code == "d" { sx = down ? 1 : (sx > 0 ? 0 : sx) }
    if code == "up" || code == "w" { sy = down ? 1 : (sy > 0 ? 0 : sy) }
    if code == "down" || code == "s" { sy = down ? -1 : (sy < 0 ? 0 : sy) }
    if down && (code == "r" || (code == "space" && over)) { gates = map(range(7), i => gate(i)); px = 0.0; py = 2.0; pz = 0.0; vx = 0.0; vy = 0.0; sx = 0; sy = 0; speed = 9.0; score = 0; over = false }
}

on tap3d(id, x, y, z) {
    sx = x < px - 0.5 ? -1 : (x > px + 0.5 ? 1 : 0)
}

on tick(dt) {
    if !over {
        vx = vx + (sx * 6 - vx) * min(1, dt * 5)
        vy = vy + (sy * 4 - vy) * min(1, dt * 5)
        px = min(4.2, max(-4.2, px + vx * dt))
        py = min(5, max(0.6, py + vy * dt))
        pz = pz - speed * dt
        let g = gates[0]
        if pz < g.z {
            if abs(px - g.x) < 1.1 && abs(py - g.y) < 1.1 { score += 1; speed = min(22, speed + 0.6) }
            gates.remove(at: 0)
            gates.append(gate(g.i + 7))
        }
        if g3d.hit("glider", "rock", 0.15) != nil { over = true; best = max(best, score) }
    }
}

VStack(spacing: 10, alignment: .leading) {
    HStack(spacing: 12) {
        VStack(spacing: 2, alignment: .leading) {
            Text("Canyon Glide").font(.title)
            Text("Click the game first · arrows or WASD steer through the lit gates, dodge the spires · click left or right of the glider to bank · R restarts").font(.caption).color(.secondary)
        }
        Spacer()
        VStack(spacing: 2, alignment: .trailing) {
            Text("\(score)").font(size: 22, weight: "bold").monospaced("digits").id("glide.score")
            Text(over ? "crashed · Space or R · best \(best)" : "\(round(speed)) u/s · best \(best)").font(.caption).color(.secondary)
        }
        Button("Restart") { gates = map(range(7), i => gate(i)); px = 0.0; py = 2.0; pz = 0.0; vx = 0.0; vy = 0.0; sx = 0; sy = 0; speed = 9.0; score = 0; over = false }.id("glide.restart")
    }
    Scene3D(camera: .follow("glider", offset: [0, 1.6, 5.5], smoothing: 0.12, fov: 60), background: "#f2b880", fog: [20, 70], fogColor: "#f2b880") {
        Light(.ambient, color: "#ffe2c4", intensity: 0.55)
        Light(.directional, color: "#fff1dc", intensity: 0.9, direction: [0.4, -1, -0.6])
        Mesh(.plane).size([60, 1, 140]).position([0, 0, floor(pz / 20) * 20 - 50]).color("#c9774a")
        Mesh(.box).size([4, 9, 140]).position([-7.5, 4.5, floor(pz / 20) * 20 - 50]).color("#a8573a")
        Mesh(.box).size([4, 9, 140]).position([7.5, 4.5, floor(pz / 20) * 20 - 50]).color("#b4613f")
        for g in gates key g.id {
            Group {
                Mesh(.box).size([2.8, 0.25, 0.25]).position([0, 1.2, 0]).material(.pbr("#ffd36e", roughness: 0.3, metalness: 0.6))
                Mesh(.box).size([2.8, 0.25, 0.25]).position([0, -1.2, 0]).material(.pbr("#ffd36e", roughness: 0.3, metalness: 0.6))
                Mesh(.box).size([0.25, 2.6, 0.25]).position([-1.3, 0, 0]).material(.pbr("#ffd36e", roughness: 0.3, metalness: 0.6))
                Mesh(.box).size([0.25, 2.6, 0.25]).position([1.3, 0, 0]).material(.pbr("#ffd36e", roughness: 0.3, metalness: 0.6))
            }.position([g.x, g.y, g.z])
            Mesh(.cylinder).size([0.9, 7, 0.9]).position([g.x + g.rx * 3, 3.5, g.z + 8]).color("#7d3f2a").tag("rock")
        }
        Group {
            Mesh(.box).size([0.35, 0.25, 1.1]).material(.pbr("#2f6fdb", roughness: 0.35, metalness: 0.4))
            Mesh(.box).size([1.6, 0.06, 0.45]).position([0, 0, 0.1]).color("#f4f6fb")
            Mesh(.box).size([0.06, 0.35, 0.3]).position([0, 0.2, 0.42]).color("#f4f6fb")
        }.position([px, py, pz]).rotation([vy * 6, 0, 0 - vx * 7]).id("glider")
    }.frame(width: 600, height: 400).cornerRadius(14).clip().id("glide.scene")
}.padding(16)
"""#)
}
