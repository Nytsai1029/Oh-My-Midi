import AppKit
import CoreText
import ImageIO
import Metal
import OMMCore
import OMMGrand
import simd

/// The part of a picture that text is laid out on. It ends where a keyboard begins, because letters cannot be read over black and white keys.
struct Page {
    var size: SIMD2<Float>
    /// Room taken by a keyboard at the left or at the bottom, in pixels.
    var left: Float = 0, bottom: Float = 0

    /// Type is sized and spaced from the shorter side, so a tall picture keeps the same page layout.
    var unit: Float { min(size.y, size.x * 0.95) }

    /// Pixels for a place in 0...1. Near an edge it keeps its distance to that edge.
    func column(_ x: Float) -> Float { Self.place(x, left, size.x, size.x) }
    func row(_ y: Float) -> Float { Self.place(y, 0, size.y - bottom, unit) }
    func row(at pixel: Float) -> Float { Self.find(pixel, 0, size.y - bottom, unit) }

    /// Kept clear around the page when a text would be cut off.
    var rim: Float { 0.02 * unit }
    /// Where a text of some width begins. On the left that is its place, on the right it ends there, and it always stays on the page.
    func edge(_ x: Float, width: Float) -> Float {
        max(left + rim, min(size.x - rim - width, column(x) - width * min(1, max(0, (x - 0.3) / 0.4))))
    }
    /// The place that lets a text begin at a pixel. For wide texts there can be several, and the nearest is taken.
    func column(edge pixel: Float, width: Float, near x: Float) -> Float {
        func miss(_ t: Float) -> Float { abs(edge(t, width: width) - pixel) + abs(t - x) }
        func best(_ low: Float, _ step: Float, _ count: Int) -> Float { (0...count).map { min(0.98, max(0.02, low + Float($0) * step)) }.min { miss($0) < miss($1) }! }
        let rough = best(0.02, 0.002, 480)
        return best(rough - 0.002, 0.00002, 200)
    }

    private static func place(_ t: Float, _ low: Float, _ high: Float, _ unit: Float) -> Float {
        let first = low + 0.35 * unit, foot = foot(first, high, unit), last = high - 0.35 * foot
        if t < 0.35 { return low + t * unit }
        if t > 0.65 { return high - (1 - t) * foot }
        return first + (t - 0.35) / 0.3 * (last - first)
    }
    private static func find(_ pixel: Float, _ low: Float, _ high: Float, _ unit: Float) -> Float {
        let first = low + 0.35 * unit, foot = foot(first, high, unit), last = high - 0.35 * foot
        if pixel < first { return (pixel - low) / unit }
        if pixel > last { return 1 - (high - pixel) / foot }
        return 0.35 + (pixel - first) / (last - first) * 0.3
    }
    /// The unit for the lower third, which gives way when a large keyboard leaves little room.
    private static func foot(_ first: Float, _ high: Float, _ unit: Float) -> Float { min(unit, (high - first) / 0.36) }
}

/// Draws titles, chord names, lyrics and pedals into the picture itself so exports match the screen.
final class WordPress {
    private struct Slug { var texture: MTLTexture; var width: Float; var height: Float; var pad: Float; var used: Int, reach: Float
        /// Distance from the top of the texture to the middle of a capital, and to the top and bottom of the letters themselves.
        var middle: Float, top: Float, bottom: Float
    }
    private struct Info { var rect: SIMD4<Float>; var color: SIMD4<Float>; var opacity: Float; var blur: Float
        /// How many times a full blur halves the text, so that it spreads by a share of the letters' own size.
        var reach: Float; var pad: Float = 0
    }

    /// Mirrors PedalInfo in Post.metal.
    private struct Feet { var rect: SIMD4<Float>; var color: SIMD4<Float>; var depths: SIMD4<Float>; var opacity: Float; var isSymbol: Float; var isVeil: Float = 0; var pad: Float = 0 }

