import Foundation
import Synchronization

/// Plays a SoundFont. `render` runs on the audio thread: it never allocates, locks or touches the disk.
///
/// Large fonts are streamed. The opening of every sample is kept in memory, which covers the time a reader thread needs
/// to fetch the rest. A voice that must wait for data goes quiet for that moment and then carries on.
public final class Sampler: @unchecked Sendable {
    public static let sampleRate = 48_000.0
    private static let voiceCount = 512
    /// Start fading out the quietest voices here, so that new notes always find a free one.
    private static let comfortable = 440
    private static let ringFrames = 32_768
    private static let block = 64
    private static let eventCapacity = 32_768
    /// Fonts up to this size are simply held in memory.
    public static let wholeLimit = 200 << 20

    // MARK: Samples in memory

    private struct Clip {
        /// Holds `kept` frames from the start of the region.
        var data: UnsafePointer<Int16>
        var kept: Int
        var length: Int
        /// Position in the file, in bytes.
        var offset: Int
    }

    private struct Voice {
        var isActive = false, isHeld = false, isSustained = false, isCaught = false, isReleased = false, isFading = false
        var channel: UInt8 = 0, key: UInt8 = 0, exclusive: Int32 = 0
        var region: UnsafePointer<SoundFont.Region>!
        var clip = Clip(data: UnsafePointer(bitPattern: 16)!, kept: 0, length: 0, offset: 0)
        var position = 0.0, pitch: Float = 0      // frames into the region, and cents from the recorded pitch
        var gain: Float = 0, left: Float = 0, right: Float = 0, lastLeft: Float = 0, lastRight: Float = 0
        var age: Float = 0, releasedAt: Float = 0, levelAtRelease: Float = 0, modulationAtRelease: Float = 0
        var holdScale: Float = 1, decayScale: Float = 1, modulationHoldScale: Float = 1, modulationDecayScale: Float = 1
        var fade: Float = 1, loudness: Float = 0
        var z1: Float = 0, z2: Float = 0
        var order: UInt64 = 0
    }
    /// The part of a voice the reader thread works with.
    private struct Stream: ~Copyable {
        let generation = Atomic<Int>(0), read = Atomic<Int>(0), filled = Atomic<Int>(0)
        let offset = Atomic<Int>(0), length = Atomic<Int>(0), isNeeded = Atomic<Bool>(false)
    }

    /// Fetches samples ahead of the voices. A separate object, so that its thread does not keep the sampler alive.
    private final class Disk: @unchecked Sendable {
        let font: SoundFont
        let streams = UnsafeMutablePointer<Stream>.allocate(capacity: voiceCount)
        let rings = UnsafeMutablePointer<Int16>.allocate(capacity: voiceCount * ringFrames)
        private let isStopped = Atomic<Bool>(false)

        init(_ font: SoundFont) {
            self.font = font
            for k in 0..<voiceCount { (streams + k).initialize(to: Stream()) }
            rings.initialize(repeating: 0, count: voiceCount * ringFrames)
            let thread = Thread { [self] in readAhead() }
            thread.qualityOfService = .userInteractive
            thread.name = "sampler.disk"
            thread.start()
        }
        /// Runs once the thread has ended and the sampler has let go.
        deinit {
            for k in 0..<voiceCount { (streams + k).deinitialize(count: 1) }
            streams.deallocate()
            rings.deallocate()
        }
        func stop() { isStopped.store(true, ordering: .releasing) }

