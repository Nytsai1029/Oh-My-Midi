import Foundation
import simd

/// Where everything sits, in metres. x runs from bass to treble, y from the player to the tail, z up from the white key tops.
/// Overall size and string count are those of a 274 cm concert grand (243 strings). Inner positions are worked out from
/// string length and hammer line, and checked by eye against photographs.
enum Plan {
    static let white: Float = 1.2257 / 52
    static let halfWidth: Float = 0.785
    static let rimTop: Float = 0.262, rimWidth: Float = 0.038, archY: Float = 0.255
    static let keyFront: Float = 0.045, keyBack: Float = 0.200, pivot = V2(0.325, -0.03)
    static let web: Float = 0.106, stringZ: Float = 0.126, board: Float = 0.086
    static let hammerY: Float = 0.742
    static let breaks = [20, 37, 53, 70]

    static func isBlack(_ n: Int) -> Bool { [1, 3, 6, 8, 10].contains((n + 20) % 12) }
    static func keyX(_ n: Int) -> Float {
        let centers: [Float] = [0.5, 0.94, 1.5, 2.06, 2.5, 3.5, 3.91, 4.5, 5.0, 5.5, 6.09, 6.5]
        let midi = n + 20
        return (Float(midi / 12) * 7 + centers[midi % 12] - 38) * white
    }

    static func section(_ n: Int) -> Int { breaks.filter { n > $0 }.count }
    static func isWound(_ n: Int) -> Bool { n <= 20 }
    static func stringCount(_ n: Int) -> Int { n <= 8 ? 1 : n <= 13 ? 2 : 3 }

    /// Speaking length.
    static func speaking(_ n: Int) -> Float {
        n <= 20 ? 2.01 - 0.49 * pow(Float(n - 1) / 19, 1.05) : 0.052 * pow(1.88, Float(88 - n) / 12)
    }
    static func angle(_ n: Int) -> Float {
        let table: [(Float, Float)] = n <= 20 ? [(1, 12.2), (20, 15.6)] : [(21, -6), (40, -3.4), (54, -1.6), (70, 0), (88, 1.6)]
        for k in 1..<table.count where Float(n) <= table[k].0 {
            return mix(table[k - 1].1, table[k].1, (Float(n) - table[k - 1].0) / (table[k].0 - table[k - 1].0)) * .pi / 180
        }
        return 0
    }
    static func direction(_ n: Int) -> V2 { V2(sin(angle(n)), cos(angle(n))) }

    static func front(_ n: Int) -> V2 {
        let x = (Float(n) - 44.5) * 0.01395 + 0.020 * Float(section(n) - 2)
        let ratio: Float = n <= 50 ? 0.125 : mix(0.125, 0.07, Float(n - 50) / 38)
        return V2(x, hammerY - speaking(n) * ratio)
    }
    static func bridge(_ n: Int) -> V2 { front(n) + direction(n) * speaking(n) }
    static func hitchGap(_ n: Int) -> Float { n <= 20 ? 0.092 : mix(0.125, 0.045, Float(n - 21) / 67) }
    static func hitch(_ n: Int) -> V2 { bridge(n) + direction(n) * hitchGap(n) }

    static func stringRadius(_ n: Int) -> Float {
        if n <= 20 { return mix(0.0032, 0.0014, pow(Float(n - 1) / 19, 0.8)) }
        return mix(0.00060, 0.00040, Float(n - 21) / 67)
    }
    static func stringHeight(_ n: Int) -> (front: Float, back: Float) { n <= 20 ? (0.133, 0.153) : (stringZ, stringZ - 0.003) }

    /// Offsets of a note's strings across their run.
    static func spread(_ n: Int) -> [Float] {
        switch stringCount(n) {
        case 1: return [0]
        case 2: return [-0.0032, 0.0032]
        default: return n <= 20 ? [-0.0042, 0, 0.0042] : [-0.0034, 0, 0.0034]
        }
    }

    // MARK: Outlines

    /// Outer rim, from the bass arm round the tail to the treble arm.
    static let rim: [V2] = {
        let w = halfWidth
        var p = (0..<30).map { V2(-w, mix(archY, 2.40, Float($0) / 30)) }
        p += bezier(V2(-w, 2.40), V2(-w, 2.63), V2(-0.62, 2.74), V2(-0.34, 2.74), 28)
        p += bezier(V2(-0.34, 2.74), V2(-0.02, 2.74), V2(0.055, 2.50), V2(0.165, 2.14), 36)
        p += bezier(V2(0.165, 2.14), V2(0.265, 1.81), V2(0.33, 1.63), V2(0.52, 1.42), 32)
        p += bezier(V2(0.52, 1.42), V2(0.67, 1.255), V2(w, 1.16), V2(w, 0.93), 28)
        p += (0...16).map { V2(w, mix(0.93, archY, Float($0) / 16)) }
        return p
    }()

