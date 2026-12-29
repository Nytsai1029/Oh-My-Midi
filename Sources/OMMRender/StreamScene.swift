import Metal
import OMMCore

final class StreamScene: SceneRenderer {
    private let gpu: RenderContext
    /// How far back each track lies, from 0 for the melody's to 1, and the state of the notes that this was worked out for.
    private var planes = [Float](repeating: 0, count: 256), sorted: (field: ObjectIdentifier, revision: Int)?
    init(_ gpu: RenderContext) { self.gpu = gpu }

    private func sort(_ field: NoteField) {
        guard sorted?.field != ObjectIdentifier(field) || sorted?.revision != field.revision else { return }
        sorted = (ObjectIdentifier(field), field.revision)
        planes = [Float](repeating: 0, count: 256)
        guard let field = field as? SongField else { return }
        let slots = field.slots, last = Float(max(1, min(slots.count - 1, 5)))
        for (track, slot) in slots where track < 256 { planes[track] = min(1, Float(slot) / last) }
    }

    func draw(_ c: SceneContext, into target: MTLTexture) {
        sort(c.field)
        let isLive = c.frame.isLive > 0, head = Double(isLive ? max(c.params[1], 0.8) : c.params[1])
        let span = Double(c.params[0]) * Double(min(1, c.size.x / c.size.y)) / (1 - 0.30 * Double(c.params[6]))
        let from = c.time - span * head, to = c.time + (isLive ? 0 : span * (1 - head))
        let notes = c.field.window(from: from, to: to)
        // Rings are large. In a dense file the latest few hundred are all that can be told apart.
        let struck = c.field.window(from: c.time - 1, to: c.time), rings = struck.suffix(400)
        var guides = c.params[8] > 0 ? c.field.beats(from: from, to: to) : []
        if c.params[7] > 0 { guides.append(GPUBeat(time: 0, bar: 2)) }
        c.commands.pass([target]) { encoder in
            encoder.setFrame(&c.frame)
            var extent = c.size
            encoder.setVertexBytes(&extent, length: 8, index: 2)
            encoder.setVertexBytes(planes, length: planes.count * 4, index: 6)
            encoder.setVertexBuffer(c.spot, offset: 0, index: 9)
            encoder.setFragmentTexture(c.backdrop, index: 20)
            encoder.setRenderPipelineState(gpu.render("Stream", "fullscreenVertex", "streamBackdrop"))
            encoder.fullscreen()
            if !guides.isEmpty {
                encoder.setRenderPipelineState(gpu.render("Stream", "streamGuideVertex", "streamGuideFragment", blend: .over))
                encoder.setVertexBytes(guides, length: guides.count * MemoryLayout<GPUBeat>.stride, index: 0)
                encoder.quads(guides.count)
            }
            encoder.setVertexBuffer(c.field.buffer, offset: 0, index: 0)
            // Sounding notes lie over waiting ones, and the melody's track over the rest, unless there are too many notes to tell.
            encoder.setRenderPipelineState(gpu.render("Stream", "streamLineVertex", "streamLineFragment", blend: .over))
            for lit in Int32(0)...1 {
                for layer in notes.count < 20_000 ? Int32(0)...1 : 2...2 {
                    var wants = SIMD2(lit, layer)
                    encoder.setVertexBytes(&wants, length: 8, index: 5)
                    encoder.quads(notes.count, base: notes.lowerBound)
                }
            }
            if c.params[11] < 2.5 {
                encoder.setRenderPipelineState(gpu.render("Stream", "streamRippleVertex", "streamRippleFragment", blend: .over))
                encoder.quads(rings.count, base: rings.startIndex)
            }
            if c.params[9] < 2.5 {
                encoder.setRenderPipelineState(gpu.render("Stream", "streamMarkerVertex", "streamMarkerFragment", blend: .over))
                encoder.quads(struck.count, base: struck.lowerBound)
            }
            encoder.setRenderPipelineState(gpu.render("Stream", "streamDotVertex", "dotFragment", blend: .over))
            encoder.quads(1)
        }
    }
}
