import AppKit
import CoreText
import Metal
import OMMCore
import simd

final class InkScene: SceneRenderer {
    var isStill: Bool { flowing == 0 && made == wanted?.recipe }
    private struct Splat { var at: SIMD2<Float>, radius: Float, push: Float, dye: SIMD4<Float> }
    private struct Drop { var at: SIMD2<Float>, radius: Float, born: Double, color: SIMD4<Float>, feedsUntil: Double }

    private let gpu: RenderContext
    private var velocity: [MTLTexture] = [], pressure: [MTLTexture] = [], dye: [MTLTexture] = []
    private var divergence: MTLTexture!
    private var drops: [Drop] = []
    /// The moment the ink has come to. On screen it can still be on its way to that of the picture.
    private var reached: Double?
    private struct Recipe: Equatable { var revision: Int, params: [Float] }
    /// What the ink was made with, and what is asked for since when.
    private var made: Recipe?, wanted: (recipe: Recipe, since: Double)?
    /// How freely the ink flows. In a pause it comes to a stop, or it would dry up and leave an empty picture.
    private var flowing: Float = 1
    private var hasArrived = false

    init(_ gpu: RenderContext) { self.gpu = gpu }

    /// Mirrors `inkPlace` in Ink.metal.
    private func place(_ pitch: Float, _ start: Float, _ c: SceneContext) -> SIMD2<Float> {
        let f = c.frame
        let t = min(1, max(0, (pitch - f.lowPitch) / max(1, f.highPitch - f.lowPitch)))
        switch Int(c.params[0] + 0.5) {
        case 0: return SIMD2(0.08 + 0.84 * t, 0.5 + 0.16 * sin(start * 0.9 + pitch))
        case 2:
            let turn = start / 24
            let a = 2 * Float.pi * (turn - floor(turn) - 0.25)
            return SIMD2(0.5, 0.5) + SIMD2(cos(a) * f.size.y / f.size.x, sin(a)) * (0.16 + 0.24 * t)
        default:
            let walk = SIMD2(0.40 + 0.20 * sin(start * 0.21) + 0.07 * sin(start * 0.47 + 1.3), 0.52 + 0.17 * sin(start * 0.17 + 0.7) + 0.06 * cos(start * 0.39))
            return walk + SIMD2((t - 0.5) * 0.52, (0.5 - t) * 0.30 + 0.05 * sin(pitch * 2.4))
        }
    }

    /// Ink lies at shares of the picture, so it can be stretched a little. A panel that opens must not wash it away.
    private func fits(_ ink: MTLTexture, _ size: SIMD2<Float>) -> Bool {
        abs(log(size.x / size.y * Float(ink.height) / Float(ink.width))) < log(1.4)
    }

    private func resize(_ size: SIMD2<Float>) {
        if let ink = dye.first, fits(ink, size) { return }
        reached = nil
        let rows = 256, fine = 900, aspect = size.x / size.y
        func pair(_ rows: Int, _ format: MTLPixelFormat) -> [MTLTexture] { (0..<2).map { _ in gpu.texture(Int(Float(rows) * aspect), rows, format) } }
        velocity = pair(rows, .rgba16Float)
        pressure = pair(rows, .r32Float)
        divergence = gpu.texture(Int(Float(rows) * aspect), rows, .r32Float)
        dye = pair(fine, .rgba16Float)
    }

    /// Whether the ink there is belongs to another moment, or to colours and values that have changed since.
    private func isStale(_ c: SceneContext) -> Bool {
        guard let reached else { return true }
        let isElsewhere = c.time < reached - 0.5 || c.time - reached > Self.memory
        if c.isStill { return isElsewhere }
        // While music plays, new ink flows into the old.
        if c.input.isPlaying { made = nil; return false }
        // From the sixth on they only change how the ink is drawn.
        let recipe = Recipe(revision: c.field.revision, params: Array(c.params.prefix(5)))
        if wanted?.recipe != recipe { wanted = (recipe, c.input.wall) }
        if made == nil { made = recipe }
        // Not at every step of a slider that is being dragged.
        return isElsewhere || made != recipe && c.input.wall - wanted!.since > 0.15
    }

