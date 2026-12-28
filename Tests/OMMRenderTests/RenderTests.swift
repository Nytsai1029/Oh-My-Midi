import CoreGraphics
import Foundation
import OMMCore
import Testing
@testable import OMMRender

@Suite struct PaletteTests {
    @Test(arguments: LookLibrary.palettes) func staysReadable(palette: Palette) {
        #expect(Palette.contrast(palette.ink, palette.ground) >= 4.5)
        #expect(Palette.contrast(palette.accent, palette.ground) >= 3)
        for hex in [palette.ground, palette.ink] { #expect(!["000000", "FFFFFF"].contains(hex)) }
    }

    @Test func colourSpacesRoundTrip() {
        for hex in ["D24A2B", "1F1D1A", "EDEAE3", "3F7BE0", "7F7F7F"] {
            #expect(LinearColor(hex: hex).hex == hex)
            #expect(LCH(LinearColor(hex: hex)).color.hex.uppercased().prefix(1) == hex.prefix(1))
        }
    }
}

@Suite struct LookTests {
    @Test func survivesCoding() throws {
        for look in LookLibrary.builtIn {
            #expect(try JSONDecoder().decode(Look.self, from: JSONEncoder().encode(look)) == look)
        }
    }

    @Test func readsFilesWithMissingFields() throws {
        let palette = String(decoding: try JSONEncoder().encode(LookLibrary.palettes[0]), as: UTF8.self)
        let look = try JSONDecoder().decode(Look.self, from: Data(#"{"name":"Old","scene":"ink","palette":\#(palette)}"#.utf8))
        #expect(look.mapping == .lead && look.words == WordItem.defaults && look.patches.isEmpty)
    }

    @Test func patchesMoveValuesWithinRange() {
        let spec = Schema.scene(.roll)[4]
        var look = LookLibrary.builtIn[0]
        look.patches = [Patch(signal: .bass, target: look.storageKey(spec), amount: 1)]
        var signals = SignalFrame()
        #expect(look.resolved(spec, signals) == look.value(spec))
        signals[.bass] = 1
        #expect(look.resolved(spec, signals) == spec.range.upperBound)
    }

    @Test func schemaFitsTheShaderArrays() {
        for kind in SceneKind.allCases { #expect(Schema.scene(kind).count <= 16) }
        #expect(Schema.shared.count <= 16)
        #expect(Set(LookLibrary.builtIn.map(\.name)).count == LookLibrary.builtIn.count)
    }
}

@Suite struct DotTests {
    @Test func landsOnEveryMelodyNote() {
        let song = Composer.canonInD()
        let field = SongField(device: RenderContext.shared.device, song: song)
        for index in song.lead {
            let note = song.notes[index]
            let landed = field.dot(at: note.start + 0.0005)
            #expect(landed.from == Float(note.pitch) && landed.rest < 0.01)
            let before = field.dot(at: note.start - 0.0005)
            #expect(before.to == Float(note.pitch))
        }
    }

    @Test func melodyIsTheMelody() {
        let song = Composer.compose(seed: 7, mood: .voyage)
        let melody = song.tracks.first { $0.name == "Melody" }!.id
        let middle = song.lead.map { song.notes[$0] }.filter { $0.start > 35 && $0.start < 55 }
        #expect(middle.filter { $0.track == melody }.count > middle.count * 8 / 10)
    }
}

/// Each look must draw something, keep a third of the frame quiet, and draw it the same way twice.
@Suite(.serialized) struct PictureTests {
    static let song = Composer.compose(seed: 7, mood: .voyage)

    @Test(arguments: LookLibrary.builtIn) func isComposed(look: Look) {
        func picture() -> [UInt8] {
            let field = SongField(device: RenderContext.shared.device, song: Self.song)
            var look = look
            look.words = []
            look.set(Schema.shared[6], 0)
            field.recolor(look, hidden: [])
            var input = FrameInput(field: field, look: look, time: 66, dt: 1.0 / 60, wall: 66)
            input.scale = 0.45
            let image = StillRenderer(width: 320, height: 200).image(input)
            return [UInt8](image.dataProvider!.data! as Data)
        }
        let first = picture()
        var different = 0, quiet = 0
        let ground = LinearColor(hex: look.palette.ground).srgb * 255
        for i in stride(from: 0, to: first.count, by: 4) {
            let d = abs(Float(first[i + 2]) - ground.x) + abs(Float(first[i + 1]) - ground.y) + abs(Float(first[i]) - ground.z)
            if d > 120 { different += 1 }
            if d < 75 { quiet += 1 }
        }
        let pixels = first.count / 4
        #expect(different > pixels / 400, "\(look.name) is empty")
        #expect(quiet > pixels / 3, "\(look.name) is crowded: \(quiet * 100 / pixels)% quiet")
        #expect(first == picture(), "\(look.name) is not repeatable")
    }
}

@Suite struct LiveTests {
    @Test func namesWhatIsHeld() {
        #expect(SongAnalysis.chord(of: [48, 60, 64, 67], at: 0)?.name(flats: false) == "C")
        #expect(SongAnalysis.chord(of: [57, 60, 64], at: 0)?.name(flats: false) == "Am")
        #expect(SongAnalysis.chord(of: [59, 62, 65, 67], at: 0)?.name(flats: false) == "G7/B")
        #expect(SongAnalysis.chord(of: [60, 67], at: 0) == nil)
    }

    @Test func followsAPlayer() {
        let field = LiveField(device: RenderContext.shared.device)
        for (index, pitch) in [UInt8(60), 64, 67].enumerated() { field.noteOn(pitch, velocity: 90, channel: 0, at: Double(index) * 0.5) }
        #expect(field.dot(at: 1.4).from == 67)
        #expect(field.chord(at: 1.4)?.name(flats: false) == "C")
        #expect(field.melody(from: 0, to: 2).count == 3)
        #expect(field.keys(at: 1.4)[64].held == 1)
        field.noteOff(64, channel: 0, at: 1.5)
        #expect(field.keys(at: 1.6)[64].held == 0)
    }

    @Test func drumsAloneAreStillDrawn() {
        let track = Track(id: 0, name: "Drums", channel: 9, program: 0)
        let notes = (0..<8).map { Note(id: 0, pitch: 36, velocity: 100, channel: 9, track: 0, start: Double($0) * 0.5, end: Double($0) * 0.5 + 0.1) }
        let song = Song(title: "Beat", notes: notes, tracks: [track], tempo: TempoMap(ticksPerQuarter: 480, tempoEvents: [], meterEvents: []))
        #expect(song.lead.count == 8 && song.pitchRange == 36...36)
    }
}