        /// Keeps every sounding voice supplied, the emptiest first.
        private func readAhead() {
            let chunk = 4096
            while !isStopped.load(ordering: .acquiring) {
                var best = -1, least = Int.max
                for k in 0..<voiceCount where streams[k].isNeeded.load(ordering: .acquiring) {
                    let filled = streams[k].filled.load(ordering: .relaxed), ahead = filled - streams[k].read.load(ordering: .relaxed)
                    if filled < streams[k].length.load(ordering: .relaxed), ahead < ringFrames - chunk - 64, ahead < least { best = k; least = ahead }
                }
                guard best >= 0 else { usleep(4000); continue }
                let generation = streams[best].generation.load(ordering: .acquiring)
                let from = streams[best].filled.load(ordering: .relaxed), count = min(chunk, streams[best].length.load(ordering: .relaxed) - from)
                let offset = streams[best].offset.load(ordering: .relaxed)
                guard count > 0, streams[best].generation.load(ordering: .acquiring) == generation else { continue }
                let ring = rings + best * ringFrames, at = from % ringFrames, first = min(count, ringFrames - at)
                Sampler.read(font.file, ring + at, first * 2, offset + from * 2)
                if first < count { Sampler.read(font.file, ring, (count - first) * 2, offset + (from + first) * 2) }
                // If the voice has moved on to another note meanwhile, its range has started over and this data is never reached.
                if streams[best].generation.load(ordering: .acquiring) == generation {
                    _ = streams[best].filled.compareExchange(expected: from, desired: from + count, ordering: .acquiringAndReleasing)
                }
            }
        }
    }
    private struct Channel {
        var preset: Int32 = -1
        var volume: Float = 100, expression: Float = 127, pan: Float = 0, wheel: Float = 0, wheelRange: Float = 2, modulation: Float = 0
        var bank: UInt8 = 0, program: UInt8 = 0, parameter: UInt16 = 0x3FFF
        var pedal = false
    }
    private struct Event { var frame: UInt64; var status: UInt8, data1: UInt8, data2: UInt8 }

    public let font: SoundFont
    private let regions: UnsafeMutablePointer<SoundFont.Region>, clips: UnsafeMutablePointer<Clip>
    private let ranges: UnsafeMutablePointer<(first: Int32, count: Int32, bank: Int32, program: Int32)>
    private let regionCount: Int
    private let memory: UnsafeMutableRawPointer, memorySize: Int, isMapped: Bool
    private let disk: Disk?
    /// For each preset and key, the regions that may sound: a slice of `choices`.
    private let slices: UnsafeMutablePointer<(first: Int32, count: Int32)>, choices: UnsafeMutablePointer<Int32>

    private let voices = UnsafeMutablePointer<Voice>.allocate(capacity: voiceCount)
    private let channels = UnsafeMutablePointer<Channel>.allocate(capacity: 16)
    private let sinc: UnsafeMutablePointer<SIMD8<Float>>
    private let scratch = UnsafeMutablePointer<Float>.allocate(capacity: 64 * 64)
    private var order: UInt64 = 0

    private let events = UnsafeMutablePointer<Event>.allocate(capacity: eventCapacity)
    private let written = Atomic<Int>(0), taken = Atomic<Int>(0), rendered = Atomic<UInt64>(0), flushTo = Atomic<Int>(0), wantsQuiet = Atomic<Bool>(false)
    private let writing = NSLock()
    private let missed = Atomic<Int>(0), sounding = Atomic<Int>(0)
    /// Frames that were due before the disk delivered them.
    public var missedFrames: Int { missed.load(ordering: .relaxed) }
    public var activeVoices: Int { sounding.load(ordering: .relaxed) }

