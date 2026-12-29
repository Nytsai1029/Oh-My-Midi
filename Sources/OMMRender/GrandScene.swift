import CoreGraphics
import Foundation
import ImageIO
import Metal
import OMMCore
import OMMGrand
import simd

/// The prepared pictures of the concert grand from one camera. docs/GRAND.md describes them.
final class GrandPictures {
    /// Mirrors GrandString in Grand.metal.
    struct Wire {
        var from: SIMD2<Float>, to: SIMD2<Float>
        var radii: SIMD2<Float>, depths: SIMD2<Float>
        var length: Float, wound: Float, note: Int32, unused: Float = 0
    }

    let sheet: Sheet
    let wires: MTLBuffer
    let lights: [MTLTexture], albedo: MTLTexture
    /// Missing while a picture is still developing.
    let bare: MTLTexture?, down: [MTLTexture]?
    let near: MTLTexture, keys: MTLTexture, pressed: MTLTexture?
    /// How much of each pixel is instrument rather than floor. Sets made by earlier versions lack it until `cover(with:)`.
    private(set) var cover: MTLTexture?

    static let assets = RenderContext.shaderDirectory.deletingLastPathComponent().appending(path: "Grand")

    private static func wires(_ sheet: Sheet, _ gpu: RenderContext) -> MTLBuffer {
        let list = sheet.wires.map {
            Wire(from: SIMD2($0.from[0], $0.from[1]), to: SIMD2($0.to[0], $0.to[1]), radii: SIMD2($0.radii[0], $0.radii[1]), depths: SIMD2($0.depths[0], $0.depths[1]),
                 length: $0.length, wound: $0.wound ? 1 : 0, note: Int32($0.note))
        }
        return list.withUnsafeBytes { gpu.device.makeBuffer(bytes: $0.baseAddress!, length: max(48, $0.count))! }
    }

    init(folder: URL, small: Bool, gpu: RenderContext) throws {
        sheet = try JSONDecoder().decode(Sheet.self, from: Data(contentsOf: folder.appending(path: "plan.json")))
        wires = Self.wires(sheet, gpu)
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
        func bytes(_ name: String) throws -> [UInt8] { try [UInt8]((Data(contentsOf: folder.appending(path: name)) as NSData).decompressed(using: .lzfse) as Data) }
        near = try Self.map(bytes("near.bin"), sheet.width / 4, sheet.height / 4, .rgba8Uint, 4, gpu)
        keys = try Self.map(bytes("keys.bin"), sheet.width, sheet.height, .r8Uint, 1, gpu)
        pressed = try Self.map(bytes("pressed.bin"), sheet.width, sheet.height, .rgba8Uint, 4, gpu)
        cover = try? Self.map(bytes("cover.bin"), sheet.width, sheet.height, .r8Unorm, 1, gpu)
    }
    func cover(with bytes: [UInt8], gpu: RenderContext) { cover = try? Self.map(bytes, sheet.width, sheet.height, .r8Unorm, 1, gpu) }

    /// Straight from the studio, without a detour over files.
    init(_ negative: Negative, gpu: RenderContext) throws {
        sheet = negative.sheet
        wires = Self.wires(sheet, gpu)
        var made: [String: MTLTexture] = [:]
        for (name, plane, code) in negative.pictures {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgb10a2Unorm, width: plane.width, height: plane.height, mipmapped: false)
            let flat = gpu.device.makeTexture(descriptor: descriptor)!
            Negative.packed(plane, code).withUnsafeBytes { flat.replace(region: MTLRegionMake2D(0, 0, plane.width, plane.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: plane.width * 4) }
            made[name] = Self.finished(flat, gpu)
        }
        lights = (0..<3).map { made["light\($0)"]! }
        albedo = made["albedo"]!
        bare = made["bare"]
        down = negative.down == nil ? nil : (0..<Studio.states).map { made["down\($0)"]! }
        near = try Self.map(negative.near, sheet.width / 4, sheet.height / 4, .rgba8Uint, 4, gpu)
        keys = try Self.map(negative.keys, sheet.width, sheet.height, .r8Uint, 1, gpu)
        pressed = try negative.pressed.map { try Self.map($0, negative.sheet.width, negative.sheet.height, .rgba8Uint, 4, gpu) }
        cover = try Self.map(negative.cover, sheet.width, sheet.height, .r8Unorm, 1, gpu)
    }

