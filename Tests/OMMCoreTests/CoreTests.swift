import Foundation
import Testing
@testable import OMMCore

private func smf(_ track: [UInt8], division: UInt16 = 480) -> Data {
    Data(Array("MThd".utf8) + [0, 0, 0, 6, 0, 0, 0, 1, UInt8(division >> 8), UInt8(division & 255)]
        + Array("MTrk".utf8) + [0, 0, UInt8(track.count >> 8), UInt8(track.count & 255)] + track)
}

@Suite struct MIDIFileTests {
    @Test func runningStatusAndZeroVelocityNoteOff() throws {
        let song = try MIDIFile.parse(smf([0, 0x90, 60, 100, 0x83, 0x60, 60, 0, 0, 64, 90, 0x83, 0x60, 64, 0, 0, 0xFF, 0x2F, 0]))
        #expect(song.notes.map(\.pitch) == [60, 64])
        #expect(abs(song.notes[0].end - 0.5) < 1e-9)
        #expect(abs(song.notes[1].start - 0.5) < 1e-9)
    }

    @Test func tempoChangesAffectTiming() throws {
        let song = try MIDIFile.parse(smf([
            0, 0xFF, 0x51, 3, 0x07, 0xA1, 0x20, 0, 0x90, 60, 100, 0x83, 0x60, 0x80, 60, 0,
            0, 0xFF, 0x51, 3, 0x0F, 0x42, 0x40, 0, 0x90, 62, 100, 0x83, 0x60, 0x80, 62, 0, 0, 0xFF, 0x2F, 0,
        ]))
        #expect(abs(song.notes[1].duration - 1.0) < 1e-6)
        #expect(abs(song.tempo.bpm(at: 0.8) - 60) < 0.01)
    }

    @Test func hangingAndTruncatedDataDoNotCrash() throws {
        let song = try MIDIFile.parse(smf([0, 0x90, 60, 100, 0x60, 0x90, 64]))
        #expect(!song.notes.isEmpty)
    }

    @Test(arguments: 0..<8) func corruptedFilesDoNotCrash(seed: Int) {
        var random = SeededRandom(seed: UInt64(seed))
        let good = MIDIFile.data(from: Composer.preludeInC()).prefix(1500)
        for _ in 0..<6 {
            var bytes = [UInt8](good)
            for _ in 0..<12 { bytes[Int(random.next() % UInt64(bytes.count))] = UInt8(random.next() & 255) }
            _ = try? MIDIFile.parse(Data(bytes))
        }
    }

    @Test func rejectsOtherData() {
        #expect(throws: MIDIFileError.self) { try MIDIFile.parse(Data("hello, this is not midi".utf8)) }
    }

    @Test func roundTripKeepsNotes() throws {
        let original = Composer.canonInD()
        let copy = try MIDIFile.parse(MIDIFile.data(from: original))
        #expect(copy.notes.count == original.notes.count)
        #expect(copy.tracks.map(\.name) == original.tracks.map(\.name))
        #expect(copy.title == original.title)
        #expect(abs(copy.duration - original.duration) < 0.05)
    }

    /// Something played freely has long pauses, notes struck again at once, and a pedal.
    @Test func roundTripKeepsAPerformance() throws {
        var notes: [Note] = [], start = 0.0
        for k in 0..<60 {
            let length = [0.05, 0.4, 2.0, 90.0][k % 4]
            notes.append(Note(id: k, pitch: UInt8(60 + k / 20), velocity: UInt8(1 + k * 2), channel: UInt8(k / 30), track: 0, start: start, end: start + length))
            start += length
        }
        let events = [(0.2, 0xB0, 64, 90), (0.9, 0xB0, 64, 20), (1, 0xC0, 5, 0), (300, 0xE1, 3, 80)].map { ControlEvent(time: $0.0, status: $0.1, data1: $0.2, data2: $0.3, track: 0) }
        let original = Song(title: "Take 7", notes: notes, tracks: [Track(id: 0, name: "Grand Piano", channel: 0, program: 0)],
                            tempo: TempoMap(ticksPerQuarter: 960, tempoEvents: [], meterEvents: []), events: events)
        let copy = try MIDIFile.parse(MIDIFile.data(from: original))
        #expect(copy.title == "Take 7" && copy.notes.count == notes.count && copy.events.count == events.count)
        for (a, b) in zip(copy.notes, notes) {
            #expect(a.pitch == b.pitch && a.velocity == b.velocity && a.channel == b.channel && abs(a.start - b.start) < 0.001 && abs(a.end - b.end) < 0.001)
        }
        for (a, b) in zip(copy.events, events) { #expect(a.status == b.status && a.data1 == b.data1 && a.data2 == b.data2 && abs(a.time - b.time) < 0.001) }
    }
}

@Suite struct SongTests {
    @Test func windowContainsEveryOverlappingNote() {
        let song = Composer.compose(seed: 5)
        for step in stride(from: 0.0, to: song.duration, by: 1.7) {
            let window = song.window(from: step, to: step + 2)
            let missed = song.notes.filter { $0.end >= step && $0.start < step + 2 && !window.contains($0.id) }
            #expect(missed.isEmpty)
        }
    }