    /// `isOffline` renders as fast as it can and may wait for the disk.
    public init(_ font: SoundFont, isOffline: Bool = false, wholeLimit: Int = Sampler.wholeLimit) throws {
        self.font = font
        let all = font.presets.flatMap(\.regions)
        regionCount = all.count
        regions = .allocate(capacity: all.count)
        regions.initialize(from: all, count: all.count)
        clips = .allocate(capacity: all.count)
        ranges = .allocate(capacity: font.presets.count)
        var first = 0
        for (k, preset) in font.presets.enumerated() {
            ranges[k] = (Int32(first), Int32(preset.regions.count), Int32(preset.bank), Int32(preset.program))
            first += preset.regions.count
        }

        slices = .allocate(capacity: font.presets.count * 128)
        var list: [Int32] = []
        for p in font.presets.indices { for key in 0..<128 {
            let own = (Int(ranges[p].first)..<Int(ranges[p].first + ranges[p].count)).filter { all[$0].keys.contains(UInt8(key)) }
            slices[p * 128 + key] = (Int32(list.count), Int32(own.count))
            list += own.map(Int32.init)
        } }
        choices = .allocate(capacity: max(1, list.count))
        choices.initialize(from: list, count: list.count)

        let poolBytes = font.poolFrames * 2
        let isStreaming = !isOffline && poolBytes > wholeLimit
        if !isStreaming {
            // Whole pool: mapped for export, read for playing so that no page is missing when it is needed.
            let page = Int(getpagesize()), start = font.poolOffset / page * page
            if isOffline {
                memorySize = font.poolOffset - start + poolBytes
                guard let map = mmap(nil, memorySize, PROT_READ, MAP_PRIVATE, font.file, off_t(start)), map != MAP_FAILED else { throw SoundFont.Problem(text: "The SoundFont cannot be read.") }
                memory = map
                isMapped = true
            } else {
                memorySize = poolBytes
                memory = .allocate(byteCount: max(2, poolBytes), alignment: 16)
                isMapped = false
                Self.read(font.file, memory, poolBytes, font.poolOffset)
            }
            let pool = (isOffline ? memory + (font.poolOffset - start) : memory).assumingMemoryBound(to: Int16.self)
            for (k, r) in all.enumerated() { clips[k] = Clip(data: pool + r.start, kept: r.end - r.start, length: r.end - r.start, offset: 0) }
        } else {
            // Openings, shared between regions that start at the same place. Looped samples must be complete.
            struct Key: Hashable { var start: Int, count: Int }
            let opening = 22_050
            var places: [Key: Int] = [:], total = 0
            let keys = all.map { r in Key(start: r.start, count: r.loops ? r.end - r.start : min(opening, r.end - r.start)) }
            for key in keys where places[key] == nil { places[key] = total; total += key.count }
            memorySize = total * 2
            memory = .allocate(byteCount: max(2, total * 2), alignment: 16)
            isMapped = false
            let openings = Array(places), file = font.file, base = font.poolOffset
            nonisolated(unsafe) let target = memory
            DispatchQueue.concurrentPerform(iterations: openings.count) { k in
                Self.read(file, target + openings[k].value * 2, openings[k].key.count * 2, base + openings[k].key.start * 2)
            }
            let kept = memory.assumingMemoryBound(to: Int16.self)
            for (k, r) in all.enumerated() { clips[k] = Clip(data: kept + places[keys[k]]!, kept: keys[k].count, length: r.end - r.start, offset: base + r.start * 2) }
        }

        voices.initialize(repeating: Voice(), count: Self.voiceCount)
        channels.initialize(repeating: Channel(), count: 16)
        channels[9].bank = 128
        scratch.initialize(repeating: 0, count: 64 * 64)

        // Eight-point windowed sinc at 512 positions between two samples.
        sinc = .allocate(capacity: 513)
        for phase in 0...512 {
            let t = Double(phase) / 512
            var taps = SIMD8<Float>(), sum = 0.0
            for k in 0..<8 {
                let x = Double(k - 3) - t
                let window = 0.42 + 0.5 * cos(.pi * x / 4.0) + 0.08 * cos(2 * .pi * x / 4.0)
                let value = (abs(x) < 1e-9 ? 1 : sin(.pi * x) / (.pi * x)) * (abs(x) < 4 ? window : 0)
                taps[k] = Float(value)
                sum += value
            }
            sinc[phase] = taps / Float(sum)
        }
        disk = isStreaming ? Disk(font) : nil
        for k in 0..<16 { choosePreset(k) }
    }

    deinit {
        disk?.stop()
        if isMapped { munmap(memory, memorySize) } else { memory.deallocate() }
        voices.deallocate(); channels.deallocate(); slices.deallocate(); choices.deallocate()
        regions.deallocate(); clips.deallocate(); ranges.deallocate(); sinc.deallocate(); scratch.deallocate(); events.deallocate()
    }

    private static func read(_ file: Int32, _ target: UnsafeMutableRawPointer, _ count: Int, _ offset: Int) {
        var done = 0
        while done < count {
            let n = pread(file, target + done, count - done, off_t(offset + done))
            // A disk that has gone away reads as silence.
            if n <= 0 { memset(target + done, 0, count - done); return }
            done += n
        }
    }

    // MARK: Events

    /// Queues a MIDI message to take effect `delay` seconds after the audio rendered so far. Call from any thread but the audio thread.
    public func send(_ status: UInt8, _ data1: UInt8, _ data2: UInt8, delay: Double = 0) {
        writing.lock(); defer { writing.unlock() }
        let at = written.load(ordering: .relaxed)
        guard at - taken.load(ordering: .acquiring) < Self.eventCapacity else { return }
        events[at % Self.eventCapacity] = Event(frame: rendered.load(ordering: .relaxed) + UInt64(max(0, delay) * Self.sampleRate), status: status, data1: data1, data2: data2)
        written.store(at + 1, ordering: .releasing)
    }