    private static let memory = 9.0

    /// Ink is the sum of what fell before. After a jump it is run up to the picture's moment, on screen a part of the way in every picture.
    /// False while it is still on its way.
    private func catchUp(_ c: SceneContext) -> Bool {
        let step = 1.0 / 30, now = c.frame
        if isStale(c) { reached = nil; drops = []; made = wanted?.recipe; flowing = 1 }
        if let reached, abs(c.time - reached) > Self.memory { self.reached = c.time }
        var next = reached.map { $0 + step } ?? c.time - Self.memory, left = c.isStill ? Int.max : 16
        func isBehind() -> Bool { next < c.time - step / 2 }
        while isBehind(), left > 0 {
            // Short pieces of work of their own let the window draw in between.
            let commands = gpu.queue.makeCommandBuffer()!
            if reached == nil { for texture in velocity + pressure + dye { commands.pass([texture]) { _ in } } }
            for _ in 0..<8 where isBehind() {
                c.frame.time = Float(next)
                c.frame.wall = now.wall - Float(c.time - next)
                c.frame.dt = Float(step)
                flow(c, collect(c, at: next, isPlaying: true), commands)
                next += step
                left -= 1
            }
            commands.commit()
            if c.isStill { commands.waitUntilCompleted() }
        }
        c.frame = now
        return !isBehind()
    }

    private func collect(_ c: SceneContext, at time: Double, isPlaying: Bool) -> [Splat] {
        var splats: [Splat] = []
        if let last = reached, time > last {
            for note in c.field.struck(from: last, to: time) where note.flags & 1 == 0 {
                let lead = note.flags & 2 != 0 || c.input.look.mapping != .lead
                let radius = (lead ? 0.017 : 0.010) * c.params[1] * (0.6 + 0.8 * note.velocity)
                let amount: Float = (lead ? 0.85 : 0.42) * (0.45 + 0.75 * note.velocity)
                let color = SIMD4(note.color.x, note.color.y, note.color.z, 1) * amount
                let drop = Drop(at: place(note.pitch, note.start, c), radius: radius, born: time, color: color, feedsUntil: Double(min(note.end, note.start + 4)))
                splats.append(Splat(at: drop.at, radius: radius, push: 0, dye: color))
                drops.append(drop)
            }
        }
        reached = time
        drops.removeAll { time < $0.born || (time - $0.born > 0.4 && time > $0.feedsUntil) }
        if drops.count > 40 { drops.removeFirst(drops.count - 40) }
        for drop in drops {
            let age = Float(time - drop.born)
            let feed = isPlaying && time < drop.feedsUntil ? Float(c.frame.dt) * 0.5 * exp(-age * 1.6) : 0
            // The age stands still in a pause, and the drop would swell without end.
            let push = isPlaying ? 26 * exp(-age * 9) + (feed > 0 ? 0.5 * exp(-age * 1.6) : 0) : 0
            splats.append(Splat(at: drop.at, radius: drop.radius * 1.25, push: push, dye: drop.color * feed))
        }
        return Array(splats.suffix(64))
    }

    /// The ink as it is now, unless it is still on its way.
    func copy() -> MTLTexture? {
        guard hasArrived, let commands = gpu.queue.makeCommandBuffer(), let encoder = commands.makeBlitCommandEncoder() else { return nil }
        let copy = gpu.texture(dye[0].width, dye[0].height, dye[0].pixelFormat)
        encoder.copy(from: dye[0], to: copy)
        encoder.endEncoding()
        commands.commit()
        return copy
    }

    func draw(_ c: SceneContext, into target: MTLTexture) {
        if let ink = c.input.ink, fits(ink, c.size) { return show(ink, c, target) }
        resize(c.size)
        c.frame.dt = min(1 / 30, max(0, c.frame.dt))
        hasArrived = catchUp(c)
        if hasArrived {
            let splats = collect(c, at: c.time, isPlaying: c.input.isPlaying)
            if c.input.isPlaying { flowing = 1 }
            c.frame.dt *= flowing
            if c.frame.dt > 0 { flow(c, splats, c.commands) }
            if !c.input.isPlaying { flowing = flowing < 0.02 ? 0 : flowing * exp(-4 * Float(c.input.dt)) }
        }
        show(dye[0], c, target)
    }

