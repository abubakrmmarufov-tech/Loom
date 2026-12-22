import Foundation
import LoomSIMD

public enum P3Geometry {
    case sphere(radius: Float)
    case box(halfExtents: V3)
    case capsule(halfHeight: Float, radius: Float)
    case hull(points: [V3])
    case mesh(vertices: [V3], indices: [Int32])
    case heightfield(heights: [Float], rows: Int, columns: Int, cellSize: V3)
}

public enum P3ShapeKind: UInt8 {
    case sphere = 0
    case capsule = 1
    case poly = 2
    case triangle = 3
    case heightfield = 4
}

struct P3Face {
    var first: Int32
    var count: Int32
}

struct P3Edge {
    var v1: Int32
    var v2: Int32
    var f1: Int32
    var f2: Int32
}

struct P3PolyData {
    var vStart: Int32
    var vCount: Int32
    var planeStart: Int32
    var fCount: Int32
    var faceStart: Int32
    var eStart: Int32
    var eCount: Int32
    var flat: Bool
    var isBox = false
    var centerAndRadius: SIMD4<Float>
    var centroid: V3 { V3(centerAndRadius.x, centerAndRadius.y, centerAndRadius.z) }
    var interiorRadius: Float { centerAndRadius.w }
}

let p3MaxPolyVertices = 64
let p3MaxPolyFaces = 2 * p3MaxPolyVertices

struct P3MassData {
    var mass: Float
    var center: V3
    var inertia: M3
}

struct P3HullBuild {
    var verts: [V3]
    var faces: [[Int32]]
    var planes: [SIMD4<Float>]
    var edges: [P3Edge]
}

enum P3HullBuilder {
    static func box(_ h: V3) -> P3HullBuild {
        let verts: [V3] = [
            V3(-h.x, -h.y, -h.z), V3(h.x, -h.y, -h.z), V3(h.x, h.y, -h.z), V3(-h.x, h.y, -h.z),
            V3(-h.x, -h.y, h.z), V3(h.x, -h.y, h.z), V3(h.x, h.y, h.z), V3(-h.x, h.y, h.z),
        ]
        let faces: [[Int32]] = [
            [1, 2, 6, 5], [0, 4, 7, 3],
            [3, 7, 6, 2], [0, 1, 5, 4],
            [4, 5, 6, 7], [0, 3, 2, 1],
        ]
        return finish(verts, faces)
    }

    static let boxEdgeDirections = SIMD3(0, 1, 8)

    static func triangleTemplate() -> (faces: [[Int32]], edges: [P3Edge]) {
        let faces: [[Int32]] = [[0, 1, 2], [0, 2, 1]]
        let edges = [P3Edge(v1: 0, v2: 1, f1: 0, f2: 1), P3Edge(v1: 1, v2: 2, f1: 0, f2: 1), P3Edge(v1: 2, v2: 0, f1: 0, f2: 1)]
        return (faces, edges)
    }

