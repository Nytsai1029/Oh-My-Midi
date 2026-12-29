import Foundation
import simd

typealias V2 = SIMD2<Float>
typealias V3 = SIMD3<Float>

/// Indices match `Material` in Trace.metal.
enum Material: UInt32 {
    case lacquer, plate, spruce, steel, copper, nickel, redFelt, brass, damper, whiteFelt, maple, graphite
    case whiteKey, blackKey, keyWood, mahogany, floor, darkWood, darkFelt, leather, slot
}

/// Triangles with smooth normals. Every triangle carries a material and a number that varies its texture.
struct Mesh {
    var positions: [V3] = []
    var normals: [V3] = []
    var indices: [UInt32] = []
    var materials: [UInt32] = []

    mutating func append(_ p: [V3], _ n: [V3], _ i: [UInt32], _ material: Material, part: Int = 0) {
        let base = UInt32(positions.count)
        positions += p
        normals += n
        indices += i.map { $0 + base }
        materials += [UInt32](repeating: material.rawValue | UInt32(part & 0xFFFF) << 8, count: i.count / 3)
    }

    mutating func append(_ other: Mesh) {
        let base = UInt32(positions.count)
        positions += other.positions
        normals += other.normals
        indices += other.indices.map { $0 + base }
        materials += other.materials
    }

    /// Turns everything about a line along the instrument, lifting the treble side.
    mutating func turn(about axis: V3, by angle: Float) {
        positions = positions.map { Self.turned($0, about: axis, by: angle) }
        normals = normals.map { Self.turned($0, about: .zero, by: angle) }
    }
    static func turned(_ p: V3, about axis: V3, by angle: Float) -> V3 {
        let d = p - axis, c = cos(angle), s = sin(angle)
        return axis + V3(d.x * c - d.z * s, d.y, d.x * s + d.z * c)
    }

    static func smoothNormals(_ p: [V3], _ i: [UInt32]) -> [V3] {
        var n = [V3](repeating: .zero, count: p.count)
        for t in stride(from: 0, to: i.count, by: 3) {
            let a = Int(i[t]), b = Int(i[t + 1]), c = Int(i[t + 2])
            // Unnormalised, so large faces dominate and fillets stay crisp.
            let face = cross(p[b] - p[a], p[c] - p[a])
            n[a] += face; n[b] += face; n[c] += face
        }
        return n.map { length_squared($0) > 0 ? normalize($0) : V3(0, 0, 1) }
    }

    /// A box with rounded edges, bent by `shape` before normals are taken.
    mutating func box(_ lo: V3, _ hi: V3, round r: Float, steps: Int = 3, _ material: Material, part: Int = 0, shape: (V3) -> V3 = { $0 }) {
        var p: [V3] = [], ids: [SIMD3<Int32>: UInt32] = [:], idx: [UInt32] = []
        let c = (lo + hi) / 2, h = (hi - lo) / 2, core = max(h - r, V3(repeating: 0))
        let radius = min(V3(repeating: r), h)
        let count = 2 * steps + 1
        func vertex(_ g: SIMD3<Int32>) -> UInt32 {
            if let id = ids[g] { return id }
            var s = V3(), base = V3()
            for a in 0..<3 {
                let k = Int(g[a])
                base[a] = k <= steps ? -core[a] : core[a]
                let t = k <= steps ? Float(k) / Float(steps) - 1 : Float(k - steps - 1) / Float(steps)
                s[a] = tan(t * .pi / 4)
            }
            let id = UInt32(p.count)
            p.append(shape(c + base + normalize(s) * radius))
            ids[g] = id
            return id
        }
        for axis in 0..<3 {
            for side in 0..<2 {
                let u = (axis + 1) % 3, v = (axis + 2) % 3
                for i in 0..<count { for j in 0..<count {
                    func at(_ a: Int, _ b: Int) -> UInt32 {
                        var g = SIMD3<Int32>()
                        g[axis] = side == 0 ? 0 : Int32(count); g[u] = Int32(a); g[v] = Int32(b)
                        return vertex(g)
                    }
                    let q = [at(i, j), at(i + 1, j), at(i + 1, j + 1), at(i, j + 1)]
                    idx += side == 1 ? [q[0], q[1], q[2], q[0], q[2], q[3]] : [q[0], q[2], q[1], q[0], q[3], q[2]]
                } }
            }
        }
        append(p, Self.smoothNormals(p, idx), idx, material, part: part)
    }