    private static func map(_ data: [UInt8], _ width: Int, _ height: Int, _ format: MTLPixelFormat, _ bytes: Int, _ gpu: RenderContext) throws -> MTLTexture {
        guard data.count == width * height * bytes else { throw CocoaError(.fileReadCorruptFile) }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        let texture = gpu.device.makeTexture(descriptor: descriptor)!
        data.withUnsafeBytes { texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: width * bytes) }
        return texture
    }

    /// Copies a picture into the form the GPU samples fastest, with smaller versions of itself. It compresses textures it may only read.
    private static func finished(_ source: MTLTexture, _ gpu: RenderContext) -> MTLTexture {
        let packed = gpu.texture(source.width, source.height, .rgb10a2Unorm, mips: true), readOnly = gpu.texture(source.width, source.height, .rgb10a2Unorm, mips: true, usage: .shaderRead)
        let commands = gpu.queue.makeCommandBuffer()!, encoder = commands.makeComputeCommandEncoder()!
        encoder.dispatch(gpu.compute("Grand", "grandPack"), textures: [packed, source])
        encoder.endEncoding()
        let blit = commands.makeBlitCommandEncoder()!
        blit.generateMipmaps(for: packed)
        blit.copy(from: packed, to: readOnly)
        blit.optimizeContentsForGPUAccess(texture: readOnly)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        return readOnly
    }

    private static func picture(_ url: URL, small: Bool, gpu: RenderContext) throws -> MTLTexture {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw CocoaError(.fileReadNoSuchFile) }
        let thumbnail = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 960] as CFDictionary
        guard let image = small ? CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnail) : CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw CocoaError(.fileReadCorruptFile) }
        let width = image.width, height = image.height
        func upload(_ format: MTLPixelFormat, _ bytes: UnsafeRawPointer, _ row: Int) -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            let texture = gpu.device.makeTexture(descriptor: descriptor)!
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: bytes, bytesPerRow: row)
            return finished(texture, gpu)
        }
        // Full pictures unpack to ten bits per channel, which the GPU reads as they are.
        if image.bitsPerComponent == 10, image.bitsPerPixel == 32, image.bitmapInfo.pixelFormat == .RGB101010, image.bitmapInfo.byteOrder == .order32Little, let data = image.dataProvider?.data {
            return withExtendedLifetime(data) { upload(.bgr10a2Unorm, CFDataGetBytePtr(data), image.bytesPerRow) }
        }
        // Drawn in its own colour space, so the stored numbers come through unchanged.
        let info = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 16, bytesPerRow: width * 8, space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: info)
        else { throw CocoaError(.fileReadCorruptFile) }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return withExtendedLifetime(context) { upload(.rgba16Unorm, context.data!, width * 8) }
    }

    // MARK: Shared copies. A full set takes about 480 MB, so only scenes in use keep one.

    private final class Weak { weak var value: GrandPictures? }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: Weak] = [:]
    private static let loader = DispatchQueue(label: "grand.pictures", qos: .userInitiated)

    /// One of the two views that ship with the app.
    static func load(_ view: String, small: Bool, gpu: RenderContext) -> GrandPictures {
        loader.sync {
            let key = "\(view).\(small)"
            lock.lock()
            let ready = cache[key]?.value
            lock.unlock()
            if let ready { return ready }
            let folder = assets.appending(path: view), pictures: GrandPictures
            do { pictures = try GrandPictures(folder: folder, small: small, gpu: gpu) } catch { fatalError("The pictures in \(folder.path) cannot be read: \(error)") }
            lock.lock(); defer { lock.unlock() }
            let box = Weak()
            box.value = pictures
            cache[key] = box
            return pictures
        }
    }
}

