import Foundation
import LoomCore

struct Spark: Equatable {
    var x = 0.0, y = 0.0, scale = 1.0, turn = 0.0
    var ink = Ink.clear
}

final class Particles {
    private struct Random {
        private var state: UInt64

        init(_ seed: UInt64, _ cell: Int, _ number: Int) {
            state = seed ^ UInt64(cell) &* 0x9E37_79B9_7F4A_7C15 ^ UInt64(bitPattern: Int64(number)) &* 0xD1B5_4A32_D192_ED03
        }

        mutating func next() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
        }

        mutating func signed() -> Double { next() * 2 - 1 }
    }

    private struct Run {
        let from: Double
        let base: Double
        var length: Double
    }

    private struct Cell {
        var rate = 10.0, life = 2.0, lifeRange = 0.0, velocity = 40.0, velocityRange = 0.0, direction = -Double.pi / 2, spread = 0.0
        var spin = 0.0, spinRange = 0.0, scale = 1.0, scaleRange = 0.0, scaleSpeed = 0.0, alphaSpeed = 0.0, alphaRange = 0.0
        var ax = 0.0, ay = 0.0, colorRange = 0.0
        var explicitInk: Ink?
        var keys: [(at: Double, ink: Ink)] = []
        var longest: Double { life + lifeRange }
    }

    static let most = 1500.0
    static let frame = 1.0 / 60
    private static let cells = 16
    private static let longest = 600.0

    private(set) var sparks: [Spark] = []
    private(set) var ranges: [Range<Int>] = []
    private(set) var names: [String] = []
    private(set) var sides: [Double] = []
    private(set) var tinted: [Bool] = []
    private var cells: [Cell] = []
    private var runs: [Run] = []
    private var shape = Value.null
    private var paletteColors: [String: Ink] = [:]
    private var dark = false
    private var foreground: ColorRef?
    private var foregroundInk = Ink(1, 1, 1)
    private var playing = false
    private var since = 0.0
    private var seed: UInt64 = 0
    private var duration: Double?
    private var form = "point", mode = "volume"

    static func of(_ e: Element) -> Particles {
        let particles = e.renderObject as? Particles ?? Particles()
        e.renderObject = particles
        return particles
    }

    private static func field(_ v: Value, _ name: String) -> Value? {
        guard case let .record(r) = v else { return nil }
        return r[name]
    }

    private static func number(_ v: Value, _ name: String) -> Double? { field(v, name)?.asFiniteDouble }

    private static func image(_ e: Element) -> String {
        e.kind == .particles ? e.style.image : ""
    }

    private static func native(_ e: Element) -> Bool {
        image(e).hasSuffix(".sks") || field(e.style.particles, "engine")?.text == "spritekit"
    }

    private static func shape(_ e: Element) -> Value {
        guard case var .record(r) = e.style.particles else { return .list([e.style.particles, .string(image(e))]) }
        for key in ["playing", "x", "y", "width", "height"] { r[key] = nil }
        return .list([.record(r), .string(image(e))])
    }

    private static func keys(_ v: Value, _ palette: Palette) -> [(at: Double, ink: Ink)] {
        guard case let .record(r) = v, case let .list(items)? = r["colors"], !items.isEmpty, items.count <= 64 else { return [] }
        var times = items.indices.map { items.count == 1 ? 0 : Double($0) / Double(items.count - 1) }
        if case let .list(given)? = r["times"], given.count == items.count {
            times = given.map { min(max($0.asFiniteDouble ?? 0, 0), 1) }
            for i in times.indices.dropFirst() { times[i] = max(times[i], times[i - 1]) }
        }
        var inks = items.map { palette.ink(ColorRef($0), "white") }
        let seen = inks.indices.filter { inks[$0].a > 0 }
        for i in inks.indices where inks[i].a == 0 {
            if let near = seen.min(by: { abs($0 - i) < abs($1 - i) }) { inks[i] = inks[near].opaque(0) }
        }
        return Array(zip(times, inks)).map { (at: $0, ink: $1) }
    }

    private static func sample(_ keys: [(at: Double, ink: Ink)], _ t: Double) -> Ink {
        guard let first = keys.first, let last = keys.last else { return .clear }
        if t <= first.at { return first.ink }
        for i in 1..<keys.count where t <= keys[i].at {
            let a = keys[i - 1], b = keys[i]
            return b.at > a.at ? a.ink.mixed(b.ink, (t - a.at) / (b.at - a.at)) : b.ink
        }
        return last.ink
    }

    private func build(_ e: Element, _ palette: Palette) {
        let v = e.style.particles
        var specs = [v]
        if case let .list(list)? = Self.field(v, "cells"), !list.isEmpty { specs = Array(list.prefix(Self.cells)) }
        let keys = Self.keys(v, palette)
        names = []
        sides = []
        cells = specs.map { spec in
            func n(_ name: String, _ d: Double) -> Double { Self.number(spec, name) ?? Self.number(v, name) ?? d }
            func radians(_ name: String, _ d: Double) -> Double { n(name, d) * .pi / 180 }
            var cell = Cell()
            cell.rate = max(0, n("birthRate", 10))
            cell.life = min(max(0, n("lifetime", 2)), Self.longest)
            cell.lifeRange = min(max(0, n("lifetimeRange", 0)), Self.longest)
            cell.velocity = n("velocity", 40)
            cell.velocityRange = n("velocityRange", 0)
            cell.direction = radians("direction", -90)
            cell.spread = radians("emissionRange", 0)
            cell.spin = radians("spin", 0)
            cell.spinRange = radians("spinRange", 0)
            cell.scale = n("scale", 1)
            cell.scaleRange = n("scaleRange", 0)
            cell.scaleSpeed = n("scaleSpeed", 0)
            cell.ax = n("xAcceleration", 0)
            cell.ay = n("yAcceleration", 0)
            if keys.isEmpty {
                let color = (Self.field(spec, "color") ?? Self.field(v, "color")).flatMap { ColorRef($0) }
                cell.explicitInk = color.map { palette.ink($0, "white") }
                cell.alphaSpeed = n("alphaSpeed", 0)
                cell.alphaRange = n("alphaRange", 0)
                cell.colorRange = n("colorRange", 0)
            }
            cell.keys = keys
            names.append((Self.field(spec, "image") ?? Self.field(v, "image"))?.text ?? Self.image(e))
            sides.append(n("size", 8))
            return cell
        }
        duration = Self.number(v, "duration").flatMap { $0 > 0 ? min($0, Self.longest) : nil }
        let live = cells.reduce(0) { $0 + $1.rate * max(duration ?? $1.longest, 0.01) }
        if live > Self.most {
            for i in cells.indices { cells[i].rate *= Self.most / live }
        }
        form = Self.field(v, "shape")?.text ?? "point"
        mode = Self.field(v, "mode")?.text ?? "volume"
        seed = e.style.id.utf8.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01b3 }
    }

    private func place(_ r: inout Random) -> (x: Double, y: Double) {
        switch form {
        case "line":
            return (mode == "points" ? (r.next() < 0.5 ? -0.5 : 0.5) : r.next() - 0.5, 0)
        case "rectangle", "cuboid":
            switch mode {
            case "points": return (r.next() < 0.5 ? -0.5 : 0.5, r.next() < 0.5 ? -0.5 : 0.5)
            case "outline":
                let t = r.next() * 4, u = t - t.rounded(.down) - 0.5
                switch Int(t) {
                case 0: return (u, -0.5)
                case 1: return (0.5, u)
                case 2: return (-u, 0.5)
                default: return (-0.5, -u)
                }
            default: return (r.next() - 0.5, r.next() - 0.5)
            }
        case "circle", "sphere":
            let angle = mode == "points" ? (r.next() * 4).rounded(.down) * .pi / 2 : r.next() * 2 * .pi
            let reach = mode == "points" || mode == "outline" ? 0.5 : 0.5 * r.next().squareRoot()
            return (cos(angle) * reach, sin(angle) * reach)
        default:
            return (0, 0)
        }
    }

    func update(_ e: Element, _ palette: Palette, _ time: Double, in size: CGSize) -> Bool {
        sparks.removeAll(keepingCapacity: true)
        ranges.removeAll(keepingCapacity: true)
        tinted.removeAll(keepingCapacity: true)
        guard !Self.native(e) else {
            Log.note("particles with SpriteKit")
            return false
        }
        let v = e.style.particles, now = Self.shape(e)
        let restart = now != shape || time < since
        let rebuild = restart || palette.isDark != dark || palette.colors != paletteColors
        if rebuild { build(e, palette) }
        let color = e.style.foreground
        if (rebuild || color != foreground), cells.contains(where: { $0.explicitInk == nil && $0.keys.isEmpty }) {
            foregroundInk = palette.ink(color, "white")
        }
        shape = now
        paletteColors = palette.colors
        dark = palette.isDark
        foreground = color
        if restart {
            since = time
            runs = []
            playing = false
        }
        let play = Self.field(v, "playing")?.isTruthy ?? true
        if play && !playing {
            runs.append(Run(from: time, base: runs.last.map { $0.base + $0.length } ?? 0, length: duration ?? .infinity))
        } else if !play && playing, let last = runs.indices.last {
            runs[last].length = min(runs[last].length, time - runs[last].from)
        }
        playing = play
        let longest = cells.map(\.longest).max() ?? 0
        while runs.count > 1, let first = runs.first, first.from + first.length < time - longest { runs.removeFirst() }
        let width = Double(size.width), height = Double(size.height)
        let cx = width * (Self.number(v, "x") ?? 0.5), cy = height * (Self.number(v, "y") ?? 0.5)
        let w = width * (Self.number(v, "width") ?? 1), h = height * (Self.number(v, "height") ?? 1)
        var alive = false
        for (index, cell) in cells.enumerated() {
            let baseInk = cell.explicitInk ?? foregroundInk, inks = cell.keys.isEmpty ? [baseInk] : cell.keys.map(\.ink)
            tinted.append(cell.colorRange != 0 || inks.contains { $0.opaque(1) != Ink(1, 1, 1) })
            let first = sparks.count
            for run in runs where cell.rate > 0 {
                let end = min(run.length, time - run.from), begin = max(0, time - run.from - cell.longest)
                guard end >= begin else { continue }
                let low = Int(((run.base + begin) * cell.rate).rounded(.up)), high = Int(((run.base + end) * cell.rate).rounded(.down))
                guard low <= high else { continue }
                for number in low...high where sparks.count < Int(Self.most) {
                    let born = Double(number) / cell.rate - run.base
                    let age = time - run.from - born
                    var r = Random(seed, index, number)
                    let life = max(0.01, cell.life + cell.lifeRange * r.signed())
                    guard born < run.length, age >= 0, age < life else { continue }
                    alive = true
                    let speed = cell.velocity + cell.velocityRange * r.signed(), angle = cell.direction + cell.spread * r.signed()
                    let spot = place(&r)
                    let turn = (cell.spin + cell.spinRange * r.signed()) * age
                    let scale = cell.scale + cell.scaleRange * r.signed() + cell.scaleSpeed * age
                    var ink = Self.sample(cell.keys, age / life)
                    if cell.keys.isEmpty {
                        func unit(_ d: Double) -> Double { min(max(d, 0), 1) }
                        let spread = cell.colorRange
                        ink = Ink(unit(baseInk.r + spread * r.signed()), unit(baseInk.g + spread * r.signed()), unit(baseInk.b + spread * r.signed()),
                                  unit(baseInk.a + cell.alphaRange * r.signed() + cell.alphaSpeed * age))
                    }
                    guard scale > 0, ink.a > 0.001 else { continue }
                    sparks.append(Spark(x: cx + spot.x * w + cos(angle) * speed * age + cell.ax * age * age / 2,
                                        y: cy + spot.y * h + sin(angle) * speed * age + cell.ay * age * age / 2, scale: scale, turn: turn, ink: ink))
                }
            }
            ranges.append(first..<sparks.count)
        }
        let emitting = playing && cells.contains { $0.rate > 0 } && runs.last.map { time < $0.from + $0.length } == true
        return emitting || alive
    }
}

final class ParticleOverlay {
    weak var owner: Element?
    var turn = 0
    var dust: MediaDust?
    var particles: Particles?

    init(_ owner: Element) { self.owner = owner }
}