    /// A round wire through points.
    mutating func tube(_ path: [V3], radius: Float, sides: Int = 12, _ material: Material, part: Int = 0) {
        guard path.count > 1 else { return }
        var p: [V3] = [], n: [V3] = [], idx: [UInt32] = []
        var up = abs(normalize(path[1] - path[0]).z) > 0.9 ? V3(1, 0, 0) : V3(0, 0, 1)
        for k in path.indices {
            let before = k > 0 ? normalize(path[k] - path[k - 1]) : normalize(path[1] - path[0])
            let after = k < path.count - 1 ? normalize(path[k + 1] - path[k]) : before
            let along = normalize(before + after)
            let side = normalize(cross(along, up))
            up = normalize(cross(side, along))
            for s in 0..<sides {
                let a = Float(s) / Float(sides) * 2 * .pi
                let normal = side * cos(a) + up * sin(a)
                n.append(normal)
                p.append(path[k] + normal * radius)
            }
        }
        let m = UInt32(sides)
        for k in 0..<UInt32(path.count - 1) { for s in 0..<m {
            let a = k * m + s, b = k * m + (s + 1) % m
            idx += [a, b, b + m, a, b + m, a + m]
        } }
        append(p, n, idx, material, part: part)
    }

    /// A turned part: profile of (radius, height) around an axis.
    mutating func lathe(_ profile: [V2], at base: V3, axis: V3 = V3(0, 0, 1), sides: Int = 24, _ material: Material, part: Int = 0) {
        let w = normalize(axis), u = normalize(cross(abs(w.x) < 0.9 ? V3(1, 0, 0) : V3(0, 1, 0), w)), v = cross(w, u)
        var p: [V3] = [], idx: [UInt32] = []
        for q in profile { for s in 0..<sides {
            let a = Float(s) / Float(sides) * 2 * .pi
            p.append(base + (u * cos(a) + v * sin(a)) * q.x + w * q.y)
        } }
        let m = UInt32(sides)
        for k in 0..<UInt32(profile.count - 1) { for s in 0..<m {
            let a = k * m + s, b = k * m + (s + 1) % m
            idx += [a, b, b + m, a, b + m, a + m]
        } }
        append(p, Self.smoothNormals(p, idx), idx, material, part: part)
    }

    /// Runs a cross-section of (offset to the left of the path, height) along a plan curve. Sharp profile corners need doubled points.
    mutating func sweep(_ path: [V2], closed: Bool = false, profile: [V2], _ material: Material, part: Int = 0) {
        var p: [V3] = [], idx: [UInt32] = []
        let count = path.count
        for k in 0..<count {
            let a = path[closed ? (k + count - 1) % count : max(0, k - 1)], b = path[closed ? (k + 1) % count : min(count - 1, k + 1)]
            let t = normalize(b - a), left = V2(-t.y, t.x)
            for q in profile { p.append(V3(path[k] + left * q.x, q.y)) }
        }
        let m = UInt32(profile.count)
        for k in 0..<UInt32(closed ? count : count - 1) { for s in 0..<(m - 1) {
            let a = k * m + s, b = ((k + 1) % UInt32(count)) * m + s
            idx += [a, b, b + 1, a, b + 1, a + 1]
        } }
        append(p, Self.smoothNormals(p, idx), idx, material, part: part)
    }