    private func show(_ ink: MTLTexture, _ c: SceneContext, _ target: MTLTexture) {
        c.commands.pass([target]) { encoder in
            encoder.setFrame(&c.frame)
            encoder.setVertexBuffer(c.spot, offset: 0, index: 9)
            var extent = c.size
            encoder.setVertexBytes(&extent, length: 8, index: 2)
            encoder.setRenderPipelineState(gpu.render("Ink", "fullscreenVertex", "inkFragment"))
            encoder.setFragmentTexture(ink, index: 0)
            encoder.setFragmentTexture(gpu.wall(4), index: 1)
            encoder.setFragmentTexture(c.backdrop, index: 20)
            encoder.fullscreen()
            encoder.setRenderPipelineState(gpu.render("Ink", "inkDotVertex", "dotFragment", blend: .over))
            encoder.quads(1)
        }
    }

    private func flow(_ c: SceneContext, _ splats: [Splat], _ commands: MTLCommandBuffer) {
        var count = Int32(splats.count)
        let splats = splats.isEmpty ? [Splat(at: .zero, radius: 1, push: 0, dye: .zero)] : splats
        let encoder = commands.makeComputeCommandEncoder()!
        func run(_ name: String, _ textures: [MTLTexture]) { encoder.dispatch(gpu.compute("Ink", name), textures: textures) }
        encoder.setBytes(&c.frame, length: MemoryLayout<GPUFrame>.stride, index: 0)
        splats.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 1) }
        encoder.setBytes(&count, length: 4, index: 2)
        run("inkAdvectVelocity", [velocity[1], velocity[0]]); velocity.swapAt(0, 1)
        run("inkForce", [velocity[1], velocity[0]]); velocity.swapAt(0, 1)
        run("inkDivergence", [divergence, velocity[0]])
        for _ in 0..<28 { run("inkPressure", [pressure[1], pressure[0], divergence]); pressure.swapAt(0, 1) }
        run("inkProject", [velocity[1], velocity[0], pressure[0]]); velocity.swapAt(0, 1)
        run("inkAdvectDye", [dye[1], dye[0], velocity[0]]); dye.swapAt(0, 1)
        encoder.endEncoding()
    }
}

final class GardenScene: SceneRenderer {
    let isStill = false
    private struct Bed { var start: Float, end: Float, before: Float, crowd: Float }
    private let gpu: RenderContext

    init(_ gpu: RenderContext) { self.gpu = gpu }

    func draw(_ c: SceneContext, into target: MTLTexture) {
        let bars = Int(c.params[0].rounded())
        let now = c.field.section(at: max(0, c.time), bars: bars)
        let before = now.lowerBound > 0 ? c.field.section(at: now.lowerBound - 0.01, bars: bars).lowerBound : now.lowerBound
        let melody = c.field.melody(from: now.lowerBound, to: now.upperBound).count
        let crowd = min(1.1, max(0.42, (22 / Float(max(1, melody))).squareRoot()))
        var bed = Bed(start: Float(now.lowerBound), end: Float(now.upperBound), before: Float(before), crowd: crowd)
        // The old bed is gone about a second after the new one opens.
        let notes = c.field.window(from: c.time - now.lowerBound < 1.3 ? before : now.lowerBound, to: c.time + 0.01)

        c.commands.pass([target]) { encoder in
            encoder.setFrame(&c.frame)
            encoder.setVertexBuffer(c.spot, offset: 0, index: 9)
            var extent = c.size
            encoder.setVertexBytes(&extent, length: 8, index: 2)
            encoder.setVertexBytes(&bed, length: 16, index: 4)
            encoder.setFragmentTexture(gpu.wall(4), index: 1)
            encoder.setFragmentTexture(c.backdrop, index: 20)
            encoder.setRenderPipelineState(gpu.render("Garden", "fullscreenVertex", "gardenBackdrop"))
            encoder.fullscreen()
            encoder.setVertexBuffer(c.field.buffer, offset: 0, index: 0)
            if !notes.isEmpty {
                encoder.setRenderPipelineState(gpu.render("Garden", "gardenStemVertex", "gardenStemFragment", blend: .over))
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 50, instanceCount: notes.count, baseInstance: notes.lowerBound)
                encoder.setRenderPipelineState(gpu.render("Garden", "gardenCutVertex", "gardenCutFragment", blend: .over))
                for lead in [Int32(0), 1] {
                    var lead = lead
                    encoder.setVertexBytes(&lead, length: 4, index: 5)
                    encoder.quads(notes.count * 2, base: notes.lowerBound * 2)
                }
            }
            encoder.setRenderPipelineState(gpu.render("Garden", "gardenDotVertex", "dotFragment", blend: .over))
            encoder.quads(1)
        }
    }
}