    /// Drops everything still queued and lets all notes die away.
    public func silence() {
        writing.lock(); defer { writing.unlock() }
        flushTo.store(written.load(ordering: .relaxed), ordering: .relaxed)
        wantsQuiet.store(true, ordering: .releasing)
    }

    private func choosePreset(_ channel: Int) {
        let bank = Int32(channels[channel].bank), program = Int32(channels[channel].program)
        var fallback: Int32 = -1
        for k in 0..<font.presets.count {
            if ranges[k].bank == bank, ranges[k].program == program { channels[channel].preset = Int32(k); return }
            if fallback < 0, (ranges[k].bank == 128) == (bank == 128), bank == 128 || ranges[k].program == program { fallback = Int32(k) }
        }
        channels[channel].preset = fallback
    }

    private func handle(_ e: Event) {
        let c = Int(e.status & 15)
        switch e.status & 0xF0 {
        case 0x90 where e.data2 > 0: start(c, e.data1, e.data2)
        case 0x80, 0x90:
            for k in 0..<Self.voiceCount where voices[k].isActive && voices[k].isHeld && voices[k].channel == c && voices[k].key == e.data1 {
                voices[k].isHeld = false
                if channels[c].pedal || voices[k].isCaught { voices[k].isSustained = true } else { release(k) }
            }
        case 0xB0:
            let value = Float(e.data2)
            switch e.data1 {
            case 0 where c != 9: channels[c].bank = e.data2
            case 1: channels[c].modulation = value / 127
            case 6 where channels[c].parameter == 0: channels[c].wheelRange = value
            case 7: channels[c].volume = value
            case 10: channels[c].pan = (value - 64) / 127
            case 11: channels[c].expression = value
            case 64:
                channels[c].pedal = e.data2 >= 64
                if !channels[c].pedal { for k in 0..<Self.voiceCount where voices[k].isActive && voices[k].channel == c && voices[k].isSustained && !voices[k].isHeld && !voices[k].isCaught { release(k) } }
            case 66: // Sostenuto catches the keys that are down as it goes down, and no others.
                for k in 0..<Self.voiceCount where voices[k].isActive && voices[k].channel == c {
                    if e.data2 >= 64 { if voices[k].isHeld { voices[k].isCaught = true } }
                    else if voices[k].isCaught {
                        voices[k].isCaught = false
                        if voices[k].isSustained, !voices[k].isHeld, !channels[c].pedal { release(k) }
                    }
                }
            case 100: channels[c].parameter = channels[c].parameter & 0x3F80 | UInt16(e.data2)
            case 101: channels[c].parameter = channels[c].parameter & 0x7F | UInt16(e.data2) << 7
            case 120: for k in 0..<Self.voiceCount where voices[k].isActive && voices[k].channel == c { voices[k].isFading = true }
            case 121:
                channels[c].modulation = 0; channels[c].expression = 127; channels[c].wheel = 0; channels[c].pedal = false; channels[c].parameter = 0x3FFF
                for k in 0..<Self.voiceCount where voices[k].isActive && voices[k].channel == c {
                    voices[k].isCaught = false
                    if voices[k].isSustained, !voices[k].isHeld { release(k) }
                }
            case 123...127: for k in 0..<Self.voiceCount where voices[k].isActive && voices[k].channel == c { voices[k].isHeld = false; release(k) }
            default: break
            }
        case 0xC0: channels[c].program = e.data1; choosePreset(c)
        case 0xE0: channels[c].wheel = (Float(Int(e.data2) << 7 | Int(e.data1)) - 8192) / 8192
        default: break
        }
    }

    // MARK: Voices

    private func release(_ k: Int) {
        guard !voices[k].isReleased else { return }
        voices[k].levelAtRelease = Self.volumeLevel(voices[k].region.pointee.volume, voices[k].age, voices[k].holdScale, voices[k].decayScale)
        voices[k].modulationAtRelease = Self.modulationLevel(voices[k].region.pointee.modulation, voices[k].age, voices[k].modulationHoldScale, voices[k].modulationDecayScale)
        voices[k].isReleased = true
        voices[k].isSustained = false
        voices[k].isCaught = false
        voices[k].releasedAt = voices[k].age
    }

