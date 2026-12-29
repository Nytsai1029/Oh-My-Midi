import CoreGraphics
import CoreText
import Foundation
import simd

/// Which moving parts are out of their resting place.
struct Pose {
    var pressed: Set<Int> = []
    var pedal = false
    var hasStrings = true
}

/// Builds the instrument. `still` never moves, `moving` depends on the pose, and `lid` may be on or off.
enum Grand {
    static func still() -> Mesh {
        var m = Mesh()
        body(&m)
        plate(&m)
        board(&m)
        lettering(&m)
        pins(&m)
        bridges(&m)
        stand(&m)
        ground(&m)
        return m
    }

    static func moving(_ pose: Pose) -> Mesh {
        var m = Mesh()
        for n in 1...88 { key(&m, n, down: pose.pressed.contains(n)) }
        for n in 1...Plan.damperCount { damper(&m, n, up: pose.pressed.contains(n) || pose.pedal) }
        for n in 1...88 { hammer(&m, n, up: pose.pressed.contains(n)) }
        if pose.hasStrings { strings(&m) }
        return m
    }

    // MARK: Case

    private static func arc(_ c: V2, _ r: Float, _ from: Float, _ to: Float, _ steps: Int = 5) -> [V2] {
        (0...steps).map { let a = mix(from, to, Float($0) / Float(steps)) * .pi / 180; return c + V2(cos(a), sin(a)) * r }
    }

    private static func body(_ m: inout Mesh) {
        let top = Plan.rimTop, w = Plan.rimWidth, r: Float = 0.0032
        // Offsets are to the left of the path, which runs clockwise, so the inside of the case is negative.
        var profile = [V2(-0.030, -0.128), V2(-0.003, -0.128), V2(0, -0.125), V2(0, top - r)]
        profile += arc(V2(-r, top - r), r, 0, 90)
        profile += arc(V2(-w + r, top - r), r, 90, 180)
        profile += [V2(-w, top - 0.030)]
        m.sweep(Plan.rim, profile: profile, .lacquer, part: 1)
        m.sweep(Plan.rim, profile: [V2(-w, top - 0.030), V2(-w - 0.0008, top - 0.031), V2(-w - 0.0008, 0.02)], .mahogany, part: 2)

        // Arms: low at the keys, sweeping up to the rim.
        for s in [Float(-1), 1] {
            let x0 = Plan.halfWidth - 0.092, x1 = Plan.halfWidth
            m.relief(V2(s < 0 ? -x1 : x0, -0.012) - 0.004, V2(s < 0 ? -x0 : x1, Plan.archY) + 0.004, step: 0.0015, skirt: 0, foot: -0.128, .lacquer, part: 3) { p in
                let q = V2(abs(p.x), p.y), c = V2((x0 + x1) / 2, (Plan.archY - 0.012) / 2), h = V2((x1 - x0) / 2, (Plan.archY + 0.012) / 2)
                let e = simd_abs(q - c) - h + 0.010
                let d = length(simd_max(e, .zero)) + min(max(e.x, e.y), 0) - 0.010
                let rise = smoothstep(0.050, 0.215, p.y)
                var z = mix(0.040, Plan.rimTop, rise * rise * (1.6 - 0.6 * rise)) - 0.030 * pow(max(0, 0.030 - p.y) / 0.042, 2)
                let k = max(0, 0.005 + d)
                z -= 0.005 - max(0, 0.005 * 0.005 - k * k).squareRoot()
                return V2(d, z)
            }
            // Cheek blocks beside the keys.
            m.box(V3(s < 0 ? -x0 + 0.0006 : 0.6150, 0.004, -0.10), V3(s < 0 ? -0.6150 : x0 - 0.0006, 0.216, 0.017), round: 0.0035, .lacquer, part: 4)
            // Rails that carry the music desk.
            m.box(V3(s < 0 ? -0.7465 : 0.7060, 0.318, 0.150), V3(s < 0 ? -0.7060 : 0.7465, 0.640, 0.196), round: 0.002, .lacquer, part: 5)
        }
        m.box(V3(-0.6930, -0.004, -0.10), V3(0.6930, 0.0375, -0.0085), round: 0.004, .lacquer, part: 6)
        // Fallboard, open and leaning back, with its rounded lip.
        m.box(V3(-0.6920, 0.2015, 0.010), V3(0.6920, 0.2235, 0.172), round: 0.0045, .lacquer, part: 7) { p in V3(p.x, p.y + (p.z - 0.01) * 0.17, p.z) }
        m.box(V3(-0.6910, 0.2010, 0.0045), V3(0.6910, 0.2130, 0.0145), round: 0.003, .lacquer, part: 8)
        m.box(V3(-0.6135, 0.1965, 0.001), V3(0.6135, 0.2050, 0.0062), round: 0.0012, .redFelt, part: 1)
        // Stretcher between the fallboard and the plate.
        m.box(V3(-0.7465, 0.2520, 0.060), V3(0.7465, 0.3180, 0.214), round: 0.0045, .lacquer, part: 9)
        // Dark well under the hammers.
        m.box(V3(-0.745, 0.30, -0.10), V3(0.745, 0.817, -0.035), round: 0.001, .darkWood, part: 1)
        m.box(V3(-0.700, 0.602, 0.010), V3(0.700, 0.637, 0.036), round: 0.003, .darkWood, part: 2)
    }