final class LatticeScene: LitScene {
    private struct Info {
        var camera = SIMD2<Float>(), dotFrom = SIMD2<Float>(), dotTo = SIMD2<Float>()
        var pathCount: Int32 = 0, triadCount: Int32 = 0
        var triad = (SIMD2<Float>(), SIMD2<Float>(), SIMD2<Float>(), SIMD2<Float>())
        var triadAge: Float = 0, pad: Float = 0
    }
    private struct PathPoint { var at: SIMD2<Float>, time: Float, pad: Float = 0 }
    private struct Placed { var chord: Chord, corners: [SIMD2<Float>], center: SIMD2<Float> }

    private var info = Info()
    private var path: [PathPoint] = []
    private var placed: [Placed] = []
    private var owner: ObjectIdentifier?
    private var chordCount = 0
    private var names: (key: OMMCore.Key, texture: MTLTexture)?

    private static func node(_ fifths: Int, _ thirds: Int) -> SIMD2<Float> { SIMD2(Float(fifths) + 0.5 * Float(thirds), 0.8660 * Float(thirds)) }

    /// The copy of a pitch class closest to `point`.
    private static func nearest(_ pitchClass: Int, to point: SIMD2<Float>) -> (Int, Int) {
        let row = Int((point.y / 0.8660).rounded()), column = Int((point.x - 0.5 * Float(row)).rounded())
        var best = (0, 0), bestDistance = Float.infinity
        for thirds in row - 3...row + 3 {
            for fifths in column - 7...column + 7 where ((fifths * 7 + thirds * 4) % 12 + 12) % 12 == pitchClass {
                let distance = simd_distance(node(fifths, thirds), point)
                if distance < bestDistance { bestDistance = distance; best = (fifths, thirds) }
            }
        }
        return best
    }

    private static func place(_ chords: [Chord]) -> [Placed] {
        var last = SIMD2<Float>(0.5, 0.29)
        return chords.map { chord in
            let minor = [.minor, .minor7, .diminished, .halfDiminished, .diminished7].contains(chord.quality)
            let (q, r) = nearest(chord.root, to: last - (minor ? SIMD2(0.5, -0.29) : SIMD2(0.5, 0.29)))
            let corners = minor ? [node(q, r), node(q + 1, r - 1), node(q + 1, r)] : [node(q, r), node(q + 1, r), node(q, r + 1)]
            last = (corners[0] + corners[1] + corners[2]) / 3
            return Placed(chord: chord, corners: corners, center: last)
        }
    }