    static func hull(_ input: [V3]) -> P3HullBuild? {
        var pts: [V3] = []
        for p in input where p.x.isFinite && p.y.isFinite && p.z.isFinite {
            if !pts.contains(where: { lenSq3($0 - p) < 1e-8 }) { pts.append(p) }
            if pts.count >= p3MaxPolyVertices { break }
        }
        guard pts.count >= 4 else { return nil }
        var lo = pts[0], hi = pts[0]
        for p in pts { lo = vmin3(lo, p); hi = vmax3(hi, p) }
        let scale = max(len3(hi - lo), 1e-3)
        let eps = 1e-4 * scale
        let n = pts.count
        var planes: [(V3, Float, [Int])] = []
        for i in 0..<n {
            for j in (i + 1)..<n {
                for k in (j + 1)..<n {
                    var normal = cross3(pts[j] - pts[i], pts[k] - pts[i])
                    let l = len3(normal)
                    if l < 1e-6 * scale * scale { continue }
                    normal /= l
                    var d = dot3(normal, pts[i])
                    var above = 0, below = 0
                    for m in 0..<n {
                        let s = dot3(normal, pts[m]) - d
                        if s > eps { above += 1 } else if s < -eps { below += 1 }
                    }
                    if above > 0 && below > 0 { continue }
                    if above > 0 { normal = -normal; d = -d }
                    if planes.contains(where: { dot3($0.0, normal) > 1 - 1e-5 && abs($0.1 - d) < eps }) { continue }
                    var on: [Int] = []
                    for m in 0..<n where abs(dot3(normal, pts[m]) - d) <= eps { on.append(m) }
                    planes.append((normal, d, on))
                }
            }
        }
        guard planes.count >= 4 else { return nil }
        var used = [Int](repeating: -1, count: n)
        var verts: [V3] = []
        for p in planes { for m in p.2 where used[m] == -1 { used[m] = verts.count; verts.append(pts[m]) } }
        var faces: [[Int32]] = []
        for p in planes {
            let normal = p.0
            var c = V3.zero
            for m in p.2 { c += pts[m] }
            c /= Float(p.2.count)
            let (t1, t2) = tangentBasis(normal)
            let sorted = p.2.sorted { a, b in
                let da = pts[a] - c, db = pts[b] - c
                return atan2(dot3(da, t2), dot3(da, t1)) < atan2(dot3(db, t2), dot3(db, t1))
            }
            faces.append(sorted.map { Int32(used[$0]) })
        }
        var cleaned: [[Int32]] = []
        for (plane, f) in zip(planes, faces) {
            var loop = f
            var changed = true
            while changed && loop.count > 3 {
                changed = false
                for i in 0..<loop.count {
                    let a = verts[Int(loop[(i + loop.count - 1) % loop.count])], b = verts[Int(loop[i])], c = verts[Int(loop[(i + 1) % loop.count])]
                    if dot3(cross3(b - a, c - b), plane.0) < 1e-6 * scale * scale {
                        loop.remove(at: i)
                        changed = true
                        break
                    }
                }
            }
            cleaned.append(loop)
        }
        var keep = [Bool](repeating: false, count: verts.count)
        for f in cleaned { for v in f { keep[Int(v)] = true } }
        var remap = [Int32](repeating: -1, count: verts.count)
        var finalVerts: [V3] = []
        for i in 0..<verts.count where keep[i] { remap[i] = Int32(finalVerts.count); finalVerts.append(verts[i]) }
        let finalFaces = cleaned.map { $0.map { remap[Int($0)] } }
        return finish(finalVerts, finalFaces)
    }

    static func finish(_ verts: [V3], _ faces: [[Int32]]) -> P3HullBuild {
        var planes: [SIMD4<Float>] = []
        for f in faces {
            var normal = V3.zero
            let c = f.reduce(V3.zero) { $0 + verts[Int($1)] } / Float(f.count)
            for i in 0..<f.count {
                let a = verts[Int(f[i])] - c, b = verts[Int(f[(i + 1) % f.count])] - c
                normal += cross3(a, b)
            }
            normal = norm3(normal)
            planes.append(SIMD4(normal.x, normal.y, normal.z, dot3(normal, c)))
        }
        var edges: [P3Edge] = []
        var owner: [UInt64: Int] = [:]
        for (fi, f) in faces.enumerated() {
            for i in 0..<f.count {
                let a = f[i], b = f[(i + 1) % f.count]
                let key = pairKey(a, b)
                if let e = owner[key] {
                    edges[e].f2 = Int32(fi)
                } else {
                    owner[key] = edges.count
                    edges.append(P3Edge(v1: a, v2: b, f1: Int32(fi), f2: -1))
                }
            }
        }
        for i in 0..<edges.count where edges[i].f2 == -1 { edges[i].f2 = edges[i].f1 }
        return P3HullBuild(verts: verts, faces: faces, planes: planes, edges: edges)
    }