    private static func screw(_ m: inout Mesh, _ at: V3, radius r: Float, _ material: Material, turn: Float, up: Bool = true) {
        let side: Float = up ? 1 : -1
        m.lathe([V2(r, -0.001), V2(r, r * 0.12), V2(r * 0.94, r * 0.22), V2(r * 0.55, r * 0.34), V2(0, r * 0.38)], at: at, axis: V3(0, 0, side), sides: 22, material)
        let c = cos(turn), s = sin(turn)
        m.box(V3(-r * 0.86, -r * 0.10, 0), V3(r * 0.86, r * 0.10, r * 0.40), round: 0.0001, steps: 1, .slot) { p in at + V3(p.x * c - p.y * s, p.x * s + p.y * c, p.z * side) }
    }

    // MARK: Lid

    /// The hinges on the spine, and the raised lid when it is on. Its front part is folded back over the rest.
    static func lid(isOn: Bool) -> Mesh {
        var m = Mesh()
        let axis = V3(-0.7835, 0, Plan.rimTop + 0.002)
        // The front part reaches past the first hinge of the bare piano, so with the lid on that one sits farther back.
        let hinges: [Float] = [isOn ? 0.72 : 0.62, 1.36, 2.10]
        func leaf(_ y: Float, up: Bool) {
            let z = Plan.rimTop + (up ? 0.0022 : 0.0035)
            m.box(V3(-0.7800, y - 0.045, up ? z - 0.0032 : z), V3(-0.7510, y + 0.045, up ? z : z + 0.0032), round: 0.0008, .brass, part: 1)
            for o in [Float(-0.030), 0, 0.030] { screw(&m, V3(-0.7650 + (o == 0 ? 0.006 : -0.004), y + o, z), radius: 0.0040, .brass, turn: o * 90 + y, up: up) }
        }
        for y in hinges {
            leaf(y, up: true)
            m.tube([V3(axis.x, y - 0.045, axis.z), V3(axis.x, y + 0.045, axis.z)], radius: 0.0038, .brass, part: 2)
        }
        guard isOn else { return m }
        let still = m
        m = Mesh()

        // Built lying closed, then turned about the hinges.
        let fold: Float = 0.66, low = Plan.rimTop + 0.0055, thick: Float = 0.022, high = low + thick, corner: Float = 0.010, side = Plan.halfWidth + 0.010
        var outline = arc(V2(axis.x + corner, fold + corner), corner, 270, 180)
        outline += Plan.inset(Plan.rim, -0.010).filter { $0.y > fold + corner + 0.02 }.map { V2(max($0.x, axis.x), $0.y) }
        outline += arc(V2(side - corner, fold + corner), corner, 0, -90)
        slab(&m, outline, around: V2(-0.30, 1.20), low, high, part: 60)
        let near = fold + 0.002, far = near + 0.430
        slab(&m, arc(V2(axis.x + corner, near + corner), corner, 270, 180) + arc(V2(axis.x + corner, far - corner), corner, 180, 90)
             + arc(V2(side - corner, far - corner), corner, 90, 0) + arc(V2(side - corner, near + corner), corner, 0, -90), around: V2(0, (near + far) / 2), high + 0.003, high + 0.003 + thick, part: 61)
        m.tube([V3(axis.x + 0.012, fold - 0.001, high + 0.0015), V3(side - 0.012, fold - 0.001, high + 0.0015)], radius: 0.0034, .brass, part: 3)
        for y in hinges { leaf(y, up: false) }
        // Rubber buttons keep the lid off the rim.
        let rest = Plan.inset(Plan.rim, 0.019)
        for (x, y) in [(Float(0.766), Float(0.90)), (0.51, 1.40), (0.14, 2.14), (-0.34, 2.72)] {
            let at = rest.min { length($0 - V2(x, y)) < length($1 - V2(x, y)) }!
            m.lathe([V2(0.0085, 0), V2(0.0085, 0.0035), V2(0.0070, 0.0050), V2(0, 0.0050)], at: V3(at, low), axis: V3(0, 0, -1), .darkFelt, part: 1)
        }
        // The prop stands square to the lid, on a pivot inside the rim.
        let angle: Float = 42 * .pi / 180, foot = V3(0.726, 0.800, 0.232), reach = (foot.x - axis.x) * cos(angle) + (foot.z - axis.z) * sin(angle), socket = V3(axis.x + reach, foot.y, low)
        m.lathe([V2(0.024, 0), V2(0.024, 0.0025), V2(0.018, 0.0035), V2(0.017, 0.011), V2(0.0125, 0.011), V2(0.0115, 0.003), V2(0, 0.003)], at: socket, axis: V3(0, 0, -1), sides: 40, .brass, part: 4)
        m.turn(about: axis, by: angle)

        let head = Mesh.turned(socket, about: axis, by: angle), along = normalize(head - foot), across = V3(along.z, 0, -along.x), tall = length(head - foot)
        m.box(V3(-0.0095, -0.0170, -0.018), V3(0.0095, 0.0170, tall - 0.004), round: 0.0040, .lacquer, part: 62) { p in
            foot + across * p.x + V3(0, p.y * mix(1, 0.60, smoothstep(0.15, 1, p.z / tall)), 0) + along * p.z
        }
        m.box(V3(0.7385, foot.y - 0.030, foot.z - 0.024), V3(0.7475, foot.y + 0.030, foot.z + 0.018), round: 0.0015, .brass, part: 5)
        for s in [Float(-1), 1] {
            m.box(V3(foot.x - 0.013, foot.y + s * 0.0205 - 0.0025, foot.z - 0.015), V3(0.7420, foot.y + s * 0.0205 + 0.0025, foot.z + 0.013), round: 0.0010, .brass, part: 6)
            m.lathe([V2(0.0060, 0), V2(0.0060, 0.0015), V2(0.0035, 0.0030), V2(0, 0.0032)], at: V3(foot.x, foot.y + s * 0.0228, foot.z), axis: V3(0, s, 0), .brass, part: 7)
        }
        m.append(still)
        return m
    }

