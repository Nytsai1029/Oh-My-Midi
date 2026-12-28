import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import simd

/// Writes the pictures and measurements the app needs to play the instrument. The layout is described in docs/GRAND.md.
struct Bake {
    let view: View
    let width: Int, height: Int
    /// Zero writes only the maps and positions.
    let samples: Int
    let folder: URL
    let denoiser: URL?
    private var aspect: Float { Float(width) / Float(height) }

    // Light is stored on a log curve in ten bits. Decoded in Grand.metal.
    static let range: Float = 24, gain: Float = 160
    static func encode(_ x: Float) -> Float { log2(1 + gain * max(0, x)) / log2(1 + gain * range) }
    /// Differences are signed, with 0 at one half.
    static func encodeChange(_ x: Float) -> Float { 0.5 + 0.5 * (x < 0 ? -1 : 1) * encode(abs(x)) }

    /// Notes four apart are pressed together, so four pictures cover all 88 keys.
    static let states = 4

    func run() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let tracer = try Tracer(), still = Grand.still()
        tracer.load([still, Grand.moving(Pose())])
        try writeMap(tracer.keyMap(view, width: width, height: height), "keys.bin")
        try writeNearest()
        try writePlan()
        if samples == 0 { return }

        let base = timed("base") { tracer.render(view, width: width, height: height, samples: samples) }
        let clean = try timed("denoise") { try base[0..<3].map { try denoise($0, base[3], base[4]) } }
        for k in 0..<3 { try write(clean[k], "light\(k).heic", Self.encode) }
        try write(base[3], "albedo.heic", { $0.squareRoot() })

        // Without strings: what shows behind a string that is swinging.
        tracer.load([still, Grand.moving(Pose(hasStrings: false))])
        let bare = timed("bare") { tracer.render(view, width: width, height: height, samples: max(16, samples / 2)) }
        try write(try denoise(sum(bare), bare[3], bare[4]), "bare.heic", Self.encode)

