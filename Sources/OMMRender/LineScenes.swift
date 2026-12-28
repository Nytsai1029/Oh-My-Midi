import Metal
import OMMCore
import simd

final class LineScene: LitScene {
    private struct Link { var a: SIMD4<Float>, b: SIMD4<Float>, color: SIMD4<Float> }
    private var links: [Link] = []
    private var buffer: MTLBuffer?
    private var beads = 0..<0

    override func prepare(_ c: SceneContext) {
        let span = Double(c.params[0]), playhead = Double(c.params[1])
        let from = c.time - span * playhead - 0.5, to = c.time + span * (1 - playhead) + 0.5
        beads = c.field.window(from: from, to: to)
        links = []
        let all = c.field.notes
        func vector(_ n: GPUNote) -> SIMD4<Float> { SIMD4(n.start, n.end, n.pitch, n.velocity) }
        // Reach back past the window so that a line entering from the left is already drawn.
        for index in max(0, beads.lowerBound - 200)..<beads.upperBound {
            let note = all[index]
            guard note.color.w > 0, note.flags & 1 == 0 else { continue }
            guard note.flags & 2 == 0 || c.input.look.mapping != .lead else { continue }
            let color = SIMD4(note.color.x, note.color.y, note.color.z, 0)
            if note.next >= 0 {
                let next = all[Int(note.next)]
                if Double(next.start) > from, next.start - note.start < 6 {
                    links.append(Link(a: vector(note), b: vector(next), color: color))
                    continue
                }
            }
            var end = vector(note)
            end.x = min(note.end, Float(c.frame.isLive > 0 ? c.time : to))
            if Double(end.x) > from { links.append(Link(a: vector(note), b: end, color: color)) }
        }
        for (a, b) in c.field.melody(from: from, to: to) {
            links.append(Link(a: vector(a), b: vector(b), color: SIMD4(a.color.x, a.color.y, a.color.z, 1)))
        }
        guard !links.isEmpty else { return }
        buffer = links.withUnsafeBytes { gpu.device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
    }

    private func strips(_ encoder: MTLRenderCommandEncoder, lead: Bool) {
        guard !links.isEmpty, let buffer else { return }
        var lead = Int32(lead ? 1 : 0)
        encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        encoder.setVertexBytes(&lead, length: 4, index: 4)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 82, instanceCount: links.count)
    }

    override func drawLight(_ encoder: MTLRenderCommandEncoder, _ c: SceneContext) {
        encoder.setRenderPipelineState(gpu.render("Line", "lineVertex", "lineLight", formats: Lumen.formats))
        strips(encoder, lead: true)
        drawDotLight(encoder, "Line", "lineDotVertex")
    }

    override func drawColor(_ encoder: MTLRenderCommandEncoder, _ c: SceneContext) {
        encoder.setRenderPipelineState(gpu.render("Line", "fullscreenVertex", "lineBackdrop"))
        encoder.fullscreen()
        encoder.setRenderPipelineState(gpu.render("Line", "lineVertex", "lineFragment", blend: .over))
        strips(encoder, lead: false)
        encoder.setRenderPipelineState(gpu.render("Line", "lineBeadVertex", "lineBeadFragment", blend: .over))
        encoder.setVertexBuffer(c.field.buffer, offset: 0, index: 0)
        encoder.quads(beads.count, base: beads.lowerBound)
        encoder.setRenderPipelineState(gpu.render("Line", "lineVertex", "lineFragment", blend: .over))
        strips(encoder, lead: true)
        drawDot(encoder, "Line", "lineDotVertex")
    }
}

final class StringsScene: LitScene {
    private static let ghosts = 9
    private func count(_ c: SceneContext) -> Int { Int(c.frame.highPitch - c.frame.lowPitch) + 1 }

    override func drawLight(_ encoder: MTLRenderCommandEncoder, _ c: SceneContext) {
        encoder.setRenderPipelineState(gpu.render("Strings", "stringLightVertex", "stringLight", formats: Lumen.formats))
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 146, instanceCount: count(c))
        drawDotLight(encoder, "Strings", "stringDotVertex")
    }

    override func drawColor(_ encoder: MTLRenderCommandEncoder, _ c: SceneContext) {
        encoder.setRenderPipelineState(gpu.render("Strings", "fullscreenVertex", "stringBackdrop"))
        encoder.fullscreen()
        encoder.setRenderPipelineState(gpu.render("Strings", "stringVertex", "stringFragment", blend: .over))
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 146, instanceCount: count(c) * Self.ghosts)
        encoder.setRenderPipelineState(gpu.render("Strings", "stringPinVertex", "stringPinFragment", blend: .over))
        encoder.quads(count(c) * 2)
        drawDot(encoder, "Strings", "stringDotVertex")
    }
}

final class RecordScene: LitScene {
    private var notes = 0..<0

    override func prepare(_ c: SceneContext) {
        let turn = Double(c.params[0])
        notes = c.field.window(from: c.time - turn * 0.56, to: c.time + turn * 0.46)
    }

    private func arcs(_ encoder: MTLRenderCommandEncoder, lead: Bool) {
        guard !notes.isEmpty else { return }
        var lead = Int32(lead ? 1 : 0)
        encoder.setVertexBytes(&lead, length: 4, index: 4)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 66, instanceCount: notes.count, baseInstance: notes.lowerBound)
    }

    override func drawLight(_ encoder: MTLRenderCommandEncoder, _ c: SceneContext) {
        encoder.setRenderPipelineState(gpu.render("Record", "recordArcVertex", "recordArcLight", formats: Lumen.formats))
        encoder.setVertexBuffer(c.field.buffer, offset: 0, index: 0)
        arcs(encoder, lead: false)
        arcs(encoder, lead: true)
        drawDotLight(encoder, "Record", "recordDotVertex")
    }

    override func drawColor(_ encoder: MTLRenderCommandEncoder, _ c: SceneContext) {
        encoder.setRenderPipelineState(gpu.render("Record", "fullscreenVertex", "recordBackdrop"))
        encoder.fullscreen()
        encoder.setRenderPipelineState(gpu.render("Record", "recordArcVertex", "recordArcFragment", blend: .over))
        encoder.setVertexBuffer(c.field.buffer, offset: 0, index: 0)
        arcs(encoder, lead: false)
        arcs(encoder, lead: true)
        drawDot(encoder, "Record", "recordDotVertex")
    }
}