    /// A board with rounded edges. Every point of the outline, which runs clockwise, must be in sight of `middle`.
    private static func slab(_ m: inout Mesh, _ outline: [V2], around middle: V2, _ low: Float, _ high: Float, part: Int) {
        let r: Float = 0.0035, lip = -r - 0.006
        let profile = [V2(lip, low)] + arc(V2(-r, low + r), r, -90, 0) + arc(V2(-r, high - r), r, 0, 90) + [V2(lip, high)]
        let first = m.positions.count, count = outline.count
        m.sweep(outline, closed: true, profile: profile, .lacquer, part: part)
        for (row, z) in [(0, low), (profile.count - 1, high)] {
            let edge = (0..<count).map { m.positions[first + $0 * profile.count + row] }
            m.append(edge + [V3(middle, z)], [V3](repeating: V3(0, 0, z == low ? -1 : 1), count: count + 1), (0..<count).flatMap { [UInt32($0), UInt32(($0 + 1) % count), UInt32(count)] }, .lacquer, part: part)
        }
    }

    // MARK: Iron and wood

    private static func plate(_ m: inout Mesh) {
        m.relief(V2(-0.76, 0.32), V2(0.76, 2.72), step: 0.0014, skirt: 0.013, .plate, part: 1) { Plan.plate($0) }
        for (k, b) in Plan.bolts.enumerated() {
            let z = Plan.plate(b).y
            m.lathe([V2(0.0125, -0.004), V2(0.0125, 0.003), V2(0.0115, 0.0045), V2(0.0088, 0.005), V2(0.0084, 0.0165), V2(0.0072, 0.0185), V2(0.0035, 0.0190), V2(0.0030, 0.0150), V2(0, 0.0150)],
                    at: V3(b, z), sides: 28, .nickel, part: k)
        }
        // Big slotted screws through the pin field, and round the flange.
        for n in stride(from: 3, through: 87, by: 6) {
            let p = V2(Plan.front(n).x + 0.007, 0.3400)
            screw(&m, V3(p, Plan.plate(p).y), radius: 0.0072, .nickel, turn: Float(n) * 1.7)
        }
        let flange = Plan.inset(Plan.rim, Plan.rimWidth + 0.021)
        for k in stride(from: 12, to: flange.count - 14, by: 11) {
            let q = Plan.plate(flange[k])
            if q.x < -0.012 { screw(&m, V3(flange[k], q.y), radius: 0.0072, .nickel, turn: Float(k) * 2.3) }
        }
    }

