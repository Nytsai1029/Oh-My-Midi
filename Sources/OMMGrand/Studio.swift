import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import simd

/// How light is stored: ten bits on a log curve. Decoded in Grand.metal.
public enum Film {
    public static let range: Float = 24, gain: Float = 160
    static let stops = log2(1 + gain * range)
    static func light(_ x: Float) -> Float { log2(1 + gain * max(0, x)) / stops }
    /// Differences are signed, with 0 at one half.
    static func change(_ x: Float) -> Float { 0.5 + 0.5 * (x < 0 ? -1 : 1) * light(abs(x)) }
    static func albedo(_ x: Float) -> Float { max(0, x).squareRoot() }
}

/// What the app must know about a view to play in it.
public struct Sheet: Codable, Sendable {
    public struct Wire: Codable, Sendable {
        public var note: Int
        public var from: [Float], to: [Float]
        /// Radius at each end as a share of the picture's width, and distance along the line of sight.
        public var radii: [Float], depths: [Float]
        /// Speaking length in metres.
        public var length: Float
        public var wound: Bool
    }
    public var width: Int, height: Int
    public var eye: [Float], right: [Float], up: [Float], forward: [Float], spread: [Float]
    public var wires: [Wire]

    /// Without what only matters for tracing.
    var view: View {
        func three(_ v: [Float]) -> V3 { V3(v[0], v[1], v[2]) }
        return View(eye: three(eye), right: three(right), up: three(up), forward: three(forward), spread: V2(spread[0], spread[1]), lens: 0, focus: 1)
    }

    init(_ view: View, width: Int, height: Int) {
        self.width = width; self.height = height
        func list(_ v: V3) -> [Float] { [v.x, v.y, v.z] }
        eye = list(view.eye); right = list(view.right); up = list(view.up); forward = list(view.forward); spread = [view.spread.x, view.spread.y]
        wires = Plan.strings.compactMap { s in
            var a = s.speaking.0, b = s.speaking.1
            let whole = length(b - a), near: Float = 0.04
            let za = dot(a - view.eye, view.forward), zb = dot(b - view.eye, view.forward)
            if za < near && zb < near { return nil }
            // Cut off what runs behind the camera.
            if za < near { a = b + (a - b) * ((zb - near) / (zb - za)) }
            if zb < near { b = a + (b - a) * ((za - near) / (za - zb)) }
            let p = view.project(a), q = view.project(b), r = Plan.isWound(s.note) ? Plan.stringRadius(s.note) : s.radius
            return Wire(note: s.note, from: [p.uv.x, p.uv.y], to: [q.uv.x, q.uv.y], radii: [r / p.depth / view.spread.x / 2, r / q.depth / view.spread.x / 2], depths: [p.depth, q.depth],
                        length: whole, wound: Plan.isWound(s.note))
        }
    }
}

/// Places on the keyboard, in metres.
public enum Keys {
    public static let back = Plan.keyBack, front = Plan.keyFront
    public static func x(_ note: Int) -> Float { Plan.keyX(note) }
    public static func halfWidth(_ note: Int) -> Float { Plan.isBlack(note) ? 0.0055 : Plan.white / 2 }
    public static func isBlack(_ note: Int) -> Bool { Plan.isBlack(note) }
}

/// Everything traced for one view. Bare and pressed pictures arrive last.
public struct Negative: Sendable {
    public var sheet: Sheet
    public var lights: [Plane], albedo: Plane
    public var bare: Plane?
    public var down: [Plane]?
    public var near: [UInt8], keys: [UInt8]
    /// Like `keys`, but for the four pictures of pressed keys, holding only the keys that are down in each.
    public var pressed: [UInt8]?
    /// How much of each pixel is instrument rather than floor.
    public var cover: [UInt8]

    /// Pixels in the 10-bit format the app draws from.
    public static func packed(_ plane: Plane, _ code: @escaping @Sendable (Float) -> Float) -> [UInt32] {
        var out = [UInt32](repeating: 0, count: plane.width * plane.height)
        out.withUnsafeMutableBufferPointer { target in
            nonisolated(unsafe) let target = target
            plane.values.withUnsafeBufferPointer { source in
                nonisolated(unsafe) let source = source
                DispatchQueue.concurrentPerform(iterations: plane.height) { y in
                    for k in (y * plane.width)..<((y + 1) * plane.width) {
                        func ten(_ v: Float) -> UInt32 { UInt32(min(1, max(0, code(v))) * 1023 + 0.5) }
                        target[k] = ten(source[k * 3]) | ten(source[k * 3 + 1]) << 10 | ten(source[k * 3 + 2]) << 20 | 3 << 30
                    }
                }
            }
        }
        return out
    }
    /// Name, picture and curve of each stored plane, in the order the app keeps them.
    public var pictures: [(name: String, plane: Plane, code: @Sendable (Float) -> Float)] {
        var all: [(String, Plane, @Sendable (Float) -> Float)] = lights.enumerated().map { ("light\($0)", $1, { Film.light($0) }) }
        if let bare { all.append(("bare", bare, { Film.light($0) })) }
        all.append(("albedo", albedo, { Film.albedo($0) }))
        for (k, d) in (down ?? []).enumerated() { all.append(("down\(k)", d, { Film.change($0) })) }
        return all
    }

