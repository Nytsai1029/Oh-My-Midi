import Foundation
import Metal

/// Device-wide state shared by every renderer: compiled shaders, pipelines and baked textures.
public final class RenderContext: @unchecked Sendable {
    public static let shared = RenderContext()

    public let device: MTLDevice
    public let queue: MTLCommandQueue
    static let hdrFormat = MTLPixelFormat.rgba16Float

    private var libraries: [String: MTLLibrary] = [:]
    private var renderPipelines: [String: MTLRenderPipelineState] = [:]
    private var computePipelines: [String: MTLComputePipelineState] = [:]
    private var walls: [Int: MTLTexture] = [:]
    private let lock = NSRecursiveLock()
    let commonSource: String
    let black: MTLTexture

    private init() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            fatalError("Oh My Midi needs a Metal-capable Mac.")
        }
        self.device = device
        self.queue = queue
        commonSource = Self.source("Common")
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
        black = device.makeTexture(descriptor: descriptor)!
        var zero = SIMD4<Float16>(0, 0, 0, 0)
        black.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &zero, bytesPerRow: 8)
    }

    // MARK: Shaders

    static let shaderDirectory: URL = {
        if let path = ProcessInfo.processInfo.environment["OMM_SHADERS"] { return URL(fileURLWithPath: path) }
        // The accessor SwiftPM generates looks beside the executable, not inside an app's Resources.
        let packaged = Bundle.main.resourceURL?.appending(path: "OhMyMidi_OMMRender.bundle/Shaders")
        if let packaged, FileManager.default.fileExists(atPath: packaged.path) { return packaged }
        return Bundle.module.resourceURL!.appending(path: "Shaders")
    }()

    static func source(_ name: String) -> String {
        guard let text = try? String(contentsOf: shaderDirectory.appending(path: "\(name).metal"), encoding: .utf8) else {
            fatalError("Missing shader file \(name).metal")
        }
        return text
    }

    /// Compiles every shader file and returns what failed.
    public func shaderErrors() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: Self.shaderDirectory.path)) ?? []
        return files.filter { $0.hasSuffix(".metal") && $0 != "Common.metal" }.sorted().compactMap { file in
            let name = String(file.dropLast(6))
            // The lab file is completed by the user's function.
            let source = name == "Lab" ? LabSource.standard + "\n" + Self.source(name) : Self.source(name)
            do { _ = try makeLibrary(source, name: name); return nil } catch { return error.localizedDescription }
        }
    }

    /// Compiles every scene's shaders up front, in parallel.
    public func warmUp() {
        let names = ["Lumen", "Post", "LabDot"] + SceneKind.allCases.filter { $0 != .lab }.map(\.shaderFile)
        DispatchQueue.concurrentPerform(iterations: names.count) { _ = library(names[$0]) }
    }

    func library(_ name: String) -> MTLLibrary {
        lock.lock()
        if let cached = libraries[name] { lock.unlock(); return cached }
        lock.unlock()
        do {
            let built = try makeLibrary(Self.source(name), name: name)
            lock.lock(); defer { lock.unlock() }
            libraries[name] = built
            return built
        } catch {
            fatalError("Shader \(name).metal failed to compile:\n\(error.localizedDescription)")
        }
    }

    func makeLibrary(_ source: String, name: String) throws -> MTLLibrary {
        let options = MTLCompileOptions()
        options.mathMode = .fast
        return try device.makeLibrary(source: commonSource + "\n#line 1 \"\(name).metal\"\n" + source, options: options)
    }

    enum Blend: String { case opaque, over, add }

    func render(_ file: String, _ vertex: String, _ fragment: String, blend: Blend = .opaque, formats: [MTLPixelFormat] = [hdrFormat],
                depth: Bool = false, samples: Int = 1, library custom: MTLLibrary? = nil) -> MTLRenderPipelineState {
        let id = "\(file)/\(vertex)/\(fragment)/\(blend)/\(formats.map(\.rawValue))/\(depth)/\(samples)"
        lock.lock(); defer { lock.unlock() }
        if custom == nil, let cached = renderPipelines[id] { return cached }
        let library = custom ?? library(file)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = id
        descriptor.vertexFunction = library.makeFunction(name: vertex)
        descriptor.fragmentFunction = library.makeFunction(name: fragment)
        descriptor.rasterSampleCount = samples
        if depth { descriptor.depthAttachmentPixelFormat = .depth32Float }
        for (index, format) in formats.enumerated() {
            let attachment = descriptor.colorAttachments[index]!
            attachment.pixelFormat = format
            guard blend != .opaque else { continue }
            attachment.isBlendingEnabled = true
            attachment.sourceRGBBlendFactor = .one
            attachment.sourceAlphaBlendFactor = .one
            attachment.destinationRGBBlendFactor = blend == .add ? .one : .oneMinusSourceAlpha
            attachment.destinationAlphaBlendFactor = blend == .add ? .one : .oneMinusSourceAlpha
        }
        do {
            let state = try device.makeRenderPipelineState(descriptor: descriptor)
            if custom == nil { renderPipelines[id] = state }
            return state
        } catch { fatalError("Pipeline \(id): \(error.localizedDescription)") }
    }

    func compute(_ file: String, _ function: String) -> MTLComputePipelineState {
        let id = file + "/" + function
        lock.lock(); defer { lock.unlock() }
        if let cached = computePipelines[id] { return cached }
        guard let entry = library(file).makeFunction(name: function), let state = try? device.makeComputePipelineState(function: entry) else {
            fatalError("Compute pipeline \(id) is missing")
        }
        computePipelines[id] = state
        return state
    }

    // MARK: Textures

    func texture(_ width: Int, _ height: Int, _ format: MTLPixelFormat = hdrFormat, mips: Bool = false, samples: Int = 1,
                 usage: MTLTextureUsage = [.renderTarget, .shaderRead, .shaderWrite]) -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: max(1, width), height: max(1, height), mipmapped: mips)
        descriptor.usage = samples > 1 ? .renderTarget : usage
        descriptor.storageMode = samples > 1 || format == .depth32Float ? .memoryless : .private
        if samples > 1 { descriptor.textureType = .type2DMultisample; descriptor.sampleCount = samples }
        return device.makeTexture(descriptor: descriptor)!
    }

    func wall(_ kind: Int) -> MTLTexture {
        lock.lock(); defer { lock.unlock() }
        if let cached = walls[kind] { return cached }
        let texture = texture(1024, 1024, mips: true)
        let commands = queue.makeCommandBuffer()!
        let encoder = commands.makeComputeCommandEncoder()!
        var kind32 = Int32(kind)
        encoder.setBytes(&kind32, length: 4, index: 0)
        encoder.dispatch(compute("Lumen", "bakeWall"), textures: [texture])
        encoder.endEncoding()
        let blit = commands.makeBlitCommandEncoder()!
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
        commands.commit()
        walls[kind] = texture
        return texture
    }
}

