import CryptoKit
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

/// The pictures people put behind the music. Each is copied, so a look keeps its picture when the original moves away.
public final class Backdrops: @unchecked Sendable {
    public static let shared = Backdrops()
    /// The app says where. Until then they do not outlive the process.
    public var folder = FileManager.default.temporaryDirectory.appending(path: "Backgrounds \(UUID().uuidString)")

    private static let longest = 3840
    private let lock = NSLock(), loader = DispatchQueue(label: "backdrops", qos: .userInitiated)
    /// The last few in use, newest last.
    private var loaded: [(file: String, texture: MTLTexture)] = []
    private var underway: Set<String> = [], unreadable: Set<String> = []

    /// Copies a picture and returns its name, which follows from what is in it.
    public func add(_ url: URL) throws -> String {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = Self.image(source, Self.longest) else { throw CocoaError(.fileReadCorruptFile) }
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(target) else { throw CocoaError(.fileWriteUnknown) }
        return try add(data as Data)
    }
    func add(_ data: Data) throws -> String {
        guard CGImageSourceCreateWithData(data as CFData, nil).flatMap({ CGImageSourceCreateImageAtIndex($0, 0, nil) }) != nil else { throw CocoaError(.fileReadCorruptFile) }
        let name = SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined() + ".jpg"
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appending(path: name), options: .atomic)
        lock.lock(); unreadable.remove(name); lock.unlock()
        return name
    }

    /// Nil for names this app did not give. They come from files, and must not lead out of the folder.
    public func url(_ file: String) -> URL? {
        guard file.wholeMatch(of: #/[0-9a-f]{24}\.jpg/#) != nil else { return nil }
        return folder.appending(path: file)
    }

    public func thumbnail(_ file: String, longest: Int) -> CGImage? {
        guard let url = url(file), let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return Self.image(source, longest)
    }

    /// The right way up, and no larger than asked for.
    private static func image(_ source: CGImageSource, _ longest: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                        kCGImageSourceThumbnailMaxPixelSize: longest] as CFDictionary)
    }

    /// The picture for the GPU. On screen it is nil until it has been read; stills wait for it.
    func texture(_ file: String, waits: Bool, gpu: RenderContext) -> MTLTexture? {
        lock.lock()
        if let index = loaded.firstIndex(where: { $0.file == file }) {
            let entry = loaded.remove(at: index)
            loaded.append(entry)
            lock.unlock()
            return entry.texture
        }
        let isHopeless = unreadable.contains(file), isNew = !isHopeless && !waits && underway.insert(file).inserted
        lock.unlock()
        if isHopeless { return nil }
        if waits { return read(file, gpu) }
        if isNew { loader.async { _ = self.read(file, gpu) } }
        return nil
    }

    private func read(_ file: String, _ gpu: RenderContext) -> MTLTexture? {
        let texture = url(file).flatMap { try? Data(contentsOf: $0) }.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
            .flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }.flatMap { Self.upload($0, gpu) }
        lock.lock(); defer { lock.unlock() }
        underway.remove(file)
        guard let texture else { unreadable.insert(file); return nil }
        loaded.removeAll { $0.file == file }
        loaded.append((file, texture))
        if loaded.count > 3 { loaded.removeFirst() }
        return texture
    }

    private static func upload(_ image: CGImage, _ gpu: RenderContext) -> MTLTexture? {
        let width = image.width, height = image.height
        // Display P3 has the same curve as sRGB, so the GPU can undo it while it samples.
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.displayP3)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), let commands = gpu.queue.makeCommandBuffer() else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: width, height: height, mipmapped: true)
        guard let texture = gpu.device.makeTexture(descriptor: descriptor) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: context.data!, bytesPerRow: width * 4)
        let blit = commands.makeBlitCommandEncoder()!
        blit.generateMipmaps(for: texture)
        blit.optimizeContentsForGPUAccess(texture: texture)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        return texture
    }
}