    private func start(_ c: Int, _ key: UInt8, _ velocity: UInt8) {
        guard channels[c].preset >= 0 else { return }
        // Striking a key again damps what it was still sounding.
        for k in 0..<Self.voiceCount where voices[k].isActive && voices[k].channel == c && voices[k].key == key && !voices[k].isReleased { voices[k].isHeld = false; release(k) }
        let slice = slices[Int(channels[c].preset) * 128 + Int(key & 127)]
        order += 1
        for n in Int(slice.first)..<Int(slice.first + slice.count) {
            let i = Int(choices[n]), r = regions + i
            guard r.pointee.velocities.contains(velocity) else { continue }
            if r.pointee.exclusiveClass != 0 {
                for k in 0..<Self.voiceCount where voices[k].isActive && voices[k].channel == c && voices[k].exclusive == Int32(r.pointee.exclusiveClass) && voices[k].order != order { voices[k].isFading = true }
            }
            guard let k = freeVoice() else { return }
            let playedKey = Float(r.pointee.fixedKey ?? Int(key)), played = Float(max(1, r.pointee.fixedVelocity ?? Int(velocity)))
            var v = Voice()
            v.isActive = true; v.isHeld = true
            v.channel = UInt8(c); v.key = key; v.exclusive = Int32(r.pointee.exclusiveClass)
            v.region = UnsafePointer(r)
            v.clip = clips[i]
            v.pitch = (playedKey - r.pointee.rootKey) * r.pointee.keyScale + r.pointee.cents
            // Loudness goes with the square of velocity, as the format defines.
            v.gain = pow(10, -r.pointee.attenuation / 20) * (played / 127) * (played / 127)
            v.loudness = v.gain
            v.holdScale = pow(2, (60 - playedKey) * r.pointee.volume.keyToHold / 1200); v.decayScale = pow(2, (60 - playedKey) * r.pointee.volume.keyToDecay / 1200)
            v.modulationHoldScale = pow(2, (60 - playedKey) * r.pointee.modulation.keyToHold / 1200); v.modulationDecayScale = pow(2, (60 - playedKey) * r.pointee.modulation.keyToDecay / 1200)
            v.order = order
            voices[k] = v
            guard let streams = disk?.streams else { continue }
            streams[k].isNeeded.store(false, ordering: .relaxed)
            streams[k].generation.wrappingAdd(1, ordering: .acquiringAndReleasing)
            if v.clip.kept < v.clip.length {
                streams[k].read.store(0, ordering: .relaxed)
                streams[k].filled.store(v.clip.kept, ordering: .relaxed)
                streams[k].offset.store(v.clip.offset, ordering: .relaxed)
                streams[k].length.store(v.clip.length, ordering: .relaxed)
                streams[k].isNeeded.store(true, ordering: .releasing)
            }
        }
    }

    private func freeVoice() -> Int? {
        var free: Int?, active = 0, quietest = -1, least = Float.greatestFiniteMagnitude
        for k in 0..<Self.voiceCount {
            if !voices[k].isActive { free = free ?? k; continue }
            active += 1
            if !voices[k].isFading, voices[k].order != order, voices[k].loudness < least { least = voices[k].loudness; quietest = k }
        }
        if active > Self.comfortable, quietest >= 0 { voices[quietest].isFading = true }
        return free
    }

    private static func volumeLevel(_ e: SoundFont.Envelope, _ age: Float, _ hold: Float, _ decay: Float) -> Float {
        var t = age - e.delay
        if t < 0 { return 0 }
        if t < e.attack { return t / e.attack }
        t -= e.attack + e.hold * hold
        if t <= 0 || e.sustain <= 0 { return 1 }
        // The decay time covers a fall of 100 dB.
        return pow(10, -min(e.sustain, 100 * t / max(0.001, e.decay * decay)) / 20)
    }
    private static func modulationLevel(_ e: SoundFont.Envelope, _ age: Float, _ hold: Float, _ decay: Float) -> Float {
        var t = age - e.delay
        if t < 0 { return 0 }
        if t < e.attack { return t / e.attack }
        t -= e.attack + e.hold * hold
        return t <= 0 ? 1 : 1 - min(e.sustain, t / max(0.001, e.decay * decay))
    }

    // MARK: Rendering

