import CoreGraphics
import Foundation
import Metal
import OMMCore
import simd

/// Draws one picture per call. Holds simulation state, so use one instance per output.
public final class Renderer {
    public enum Output { case display, file }

    let gpu: RenderContext
    private var scenes: [SceneKind: SceneRenderer] = [:]
    private let words: WordPress
    private var size = SIMD2<Int>()
    private var hdr: MTLTexture!, frozen: MTLTexture!, wordLayer: MTLTexture!, veilLayer: MTLTexture!
    private let spot: MTLBuffer
    private var bloomDown: [MTLTexture] = [], bloomUp: [MTLTexture] = []
    private var lowUnit: Float?, highUnit: Float?, hasSettledKeys = false
    private var opening: (from: SIMD2<Float>, started: Double)?
    private var currentLook: Look?
    private var chapter = 0
    private var backdrop: MTLTexture?

    /// Everything a picture depends on besides the wall clock, which only film grain and scenes that move by themselves follow.
    private struct Subject: Equatable {
        var look: Look, time: Double, chapter: Int, field: ObjectIdentifier, revision: Int, scale: Float, isPlaying: Bool, transparent: Bool
        var title: String, composer: String, titleIsSettled: Bool, lyric: String?
        var hasBackdrop: Bool

        init(_ input: FrameInput, hasBackdrop: Bool) {
            self.hasBackdrop = hasBackdrop
            look = input.look; time = input.time; chapter = input.chapter
            field = ObjectIdentifier(input.field); revision = input.field.revision
            scale = input.scale; isPlaying = input.isPlaying; transparent = input.transparent
            title = input.title; composer = input.composer; titleIsSettled = input.titleIsSettled; lyric = input.lyric?.text
        }
    }
    /// The picture that is still in the textures, before the film stage, if it can be used again.
    private var kept: (subject: Subject, frame: GPUFrame, hasWords: Bool)?
    /// Seconds a new look takes to open out of the dot. Zero cuts.
    public var transition = 0.8
    /// Whether nobody waits for the picture any more. Asked while a scene prepares something for long.
    public var isCancelled: () -> Bool = { false }

    public init(_ gpu: RenderContext = .shared) {
        self.gpu = gpu
        words = WordPress(gpu)
        spot = gpu.device.makeBuffer(length: 16, options: .storageModeShared)!
        spot.contents().storeBytes(of: SIMD2(0.5, 0.5), as: SIMD2<Float>.self)
    }

    public func reset() {
        scenes = [:]
        opening = nil
        currentLook = nil
        kept = nil
        lowUnit = nil
    }

    public func wordFrame(_ kind: WordItem.Kind) -> CGRect? { words.frames[kind] }
    /// Moves a text by a share of the picture's width and height.
    public func move(_ item: inout WordItem, by share: CGSize) {
        // From where it shows, which is not where it was put if that would cut it off.
        let page = words.page, spot = words.spots[item.kind] ?? (page.edge(item.x, width: 0), 0, page.row(item.y))
        item.x = page.column(edge: spot.edge + Float(share.width) * page.size.x, width: spot.width, near: item.x)
        item.y = min(0.97, max(0.03, page.row(at: spot.middle + Float(share.height) * page.size.y)))
    }

    /// Compile error from the shader lab, if the current source is broken.
    public var labError: String? { (scenes[.lab] as? LabScene)?.error }

    private func scene(_ kind: SceneKind) -> SceneRenderer {
        if let scene = scenes[kind] { return scene }
        let type: SceneRenderer.Type = switch kind {
        case .roll: RollScene.self
        case .keys: GrandRollScene.self
        case .grand: GrandScene.self
        case .zenith: ZenithScene.self
        case .stream: StreamScene.self
        case .line: LineScene.self
        case .ink: InkScene.self
        case .strings: StringsScene.self
        case .record: RecordScene.self
        case .lattice: LatticeScene.self
        case .nave: NaveScene.self
        case .garden: GardenScene.self
        case .lab: LabScene.self
        }
        let scene = type.init(gpu)
        scenes[kind] = scene
        return scene
    }

