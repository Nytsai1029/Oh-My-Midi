import Foundation
import Metal
import simd

struct Light { var center: SIMD4<Float>, u: SIMD4<Float>, v: SIMD4<Float>, color: SIMD4<Float> }

struct Camera {
    var origin = SIMD4<Float>(), right = SIMD4<Float>(), up = SIMD4<Float>(), forward = SIMD4<Float>()
    var lens: Float = 0, focus: Float = 1
    var width: UInt32 = 0, height: UInt32 = 0, first: UInt32 = 0, count: UInt32 = 1, seed: UInt32 = 1, lights: UInt32 = 0
    var offset = SIMD2<UInt32>(), band = SIMD2<UInt32>()
}

/// One picture's worth of linear light, three numbers a pixel.
public struct Plane: Sendable {
    public var width: Int, height: Int
    public var values: [Float]
    subscript(x: Int, y: Int) -> V3 {
        get { let i = (y * width + x) * 3; return V3(values[i], values[i + 1], values[i + 2]) }
        set { let i = (y * width + x) * 3; values[i] = newValue.x; values[i + 1] = newValue.y; values[i + 2] = newValue.z }
    }
}

final class Tracer {
    let device = MTLCreateSystemDefaultDevice()!
    let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState, mapper: MTLComputePipelineState, nearest: MTLComputePipelineState, owner: MTLComputePipelineState, cover: MTLComputePipelineState
    private var buffers: [MTLBuffer] = []
    private var world: MTLAccelerationStructure!

    /// Lights by group: 0 the big overhead diffuser, 1 the stage spots, 2 the room and its window.
    static let lights: [Light] = {
        func aim(_ at: V3, _ target: V3, _ size: V2, disc: Bool, _ color: V3, group: Int) -> Light {
            let n = normalize(target - at), u = normalize(cross(n, V3(0, 1, 0.01))), v = cross(n, u)
            return Light(center: SIMD4(at, disc ? 1 : 0), u: SIMD4(u * size.x, 0), v: SIMD4(v * size.y, 0), color: SIMD4(color, Float(group)))
        }
        let middle = V3(0, 1.3, 0.1)
        var all = [aim(V3(-1.30, 1.90, 3.6), middle, V2(1.25, 0.70), disc: false, V3(1.0, 0.93, 0.83) * 8.5, group: 0)]
        for (x, y) in [(1.9, 0.1), (0.75, 3.6), (-1.7, -0.5), (2.3, 2.3), (-2.4, 3.3)] as [(Float, Float)] {
            all.append(aim(V3(x, y, 4.1), middle, V2(0.11, 0.11), disc: true, V3(1.0, 0.80, 0.57) * 290, group: 1))
        }
        all.append(aim(V3(4.6, 1.8, 1.7), V3(0, 1.4, 0.2), V2(1.5, 1.2), disc: false, V3(0.72, 0.86, 1.0) * 3.2, group: 2))
        return all
    }()

    init(shader: URL) throws {
        queue = device.makeCommandQueue()!
        let source = try String(contentsOf: shader, encoding: .utf8)
        let options = MTLCompileOptions()
        options.mathMode = .fast
        let library = try device.makeLibrary(source: source, options: options)
        pipeline = try device.makeComputePipelineState(function: library.makeFunction(name: "trace")!)
        mapper = try device.makeComputePipelineState(function: library.makeFunction(name: "keyMap")!)
        nearest = try device.makeComputePipelineState(function: library.makeFunction(name: "nearMap")!)
        owner = try device.makeComputePipelineState(function: library.makeFunction(name: "ownerMap")!)
        cover = try device.makeComputePipelineState(function: library.makeFunction(name: "coverMap")!)
    }