    override func prepare(_ c: SceneContext) {
        // A song's chords are known at once; a live player adds them one by one.
        if owner != ObjectIdentifier(c.field) || chordCount != c.field.chordCount {
            owner = ObjectIdentifier(c.field)
            chordCount = c.field.chordCount
            placed = Self.place(c.field.chords(before: .infinity, count: .max))
        }
        info = Info()
        let index = partitionPoint(placed.count) { placed[$0].chord.start <= c.time } - 1
        var center = SIMD2<Float>(0.5, 0.29)
        path = []
        if index >= 0 {
            // Glide towards each chord in turn. Recomputed from recent history, so scrubbing gives the same view.
            let rate = 0.25 + Double(c.params[1]) * 1.6
            let first = max(0, index - 14)
            center = placed[first].center
            for k in first...index {
                let until = k < index ? placed[k + 1].chord.start : c.time
                center += (placed[k].center - center) * Float(1 - exp(-(until - placed[k].chord.start) * rate))
            }
            path = (max(0, index - 11)...index).map { PathPoint(at: placed[$0].center, time: Float(placed[$0].chord.start)) }
            let now = placed[index]
            info.triadCount = 3
            info.triad = (now.corners[0], now.corners[1], now.corners[2], .zero)
            info.triadAge = Float(c.time - now.chord.start)
        }
        info.camera = center
        info.pathCount = Int32(path.count)

        func spot(_ pitch: Float, at time: Float) -> SIMD2<Float> {
            let k = partitionPoint(placed.count) { Float(placed[$0].chord.start) <= time + 0.02 } - 1
            let (q, r) = Self.nearest(Int(pitch) % 12, to: k >= 0 ? placed[k].center : center)
            return Self.node(q, r)
        }
        info.dotFrom = spot(c.frame.dot.from, at: c.frame.dotFromTime)
        info.dotTo = spot(c.frame.dot.to, at: c.frame.dotToTime)
        let key = c.field.key
        if names?.key != key { names = (key, makeNames(in: key)) }
    }

    private func bind(_ encoder: MTLRenderCommandEncoder) {
        encoder.setVertexBytes(&info, length: MemoryLayout<Info>.stride, index: 4)
        encoder.setFragmentBytes(&info, length: MemoryLayout<Info>.stride, index: 4)
    }

    override func drawLight(_ encoder: MTLRenderCommandEncoder, _ c: SceneContext) {
        bind(encoder)
        encoder.setRenderPipelineState(gpu.render("Lattice", "latticeNodeVertex", "latticeNodeLight", formats: Lumen.formats))
        encoder.quads(165)
        drawDotLight(encoder, "Lattice", "latticeDotVertex")
    }

    override func drawColor(_ encoder: MTLRenderCommandEncoder, _ c: SceneContext) {
        bind(encoder)
        encoder.setFragmentTexture(names?.texture, index: 2)
        encoder.setRenderPipelineState(gpu.render("Lattice", "fullscreenVertex", "latticeBackdrop"))
        encoder.fullscreen()
        if path.count > 1 {
            encoder.setRenderPipelineState(gpu.render("Lattice", "latticePathVertex", "latticePathFragment", blend: .over))
            encoder.setVertexBytes(path, length: path.count * MemoryLayout<PathPoint>.stride, index: 5)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 42, instanceCount: path.count - 1)
        }
        encoder.setRenderPipelineState(gpu.render("Lattice", "latticeNodeVertex", "latticeNodeFragment", blend: .over))
        encoder.quads(165)
        drawDot(encoder, "Lattice", "latticeDotVertex")
    }

    private func makeNames(in key: OMMCore.Key) -> MTLTexture {
        let cell = 192
        let context = CGContext(data: nil, width: cell * 12, height: cell, bitsPerComponent: 8, bytesPerRow: cell * 12, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        let font = NSFont.systemFont(ofSize: 84, weight: .medium)
        for pitchClass in 0..<12 {
            let text = NSAttributedString(string: key.name(of: pitchClass), attributes: [.font: font, .foregroundColor: NSColor.white])
            let line = CTLineCreateWithAttributedString(text)
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            context.textPosition = CGPoint(x: Double(cell * pitchClass) + (Double(cell) - width) / 2, y: (Double(cell) - font.capHeight) / 2)
            CTLineDraw(line, context)
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: cell * 12, height: cell, mipmapped: false)
        let texture = gpu.device.makeTexture(descriptor: descriptor)!
        texture.replace(region: MTLRegionMake2D(0, 0, cell * 12, cell), mipmapLevel: 0, withBytes: context.data!, bytesPerRow: cell * 12)
        return texture
    }
}

final class NaveScene: SceneRenderer {
    let isStill = false
    private struct Lamp { var a: SIMD4<Float>, color: SIMD4<Float> }
    private let gpu: RenderContext
    private var color: MTLTexture?, depth: MTLTexture?
    private let always: MTLDepthStencilState, less: MTLDepthStencilState
    private static let now: Float = 9, hall: Float = 7