    private func resize(_ width: Int, _ height: Int) {
        guard size != SIMD2(width, height) else { return }
        size = SIMD2(width, height)
        hdr = gpu.texture(width, height, usage: .drawn)
        frozen = nil
        opening = nil
        kept = nil
        wordLayer = nil
        bloomDown = []
        bloomUp = []
        // Start from a fixed row count so bloom spreads equally at every resolution.
        var h = min(height, 540), w = max(1, width * min(height, 540) / height)
        for _ in 0..<7 {
            bloomDown.append(gpu.texture(w, h))
            bloomUp.append(gpu.texture(w, h))
            w = max(2, w / 2)
            h = max(2, h / 2)
        }
    }

    public func draw(_ input: FrameInput, to target: MTLTexture, commands: MTLCommandBuffer, output: Output) {
        resize(target.width, target.height)
        backdrop = findBackdrop(input)
        let subject = Subject(input, hasBackdrop: backdrop != nil)
        if var kept, kept.subject == subject {
            kept.frame.follow(input)
            self.kept = kept
            return develop(kept.frame, iris: 1, hasWords: kept.hasWords, to: target, commands: commands, output: output)
        }
        if let current = currentLook, current.scene != input.look.scene || current.id != input.look.id || chapter != input.chapter {
            if transition > 0 { freeze(commands, at: input.wall) }
            if current.scene != input.look.scene { scenes[current.scene] = nil }
            forgetInk()
        }
        chapter = input.chapter
        currentLook = input.look
        let context = makeContext(input, input.look, commands)

        var iris: Float = 1
        if let opening {
            let t = Float(min(1, (input.wall - opening.started) / transition))
            iris = t * t * (3 - 2 * t)
            if t >= 1 { self.opening = nil }
        }
        let scene = scene(input.look.scene)
        scene.draw(context, into: hdr)

        if context.frame.s.1.y > 0 { encodeBloom(commands, threshold: input.look.palette.isLight ? 1.05 : 0.55) }
        let hasWords = words.draw(context) {
            if wordLayer == nil {
                wordLayer = gpu.texture(size.x, size.y, usage: .drawn)
                veilLayer = gpu.texture(size.x, size.y, .r8Unorm, usage: .drawn)
            }
            return (wordLayer, veilLayer)
        }
        kept = opening == nil && scene.isStill && hasSettledKeys && !words.isWaiting ? (subject, context.frame, hasWords) : nil
        develop(context.frame, iris: iris, hasWords: hasWords, to: target, commands: commands, output: output)
    }

    /// The next picture runs the ink up afresh, for it is the only scene with a memory.
    func forgetInk() { scenes[.ink] = nil }
    public func copyInk() -> MTLTexture? { (scenes[.ink] as? InkScene)?.copy() }

    private func findBackdrop(_ input: FrameInput) -> MTLTexture? {
        input.transparent ? nil : input.look.backdrop.flatMap { Backdrops.shared.texture($0.file, waits: transition == 0, gpu: gpu) }
    }

    /// Whether drawing now would only repeat what `draw` last put on the screen.
    public func wouldRepeat(_ input: FrameInput) -> Bool {
        guard let kept, kept.frame.s.1.z <= 0, kept.subject == Subject(input, hasBackdrop: findBackdrop(input) != nil) else { return false }
        return kept.frame.titleShade == input.titleShade && kept.frame.titleBar == input.titleBar && kept.frame.headroom == input.headroom
    }

