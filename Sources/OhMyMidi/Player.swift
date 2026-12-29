import AVFoundation
import OMMCore

/// Plays a song and tells the time. The host clock is the reference; audio events are scheduled to match it.
final class Player {
    private let engine = AVAudioEngine()
    private let synth = Synth()
    private let reverb = AVAudioUnitReverb()
    /// Recordings go straight to the output at normal speed. Stretching costs quality and time, so only other speeds go that way.
    private let tape = AVAudioPlayerNode(), slowTape = AVAudioPlayerNode()
    private let stretch = AVAudioUnitTimePitch()
    private let deck = AVAudioMixerNode()
    private let queue = DispatchQueue(label: "player", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private let lock = NSRecursiveLock()

    private var events: [PlayEvent] = []
    private var cursor = 0
    private var duration = 0.0
    private var programs: [(channel: UInt8, program: UInt8)] = []
    private var anchorSong = 0.0, anchorHost = 0.0
    private var recording: AVAudioFile?
    private static let lookahead = 0.08

    private(set) var isPlaying = false
    private(set) var bank = SoundBank.system
    var mutedTracks: Set<Int> = [] { didSet { if mutedTracks != oldValue { quiet() } } }
    var loop: ClosedRange<Double>?
    var onFinish: (() -> Void)?

    init() {
        try? synth.load(bank, in: engine)
        engine.attach(reverb)
        for node in [tape, slowTape, stretch, deck] { engine.attach(node) }
        reverb.loadFactoryPreset(.mediumHall)
        reverb.wetDryMix = AppModel.standardRoom * 100
        engine.connect(synth.output, to: reverb, format: nil)
        engine.connect(reverb, to: engine.mainMixerNode, format: nil)
        engine.connect(deck, to: engine.mainMixerNode, format: nil)
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.recover()
        }
    }

    // MARK: Clock

    private var host: Double { CACurrentMediaTime() }

    /// Song time being computed now. What the listener hears lags this by `latency`.
    var position: Double { position(at: host) }
    func position(at hostTime: Double) -> Double {
        lock.lock(); defer { lock.unlock() }
        return isPlaying ? anchorSong + (hostTime - anchorHost) * rate : anchorSong
    }

    /// Song time reaching the ears at `hostTime`.
    func audiblePosition(at hostTime: Double) -> Double {
        lock.lock(); defer { lock.unlock() }
        return isPlaying ? anchorSong + (hostTime - anchorHost - latency) * rate : anchorSong
    }

    /// Asked for once a second, because the answer comes from the audio system's own process.
    private var latency: Double {
        guard engine.isRunning else { return 0 }
        if host - measured.at > 1 { measured = (engine.outputNode.presentationLatency, host) }
        return measured.latency
    }
    private var measured = (latency: 0.0, at: -10.0)

    var rate = 1.0 {
        didSet {
            lock.lock(); defer { lock.unlock() }
            let now = isPlaying ? anchorSong + (host - anchorHost) * oldValue : anchorSong
            anchorSong = now
            anchorHost = host
            stretch.rate = Float(rate)
            if isPlaying { restart() }
        }
    }

    var volume: Float {
        get { engine.mainMixerNode.outputVolume }
        set { engine.mainMixerNode.outputVolume = newValue }
    }

    /// Share of the reverberation in the sound, 0...1.
    var room: Float {
        get { reverb.wetDryMix / 100 }
        set { reverb.wetDryMix = newValue * 100 }
    }

    // MARK: Transport

    func load(_ song: Song) {
        pause()
        lock.lock(); defer { lock.unlock() }
        events = PlayEvent.list(for: song)
        programs = PlayEvent.programs(of: song)
        duration = song.duration
        recording = nil
        recordingStart = 0
        ending = 1.5
        mutedTracks = []
        loop = nil
        anchorSong = -1.2
        cursor = 0
        if engine.isRunning { synth.preload(programs) }
    }