/// A real instrument. As a stage scene it shows the whole piano; as a roll it looks at the keyboard, with notes coming in over the strings.
/// From above, and without its lid, it uses pictures that ship with the app. Everything else goes to the darkroom.
class GrandScene: SceneRenderer {
    private struct Info {
        var origin = SIMD2<Float>(), dx = SIMD2<Float>(), dy = SIMD2<Float>()
        var toX = SIMD2<Float>(), toY = SIMD2<Float>(), shift = SIMD2<Float>()
        var picture = SIMD2<Float>(), isFolded: Float = 0, fade: Float = 0
        var light = SIMD4<Float>(), play = SIMD4<Float>(), code = SIMD4<Float>(), bars = SIMD4<Float>(), path = SIMD4<Float>()
        var eye = SIMD4<Float>(), right = SIMD4<Float>(), up = SIMD4<Float>(), forward = SIMD4<Float>()
    }
    private struct KeyState { var color = SIMD4<Float>(), press: Float = 0, lift: Float = 0, swing: Float = 0, light: Float = 0 }

    private let gpu: RenderContext
    private let lumen: Lumen
    private var pictures: GrandPictures?, shown = ""
    private var linear: MTLTexture?
    private var readyAt: Double?
    private let gate = NSLock()
    private var arriving: (name: String, pictures: GrandPictures)?
    private var isLoading = false, usesDarkroom = false
    private lazy var nothing: MTLTexture = {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
        let texture = gpu.device.makeTexture(descriptor: descriptor)!
        var half = SIMD4<Float16>(0.5, 0.5, 0.5, 1)
        texture.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &half, bytesPerRow: 8)
        return texture
    }()

    var isRoll: Bool { false }
    /// The stage drifts, and pictures from the darkroom are replaced as they develop.
    var isStill: Bool { isRoll && !usesDarkroom && hasFadedIn }
    private var hasFadedIn = false

    required init(_ gpu: RenderContext) {
        self.gpu = gpu
        lumen = Lumen(gpu)
    }
    deinit { if usesDarkroom { Darkroom.shared.leave() } }

    /// Finds the pictures for this frame. Stills wait for finished ones; on screen the lights come up once there is something to show.
    private func prepare(_ c: SceneContext, isTall: Bool) -> Bool {
        let small = max(c.size.x, c.size.y) < 900
        let look = c.input.look
        // The pictures that ship with the app have no lid.
        if let camera = look.camera ?? (look.hasLid ? .above(look.scene, hasLid: true, isTall: isTall) : nil) {
            let aspect = c.size.x / c.size.y, shape: (Int, Int) = aspect > 1.2 ? (3, 2) : aspect > 0.83 ? (1, 1) : (2, 3)
            let view = camera.view(aspect: Float(shape.0) / Float(shape.1))
            // About as large as the window or the export, in steps, so that resizing seldom asks for a new one.
            let need = max(c.size.x / Float(shape.0), c.size.y / Float(shape.1)) * (shape == (1, 1) ? 0.45 : 1) * 0.85
            let unit = small ? 200 : [640, 800, 960].first { Float($0) >= need } ?? 1280, side = shape == (1, 1) ? unit * 9 / 4 : unit
            let order = Darkroom.Order(view: view, width: shape.0 * side / 4 * 4, height: shape.1 * side / 4 * 4, samples: small ? 24 : 64, hasLid: look.hasLid)
            if c.isStill {
                if shown != order.name { pictures = try? Darkroom.shared.develop(order, gpu: gpu, isCancelled: c.isCancelled); shown = order.name }
                readyAt = -100
                return pictures != nil
            }
            usesDarkroom = true
            if let latest = Darkroom.shared.show(order, gpu: gpu) {
                if pictures == nil || readyAt == nil { readyAt = c.input.wall }
                pictures = latest
                shown = order.name
            }
            return pictures != nil
        }
        if usesDarkroom { Darkroom.shared.leave(); usesDarkroom = false }
        // The keyboard close-up has no height to spare, so squarer pictures show the whole instrument instead, keys at the bottom.
        let name = isRoll && !isTall ? "keys" : "overhead"
        if shown == name, pictures != nil { return true }
        if c.isStill { pictures = GrandPictures.load(name, small: small, gpu: gpu); shown = name; readyAt = -100; return true }
        gate.lock(); defer { gate.unlock() }
        if let arriving {
            self.arriving = nil
            isLoading = false
            // The window may have changed its shape since, and then the other view is needed.
            if arriving.name == name {
                pictures = arriving.pictures
                shown = name
                readyAt = readyAt ?? c.input.wall
                return true
            }
        }
        if !isLoading {
            isLoading = true
            let gpu = gpu
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                // Whoever leafs through the looks may be past this one before its turn comes.
                guard self != nil else { return }
                let loaded = GrandPictures.load(name, small: small, gpu: gpu)
                guard let self else { return }
                self.gate.lock(); self.arriving = (name, loaded); self.gate.unlock()
            }
        }
        return pictures != nil
    }

    func draw(_ c: SceneContext, into target: MTLTexture) {
        let isTall = c.size.x < c.size.y * (isRoll ? 1.25 : 1)
        guard prepare(c, isTall: isTall), let pictures else {
            c.commands.pass([target], clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)) { _ in }
            return
        }
        if linear?.width != target.width || linear?.height != target.height { linear = gpu.texture(target.width, target.height, usage: .drawn) }
        let linear = linear!
        // Without knowing where the floor is, it stays.
        if pictures.cover == nil { c.frame.backdrop.x = 0; c.frame.transparent = 0 }
        var info = place(c, pictures)
        hasFadedIn = c.input.wall - (readyAt ?? 0) >= 0.7
        info.fade = Float(min(1, max(0, (c.input.wall - (readyAt ?? 0)) / 0.7)))
        var hands = hands(c)
        // Until there are pictures of pressed keys, the keys stay up.
        if pictures.pressed == nil { for k in hands.indices { hands[k].press = 0 } }
        var places = (0..<128).map { pitch -> SIMD4<Float> in
            let note = pitch - 20
            return (1...88).contains(note) ? SIMD4(Keys.x(note), Keys.halfWidth(note), Keys.isBlack(note) ? 1 : 0, 0) : SIMD4(0, 0, -1, 0)
        }
        let look = Double(info.bars.x) * 1.1
        let notes = isRoll ? c.field.window(from: info.bars.w > 0 ? c.time - look : c.time, to: info.bars.w > 0 ? c.time : c.time + look) : 0..<0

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
        func usePlaces(_ encoder: MTLRenderCommandEncoder) { encoder.setVertexBytes(&places, length: 16 * places.count, index: 6) }
        let wireCount = pictures.sheet.wires.count

        lumen.resize(c.size)
        c.frame.lightExtent = lumen.extent
        lumen.solve(c.commands, reach: c.frame.s.0.y, isTinted: false) { encoder in
            bind(encoder, lumen.extent)
            encoder.setRenderPipelineState(gpu.render("Grand", "grandWireLightVertex", "grandWireLight", formats: Lumen.formats))
            encoder.setVertexBuffer(pictures.wires, offset: 0, index: 0)
            encoder.quads(wireCount)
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
            encoder.setFragmentTexture(pictures.bare ?? nothing, index: 7)
            for k in 0..<4 { encoder.setFragmentTexture(pictures.down?[k] ?? nothing, index: 8 + k) }
            encoder.setFragmentTexture(pictures.pressed ?? pictures.near, index: 12)
            encoder.setFragmentTexture(pictures.cover ?? gpu.black, index: 13)
            encoder.setFragmentTexture(c.backdrop, index: 20)
            encoder.setRenderPipelineState(gpu.render("Grand", "fullscreenVertex", "grandBackdrop"))
            encoder.fullscreen()

            encoder.setVertexBuffer(pictures.wires, offset: 0, index: 0)
            var margin: Float = 1.5
            encoder.setVertexBytes(&margin, length: 4, index: 6)
            encoder.setRenderPipelineState(gpu.render("Grand", "grandWireVertex", "grandWireFragment", blend: .add))
            if pictures.bare != nil { encoder.quads(wireCount) }
            if info.play.y > 0 {
                margin = 26 * c.frame.scale
                encoder.setVertexBytes(&margin, length: 4, index: 6)
                encoder.setRenderPipelineState(gpu.render("Grand", "grandWireVertex", "grandGlowFragment", blend: .add))
                encoder.quads(wireCount)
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

    private func place(_ c: SceneContext, _ pictures: GrandPictures) -> Info {
        let p = c.params, sheet = pictures.sheet, picture = SIMD2(Float(sheet.width), Float(sheet.height))
        let isShipped = shown == "keys" || shown == "overhead", isKeys = shown == "keys"
        // Only the overhead picture may have to stand on its keyboard; the darkroom makes tall ones to measure.
        let isTurned = shown == "overhead" && c.size.x < c.size.y * (isRoll ? 1.25 : 1)
        func three(_ v: [Float], _ w: Float = 0) -> SIMD4<Float> { SIMD4(v[0], v[1], v[2], w) }
        var info = Info()
        info.picture = picture
        info.eye = three(sheet.eye); info.right = three(sheet.right, sheet.spread[0]); info.up = three(sheet.up, sheet.spread[1]); info.forward = three(sheet.forward)
        info.isFolded = shown == "overhead" ? 1 : 0

        let wide = isTurned ? SIMD2(picture.y, picture.x) : picture
        var zoom = max(c.size.x / wide.x, c.size.y / wide.y)
        if isShipped {
            // Never cut into the keyboard, or into the piano. Beyond the picture's edge the floor goes on.
            if isKeys { zoom = min(zoom, c.size.x / (wide.x * 0.83)) }
            else if isTurned { zoom = min(zoom, c.size.y / (wide.y * 0.93), c.size.x / (wide.x * 0.76)) }
            else { zoom = min(zoom, c.size.x / (wide.x * 0.93), c.size.y / (wide.y * 0.76)) }
        }
        var middle = wide / 2
        let wall = Float(c.input.wall)
        let sway = SIMD2(sin(wall * 0.043) + 0.5 * sin(wall * 0.071 + 1), sin(wall * 0.057 + 2) + 0.5 * sin(wall * 0.031)) / 1.5
        if isKeys {
            let visible = c.size / zoom, front = 0.5 + 0.5 * (0.405 - Keys.front) / (sheet.spread[1] * 3.4)
            // Wide pictures lose height, so they come in closer to the keys.
            middle.y = wide.y - visible.y / 2 - max(0, (1 - front) * wide.y - 0.055 * visible.y) * smoothstep(wide.y, wide.y * 0.6, visible.y)
        } else if !isShipped {
            // Room to drift in, for scenes that do.
            if !isRoll { zoom *= 1 + 0.035 * p[2]; middle += sway * p[2] * wide.x * 0.0085 }
        } else if !isRoll {
            zoom *= p[0]
            let visible = c.size / zoom, slack = simd_max((wide - visible) / 2, .zero), along = SIMD2<Float>(isTurned ? 0 : 1, isTurned ? -1 : 0)
            middle += along * slack * (p[1] * 2 - 1) + sway * p[2] * simd_min(slack, SIMD2(repeating: wide.x * 0.03))
            middle = simd_clamp(middle, wide / 2 - slack, wide / 2 + slack)
        }
        // The bench runs out of the picture on the player's side, so extra floor goes to the tail's side.
        if shown == "overhead" {
            let visible = c.size / zoom
            if !isTurned, visible.x > wide.x { middle.x = visible.x / 2 }
            if isTurned, visible.y > wide.y { middle.y = wide.y - visible.y / 2 }
        }
        let corner = middle - c.size / zoom / 2
        if isTurned {
            // Screen x runs from bass to treble, which is down the picture; screen y runs from tail to keys, which is towards its left.
            info.origin = SIMD2(1 - corner.y / picture.x, corner.x / picture.y)
            info.dx = SIMD2(0, 1 / zoom / picture.y)
            info.dy = SIMD2(-1 / zoom / picture.x, 0)
            info.toX = SIMD2(0, -picture.x * zoom)
            info.toY = SIMD2(picture.y * zoom, 0)
            info.shift = SIMD2(-corner.x * zoom, (picture.x - corner.y) * zoom)
        } else {
            info.origin = corner / picture
            info.dx = SIMD2(1 / zoom / picture.x, 0)
            info.dy = SIMD2(0, 1 / zoom / picture.y)
            info.toX = SIMD2(picture.x * zoom, 0)
            info.toY = SIMD2(0, picture.y * zoom)
            info.shift = -corner * zoom
        }
        let l = isRoll ? 4 : 3
        info.light = SIMD4(p[l], p[l + 1], p[l + 2], p[l + 3])
        info.play = SIMD4(pictures.bare == nil ? 0 : p[l + 4], p[l + 5], p[l + 6], c.frame.s.0.x)
        info.code = SIMD4(log2(1 + Film.gain * Film.range), Film.gain, Keys.back, Keys.front)
        let isRising = isRoll && (p[0] > 0.5 || c.frame.isLive > 0)
        info.bars = isRoll ? SIMD4(p[1], p[2], p[3], isRising ? 1 : 0) : SIMD4(1, 1, 0, 0)

        // Notes travel on a plane that rises from the back of the keys and turns to face the camera.
        let slope = max(0, min(.pi / 2, atan2(sheet.forward[1], -sheet.forward[2])))
        let run = SIMD2(cos(slope), sin(slope))
        func screen(_ x: Float, _ far: Float) -> SIMD2<Float> { project(SIMD3(x, Keys.back + run.x * far, 0.012 + run.y * far)) }
        func project(_ point: SIMD3<Float>) -> SIMD2<Float> {
            let q = point - SIMD3(sheet.eye[0], sheet.eye[1], sheet.eye[2])
            func dot3(_ v: [Float]) -> Float { q.x * v[0] + q.y * v[1] + q.z * v[2] }
            let z = max(0.02, dot3(sheet.forward)), uv = SIMD2(0.5 + 0.5 * dot3(sheet.right) / z / sheet.spread[0], 0.5 - 0.5 * dot3(sheet.up) / z / sheet.spread[1])
            return info.toX * uv.x + info.toY * uv.y + info.shift
        }
        let ends = [Float(-0.61), 0.61].flatMap { x in [Keys.front, Keys.back].map { project(SIMD3(x, $0, 0)).y } }
        c.keyboard = ends.min()!...ends.max()!
        // They start where they leave the picture, or fade in after two and a half metres.
        var far: Float = 0.05
        while far < 2.5 {
            let isOut = [Float(-0.5), 0, 0.5].allSatisfy { x in
                let q = screen(x, far)
                return q.x < 0 || q.y < 0 || q.x > c.size.x || q.y > c.size.y
            }
            if isOut { break }
            far += 0.02
        }
        info.path = SIMD4(run.x, run.y, far, far >= 2.5 ? 1 : 0)
        return info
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