    /// The film stage, which turns the finished scene into what is shown.
    private func develop(_ frame: GPUFrame, iris: Float, hasWords: Bool, to target: MTLTexture, commands: MTLCommandBuffer, output: Output) {
        var frame = frame
        struct Info { var mode: Float; var iris: Float; var from: SIMD2<Float> }
        var info = Info(mode: output == .display ? 0 : 1, iris: iris, from: opening?.from ?? SIMD2(0.5, 0.5))
        commands.pass([target]) { encoder in
            encoder.setRenderPipelineState(gpu.render("Post", "fullscreenVertex", "finalFragment", formats: [target.pixelFormat]))
            encoder.setFragmentBytes(&frame, length: MemoryLayout<GPUFrame>.stride, index: 0)
            encoder.setFragmentBytes(&info, length: 16, index: 1)
            encoder.setFragmentTexture(hdr, index: 0)
            encoder.setFragmentTexture(frame.s.1.y > 0 ? bloomUp[0] : gpu.black, index: 1)
            encoder.setFragmentTexture(hasWords ? wordLayer : gpu.black, index: 2)
            encoder.setFragmentTexture(iris < 1 ? frozen : gpu.black, index: 3)
            encoder.setFragmentTexture(hasWords ? veilLayer : gpu.black, index: 4)
            encoder.setFragmentTexture(backdrop ?? gpu.black, index: 20)
            encoder.fullscreen()
        }
    }

    /// Keeps the last picture on screen while the next one opens over it.
    private func freeze(_ commands: MTLCommandBuffer, at wall: Double) {
        if frozen == nil { frozen = gpu.texture(size.x, size.y, usage: .drawn) }
        let blit = commands.makeBlitCommandEncoder()!
        blit.copy(from: hdr, to: frozen)
        blit.endEncoding()
        let from = spot.contents().load(as: SIMD2<Float>.self)
        opening = (simd_clamp(from, SIMD2(0.02, 0.02), SIMD2(0.98, 0.98)), wall)
    }

    private func encodeBloom(_ commands: MTLCommandBuffer, threshold: Float) {
        let encoder = commands.makeComputeCommandEncoder()!
        for index in bloomDown.indices {
            var info = SIMD4<Float>(index == 0 ? 1 : 0, threshold, 0, 0)
            encoder.setBytes(&info, length: 16, index: 0)
            encoder.dispatch(gpu.compute("Post", "bloomDown"), textures: [bloomDown[index], index == 0 ? hdr : bloomDown[index - 1]])
        }
        let last = bloomDown.count - 1
        for index in stride(from: last - 1, through: 0, by: -1) {
            var info = SIMD4<Float>(0.92, 0.55, 0, 0)
            encoder.setBytes(&info, length: 16, index: 0)
            encoder.dispatch(gpu.compute("Post", "bloomUp"), textures: [bloomUp[index], index == last - 1 ? bloomDown[last] : bloomUp[index + 1], bloomDown[index]])
        }
        encoder.endEncoding()
    }

