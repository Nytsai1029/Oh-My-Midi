import Metal
import OMMCore

/// The classic look for dense files. Nothing here is lit, so it stays fast with a hundred thousand notes in view.
final class ZenithScene: SceneRenderer {
    private let gpu: RenderContext
    init(_ gpu: RenderContext) { self.gpu = gpu }

    func draw(_ c: SceneContext, into target: MTLTexture) {
        let seconds = Double(c.params[0]), isLive = c.frame.isLive > 0
        let from = isLive ? c.time - seconds : c.time, to = isLive ? c.time : c.time + seconds * 1.02
        let notes = c.field.window(from: from, to: to), beats = c.field.beats(from: from, to: to)
        c.commands.pass([target]) { encoder in
            encoder.setFrame(&c.frame)
            encoder.setKeys(c.keys)
            var extent = c.size
            encoder.setVertexBytes(&extent, length: 8, index: 2)
            encoder.setVertexBuffer(c.spot, offset: 0, index: 9)
            encoder.setFragmentTexture(c.backdrop, index: 20)
            encoder.setRenderPipelineState(gpu.render("Zenith", "fullscreenVertex", "zenithBackdrop"))
            encoder.fullscreen()
            if !beats.isEmpty, c.params[7] > 0 {
                encoder.setRenderPipelineState(gpu.render("Zenith", "zenithBarVertex", "zenithBarFragment", blend: .over))
                encoder.setVertexBytes(beats, length: beats.count * MemoryLayout<GPUBeat>.stride, index: 0)
                encoder.quads(beats.count)
            }
            // Notes for black keys lie over those for white ones.
            encoder.setRenderPipelineState(gpu.render("Zenith", "zenithNoteVertex", "zenithNoteFragment"))
            encoder.setVertexBuffer(c.field.buffer, offset: 0, index: 0)
            for black in 0..<2 {
                var black = Int32(black)
                encoder.setVertexBytes(&black, length: 4, index: 5)
                encoder.quads(notes.count, base: notes.lowerBound)
            }
            encoder.setRenderPipelineState(gpu.render("Zenith", "zenithDotVertex", "dotFragment", blend: .over))
            encoder.quads(1)
        }
    }
}
