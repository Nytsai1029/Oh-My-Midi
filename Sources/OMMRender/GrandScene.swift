import CoreGraphics
import Foundation
import ImageIO
import Metal
import OMMCore
import simd

/// The prepared pictures of the concert grand from one camera. The files are made by GrandBake; docs/GRAND.md describes them.
final class GrandPictures {
    struct Plan: Decodable {
        struct Wire: Decodable { var note: Int; var from: [Float]; var to: [Float]; var radius: Float; var wound: Bool }
        struct Key: Decodable { var note: Int; var rect: [Float] }
        var width: Int, height: Int, range: Float, gain: Float, keyFront: Float, keyBack: Float
        var strings: [Wire], keys: [Key]
    }
    struct Wire { var from: SIMD2<Float>, to: SIMD2<Float>, radius: Float, note: Int32, wound: Float, unused: Float = 0 }

    let plan: Plan
    let wires: MTLBuffer
    let lights: [MTLTexture], bare: MTLTexture, albedo: MTLTexture, down: [MTLTexture]
    let near: MTLTexture, keys: MTLTexture

    private init(_ folder: URL, small: Bool, gpu: RenderContext) throws {
        plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: folder.appending(path: "plan.json")))
        let list = plan.strings.map { Wire(from: SIMD2($0.from[0], $0.from[1]), to: SIMD2($0.to[0], $0.to[1]), radius: $0.radius, note: Int32($0.note), wound: $0.wound ? 1 : 0) }
        wires = list.withUnsafeBytes { gpu.device.makeBuffer(bytes: $0.baseAddress!, length: $0.count)! }
        let names = ["light0", "light1", "light2", "bare", "albedo", "down0", "down1", "down2", "down3"]
        var loaded = [MTLTexture?](repeating: nil, count: names.count)
        let lock = NSLock()
        // Three at a time: each needs about 160 MB while it is unpacked.
        DispatchQueue.concurrentPerform(iterations: 3) { lane in
            for k in stride(from: lane, to: names.count, by: 3) {
                autoreleasepool {
                    let texture = try? Self.picture(folder.appending(path: names[k] + ".heic"), small: small, gpu: gpu)
                    lock.lock(); loaded[k] = texture; lock.unlock()
                }
            }
        }
        guard !loaded.contains(where: { $0 == nil }) else { throw CocoaError(.fileReadCorruptFile) }
        let all = loaded.map { $0! }
        lights = Array(all[0..<3]); bare = all[3]; albedo = all[4]; down = Array(all[5...])
        near = try Self.map(folder.appending(path: "near.bin"), plan.width / 4, plan.height / 4, .rgba8Uint, 4, gpu)
        keys = try Self.map(folder.appending(path: "keys.bin"), plan.width, plan.height, .r8Uint, 1, gpu)
    }

    private static func map(_ url: URL, _ width: Int, _ height: Int, _ format: MTLPixelFormat, _ bytes: Int, _ gpu: RenderContext) throws -> MTLTexture {
        let data = try (Data(contentsOf: url) as NSData).decompressed(using: .lzfse) as Data
        guard data.count == width * height * bytes else { throw CocoaError(.fileReadCorruptFile) }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        let texture = gpu.device.makeTexture(descriptor: descriptor)!
        data.withUnsafeBytes { texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: width * bytes) }
        return texture
    }

    private static func picture(_ url: URL, small: Bool, gpu: RenderContext) throws -> MTLTexture {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw CocoaError(.fileReadNoSuchFile) }
        let thumbnail = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 960] as CFDictionary
        guard let image = small ? CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnail) : CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw CocoaError(.fileReadCorruptFile) }
        let width = image.width, height = image.height
        // Drawn in its own colour space, so the stored numbers come through unchanged.
        let info = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 16, bytesPerRow: width * 8, space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: info)
        else { throw CocoaError(.fileReadCorruptFile) }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Unorm, width: width, height: height, mipmapped: false)
        let wide = gpu.device.makeTexture(descriptor: descriptor)!
        wide.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: context.data!, bytesPerRow: width * 8)
        let packed = gpu.texture(width, height, .rgb10a2Unorm, mips: true)
        let commands = gpu.queue.makeCommandBuffer()!, encoder = commands.makeComputeCommandEncoder()!
        encoder.dispatch(gpu.compute("Grand", "grandPack"), textures: [packed, wide])
        encoder.endEncoding()
        // The GPU compresses textures it may only read, which makes sampling them cheaper.
        let readOnly = gpu.texture(width, height, .rgb10a2Unorm, mips: true, usage: .shaderRead)
        let blit = commands.makeBlitCommandEncoder()!
        blit.generateMipmaps(for: packed)
        blit.copy(from: packed, to: readOnly)
        blit.optimizeContentsForGPUAccess(texture: readOnly)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        return readOnly
    }

    // MARK: Shared copies. A full set takes about 480 MB, so only scenes in use keep one.

    private final class Weak { weak var value: GrandPictures? }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: Weak] = [:]
    private static let loader = DispatchQueue(label: "grand.pictures", qos: .userInitiated)

    static func available(_ view: String, small: Bool) -> GrandPictures? {
        lock.lock(); defer { lock.unlock() }
        return cache["\(view).\(small)"]?.value
    }
    static func load(_ view: String, small: Bool, gpu: RenderContext) -> GrandPictures {
        loader.sync {
            if let ready = available(view, small: small) { return ready }
            let folder = RenderContext.shaderDirectory.deletingLastPathComponent().appending(path: "Grand/\(view)")
            let pictures: GrandPictures
            do { pictures = try GrandPictures(folder, small: small, gpu: gpu) } catch { fatalError("The pictures in \(folder.path) cannot be read: \(error)") }
            lock.lock(); defer { lock.unlock() }
            let box = Weak()
            box.value = pictures
            cache["\(view).\(small)"] = box
            return pictures
        }
    }
}