    /// Plays a recording in place of the synth.
    func attach(recording url: URL?) throws {
        let file = try url.map { try AVAudioFile(forReading: $0) }
        let resume = isPlaying
        pause()
        lock.lock()
        recording = file
        recordingStart = 0
        ending = 1.5
        if let format = file?.processingFormat {
            for node in [tape, slowTape, stretch] { engine.disconnectNodeOutput(node) }
            engine.connect(tape, to: deck, format: format)
            engine.connect(slowTape, to: stretch, format: format)
            engine.connect(stretch, to: deck, format: format)
        }
        lock.unlock()
        if resume { play() }
    }

    var recordingURL: URL? { recording?.url }
    /// Where in the piece the recording begins, in seconds. Below zero its beginning is skipped.
    var recordingStart = 0.0 {
        didSet {
            lock.lock(); defer { lock.unlock() }
            if isPlaying, recording != nil, recordingStart != oldValue { rollTape() }
        }
    }

    /// Seconds that go on sounding after the last note.
    var ending = 1.5

    func use(_ bank: SoundBank) throws {
        lock.lock(); defer { lock.unlock() }
        self.bank = bank
        do { try reload() } catch {
            self.bank = .system
            throw error
        }
    }

    /// Gives every part to the chosen font, even parts it has no instrument for.
    var fontForAll: Bool {
        get { synth.fontForAll }
        set {
            lock.lock(); defer { lock.unlock() }
            synth.fontForAll = newValue
            try? reload()
        }
    }

    func usesFont(_ track: Track) -> Bool { synth.fontProgram(for: track.program, channel: track.channel) != nil }

    private func reload() throws {
        let resumesAt = position, wasRunning = engine.isRunning
        synth.silence()
        Synth.inTurn { engine.stop() }
        defer {
            if wasRunning {
                startEngine()
                anchorSong = resumesAt
                anchorHost = host
                if isPlaying { restart() }
            }
        }
        try synth.load(bank, in: engine)
    }

    private func startEngine() {
        guard !engine.isRunning else { return }
        do {
            measured.at = -10
            try Synth.inTurn { try engine.start() }
            synth.preload(programs)
        } catch { NSLog("Audio engine did not start: \(error.localizedDescription)") }
    }

