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
struct Plane {
    var width: Int, height: Int
    var values: [Float]
    subscript(x: Int, y: Int) -> V3 {
        get { let i = (y * width + x) * 3; return V3(values[i], values[i + 1], values[i + 2]) }
        set { let i = (y * width + x) * 3; values[i] = newValue.x; values[i + 1] = newValue.y; values[i + 2] = newValue.z }
    }
}

final class Tracer {
    let device = MTLCreateSystemDefaultDevice()!
    let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState, mapper: MTLComputePipelineState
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

    init() throws {
        queue = device.makeCommandQueue()!
        let source = try String(contentsOf: Bundle.module.resourceURL!.appending(path: "Trace.metal"), encoding: .utf8)
        let options = MTLCompileOptions()
        options.mathMode = .fast
        let library = try device.makeLibrary(source: source, options: options)
        pipeline = try device.makeComputePipelineState(function: library.makeFunction(name: "trace")!)
        mapper = try device.makeComputePipelineState(function: library.makeFunction(name: "keyMap")!)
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

    private func bind(_ encoder: MTLComputeCommandEncoder) {
        for k in 0..<4 { encoder.setBuffer(buffers[k], offset: 0, index: 3 + k) }
        encoder.setAccelerationStructure(world, bufferIndex: 7)
    }

    /// Light groups 0...2, then albedo and normal.
    func render(_ view: View, width: Int, height: Int, region: Region? = nil, samples: Int) -> [Plane] {
        let r = region ?? (0, 0, width, height)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: r.width, height: r.height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        let targets = (0..<5).map { _ in device.makeTexture(descriptor: descriptor)! }
        var camera = view.camera(width: width, height: height)
        camera.offset = SIMD2(UInt32(r.x), UInt32(r.y))
        camera.lights = UInt32(Self.lights.count)
        let groups = (0..<3).map { g in
            SIMD2(UInt32(Self.lights.firstIndex { Int($0.color.w) == g } ?? 0), UInt32(Self.lights.filter { Int($0.color.w) == g }.count))
        }
        // Slices of roughly 30 ms leave the GPU free for the rest of the system in between.
        let budget = 800_000, perPass = max(1, min(8, budget / (r.width * r.height)))
        let rows = max(16, min(r.height, budget / (r.width * perPass)))
        let gate = DispatchSemaphore(value: 2)
        var done = 0
        while done < samples {
            camera.first = UInt32(done)
            camera.count = UInt32(min(perPass, samples - done))
            for y in stride(from: 0, to: r.height, by: rows) {
                gate.wait()
                camera.band = SIMD2(0, UInt32(y))
                let commands = queue.makeCommandBuffer()!, encoder = commands.makeComputeCommandEncoder()!
                encoder.setComputePipelineState(pipeline)
                for (k, t) in targets.enumerated() { encoder.setTexture(t, index: k) }
                encoder.setBytes(&camera, length: MemoryLayout<Camera>.stride, index: 0)
                Self.lights.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 1) }
                groups.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 2) }
                bind(encoder)
                encoder.dispatchThreads(MTLSize(width: r.width, height: min(rows, r.height - y), depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
                encoder.endEncoding()
                commands.addCompletedHandler { buffer in
                    if let error = buffer.error { print("GPU:", error.localizedDescription) }
                    gate.signal()
                }
                commands.commit()
            }
            done += Int(camera.count)
        }
        gate.wait(); gate.wait(); gate.signal(); gate.signal()
        return targets.map { texture in
            var raw = [Float](repeating: 0, count: r.width * r.height * 4)
            texture.getBytes(&raw, bytesPerRow: r.width * 16, from: MTLRegionMake2D(0, 0, r.width, r.height), mipmapLevel: 0)
            var plane = Plane(width: r.width, height: r.height, values: [Float](repeating: 0, count: r.width * r.height * 3))
            for k in 0..<(r.width * r.height) { for c in 0..<3 { plane.values[k * 3 + c] = raw[k * 4 + c] } }
            return plane
        }
    }

    /// Note number of the key visible at each pixel, 0 elsewhere.
    func keyMap(_ view: View, width: Int, height: Int) -> [UInt8] {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderWrite
        descriptor.storageMode = .shared
        let target = device.makeTexture(descriptor: descriptor)!
        var camera = view.camera(width: width, height: height)
        let commands = queue.makeCommandBuffer()!, encoder = commands.makeComputeCommandEncoder()!
        encoder.setComputePipelineState(mapper)
        encoder.setTexture(target, index: 0)
        encoder.setBytes(&camera, length: MemoryLayout<Camera>.stride, index: 0)
        bind(encoder)
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: width * height)
        target.getBytes(&bytes, bytesPerRow: width, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return bytes
    }
}

/// A fixed camera straight above the instrument.
struct View {
    var name: String
    var center: V2
    var distance: Float
    /// Width of the picture at `level`, in metres.
    var span: Float
    var level: Float
    /// Picture axes in plan.
    var right: V2, up: V2
    var lens: Float

    /// The whole instrument, keyboard on the left as the pianist faces right.
    static let overhead = View(name: "overhead", center: V2(0, 1.335), distance: 6.4, span: 3.26, level: 0.15, right: V2(0, 1), up: V2(-1, 0), lens: 0.011)
    /// Keyboard at the bottom, with the pins, dampers and strings beyond.
    static let keys = View(name: "keys", center: V2(0, 0.405), distance: 3.4, span: 1.60, level: 0, right: V2(1, 0), up: V2(0, 1), lens: 0.007)
    static let all = [overhead, keys]

    func camera(width: Int, height: Int) -> Camera {
        var c = Camera()
        let d = distance - level, half = span / 2 / d
        c.origin = SIMD4(center.x, center.y, distance, 0)
        c.forward = SIMD4(0, 0, -1, 0)
        c.right = SIMD4(right.x, right.y, 0, 0) * half
        c.up = SIMD4(up.x, up.y, 0, 0) * half * Float(height) / Float(width)
        c.lens = lens
        c.focus = distance - Plan.stringZ + (name == "keys" ? 0.06 : 0)
        c.width = UInt32(width); c.height = UInt32(height)
        return c
    }

    /// Where a point lands in the picture, 0...1 from the top left.
    func project(_ p: V3, aspect: Float) -> V2 {
        let half = span / 2 / (distance - level) * (distance - p.z), q = V2(p.x, p.y) - center
        return V2(0.5 + 0.5 * dot(q, right) / half, 0.5 - 0.5 * dot(q, up) / half * aspect)
    }
    /// The plan position seen at a point of the picture, at height z.
    func plan(_ uv: V2, z: Float, aspect: Float) -> V2 {
        let half = span / 2 / (distance - level) * (distance - z)
        return center + right * ((uv.x * 2 - 1) * half) + up * ((1 - uv.y * 2) * half / aspect)
    }
    /// Pixels covering a rectangle in plan.
    func region(_ lo: V2, _ hi: V2, width: Int, height: Int) -> Tracer.Region {
        let aspect = Float(width) / Float(height), a = project(V3(lo, 0.1), aspect: aspect), b = project(V3(hi, 0.1), aspect: aspect)
        let x0 = max(0, Int(min(a.x, b.x) * Float(width))), x1 = min(width, Int(max(a.x, b.x) * Float(width)))
        let y0 = max(0, Int(min(a.y, b.y) * Float(height))), y1 = min(height, Int(max(a.y, b.y) * Float(height)))
        return (x0, y0, x1 - x0, y1 - y0)
    }
}
