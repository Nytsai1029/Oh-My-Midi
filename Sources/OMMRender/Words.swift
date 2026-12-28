import AppKit
import CoreText
import Metal
import OMMCore
import simd

/// Draws titles, chord names and lyrics into the picture itself so exports match the screen.
final class WordPress {
    private struct Slug { var texture: MTLTexture; var width: Float; var height: Float; var pad: Float; var used: Int }
    private struct Info { var rect: SIMD4<Float>; var color: SIMD4<Float>; var opacity: Float; var blur: Float; var pad = SIMD2<Float>() }

    private let gpu: RenderContext
    private var cache: [String: Slug] = [:]
    private var tick = 0
    /// Where each item landed last frame, in 0...1 of the picture.
    private(set) var frames: [WordItem.Kind: CGRect] = [:]

    init(_ gpu: RenderContext) { self.gpu = gpu }

    /// Returns false when there was nothing to draw.
    func draw(_ c: SceneContext, into target: () -> MTLTexture) -> Bool {
        tick += 1
        frames = [:]
        var infos: [(Slug, Info, WordItem.Kind)] = []
        let size = c.size
        let ink = c.frame.ink
        // Type is sized and spaced from the shorter side, so a tall picture keeps the same page layout.
        let unit = min(size.y, size.x * 0.95)
        func row(_ y: Float) -> Float {
            if y < 0.35 { return y * unit }
            if y > 0.65 { return size.y - (1 - y) * unit }
            return 0.35 * unit + (y - 0.35) / 0.3 * (size.y - 0.7 * unit)
        }
        for item in c.input.look.words where item.isOn {
            for line in content(item, c) where !line.text.isEmpty && line.opacity > 0.003 {
                guard let slug = slug(line.text, item, height: unit, limit: size.x * 0.9) else { continue }
                let align = min(1, max(0, (item.x - 0.3) / 0.4))
                let origin = SIMD2(item.x * size.x - slug.pad - (slug.width - slug.pad * 2) * align, row(item.y) - slug.height * 0.5 + line.drift * unit)
                infos.append((slug, Info(rect: SIMD4(origin.x, origin.y, slug.width, slug.height), color: ink, opacity: line.opacity, blur: line.blur), item.kind))
                if line.isCurrent {
                    frames[item.kind] = CGRect(x: Double(origin.x / size.x), y: Double(origin.y / size.y), width: Double(slug.width / size.x), height: Double(slug.height / size.y))
                }
            }
        }
        // Items come in order of importance; a later one steps aside while an earlier one holds its place.
        for i in infos.indices.dropFirst() {
            for j in 0..<i where infos[j].2 != infos[i].2 {
                let a = infos[i].1.rect, b = infos[j].1.rect, pa = infos[i].0.pad, pb = infos[j].0.pad
                let apart = a.x + pa > b.x + b.z - pb || b.x + pb > a.x + a.z - pa || a.y + pa > b.y + b.w - pb || b.y + pb > a.y + a.w - pa
                if !apart { infos[i].1.opacity *= 1 - infos[j].1.opacity }
            }
        }
        if cache.count > 48 { cache = cache.filter { tick - $0.value.used < 240 } }
        guard !infos.isEmpty else { return false }
        c.commands.pass([target()]) { encoder in
            encoder.setRenderPipelineState(gpu.render("Post", "wordVertex", "wordFragment", blend: .over))
            encoder.setFrame(&c.frame)
            func press(_ slug: Slug, _ info: Info) {
                var info = info
                encoder.setVertexBytes(&info, length: MemoryLayout<Info>.stride, index: 0)
                encoder.setFragmentTexture(slug.texture, index: 0)
                encoder.quads(1)
            }
            for (slug, info, _) in infos {
                // Whatever is behind the letters recedes into the ground, so text stays readable over notes.
                var veil = info
                veil.color = c.frame.ground
                veil.blur = 0.9
                for _ in 0..<2 { press(slug, veil) }
            }
            for (slug, info, _) in infos { press(slug, info) }
        }
        return true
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
            let flats = c.field.key.usesFlats
            var lines: [Line] = []
            if recent.count == 2 {
                let out = ease(recent[1].start, recent[1].start + 0.22)
                lines.append(Line(text: recent[0].name(flats: flats), opacity: 1 - out, blur: out, drift: -out * 0.01, isCurrent: false))
            }
            if let chord = recent.last {
                let enter = ease(chord.start, chord.start + 0.3)
                let leave = ease(chord.end, chord.end + 0.8)
                lines.append(Line(text: chord.name(flats: flats), opacity: enter * (1 - leave), blur: 1 - enter, drift: (1 - enter) * 0.01))
            }
            return lines
        case .lyric:
            guard let lyric = c.input.lyric else { return [] }
            let enter = ease(lyric.start, lyric.start + 0.3), leave = ease(lyric.end - 0.3, lyric.end)
            return [Line(text: lyric.text, opacity: enter * (1 - leave), blur: (1 - enter) + leave)]
        case .bar:
            guard c.field.duration > 0 else { return [] }
            return [Line(text: "\(max(0, Int(c.frame.bar)) + 1)", opacity: 0.8)]
        case .counter:
            guard let tally = c.field.tally(at: time) else { return [] }
            return [Line(text: "\(tally.struck.formatted()) / \(tally.total.formatted())   \(tr("%@ per second", tally.perSecond.formatted()))   \(tr("%@ sounding", tally.sounding.formatted()))", opacity: 0.92)]
        }
    }

    private func slug(_ text: String, _ item: WordItem, height: Float, limit: Float) -> Slug? {
        var points = CGFloat(item.size * height * 1.3)
        let key = "\(text)|\(item.face)|\(item.weight)|\(points)|\(limit)"
        if var hit = cache[key] {
            hit.used = tick
            cache[key] = hit
            return hit
        }
        var ascent: CGFloat = 0, descent: CGFloat = 0
        func typeset() -> (CTLine, CGFloat) {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                .font: Self.font(item.face, size: points, weight: CGFloat(item.weight)), .foregroundColor: NSColor.white,
                .kern: item.face == .wide ? -points * 0.01 : 0,
            ]))
            return (line, CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        }
        var (line, textWidth) = typeset()
        if textWidth > CGFloat(limit) {
            points *= CGFloat(limit) / textWidth
            (line, textWidth) = typeset()
        }
        // Generous padding leaves room for the blur to spread.
        let pad = ceil(points * 0.35)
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
        let slug = Slug(texture: texture, width: Float(w), height: Float(h), pad: Float(pad), used: tick)
        cache[key] = slug
        return slug
    }

    static func font(_ face: WordItem.Face, size: CGFloat, weight: CGFloat) -> NSFont {
        let w = NSFont.Weight(-0.6 + weight * 1.2)
        switch face {
        case .sans: return .systemFont(ofSize: size, weight: w)
        case .wide: return .systemFont(ofSize: size, weight: w, width: .expanded)
        case .condensed: return .systemFont(ofSize: size, weight: w, width: .condensed)
        case .serif, .rounded:
            let base = NSFont.systemFont(ofSize: size, weight: w)
            guard let descriptor = base.fontDescriptor.withDesign(face == .serif ? .serif : .rounded) else { return base }
            return NSFont(descriptor: descriptor, size: size) ?? base
        }
    }
}
