import AVFoundation
import CoreVideo
import Metal
import Observation
import OMMCore
import OMMRender

struct ExportSettings: Codable, Equatable {
    enum Shape: String, CaseIterable, Codable { case wide = "16:9", tall = "9:16", portrait = "4:5", square = "1:1" }
    enum Codec: String, CaseIterable, Codable { case hevc = "HEVC", h264 = "H.264", prores = "ProRes 4444"
        var name: String { self == .prores ? "ProRes" : rawValue }
        var carriesTransparency: Bool { self != .h264 }
    }
    enum Quality: String, CaseIterable, Codable { case small = "Small", standard = "Standard", high = "High" }
    var shape = Shape.wide
    var lines = 2160
    var fps = 60
    var codec = Codec.hevc
    /// Only for the compressed formats.
    var quality = Quality.standard
    var hasSound = true
    /// Leaves the background out.
    var isTransparent = false
    var usesLoop = false
    /// Where in the piece it begins and ends. Nil for the very beginning and the end of the last sound.
    var start: Double?, end: Double?

    /// The part of a piece belongs to that piece, so it is not kept for the next one.
    private enum CodingKeys: CodingKey { case shape, lines, fps, codec, quality, hasSound, isTransparent }

    var size: (width: Int, height: Int) {
        switch shape {
        case .wide: (lines * 16 / 9 / 2 * 2, lines)
        case .tall: (lines, lines * 16 / 9 / 2 * 2)
        case .portrait: (lines, lines * 5 / 4 / 2 * 2)
        case .square: (lines, lines)
        }
    }
    /// HEVC with transparency is only defined for QuickTime movies.
    var fileType: AVFileType { codec == .prores || isTransparent ? .mov : .mp4 }

    /// Average for the compressed formats, typical for ProRes.
    var bitsPerSecond: Double {
        let (width, height) = size
        let perPixel = switch codec { case .hevc: 0.10; case .h264: 0.16; case .prores: 5.3 }
        return Double(width * height * fps) * perPixel * (codec == .prores ? 1 : quality == .small ? 0.45 : quality == .high ? 2.2 : 1)
    }
    /// An estimate, so it keeps two digits.
    func bytes(seconds: Double) -> Int64 {
        let exact = (bitsPerSecond + (hasSound ? 256_000 : 0)) * seconds / 8, step = pow(10, max(0, floor(log10(max(1, exact))) - 1))
        return Int64((exact / step).rounded() * step)
    }
}

/// Renders a piece to a movie at a fixed step, so the file is smooth whatever the Mac can do live.
@Observable final class Exporter {
    struct Job {
        var song: Song, look: Look, hidden: Set<Int>, leadTrack: Int?, bank: SoundBank, fontForAll = false, room = AppModel.standardRoom, recording: URL?, recordingStart = 0.0
        var range: ClosedRange<Double>, settings: ExportSettings, url: URL
    }

    private(set) var progress: Double?
    /// Of the movie that is being made, or was made last.
    private(set) var job: Job?
    /// One of its latest frames, small.
    private(set) var glimpse: CGImage?
    /// Seconds to go, once there is something to judge it by.
    private(set) var remaining: Double?
    @ObservationIgnored private var firstFrame: Date?
    private(set) var finished: URL?
    private(set) var failure: String?
    @ObservationIgnored private let flag = NSLock()
    @ObservationIgnored private var stops = false
    @ObservationIgnored private var destination: URL?

    private var isStopped: Bool { flag.lock(); defer { flag.unlock() }; return stops }
    func cancel() { flag.lock(); stops = true; flag.unlock() }
    /// For when the app is about to end and nothing can wait for the work to wind down.
    func abandon() {
        cancel()
        if progress != nil, let destination { try? FileManager.default.removeItem(at: destination) }
    }