    /// Writes the files `GrandPictures` reads.
    public func write(to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try writeMaps(to: folder)
        for (name, plane, code) in pictures {
            var pixels = [UInt16](repeating: 65_535, count: plane.width * plane.height * 4)
            for k in 0..<(plane.width * plane.height) { for c in 0..<3 { pixels[k * 4 + c] = UInt16(min(1, max(0, code(plane.values[k * 3 + c]))) * 65_535 + 0.5) } }
            let space = CGColorSpace(name: CGColorSpace.displayP3)!
            let image = CIImage(bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: plane.width * 8, size: CGSize(width: plane.width, height: plane.height), format: .RGBA16, colorSpace: space)
            let context = CIContext(options: [.workingColorSpace: NSNull(), .workingFormat: CIFormat.RGBAf])
            let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
            try context.heif10Representation(of: image, colorSpace: space, options: [quality: 0.90]).write(to: folder.appending(path: name + ".heic"))
        }
    }
    public func writeMaps(to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, bytes) in [("near.bin", near), ("keys.bin", keys), ("pressed.bin", pressed ?? []), ("cover.bin", cover)] where !bytes.isEmpty { try (Data(bytes) as NSData).compressed(using: .lzfse).write(to: folder.appending(path: name)) }
        try JSONEncoder().encode(sheet).write(to: folder.appending(path: "plan.json"))
    }
}

/// Photographs the instrument from any side. One job at a time; not safe to share between threads.
public final class Studio {
    private let shader: URL
    private let denoiser: Denoiser?
    private var tracer: Tracer?, still: Mesh?
    /// Which pose the tracer holds now.
    private var staged: String?
    /// Whether the next pictures show the lid.
    public var hasLid = false

    /// `shader` is Trace.metal. `denoiser` is a folder with the libraries of Open Image Denoise.
    public init(shader: URL, denoiser: URL?) {
        self.shader = shader
        self.denoiser = denoiser.flatMap { Denoiser(folder: $0) }
    }
    public var hasDenoiser: Bool { denoiser != nil }

    /// Lets go of the model, which takes a few hundred megabytes.
    public func rest() { tracer = nil; still = nil; staged = nil }

    private func stage(_ name: String, _ pose: Pose) throws -> Tracer {
        let still = still ?? Grand.still()
        self.still = still
        return try load(hasLid ? name + " with lid" : name, [still, Grand.lid(isOn: hasLid), Grand.moving(pose)])
    }
    func load(_ name: String, _ meshes: @autoclosure () -> [Mesh]) throws -> Tracer {
        let tracer = try tracer ?? Tracer(shader: shader)
        self.tracer = tracer
        if staged != name { tracer.load(meshes()); staged = name }
        return tracer
    }

    func clean(_ planes: [Plane], isQuick: Bool = false) -> [Plane] {
        guard let denoiser else { return Array(planes[0..<3]) }
        return planes[0..<3].map { denoiser.clean($0, albedo: planes[3], normal: planes[4], isQuick: isQuick) }
    }

    /// Builds the model, so that the next picture of the piano at rest comes at once.
    public func warm() throws { _ = try stage("rest", Pose()) }

    /// The piano at rest, good enough to frame a view by.
    public func preview(_ view: View, width: Int, height: Int, samples: Int = 4) throws -> Negative {
        let tracer = try stage("rest", Pose()), exposure = Tracer.Exposure(tracer, view, width: width, height: height)
        _ = exposure.add(samples, budget: 1_200_000)
        let planes = exposure.read()
        return Negative(sheet: Sheet(view, width: width, height: height), lights: clean(planes, isQuick: true), albedo: planes[3],
                        near: tracer.nearMap(view, width: width / 4, height: height / 4), keys: tracer.keyMap(view, width: width, height: height), cover: tracer.coverMap(view, width: width, height: height))
    }

