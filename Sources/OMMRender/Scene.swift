import Foundation
import Metal
import OMMCore
import simd

/// What the caller knows about one frame.
public struct FrameInput {
    public var field: NoteField
    public var look: Look
    public var time: Double
    public var dt: Double
    /// Monotonic clock that keeps running while the music is paused.
    public var wall: Double
    public var isPlaying = true
    public var scale: Float = 2
    /// Brightest displayable value relative to SDR white.
    public var headroom: Float = 1
    public var transparent = false
    /// Points kept clear at the top for a window title, and how strongly.
    public var titleBar: Float = 0
    public var titleShade: Float = 0
    /// Changes when the music itself changes. The new picture then opens out of the dot, as a new look does.
    public var chapter = 0
    public var title = ""
    public var composer = ""
    /// Skips the title's entrance, for a view that is already open when the music starts.
    public var titleIsSettled = false
    public var lyric: (text: String, start: Double, end: Double)?
    /// The ink of the window, for a picture of what it shows. Ink that is run up afresh takes other shapes.
    public var ink: MTLTexture?

    public init(field: NoteField, look: Look, time: Double, dt: Double, wall: Double) {
        self.field = field
        self.look = look
        self.time = time
        self.dt = dt
        self.wall = wall
    }
}

/// Per-frame state handed to a scene.
final class SceneContext {
    let gpu: RenderContext
    let commands: MTLCommandBuffer
    let input: FrameInput
    let signals: SignalFrame
    let keys: [GPUKey]
    /// Receives the dot's position in 0...1 of the picture.
    let spot: MTLBuffer
    var frame: GPUFrame
    /// Scene parameters after patches, by schema order.
    let params: [Float]
    /// The picture is wanted complete at once, not on screen while things load.
    let isStill: Bool
    /// Asked during work that can take long.
    let isCancelled: () -> Bool
    /// The look's own picture, or black without one. `frame.backdrop` tells which.
    let backdrop: MTLTexture

    init(gpu: RenderContext, commands: MTLCommandBuffer, input: FrameInput, signals: SignalFrame, frame: GPUFrame, params: [Float], spot: MTLBuffer, isStill: Bool, isCancelled: @escaping () -> Bool, backdrop: MTLTexture?) {
        self.backdrop = backdrop ?? gpu.black
        self.isStill = isStill
        self.isCancelled = isCancelled
        self.gpu = gpu
        self.commands = commands
        self.input = input
        self.signals = signals
        self.frame = frame
        self.params = params
        self.spot = spot
        keys = input.field.keys(at: input.time)
    }

    var field: NoteField { input.field }
    var time: Double { input.time }
    var size: SIMD2<Float> { frame.size }

    /// Rows a real piano's keys take up, told by its scene.
    var keyboard: ClosedRange<Float>?

    /// Where text goes. The heights of the keyboards are those of `rollLayout` and `zenithLayout` in the shaders.
    var page: Page {
        var page = Page(size: size)
        func keys(_ along: Float, _ across: Float, _ share: Float, _ short: Float) -> Float {
            min(along * share, across / (frame.highUnit - frame.lowUnit) * simd_mix(short, 8, min(1, max(0, along / across - 0.8))))
        }
        switch input.look.scene {
        case .roll where params[0] > 1.5: page.left = keys(size.x, size.y, 0.19, 5) * params[2]
        case .roll: page.bottom = keys(size.y, size.x, 0.19, 5) * params[2]
        case .zenith: page.bottom = keys(size.y, size.x, 0.21, 5.6) * params[1]
        case .keys:
            // Text at the bottom fits below the keys when they are far enough up. Seen from the side they are too tall to step over.
            let line = size.y - 0.16 * page.unit ... size.y - 0.11 * page.unit
            if let keyboard, keyboard.overlaps(line), keyboard.upperBound - keyboard.lowerBound < size.y * 0.25 { page.bottom = size.y - keyboard.lowerBound }
        default: break
        }
        return page
    }
}

protocol SceneRenderer: AnyObject {
    init(_ gpu: RenderContext)
    func draw(_ c: SceneContext, into target: MTLTexture)
    /// Whether the picture last drawn would come out the same for as long as the music stands still.
    var isStill: Bool { get }
}

extension SceneRenderer {
    var isStill: Bool { true }
}