    func start(_ job: Job) {
        guard progress == nil else { return }
        stops = false
        destination = job.url
        self.job = job
        glimpse = nil
        remaining = nil
        firstFrame = nil
        progress = 0
        finished = nil
        failure = nil
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            var message: String?
            do { try run(job) } catch { message = error.localizedDescription }
            let stopped = isStopped
            if stopped || message != nil { try? FileManager.default.removeItem(at: job.url) }
            DispatchQueue.main.async {
                self.progress = nil
                // An error also stops the other half of the work, so it has to be checked before the stop flag.
                if let message { self.failure = message } else if !stopped { self.finished = job.url }
            }
        }
    }

    private func advance(to share: Double) {
        guard progress != nil else { return }
        progress = share
        // The first frame can take long, since a piano seen from a new place has to be made for it.
        guard let firstFrame else { firstFrame = share > 0 ? Date() : nil; return }
        let spent = Date().timeIntervalSince(firstFrame)
        if spent > 2 { remaining = spent * (1 - share) / share }
    }

    func run(_ job: Job) throws {
        try? FileManager.default.removeItem(at: job.url)
        let (width, height) = job.settings.size
        let fps = job.settings.fps
        let writer = try AVAssetWriter(outputURL: job.url, fileType: job.settings.fileType)

        var settings: [String: Any] = [
            AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        switch job.settings.codec {
        case .prores: settings[AVVideoCodecKey] = AVVideoCodecType.proRes4444
        case .hevc, .h264:
            settings[AVVideoCodecKey] = job.settings.codec == .h264 ? AVVideoCodecType.h264 : job.settings.isTransparent ? .hevcWithAlpha : .hevc
            settings[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: Int(job.settings.bitsPerSecond), AVVideoExpectedSourceFrameRateKey: fps]
        }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        video.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 256_000,
        ])
        audio.expectsMediaDataInRealTime = false
        writer.add(video)
        if job.settings.hasSound { writer.add(audio) }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)

        // Sound and picture are made at the same time; the writer interleaves them.
        var audioError: Error?
        let group = DispatchGroup()
        if job.settings.hasSound { DispatchQueue.global(qos: .userInitiated).async(group: group) { [self] in
            do { try writeAudio(job, to: audio, writer: writer) } catch { audioError = error; cancel() }
            audio.markAsFinished()
        } }
        defer { group.wait() }
        do {
            try writeVideo(job, width: width, height: height, fps: fps, to: video, adaptor: adaptor, writer: writer)
        } catch {
            cancel()
            group.wait()
            writer.cancelWriting()
            throw audioError ?? error
        }
        video.markAsFinished()
        group.wait()
        if let audioError { writer.cancelWriting(); throw audioError }
        if isStopped { writer.cancelWriting(); return }
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    private func wait(for input: AVAssetWriterInput, _ writer: AVAssetWriter) -> Bool {
        while !input.isReadyForMoreMediaData {
            if isStopped || writer.status != .writing { return false }
            usleep(1500)
        }
        return !isStopped
    }

    private func writeVideo(_ job: Job, width: Int, height: Int, fps: Int, to input: AVAssetWriterInput,
                            adaptor: AVAssetWriterInputPixelBufferAdaptor, writer: AVAssetWriter) throws {
        let gpu = RenderContext.shared
        let field = SongField(device: gpu.device, song: job.song)
        field.setLead(track: job.leadTrack)
        field.recolor(job.look, hidden: job.hidden)
        let renderer = Renderer(gpu)
        renderer.transition = 0
        renderer.isCancelled = { [unowned self] in isStopped }
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, gpu.device, nil, &cache)
        guard let cache, let pool = adaptor.pixelBufferPool else { throw CocoaError(.fileWriteUnknown) }

        let length = job.range.upperBound - job.range.lowerBound
        let total = Int((length * Double(fps)).rounded(.up))
        let lyrics = job.song.lyricLines
        // The GPU works on the next frames while earlier ones are written. The images have to live until their frame is done.
        var underway: [(commands: MTLCommandBuffer, buffer: CVPixelBuffer, image: CVMetalTexture, index: Int)] = []
        var lastGlimpse = Date.distantPast
        func writeOldest() throws {
            let done = underway.removeFirst()
            done.commands.waitUntilCompleted()
            if -lastGlimpse.timeIntervalSinceNow > 0.5 {
                lastGlimpse = Date()
                if let small = Self.small(done.buffer, ExportPreview.size((width, height))) { DispatchQueue.main.async { self.glimpse = small } }
            }
            if !adaptor.append(done.buffer, withPresentationTime: CMTime(value: CMTimeValue(done.index), timescale: CMTimeScale(fps))) {
                throw writer.error ?? CocoaError(.fileWriteUnknown)
            }
        }
        for index in 0..<total {
            guard wait(for: input, writer) else { if isStopped { return }; throw writer.error ?? CocoaError(.fileWriteUnknown) }
            try autoreleasepool {
                var buffer: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
                var image: CVMetalTexture?
                guard let buffer else { throw CocoaError(.fileWriteUnknown) }
                // Colours are already weakened by their transparency. Editors that are not told would do it again and leave dark edges.
                if job.settings.isTransparent { CVBufferSetAttachment(buffer, kCVImageBufferAlphaChannelModeKey, kCVImageBufferAlphaChannelMode_PremultipliedAlpha, .shouldPropagate) }
                CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, nil, .bgra8Unorm, width, height, 0, &image)
                guard let image, let texture = CVMetalTextureGetTexture(image), let commands = gpu.queue.makeCommandBuffer() else { throw CocoaError(.fileWriteUnknown) }

                let time = job.range.lowerBound + Double(index) / Double(fps)
                var frame = FrameInput(field: field, look: job.look, time: time, dt: 1 / Double(fps), wall: Double(index) / Double(fps))
                frame.scale = Float(min(width, height)) / 900
                frame.transparent = job.settings.isTransparent && job.settings.codec.carriesTransparency
                frame.title = job.song.shownTitle
                frame.composer = job.song.shownComposer
                frame.lyric = lyrics.last { $0.start <= time && time < $0.end }
                renderer.draw(frame, to: texture, commands: commands, output: .file)
                commands.commit()
                underway.append((commands, buffer, image, index))
                if underway.count == 3 { try writeOldest() }
            }
            if index % 6 == 0 {
                let share = Double(index) / Double(total)
                DispatchQueue.main.async { self.advance(to: share) }
            }
        }
        while !underway.isEmpty {
            guard wait(for: input, writer) else { if isStopped { return }; throw writer.error ?? CocoaError(.fileWriteUnknown) }
            try writeOldest()
        }
    }

    private static func small(_ buffer: CVPixelBuffer, _ size: CGSize) -> CGImage? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!, info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let whole = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer), bitsPerComponent: 8,
                                    bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space, bitmapInfo: info)?.makeImage(),
              let context = CGContext(data: nil, width: Int(size.width) * 2, height: Int(size.height) * 2, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info) else { return nil }
        context.interpolationQuality = .medium
        context.draw(whole, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        return context.makeImage()
    }

    private func writeAudio(_ job: Job, to input: AVAssetWriterInput, writer: AVAssetWriter) throws {
        var frame: CMTimeValue = 0
        try OfflineAudio.render(job.song, bank: job.bank, fontForAll: job.fontForAll, room: job.room, muted: job.hidden, recording: job.recording, recordingStart: job.recordingStart, from: job.range.lowerBound, to: job.range.upperBound) { buffer in
            guard wait(for: input, writer) else { return false }
            guard let sample = buffer.sampleBuffer(at: CMTime(value: frame, timescale: 48_000)) else { throw CocoaError(.fileWriteUnknown) }
            frame += CMTimeValue(buffer.frameLength)
            return input.append(sample)
        }
    }
}

private extension AVAudioPCMBuffer {
    func sampleBuffer(at time: CMTime) -> CMSampleBuffer? {
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000), presentationTimeStamp: time, decodeTimeStamp: .invalid)
        guard CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: format.formatDescription,
                                   sampleCount: CMItemCount(frameLength), sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                   sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample) == noErr, let sample,
              CMSampleBufferSetDataBufferFromAudioBufferList(sample, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0,
                                                             bufferList: audioBufferList) == noErr else { return nil }
        return sample
    }
}