    static func inset(_ path: [V2], _ d: Float) -> [V2] {
        path.indices.map { k in
            let t = normalize(path[min(path.count - 1, k + 1)] - path[max(0, k - 1)])
            return path[k] + V2(t.y, -t.x) * d
        }
    }
    /// Inner face of the rim, closed across the front.
    static let inside = Outline(inset(rim, rimWidth))

    /// The cross beam: behind the hammers up to the third break, then the capo bar the treble strings run under.
    static let beam: [V2] = {
        let a = (front(53).x + front(54).x) / 2
        return [V2(-0.72, 0.786), V2(a - 0.05, 0.786), V2(a + 0.02, 0.732), V2(front(60).x, front(60).y - 0.002), V2(front(72).x, front(72).y - 0.002), V2(0.72, front(88).y - 0.002)]
    }()
    static func beamY(_ x: Float) -> Float {
        for k in 1..<beam.count where x <= beam[k].x {
            return mix(beam[k - 1].y, beam[k].y, max(0, (x - beam[k - 1].x) / (beam[k].x - beam[k - 1].x)))
        }
        return beam.last!.y
    }

    static func between(_ n: Int, _ f: (Int) -> V2) -> V2 { (f(n) + f(n + 1)) / 2 }

    static let bassLug = hitch(20) + V2(0.026, 0.004)
    /// `lands`: the far end runs down into the web instead of meeting another strut.
    struct Strut { var points: [V2]; var half: Float; var top: Float; var lands = true; var swells = true }
    static let struts: [Strut] = {
        let node = V2(between(20, front).x, 0.786)
        var s = [Strut(points: beam, half: 0.0125, top: 0.178, lands: false)]
        for b in breaks {
            let p = between(b, front)
            s.append(Strut(points: [V2(p.x, beamY(p.x)), V2(p.x, 0.322)], half: 0.0072, top: b == 20 ? 0.172 : 0.166, lands: false, swells: false))
        }
        s.append(Strut(points: [node, V2(-0.676, 1.70)], half: 0.0125, top: 0.196))
        s.append(Strut(points: [node, bassLug], half: 0.0135, top: 0.196))
        for b in breaks.dropFirst() {
            let p = between(b, front), h = between(b, hitch)
            s.append(Strut(points: [V2(p.x, beamY(p.x)), h + direction(b) * 0.045], half: 0.0105, top: 0.180))
        }
        return s
    }()

    static let holes: [(V2, Float)] = [
        (V2(0.078, 1.850), 0.034), (V2(0.075, 1.555), 0.034), (V2(0.175, 1.690), 0.033), (V2(0.215, 1.350), 0.031),
        (V2(0.365, 1.240), 0.028), (V2(-0.545, 2.520), 0.034), (V2(-0.375, 2.565), 0.031),
    ]
    static let bolts: [V2] = [V2(-0.676, 1.70), bassLug, between(37, hitch) + V2(0, 0.045), between(53, hitch) + V2(0, 0.045),
                              between(70, hitch) + V2(0, 0.045)]

    /// Openings in the iron: the main one over the soundboard, one round the bass bridge, one over the hammers.
    static let mainWindow: Outline = {
        var p = [V2(-0.668, 0.782)]
        p += stride(from: Float(-0.6), through: 0.68, by: 0.04).map { V2($0, beamY($0) + 0.004) }
        p.append(V2(0.690, 0.754)); p.append(V2(0.692, 0.817))
        p += stride(from: 88, through: 21, by: -1).map { hitch($0) - direction($0) * 0.020 }
        p += [V2(-0.592, 2.365), V2(-0.640, 2.330), V2(-0.668, 2.250)]
        return Outline(p)
    }()
    static let bassBridge = (1...20).map(bridge)
    static let hammerWindow: Outline = {
        let last = breaks[2]
        var p = (1...last).map { front($0) + V2(0, 0.010) }
        p.insert(V2(-0.668, front(1).y + 0.010), at: 0)
        p.append(V2(between(last, front).x, front(last).y + 0.010))
        p += [V2(between(last, front).x, 0.777), V2(-0.668, 0.784)]
        return Outline(p)
    }()
    /// Scallops along the bent side, where the board shows between the plate's lugs.
    static let scallops: [(V2, V2, Float)] = {
        let bent = inside.points.filter { $0.x > -0.25 && $0.y > 1.1 }
        func at(_ y: Float) -> V2 { bent.min { abs($0.y - y) < abs($1.y - y) }! }
        return [(2.47, 2.31), (1.97, 1.81), (1.73, 1.58), (1.505, 1.40), (1.335, 1.25)].map { (at($0.0), at($0.1), 0.023) }
    }()

    static func polyline(_ p: V2, _ points: [V2]) -> Float {
        var best = Float.greatestFiniteMagnitude
        for k in 1..<points.count { best = min(best, segment(p, points[k - 1], points[k]).distance) }
        return best
    }