extension MTLRenderCommandEncoder {
    func setFrame(_ frame: inout GPUFrame, index: Int = 1) {
        setVertexBytes(&frame, length: MemoryLayout<GPUFrame>.stride, index: index)
        setFragmentBytes(&frame, length: MemoryLayout<GPUFrame>.stride, index: index)
    }
    func setKeys(_ keys: [GPUKey], index: Int = 3) {
        keys.withUnsafeBytes {
            setVertexBytes($0.baseAddress!, length: $0.count, index: index)
            setFragmentBytes($0.baseAddress!, length: $0.count, index: index)
        }
    }
    func fullscreen() { drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3) }
    func quads(_ count: Int, base: Int = 0) {
        guard count > 0 else { return }
        drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count, baseInstance: base)
    }
}

/// Light transport for flat scenes: renders emission and tint, then gathers radiance with cascades.
final class Lumen {
    private let gpu: RenderContext
    private static let cascades = 5
    /// Light texels over the height of the picture. Fixed, so a look is lit the same at any resolution.
    private static let rows = 384
    /// Densities were tuned at 480 rows.
    private static let thickness = 480 / Float(rows)

    private var emission: MTLTexture!, tint: MTLTexture!
    private var rows: MTLTexture!, clear: MTLTexture!
    private var front: MTLTexture!, back: MTLTexture!
    private var size = SIMD2<Float>()
    private(set) var extent = SIMD2<Float>()
    var result: MTLTexture { front }

    init(_ gpu: RenderContext) { self.gpu = gpu }

    func resize(_ size: SIMD2<Float>) {
        guard size != self.size else { return }
        self.size = size
        let block = 1 << Self.cascades
        let factor = size.y / Float(Self.rows)
        let columns = (Int((size.x / factor).rounded(.up)) + block - 1) / block * block
        extent = SIMD2(Float(columns), Float(Self.rows)) * factor
        emission = gpu.texture(columns, Self.rows, mips: true, usage: .drawn)
        tint = gpu.texture(columns, Self.rows, mips: true, usage: .drawn)
        rows = gpu.texture(columns / 8, Self.rows / 8, .r16Float)
        clear = gpu.texture(columns / 8, Self.rows / 8, .r16Float)
        front = gpu.texture(columns, Self.rows)
        back = gpu.texture(columns, Self.rows)
    }

    static let formats: [MTLPixelFormat] = [.rgba16Float, .rgba16Float]

    /// `isTinted` says whether anything drawn filters light instead of only giving it off.
    func solve(_ commands: MTLCommandBuffer, reach: Float, isTinted: Bool, draw: (MTLRenderCommandEncoder) -> Void) {
        commands.pass([emission, tint], draw)
        let blit = commands.makeBlitCommandEncoder()!
        blit.generateMipmaps(for: emission)
        if isTinted { blit.generateMipmaps(for: tint) }
        blit.endEncoding()

        struct Info { var index: Int32, count: Int32, base: Float, reach: Float, thickness: Float, tinted: Int32 }
        let encoder = commands.makeComputeCommandEncoder()!
        encoder.dispatch(gpu.compute("Lumen", "lumenRows"), textures: [rows, emission])
        encoder.dispatch(gpu.compute("Lumen", "lumenClear"), textures: [clear, rows])
        for index in stride(from: Self.cascades - 1, through: 0, by: -1) {
            var info = Info(index: Int32(index), count: Int32(Self.cascades), base: 2, reach: 0.03 * (1 - reach) * (1 - reach), thickness: Self.thickness, tinted: isTinted ? 1 : 0)
            encoder.setBytes(&info, length: MemoryLayout<Info>.stride, index: 0)
            encoder.dispatch(gpu.compute("Lumen", "lumenCascade"), textures: [back, front, emission, tint, clear])
            swap(&front, &back)
        }
        encoder.endEncoding()
    }
}

/// Base for scenes whose notes light a wall behind them.
class LitScene: SceneRenderer {
    let gpu: RenderContext
    let lumen: Lumen

    required init(_ gpu: RenderContext) {
        self.gpu = gpu
        lumen = Lumen(gpu)
    }

    func prepare(_ c: SceneContext) {}
    /// Whether `drawLight` draws glass.
    func isTinted(_ c: SceneContext) -> Bool { false }
    func drawLight(_ encoder: MTLRenderCommandEncoder, _ c: SceneContext) {}
    func drawColor(_ encoder: MTLRenderCommandEncoder, _ c: SceneContext) {}

