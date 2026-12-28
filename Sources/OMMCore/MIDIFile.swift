import Foundation

public enum MIDIFileError: LocalizedError {
    case notMIDI
    case empty

    public var errorDescription: String? {
        switch self {
        case .notMIDI: "This isn't a Standard MIDI File."
        case .empty: "This MIDI file has no notes."
        }
    }
}

public enum MIDIFile {
    public static func load(_ url: URL) throws -> Song {
        try parse(Data(contentsOf: url), fallbackTitle: url.deletingPathExtension().lastPathComponent)
    }

    public static func parse(_ data: Data, fallbackTitle: String = "Untitled") throws -> Song {
        var reader = Reader(bytes: [UInt8](data))
        // RIFF-wrapped files (.rmi) carry a plain SMF further in.
        guard let header = reader.find("MThd") else { throw MIDIFileError.notMIDI }
        reader.position = header + 4
        let headerLength = Int(reader.u32())
        let bodyStart = reader.position
        let format = Int(reader.u16())
        _ = reader.u16()
        let division = Int(reader.u16())
        reader.position = bodyStart + headerLength

        var ticksPerQuarter = division
        var fixedTempo: Int?
        if division & 0x8000 != 0 {
            let framesPerSecond = 256 - (division >> 8)
            ticksPerQuarter = max(1, framesPerSecond * (division & 0xFF))
            fixedTempo = 1_000_000
        }

        var chunks: [Range<Int>] = []
        while reader.remaining >= 8 {
            let tag = reader.tag()
            let length = Int(reader.u32())
            let end = min(reader.bytes.count, reader.position + length)
            if tag == "MTrk" {
                chunks.append(reader.position..<max(reader.position, end))
            }
            reader.position = end
        }
        var parts = [RawFile](repeating: RawFile(), count: chunks.count)
        parts.withUnsafeMutableBufferPointer { parts in
            let base = parts.baseAddress
            inParallel(chunks.count, run: 1) { range in for chunk in range { base![chunk] = parseTrack(reader, chunks[chunk], chunk: chunk) } }
        }
        var raw = RawFile()
        for part in parts { raw.add(part) }
        guard !raw.notes.isEmpty else { throw MIDIFileError.empty }

        if let fixedTempo { raw.tempos = [(0, fixedTempo)] }
        let tempo = TempoMap(ticksPerQuarter: ticksPerQuarter, tempoEvents: raw.tempos, meterEvents: raw.meters)

        var trackIDs: [Int: Int] = [:]
        var tracks: [Track] = []
        let keys = Set(parts.flatMap { part in Set(part.notes.lazy.map(\.key)) }).sorted()
        for key in keys {
            let chunk = key / 16, channel = UInt8(key % 16)
            let sharesChunk = keys.contains { $0 / 16 == chunk && $0 != key }
            let program = raw.programs[key] ?? raw.programs.first { $0.key % 16 == Int(channel) }?.value ?? 0
            var name = raw.names[chunk]?.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)) ?? ""
            if name.isEmpty || sharesChunk || format == 0 {
                name = channel == 9 ? "Drums" : GeneralMIDI.name(program)
            }
            trackIDs[key] = tracks.count
            tracks.append(Track(id: tracks.count, name: name, channel: channel, program: program))
        }

        let notes = raw.notes.parallelMap { note in
            let start = tempo.seconds(atTick: note.start)
            return Note(id: 0, pitch: note.pitch, velocity: note.velocity, channel: UInt8(note.key % 16), track: trackIDs[note.key] ?? 0,
                        start: start, end: max(start + 0.02, tempo.seconds(atTick: note.end)))
        }
        let events = raw.events.parallelMap { event in
            ControlEvent(time: tempo.seconds(atTick: event.tick), status: event.status, data1: event.data1, data2: event.data2,
                         track: trackIDs[event.key] ?? -1)
        }
        let title = raw.names[0].flatMap { name in
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            let usable = trimmed.count > 2 && chunks.count > 1 && parts[0].notes.isEmpty
            return usable ? trimmed : nil
        }
        return Song(
            title: title ?? fallbackTitle,
            notes: notes, tracks: tracks, tempo: tempo, events: events,
            lyrics: raw.lyrics.map { TextEvent(time: tempo.seconds(atTick: $0.tick), text: $0.text) }.sorted { $0.time < $1.time },
            markers: raw.markers.map { TextEvent(time: tempo.seconds(atTick: $0.tick), text: $0.text) }.sorted { $0.time < $1.time }
        )
    }

    private struct RawFile {
        var notes: [(key: Int, pitch: UInt8, velocity: UInt8, start: Int, end: Int)] = []
        var events: [(key: Int, tick: Int, status: UInt8, data1: UInt8, data2: UInt8)] = []
        var tempos: [(tick: Int, microseconds: Int)] = []
        var meters: [(tick: Int, numerator: Int, denominator: Int)] = []
        var names: [Int: String] = [:]
        var programs: [Int: UInt8] = [:]
        var lyrics: [(tick: Int, text: String)] = []
        var markers: [(tick: Int, text: String)] = []

        /// Appends what a later track holds. Tracks never share a key.
        mutating func add(_ other: RawFile) {
            notes += other.notes
            events += other.events
            tempos += other.tempos
            meters += other.meters
            lyrics += other.lyrics
            markers += other.markers
            names.merge(other.names) { first, _ in first }
            programs.merge(other.programs) { first, _ in first }
        }
    }

    private static func parseTrack(_ whole: Reader, _ range: Range<Int>, chunk: Int) -> RawFile {
        var reader = whole, raw = RawFile()
        reader.position = range.lowerBound
        let end = range.upperBound
        var tick = 0
        var running: UInt8 = 0
        // Notes that are down, first struck first released, for each channel and pitch.
        var held = [[(tick: Int, velocity: UInt8)]](repeating: [], count: 2048)

        func close(_ slot: Int, at tick: Int) {
            guard !held[slot].isEmpty else { return }
            let on = held[slot].removeFirst()
            raw.notes.append((chunk * 16 + slot / 128, UInt8(slot % 128), on.velocity, on.tick, max(on.tick + 1, tick)))
        }

        while reader.position < end {
            tick += reader.varLength()
            guard reader.position < end else { break }
            var status = reader.bytes[reader.position]
            if status >= 0x80 { reader.position += 1 } else { status = running }
            guard status >= 0x80 else { reader.position += 1; continue }

            switch status {
            case 0xFF:
                let type = reader.u8()
                let length = reader.varLength()
                let payload = reader.take(length, limit: end)
                switch type {
                case 0x51 where payload.count >= 3:
                    raw.tempos.append((tick, Int(payload[0]) << 16 | Int(payload[1]) << 8 | Int(payload[2])))
                case 0x58 where payload.count >= 2:
                    raw.meters.append((tick, Int(payload[0]), 1 << min(6, Int(payload[1]))))
                case 0x03: if raw.names[chunk] == nil { raw.names[chunk] = text(payload) }
                case 0x05: raw.lyrics.append((tick, text(payload)))
                case 0x06: raw.markers.append((tick, text(payload)))
                case 0x2F: reader.position = end
                default: break
                }
            case 0xF0, 0xF7:
                _ = reader.take(reader.varLength(), limit: end)
            case 0xF1...0xFE:
                break
            default:
                running = status
                let channel = Int(status & 0x0F)
                let kind = status & 0xF0
                let data1 = reader.u8() & 0x7F
                let data2 = (kind == 0xC0 || kind == 0xD0) ? 0 : reader.u8() & 0x7F
                let slot = channel * 128 + Int(data1)
                switch kind {
                case 0x90 where data2 > 0: held[slot].append((tick, data2))
                case 0x80, 0x90: close(slot, at: tick)
                default:
                    if kind == 0xC0, raw.programs[chunk * 16 + channel] == nil { raw.programs[chunk * 16 + channel] = data1 }
                    raw.events.append((chunk * 16 + channel, tick, status, data1, data2))
                }
            }
        }
        for slot in held.indices { while !held[slot].isEmpty { close(slot, at: tick) } }
        return raw
    }

    private static func text(_ bytes: [UInt8]) -> String {
        if let utf8 = String(bytes: bytes, encoding: .utf8) { return utf8 }
        let data = Data(bytes)
        var converted: NSString?
        let encoding = NSString.stringEncoding(for: data, encodingOptions: nil, convertedString: &converted, usedLossyConversion: nil)
        if encoding != 0, let converted { return converted as String }
        return String(bytes: bytes, encoding: .isoLatin1) ?? ""
    }

    private struct Reader {
        let bytes: [UInt8]
        var position = 0
        var remaining: Int { bytes.count - position }

        func find(_ tag: String) -> Int? {
            let pattern = Array(tag.utf8)
            guard bytes.count >= 14 else { return nil }
            return (0..<min(bytes.count - 13, 256)).first { Array(bytes[$0..<$0 + 4]) == pattern }
        }
        mutating func u8() -> UInt8 {
            guard position < bytes.count else { return 0 }
            defer { position += 1 }
            return bytes[position]
        }
        mutating func u16() -> UInt16 { UInt16(u8()) << 8 | UInt16(u8()) }
        mutating func u32() -> UInt32 { UInt32(u16()) << 16 | UInt32(u16()) }
        mutating func tag() -> String { String(decoding: [u8(), u8(), u8(), u8()], as: UTF8.self) }
        mutating func varLength() -> Int {
            var value = 0
            for _ in 0..<4 {
                let byte = u8()
                value = value << 7 | Int(byte & 0x7F)
                if byte & 0x80 == 0 { break }
            }
            return value
        }
        mutating func take(_ count: Int, limit: Int) -> [UInt8] {
            let end = min(limit, bytes.count, position + max(0, count))
            defer { position = max(position, end) }
            return position < end ? Array(bytes[position..<end]) : []
        }
    }
}

