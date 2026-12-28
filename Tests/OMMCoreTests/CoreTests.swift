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

    @Test func voicesNeverOverlapThemselves() {
        let song = Composer.canonInD()
        for note in song.notes where note.next >= 0 {
            let next = song.notes[note.next]
            #expect(next.track == note.track && next.voice == note.voice)
            #expect(next.start > note.start)
        }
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
        func name(_ index: Int) -> String? { song.analysis.chord(at: (Double(index) + 0.5) * bar)?.name(flats: false) }
        #expect(name(0) == "C")
        #expect(name(1) == "Dm7/C")
        #expect(name(2) == "G7/B")
        #expect(name(4) == "Am/C")
        #expect(name(5) == "D7/C")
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