    final func draw(_ c: SceneContext, into target: MTLTexture) {
        lumen.resize(c.size)
        c.frame.lightExtent = lumen.extent
        prepare(c)
        lumen.solve(c.commands, reach: c.frame.s.0.y, isTinted: isTinted(c)) { encoder in
            encoder.setFrame(&c.frame)
            var extent = lumen.extent
            encoder.setVertexBytes(&extent, length: 8, index: 2)
            encoder.setKeys(c.keys)
            encoder.setVertexBuffer(c.spot, offset: 0, index: 9)
            drawLight(encoder, c)
        }
        c.commands.pass([target]) { encoder in
            encoder.setFrame(&c.frame)
            var extent = c.size
            encoder.setVertexBytes(&extent, length: 8, index: 2)
            encoder.setKeys(c.keys)
            encoder.setVertexBuffer(c.spot, offset: 0, index: 9)
            encoder.setFragmentTexture(lumen.result, index: 0)
            encoder.setFragmentTexture(gpu.wall(Int(c.frame.s.1.x + 0.5)), index: 1)
            encoder.setFragmentTexture(c.backdrop, index: 20)
            drawColor(encoder, c)
        }
    }
}

extension LitScene {
    func drawDotLight(_ encoder: MTLRenderCommandEncoder, _ file: String, _ vertex: String) {
        encoder.setRenderPipelineState(gpu.render(file, vertex, "dotLight", formats: Lumen.formats))
        encoder.quads(1)
    }
    func drawDot(_ encoder: MTLRenderCommandEncoder, _ file: String, _ vertex: String) {
        encoder.setRenderPipelineState(gpu.render(file, vertex, "dotFragment", blend: .over))
        encoder.quads(1)
    }
}

final class RollScene: LitScene {
    private var notes = 0..<0
    private var sparks = 0..<0
    private var beats: [GPUBeat] = []

    override func prepare(_ c: SceneContext) {
        let seconds = Double(c.params[1])
        let rising = c.params[0] == 1
        let from = rising ? c.time - seconds : c.time, to = rising ? c.time : c.time + seconds * 1.02
        notes = c.field.window(from: from, to: to)
        sparks = c.field.window(from: c.time - 1.4, to: c.time)
        beats = c.field.beats(from: from, to: to)
    }

    /// Notes that wait filter light like glass, whatever they are made of.
    override func isTinted(_ c: SceneContext) -> Bool { true }

    override func drawLight(_ encoder: MTLRenderCommandEncoder, _ c: SceneContext) {
        encoder.setRenderPipelineState(gpu.render("Roll", "rollNoteVertex", "rollNoteLight", formats: Lumen.formats))
        encoder.setVertexBuffer(c.field.buffer, offset: 0, index: 0)
        var every = Int32(-1)
        encoder.setVertexBytes(&every, length: 4, index: 5)
        encoder.quads(notes.count, base: notes.lowerBound)
        drawDotLight(encoder, "Roll", "rollDotVertex")
    }

    override func drawColor(_ encoder: MTLRenderCommandEncoder, _ c: SceneContext) {
        encoder.setRenderPipelineState(gpu.render("Roll", "fullscreenVertex", "rollBackdrop"))
        encoder.fullscreen()
        if !beats.isEmpty, c.params[7] > 0 {
            encoder.setRenderPipelineState(gpu.render("Roll", "rollBeatVertex", "rollBeatFragment", blend: .over))
            encoder.setVertexBytes(beats, length: beats.count * 8, index: 0)
            encoder.quads(beats.count)
        }
        encoder.setVertexBuffer(c.field.buffer, offset: 0, index: 0)
        if c.params[5] != 2 {
            encoder.setRenderPipelineState(gpu.render("Roll", "rollShadowVertex", "rollShadowFragment", blend: .over))
            encoder.quads(notes.count, base: notes.lowerBound)
        }
        encoder.setRenderPipelineState(gpu.render("Roll", "rollNoteVertex", "rollNoteFragment", blend: .over))
        for rank in 0..<3 {
            var rank = Int32(rank)
            encoder.setVertexBytes(&rank, length: 4, index: 5)
            encoder.quads(notes.count, base: notes.lowerBound)
        }
        var perNote = Int32((c.params[6] * 30).rounded())
        if perNote > 0, !sparks.isEmpty {
            encoder.setRenderPipelineState(gpu.render("Roll", "rollSparkVertex", "rollSparkFragment", blend: .over))
            encoder.setVertexBytes(&perNote, length: 4, index: 3)
            encoder.quads(sparks.count * Int(perNote), base: sparks.lowerBound * Int(perNote))
        }
        encoder.setRenderPipelineState(gpu.render("Roll", "rollDotShadowVertex", "rollDotShadowFragment", blend: .over))
        encoder.quads(1)
        drawDot(encoder, "Roll", "rollDotVertex")
    }
}