    /// Notes four apart are pressed together, so four pictures cover all 88 keys.
    public static let states = 4

    /// The whole set. Hands over better and better versions as it goes, and gives up when `isCancelled` says so.
    /// What moves comes before the last of the polish, so the piano can be played as early as possible.
    public func develop(_ view: View, width: Int, height: Int, samples: Int, budget: Int = 800_000, isCancelled: () -> Bool = { false },
                        progress: (Negative, Double) -> Void = { _, _ in }) throws -> Negative? {
        // The differences need less light than the picture itself, but as much on both sides.
        let first = max(4, samples / 10), few = max(20, samples * 3 / 8)
        var tracer = try stage("rest", Pose())
        var result = Negative(sheet: Sheet(view, width: width, height: height), lights: [], albedo: Plane(width: 0, height: 0, values: []),
                              near: tracer.nearMap(view, width: width / 4, height: height / 4), keys: tracer.keyMap(view, width: width, height: height), cover: tracer.coverMap(view, width: width, height: height))
        let boxes = [view.region(V3(-0.632, 0.020, -0.05), V3(0.632, 0.250, 0.18), width: width, height: height), view.region(V3(-0.705, 0.690, 0.06), V3(0.705, 0.960, 0.17), width: width, height: height)].compactMap { $0 }
        // Work is counted in samples of the whole picture.
        let strips = Double(boxes.reduce(0) { $0 + $1.width * $1.height }) / Double(width * height), bareSamples = max(8, samples / 4)
        let whole = Double(max(samples, few) + bareSamples) + strips * Double(few * Self.states)
        var done = 0.0

        let atRest = tracer.ownerMap(view, width: width, height: height)
        let base = Tracer.Exposure(tracer, view, width: width, height: height)
        func expose(to goal: Int, isQuick: Bool) -> [Plane]? {
            done += Double(goal - base.samples)
            guard base.add(goal - base.samples, budget: budget, isCancelled: isCancelled) else { return nil }
            let planes = base.read()
            result.lights = clean(planes, isQuick: isQuick)
            result.albedo = planes[3]
            return isCancelled() ? nil : planes
        }
        if first < few {
            guard expose(to: first, isQuick: true) != nil else { return nil }
            progress(result, done / whole)
        }
        guard let planes = expose(to: few, isQuick: few < samples) else { return nil }
        let before = sum(Array(planes[0..<3]))
        progress(result, done / whole)

        // Without strings: what shows behind a string that is swinging.
        tracer = try stage("bare", Pose(hasStrings: false))
        let empty = Tracer.Exposure(tracer, view, width: width, height: height)
        guard empty.add(bareSamples, budget: budget, isCancelled: isCancelled) else { return nil }
        result.bare = sum(clean(empty.read()))
        done += Double(bareSamples)
        progress(result, done / whole)

        var near = result.near
        var down: [Plane] = [], pressed = [UInt8](repeating: 0, count: width * height * Self.states)
        for state in 0..<Self.states {
            tracer = try stage(state)
            note(tracer.keyMap(view, width: width, height: height), state, in: &pressed)
            own(&near, state, [tracer.ownerMap(view, width: width, height: height), atRest], width: width, height: height)
            var change = Plane(width: width, height: height, values: [Float](repeating: 0, count: width * height * 3))
            for r in boxes {
                // Same random numbers as the base picture, so untouched pixels cancel exactly.
                let exposure = Tracer.Exposure(tracer, view, width: width, height: height, region: r)
                guard exposure.add(few, budget: budget, isCancelled: isCancelled) else { return nil }
                let after = exposure.read()
                var difference = sum(Array(after[0..<3]))
                for y in 0..<r.height { for x in 0..<r.width { difference[x, y] -= before[r.x + x, r.y + y] } }
                if let denoiser {
                    // The denoiser wants positive light, so each sign is cleaned on its own.
                    var gain = difference, loss = difference
                    for k in difference.values.indices { gain.values[k] = max(0, difference.values[k]); loss.values[k] = max(0, -difference.values[k]) }
                    gain = denoiser.clean(gain, albedo: after[3], normal: after[4]); loss = denoiser.clean(loss, albedo: after[3], normal: after[4])
                    for k in difference.values.indices { difference.values[k] = gain.values[k] - loss.values[k] }
                }
                for y in 0..<r.height { for x in 0..<r.width {
                    // Fade towards the edge of the traced part, but not where that is the edge of the picture.
                    let left = r.x == 0 ? 99 : x, right = r.x + r.width == width ? 99 : r.width - 1 - x, top = r.y == 0 ? 99 : y, bottom = r.y + r.height == height ? 99 : r.height - 1 - y
                    let edge = Float(min(min(left, right), min(top, bottom))), new = difference[x, y] * min(1, edge / 24)
                    // The two parts may overlap in a low view; the stronger change is the one that belongs there.
                    if length_squared(new) > length_squared(change[r.x + x, r.y + y]) { change[r.x + x, r.y + y] = new }
                } }
            }
            down.append(change)
            done += strips * Double(few)
            if state < Self.states - 1 { progress(result, done / whole) }
        }
        result.down = down
        result.pressed = pressed
        result.near = near
        progress(result, done / whole)

        if few < samples {
            tracer = try stage("rest", Pose())
            guard expose(to: samples, isQuick: false) != nil else { return nil }
        }
        return result
    }