    private func makeContext(_ input: FrameInput, _ look: Look, _ commands: MTLCommandBuffer) -> SceneContext {
        let signals = input.field.signals(at: input.time)
        var params = Schema.scene(look.scene).map { look.resolved($0, signals) }
        // Notes being played have no future to fall from, so they rise from the keys.
        if look.scene == .roll, input.field is LiveField { params[0] = 1 }
        let shared = Schema.shared.map { look.resolved($0, signals) }
        let palette = look.palette

        var frame = GPUFrame()
        frame.size = SIMD2(Float(size.x), Float(size.y))
        frame.lightExtent = frame.size
        frame.time = Float(input.time)
        frame.dt = Float(input.dt)
        frame.scale = input.scale
        let ground = LinearColor(hex: palette.ground)
        frame.ground = SIMD4(ground.rgb, 1)
        frame.ground2 = SIMD4(LinearColor(hex: palette.ground2).rgb, 1)
        frame.ink = SIMD4(LinearColor(hex: palette.ink).rgb, 1)
        frame.isLight = palette.isLight ? 1 : 0
        frame.dot = input.field.dot(at: input.time)
        let hops = input.field.dotTimes(at: input.time)
        frame.dotFromTime = Float(hops.from)
        frame.dotToTime = Float(hops.to)
        let colors = palette.colors.prefix(8).map { SIMD4(LinearColor(hex: $0).rgb, 1) }
        frame.accent = SIMD4(LinearColor(hex: palette.accent).rgb, 1)
        frame.paletteCount = Int32(colors.count)
        withUnsafeMutableBytes(of: &frame.palette) { raw in
            for (index, color) in colors.enumerated() { raw.storeBytes(of: color, toByteOffset: index * 16, as: SIMD4<Float>.self) }
        }
        withUnsafeMutableBytes(of: &frame.signals) { write(signals.values, to: $0.baseAddress!, capacity: 12) }
        withUnsafeMutableBytes(of: &frame.p) { write(params, to: $0.baseAddress!, capacity: 16) }
        withUnsafeMutableBytes(of: &frame.s) { write(shared, to: $0.baseAddress!, capacity: 16) }

        let position = input.field.position(at: max(0, input.time))
        frame.beatPhase = Float(position.beatPhase)
        frame.barPhase = Float(position.barPhase)
        frame.bar = Int32(position.bar)
        frame.beat = Int32(position.beat)
        frame.bpm = Float(input.field.bpm(at: max(0, input.time)))
        frame.duration = Float(input.field.duration)
        frame.trackCount = Int32(input.field.trackCount)
        frame.follow(input)
        frame.playing = input.isPlaying ? 1 : 0
        frame.transparent = input.transparent ? 1 : 0
        frame.isLive = input.field is LiveField ? 1 : 0
        if let backdrop, let chosen = look.backdrop { frame.backdrop = SIMD4(1, chosen.dimming ?? Backdrops.shared.dimming(chosen.file, for: look), chosen.blur, Float(backdrop.width) / Float(backdrop.height)) }
        frame.keyTonic = Float(input.field.key.tonic)
        if let chord = input.field.chord(at: input.time) {
            frame.chordRoot = Int32(chord.root)
            frame.chordQuality = Int32(chord.quality.rawValue)
            frame.chordAge = Float(input.time - chord.start)
        }

        let range = input.field.pitchRange
        frame.lowPitch = Float(range.lowerBound)
        frame.highPitch = Float(range.upperBound)
        let choice = look.scene == .roll ? params[8] : look.scene == .zenith ? params[5] : 0
        let (low, high) = choice >= 1.5 ? (0, 75) : Self.keySpan(range, all: choice >= 0.5)
        let follow = lowUnit == nil ? 1 : min(1, Float(input.dt) * 7)
        lowUnit = (lowUnit ?? low) + (low - (lowUnit ?? low)) * follow
        highUnit = (highUnit ?? high) + (high - (highUnit ?? high)) * follow
        hasSettledKeys = abs(lowUnit! - low) + abs(highUnit! - high) < 1e-4
        frame.lowUnit = lowUnit!
        frame.highUnit = highUnit!
        return SceneContext(gpu: gpu, commands: commands, input: input, signals: signals, frame: frame, params: params, spot: spot, isStill: transition == 0, isCancelled: isCancelled, backdrop: backdrop)
    }

    /// Visible keyboard span in white-key units, never narrower than four octaves.
    static func keySpan(_ range: ClosedRange<Int>, all: Bool) -> (Float, Float) {
        let full: (Float, Float) = (12, 64)
        if all { return full }
        var low = floor(keyUnit(range.lowerBound)) - 1, high = floor(keyUnit(range.upperBound)) + 2
        let missing = 28 - (high - low)
        if missing > 0 { low -= floor(missing / 2); high += ceil(missing / 2) }
        if low < full.0 { high = min(full.1, high + full.0 - low); low = min(full.0, floor(keyUnit(range.lowerBound))) }
        if high > full.1 { low = max(full.0, low - (high - full.1)); high = max(full.1, floor(keyUnit(range.upperBound)) + 1) }
        return (max(0, low), min(75, high))
    }
}

private extension GPUFrame {
    /// Takes over what can change while the music stands still.
    mutating func follow(_ input: FrameInput) {
        wall = Float(input.wall)
        headroom = input.headroom
        titleBar = input.titleBar
        titleShade = input.titleShade
    }
}