    /// Raised lettering on the iron, painted black. Upright when seen from the bent side.
    private static func lettering(_ m: inout Mesh) {
        let size = V2(0.250, 0.110), scale: Float = 4000, middle = V2(0.497, 1.040)
        let w = Int(size.x * scale), h = Int(size.y * scale)
        var pixels = [UInt8](repeating: 0, count: w * h)
        pixels.withUnsafeMutableBytes { raw in
            let g = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
            func arc(_ text: String, _ font: CTFont, center: CGPoint, radius: CGFloat, spacing: CGFloat, over: Bool) {
                let glyphs = text.map { c in CTLineCreateWithAttributedString(NSAttributedString(string: String(c), attributes: [.init(kCTFontAttributeName as String): font, .init(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)])) }
                let widths = glyphs.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) + spacing }
                var at = -widths.reduce(0, +) / 2
                for (glyph, width) in zip(glyphs, widths) {
                    let a = (at + width / 2) / radius
                    g.saveGState()
                    g.translateBy(x: center.x + sin(a) * radius, y: center.y + (over ? cos(a) : -cos(a)) * radius)
                    g.rotate(by: over ? -a : a)
                    g.textPosition = CGPoint(x: -(width - spacing) / 2, y: 0)
                    CTLineDraw(glyph, g)
                    g.restoreGState()
                    at += width
                }
            }
            let bold = CTFontCreateWithName("Copperplate-Bold" as CFString, 112, nil), light = CTFontCreateWithName("Copperplate" as CFString, 56, nil)
            arc("OH MY MIDI", bold, center: CGPoint(x: w / 2, y: -560), radius: 800, spacing: 14, over: true)
            arc("CONCERT GRAND", light, center: CGPoint(x: w / 2, y: 960), radius: 880, spacing: 12, over: false)
            g.setStrokeColor(gray: 1, alpha: 1)
            g.setLineWidth(7)
            g.strokeEllipse(in: CGRect(x: 8, y: 8, width: w - 16, height: h - 16))
        }
        let ink = pixels
        m.relief(middle - V2(size.y, size.x) / 2, middle + V2(size.y, size.x) / 2, step: 0.00055, skirt: 0.0016, .damper, part: 77) { p in
            // Picture x runs along the instrument, picture y towards the bass.
            let u = (p.y - middle.y + size.x / 2) * scale - 0.5, v = (size.y / 2 + (p.x - middle.x)) * scale - 0.5
            let i = Int(u.rounded(.down)), j = Int(v.rounded(.down))
            guard i >= 0, j >= 0, i < w - 1, j < h - 1 else { return V2(1, Plan.web) }
            func at(_ a: Int, _ b: Int) -> Float { Float(ink[b * w + a]) / 255 }
            let f = V2(u - Float(i), v - Float(j))
            let c = mix(mix(at(i, j), at(i + 1, j), f.x), mix(at(i, j + 1), at(i + 1, j + 1), f.x), f.y)
            return V2(0.5 - c, Plan.web + 0.0009 + 0.0004 * min(1, c))
        }
    }

    private static func board(_ m: inout Mesh) {
        let outline = Outline(Plan.inset(Plan.rim, 0.030))
        m.relief(V2(-0.78, 0.70), V2(0.78, 2.73), step: 0.012, skirt: 0.009, .spruce, part: 1) { p in
            V2(max(outline(p), Plan.boardFront(p.x) - p.y), Plan.board)
        }
    }

    private static func bridges(_ m: inout Mesh) {
        func run(_ notes: ClosedRange<Int>, top: Float, extend: Float) {
            var path = notes.map { Plan.bridge($0) }
            path.insert(path[0] + normalize(path[0] - path[1]) * extend, at: 0)
            path.append(path.last! + normalize(path.last! - path[path.count - 2]) * extend)
            let h: Float = 0.0165, r: Float = 0.0015
            m.sweep(path, profile: [V2(h, Plan.board - 0.002), V2(h, top - r), V2(h - r, top), V2(-h + r, top), V2(-h, top - r), V2(-h, Plan.board - 0.002)], .maple, part: notes.lowerBound)
        }
        run(21...88, top: Plan.stringZ - 0.0037, extend: 0.022)
        run(1...20, top: 0.1495, extend: 0.030)
        for n in 1...88 {
            let b = Plan.bridge(n), d = Plan.direction(n), side = V2(d.y, -d.x), h = Plan.stringHeight(n).back, r = Plan.stringRadius(n) * (n <= 20 ? 0.45 : 1)
            let half = (Plan.spread(n).last! + 0.0021)
            // Graphited notches on both sides.
            for s in [Float(-1), 1] {
                m.box(V3(-half, 0.0078, -0.004), V3(half, 0.0172, 0.0004), round: 0.0003, steps: 1, .graphite, part: n) { p in
                    let q = b + side * p.x + d * (p.y * s)
                    return V3(q, h - r - (n <= 20 ? 0.0016 : 0.0002) + p.z - max(0, p.y - 0.0095) * 0.12)
                }
            }
            for o in Plan.spread(n) { for s in [Float(-1), 1] {
                let q = b + side * (o + s * 0.0013) + d * (s * 0.0085)
                m.lathe([V2(0.0010, -0.003), V2(0.0010, 0.0024), V2(0.0008, 0.0028), V2(0, 0.0030)], at: V3(q, h), axis: V3(side * (-s * 0.32), 1), sides: 8, .copper, part: 900)
            } }
        }
    }

    private static func pins(_ m: inout Mesh) {
        for n in 1...88 {
            let f = Plan.front(n), d = Plan.direction(n), side = V2(d.y, -d.x), h = Plan.stringHeight(n).front
            for k in 0..<Plan.stringCount(n) {
                let p = Plan.tuningPin(n, k), seed = Float((n * 7 + k * 13) % 17) / 17
                let base = V3(p, Plan.web), lean = normalize(V3((seed - 0.5) * 0.03, -0.075 + (seed - 0.5) * 0.02, 1))
                m.lathe([V2(0.0062, -0.001), V2(0.0062, 0.0006), V2(0.0036, 0.0009)], at: base, sides: 16, .darkWood, part: 3)
                m.lathe([V2(0.0035, 0), V2(0.0035, 0.0142), V2(0.0033, 0.0150)], at: base, axis: lean, sides: 18, .nickel, part: n)
                // Squared, tapered head for the tuning hammer.
                let turn = seed * 1.6, u = normalize(cross(lean, V3(cos(turn), sin(turn), 0))), v = cross(lean, u)
                m.box(V3(-0.0031, -0.0031, 0.0145), V3(0.0031, 0.0031, 0.0262), round: 0.0006, steps: 2, .nickel, part: n + 100) { q in
                    let taper = 1 - (q.z - 0.0145) * 18
                    return base + lean * q.z + (u * q.x + v * q.y) * max(0.70, taper)
                }
                // Three turns of wire.
                let wire = Plan.stringRadius(n) * (n <= 20 ? 0.45 : 1), turns = 34
                m.tube((0...turns).map { i in
                    let a = Float(i) / Float(turns) * 3.1 * 2 * .pi
                    return base + lean * (0.0048 + Float(i) / Float(turns) * 0.0036) + (V3(1, 0, 0) * cos(a) + V3(0, 1, 0) * sin(a)) * (0.0035 + wire)
                }, radius: max(wire, 0.0005), sides: 6, .steel, part: n)
            }
            if n <= Plan.breaks[2] { // agraffe
                let half = Plan.spread(n).last! + 0.0026
                m.box(V3(-half, -0.0028, 0), V3(half, 0.0028, h + 0.0052 - Plan.web), round: 0.0012, .brass, part: n) { q in V3(f + side * q.x + d * q.y, Plan.web - 0.001 + q.z) }
            }
            // Hitch pins, each on a dark felt washer.
            let e = Plan.hitch(n), z = Plan.plate(e).y
            for o in Plan.spread(n) {
                let q = e + side * (o * 0.75)
                m.lathe([V2(0.0052, 0), V2(0.0052, 0.0016), V2(0.0045, 0.0020), V2(0, 0.0020)], at: V3(q, z), sides: 12, .darkFelt, part: n)
                m.lathe([V2(0.0019, 0), V2(0.0019, 0.0098), V2(0.0014, 0.0108), V2(0, 0.0110)], at: V3(q + d * 0.0016, z), axis: V3(d * 0.22, 1), sides: 12, .nickel, part: n)
            }
        }
        // Stringing cloth between pins and agraffes, and under the back lengths.
        for (a, b) in [(1, 20), (21, 37), (38, 53), (54, 70), (71, 88)] {
            let near = (a...b).map { Plan.front($0) + V2(0, a >= 54 ? -0.074 : -0.056) }, far = (a...b).map { Plan.front($0) + V2(0, a >= 54 ? -0.030 : -0.014) }
            cloth(&m, near, far, z: Plan.web, thickness: 0.0062, part: a)
            if a == 1 || a == 21 {
                let g: (Int, Float) -> V2 = { n, t in Plan.bridge(n) + Plan.direction(n) * mix(0.028, Plan.hitchGap(n) - 0.014, t) }
                cloth(&m, (a...b).map { g($0, 0.55) }, (a...b).map { g($0, 0.98) }, z: a == 1 ? 0.112 : 0.107, thickness: 0.005, part: a + 200)
            }
            if a > 20 { // aliquot bars under the back lengths
                let bar = (a...b).map { Plan.bridge($0) + Plan.direction($0) * mix(0.030, Plan.hitchGap($0) - 0.030, 0.45) }
                m.sweep(bar, profile: [V2(0.0032, Plan.web - 0.002), V2(0.0030, Plan.stringZ - 0.0082), V2(0.0005, Plan.stringZ - 0.0058), V2(-0.0030, Plan.stringZ - 0.0082), V2(-0.0032, Plan.web - 0.002)], .nickel, part: a)
            }
        }
    }

    private static func cloth(_ m: inout Mesh, _ near: [V2], _ far: [V2], z: Float, thickness: Float, part: Int) {
        var a = near, b = far
        a.insert(a[0] - V2(0.006, 0), at: 0); a.append(a.last! + V2(0.006, 0))
        b.insert(b[0] - V2(0.006, 0), at: 0); b.append(b.last! + V2(0.006, 0))
        let outline = Outline(a + b.reversed())
        let lo = outline.points.reduce(outline.points[0], simd_min) - 0.004, hi = outline.points.reduce(outline.points[0], simd_max) + 0.004
        m.relief(lo, hi, step: 0.0012, skirt: 0.002, .redFelt, part: part) { p in
            // Cut by hand, so the edge wanders.
            let d = outline(p) + 0.0007 * sin(p.x * 310 + p.y * 90) + 0.0005 * sin(p.x * 820)
            let r: Float = 0.0030, k = max(0, d + r)
            return V2(d, z + thickness - (r - max(0, r * r - k * k).squareRoot()) + 0.0004 * sin(p.x * 451.3 + Float(part) * 1.37))
        }
    }

    // MARK: Moving parts

    private static func key(_ m: inout Mesh, _ n: Int, down: Bool) {
        let seed = Float((n * 37) % 23) / 23 - 0.5, seed2 = Float((n * 53) % 19) / 19 - 0.5
        let dip: Float = down ? 0.0098 : 0
        let angle = dip / (Plan.pivot.x - Plan.keyFront), s = sin(angle), c = cos(angle)
        let settle = seed * 0.00022, yaw = seed2 * 0.0011
        let place: @Sendable (V3) -> V3 = { p in
            let y = p.y - Plan.pivot.x, z = p.z - Plan.pivot.y
            return V3(p.x - y * yaw, Plan.pivot.x + y * c - z * s, Plan.pivot.y + z * c + y * s + settle)
        }
        let x = Plan.keyX(n), w = Plan.white, back = Plan.keyBack + 0.030
        if Plan.isBlack(n) {
            let foot: Float = 0.0062, crown: Float = 0.0047, y0 = Plan.keyFront + 0.0505
            m.box(V3(x - foot, y0, -0.012), V3(x + foot, back, 0.0118), round: 0.0021, steps: 4, .blackKey, part: n) { p in
                let t = min(1, max(0, (p.z + 0.001) / 0.0128))
                let slope = max(0, t) * 0.0046 * smoothstep(y0 + 0.03, y0, p.y)
                return place(V3(x + (p.x - x) * mix(1, crown / foot, t), p.y + slope, p.z - 0.0006 * smoothstep(back - 0.02, y0, p.y)))
            }
            m.box(V3(x - foot + 0.0006, y0 + 0.001, -0.030), V3(x + foot - 0.0006, back, -0.011), round: 0.0006, steps: 1, .keyWood, part: n, shape: place)
            return
        }
        let gap: Float = 0.00052, step = Plan.keyFront + 0.0500, clear: Float = 0.0072
        let left = x - w / 2 + gap, right = x + w / 2 - gap
        let tailLeft = n > 1 && Plan.isBlack(n - 1) ? Plan.keyX(n - 1) + clear : left
        let tailRight = n < 88 && Plan.isBlack(n + 1) ? Plan.keyX(n + 1) - clear : right
        m.box(V3(left, Plan.keyFront, -0.0145), V3(right, step, 0), round: 0.00115, steps: 4, .whiteKey, part: n, shape: place)
        m.box(V3(tailLeft, step - 0.012, -0.0030), V3(tailRight, back, 0), round: 0.0007, .whiteKey, part: n, shape: place)
        m.box(V3(left + 0.0003, Plan.keyFront + 0.002, -0.034), V3(right - 0.0003, step - 0.0004, -0.0030), round: 0.0004, steps: 1, .keyWood, part: n, shape: place)
        m.box(V3(tailLeft + 0.0002, step - 0.014, -0.034), V3(tailRight - 0.0002, back, -0.0030), round: 0.0004, steps: 1, .keyWood, part: n, shape: place)
    }

    private static func damper(_ m: inout Mesh, _ n: Int, up: Bool) {
        let (center, l) = Plan.damper(n), d = Plan.direction(n), side = V2(d.y, -d.x), h = Plan.stringHeight(n)
        let lift: Float = up ? 0.0085 : 0
        let speaking = Plan.speaking(n), z = mix(h.front, h.back, min(1, length(center - Plan.front(n)) / speaking)) + Plan.stringRadius(n) + lift
        let seed = Float((n * 29) % 13) / 13 - 0.5
        let half: Float = 0.0060
        func place(_ p: V3) -> V3 { V3(center + side * (p.x + seed * 0.0004) + d * (p.y + seed * 0.0008), z + p.z) }
        for (a, b) in [(-l / 2, -l * 0.06), (l * 0.06, l / 2)] {
            m.box(V3(-half - 0.0002, a, -0.0012), V3(half + 0.0002, b, 0.0062), round: 0.0010, .whiteFelt, part: n, shape: place)
        }
        m.box(V3(-half + 0.0003, -l / 2 + 0.0035, 0.0058), V3(half - 0.0003, l / 2 - 0.0035, 0.0230), round: 0.0016, .damper, part: n) { p in
            // The far end slopes down to the strings.
            place(V3(p.x, p.y - max(0, p.z - 0.006) * 0.62 * smoothstep(l / 2 - 0.016, l / 2 - 0.004, p.y), p.z))
        }
        m.tube([V3(center, z + 0.010), V3(center - d * 0.004, -0.03)], radius: 0.00075, sides: 6, .nickel, part: n)
    }

    private static func hammer(_ m: inout Mesh, _ n: Int, up: Bool) {
        let f = Plan.front(n), x = f.x + Plan.direction(n).x * (Plan.hammerY - f.y), t = Float(n) / 88
        let top = Plan.stringHeight(n).front - (up ? 0.016 : 0.046)
        let half: Float = 0.0050, depth = mix(0.0150, 0.0095, t), y = Plan.hammerY
        m.box(V3(x - half, y - depth, top - 0.048), V3(x + half, y + depth, top), round: 0.0010, steps: 2, .whiteFelt, part: n + 300) { p in
            let k = (p.z - top + 0.048) / 0.048
            return V3(p.x, y + (p.y - y) * mix(0.45, 1, (max(0, 1 - pow(max(0, k - 0.35) / 0.65, 2.4))).squareRoot()) , p.z)
        }
        m.tube([V3(x, y, top - 0.050), V3(x, y - 0.115, top - 0.058)], radius: 0.0028, sides: 10, .maple, part: n + 300)
    }

    private static func strings(_ m: inout Mesh) {
        for (k, wire) in Plan.strings.enumerated() {
            m.tube(wire.path, radius: wire.radius, sides: 14, .steel, part: k)
            guard Plan.isWound(wire.note) else { continue }
            // Copper covers the speaking length but stops short of both ends.
            let (a, b) = wire.speaking, along = normalize(b - a), r = Plan.stringRadius(wire.note)
            let from = a + along * 0.022, to = b - along * 0.016
            m.tube([from - along * 0.0025, from, from + along * 0.0015] + (1...6).map { from + (to - from) * (Float($0) / 7) } + [to - along * 0.0015, to], radius: r, sides: 20, .copper, part: k)
        }
    }

    // MARK: Below the case

    private static func stand(_ m: inout Mesh) {
        m.box(V3(-0.783, -0.006, -0.172), V3(0.783, Plan.archY + 0.02, -0.122), round: 0.004, .lacquer, part: 20)
        for (k, at) in [V2(-0.655, 0.150), V2(0.655, 0.150), V2(-0.345, 2.330)].enumerated() {
            let top: Float = k < 2 ? -0.172 : -0.128
            func block(_ half: Float, _ a: Float, _ b: Float, _ foot: Float? = nil, _ r: Float = 0.005) {
                m.box(V3(at.x - half, at.y - half, a), V3(at.x + half, at.y + half, b), round: r, steps: 4, .lacquer, part: 21 + k) { p in
                    guard let foot else { return p }
                    let t = (b - p.z) / (b - a)
                    return V3(at.x + (p.x - at.x) * mix(1, foot, t), at.y + (p.y - at.y) * mix(1, foot, t), p.z)
                }
            }
            block(0.084, top - 0.052, top)
            block(0.072, top - 0.080, top - 0.050, 0.90)
            block(0.062, -0.610, top - 0.078, 0.64)
            block(0.048, -0.640, -0.606)
            // Double brass wheels under a brass cup.
            m.lathe([V2(0, 0.034), V2(0.030, 0.034), V2(0.032, 0.030), V2(0.027, 0.006), V2(0.016, 0), V2(0, 0)], at: V3(at, -0.672), .brass, part: 30 + k)
            for s in [Float(-1), 1] {
                m.lathe([V2(0, 0), V2(0.026, 0), V2(0.0365, 0.004), V2(0.0385, 0.008), V2(0.0385, 0.019), V2(0.0365, 0.023), V2(0.024, 0.024), V2(0.021, 0.019), V2(0.009, 0.019), V2(0.008, 0.026), V2(0, 0.026)],
                        at: V3(at.x + s * 0.009, at.y + 0.018, -0.6965), axis: V3(s, 0, 0), sides: 40, .brass, part: 33 + k)
            }
        }
        // Lyre and pedals.
        let y: Float = 0.315
        for s in [Float(-1), 1] {
            m.box(V3(s * 0.068 - 0.018, y - 0.022, -0.610), V3(s * 0.068 + 0.018, y + 0.022, -0.170), round: 0.004, .lacquer, part: 40)
            m.tube([V3(s * 0.070, y + 0.020, -0.600), V3(s * 0.085, y + 0.420, -0.125)], radius: 0.0065, .lacquer, part: 41)
        }
        m.box(V3(-0.155, y - 0.062, -0.662), V3(0.155, y + 0.062, -0.600), round: 0.006, .lacquer, part: 42)
        for (k, x) in [Float(-0.078), 0, 0.078].enumerated() {
            m.box(V3(x - 0.0165, y - 0.200, -0.644), V3(x + 0.0165, y - 0.050, -0.633), round: 0.0045, steps: 5, .brass, part: 43 + k) { p in
                // Broader and lower where the foot rests.
                let t = min(1, max(0, (y - 0.062 - p.y) / 0.13))
                return V3(x + (p.x - x) * mix(0.62, 1.12, smoothstep(0.1, 0.9, t)), p.y, p.z - 0.012 * t * t + 0.010 * sin(.pi * t))
            }
            m.tube([V3(x * 0.5, y, -0.605), V3(x * 0.5, y, -0.165)], radius: 0.0022, sides: 8, .brass, part: 46 + k)
        }
        // Name inlaid in the fallboard.
        let size = V2(0.200, 0.030), scale: Float = 5000, w = Int(size.x * scale), h = Int(size.y * scale)
        var ink = [UInt8](repeating: 0, count: w * h)
        ink.withUnsafeMutableBytes { raw in
            let g = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
            let font = CTFontCreateWithName("Copperplate" as CFString, 92, nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: "OH MY MIDI", attributes: [.init(kCTFontAttributeName as String): font, .init(kCTKernAttributeName as String): 14,
                                                                                                        .init(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)]))
            g.textPosition = CGPoint(x: (CGFloat(w) - CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) + 14) / 2, y: 44)
            CTLineDraw(line, g)
        }
        let letters = ink
        m.relief(-size / 2, size / 2, step: 0.00032, skirt: 0, .brass, part: 50, place: { p in V3(p.x, 0.2015 + (0.092 + p.y - 0.01) * 0.17 - 0.0003, 0.092 + p.y) }) { p in
            let u = Int((p.x + size.x / 2) * scale), v = Int((size.y / 2 - p.y) * scale)
            guard u >= 0, v >= 0, u < w, v < h else { return V2(1, 0) }
            return V2(0.5 - Float(letters[v * w + u]) / 255, 0)
        }
    }

    // MARK: Room

    private static func ground(_ m: inout Mesh) {
        let z: Float = -0.735
        m.append([V3(-40, -40, z), V3(40, -40, z), V3(40, 40, z), V3(-40, 40, z)], [V3](repeating: V3(0, 0, 1), count: 4), [0, 1, 2, 0, 2, 3], .floor)
        // Underside, so no light comes up through the instrument.
        let bottom = Outline(Plan.inset(Plan.rim, 0.010))
        m.relief(V2(-0.79, -0.01), V2(0.79, 2.74), step: 0.02, skirt: 0, .darkWood, part: 9) { p in V2(p.y < Plan.archY + 0.01 ? max(abs(p.x) - 0.78, -p.y) : bottom(p), -0.12) }
        // Adjustable bench, pushed in.
        let c = V2(0, -0.375)
        m.relief(c - V2(0.38, 0.18), c + V2(0.38, 0.18), step: 0.003, skirt: 0.09, .leather, part: 1) { p in
            // Buttoned upholstery.
            let q = simd_abs(p - c), e = q - V2(0.375, 0.175) + 0.028
            let d = length(simd_max(e, .zero)) + min(max(e.x, e.y), 0) - 0.028
            let u = (p.x - c.x) / 0.125, v = (p.y - c.y) / 0.116
            let r = length(V2(u - u.rounded(), v - v.rounded()))
            let fold = min(abs(u - u.rounded()), abs(v - v.rounded()))
            let k = max(0, 0.030 + d)
            return V2(d, -0.212 - 0.016 * exp(-pow(r / 0.16, 2)) - 0.004 * exp(-fold * 26) - (0.030 - max(0, 0.0009 - k * k).squareRoot()) * 0.8)
        }
        m.box(V3(c.x - 0.385, c.y - 0.185, -0.345), V3(c.x + 0.385, c.y + 0.185, -0.292), round: 0.004, .lacquer, part: 12)
        for sx in [Float(-1), 1] { for sy in [Float(-1), 1] {
            m.box(V3(c.x + sx * 0.345 - 0.021, c.y + sy * 0.150 - 0.021, -0.735), V3(c.x + sx * 0.345 + 0.021, c.y + sy * 0.150 + 0.021, -0.343), round: 0.003, .lacquer, part: 14)
        } }
        for s in [Float(-1), 1] {
            m.tube([V3(c.x + s * 0.385, c.y, -0.320), V3(c.x + s * 0.412, c.y, -0.320)], radius: 0.006, .nickel, part: 3)
            m.lathe([V2(0.024, 0), V2(0.026, 0.004), V2(0.026, 0.018), V2(0.022, 0.022), V2(0, 0.022)], at: V3(c.x + s * 0.410, c.y, -0.320), axis: V3(s, 0, 0), .lacquer, part: 13)
        }
    }
}