    /// Positions and maps only.
    public func maps(_ view: View, width: Int, height: Int) throws -> Negative {
        var tracer = try stage("rest", Pose())
        let atRest = tracer.ownerMap(view, width: width, height: height), none = Plane(width: 0, height: 0, values: [])
        var result = Negative(sheet: Sheet(view, width: width, height: height), lights: [], albedo: none, near: tracer.nearMap(view, width: width / 4, height: height / 4), keys: tracer.keyMap(view, width: width, height: height), cover: tracer.coverMap(view, width: width, height: height))
        var pressed = [UInt8](repeating: 0, count: width * height * Self.states)
        for state in 0..<Self.states {
            tracer = try stage(state)
            note(tracer.keyMap(view, width: width, height: height), state, in: &pressed)
            own(&result.near, state, [tracer.ownerMap(view, width: width, height: height), atRest], width: width, height: height)
        }
        result.pressed = pressed
        return result
    }

    public func cover(_ sheet: Sheet) throws -> [UInt8] { try stage("rest", Pose()).coverMap(sheet.view, width: sheet.width, height: sheet.height) }

    private func stage(_ state: Int) throws -> Tracer { try stage("state \(state)", Pose(pressed: Set((1...88).filter { $0 % Self.states == state }))) }
    /// Where a moving part shows, up or down, it decides whose movement a point of the `near` map follows. Elsewhere, where only light and shadow
    /// change, the nearest note stays.
    private func own(_ near: inout [UInt8], _ state: Int, _ owners: [[UInt8]], width: Int, height: Int) {
        let w = width / 4, h = height / 4
        var cells = [UInt8](repeating: 0, count: w * h)
        for owner in owners { for y in 0..<(h * 4) { for x in 0..<(w * 4) {
            let value = owner[y * width + x], cell = y / 4 * w + x / 4
            if cells[cell] == 0, value & 127 > 0, Int(value & 127) % Self.states == state { cells[cell] = value }
        } } }
        // A little past their edges, which are soft in the pictures.
        for _ in 0..<2 {
            let before = cells
            for y in 0..<h { for x in 0..<w where before[y * w + x] == 0 {
                let k = y * w + x
                cells[k] = max(max(x > 0 ? before[k - 1] : 0, x < w - 1 ? before[k + 1] : 0), max(y > 0 ? before[k - w] : 0, y < h - 1 ? before[k + w] : 0))
            } }
        }
        for k in cells.indices where cells[k] != 0 { near[k * Self.states + state] = cells[k] }
    }
    private func note(_ map: [UInt8], _ state: Int, in pressed: inout [UInt8]) {
        for k in map.indices where (1...88).contains(map[k]) && Int(map[k]) % Self.states == state { pressed[k * Self.states + state] = map[k] }
    }

    /// One picture for looking at, under a mix of the three lights, with the time it took to trace.
    public func proof(_ view: View, width: Int, height: Int, region: (x: Int, y: Int, width: Int, height: Int)? = nil, samples: Int, pressed: Set<Int> = [], mix: SIMD3<Float> = SIMD3(1, 1, 1)) throws -> Plane {
        let tracer = try stage("proof \(pressed.sorted())", Pose(pressed: pressed)), exposure = Tracer.Exposure(tracer, view, width: width, height: height, region: region)
        _ = exposure.add(samples, budget: 800_000)
        let p = clean(exposure.read())
        var s = p[0]
        for k in s.values.indices { s.values[k] = p[0].values[k] * mix.x + p[1].values[k] * mix.y + p[2].values[k] * mix.z }
        return s
    }

    func sum(_ p: [Plane]) -> Plane {
        var s = p[0]
        for k in s.values.indices { s.values[k] += p[1].values[k] + p[2].values[k] }
        return s
    }
}