public extension MIDIFile {
    /// Writes a format 1 file at a constant 960 ticks per quarter, keeping the song's tempo and meter changes.
    static func data(from song: Song) -> Data {
        let tpq = 960
        let scale = Double(tpq) / Double(song.tempo.ticksPerQuarter)
        func tick(_ seconds: Double) -> Int { Int((song.tempo.tick(atSeconds: seconds) * scale).rounded()) }

        var chunks: [[UInt8]] = []
        var conductor: [(Int, Int, [UInt8])] = [(0, 0, meta(0x03, Array(song.title.utf8)))]
        for tempo in song.tempo.tempos {
            let us = Int((60_000_000 / tempo.bpm).rounded())
            conductor.append((Int((Double(tempo.tick) * scale).rounded()), 1, meta(0x51, [UInt8(us >> 16 & 255), UInt8(us >> 8 & 255), UInt8(us & 255)])))
        }
        for meter in song.tempo.meters {
            conductor.append((Int((Double(meter.tick) * scale).rounded()), 1,
                              meta(0x58, [UInt8(meter.numerator), UInt8(log2(Double(meter.denominator))), 24, 8])))
        }
        chunks.append(encode(conductor))

        for track in song.tracks {
            var list: [(Int, Int, [UInt8])] = [(0, 0, meta(0x03, Array(track.name.utf8)))]
            for event in song.events where event.track == track.id {
                let short = event.kind == 0xC0 || event.kind == 0xD0
                list.append((tick(event.time), 1, short ? [event.status, event.data1] : [event.status, event.data1, event.data2]))
            }
            for note in song.notes where note.track == track.id {
                list.append((tick(note.start), 3, [0x90 | note.channel, note.pitch, note.velocity]))
                list.append((tick(note.end), 2, [0x80 | note.channel, note.pitch, 0]))
            }
            chunks.append(encode(list))
        }

        var out: [UInt8] = Array("MThd".utf8) + be32(6) + be16(1) + be16(chunks.count) + be16(tpq)
        for chunk in chunks { out += Array("MTrk".utf8) + be32(chunk.count) + chunk }
        return Data(out)
    }