    @Test func tempoMapInverts() {
        let map = TempoMap(ticksPerQuarter: 480, tempoEvents: [(0, 500_000), (960, 300_000), (5000, 900_000)], meterEvents: [(0, 3, 4)])
        for tick in stride(from: 0, to: 9000, by: 333) { #expect(abs(map.tick(atSeconds: map.seconds(atTick: tick)) - Double(tick)) < 0.001) }
        #expect(map.position(at: map.seconds(atTick: 480 * 4)).bar == 1)
    }

    /// Looping while the last notes rang out used to crash, and 6/8 was counted in quarters.
    @Test func findsBars() {
        // 120 quarters a minute: four bars of 4/4 up to 8 s, then bars of 6/8 that last 1.5 s.
        let map = TempoMap(ticksPerQuarter: 480, tempoEvents: [(0, 500_000)], meterEvents: [(0, 4, 4), (7680, 6, 8)])
        #expect(map.bars(4, from: -1.2, until: 17) == 0...8)
        #expect(map.bars(4, from: 2.5, until: 17) == 2...9.5)
        #expect(map.bars(4, from: 8, until: 17) == 8...14)
        #expect(map.bars(4, from: 15.6, until: 17) == 15.5...17)
        #expect(map.bars(4, from: 17, until: 17) == 15.5...17)
        #expect(map.bars(4, from: 40, until: 17.1) == 15.5...17.1)
        #expect(map.bars(4, from: 5, until: 0) == nil)
        #expect(map.bars(4, from: 0.2, until: 0.4) == 0...0.4)
    }

    @Test func voicesNeverOverlapThemselves() {
        let song = Composer.canonInD()
        for note in song.notes where note.next >= 0 {
            let next = song.notes[note.next]
            #expect(next.track == note.track && next.voice == note.voice)
            #expect(next.start > note.start)
        }
    }
}

@Suite struct SpeedTests {
    /// The plain version of what `Song` does with shortcuts: every note looks at every line of its track.
    private func voices(_ notes: [Note]) -> [(voice: Int, next: Int)] {
        struct Line { var last: Int; var pitch: Int; var end: Double }
        var lines: [Int: [Line]] = [:], out = notes.map { _ in (voice: 0, next: -1) }
        for (index, note) in notes.enumerated() where note.channel != 9 {
            var best = -1, bestCost = Double.infinity
            for (slot, line) in (lines[note.track] ?? []).enumerated() {
                let gap = note.start - line.end
                guard gap > -0.06, gap < 1.6, note.start > notes[line.last].start + 0.02 else { continue }
                let cost = Double(abs(line.pitch - Int(note.pitch))) + max(0, gap) * 5
                if cost < bestCost { bestCost = cost; best = slot }
            }
            if best >= 0, bestCost < 15 { out[lines[note.track]![best].last].next = index } else { best = lines[note.track, default: []].count; lines[note.track, default: []].append(Line(last: 0, pitch: 0, end: 0)) }
            out[index].voice = best
            lines[note.track]![best] = Line(last: index, pitch: Int(note.pitch), end: note.end)
        }
        return out
    }

    /// Long enough to be split over several threads, on a coarse grid so that ties are common.
    @Test func followsVoicesLikeThePlainVersion() {
        var random = SplitMix(seed: 5)
        let notes = (0..<20_000).map { _ in
            let start = Double(Int.random(in: 0..<2400, using: &random)) / 8
            return Note(id: 0, pitch: .random(in: 21...108, using: &random), velocity: 80, channel: .random(in: 7...10, using: &random), track: .random(in: 0..<3, using: &random),
                        start: start, end: start + Double(Int.random(in: 1...12, using: &random)) / 8)
        }
        let song = Song(title: "", notes: notes, tracks: (0..<3).map { Track(id: $0, name: "", channel: 0, program: 0) }, tempo: TempoMap(ticksPerQuarter: 480, tempoEvents: [], meterEvents: []))
        let sorted = notes.sorted { ($0.start, $0.pitch) < ($1.start, $1.pitch) }
        #expect(song.notes.map(\.end) == sorted.map(\.end) && song.notes.map(\.track) == sorted.map(\.track))
        let plain = voices(song.notes)
        #expect(song.notes.map(\.voice) == plain.map(\.voice))
        #expect(song.notes.map(\.next) == plain.map(\.next))
        #expect(song.tracks.map(\.noteCount).reduce(0, +) == notes.count)
    }