    /// The cast iron plate: signed distance to its outline, and height.
    static func plate(_ p: V2) -> V2 {
        var out = max(inside(p) + 0.004, 0.327 - p.y)
        if out > 0.03 { return V2(out, web) }
        out = max(out, -mainWindow(p))
        out = max(out, -hammerWindow(p))
        out = max(out, 0.052 - polyline(p, bassBridge))
        for s in scallops { out = max(out, s.2 - segment(p, s.0, s.1).distance) }
        var ring: Float = 0
        for (c, r) in holes {
            let d = simd_length(p - c) - r
            out = max(out, -d)
            ring = max(ring, 0.0100 * exp(-pow((d - 0.0075) / 0.0058, 2)) + 0.0030 * exp(-pow(d / 0.030, 2)))
        }
        // Cast edges are thickened and rounded over.
        var z = web + ring + 0.0035 * exp(-pow((out + 0.009) / 0.007, 2)) * smoothstep(0.42, 0.62, p.y)
        z -= max(0, out) * 4
        let r: Float = 0.0045
        if out > -r { let k = min(r, r + out); z -= r - (r * r - k * k).squareRoot() }
        // The rim side carries a shallow flange.
        z += 0.010 * (1 - smoothstep(0.022, 0.044, -inside(p))) * smoothstep(0.0, 0.05, -inside(p) + 0.05)
        var mask = out
        for s in struts {
            var d = Float.greatestFiniteMagnitude, t: Float = 0, total: Float = 0, along: Float = 0
            for k in 1..<s.points.count {
                let q = segment(p, s.points[k - 1], s.points[k]), l = length(s.points[k] - s.points[k - 1])
                if q.distance < d { d = q.distance; along = total + q.t * l }
                total += l
            }
            t = along / total
            guard d < s.half + 0.05 else { continue }
            // Struts swell where they meet the rest of the casting.
            let ends = exp(-(s.swells ? min(along, total - along) : along) / 0.030)
            let half = s.half + 0.007 * ends
            let e: Float = 0.0035, q = max(0, d - half + e)
            let landing = s.lands ? smoothstep(0.085, 0.004, total - along) : 0
            let profile = mix(s.top, web + 0.020, landing) + 0.004 * sin(.pi * t) - ((q * q + e * e).squareRoot() - e) * 3.4 - ends * 0.004
            z = smax(z, profile, 0.022)
            mask = min(mask, d - half - 0.0095)
        }
        return V2(mask, z)
    }

    /// Front edge of the soundboard.
    static func boardFront(_ x: Float) -> Float { x < 0.12 ? 0.817 : x < 0.40 ? mix(0.817, 0.780, (x - 0.12) / 0.28) : mix(0.780, 0.764, (x - 0.40) / 0.35) }

    static let damperCount = 69
    static func damper(_ n: Int) -> (center: V2, length: Float) {
        let start: Float = n <= 53 ? 0.810 : 0.770
        let l: Float = n <= 20 ? mix(0.112, 0.098, Float(n) / 20) : n <= 53 ? mix(0.092, 0.066, Float(n - 21) / 32) : mix(0.058, 0.040, Float(n - 54) / 15)
        let f = front(n), d = direction(n)
        return (f + d * ((start + l / 2 - f.y) / d.y), l)
    }

    struct Wire { var note: Int; var path: [V3]; var radius: Float; var speaking: (V3, V3) }
    /// Every string from its tuning pin to its hitch pin.
    static let strings: [Wire] = {
        var wires: [Wire] = []
        for n in 1...88 {
            let f = front(n), d = direction(n), side = V2(d.y, -d.x), b = bridge(n), h = stringHeight(n), r = stringRadius(n)
            let offsets = spread(n)
            for (k, o) in offsets.enumerated() {
                let pin = tuningPin(n, k)
                let core = isWound(n) ? r * 0.45 : r
                let a = f + side * o, c = b + side * o, e = hitch(n) + side * (o * 0.75)
                let stagger = d * 0.0085, kick = side * 0.0011
                var path = [V3(pin + V2(0.0040, 0), web + 0.0085), V3(mix(pin, a, 0.55) , web + 0.0135), V3(a - d * 0.010, h.front - 0.002), V3(a, h.front)]
                path += [V3(c - stagger + kick, h.back), V3(c + stagger - kick, h.back), V3(mix(c + stagger, e, 0.5), h.back - 0.003), V3(e, web + 0.010)]
                wires.append(Wire(note: n, path: path, radius: core, speaking: (V3(a, h.front), V3(c - stagger, h.back))))
            }
        }
        return wires
    }()

    /// Staggered rows that fill the field between the front flange and the stringing cloth.
    static func tuningPin(_ n: Int, _ k: Int) -> V2 {
        let f = front(n), near: Float = 0.360, far = min(f.y - (n <= 20 ? 0.080 : 0.092), 0.590)
        let rows = n <= 8 ? 3 : n <= 13 ? 4 : 6
        let row = n <= 8 ? n % 3 : k * 2 + n % 2
        let depth = min(0.0262, (far - near) / Float(rows - 1))
        return V2(f.x - 0.004 + (stringCount(n) == 1 ? 0 : Float(k) - Float(stringCount(n) - 1) / 2) * 0.0042, far - Float(rows - 1 - row) * depth)
    }
}