    static func mass(_ h: P3HullBuild, density: Float) -> P3MassData {
        var c0 = V3.zero
        for v in h.verts { c0 += v }
        c0 /= Float(h.verts.count)
        var volume: Float = 0
        var center = V3.zero
        var xx: Float = 0, yy: Float = 0, zz: Float = 0, xy: Float = 0, yz: Float = 0, zx: Float = 0
        for f in h.faces {
            let a = h.verts[Int(f[0])] - c0
            for i in 1..<(f.count - 1) {
                let b = h.verts[Int(f[i])] - c0, c = h.verts[Int(f[i + 1])] - c0
                let det = dot3(a, cross3(b, c))
                let vol = det / 6
                volume += vol
                center += vol * (a + b + c) / 4
                @inline(__always) func s(_ i: Int, _ j: Int) -> Float {
                    det / 120 * (2 * (a[i] * a[j] + b[i] * b[j] + c[i] * c[j]) + a[i] * b[j] + a[j] * b[i] + a[i] * c[j] + a[j] * c[i] + b[i] * c[j] + b[j] * c[i])
                }
                xx += s(0, 0); yy += s(1, 1); zz += s(2, 2)
                xy += s(0, 1); yz += s(1, 2); zx += s(2, 0)
            }
        }
        guard volume > 1e-9 else { return P3MassData(mass: 0, center: c0, inertia: M3(0)) }
        center /= volume
        let mass = density * volume
        var cov = M3(rows: [V3(xx, xy, zx), V3(xy, yy, yz), V3(zx, yz, zz)]) * density
        cov = cov - mass * outer(center, center)
        let tr = cov[0][0] + cov[1][1] + cov[2][2]
        let inertia = M3(diagonal: V3(repeating: tr)) - cov
        return P3MassData(mass: mass, center: center + c0, inertia: inertia)
    }

    static func outer(_ a: V3, _ b: V3) -> M3 {
        M3(columns: (a * b.x, a * b.y, a * b.z))
    }
}

enum P3Mass {
    static func sphere(_ r: Float, density: Float) -> P3MassData {
        let m = density * 4 / 3 * Float.pi * r * r * r
        return P3MassData(mass: m, center: .zero, inertia: M3(diagonal: V3(repeating: 0.4 * m * r * r)))
    }

    static func box(_ h: V3, density: Float) -> P3MassData {
        let m = density * 8 * h.x * h.y * h.z
        let s = h * 2
        return P3MassData(mass: m, center: .zero, inertia: M3(diagonal: V3(s.y * s.y + s.z * s.z, s.x * s.x + s.z * s.z, s.x * s.x + s.y * s.y) * (m / 12)))
    }

    static func capsule(halfHeight hh: Float, radius r: Float, density: Float) -> P3MassData {
        let cylH = 2 * hh
        let mc = density * Float.pi * r * r * cylH
        let ms = density * 4 / 3 * Float.pi * r * r * r
        let iy = mc * r * r / 2 + ms * 2 * r * r / 5
        let ixc = mc * (3 * r * r + cylH * cylH) / 12
        let ixs = ms * (2 * r * r / 5 + cylH * cylH / 4 + 3 * cylH * r / 8)
        let ix = ixc + ixs
        return P3MassData(mass: mc + ms, center: .zero, inertia: M3(diagonal: V3(ix, iy, ix)))
    }

    static func transformed(_ m: P3MassData, _ xf: P3Transform) -> P3MassData {
        let r = M3(xf.q)
        let c = xf.apply(m.center)
        return P3MassData(mass: m.mass, center: c, inertia: r * m.inertia * r.transpose)
    }

    static func shift(_ inertia: M3, mass: Float, offset d: V3) -> M3 {
        inertia + mass * (M3(diagonal: V3(repeating: dot3(d, d))) - P3HullBuilder.outer(d, d))
    }
}