        let regions = [view.region(V2(-0.632, 0.020), V2(0.632, 0.226), width: width, height: height), view.region(V2(-0.705, 0.600), V2(0.705, 0.950), width: width, height: height)]
        let before = sum(Array(base[0..<3]))
        for state in 0..<Self.states {
            tracer.load([still, Grand.moving(Pose(pressed: Set((1...88).filter { $0 % Self.states == state })))])
            var change = Plane(width: width, height: height, values: [Float](repeating: 0, count: width * height * 3))
            timed("state \(state)") {
                for r in regions {
                    // Same random numbers as the base picture, so untouched pixels cancel exactly.
                    let after = tracer.render(view, width: width, height: height, region: r, samples: samples)
                    var difference = sum(Array(after[0..<3]))
                    for y in 0..<r.height { for x in 0..<r.width { difference[x, y] -= before[r.x + x, r.y + y] } }
                    if let smooth = try? denoiseChange(difference, after[3], after[4]) { difference = smooth }
                    for y in 0..<r.height { for x in 0..<r.width {
                        let edge = Float(min(min(x, r.width - 1 - x), min(y, r.height - 1 - y)))
                        change[r.x + x, r.y + y] = difference[x, y] * min(1, edge / 24)
                    } }
                }
            }
            try write(change, "down\(state).heic", Self.encodeChange)
        }
    }

    private func sum(_ p: [Plane]) -> Plane {
        var s = p[0]
        for k in s.values.indices { s.values[k] += p[1].values[k] + p[2].values[k] }
        return s
    }

    // MARK: Files

    private func write(_ plane: Plane, _ name: String, _ code: (Float) -> Float) throws {
        var pixels = [UInt16](repeating: 65535, count: plane.width * plane.height * 4)
        for k in 0..<(plane.width * plane.height) { for c in 0..<3 { pixels[k * 4 + c] = UInt16(min(1, max(0, code(plane.values[k * 3 + c]))) * 65535 + 0.5) } }
        let space = CGColorSpace(name: CGColorSpace.displayP3)!
        let data = pixels.withUnsafeBytes { Data($0) }
        let image = CIImage(bitmapData: data, bytesPerRow: plane.width * 8, size: CGSize(width: plane.width, height: plane.height), format: .RGBA16, colorSpace: space)
        let context = CIContext(options: [.workingColorSpace: NSNull(), .workingFormat: CIFormat.RGBAf])
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        try context.heif10Representation(of: image, colorSpace: space, options: [quality: 0.90]).write(to: folder.appending(path: name))
    }

    private func writeMap(_ bytes: [UInt8], _ name: String) throws {
        try (Data(bytes) as NSData).compressed(using: .lzfse).write(to: folder.appending(path: name))
    }

    /// For each state, the nearest of its notes at every point. At a quarter of the size, one channel for each state.
    private func writeNearest() throws {
        let w = width / 4, h = height / 4
        var out = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let uv = V2((Float(x) + 0.5) / Float(w), (Float(y) + 0.5) / Float(h))
            let onKeys = view.plan(uv, z: 0, aspect: aspect), inside = view.plan(uv, z: Plan.stringZ, aspect: aspect)
            for state in 0..<Self.states {
                var best = (Float.greatestFiniteMagnitude, 0)
                for n in 1...88 where n % Self.states == state {
                    let d: Float
                    if onKeys.y < 0.3 { d = abs(onKeys.x - Plan.keyX(n)) } else {
                        let f = Plan.front(n), t = Plan.direction(n)
                        d = abs((inside.x - f.x) * t.y - (inside.y - f.y) * t.x)
                    }
                    if d < best.0 { best = (d, n) }
                }
                out[(y * w + x) * 4 + state] = UInt8(best.1)
            }
        } }
        try writeMap(out, "near.bin")
    }

    private func writePlan() throws {
        struct Wire: Encodable { var note: Int; var from: [Float]; var to: [Float]; var radius: Float; var wound: Bool }
        struct Key: Encodable { var note: Int; var rect: [Float] }
        struct File: Encodable { var width: Int; var height: Int; var range: Float; var gain: Float; var keyFront: Float; var keyBack: Float; var strings: [Wire]; var keys: [Key] }
        func round_(_ v: V2) -> [Float] { [v.x, v.y] }
        let wires = Plan.strings.map { s in
            let r = Plan.isWound(s.note) ? Plan.stringRadius(s.note) : s.radius
            return Wire(note: s.note, from: round_(view.project(s.speaking.0, aspect: aspect)), to: round_(view.project(s.speaking.1, aspect: aspect)), radius: r / view.span * (view.distance - view.level) / (view.distance - s.speaking.0.z),
                        wound: Plan.isWound(s.note))
        }
        let keys = (1...88).map { n in
            let half = Plan.isBlack(n) ? 0.0055 : Plan.white / 2, z: Float = Plan.isBlack(n) ? 0.012 : 0
            let a = view.project(V3(Plan.keyX(n) - half, Plan.isBlack(n) ? 0.0955 : Plan.keyFront, z), aspect: aspect), b = view.project(V3(Plan.keyX(n) + half, Plan.keyBack, z), aspect: aspect)
            return Key(note: n, rect: [min(a.x, b.x), min(a.y, b.y), max(a.x, b.x), max(a.y, b.y)])
        }
        let front = view.project(V3(0, Plan.keyFront, 0), aspect: aspect), back = view.project(V3(0, Plan.keyBack, 0), aspect: aspect)
        let across = view.right.x != 0
        let file = File(width: width, height: height, range: Self.range, gain: Self.gain, keyFront: across ? front.y : front.x, keyBack: across ? back.y : back.x, strings: wires, keys: keys)
        try JSONEncoder().encode(file).write(to: folder.appending(path: "plan.json"))
    }

    // MARK: Denoising

    private func denoise(_ p: Plane, _ albedo: Plane, _ normal: Plane) throws -> Plane {
        guard let denoiser else { return p }
        let temporary = FileManager.default.temporaryDirectory.appending(path: "grand-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try writePFM(p, temporary.appending(path: "in.pfm"))
        try writePFM(albedo, temporary.appending(path: "albedo.pfm"))
        try writePFM(normal, temporary.appending(path: "normal.pfm"))
        let process = Process()
        process.executableURL = denoiser
        process.currentDirectoryURL = temporary
        process.arguments = ["--hdr", "in.pfm", "--alb", "albedo.pfm", "--nrm", "normal.pfm", "-o", "out.pfm", "-q", "h"]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
        return try readPFM(temporary.appending(path: "out.pfm"), p.width, p.height)
    }
    /// The denoiser wants positive light, so each sign is cleaned on its own.
    private func denoiseChange(_ p: Plane, _ albedo: Plane, _ normal: Plane) throws -> Plane {
        guard denoiser != nil else { return p }
        var up = p, down = p
        for k in p.values.indices { up.values[k] = max(0, p.values[k]); down.values[k] = max(0, -p.values[k]) }
        up = try denoise(up, albedo, normal); down = try denoise(down, albedo, normal)
        for k in p.values.indices { up.values[k] -= down.values[k] }
        return up
    }
    private func writePFM(_ p: Plane, _ url: URL) throws {
        var data = Data("PF\n\(p.width) \(p.height)\n-1.0\n".utf8)
        p.values.withUnsafeBytes { raw in for y in stride(from: p.height - 1, through: 0, by: -1) { data.append(contentsOf: raw[(y * p.width * 12)..<((y + 1) * p.width * 12)]) } }
        try data.write(to: url)
    }
    private func readPFM(_ url: URL, _ width: Int, _ height: Int) throws -> Plane {
        let data = try Data(contentsOf: url), count = width * height * 3
        var flipped = [Float](repeating: 0, count: count)
        _ = flipped.withUnsafeMutableBytes { data.suffix(count * 4).copyBytes(to: $0) }
        var p = Plane(width: width, height: height, values: flipped)
        for y in 0..<height { for k in 0..<(width * 3) { p.values[y * width * 3 + k] = flipped[(height - 1 - y) * width * 3 + k] } }
        return p
    }
}