    init(_ gpu: RenderContext) {
        self.gpu = gpu
        let state = MTLDepthStencilDescriptor()
        state.depthCompareFunction = .always
        always = gpu.device.makeDepthStencilState(descriptor: state)!
        state.depthCompareFunction = .less
        state.isDepthWriteEnabled = true
        less = gpu.device.makeDepthStencilState(descriptor: state)!
    }

    private func lamps(_ c: SceneContext, _ notes: Range<Int>) -> [Lamp] {
        let f = c.frame, speed = c.params[0], time = Float(c.time)
        var list: [Lamp] = []
        for index in notes {
            let n = c.field.notes[index]
            guard n.color.w > 0, n.flags & 1 == 0, n.start <= time, time < n.end + 0.5 else { continue }
            let lead = n.flags & 2 != 0
            let t = (n.pitch - f.lowPitch) / max(1, f.highPitch - f.lowPitch)
            let isLive = f.isLive > 0
            let near = isLive ? Self.now : max(Self.now - (lead ? 3.2 : 1.4), Self.now + (n.start - time) * speed)
            let far = min(Self.now + 3, Self.now + (isLive ? time - n.start : n.end - time) * speed)
            let fade = n.end > time ? min(1, (time - n.start) * 30) : exp(-(time - n.end) * 9)
            var power = (lead ? 1.6 : 0.22) * (0.4 + n.velocity) * fade * f.s.0.x
            if f.isLight > 0 {
                let top = max(n.color.x, n.color.y, n.color.z), low = min(n.color.x, n.color.y, n.color.z)
                power *= min(1, max(0, (top - low) / max(top, 0.02) * 1.2 - 0.25))
            }
            let height = lead ? 2.3 : 0.35 + 0.8 * n.velocity
            list.append(Lamp(a: SIMD4((t - 0.5) * Self.hall * 1.55, height, max(0.3, near), max(near + 0.1, far)), color: SIMD4(n.color.x, n.color.y, n.color.z, power)))
        }
        return Array(list.sorted { $0.color.w > $1.color.w }.prefix(14))
    }

    func draw(_ c: SceneContext, into target: MTLTexture) {
        if color?.width != target.width || color?.height != target.height {
            color = gpu.texture(target.width, target.height, samples: 4)
            depth = gpu.texture(target.width, target.height, .depth32Float, samples: 4)
        }
        let speed = Double(c.params[0])
        let isLive = c.frame.isLive > 0
        let behind = 9 / speed, ahead = 90 / speed
        let from = c.time - (isLive ? ahead : behind), to = c.time + (isLive ? behind : ahead)
        let notes = c.field.window(from: from, to: to)
        let beats = c.field.beats(from: from, to: to).filter { $0.bar > 0.5 }
        var lamps = lamps(c, notes)
        var count = SIMD4<Int32>(Int32(lamps.count), 0, 0, 0)
        if lamps.isEmpty { lamps.append(Lamp(a: .zero, color: .zero)) }

        c.commands.pass([color!], depth: depth, resolve: target) { encoder in
            encoder.setFrame(&c.frame)
            encoder.setFragmentTexture(c.backdrop, index: 20)
            encoder.setVertexBuffer(c.spot, offset: 0, index: 9)
            var extent = c.size
            encoder.setVertexBytes(&extent, length: 8, index: 2)
            lamps.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 4) }
            encoder.setFragmentBytes(&count, length: 16, index: 5)
            func pipeline(_ vertex: String, _ fragment: String = "naveFragment", _ blend: RenderContext.Blend = .opaque) {
                encoder.setRenderPipelineState(gpu.render("Nave", vertex, fragment, blend: blend, depth: true, samples: 4))
            }

            encoder.setDepthStencilState(always)
            pipeline("fullscreenVertex", "naveSkyFragment")
            encoder.fullscreen()
            encoder.setDepthStencilState(less)