/// A real instrument from above. As a stage scene it shows the whole piano; as a roll it shows the keyboard, with notes coming in over the strings.
class GrandScene: SceneRenderer {
    private struct Info {
        var origin = SIMD2<Float>(), dx = SIMD2<Float>(), dy = SIMD2<Float>()
        var toX = SIMD2<Float>(), toY = SIMD2<Float>(), shift = SIMD2<Float>()
        var along = SIMD2<Float>(), across = SIMD2<Float>(), picture = SIMD2<Float>()
        var light = SIMD4<Float>(), play = SIMD4<Float>(), code = SIMD4<Float>(), bars = SIMD4<Float>(), scale = SIMD4<Float>()
    }
    private struct KeyState { var color = SIMD4<Float>(), press: Float = 0, lift: Float = 0, swing: Float = 0, light: Float = 0 }
    private struct Place { var back = SIMD2<Float>(), half: Float = 0, black: Float = -1 }

    private let gpu: RenderContext
    private let lumen: Lumen
    private var pictures: GrandPictures?, viewName = ""
    private var linear: MTLTexture?
    private var readyAt: Double?
    private let gate = NSLock()
    private var arriving: GrandPictures?
    private var isLoading = false

    var isRoll: Bool { false }

    required init(_ gpu: RenderContext) {
        self.gpu = gpu
        lumen = Lumen(gpu)
    }