    private let gpu: RenderContext
    private var photo: MTLTexture?
    /// Whether something is missing from the last picture that will be there soon.
    private(set) var isWaiting = false
    /// Filled in the background, which takes about a tenth of a second.
    private var arriving: Arrival?
    private final class Arrival: @unchecked Sendable {
        private let lock = NSLock()
        private var held: MTLTexture?
        var texture: MTLTexture? { get { lock.lock(); defer { lock.unlock() }; return held } set { lock.lock(); held = newValue; lock.unlock() } }
    }
    private var cache: [String: Slug] = [:]
    private var tick = 0
    /// Where each item landed last frame, in 0...1 of the picture.
    private(set) var frames: [WordItem.Kind: CGRect] = [:]
    /// In pixels: where it begins, how wide it is, and the middle of its capitals.
    private(set) var spots: [WordItem.Kind: (edge: Float, width: Float, middle: Float)] = [:]
    private(set) var page = Page(size: SIMD2(1, 1))

    init(_ gpu: RenderContext) { self.gpu = gpu }

    /// Returns false when there was nothing to draw.
    /// `letters` gets the text. `veil` gets how far the picture behind it should recede, which has to happen before the film stage.
    func draw(_ c: SceneContext, into targets: () -> (letters: MTLTexture, veil: MTLTexture)) -> Bool {
        tick += 1
        isWaiting = false
        frames = [:]
        spots = [:]
        var infos: [(Slug, Info, WordItem.Kind)] = []
        let size = c.size
        let ink = c.frame.ink
        page = c.page
        let unit = page.unit
        var feet: Feet?
        for item in c.input.look.words where item.isOn {
            let color = item.color.map { $0 == "accent" ? c.frame.accent : SIMD4(LinearColor(hex: $0).rgb, 1) } ?? ink
            if item.kind == .pedals {
                guard item.isSymbol || fetchPhoto(waits: c.isStill) else { isWaiting = true; continue }
                let height = min(item.size * unit, (size.x * 0.9 - page.left) / Self.pedalShape), width = height * Self.pedalShape, edge = page.edge(item.x, width: width)
                let middle = max(page.rim + height / 2, min(size.y - page.bottom - page.rim - height / 2, page.row(item.y)))
                feet = Feet(rect: SIMD4(edge, middle - height / 2, width, height), color: color, depths: SIMD4(c.field.feet(at: c.time), 0), opacity: item.opacity, isSymbol: item.isSymbol ? 1 : 0)
                spots[.pedals] = (edge, width, middle)
                frames[.pedals] = CGRect(x: Double(edge / size.x), y: Double((middle - height / 2) / size.y), width: Double(width / size.x), height: Double(height / size.y))
            }
            for line in content(item, c) where !line.text.isEmpty && line.opacity > 0.003 {
                guard let slug = slug(line.text, item, height: unit, limit: size.x * 0.9 - page.left) else { continue }
                // Large letters near the top or the bottom move in as far as it takes to show them whole.
                let highest = slug.middle - slug.top + page.rim, lowest = size.y - page.bottom - page.rim - (slug.bottom - slug.middle)
                let width = slug.width - slug.pad * 2, edge = page.edge(item.x, width: width), middle = max(highest, min(lowest, page.row(item.y)))
                let origin = SIMD2(edge - slug.pad, middle - slug.middle + line.drift * unit)
                infos.append((slug, Info(rect: SIMD4(origin.x, origin.y, slug.width, slug.height), color: color, opacity: line.opacity * item.opacity, blur: line.blur, reach: slug.reach), item.kind))
                if line.isCurrent {
                    spots[item.kind] = (edge, width, middle)
                    frames[item.kind] = CGRect(x: Double(origin.x / size.x), y: Double(origin.y / size.y), width: Double(slug.width / size.x), height: Double(slug.height / size.y))
                }
            }
        }
        // Items come in order of importance; a later one steps aside while an earlier one holds its place.
        for i in infos.indices.dropFirst() {
            for j in 0..<i where infos[j].2 != infos[i].2 {
                let a = infos[i].1.rect, b = infos[j].1.rect, pa = infos[i].0.pad, pb = infos[j].0.pad
                let apart = a.x + pa > b.x + b.z - pb || b.x + pb > a.x + a.z - pa || a.y + infos[i].0.top > b.y + infos[j].0.bottom || b.y + infos[j].0.top > a.y + infos[i].0.bottom
                if !apart { infos[i].1.opacity *= 1 - infos[j].1.opacity }
            }
        }
        for (slug, info, _) in infos {
            guard let b = feet?.rect else { break }
            let a = info.rect
            let apart = a.x + slug.pad > b.x + b.z || b.x > a.x + a.z - slug.pad || a.y + slug.top > b.y + b.w || b.y > a.y + slug.bottom
            if !apart { feet!.opacity *= 1 - info.opacity }
        }
        if cache.count > 48 { cache = cache.filter { tick - $0.value.used < 240 } }
        guard !infos.isEmpty || feet != nil else { return false }
        let targets = targets()
        func press(_ encoder: MTLRenderCommandEncoder, _ slug: Slug, _ info: Info) {
            var info = info
            encoder.setVertexBytes(&info, length: MemoryLayout<Info>.stride, index: 0)
            encoder.setFragmentTexture(slug.texture, index: 0)
            encoder.quads(1)
        }
        c.commands.pass([targets.veil]) { encoder in
            encoder.setRenderPipelineState(gpu.render("Post", "wordVertex", "wordFragment", blend: .over, formats: [targets.veil.pixelFormat]))
            encoder.setFrame(&c.frame)
            for (slug, info, _) in infos {
                var veil = info
                veil.color = SIMD4(repeating: 1)
                veil.blur = 0.9
                for _ in 0..<2 { press(encoder, slug, veil) }
            }
            // A photograph covers what is behind it.
            if var veil = feet, veil.isSymbol > 0 { veil.isVeil = 1; tread(encoder, veil, targets.veil.pixelFormat) }
        }
        c.commands.pass([targets.letters]) { encoder in
            encoder.setRenderPipelineState(gpu.render("Post", "wordVertex", "wordFragment", blend: .over))
            encoder.setFrame(&c.frame)
            for (slug, info, _) in infos { press(encoder, slug, info) }
            if let feet { tread(encoder, feet, nil) }
        }
        return true
    }