            func solids(mirror: Float) {
                var mirror = mirror
                encoder.setVertexBytes(&mirror, length: 4, index: 2)
                if !beats.isEmpty {
                    pipeline("naveRibVertex")
                    encoder.setVertexBytes(beats, length: beats.count * 8, index: 0)
                    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 36, instanceCount: beats.count * 3)
                }
                if !notes.isEmpty {
                    pipeline("naveFinVertex")
                    encoder.setVertexBuffer(c.field.buffer, offset: 0, index: 0)
                    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 36, instanceCount: notes.count, baseInstance: notes.lowerBound)
                }
            }
            func shell(_ surface: Int32) {
                var surface = surface
                encoder.setVertexBytes(&surface, length: 4, index: 3)
                pipeline("naveShellVertex", "naveFragment", .over)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
            }
            // The mirrored hall lies under the floor, which is then laid over it part-transparent.
            if c.params[4] > 0.01 { solids(mirror: -1) }
            for surface in [Int32(0), 1, 2] { shell(surface) }
            solids(mirror: 1)
            encoder.setDepthStencilState(always)
            pipeline("naveDotVertex", "dotFragment", .over)
            encoder.quads(1)
        }
    }
}

public enum LabSource {
    public static let standard = """
    // uv runs 0...1 from the top left. p is centred: y goes from -0.5 to 0.5.
    // keys[60].level is how loud middle C is right now. f.sig[Bass], f.sig[Beat]
    // and the rest run 0...1. The six knobs are f.p[0] to f.p[5].
    float3 paint(float2 uv, float2 p, constant Frame &f, const device Key *keys) {
        float3 c = f.ground.rgb;
        p -= float2(0.22, 0.05);
        float r = length(p), a = atan2(p.y, p.x);
        // One ring per key. Only the few rings near this pixel can touch it.
        int near = 24 + int((r - 0.06) / 0.74 * 76.0);
        for (int i = max(24, near - 4); i < min(100, near + 5); i++) {
            Key k = keys[i];
            float ring = mix(0.06, 0.80, float(i - 24) / 76.0);
            float wave = k.level * 0.022 * sin(a * (4.0 + f.p[0] * 12.0) + k.age * 9.0);
            float width = 0.0006 + k.level * 0.0035 * (0.5 + f.p[1]);
            float line = smoothstep(width + 0.0012, width, abs(r + wave - ring));
            c = mix(c, mix(f.ink.rgb, k.color.rgb, step(0.01, k.level)), line * (0.10 + k.level));
        }
        return c;
    }
    """
}

final class LabScene: SceneRenderer {
    let isStill = false
    private let gpu: RenderContext
    private var source: String?
    private var pipeline: MTLRenderPipelineState?
    private(set) var error: String?

    init(_ gpu: RenderContext) { self.gpu = gpu }

    private func compile(_ text: String) {
        source = text
        do {
            let library = try gpu.makeLibrary("#line 1 \"paint\"\n" + text + "\n#line 1 \"lab\"\n" + RenderContext.source("Lab"), name: "Lab")
            guard library.functionNames.contains("labFragment") else { return }
            pipeline = gpu.render("Lab", "fullscreenVertex", "labFragment", library: library)
            error = nil
        } catch {
            // Keep only the lines that point into the user's own code.
            let lines = error.localizedDescription.split(separator: "\n").filter { $0.contains("error:") }
            let own = lines.filter { $0.hasPrefix("paint:") }
            self.error = (own.isEmpty ? ["Write a function called paint that returns a float3."] : own.map(String.init)).prefix(4).map { $0.replacingOccurrences(of: "paint:", with: "Line ") }.joined(separator: "\n")
        }
    }

    func draw(_ c: SceneContext, into target: MTLTexture) {
        let text = c.input.look.shader.isEmpty ? LabSource.standard : c.input.look.shader
        if text != source { compile(text) }
        if pipeline == nil, text != LabSource.standard {
            let failure = error
            compile(LabSource.standard)
            source = text
            error = failure
        }
        c.commands.pass([target]) { encoder in
            encoder.setFrame(&c.frame)
            encoder.setVertexBuffer(c.spot, offset: 0, index: 9)
            encoder.setKeys(c.keys)
            var extent = c.size
            encoder.setVertexBytes(&extent, length: 8, index: 2)
            if let pipeline {
                encoder.setRenderPipelineState(pipeline)
                encoder.fullscreen()
            }
            encoder.setRenderPipelineState(gpu.render("LabDot", "labDotVertex", "dotFragment", blend: .over))
            encoder.quads(1)
        }
    }
}