    /// Stills wait for the pictures. On screen the lights come up once they have arrived.
    private func prepare(_ view: String, _ c: SceneContext) -> Bool {
        let small = max(c.size.x, c.size.y) < 900
        if viewName != view { pictures = nil; readyAt = nil; viewName = view }
        if pictures != nil { return true }
        if c.isStill { pictures = GrandPictures.load(view, small: small, gpu: gpu); readyAt = -100; return true }
        gate.lock(); defer { gate.unlock() }
        if let arriving { pictures = arriving; self.arriving = nil; isLoading = false; readyAt = c.input.wall; return true }
        if !isLoading {
            isLoading = true
            let gpu = gpu
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let loaded = GrandPictures.load(view, small: small, gpu: gpu)
                guard let self else { return }
                self.gate.lock(); self.arriving = loaded; self.gate.unlock()
            }
        }
        return false
    }

    func draw(_ c: SceneContext, into target: MTLTexture) {
        // The keyboard close-up has no height to spare, so squarer pictures show the whole instrument instead, keys at the bottom.
        let isTall = c.size.x < c.size.y * (isRoll ? 1.25 : 1)
        guard prepare(isRoll && !isTall ? "keys" : "overhead", c), let pictures else {
            c.commands.pass([target], clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)) { _ in }
            return
        }
        if linear?.width != target.width || linear?.height != target.height { linear = gpu.texture(target.width, target.height) }
        let linear = linear!
        var info = place(c, pictures, isTall: isTall)
        info.scale.w = Float(min(1, max(0, (c.input.wall - (readyAt ?? 0)) / 0.7)))
        var hands = hands(c)
        var places = keyPlaces(info, pictures)
        let notes = isRoll ? c.field.window(from: info.bars.w > 0 ? c.time - Double(info.bars.x) * 1.1 : c.time, to: info.bars.w > 0 ? c.time : c.time + Double(info.bars.x) * 1.1) : 0..<0

        func bind(_ encoder: MTLRenderCommandEncoder, _ extent: SIMD2<Float>) {
            var extent = extent
            encoder.setFrame(&c.frame)
            encoder.setVertexBytes(&extent, length: 8, index: 2)
            encoder.setVertexBytes(&info, length: MemoryLayout<Info>.stride, index: 4)
            encoder.setFragmentBytes(&info, length: MemoryLayout<Info>.stride, index: 4)
            let length = MemoryLayout<KeyState>.stride * hands.count
            encoder.setVertexBytes(&hands, length: length, index: 5)
            encoder.setFragmentBytes(&hands, length: length, index: 5)
            encoder.setVertexBuffer(c.spot, offset: 0, index: 9)
        }
        func usePlaces(_ encoder: MTLRenderCommandEncoder) { encoder.setVertexBytes(&places, length: MemoryLayout<Place>.stride * places.count, index: 6) }

        lumen.resize(c.size)
        c.frame.lightExtent = lumen.extent
        lumen.solve(c.commands, reach: c.frame.s.0.y) { encoder in
            bind(encoder, lumen.extent)
            encoder.setRenderPipelineState(gpu.render("Grand", "grandWireLightVertex", "grandWireLight", formats: Lumen.formats))
            encoder.setVertexBuffer(pictures.wires, offset: 0, index: 0)
            encoder.quads(pictures.plan.strings.count)
            usePlaces(encoder)
            if !notes.isEmpty {
                var every = Int32(-1)
                encoder.setRenderPipelineState(gpu.render("Grand", "grandBarVertex", "grandBarLight", formats: Lumen.formats))
                encoder.setVertexBuffer(c.field.buffer, offset: 0, index: 0)
                encoder.setVertexBytes(&every, length: 4, index: 7)
                encoder.quads(notes.count, base: notes.lowerBound)
            }
            encoder.setRenderPipelineState(gpu.render("Grand", "grandDotVertex", "dotLight", formats: Lumen.formats))
            encoder.quads(1)
        }

        c.commands.pass([linear]) { encoder in
            bind(encoder, c.size)
            encoder.setFragmentTexture(lumen.result, index: 0)
            for k in 0..<3 { encoder.setFragmentTexture(pictures.lights[k], index: 1 + k) }
            encoder.setFragmentTexture(pictures.albedo, index: 4)
            encoder.setFragmentTexture(pictures.near, index: 5)
            encoder.setFragmentTexture(pictures.keys, index: 6)
            encoder.setFragmentTexture(pictures.bare, index: 7)
            for k in 0..<4 { encoder.setFragmentTexture(pictures.down[k], index: 8 + k) }
            encoder.setRenderPipelineState(gpu.render("Grand", "fullscreenVertex", "grandBackdrop"))
            encoder.fullscreen()

            encoder.setVertexBuffer(pictures.wires, offset: 0, index: 0)
            var margin: Float = 1.5
            encoder.setVertexBytes(&margin, length: 4, index: 6)
            encoder.setRenderPipelineState(gpu.render("Grand", "grandWireVertex", "grandWireFragment", blend: .add))
            encoder.quads(pictures.plan.strings.count)
            if info.play.y > 0 {
                margin = 26 * c.frame.scale
                encoder.setVertexBytes(&margin, length: 4, index: 6)
                encoder.setRenderPipelineState(gpu.render("Grand", "grandWireVertex", "grandGlowFragment", blend: .add))
                encoder.quads(pictures.plan.strings.count)
            }

            usePlaces(encoder)
            if !notes.isEmpty {
                encoder.setVertexBuffer(c.field.buffer, offset: 0, index: 0)
                encoder.setRenderPipelineState(gpu.render("Grand", "grandShadowVertex", "grandShadowFragment", blend: .over))
                encoder.quads(notes.count, base: notes.lowerBound)
                encoder.setRenderPipelineState(gpu.render("Grand", "grandBarVertex", "grandBarFragment", blend: .over))
                for rank in 0..<3 {
                    var rank = Int32(rank)
                    encoder.setVertexBytes(&rank, length: 4, index: 7)
                    encoder.quads(notes.count, base: notes.lowerBound)
                }
            }
            encoder.setRenderPipelineState(gpu.render("Grand", "grandDotVertex", "dotFragment", blend: .over))
            encoder.quads(1)
        }

        c.commands.pass([target]) { encoder in
            bind(encoder, c.size)
            encoder.setRenderPipelineState(gpu.render("Grand", "fullscreenVertex", "grandDevelop"))
            encoder.setFragmentTexture(linear, index: 0)
            encoder.fullscreen()
        }
    }

    // MARK: Framing

    private func place(_ c: SceneContext, _ pictures: GrandPictures, isTall: Bool) -> Info {
        let p = c.params, plan = pictures.plan, picture = SIMD2(Float(plan.width), Float(plan.height))
        let isKeys = isRoll && !isTall
        var info = Info()
        info.picture = picture
        // How far the screen's axes run in the picture. Tall screens turn the instrument to stand on its keyboard.
        let wide = isTall ? SIMD2(picture.y, picture.x) : picture
        var zoom = max(c.size.x / wide.x, c.size.y / wide.y)
        // Never cut into the keyboard, or into the piano. Beyond the picture's edge the floor goes on.
        if isKeys { zoom = min(zoom, c.size.x / (wide.x * 0.83)) }
        else if isTall { zoom = min(zoom, c.size.y / (wide.y * 0.93), c.size.x / (wide.x * 0.76)) }
        else { zoom = min(zoom, c.size.x / (wide.x * 0.93), c.size.y / (wide.y * 0.76)) }
        var middle = wide / 2
        if isRoll {
            let visible = c.size / zoom
            // Wide pictures lose height, so they come in closer to the keys.
            if isKeys { middle.y = wide.y - visible.y / 2 - max(0, (1 - plan.keyFront) * wide.y - 0.055 * visible.y) * smoothstep(wide.y, wide.y * 0.6, visible.y) }
        } else {
            zoom *= p[0]
            let visible = c.size / zoom, slack = simd_max((wide - visible) / 2, .zero)
            let wall = Float(c.input.wall), drift = p[2]
            let sway = SIMD2(sin(wall * 0.043) + 0.5 * sin(wall * 0.071 + 1), sin(wall * 0.057 + 2) + 0.5 * sin(wall * 0.031)) / 1.5
            let along = SIMD2<Float>(isTall ? 0 : 1, isTall ? -1 : 0)
            middle += along * slack * (p[1] * 2 - 1) + sway * drift * simd_min(slack, SIMD2(repeating: wide.x * 0.03))
            middle = simd_clamp(middle, wide / 2 - slack, wide / 2 + slack)
        }
        // The bench runs out of the picture on the player's side, so extra floor goes to the tail's side.
        if !isKeys {
            let visible = c.size / zoom
            if !isTall, visible.x > wide.x { middle.x = visible.x / 2 }
            if isTall, visible.y > wide.y { middle.y = wide.y - visible.y / 2 }
        }
        let corner = middle - c.size / zoom / 2
        if isTall {
            // Screen x runs from bass to treble, which is down the picture; screen y runs from tail to keys, which is towards its left.
            info.origin = SIMD2(1 - corner.y / picture.x, corner.x / picture.y)
            info.dx = SIMD2(0, 1 / zoom / picture.y)
            info.dy = SIMD2(-1 / zoom / picture.x, 0)
            info.toX = SIMD2(0, -picture.x * zoom)
            info.toY = SIMD2(picture.y * zoom, 0)
            info.shift = SIMD2(-corner.x * zoom, (picture.x - corner.y) * zoom)
            info.along = SIMD2(0, -1); info.across = SIMD2(1, 0)
        } else {
            info.origin = corner / picture
            info.dx = SIMD2(1 / zoom / picture.x, 0)
            info.dy = SIMD2(0, 1 / zoom / picture.y)
            info.toX = SIMD2(picture.x * zoom, 0)
            info.toY = SIMD2(0, picture.y * zoom)
            info.shift = -corner * zoom
            info.along = isKeys ? SIMD2(0, -1) : SIMD2(1, 0)
            info.across = isKeys ? SIMD2(1, 0) : SIMD2(0, 1)
        }
        let l = isRoll ? 4 : 3
        info.light = SIMD4(p[l], p[l + 1], p[l + 2], p[l + 3])
        info.play = SIMD4(p[l + 4], p[l + 5], p[l + 6], c.frame.s.0.x)
        // Halfway between the back of the keys and the hammers.
        let end = isKeys ? 1 - plan.keyBack : plan.keyBack
        info.code = SIMD4(log2(1 + plan.gain * plan.range), plan.gain, end + 0.05, isKeys ? 1 : 0)
        let isRising = isRoll && (p[0] > 0.5 || c.frame.isLive > 0)
        info.bars = isRoll ? SIMD4(p[1], p[2], p[3], isRising ? 1 : 0) : SIMD4(1, 1, 0, 0)
        // Whole keyboard: 52 white keys of 23.57 mm.
        let first = plan.keys[0].rect, last = plan.keys[87].rect
        let span = isKeys ? (last[2] - first[0]) * picture.x * zoom : (last[3] - first[1]) * picture.y * zoom
        info.scale.x = span / 1.2257
        let back = isKeys ? SIMD2(0.5, plan.keyBack) : SIMD2(plan.keyBack, 0.5)
        let strike = info.toX * back.x + info.toY * back.y + info.shift
        info.scale.y = info.along.y < 0 ? max(strike.y, 1) : max(c.size.x - strike.x, 1)
        return info
    }

    private func keyPlaces(_ info: Info, _ pictures: GrandPictures) -> [Place] {
        var places = [Place](repeating: Place(), count: 128)
        let isKeys = info.code.w > 0
        for key in pictures.plan.keys {
            let r = key.rect, black = [1, 3, 6, 8, 10].contains((key.note + 20) % 12)
            let back = isKeys ? SIMD2((r[0] + r[2]) / 2, pictures.plan.keyBack) : SIMD2(pictures.plan.keyBack, (r[1] + r[3]) / 2)
            let half = isKeys ? (r[2] - r[0]) / 2 * simd_length(info.toX) : (r[3] - r[1]) / 2 * simd_length(info.toY)
            places[key.note + 20] = Place(back: info.toX * back.x + info.toY * back.y + info.shift, half: half, black: black ? 1 : 0)
        }
        return places
    }

    // MARK: Playing

    /// Keys, dampers and strings at one moment, worked out from the notes alone so any frame can be drawn on its own. Index 0 stays at rest.
    private func hands(_ c: SceneContext) -> [KeyState] {
        var out = [KeyState](repeating: KeyState(), count: 89)
        let time = Float(c.time), range = c.field.window(from: c.time - 9, to: c.time)
        let notes = c.field.buffer.contents().assumingMemoryBound(to: GPUNote.self)
        let pedal = c.field.pedal(at: c.time)
        for k in 1...88 { out[k].lift = pedal }
        for index in range {
            let note = notes[index], k = Int(note.pitch) - 20
            guard (1...88).contains(k), note.color.w > 0, note.flags & 1 == 0, note.start <= time else { continue }
            let age = time - note.start, since = time - note.end
            let press = smoothstep(0, 0.024, age) * (1 - smoothstep(0, 0.080, since))
            let damped = time - Float(c.field.damped(after: Double(note.end)))
            let ring = k > 69 ? 1 : exp(-max(0, damped) / 0.07)
            let hold = 4.2 * pow(0.955, Float(k))
            let swing = pow(note.velocity, 1.3) * exp(-age / max(0.25, hold)) * ring * smoothstep(0, 0.012, age)
            let light = (0.35 + 0.65 * note.velocity) * (0.30 + 0.70 * exp(-age / max(0.5, hold * 0.8))) * ring * smoothstep(0, 0.02, age)
            out[k].press = max(out[k].press, press)
            out[k].lift = max(out[k].lift, press)
            out[k].swing = max(out[k].swing, swing)
            if light > out[k].light {
                out[k].light = light
                out[k].color = SIMD4(SIMD3(note.color.x, note.color.y, note.color.z), press)
            }
        }
        return out
    }
}

final class GrandRollScene: GrandScene {
    override var isRoll: Bool { true }
}

private func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float { let t = min(1, max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t) }
