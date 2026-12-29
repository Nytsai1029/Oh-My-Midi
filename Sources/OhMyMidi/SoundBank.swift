import AudioToolbox
import AVFoundation
import OMMCore
import OMMSound

struct SoundBank: Hashable, Identifiable {
    var name: String
    var url: URL
    var id: URL { url }

    static let system = SoundBank(name: "Apple General MIDI",
                                  url: URL(fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls"))

    static let extensions = ["sf2", "dls"]
    private static func isBank(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }
    private static func isFolder(_ url: URL) -> Bool { (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    private static func banks(_ files: [URL]) -> [SoundBank] {
        files.filter(isBank).sorted { $0.lastPathComponent < $1.lastPathComponent }.map { SoundBank(name: $0.deletingPathExtension().lastPathComponent, url: $0) }
    }

    /// The system bank plus any SoundFonts in the usual audio folders.
    static func installed() -> [SoundBank] {
        let folders = [FileManager.SearchPathDomainMask.userDomainMask, .localDomainMask].flatMap {
            FileManager.default.urls(for: .libraryDirectory, in: $0).map { $0.appending(path: "Audio/Sounds/Banks") }
        }
        return [system] + banks(folders.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] })
    }

    /// Whether a file is a SoundFont, or a folder that may hold some.
    static func mayHold(_ url: URL) -> Bool { isBank(url) || isFolder(url) }
    /// The SoundFonts among these files, and at any depth in these folders. Large folders take a while.
    static func found(in places: [URL]) -> [SoundBank] {
        banks(places.flatMap { place -> [URL] in
            guard isFolder(place) else { return [place] }
            let inside = FileManager.default.enumerator(at: place, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
            // By path, because the enumerator spells some folders its own way.
            return inside?.compactMap { ($0 as? URL).map { URL(fileURLWithPath: $0.path) } } ?? []
        })
    }
}

/// Plays through the chosen bank, and through Apple's General MIDI bank for any part the chosen one lacks.
///
/// SoundFonts go to `Sampler`. Apple's sampler cannot stream fonts of several gigabytes: its readers stall and notes go silent.
final class Synth {
    private var general = Synth.inTurn(Synth.makeUnit)
    private var fontUnit: AVAudioUnitMIDIInstrument?
    private var sampler: Sampler?, samplerURL: URL?, samplerNode: AVAudioSourceNode?
    private var usesFont = [Bool](repeating: false, count: 16)
    let output = AVAudioMixerNode()
    /// Gives every part to the chosen font, even parts it has no instrument for.
    var fontForAll = false
    private let isOffline: Bool

    init(isOffline: Bool = false) { self.isOffline = isOffline }

    private static let turn = NSLock()
    /// Apple's units share state between engines. When two are made, started, loaded or stopped at the same moment, as when a film
    /// starts while the player changes its sound, they abort the app.
    static func inTurn<T>(_ body: () throws -> T) rethrows -> T {
        turn.lock(); defer { turn.unlock() }
        return try body()
    }

    private static func makeUnit() -> AVAudioUnitMIDIInstrument {
        AVAudioUnitMIDIInstrument(audioComponentDescription: AudioComponentDescription(
            componentType: kAudioUnitType_MusicDevice, componentSubType: kAudioUnitSubType_MIDISynth,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
    }

    private static func set(_ bank: URL, on unit: AVAudioUnitMIDIInstrument) {
        var url = bank as CFURL
        AudioUnitSetProperty(unit.audioUnit, AudioUnitPropertyID(kMusicDeviceProperty_SoundBankURL), AudioUnitScope(kAudioUnitScope_Global), 0,
                             &url, UInt32(MemoryLayout<CFURL>.size))
    }

    /// Builds fresh units with the engine stopped. A running Apple unit accepts a new bank but goes on playing the old one,
    /// and one whose engine has been restarted forgets its bank. Throws when the bank cannot be read; the General MIDI bank then plays alone.
    func load(_ bank: SoundBank, in engine: AVAudioEngine, format: AVAudioFormat? = nil) throws {
        precondition(!engine.isRunning)
        if output.engine == nil { engine.attach(output) }
        Self.inTurn {
            if general.engine != nil { engine.detach(general) }
            general = Self.makeUnit()
            engine.attach(general)
            engine.connect(general, to: output, fromBus: 0, toBus: 0, format: format)
            Self.set(SoundBank.system.url, on: general)
            if let fontUnit { engine.detach(fontUnit) }
        }
        if let samplerNode { engine.detach(samplerNode) }
        fontUnit = nil
        samplerNode = nil
        if samplerURL != bank.url { sampler = nil; samplerURL = nil }
        guard bank != .system else { return }

        if bank.url.pathExtension.lowercased() == "sf2" {
            // Kept when only the engine changes, since a big font takes a moment to read.
            let sampler = try sampler ?? Sampler(SoundFont(url: bank.url), isOffline: isOffline)
            self.sampler = sampler
            samplerURL = bank.url
            let stereo = AVAudioFormat(standardFormatWithSampleRate: Sampler.sampleRate, channels: 2)!
            let node = AVAudioSourceNode(format: stereo) { _, _, frames, list in
                let buffers = UnsafeMutableAudioBufferListPointer(list)
                sampler.render(Int(frames), buffers[0].mData!.assumingMemoryBound(to: Float.self), buffers[1].mData!.assumingMemoryBound(to: Float.self))
                return noErr
            }
            engine.attach(node)
            engine.connect(node, to: output, fromBus: 0, toBus: 1, format: stereo)
            samplerNode = node
        } else {
            fontUnit = Self.inTurn {
                let unit = Self.makeUnit()
                engine.attach(unit)
                engine.connect(unit, to: output, fromBus: 0, toBus: 1, format: format)
                Self.set(bank.url, on: unit)
                return unit
            }
        }
    }

    /// The program the font should use for a part, or nil when the part belongs to the General MIDI bank.
    func fontProgram(for wanted: UInt8, channel: UInt8) -> UInt8? {
        if fontUnit != nil { return wanted }
        guard let presets = sampler?.font.presets else { return nil }
        if channel == 9 { return presets.contains { $0.bank == 128 } ? 0 : nil }
        let programs = presets.filter { $0.bank != 128 }.map { UInt8(clamping: $0.program) }
        if programs.contains(wanted) { return wanted }
        // A font with one piano stands in for the whole piano family.
        if wanted < 8, let piano = programs.filter({ $0 < 8 }).min() { return piano }
        return fontForAll ? programs.min() : nil
    }

    /// Frames that came too late from the disk, and voices sounding now.
    var samplerState: (missed: Int, voices: Int)? { sampler.map { ($0.missedFrames, $0.activeVoices) } }

    /// Apple's units load samples only for programs announced while preloading is on. Call with the engine running.
    func preload(_ programs: [(channel: UInt8, program: UInt8)]) {
        func setPreload(_ on: UInt32) {
            var on = on
            for unit in [general, fontUnit].compactMap({ $0 }) {
                AudioUnitSetProperty(unit.audioUnit, AudioUnitPropertyID(kAUMIDISynthProperty_EnablePreload), AudioUnitScope(kAudioUnitScope_Global), 0, &on, 4)
            }
        }
        Self.inTurn {
            setPreload(1)
            for item in programs { send(0xC0 | item.channel, item.program, 0) }
            setPreload(0)
        }
        for item in programs { send(0xC0 | item.channel, item.program, 0) }
    }

    /// `delay` is in seconds from the audio rendered so far.
    func send(_ status: UInt8, _ data1: UInt8, _ data2: UInt8, delay: Double = 0) {
        let channel = status & 0x0F
        func post(_ unit: AVAudioUnitMIDIInstrument, _ data1: UInt8) {
            // Counted in the unit's own frames, which need not be the engine's.
            MusicDeviceMIDIEvent(unit.audioUnit, UInt32(status), UInt32(data1), UInt32(data2), UInt32(max(0, delay) * unit.outputFormat(forBus: 0).sampleRate))
        }
        func toFont(_ data1: UInt8) {
            if let sampler { sampler.send(status, data1, data2, delay: delay) } else if let fontUnit { post(fontUnit, data1) }
        }
        switch status & 0xF0 {
        case 0xC0:
            if let program = fontProgram(for: data1, channel: channel) {
                usesFont[Int(channel)] = true
                toFont(program)
            } else {
                usesFont[Int(channel)] = false
                post(general, channel == 9 ? 0 : data1)
            }
        case 0x90 where data2 > 0:
            if usesFont[Int(channel)] { toFont(data1) } else { post(general, data1) }
        default: // Releases and controllers reach both, so nothing hangs when a part changes hands.
            post(general, data1)
            toFont(data1)
        }
    }

    func silence() {
        sampler?.silence()
        for channel in UInt8(0)..<16 {
            send(0xB0 | channel, 64, 0)
            send(0xB0 | channel, 123, 0)
        }
    }
}

struct PlayEvent {
    var time: Double
    var status: UInt8, data1: UInt8, data2: UInt8
    var track: Int
    var isNoteOn: Bool { status & 0xF0 == 0x90 && data2 > 0 }

    static func list(for song: Song) -> [PlayEvent] {
        var events = song.events.map { PlayEvent(time: $0.time, status: $0.status, data1: $0.data1, data2: $0.data2, track: $0.track) }
        for note in song.notes {
            events.append(PlayEvent(time: note.start, status: 0x90 | note.channel, data1: note.pitch, data2: note.velocity, track: note.track))
            events.append(PlayEvent(time: note.end, status: 0x80 | note.channel, data1: note.pitch, data2: 0, track: note.track))
        }
        // Releases go first at equal times so that a repeated note is not cut by its predecessor.
        func rank(_ e: PlayEvent) -> Int { e.status & 0xF0 == 0x80 ? 0 : e.isNoteOn ? 2 : 1 }
        return events.sorted { ($0.time, rank($0)) < ($1.time, rank($1)) }
    }

    static func programs(of song: Song) -> [(channel: UInt8, program: UInt8)] {
        var seen: Set<Int> = []
        var result = song.tracks.map { (channel: $0.channel, program: $0.program) }
        result += song.events.filter { $0.kind == 0xC0 }.map { (channel: $0.channel, program: $0.data1) }
        return result.filter { seen.insert(Int($0.channel) * 128 + Int($0.program)).inserted }
    }
}