    /// Fills two buffers. Audio thread only.
    public func render(_ frames: Int, _ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>) {
        left.update(repeating: 0, count: frames)
        right.update(repeating: 0, count: frames)
        if wantsQuiet.exchange(false, ordering: .acquiringAndReleasing) {
            taken.store(max(taken.load(ordering: .relaxed), flushTo.load(ordering: .relaxed)), ordering: .releasing)
            for c in 0..<16 { channels[c].pedal = false }
            for k in 0..<Self.voiceCount where voices[k].isActive { voices[k].isHeld = false; release(k) }
        }
        let begin = rendered.load(ordering: .relaxed)
        var done = 0
        while done < frames {
            var count = min(Self.block, frames - done)
            let available = written.load(ordering: .acquiring)
            var next = taken.load(ordering: .relaxed)
            while next < available {
                let event = events[next % Self.eventCapacity], now = begin + UInt64(done)
                if event.frame > now { count = min(count, Int(min(UInt64(count), event.frame - now))); break }
                handle(event)
                next += 1
            }
            taken.store(next, ordering: .releasing)
            for k in 0..<Self.voiceCount where voices[k].isActive { mix(k, count, left + done, right + done) }
            done += count
        }
        var active = 0
        for k in 0..<Self.voiceCount where voices[k].isActive { active += 1 }
        sounding.store(active, ordering: .relaxed)
        rendered.store(begin + UInt64(frames), ordering: .releasing)
    }

    private func finish(_ k: Int) {
        voices[k].isActive = false
        disk?.streams[k].isNeeded.store(false, ordering: .releasing)
    }

    private func mix(_ k: Int, _ count: Int, _ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>) {
        let v = voices + k, r = v.pointee.region!, c = channels + Int(v.pointee.channel)
        let seconds = Float(count) / Float(Self.sampleRate)
        v.pointee.age += seconds
        let age = v.pointee.age

        // Envelopes and modulation, once for each short block.
        var level: Float, bend: Float
        if v.pointee.isReleased {
            let t = age - v.pointee.releasedAt
            level = v.pointee.levelAtRelease * pow(10, -100 * t / max(0.008, r.pointee.volume.release) / 20)
            bend = v.pointee.modulationAtRelease * max(0, 1 - t / max(0.001, r.pointee.modulation.release))
        } else {
            level = Self.volumeLevel(r.pointee.volume, age, v.pointee.holdScale, v.pointee.decayScale)
            bend = Self.modulationLevel(r.pointee.modulation, age, v.pointee.modulationHoldScale, v.pointee.modulationDecayScale)
        }
        if v.pointee.isFading { v.pointee.fade -= seconds / 0.012 }
        let channelGain = c.pointee.volume * c.pointee.volume * c.pointee.expression * c.pointee.expression / (127 * 127 * 127 * 127)
        var cents = v.pointee.pitch + c.pointee.wheel * c.pointee.wheelRange * 100 + bend * r.pointee.envelopeToPitch
        let vibrato = r.pointee.vibratoToPitch + 50 * c.pointee.modulation
        if vibrato != 0, age > r.pointee.vibratoDelay { cents += vibrato * sin(2 * .pi * r.pointee.vibratoRate * (age - r.pointee.vibratoDelay)) }
        let wave = age > r.pointee.lfoDelay ? sin(2 * .pi * r.pointee.lfoRate * (age - r.pointee.lfoDelay)) : 0
        cents += r.pointee.lfoToPitch * wave
        if r.pointee.lfoToVolume != 0 { level *= pow(10, r.pointee.lfoToVolume * wave / 20) }
        let gain = v.pointee.gain * level * channelGain * max(0, v.pointee.fade)
        v.pointee.loudness = v.pointee.isReleased ? gain * 0.5 : gain
        let pan = min(0.5, max(-0.5, r.pointee.pan + c.pointee.pan)) + 0.5
        let toLeft = gain * cos(pan * .pi / 2), toRight = gain * sin(pan * .pi / 2)

        let step = min(60, Double(r.pointee.rate) / Self.sampleRate * Double(pow(2, cents / 1200)))
        let loops = r.pointee.loops && !(r.pointee.loopsUntilRelease && v.pointee.isReleased)
        let loopStart = r.pointee.loopStart - r.pointee.start, loopLength = r.pointee.loopEnd - r.pointee.loopStart
        if loops, v.pointee.position >= Double(loopStart + loopLength) { v.pointee.position -= Double(((Int(v.pointee.position) - loopStart) / loopLength) * loopLength) }
        let position = v.pointee.position, first = Int(position) - 3
        let needed = min(64 * 64, Int(position + step * Double(count)) - first + 6)
        if !loops, Int(position) >= v.pointee.clip.length { finish(k); return }

        fetch(k, first, needed, loops ? loopStart : -1, loopLength)

        // Eight points around each position, with the volume sliding from its last value.
        var l = v.pointee.lastLeft, rr = v.pointee.lastRight
        if age <= seconds * 1.5, r.pointee.volume.attack <= 0.002, r.pointee.volume.delay == 0 { l = toLeft; rr = toRight }
        let dl = (toLeft - l) / Float(count), dr = (toRight - rr) / Float(count)
        var at = position - Double(first)
        let raw = UnsafeRawPointer(scratch)
        let isFiltered = r.pointee.cutoff < 13_500 || r.pointee.envelopeToCutoff != 0 || r.pointee.lfoToCutoff != 0
        var b0: Float = 1, b1: Float = 0, a1: Float = 0, a2: Float = 0
        if isFiltered {
            let corner = min(20_000, 8.176 * pow(2, min(13_500, max(1500, r.pointee.cutoff + bend * r.pointee.envelopeToCutoff + wave * r.pointee.lfoToCutoff)) / 1200))
            let w = 2 * Float.pi * corner / Float(Self.sampleRate), q = max(0.5, pow(10, (r.pointee.resonance - 3.01) / 20)), alpha = sin(w) / (2 * q), a0 = 1 + alpha
            b1 = (1 - cos(w)) / a0; b0 = b1 / 2; a1 = -2 * cos(w) / a0; a2 = (1 - alpha) / a0
        }
        for i in 0..<count {
            let (whole, index, t) = Self.place(at)
            let taps = sinc[index] + (sinc[index + 1] - sinc[index]) * t
            var value = (raw.loadUnaligned(fromByteOffset: (whole - 3) * 4, as: SIMD8<Float>.self) * taps).sum()
            if isFiltered {
                let out = b0 * value + v.pointee.z1
                v.pointee.z1 = b1 * value - a1 * out + v.pointee.z2
                v.pointee.z2 = b0 * value - a2 * out
                value = out
            }
            l += dl; rr += dr
            left[i] += value * l
            right[i] += value * rr
            at += step
        }
        v.pointee.lastLeft = toLeft; v.pointee.lastRight = toRight
        v.pointee.position = position + step * Double(count)
        if v.pointee.clip.kept < v.pointee.clip.length { disk?.streams[k].read.store(max(0, Int(v.pointee.position) - 4), ordering: .releasing) }
        if v.pointee.fade <= 0 || (v.pointee.isReleased && level < 0.00003) || (r.pointee.volume.sustain >= 100 && level < 0.00003 && age > r.pointee.volume.delay + r.pointee.volume.attack + 0.01) { finish(k) }
    }

