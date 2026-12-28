import CoreGraphics
import Foundation
import ImageIO
import Metal
import OMMCore
import UniformTypeIdentifiers

/// Off-screen stills. Also drives video export, which is a run of these at a fixed step.
public final class StillRenderer {
    public let renderer: Renderer
    private let gpu: RenderContext
    private let target: MTLTexture
    public let width: Int, height: Int

    public init(width: Int, height: Int, gpu: RenderContext = .shared) {
        self.gpu = gpu
        self.width = width
        self.height = height
        renderer = Renderer(gpu)
        renderer.transition = 0
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        target = gpu.device.makeTexture(descriptor: descriptor)!
    }

    /// Scenes with history are run up to `time` from a few seconds earlier.
    public func image(_ input: FrameInput) -> CGImage {
        let warmup = input.look.scene == .ink ? 9.0 : 0
        if warmup > 0 {
            let step = 1.0 / 30
            let frames = Int(warmup / step)
            for index in 0..<frames {
                var early = input
                early.dt = step
                early.time = input.time - Double(frames - index) * step
                early.wall = input.wall - Double(frames - index) * step
                draw(early, wait: index % 8 == 7)
            }
        }
        draw(input, wait: true)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        target.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let info = CGBitmapInfo.byteOrder32Little.rawValue | (input.transparent ? CGImageAlphaInfo.premultipliedFirst : .noneSkipFirst).rawValue
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    /// Mean seconds of GPU and CPU work per frame, over a short run at 60 frames per second.
    public func cost(_ input: FrameInput, frames: Int = 40) -> (gpu: Double, cpu: Double) {
        var gpuTime = 0.0, cpuTime = 0.0
        for index in 0..<frames + 8 {
            var step = input
            step.time += Double(index) / 60
            step.wall += Double(index) / 60
            step.dt = 1.0 / 60
            let start = ContinuousClock.now
            let commands = gpu.queue.makeCommandBuffer()!
            renderer.draw(step, to: target, commands: commands, output: .file)
            commands.commit()
            let spent = ContinuousClock.now - start
            commands.waitUntilCompleted()
            // The first frames pay for pipelines and textures.
            guard index >= 8 else { continue }
            gpuTime += commands.gpuEndTime - commands.gpuStartTime
            cpuTime += Double(spent.components.attoseconds) / 1e18 + Double(spent.components.seconds)
        }
        return (gpuTime / Double(frames), cpuTime / Double(frames))
    }

    private func draw(_ input: FrameInput, wait: Bool) {
        autoreleasepool {
            let commands = gpu.queue.makeCommandBuffer()!
            renderer.draw(input, to: target, commands: commands, output: .file)
            commands.commit()
            if wait { commands.waitUntilCompleted() }
        }
    }

    public static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }
}