    @Test func ordersLikeAStableSort() {
        var random = SplitMix(seed: 9)
        let items = (0..<5000).map { _ in (start: Double(Int.random(in: -40...40, using: &random)) / 7, rank: UInt8.random(in: 0...3, using: &random)) } + [(start: -0.0, rank: 0), (start: 0.0, rank: 0)]
        let plain = items.indices.sorted { (items[$0].start, items[$0].rank) < (items[$1].start, items[$1].rank) }
        #expect(order(items.count, start: { items[$0].start }, rank: { items[$0].rank }).map(Int.init) == plain)
    }
}

@Suite struct AnalysisTests {
    @Test func findsKeys() {
        #expect(Composer.preludeInC().analysis.key == Key(tonic: 0, isMinor: false))
        #expect(Composer.canonInD().analysis.key == Key(tonic: 2, isMinor: false))
    }

    @Test func namesChordsInThePrelude() {
        let song = Composer.preludeInC()
        let bar = song.tempo.seconds(atTick: 960 * 4)
        func name(_ index: Int) -> String? { song.analysis.chord(at: (Double(index) + 0.5) * bar)?.name(in: song.analysis.key) }
        #expect(name(0) == "C")
        #expect(name(1) == "Dm7/C")
        #expect(name(2) == "G7/B")
        #expect(name(4) == "Am/C")
        #expect(name(5) == "D7/C")
    }

    /// A lone bass note stands for the chord the key has on it.
    @Test func hearsBareNotesInTheirKey() {
        let song = Composer.canonInD(), bar = song.tempo.beats(until: 60).filter(\.isBar).map(\.time)
        func name(_ time: Double) -> String? { song.analysis.chord(at: time)?.name(in: song.analysis.key) }
        #expect(name(bar[0] + 0.1) == "D")
        #expect(name((bar[0] + bar[1]) / 2 + 0.1) == "Bm" || name(bar[1] + 0.1) == "Bm")
        #expect(!song.analysis.chords.contains { $0.root == 11 && $0.quality == .major })
    }

    @Test func spellsChordsLikeAMusician() {
        func name(_ root: Int, _ quality: ChordQuality, _ tonic: Int, _ isMinor: Bool = false, bass: Int? = nil) -> String {
            Chord(start: 0, end: 1, root: root, bass: bass ?? root, quality: quality).name(in: Key(tonic: tonic, isMinor: isMinor))
        }
        // Borrowed chords are flat even in sharp keys.
        #expect(name(10, .major7, 2) == "B♭maj7")
        #expect(name(10, .major, 9, true) == "B♭")
        #expect(name(0, .major, 4) == "C")
        // Leading tones are sharp even in flat keys.
        #expect(name(1, .diminished7, 2, true) == "C♯dim7")
        #expect(name(8, .diminished, 9, true) == "G♯dim")
        #expect(name(8, .dominant7, 1, true) == "G♯7")
        #expect(name(1, .minor, 0) == "C♯m")
        #expect(name(1, .minor, 8) == "D♭m")
        #expect(name(11, .major, 3, true) == "C♭")
        #expect(name(0, .diminished7, 0) == "Cdim7")
        #expect(name(11, .minor, 1) == "Bm" && name(5, .minor, 11) == "Fm" && name(5, .diminished, 6) == "E♯dim")
        #expect(name(4, .major, 3, true, bass: 11) == "E/B" && name(5, .minor, 4) == "Fm")
        // The bass is spelled as part of the chord.
        #expect(name(2, .dominant7, 0, bass: 6) == "D7/F♯")
        #expect(name(0, .minor, 7, bass: 3) == "Cm/E♭")
        #expect(name(4, .major, 9, true, bass: 8) == "E/G♯")
        #expect(Key(tonic: 8, isMinor: true).name == "G♯ minor" && Key(tonic: 10, isMinor: false).name == "B♭ major")
    }