    private static func meta(_ type: UInt8, _ payload: [UInt8]) -> [UInt8] { [0xFF, type] + varLength(payload.count) + payload }
    private static func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 255), UInt8(v & 255)] }
    private static func be32(_ v: Int) -> [UInt8] { be16(v >> 16 & 0xFFFF) + be16(v & 0xFFFF) }
    private static func varLength(_ value: Int) -> [UInt8] {
        var bytes = [UInt8(value & 0x7F)]
        var rest = value >> 7
        while rest > 0 { bytes.insert(UInt8(rest & 0x7F) | 0x80, at: 0); rest >>= 7 }
        return bytes
    }
    private static func encode(_ events: [(Int, Int, [UInt8])]) -> [UInt8] {
        var out: [UInt8] = []
        var last = 0
        for event in events.sorted(by: { ($0.0, $0.1) < ($1.0, $1.1) }) {
            out += varLength(max(0, event.0 - last)) + event.2
            last = max(last, event.0)
        }
        return out + [0, 0xFF, 0x2F, 0]
    }
}

public enum GeneralMIDI {
    public static let names = [
        "Grand Piano", "Bright Piano", "Electric Grand", "Honky-tonk", "Electric Piano", "FM Piano", "Harpsichord", "Clavinet",
        "Celesta", "Glockenspiel", "Music Box", "Vibraphone", "Marimba", "Xylophone", "Tubular Bells", "Dulcimer",
        "Drawbar Organ", "Percussive Organ", "Rock Organ", "Church Organ", "Reed Organ", "Accordion", "Harmonica", "Bandoneon",
        "Nylon Guitar", "Steel Guitar", "Jazz Guitar", "Clean Guitar", "Muted Guitar", "Overdrive Guitar", "Distortion Guitar", "Guitar Harmonics",
        "Upright Bass", "Finger Bass", "Pick Bass", "Fretless Bass", "Slap Bass 1", "Slap Bass 2", "Synth Bass 1", "Synth Bass 2",
        "Violin", "Viola", "Cello", "Contrabass", "Tremolo Strings", "Pizzicato", "Harp", "Timpani",
        "Strings", "Slow Strings", "Synth Strings 1", "Synth Strings 2", "Choir", "Voice Oohs", "Synth Voice", "Orchestra Hit",
        "Trumpet", "Trombone", "Tuba", "Muted Trumpet", "French Horn", "Brass", "Synth Brass 1", "Synth Brass 2",
        "Soprano Sax", "Alto Sax", "Tenor Sax", "Baritone Sax", "Oboe", "English Horn", "Bassoon", "Clarinet",
        "Piccolo", "Flute", "Recorder", "Pan Flute", "Blown Bottle", "Shakuhachi", "Whistle", "Ocarina",
        "Square Lead", "Saw Lead", "Calliope", "Chiff Lead", "Charang", "Voice Lead", "Fifths Lead", "Bass Lead",
        "New Age Pad", "Warm Pad", "Polysynth", "Choir Pad", "Bowed Pad", "Metallic Pad", "Halo Pad", "Sweep Pad",
        "Rain", "Soundtrack", "Crystal", "Atmosphere", "Brightness", "Goblins", "Echoes", "Sci-Fi",
        "Sitar", "Banjo", "Shamisen", "Koto", "Kalimba", "Bagpipe", "Fiddle", "Shanai",
        "Tinkle Bell", "Agogo", "Steel Drums", "Woodblock", "Taiko", "Melodic Tom", "Synth Drum", "Reverse Cymbal",
        "Guitar Fret", "Breath", "Seashore", "Bird", "Telephone", "Helicopter", "Applause", "Gunshot",
    ]
    public static func name(_ program: UInt8) -> String { names[Int(program) % names.count] }
}

public enum PitchName {
    static let sharps = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
    static let flats = ["C", "D♭", "D", "E♭", "E", "F", "G♭", "G", "A♭", "A", "B♭", "B"]
    public static func pitchClass(_ pc: Int, flats useFlats: Bool = false) -> String { (useFlats ? flats : sharps)[(pc % 12 + 12) % 12] }
    public static func full(_ pitch: Int, flats: Bool = false) -> String { "\(pitchClass(pitch, flats: flats))\(pitch / 12 - 1)" }
}