    // MARK: Pedals

    private static let pedalShape: Float = 960.0 / 528

    /// Whether the photographs are there. On screen the pedals appear a few frames later rather than hold up the picture.
    private func fetchPhoto(waits: Bool) -> Bool {
        if photo != nil { return true }
        if waits { photo = Self.photograph(gpu); return photo != nil }
        guard let arriving else {
            let new = Arrival(), gpu = gpu
            arriving = new
            DispatchQueue.global(qos: .userInitiated).async { new.texture = Self.photograph(gpu) }
            return false
        }
        photo = arriving.texture
        return photo != nil
    }
    /// The photographed pedals, one slice for each depth, in linear light with their edges already weighted.
    private static func photograph(_ gpu: RenderContext) -> MTLTexture? {
        let file = GrandPictures.assets.appending(path: "pedals.heic"), steps = Pedals.steps
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let width = image.width, height = image.height / steps
        guard let context = CGContext(data: nil, width: width, height: height * steps, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.displayP3)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height * steps))
        defer { withExtendedLifetime(context) {} }
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        // The file weights encoded colours by their coverage. The GPU blends light, so the few pixels along the edges are weighted anew.
        func light(_ x: Float) -> Float { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        func encoded(_ x: Float) -> Float { x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055 }
        for k in 0..<(width * height * steps) where bytes[k * 4 + 3] > 0 && bytes[k * 4 + 3] < 255 {
            let cover = Float(bytes[k * 4 + 3])
            for i in 0..<3 { bytes[k * 4 + i] = UInt8(encoded(light(min(1, Float(bytes[k * 4 + i]) / cover)) * cover / 255) * 255 + 0.5) }
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb, width: width, height: height, mipmapped: true)
        descriptor.textureType = .type2DArray
        descriptor.arrayLength = steps
        descriptor.usage = .shaderRead
        guard let texture = gpu.device.makeTexture(descriptor: descriptor), let commands = gpu.queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder() else { return nil }
        for step in 0..<steps {
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, slice: step, withBytes: bytes + step * width * height * 4, bytesPerRow: width * 4, bytesPerImage: width * height * 4)
        }
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
        commands.commit()
        return texture
    }

    private func tread(_ encoder: MTLRenderCommandEncoder, _ feet: Feet, _ format: MTLPixelFormat?) {
        guard feet.opacity > 0.003 else { return }
        var feet = feet
        encoder.setRenderPipelineState(format.map { gpu.render("Post", "pedalVertex", "pedalFragment", blend: .over, formats: [$0]) } ?? gpu.render("Post", "pedalVertex", "pedalFragment", blend: .over))
        encoder.setVertexBytes(&feet, length: MemoryLayout<Feet>.stride, index: 0)
        encoder.setFragmentBytes(&feet, length: MemoryLayout<Feet>.stride, index: 0)
        encoder.setFragmentTexture(photo, index: 0)
        encoder.quads(1)
    }

    private struct Line { var text: String; var opacity: Float; var blur: Float = 0; var drift: Float = 0; var isCurrent = true }

    private func content(_ item: WordItem, _ c: SceneContext) -> [Line] {
        let time = c.time
        func ease(_ a: Double, _ b: Double) -> Float {
            let t = min(1, max(0, (time - a) / (b - a)))
            return Float(t * t * (3 - 2 * t))
        }
        switch item.kind {
        case .title, .composer, .custom:
            let text = item.kind == .title ? c.input.title : item.kind == .composer ? c.input.composer : ""
            let shown = item.text.isEmpty ? text : item.text
            let delay = item.kind == .title ? 0.2 : 0.55
            let isLive = c.field.duration == 0
            let enter = isLive || c.input.titleIsSettled ? 1 : ease(delay - 0.8, delay + 0.4)
            let leave = item.introOnly && !isLive ? ease(8, 9.4) : 0
            return [Line(text: shown, opacity: enter * (1 - leave), blur: (1 - enter) + leave, drift: (1 - enter) * 0.012 - leave * 0.012)]
        case .chord:
            let recent = c.field.chords(before: time, count: 2)
            let key = c.field.key
            var lines: [Line] = []
            if recent.count == 2 {
                let out = ease(recent[1].start, recent[1].start + 0.22)
                lines.append(Line(text: recent[0].name(in: key), opacity: 1 - out, blur: out, drift: -out * 0.01, isCurrent: false))
            }
            if let chord = recent.last {
                let enter = ease(chord.start, chord.start + 0.3)
                let leave = ease(chord.end, chord.end + 0.8)
                lines.append(Line(text: chord.name(in: key), opacity: enter * (1 - leave), blur: 1 - enter, drift: (1 - enter) * 0.01))
            }
            return lines
        case .lyric:
            guard let lyric = c.input.lyric else { return [] }
            let enter = ease(lyric.start, lyric.start + 0.3), leave = ease(lyric.end - 0.3, lyric.end)
            return [Line(text: lyric.text, opacity: enter * (1 - leave), blur: (1 - enter) + leave)]
        case .bar:
            guard c.field.duration > 0 else { return [] }
            return [Line(text: "\(max(0, Int(c.frame.bar)) + 1)", opacity: 0.8)]
        case .pedals: return []
        case .counter:
            guard let tally = c.field.tally(at: time) else { return [] }
            return [Line(text: "\(tally.struck.formatted()) / \(tally.total.formatted())   \(tr("%@ per second", tally.perSecond.formatted()))   \(tr("%@ sounding", tally.sounding.formatted()))", opacity: 0.92)]
        }
    }

    private func slug(_ text: String, _ item: WordItem, height: Float, limit: Float) -> Slug? {
        var points = CGFloat(item.size * height * 1.3)
        let text = item.isUppercase ? text.uppercased() : text
        let key = "\(text)|\(item.family ?? item.face.rawValue)|\(item.weight)|\(item.isItalic)|\(item.spacing)|\(points)|\(limit)"
        if var hit = cache[key] {
            hit.used = tick
            cache[key] = hit
            return hit
        }
        var ascent: CGFloat = 0, descent: CGFloat = 0
        func typeset() -> (CTLine, CGFloat) {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                .font: font(item, size: points), .foregroundColor: NSColor.white,
                .kern: points * (CGFloat(item.spacing) - (item.family == nil && item.face == .wide ? 0.01 : 0)),
            ]))
            return (line, CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        }
        var (line, textWidth) = typeset()
        if textWidth > CGFloat(limit) {
            points *= CGFloat(limit) / textWidth
            (line, textWidth) = typeset()
        }
        // Generous padding leaves room for the blur to spread, and for script faces that swing far out of their line.
        let shape = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let reach = shape.isNull || shape.isInfinite ? 0 : max(-shape.minX, shape.maxX - textWidth, shape.maxY - ascent, -shape.minY - descent, 0)
        let pad = ceil(max(points * 0.5, reach + points * 0.1))
        let w = Int(ceil(textWidth + pad * 2)), h = Int(ceil(ascent + descent + pad * 2))
        guard w > 0, h > 0, w < 16_000, h < 8_000,
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.textPosition = CGPoint(x: pad, y: pad + descent)
        CTLineDraw(line, context)

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: w, height: h, mipmapped: true)
        descriptor.usage = .shaderRead
        guard let texture = gpu.device.makeTexture(descriptor: descriptor), let data = context.data else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: w)
        if let commands = gpu.queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
            commands.commit()
        }
        let slug = Slug(texture: texture, width: Float(w), height: Float(h), pad: Float(pad), used: tick, reach: max(0, log2(Float(points) * 0.22)),
                        middle: Float(pad + ascent - CTFontGetCapHeight(font(item, size: points)) / 2), top: Float(pad + ascent - shape.maxY), bottom: Float(pad + ascent - shape.minY))
        cache[key] = slug
        return slug
    }

    /// The closest member of the chosen family, or one of the system's faces.
    private func font(_ item: WordItem, size: CGFloat) -> CTFont {
        let goal = -0.6 + CGFloat(item.weight) * 1.2
        if let family = item.family, let member = member(of: family, weight: goal, isItalic: item.isItalic) {
            // A family without italics is slanted instead.
            var slant = CGAffineTransform(a: 1, b: 0, c: item.isItalic && !member.isItalic ? 0.21 : 0, d: 1, tx: 0, ty: 0)
            return CTFontCreateWithFontDescriptor(member.descriptor, size, &slant)
        }
        let weight = NSFont.Weight(goal)
        let base: NSFont = switch item.face {
        case .sans, .serif, .rounded: .systemFont(ofSize: size, weight: weight)
        case .wide: .systemFont(ofSize: size, weight: weight, width: .expanded)
        case .condensed: .systemFont(ofSize: size, weight: weight, width: .condensed)
        }
        var descriptor = base.fontDescriptor
        if item.face == .serif || item.face == .rounded { descriptor = descriptor.withDesign(item.face == .serif ? .serif : .rounded) ?? descriptor }
        if item.isItalic { descriptor = descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(.italic)) }
        return NSFont(descriptor: descriptor, size: size) ?? base
    }

    private struct Member { var descriptor: CTFontDescriptor, weight: CGFloat, width: CGFloat, isItalic: Bool }
    private var families: [String: [Member]] = [:]

    /// Looked up with Core Text, since exports and thumbnails draw away from the main thread.
    private func member(of family: String, weight: CGFloat, isItalic: Bool) -> Member? {
        if families[family] == nil {
            let query = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary)
            let found = CTFontDescriptorCreateMatchingFontDescriptors(query, NSSet(object: kCTFontFamilyNameAttribute) as CFSet) as? [CTFontDescriptor] ?? []
            families[family] = found.map { descriptor in
                let traits = CTFontDescriptorCopyAttribute(descriptor, kCTFontTraitsAttribute) as? [CFString: Any] ?? [:]
                func number(_ key: CFString) -> CGFloat { CGFloat((traits[key] as? NSNumber)?.doubleValue ?? 0) }
                let symbols = CTFontSymbolicTraits(rawValue: (traits[kCTFontSymbolicTrait] as? NSNumber)?.uint32Value ?? 0)
                return Member(descriptor: descriptor, weight: number(kCTFontWeightTrait), width: number(kCTFontWidthTrait), isItalic: symbols.contains(.traitItalic))
            }
        }
        // Condensed and wide members stay out of it unless the family has no others.
        func distance(_ m: Member) -> CGFloat { abs(m.weight - weight) + abs(m.width) * 4 + (m.isItalic == isItalic ? 0 : 2) }
        return families[family]!.min { distance($0) < distance($1) }
    }
}