    @Test(arguments: Mood.allCases) func signalsStayInRange(mood: Mood) {
        let song = Composer.compose(seed: 11, mood: mood)
        #expect(song.duration > 40)
        let frames = stride(from: -1.0, to: song.duration + 4, by: 0.21).map { song.analysis.frame(at: $0, tempo: song.tempo) }
        #expect(frames.allSatisfy { $0.values.allSatisfy { $0 >= 0 && $0 <= 1 } })
        #expect(frames.contains { $0[.loudness] > 0.7 })
    }

    @Test func composerIsDeterministic() {
        #expect(Composer.compose(seed: 42).notes == Composer.compose(seed: 42).notes)
        #expect(Composer.compose(seed: 42).title == Composer.compose(seed: 42).title)
    }
}

private struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ z >> 30) &* 0xBF58476D1CE4E5B9
        z = (z ^ z >> 27) &* 0x94D049BB133111EB
        return z ^ z >> 31
    }
}

@Suite struct AlignmentTests {
    /// A short burst for every note, in a recording that begins `start` seconds into the piece.
    private func recording(of song: Song, from start: Double) -> [Float] {
        let rate = 11_025.0
        var random = SeededRandom(seed: 3), samples = [Float](repeating: 0, count: Int((song.duration - start) * rate))
        for note in song.notes {
            let at = Int((note.start - start) * rate)
            for k in 0..<400 where at + k >= 0 && at + k < samples.count {
                samples[at + k] += Float(note.velocity) / 127 * exp(-Float(k) / 120) * (Float(random.next() % 2000) / 1000 - 1)
            }
        }
        return Alignment.onsets(in: samples, sampleRate: rate)
    }

    @Test(arguments: [0.0, 12.34, -7.5]) func findsWhereARecordingBegins(start: Double) throws {
        let song = Composer.compose(seed: 7, mood: .voyage)
        let found = try #require(Alignment.start(of: recording(of: song, from: start), in: song.notes, duration: song.duration))
        #expect(abs(found.seconds - start) < 0.012 && found.likeness > Alignment.match)
    }

    @Test func hearsWhenASoundHasDiedAway() {
        let rate = 8000.0
        // Falls by 20 dB a second, so it passes -55 dB after 2.6 s. The second one is struck again before it has been quiet for long.
        func ringing(_ again: Double?) -> [Float] {
            (0..<48_000).map { i in
                let t = Double(i) / rate, since = again.map { t >= $0 ? t - $0 : t } ?? t
                return Float(sin(t * 2600) * pow(10, -since))
            }
        }
        #expect(abs((Alignment.silence(in: ringing(nil), sampleRate: rate) ?? 0) - 2.6) < 0.1)
        #expect(abs((Alignment.silence(in: ringing(2.8), sampleRate: rate) ?? 0) - 5.4) < 0.1)
        #expect(Alignment.silence(in: [Float](repeating: 0.1, count: 48_000), sampleRate: rate) == nil)
    }

    @Test func knowsWhenARecordingIsOfSomethingElse() {
        let song = Composer.compose(seed: 7, mood: .voyage), other = Composer.preludeInC()
        #expect(Alignment.start(of: recording(of: other, from: 0), in: song.notes, duration: song.duration).map { $0.likeness < Alignment.match } ?? true)
        #expect(Alignment.start(of: [], in: song.notes, duration: song.duration) == nil)
    }
}

@Suite struct PedalTests {
    @Test func followsTheFeet() {
        var feet = PedalMotion()
        feet.add(0, 67, 127, at: 1); feet.add(0, 64, 60, at: 2); feet.add(3, 64, 127, at: 3); feet.add(3, 64, 0, at: 4); feet.add(0, 121, 0, at: 5)
        #expect(feet.depths(at: 0.9) == .zero)
        #expect(feet.depths(at: 1.5) == SIMD3(1, 0, 0))
        // Half down stays half down, and of two channels the lower foot counts.
        #expect(abs(feet.depths(at: 2.5).z - 60 / 127) < 0.001 && feet.depths(at: 3.5).z == 1 && abs(feet.depths(at: 4.5).z - 60 / 127) < 0.001)
        #expect(feet.depths(at: 6) == .zero)
        // On its way it passes everything in between, and never turns back.
        let way = stride(from: 0.99, through: 1.1, by: 0.005).map { feet.depths(at: $0).x }
        #expect(way == way.sorted() && way.contains { $0 > 0.2 && $0 < 0.8 })
    }
}