    func play() {
        lock.lock(); defer { lock.unlock() }
        guard !isPlaying else { return }
        startEngine()
        if anchorSong >= duration + ending - 1.55 { anchorSong = loop?.lowerBound ?? -0.6 }
        isPlaying = true
        anchorHost = host + 0.05
        restart()
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(12), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    func pause() {
        lock.lock(); defer { lock.unlock() }
        guard isPlaying else { return }
        anchorSong += (host - anchorHost) * rate
        isPlaying = false
        timer?.cancel()
        timer = nil
        tape.stop()
        slowTape.stop()
        synth.silence()
    }

    func seek(_ time: Double) {
        lock.lock(); defer { lock.unlock() }
        anchorSong = min(max(time, -1.2), duration)
        anchorHost = host
        if isPlaying { restart() }
    }

    private func quiet() { lock.lock(); synth.silence(); if isPlaying { chase(to: position) }; lock.unlock() }

    /// Re-arms everything that depends on the current position.
    private func restart() {
        synth.silence()
        let now = anchorSong
        chase(to: now)
        cursor = partition { $0.time < now }
        rollTape()
    }

    private func rollTape() {
        tape.stop()
        slowTape.stop()
        // It would let out the rest of what it held before.
        stretch.reset()
        guard let recording else { return }
        let node = rate == 1 ? tape : slowTape
        // How long stretched sound is on its way, as measured. The unit itself reports none.
        let delay = rate == 1 ? 0 : 0.038 + 0.047 / rate
        // Starting takes a moment, so the recording comes in at the place the piece will have reached by then.
        let due = anchorHost + (recordingStart - anchorSong) / rate, start = max(due, host + 0.03 + delay)
        let frame = AVAudioFramePosition((start - due) * rate * recording.processingFormat.sampleRate)
        guard frame < recording.length else { return }
        node.scheduleSegment(recording, startingFrame: frame, frameCount: AVAudioFrameCount(recording.length - frame), at: nil)
        var begin = start - delay
        // In front of the stretching, waiting is stretched as well, from the last block that was asked for.
        if rate != 1, let last = node.lastRenderTime, last.isHostTimeValid {
            let from = AVAudioTime.seconds(forHostTime: last.hostTime)
            begin = from + (begin - from) * rate
        }
        node.play(at: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: begin)))
    }

    /// Restores programs, controllers and long notes as if the song had played up to `time`.
    private func chase(to time: Double) {
        var controllers: [Int: PlayEvent] = [:]
        var held: [Int: PlayEvent] = [:]
        for event in events {
            if event.time >= time { break }
            switch event.status & 0xF0 {
            case 0x90: held[Int(event.status & 15) * 128 + Int(event.data1)] = event
            case 0x80: held[Int(event.status & 15) * 128 + Int(event.data1)] = nil
            case 0xB0: controllers[Int(event.status) * 128 + Int(event.data1)] = event
            case 0xC0, 0xE0: controllers[Int(event.status) * 128] = event
            default: break
            }
        }
        for item in programs { synth.send(0xC0 | item.channel, item.program, 0) }
        for event in controllers.values { emit(event) }
        for event in held.values where time - event.time < 8 { emit(event) }
    }

    private func emit(_ event: PlayEvent, delay: Double = 0) {
        if event.isNoteOn, recording != nil || mutedTracks.contains(event.track) { return }
        synth.send(event.status, event.data1, event.data2, delay: delay)
    }

    private func tick() {
        lock.lock(); defer { lock.unlock() }
        guard isPlaying else { return }
        let now = anchorSong + (host - anchorHost) * rate
        if let loop, now >= loop.upperBound {
            anchorSong = loop.lowerBound
            anchorHost = host
            restart()
            return
        }
        // What still sounds at the end goes out softly.
        if recording != nil { deck.outputVolume = Float(min(1, max(0, duration + ending - now))) }
        if now > duration + ending {
            DispatchQueue.main.async { self.pause(); self.onFinish?() }
            return
        }
        let limit = min(now + Self.lookahead * rate, loop?.upperBound ?? .infinity)
        while cursor < events.count, events[cursor].time < limit {
            let event = events[cursor]
            emit(event, delay: max(0, (event.time - now) / rate))
            cursor += 1
        }
    }

    private func partition(_ predicate: (PlayEvent) -> Bool) -> Int {
        var low = 0, high = events.count
        while low < high {
            let mid = (low + high) / 2
            if predicate(events[mid]) { low = mid + 1 } else { high = mid }
        }
        return low
    }

    private func recover() {
        lock.lock(); defer { lock.unlock() }
        // Plugging in headphones stops the engine, and the synth comes back without its instruments.
        try? reload()
        guard isPlaying, !engine.isRunning else { return }
        startEngine()
        restart()
    }

    // MARK: Live notes

    /// Before reverb and volume, so it can be measured while muted.
    var dry: AVAudioNode { synth.output }
    var tapeOutput: AVAudioNode { deck }
    var samplerState: (missed: Int, voices: Int)? { synth.samplerState }

    func livePrepare() {
        startEngine()
        synth.preload([(0, 0)])
    }
    func liveSend(_ status: UInt8, _ data1: UInt8, _ data2: UInt8) { synth.send(status, data1, data2) }
    func liveSilence() { synth.silence() }
}

