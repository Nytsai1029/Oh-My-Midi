import AudioToolbox
import AVFoundation
import OMMCore

struct SoundBank: Hashable, Identifiable {
    var name: String
    var url: URL
    var id: URL { url }

    static let system = SoundBank(name: "Apple General MIDI",
                                  url: URL(fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls"))

    /// The system bank plus any SoundFonts in the usual audio folders.
    static func installed() -> [SoundBank] {
        let folders = [FileManager.SearchPathDomainMask.userDomainMask, .localDomainMask].flatMap {
            FileManager.default.urls(for: .libraryDirectory, in: $0).map { $0.appending(path: "Audio/Sounds/Banks") }
        }
        let files = folders.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
        return [system] + files.filter { ["sf2", "dls"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { SoundBank(name: $0.deletingPathExtension().lastPathComponent, url: $0) }
    }

    struct Contents { var programs: Set<UInt8> = [], hasDrums = false }

    /// What a SoundFont offers. Nil means "assume everything", as for the system bank.
    func contents() -> Contents? {
        guard url.pathExtension.lowercased() == "sf2", let data = try? Data(contentsOf: url, options: .alwaysMapped),
              let header = data.range(of: Data("phdr".utf8), options: .backwards) else { return nil }
        func u16(_ at: Int) -> Int { Int(data[at]) | Int(data[at + 1]) << 8 }
        let start = header.upperBound + 4
        let length = u16(header.upperBound) | u16(header.upperBound + 2) << 16
        var contents = Contents()
        // The last record is a terminator.
        for record in 0..<max(0, length / 38 - 1) {
            let at = start + record * 38
            guard at + 24 <= data.count else { break }
            if u16(at + 22) == 128 { contents.hasDrums = true } else { contents.programs.insert(UInt8(min(127, u16(at + 20)))) }
        }
        return contents.programs.isEmpty && !contents.hasDrums ? nil : contents
    }
}

/// Plays through the chosen bank, and through Apple's General MIDI bank for any part the chosen one lacks.
final class Synth {
    private var general = Synth.makeUnit()
    private var font: AVAudioUnitMIDIInstrument?
    private var contents: SoundBank.Contents?
    private var usesFont = [Bool](repeating: false, count: 16)
    let output = AVAudioMixerNode()
    /// Gives every part to the chosen font, even parts it has no instrument for.
    var fontForAll = false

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

    /// Builds fresh units with the engine stopped. A running unit accepts a new bank but goes on playing the old one,
    /// and a unit whose engine has been restarted forgets its bank.
    func load(_ bank: SoundBank, in engine: AVAudioEngine, format: AVAudioFormat? = nil) {
        precondition(!engine.isRunning)
        if output.engine == nil { engine.attach(output) }
        if general.engine != nil { engine.detach(general) }
        general = Self.makeUnit()
        engine.attach(general)
        engine.connect(general, to: output, fromBus: 0, toBus: 0, format: format)
        Self.set(SoundBank.system.url, on: general)
        if let font { engine.detach(font) }
        font = nil
        contents = nil
        guard bank != .system else { return }
        let unit = Self.makeUnit()
        engine.attach(unit)
        engine.connect(unit, to: output, fromBus: 0, toBus: 1, format: format)
        Self.set(bank.url, on: unit)
        contents = bank.contents()
        font = unit
    }

    /// The program the font should use for a part, or nil when the part belongs to the General MIDI bank.
    func fontProgram(for wanted: UInt8, channel: UInt8) -> UInt8? {
        guard font != nil else { return nil }
        guard let contents else { return wanted }
        if channel == 9 { return contents.hasDrums ? 0 : nil }
        if contents.programs.contains(wanted) { return wanted }
        // A font with one piano stands in for the whole piano family.
        if wanted < 8, let piano = contents.programs.filter({ $0 < 8 }).min() { return piano }
        return fontForAll ? contents.programs.min() : nil
    }

    /// Samples load only for programs announced while preloading is on. Call with the engine running.
    func preload(_ programs: [(channel: UInt8, program: UInt8)]) {
        func setPreload(_ on: UInt32) {
            var on = on
            for unit in [general, font].compactMap({ $0 }) {
                AudioUnitSetProperty(unit.audioUnit, AudioUnitPropertyID(kAUMIDISynthProperty_EnablePreload), AudioUnitScope(kAudioUnitScope_Global), 0, &on, 4)
            }
        }
        setPreload(1)
        for item in programs { send(0xC0 | item.channel, item.program, 0) }
        setPreload(0)
        for item in programs { send(0xC0 | item.channel, item.program, 0) }
    }

    func send(_ status: UInt8, _ data1: UInt8, _ data2: UInt8, offset: UInt32 = 0) {
        let channel = status & 0x0F
        func post(_ unit: AVAudioUnitMIDIInstrument?, _ data1: UInt8) {
            if let unit { MusicDeviceMIDIEvent(unit.audioUnit, UInt32(status), UInt32(data1), UInt32(data2), offset) }
        }
        switch status & 0xF0 {
        case 0xC0:
            if let program = fontProgram(for: data1, channel: channel) {
                usesFont[Int(channel)] = true
                post(font, program)
            } else {
                usesFont[Int(channel)] = false
                post(general, channel == 9 ? 0 : data1)
            }
        case 0x90 where data2 > 0: post(usesFont[Int(channel)] ? font : general, data1)
        default: // Releases and controllers reach both, so nothing hangs when a part changes hands.
            post(general, data1)
            post(font, data1)
        }
    }

    func silence() {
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