    /// The sample before a position, the entry of `sinc` for the way to the next one, and how far it is to the entry after that.
    /// Just below a whole number that way rounds up to 1, which is still the last entry and not one past it.
    @inline(__always) static func place(_ at: Double) -> (whole: Int, index: Int, t: Float) {
        let whole = Int(at), phase = Float(at - Double(whole)) * 512, index = min(511, Int(phase))
        return (whole, index, phase - Float(index))
    }

    /// Copies samples into the scratch buffer from memory or from the voice's ring.
    @inline(__always) private func fetch(_ k: Int, _ first: Int, _ count: Int, _ loopStart: Int, _ loopLength: Int) {
        let clip = voices[k].clip, scale: Float = 1 / 32_768
        if loopStart >= 0 {
            let end = loopStart + loopLength
            for i in 0..<count {
                var f = first + i
                if f >= end { f = loopStart + (f - loopStart) % loopLength }
                scratch[i] = f < 0 ? 0 : Float(clip.data[f]) * scale
            }
            return
        }
        if first >= 0, first + count <= clip.kept {
            for i in 0..<count { scratch[i] = Float(clip.data[first + i]) * scale }
            return
        }
        // Only a streamed clip is longer than what is kept.
        let ring = disk.map { $0.rings + k * Self.ringFrames }, filled = disk?.streams[k].filled.load(ordering: .acquiring) ?? 0
        var late = 0
        for i in 0..<count {
            let f = first + i
            if f < 0 || f >= clip.length { scratch[i] = 0 }
            else if f < clip.kept { scratch[i] = Float(clip.data[f]) * scale }
            else if let ring, f < filled { scratch[i] = Float(ring[f % Self.ringFrames]) * scale }
            else { scratch[i] = 0; late += 1 }
        }
        if late > 0 { missed.wrappingAdd(late, ordering: .relaxed) }
    }
}