    func load(_ meshes: [Mesh]) {
        var p: [Float] = [], n: [Float] = [], i: [UInt32] = [], m: [UInt32] = []
        for mesh in meshes {
            let base = UInt32(p.count / 3)
            p.reserveCapacity(p.count + mesh.positions.count * 3)
            for v in mesh.positions { p.append(v.x); p.append(v.y); p.append(v.z) }
            for v in mesh.normals { n.append(v.x); n.append(v.y); n.append(v.z) }
            i += mesh.indices.map { $0 + base }
            m += mesh.materials
        }
        func buffer<T>(_ a: [T]) -> MTLBuffer { a.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count)! } }
        buffers = [buffer(n), buffer(i), buffer(m), buffer(p)]
        let geometry = MTLAccelerationStructureTriangleGeometryDescriptor()
        geometry.vertexBuffer = buffers[3]
        geometry.vertexStride = 12
        geometry.vertexFormat = .float3
        geometry.indexBuffer = buffers[1]
        geometry.indexType = .uint32
        geometry.triangleCount = i.count / 3
        let descriptor = MTLPrimitiveAccelerationStructureDescriptor()
        descriptor.geometryDescriptors = [geometry]
        let sizes = device.accelerationStructureSizes(descriptor: descriptor)
        world = device.makeAccelerationStructure(size: sizes.accelerationStructureSize)!
        let commands = queue.makeCommandBuffer()!, encoder = commands.makeAccelerationStructureCommandEncoder()!
        encoder.build(accelerationStructure: world, descriptor: descriptor, scratchBuffer: device.makeBuffer(length: sizes.buildScratchBufferSize, options: .storageModePrivate)!, scratchBufferOffset: 0)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
    }

    typealias Region = (x: Int, y: Int, width: Int, height: Int)

    /// A picture, or part of one, that gathers samples.
    final class Exposure {
        fileprivate let targets: [MTLTexture]
        fileprivate var camera: Camera
        let region: Region
        private(set) var samples = 0
        private let tracer: Tracer

        init(_ tracer: Tracer, _ view: View, width: Int, height: Int, region: Region? = nil) {
            self.tracer = tracer
            let r = region ?? (0, 0, width, height)
            self.region = r
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: r.width, height: r.height, mipmapped: false)
            descriptor.usage = [.shaderRead, .shaderWrite]
            descriptor.storageMode = .shared
            targets = (0..<5).map { _ in tracer.device.makeTexture(descriptor: descriptor)! }
            camera = view.camera(width: width, height: height)
            camera.offset = SIMD2(UInt32(r.x), UInt32(r.y))
            camera.lights = UInt32(Tracer.lights.count)
        }

        /// Adds samples in slices of `budget` paths, which leaves the GPU free for the rest of the system in between.
        /// Stops early and returns false once `isCancelled` says so.
        func add(_ count: Int, budget: Int, isCancelled: () -> Bool = { false }) -> Bool {
            let lights = Tracer.lights
            let groups = (0..<3).map { g in SIMD2(UInt32(lights.firstIndex { Int($0.color.w) == g } ?? 0), UInt32(lights.filter { Int($0.color.w) == g }.count)) }
            let perPass = max(1, min(8, budget / (region.width * region.height))), rows = max(8, min(region.height, budget / (region.width * perPass)))
            let gate = DispatchSemaphore(value: 2), goal = samples + count
            var wasCancelled = false
            outer: while samples < goal {
                camera.first = UInt32(samples)
                camera.count = UInt32(min(perPass, goal - samples))
                for y in stride(from: 0, to: region.height, by: rows) {
                    gate.wait()
                    if isCancelled() { gate.signal(); wasCancelled = true; break outer }
                    camera.band = SIMD2(0, UInt32(y))
                    let commands = tracer.queue.makeCommandBuffer()!, encoder = commands.makeComputeCommandEncoder()!
                    encoder.setComputePipelineState(tracer.pipeline)
                    for (k, t) in targets.enumerated() { encoder.setTexture(t, index: k) }
                    encoder.setBytes(&camera, length: MemoryLayout<Camera>.stride, index: 0)
                    lights.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 1) }
                    groups.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 2) }
                    tracer.bind(encoder)
                    encoder.dispatchThreads(MTLSize(width: region.width, height: min(rows, region.height - y), depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
                    encoder.endEncoding()
                    commands.addCompletedHandler { _ in gate.signal() }
                    commands.commit()
                }
                samples += Int(camera.count)
            }
            gate.wait(); gate.wait(); gate.signal(); gate.signal()
            return !wasCancelled
        }

        /// Light groups 0...2, then albedo and normal.
        func read() -> [Plane] {
            let w = region.width, h = region.height
            return targets.map { texture in
                var raw = [Float](repeating: 0, count: w * h * 4)
                texture.getBytes(&raw, bytesPerRow: w * 16, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
                var plane = Plane(width: w, height: h, values: [Float](repeating: 0, count: w * h * 3))
                for k in 0..<(w * h) { for c in 0..<3 { plane.values[k * 3 + c] = raw[k * 4 + c] } }
                return plane
            }
        }
    }

    fileprivate func bind(_ encoder: MTLComputeCommandEncoder) {
        for k in 0..<4 { encoder.setBuffer(buffers[k], offset: 0, index: 3 + k) }
        encoder.setAccelerationStructure(world, bufferIndex: 7)
    }

    private func map(_ pipeline: MTLComputePipelineState, _ format: MTLPixelFormat, _ bytes: Int, _ view: View, _ width: Int, _ height: Int) -> [UInt8] {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderWrite
        descriptor.storageMode = .shared
        let target = device.makeTexture(descriptor: descriptor)!
        var camera = view.camera(width: width, height: height)
        var notes = (1...88).map { n in SIMD8<Float>(Plan.front(n).x, Plan.front(n).y, Plan.direction(n).x, Plan.direction(n).y, Plan.keyX(n), 0, 0, 0) }
        let commands = queue.makeCommandBuffer()!, encoder = commands.makeComputeCommandEncoder()!
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(target, index: 0)
        encoder.setBytes(&camera, length: MemoryLayout<Camera>.stride, index: 0)
        encoder.setBytes(&notes, length: 88 * 32, index: 1)
        bind(encoder)
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        var out = [UInt8](repeating: 0, count: width * height * bytes)
        target.getBytes(&out, bytesPerRow: width * bytes, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return out
    }

    /// The key seen at each pixel, 255 where something hides the strings, 254 where a bass string hides those below it.
    func keyMap(_ view: View, width: Int, height: Int) -> [UInt8] { map(mapper, .r8Uint, 1, view, width, height) }
    /// The note whose key, hammer or damper shows at each pixel, or 0. The top bit marks dampers.
    func ownerMap(_ view: View, width: Int, height: Int) -> [UInt8] { map(owner, .r8Uint, 1, view, width, height) }
    /// How much of each pixel is instrument rather than floor.
    func coverMap(_ view: View, width: Int, height: Int) -> [UInt8] { map(cover, .r8Uint, 1, view, width, height) }
    /// For each of four pictures of pressed keys, the nearest of its notes. The top bit marks dampers rather than keys.
    func nearMap(_ view: View, width: Int, height: Int) -> [UInt8] { map(nearest, .rgba8Uint, 4, view, width, height) }
}