/// Renders a song to PCM faster than real time, for export.
enum OfflineAudio {
    static func render(_ song: Song, bank: SoundBank, fontForAll: Bool = false, room: Float = AppModel.standardRoom, muted: Set<Int>, recording: URL? = nil, recordingStart: Double = 0, from start: Double, to end: Double,
                       sink: (AVAudioPCMBuffer) throws -> Bool) throws {
        let engine = AVAudioEngine()
        let synth = Synth(isOffline: true)
        let reverb = AVAudioUnitReverb()
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        engine.attach(reverb)
        reverb.loadFactoryPreset(.mediumHall)
        reverb.wetDryMix = room * 100
        let block: AVAudioFrameCount = 512
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: block)
        synth.fontForAll = fontForAll
        try synth.load(bank, in: engine, format: format)
        engine.connect(synth.output, to: reverb, format: format)
        engine.connect(reverb, to: engine.mainMixerNode, format: format)
        let tape = AVAudioPlayerNode()
        let file = try recording.map { try AVAudioFile(forReading: $0) }
        if let file {
            engine.attach(tape)
            engine.connect(tape, to: engine.mainMixerNode, format: file.processingFormat)
        }
        try Synth.inTurn { try engine.start() }
        defer { Synth.inTurn { engine.stop() } }
        synth.preload(PlayEvent.programs(of: song))
        if let file {
            let rate = file.processingFormat.sampleRate
            let from = AVAudioFramePosition(max(0, start - recordingStart) * rate)
            if from < file.length {
                let when = AVAudioTime(sampleTime: AVAudioFramePosition(max(0, recordingStart - start) * rate), atRate: rate)
                tape.scheduleSegment(file, startingFrame: from, frameCount: AVAudioFrameCount(file.length - from), at: when)
                tape.play()
            }
        }

        // With a recording attached the synth stays silent.
        let events = file == nil ? PlayEvent.list(for: song) : []
        var cursor = 0
        while cursor < events.count, events[cursor].time < start {
            if events[cursor].status & 0xF0 >= 0xB0 { synth.send(events[cursor].status, events[cursor].data1, events[cursor].data2) }
            cursor += 1
        }
        let total = AVAudioFramePosition((end - start) * 48_000), fades = file != nil && end > song.duration
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: block)!
        var frame: AVAudioFramePosition = 0
        while frame < total {
            let count = AVAudioFrameCount(min(AVAudioFramePosition(block), total - frame))
            let limit = start + Double(frame + AVAudioFramePosition(count)) / 48_000
            while cursor < events.count, events[cursor].time < limit {
                let event = events[cursor]
                cursor += 1
                if event.isNoteOn, muted.contains(event.track) { continue }
                synth.send(event.status, event.data1, event.data2, delay: (event.time - start) - Double(frame) / 48_000)
            }
            guard try engine.renderOffline(count, to: buffer) == .success else { throw CocoaError(.fileWriteUnknown) }
            if fades, frame + AVAudioFramePosition(count) > total - 48_000 {
                for channel in 0..<2 { for i in 0..<Int(count) { buffer.floatChannelData![channel][i] *= min(1, Float(total - frame - AVAudioFramePosition(i)) / 48_000) } }
            }
            if try !sink(buffer) { return }
            frame += AVAudioFramePosition(count)
        }
    }
}

extension Alignment {
    /// Enough of the sound to hear attacks and silence.
    static let sampleRate = 11_025.0
    /// Part of an audio file as one channel.
    static func samples(of url: URL, from start: Double = 0, seconds: Double) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url), let small = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let converter = AVAudioConverter(from: file.processingFormat, to: small),
              let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536), let output = AVAudioPCMBuffer(pcmFormat: small, frameCapacity: 65_536) else { return nil }
        let first = AVAudioFramePosition(start * file.processingFormat.sampleRate)
        guard first >= 0, first < file.length else { return nil }
        file.framePosition = first
        var samples: [Float] = []
        while Double(samples.count) < sampleRate * seconds {
            let status = converter.convert(to: output, error: nil) { _, state in
                guard file.framePosition < file.length, (try? file.read(into: input)) != nil, input.frameLength > 0 else { state.pointee = .endOfStream; return nil }
                state.pointee = .haveData
                return input
            }
            samples += UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength))
            if status != .haveData { break }
        }
        return samples
    }
}