extension MTLComputeCommandEncoder {
    /// Binds textures from index 0 and covers the first one.
    func dispatch(_ pipeline: MTLComputePipelineState, textures: [MTLTexture]) {
        setComputePipelineState(pipeline)
        for (index, texture) in textures.enumerated() { setTexture(texture, index: index) }
        let width = pipeline.threadExecutionWidth
        dispatchThreads(MTLSize(width: textures[0].width, height: textures[0].height, depth: 1),
                        threadsPerThreadgroup: MTLSize(width: width, height: max(1, pipeline.maxTotalThreadsPerThreadgroup / width), depth: 1))
    }
}

extension MTLTextureUsage {
    /// For pictures no kernel writes to, which the GPU can then keep compressed.
    static let drawn: MTLTextureUsage = [.renderTarget, .shaderRead]
}

extension MTLCommandBuffer {
    func pass(_ targets: [MTLTexture], clear: MTLClearColor? = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0), depth: MTLTexture? = nil,
              resolve: MTLTexture? = nil, _ body: (MTLRenderCommandEncoder) -> Void) {
        let descriptor = MTLRenderPassDescriptor()
        for (index, target) in targets.enumerated() {
            descriptor.colorAttachments[index].texture = target
            descriptor.colorAttachments[index].loadAction = clear == nil ? .load : .clear
            descriptor.colorAttachments[index].clearColor = clear ?? MTLClearColor()
            descriptor.colorAttachments[index].storeAction = .store
        }
        if let resolve {
            descriptor.colorAttachments[0].resolveTexture = resolve
            descriptor.colorAttachments[0].storeAction = .multisampleResolve
        }
        if let depth {
            descriptor.depthAttachment.texture = depth
            descriptor.depthAttachment.loadAction = .clear
            descriptor.depthAttachment.storeAction = .dontCare
            descriptor.depthAttachment.clearDepth = 1
        }
        guard let encoder = makeRenderCommandEncoder(descriptor: descriptor) else { return }
        body(encoder)
        encoder.endEncoding()
    }
}

extension SceneKind {
    var shaderFile: String { isReal ? "Grand" : rawValue.capitalized }
}