    /// A surface seen from above: `field` gives (signed distance to the outline, negative inside; height).
    /// Its edge follows the outline exactly and drops by `skirt`, or down to `foot`. `place` moves the finished surface.
    mutating func relief(_ lo: V2, _ hi: V2, step: Float, skirt: Float, foot: Float? = nil, _ material: Material, part: Int = 0, place: (V3) -> V3 = { $0 }, field: @escaping @Sendable (V2) -> V2) {
        let nx = Int(((hi.x - lo.x) / step).rounded(.up)) + 1, ny = Int(((hi.y - lo.y) / step).rounded(.up)) + 1
        var values = [V2](repeating: .zero, count: nx * ny)
        values.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let out = buffer
            DispatchQueue.concurrentPerform(iterations: ny) { j in
                for i in 0..<nx { out[j * nx + i] = field(lo + V2(Float(i), Float(j)) * step) }
            }
        }
        var p: [V3] = [], idx: [UInt32] = [], rims: [(UInt32, UInt32)] = []
        let none = UInt32.max
        var corner = [UInt32](repeating: none, count: nx * ny), across = corner, along = corner
        func at(_ i: Int, _ j: Int) -> UInt32 {
            let k = j * nx + i
            if corner[k] == none { corner[k] = UInt32(p.count); p.append(V3(lo + V2(Float(i), Float(j)) * step, values[k].y)) }
            return corner[k]
        }
        func edge(_ i: Int, _ j: Int, _ horizontal: Bool) -> UInt32 {
            let k = j * nx + i, l = horizontal ? k + 1 : k + nx
            if (horizontal ? across[k] : along[k]) == none {
                let t = min(0.98, max(0.02, values[k].x / (values[k].x - values[l].x)))
                let q = lo + (V2(Float(i), Float(j)) + (horizontal ? V2(t, 0) : V2(0, t))) * step
                if horizontal { across[k] = UInt32(p.count) } else { along[k] = UInt32(p.count) }
                p.append(V3(q, field(q).y))
            }
            return horizontal ? across[k] : along[k]
        }
        for j in 0..<ny - 1 { for i in 0..<nx - 1 {
            let inside = [values[j * nx + i].x < 0, values[j * nx + i + 1].x < 0, values[(j + 1) * nx + i + 1].x < 0, values[(j + 1) * nx + i].x < 0]
            if !inside.contains(true) { continue }
            let corners = [(i, j), (i + 1, j), (i + 1, j + 1), (i, j + 1)]
            let edges = [(i, j, true), (i + 1, j, false), (i, j + 1, true), (i, j, false)]
            var loop: [(UInt32, Bool)] = []
            for c in 0..<4 {
                if inside[c] { loop.append((at(corners[c].0, corners[c].1), false)) }
                if inside[c] != inside[(c + 1) % 4] { let e = edges[c]; loop.append((edge(e.0, e.1, e.2), true)) }
            }
            for k in 1..<(loop.count - 1) { idx += [loop[0].0, loop[k].0, loop[k + 1].0] }
            for k in loop.indices where loop[k].1 && loop[(k + 1) % loop.count].1 { rims.append((loop[k].0, loop[(k + 1) % loop.count].0)) }
        } }
        let placed = p.map(place)
        append(placed, Self.smoothNormals(placed, idx), idx, material, part: part)
        guard skirt > 0 || foot != nil else { return }
        var q: [V3] = [], wall: [UInt32] = [], ids: [UInt32: UInt32] = [:]
        func pair(_ v: UInt32) -> UInt32 {
            if let id = ids[v] { return id }
            ids[v] = UInt32(q.count)
            let top = p[Int(v)]
            q += [place(top), place(V3(top.x, top.y, foot ?? top.z - skirt))]
            return ids[v]!
        }
        for (a, b) in rims { let i = pair(a), k = pair(b); wall += [i, i + 1, k + 1, i, k + 1, k] }
        append(q, Self.smoothNormals(q, wall), wall, material, part: part)
    }
}

// MARK: Distances in plan

func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float { let t = min(1, max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t) }
func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
func mix(_ a: V2, _ b: V2, _ t: Float) -> V2 { a + (b - a) * t }
func smax(_ a: Float, _ b: Float, _ k: Float) -> Float { let h = max(k - abs(a - b), 0) / k; return max(a, b) + h * h * k * 0.25 }

func segment(_ p: V2, _ a: V2, _ b: V2) -> (distance: Float, t: Float) {
    let d = b - a, t = min(1, max(0, dot(p - a, d) / max(1e-9, length_squared(d))))
    return (length(p - a - d * t), t)
}

/// Signed distance to a closed outline, negative inside.
struct Outline: @unchecked Sendable {
    let points: [V2]
    private let lo: V2, hi: V2
    init(_ points: [V2]) {
        self.points = points
        lo = points.reduce(points[0], simd_min); hi = points.reduce(points[0], simd_max)
    }
    func callAsFunction(_ p: V2) -> Float {
        let away = length(simd_max(simd_max(lo - p, p - hi), .zero))
        if away > 0.05 { return away }
        return points.withUnsafeBufferPointer { v in
            var best = Float.greatestFiniteMagnitude, inside = false
            var j = v.count - 1
            for i in 0..<v.count {
                let e = v[j] - v[i], w = p - v[i]
                let t = min(1, max(0, dot(w, e) / max(1e-12, length_squared(e))))
                best = min(best, length_squared(w - e * t))
                if (v[i].y > p.y) != (v[j].y > p.y), p.x < (v[j].x - v[i].x) * (p.y - v[i].y) / (v[j].y - v[i].y) + v[i].x { inside.toggle() }
                j = i
            }
            return inside ? -best.squareRoot() : best.squareRoot()
        }
    }
}

func bezier(_ a: V2, _ b: V2, _ c: V2, _ d: V2, _ steps: Int) -> [V2] {
    (0..<steps).map { i in
        let t = Float(i) / Float(steps), s = 1 - t
        return a * (s * s * s) + b * (3 * s * s * t) + c * (3 * s * t * t) + d * (t * t * t)
    }
}
