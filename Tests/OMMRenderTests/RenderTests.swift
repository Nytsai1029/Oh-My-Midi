import CoreGraphics
import Foundation
import Metal
@testable import OMMCore
import Testing
import simd
import OMMGrand
@testable import OMMRender

@Suite struct PaletteTests {
    @Test(arguments: LookLibrary.palettes) func staysReadable(palette: Palette) {
        #expect(Palette.contrast(palette.ink, palette.ground) >= 4.5)
        #expect(Palette.contrast(palette.accent, palette.ground) >= 3)
        for hex in [palette.ground, palette.ink] { #expect(!["000000", "FFFFFF"].contains(hex)) }
    }

    @Test(arguments: LookLibrary.palettes + [Palette("Own", ground: "888888", ground2: "888888", ink: "999999", accent: "FF0000", colors: ["FF0000"])]) func panelsStayReadable(palette: Palette) {
        let panel = palette.panel, bar = Palette.over(Palette.over(panel.ground, palette.ink, 0.06), palette.ink, 0.08)
        #expect(Palette.contrast(Palette.over(bar, palette.ink, panel.quiet), bar) >= 4.5)
        #expect(Palette.contrast(Palette.over(bar, palette.ink, panel.mark), bar) >= 3)
        #expect(Palette.contrast(panel.accent, panel.ground) >= 3)
        // Most panels are the very colour of the picture.
        #expect(panel.ground == palette.ground || Palette.contrast(palette.ink, palette.ground) < 7)
        if palette.name != "Own" { #expect(Palette.contrast(Palette.over(palette.ground, palette.ink, panel.quietOverPicture), palette.ground) >= 4.5) }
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

    /// A value left out of its panel could never be changed.
    @Test(arguments: SceneKind.allCases) func everyValueHasOnePlaceInThePanel(kind: SceneKind) {
        let shown = Schema.sections(kind).flatMap(\.specs).map(\.key)
        #expect(Set(shown).count == shown.count)
        for spec in Schema.scene(kind) { #expect(shown.contains(spec.key), "\(spec.key)") }
        #expect(Set(Schema.lens.map(\.key)).union(Schema.light.map(\.key)).union(["dot"]) == Set(Schema.shared.map(\.key)))
    }

    /// An older version of the app shares the file with a newer one, and must not throw away what only that one can read.
    @Test func keepsLooksItCannotRead() throws {
        let own = String(decoding: try JSONEncoder().encode(LookLibrary.builtIn[2]), as: UTF8.self)
        var file = try LookFile(Data(#"[{"name":"Future","scene":"hologram","depth":[1,2.5]}, \#(own), 7]"#.utf8))
        #expect(file.looks == [LookLibrary.builtIn[2]])
        file.looks.append(LookLibrary.builtIn[3])
        let stored = try file.data(), entries = try JSONSerialization.jsonObject(with: stored) as! [Any]
        let future = entries.compactMap { $0 as? [String: Any] }.first { $0["scene"] as? String == "hologram" }
        #expect(future?["name"] as? String == "Future" && future?["depth"] as? [Double] == [1, 2.5])
        #expect(entries.count == 4 && entries.contains { $0 as? Int == 7 })
        #expect(try LookFile(stored).looks == [LookLibrary.builtIn[2], LookLibrary.builtIn[3]])
        #expect(throws: (any Error).self) { try LookFile(Data("[{".utf8)) }
    }

    @Test func savedTextsKeepTheirStyleButNotTheirNames() {
        var look = LookLibrary.builtIn[0], current = WordItem.defaults
        for i in look.words.indices { look.words[i].text = "Old"; look.words[i].family = "Didot"; look.words[i].x = 0.4 }
        for i in current.indices { current[i].text = current[i].kind == .title ? "New" : "" }
        let words = look.words(keepingNamesFrom: current)
        #expect(words.allSatisfy { $0.family == "Didot" && $0.x == 0.4 })
        #expect(words.first { $0.kind == .title }?.text == "New" && words.first { $0.kind == .composer }?.text == "")
        #expect(words.first { $0.kind == .custom }?.text == "Old")
    }

    /// Texts saved before fonts could be chosen open with the settings they had.
    @Test func readsOlderTexts() throws {
        let old = #"{"name":"Old","scene":"roll","palette":{"name":"P","ground":"FFFFFF","ground2":"FFFFFF","ink":"000000","accent":"FF0000","colors":[]},"words":[{"kind":"title","isOn":true,"text":"Hi","face":"serif","weight":0.4,"size":0.1,"x":0.2,"y":0.3,"introOnly":false}]}"#
        let title = try JSONDecoder().decode(Look.self, from: Data(old.utf8)).words.first { $0.kind == .title }!
        #expect(title.text == "Hi" && title.face == .serif && title.size == 0.1 && title.isOn)
        #expect(title.family == nil && title.opacity == 1 && title.spacing == 0 && title.color == nil)
    }

    /// The picture and the strip below it both ask this.
    @Test func coloursOneLoneTrackByPitch() {
        var look = LookLibrary.builtIn.first { $0.mapping == .track }!
        #expect(!look.colorsTracks(of: 1) && look.colorsTracks(of: 2))
        #expect(Painter(look, pitchRange: 21...108, trackIDs: [0]).mapping == .register)
        look.trackColors[0] = "336699"
        #expect(look.colorsTracks(of: 1))
        #expect(Painter(look, pitchRange: 21...108, trackIDs: [0]).mapping == .track)
        look.mapping = .pitch
        #expect(!look.colorsTracks(of: 2))
    }

    @Test func schemaFitsTheShaderArrays() {
        for kind in SceneKind.allCases { #expect(Schema.scene(kind).count <= 16) }
        #expect(Schema.shared.count <= 16)
        #expect(Set(LookLibrary.builtIn.map(\.name)).count == LookLibrary.builtIn.count)
    }
}

@Suite struct CounterTests {
    @Test func countsWhatHasBeenPlayed() {
        let song = Composer.compose(seed: 3, mood: .voyage), field = SongField(device: RenderContext.shared.device, song: song), time = song.duration / 2
        let tally = field.tally(at: time)!
        #expect(tally.total == song.notes.count)
        #expect(tally.struck == song.notes.filter { $0.start <= time }.count)
        #expect(tally.perSecond == song.notes.filter { $0.start <= time && $0.start > time - 1 }.count)
        #expect(tally.sounding == song.notes.filter { $0.start <= time && $0.end > time }.count)
        #expect(field.tally(at: -1)!.struck == 0 && field.tally(at: song.duration + 5)!.struck == song.notes.count)
    }

    /// Looks from before the counter existed must open with it switched off.
    @Test func isOffInOlderLooks() throws {
        var old = LookLibrary.builtIn[0]
        old.words.removeAll { $0.kind == .counter }
        let read = try JSONDecoder().decode(Look.self, from: JSONEncoder().encode(old))
        #expect(read.words.count == WordItem.Kind.allCases.count)
        #expect(read.words.first { $0.kind == .counter }?.isOn == false)
    }
}

@Suite struct PageTests {
    private static let pages = [Page(size: SIMD2(1600, 1000)), Page(size: SIMD2(1600, 1000), bottom: 190), Page(size: SIMD2(900, 1600), bottom: 300),
                                Page(size: SIMD2(1600, 900), left: 180), Page(size: SIMD2(1600, 1000), bottom: 420)]

    /// A text that is dragged has to stay under the pointer, wherever it is and whatever the keyboard takes up.
    @Test(arguments: pages) func movesByWhatItIsAsked(page: Page) {
        for t in stride(from: Float(0.05), through: 0.95, by: 0.05) {
            for step in [Float(-30), 12, 45] {
                #expect(abs(page.row(page.row(at: page.row(t) + step)) - page.row(t) - step) < 0.05)
            }
            #expect(page.row(t + 0.05) > page.row(t) && page.column(t + 0.05) > page.column(t))
        }
    }

    /// Wide titles used to run against the mouse in the middle of the picture.
    @Test(arguments: pages, [Float(0.04), 0.3, 0.55, 0.85]) func followsTheMouse(page: Page, share: Float) {
        let width = (page.size.x - page.left) * share, room = page.size.x - page.left - width - 2 * page.rim
        for start in stride(from: Float(0), through: 1, by: 0.1) {
            var x: Float = 0.05, edge = page.left + page.rim + room * start
            x = page.column(edge: edge, width: width, near: x)
            for _ in 0..<40 {
                let step = room / 50 * (start < 0.5 ? 1 : -1)
                x = page.column(edge: page.edge(x, width: width) + step, width: width, near: x)
                edge = min(page.size.x - page.rim - width, max(page.left + page.rim, edge + step))
                #expect(abs(page.edge(x, width: width) - edge) < max(4, room / 30), "from \(start), width \(share)")
            }
        }
    }

    @Test(arguments: pages) func keepsClearOfTheKeyboard(page: Page) {
        for item in WordItem.defaults {
            #expect(page.column(item.x) > page.left && page.row(item.y) < page.size.y - page.bottom)
        }
    }
}

/// Blends between the colours of a palette used to run through the colour of its ground.
@Suite struct NoteColorTests {
    @Test(arguments: LookLibrary.palettes, [ColorMapping.register, .pitch, .velocity, .track]) func standOutFromTheGround(palette: Palette, mapping: ColorMapping) {
        let look = Look("Test", .roll, palette, mapping), ground = LCH(LinearColor(hex: palette.ground)), turn = 2 * Float.pi
        let painter = Painter(look, pitchRange: 21...108, trackIDs: Array(0..<16))
        for k in 0..<88 {
            let note = Note(id: k, pitch: UInt8(21 + k), velocity: UInt8(30 + k), channel: 0, track: k % 16, start: 0, end: 1)
            let c = painter.color(note, isLead: false, chord: nil, key: Key(tonic: 0, isMinor: false)), lch = LCH(LinearColor(SIMD3(c.x, c.y, c.z)))
            let apart = simd_length(SIMD3(lch.l - ground.l, lch.c * cos(lch.h * turn) - ground.c * cos(ground.h * turn), lch.c * sin(lch.h * turn) - ground.c * sin(ground.h * turn)))
            #expect(apart > 0.15, "\(palette.name) \(note.pitch): \(apart)")
        }
    }

    @Test func leavesOwnColoursAlone() {
        var look = Look("Test", .roll, LookLibrary.palettes[3], .track)
        look.trackColors[1] = look.palette.ground
        #expect(look.trackColor(slot: 1) == look.palette.ground)
    }
}

/// Pictures of one's own behind the music.
@Suite(.serialized) struct BackdropTests {
    private static let song = Composer.compose(seed: 7, mood: .voyage)
    private let folder = FileManager.default.temporaryDirectory.appending(path: "backdrop tests \(UUID().uuidString)")

    /// Left half red, right half blue.
    private func picture() throws -> URL {
        let context = CGContext(data: nil, width: 640, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: 0.8, green: 0.1, blue: 0.1, alpha: 1); context.fill(CGRect(x: 0, y: 0, width: 320, height: 400))
        context.setFillColor(red: 0.1, green: 0.1, blue: 0.8, alpha: 1); context.fill(CGRect(x: 320, y: 0, width: 320, height: 400))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "halves.png")
        try StillRenderer.writePNG(context.makeImage()!, to: url)
        return url
    }
    private func input(_ look: Look) -> FrameInput {
        let field = SongField(device: RenderContext.shared.device, song: Self.song)
        field.recolor(look, hidden: [])
        return FrameInput(field: field, look: look, time: 40, dt: 1.0 / 60, wall: 40)
    }
    /// Blue, green, red and alpha at a place in the picture.
    private func color(_ input: FrameInput, _ x: Int, _ y: Int, _ renderer: StillRenderer = StillRenderer(width: 480, height: 300)) -> [Int] {
        let data = renderer.image(input).dataProvider!.data! as Data
        return (0..<4).map { Int(data[(y * 480 + x) * 4 + $0]) }
    }

    @Test(arguments: ["Lamplight", "Zenith", "Stream", "Concert Grand", "Night Line", "Milk", "Night Garden", "Night Map", "Oxblood Strings"]) func showsBehindEveryScene(name: String) throws {
        var look = LookLibrary.builtIn.first { $0.name == name }!
        look.words = []
        let renderer = StillRenderer(width: 480, height: 300), plain = color(input(look), 6, 6, renderer)
        look.backdrop = Backdrop(file: try Backdrops.shared.add(picture()), dimming: 0)
        let left = color(input(look), 6, 6, renderer), right = color(input(look), 474, 6, renderer)
        #expect(left[2] > left[0] + 40 && right[0] > right[2] + 40, "\(left) \(right)")
        look.backdrop?.dimming = 1
        if name != "Concert Grand" { #expect(zip(color(input(look), 6, 6, renderer), plain).allSatisfy { abs($0 - $1) < 6 }) }
    }

    /// Bright pictures would swallow the notes of dark looks, and dark ones those of light looks.
    @Test(arguments: LookLibrary.builtIn.filter { !$0.scene.isReal }.map(\.name)) func recedesAsFarAsItTakes(name: String) throws {
        let look = LookLibrary.builtIn.first { $0.name == name }!
        func plain(_ level: CGFloat) throws -> String {
            let context = CGContext(data: nil, width: 64, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.setFillColor(red: level, green: level, blue: level, alpha: 1); context.fill(CGRect(x: 0, y: 0, width: 64, height: 40))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: "\(level).png")
            try StillRenderer.writePNG(context.makeImage()!, to: url)
            return try Backdrops.shared.add(url)
        }
        let white = Backdrops.shared.dimming(try plain(1), for: look), black = Backdrops.shared.dimming(try plain(0), for: look)
        let far = look.palette.isLight ? black : white, near = look.palette.isLight ? white : black
        #expect(far > 0.6 && far <= 0.9 && near < far, "\(far) \(near)")
    }

    @Test func travelsWithTheLook() throws {
        var look = LookLibrary.builtIn[1]
        look.backdrop = Backdrop(file: try Backdrops.shared.add(picture()), dimming: 0.2, blur: 0.4)
        let packed = try look.packed()
        #expect(try Look(packed: packed) == look)
        // A name in a file from elsewhere must not lead out of the folder, and a look without its picture still opens.
        for name in ["../../secret.jpg", "/etc/hosts", ""] { #expect(Backdrops.shared.url(name) == nil) }
        let stranger = String(decoding: try JSONEncoder().encode(look), as: UTF8.self).replacing(look.backdrop!.file, with: "..\\/..\\/secret.jpg")
        let opened = try Look(packed: Data(stranger.utf8))
        #expect(opened.backdrop == nil && opened.name == look.name)
        #expect(throws: (any Error).self) { try Backdrops.shared.add(URL(fileURLWithPath: "/etc/hosts")) }
    }

    /// Laid over its own ground, a transparent picture has to look like the ordinary one. Soft edges and rings used to come out dark,
    /// ink pale, and the shader lab kept its ground.
    @Test(arguments: ["Stream", "Zenith", "Night Line", "Night Map", "Night Garden", "Sumi", "Milk", "Harp", "Ripple", "Lamplight"]) func looksTheSameOverItsOwnGround(name: String) {
        var look = LookLibrary.builtIn.first { $0.name == name }!, drawn = 0, off = 0
        look.palette.ground2 = look.palette.ground
        for key in ["grain", "relief", "vignette"] { look.set(Schema.shared.first { $0.key == key }!, 0) }
        for i in look.words.indices { look.words[i].isOn = look.words[i].kind == .chord }
        var input = input(look)
        let renderer = StillRenderer(width: 480, height: 300)
        let plain = [UInt8](renderer.image(input).dataProvider!.data! as Data)
        input.transparent = true
        let clear = [UInt8](StillRenderer(width: 480, height: 300).image(input).dataProvider!.data! as Data)
        let hex = Int(look.palette.ground.replacing("#", with: ""), radix: 16)!, ground = [hex & 255, hex >> 8 & 255, hex >> 16]
        for k in 0..<480 * 300 {
            let shown = (0..<3).map { Int(plain[k * 4 + $0]) }, over = (0..<3).map { Int(clear[k * 4 + $0]) + (255 - Int(clear[k * 4 + 3])) * ground[$0] / 255 }
            guard (0..<3).contains(where: { abs(shown[$0] - ground[$0]) > 14 }) else { continue }
            drawn += 1
            if (0..<3).contains(where: { abs(shown[$0] - over[$0]) > 24 }) { off += 1 }
        }
        #expect(drawn > 1000 && off * 50 < drawn, "\(off) of \(drawn) pixels look different")
    }

    /// Light looks used to leave a fog of their wall behind, and the real piano its floor. Lifted blacks veiled the whole picture.
    @Test(arguments: ["Daylight", "Line Drawing", "Harp", "Pressing", "Harmony Map", "Concert Grand", "Zenith", "Stream"]) func leavesNothingWhenTransparent(name: String) throws {
        var look = LookLibrary.builtIn.first { $0.name == name }!
        look.words = []
        var input = input(look)
        input.transparent = true
        #expect(color(input, 6, 292 - (name == "Daylight" || name == "Zenith" ? 280 : 0))[3] < 12)
        input.look.backdrop = Backdrop(file: try Backdrops.shared.add(picture()), dimming: 0)
        #expect(color(input, 6, 12)[3] < 12)
        input.look.palette = LookLibrary.palettes[0]
        input.look.set(Schema.shared.first { $0.key == "fade" }!, 1)
        if name != "Concert Grand" { #expect(color(input, 6, 12)[3] < 12) }
    }
}

/// In pictures as small as a thumbnail, bar lines thinner than a pixel used to come and go in the roll and were missing in Zenith.
@Suite struct BarLineTests {
    @Test(arguments: ["Lamplight", "Zenith", "Stream"]) func neverFallBetweenPixels(name: String) {
        var look = LookLibrary.builtIn.first { $0.name == name }!
        look.words = []
        let field = SongField(device: RenderContext.shared.device, song: Composer.canonInD()), renderer = StillRenderer(width: 480, height: 300)
        field.recolor(look, hidden: [])
        func picture(_ time: Double, grid: Float) -> [UInt8] {
            for (key, value) in ["grid": grid, "grain": 0, "bloom": 0] { look.set(Schema.all(for: look.scene).first { $0.key == key }!, value) }
            var input = FrameInput(field: field, look: look, time: time, dt: 1.0 / 60, wall: 4)
            input.scale = 0.33
            return [UInt8](renderer.image(input).dataProvider!.data! as Data)
        }
        // Long enough lines in one direction or the other, in the part above any keyboard.
        for step in 0..<12 {
            let time = 61 + Double(step) * 0.013, plain = picture(time, grid: 0), lined = picture(time, grid: 1)
            func differs(_ x: Int, _ y: Int) -> Bool { abs(Int(plain[(y * 480 + x) * 4 + 1]) - Int(lined[(y * 480 + x) * 4 + 1])) > 1 }
            let isSeen = name == "Stream" ? (0..<480).contains { x in (0..<200).count { differs(x, $0) } > 100 } : (0..<200).contains { y in (0..<480).count { differs($0, y) } > 240 }
            #expect(isSeen, "\(time)")
        }
    }
}

@Suite struct StreamTests {
    /// A high melody, and a low track that starts with one note at 4 s, held for a second.
    private static let song: Song = {
        let melody = (0..<12).map { Note(id: $0, pitch: UInt8(84 + $0 % 3), velocity: 90, channel: 0, track: 0, start: Double($0) + 0.3, end: Double($0) + 0.9) }
        let low = Note(id: 12, pitch: 40, velocity: 90, channel: 1, track: 1, start: 4, end: 5)
        return Song(title: "Test", notes: melody + [low], tracks: (0..<2).map { Track(id: $0, name: "", channel: UInt8($0), program: 0) },
                    tempo: TempoMap(ticksPerQuarter: 480, tempoEvents: [], meterEvents: []))
    }()
    private func picture(_ time: Double, _ values: [String: Float]) -> [UInt8] {
        var look = LookLibrary.builtIn.first { $0.name == "Stream" }!
        look.words = []
        for spec in Schema.all(for: .stream) { if let value = values[spec.key] { look.set(spec, value) } }
        let field = SongField(device: RenderContext.shared.device, song: Self.song)
        field.recolor(look, hidden: [])
        return [UInt8](StillRenderer(width: 480, height: 300).image(FrameInput(field: field, look: look, time: time, dt: 1.0 / 60, wall: 4)).dataProvider!.data! as Data)
    }
    /// How many pixels in the lower half of a column stand out from the ground.
    private func bright(_ picture: [UInt8], column: Int) -> Int { (160..<300).count { row in (0..<3).contains { picture[(row * 480 + column) * 4 + $0] > 90 } } }

    /// Tracks further back move slower, but must not arrive early or late.
    @Test(arguments: [Float(0), 0.4, 1]) func crossesOnTime(depth: Float) {
        let frame = picture(4, ["depth": depth, "marker": 3, "ripple": 3, "strike": 2, "grain": 0])
        #expect(bright(frame, column: 237) == 0 && bright(frame, column: 243) > 0)
        let end = picture(5, ["depth": depth, "marker": 3, "ripple": 3, "strike": 2, "grain": 0])
        #expect(bright(end, column: 235) > 0 && bright(end, column: 241) == 0)
    }

    @Test(arguments: [Float(0), 1]) func givesWayAndComesBack(strike: Float) {
        #expect(picture(4.1, ["strike": strike, "grain": 0]) != picture(4.1, ["strike": 2, "grain": 0]))
        #expect(picture(16, ["strike": strike, "grain": 0]) == picture(16, ["strike": 2, "grain": 0]))
    }
}

/// Ink is the only scene that depends on what came before.
@Suite(.serialized) struct InkTests {
    private let screen = Renderer(RenderContext.shared), still = StillRenderer(width: 480, height: 300)
    private let gpu = RenderContext.shared
    private var input: FrameInput

    init() {
        let field = SongField(device: RenderContext.shared.device, song: Composer.compose(seed: 7, mood: .voyage))
        let look = LookLibrary.builtIn.first { $0.scene == .ink }!
        field.recolor(look, hidden: [])
        input = FrameInput(field: field, look: look, time: 42, dt: 0, wall: 100)
        input.isPlaying = false
    }

    private func onScreen(_ input: FrameInput, width: Int = 480) -> [UInt8] {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: 300, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        let target = gpu.device.makeTexture(descriptor: descriptor)!, commands = gpu.queue.makeCommandBuffer()!
        screen.draw(input, to: target, commands: commands, output: .file)
        commands.commit()
        commands.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: width * 300 * 4)
        target.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, 300), mipmapLevel: 0)
        return bytes
    }
    private func saved(_ input: FrameInput) -> [UInt8] { [UInt8](still.image(input).dataProvider!.data! as Data) }
    /// The share of values that differ visibly.
    private func change(_ a: [UInt8], _ b: [UInt8]) -> Double { Double(zip(a, b).count { abs(Int($0) - Int($1)) > 12 }) / Double(a.count) }

    @Test mutating func showsInAPauseWhatIsSaved() {
        let empty = onScreen(input)
        for time in [42.0, 70, 47, 30] {
            input.time = time
            var picture: [UInt8] = []
            for _ in 0..<18 { picture = onScreen(input) }
            #expect(change(picture, saved(input)) < 0.01, "\(time)")
            #expect(change(picture, empty) > 0.05, "\(time)")
        }
    }

    @Test mutating func makesUpForADelay() {
        input.isPlaying = true
        input.dt = 1.0 / 60
        for _ in 0..<40 { _ = onScreen(input); input.time += 1.0 / 60; input.wall += 1.0 / 60 }
        input.time += 2
        input.wall += 2
        for _ in 0..<5 { _ = onScreen(input); input.time += 1.0 / 60; input.wall += 1.0 / 60 }
        let late = change(onScreen(input), saved(input))
        #expect(late < 0.12, "\(late)")
    }

    @Test mutating func staysCalmInAPause() {
        input.time = 0
        let empty = onScreen(input)
        // Right on a note, whose drop is still opening.
        input.time = Composer.compose(seed: 7, mood: .voyage).notes.first { $0.start > 40 }!.start + 0.002
        for _ in 0..<18 { _ = onScreen(input) }
        let before = change(onScreen(input), empty)
        input.dt = 1.0 / 60
        for _ in 0..<180 { input.wall += 1.0 / 60; _ = onScreen(input) }
        let growth = change(onScreen(input), empty) / before
        #expect(growth < 1.1, "\(growth)")
    }

    /// It used to flow on and dry up, until the picture was empty.
    @Test mutating func comesToRestInAPause() {
        input.look.set(Schema.shared.first { $0.name == "Grain" }!, 0)
        input.isPlaying = true
        input.dt = 1.0 / 60
        for _ in 0..<40 { _ = onScreen(input); input.time += 1.0 / 60; input.wall += 1.0 / 60 }
        input.isPlaying = false
        for _ in 0..<120 { input.wall += 1.0 / 60; _ = onScreen(input) }
        let rested = onScreen(input)
        #expect(screen.wouldRepeat(input))
        for _ in 0..<600 { input.wall += 1.0 / 60; _ = onScreen(input) }
        #expect(change(rested, onScreen(input)) == 0)
        // It notices new values and wakes up again.
        input.look.set(Schema.scene(.ink)[1], 2)
        for _ in 0..<40 { input.wall += 1.0 / 60; _ = onScreen(input) }
        #expect(change(rested, onScreen(input)) > 0.02)
    }

    @Test mutating func savesTheInkOfTheWindow() {
        input.isPlaying = true
        input.dt = 1.0 / 30
        input.time = 28
        for _ in 0..<420 { _ = onScreen(input); input.time += 1.0 / 30; input.wall += 1.0 / 30 }
        input.isPlaying = false
        for _ in 0..<80 { input.wall += 1.0 / 30; _ = onScreen(input) }
        let shown = onScreen(input)
        #expect(change(shown, saved(input)) > 0.02, "Or there is nothing to test.")
        // A panel opens and closes.
        _ = onScreen(input, width: 380)
        #expect(change(shown, onScreen(input)) == 0)
        input.ink = screen.copyInk()
        #expect(input.ink != nil)
        #expect(change(shown, saved(input)) == 0)
    }
}

@Suite(.serialized) struct FontTests {
    private func title(_ change: (inout WordItem) -> Void) -> [UInt8] {
        let song = Composer.compose(seed: 7, mood: .voyage), field = SongField(device: RenderContext.shared.device, song: song)
        var look = LookLibrary.builtIn[0]
        for i in look.words.indices { look.words[i].isOn = look.words[i].kind == .title }
        change(&look.words[0])
        look.set(Schema.shared[6], 0)
        var input = FrameInput(field: field, look: look, time: 3, dt: 0, wall: 0)
        input.title = "Meridian"
        return [UInt8](StillRenderer(width: 480, height: 300).image(input).dataProvider!.data! as Data)
    }

    @Test func changesTheTitle() {
        let plain = title { _ in }
        // Every Mac has these. A family that is not installed leaves the look's own face.
        for family in ["Didot", "Futura", "Helvetica Neue"] { #expect(title { $0.family = family } != plain, "\(family)") }
        #expect(title { $0.family = "No Such Font" } == plain)
        #expect(title { $0.isItalic = true } != plain)
        #expect(title { $0.isUppercase = true } != plain)
        #expect(title { $0.color = "accent" } != plain)
        #expect(title { $0.family = "Futura"; $0.weight = 0.1 } != title { $0.family = "Futura"; $0.weight = 1 })
    }

    /// Large letters dragged to an edge used to be cut in half.
    @Test(arguments: [Float(0.03), 0.97]) func staysWhole(y: Float) {
        /// How many pixels of each row the letters darken.
        func rows(_ place: Float) -> [Int] {
            let picture = title { $0.size = 0.25; $0.y = place }, empty = title { $0.opacity = 0 }
            var counts = [Int](repeating: 0, count: 300)
            for k in 0..<300 * 480 where abs(Int(picture[k * 4 + 1]) - Int(empty[k * 4 + 1])) > 60 { counts[k / 480] += 1 }
            return counts
        }
        let edge = rows(y), middle = rows(0.5)
        #expect(edge.reduce(0, +) > middle.reduce(0, +) * 97 / 100)
        #expect(edge[0..<3].allSatisfy { $0 == 0 } && edge[297...].allSatisfy { $0 == 0 })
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

/// Each look must draw something, keep a third of the frame quiet if it is drawn on a ground, and draw it the same way twice.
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
        // A photograph has no flat ground to measure.
        #expect(look.scene.isReal || quiet > pixels / 3, "\(look.name) is crowded: \(quiet * 100 / pixels)% quiet")
        #expect(first == picture(), "\(look.name) is not repeatable")
    }
}

/// While the music stands still the renderer keeps the picture it has. It must never be out of date.
@Suite(.serialized) struct KeptPictureTests {
    private static let song = Composer.compose(seed: 7, mood: .voyage)
    private func pixels(_ renderer: StillRenderer, _ input: FrameInput) -> Data { renderer.image(input).dataProvider!.data! as Data }

    @Test(arguments: ["Daylight", "Zenith", "Stream", "Real Piano", "Harmony Map", "White Nave", "Meadow"]) func isNeverOutOfDate(name: String) {
        let field = SongField(device: RenderContext.shared.device, song: Self.song)
        let look = LookLibrary.builtIn.first { $0.name == name }!
        field.recolor(look, hidden: [])
        let renderer = StillRenderer(width: 480, height: 300)
        var input = FrameInput(field: field, look: look, time: 40, dt: 1.0 / 60, wall: 40)
        input.title = "Meridian"
        func check(_ label: String) {
            let kept = pixels(renderer, input), fresh = pixels(StillRenderer(width: 480, height: 300), input)
            #expect(kept == fresh, "\(name) after \(label)")
        }
        check("the first frame")
        // Only the grain and scenes that move by themselves follow the wall clock.
        input.wall += 0.4; check("a pause")
        input.time = 70; check("a jump")
        input.wall += 0.4; check("another pause")
        field.recolor(look, hidden: [0]); check("hiding a track")
        input.look.set(Schema.shared[9], 0.5); check("changing the exposure")
        input.title = "Another"; input.time = 1; check("a new title")
    }

    @Test func restsOnlyWhenNothingChanges() {
        let field = SongField(device: RenderContext.shared.device, song: Self.song), renderer = StillRenderer(width: 480, height: 300)
        func rests(_ name: String, _ change: (inout FrameInput) -> Void) -> Bool {
            let look = LookLibrary.builtIn.first { $0.name == name }!
            var input = FrameInput(field: field, look: look, time: 40, dt: 1.0 / 60, wall: 40)
            _ = renderer.image(input)
            change(&input)
            return renderer.renderer.wouldRepeat(input)
        }
        #expect(rests("Zenith") { $0.wall += 1 })
        #expect(!rests("Zenith") { $0.time += 0.01 })
        #expect(!rests("Zenith") { $0.titleShade = 0.5 })
        #expect(!rests("Zenith") { $0.look.palette = LookLibrary.palettes[0] })
        // Film grain moves, and so does the light in the nave.
        #expect(!rests("Daylight") { $0.wall += 1 })
        #expect(!rests("White Nave") { $0.wall += 1 })
    }
}

@Suite struct LiveTests {
    @Test func namesWhatIsHeld() {
        #expect(SongAnalysis.chord(of: [48, 60, 64, 67], at: 0)?.name(in: Key(tonic: 0, isMinor: false)) == "C")
        #expect(SongAnalysis.chord(of: [57, 60, 64], at: 0)?.name(in: Key(tonic: 0, isMinor: false)) == "Am")
        #expect(SongAnalysis.chord(of: [59, 62, 65, 67], at: 0)?.name(in: Key(tonic: 0, isMinor: false)) == "G7/B")
        #expect(SongAnalysis.chord(of: [60, 67], at: 0) == nil)
    }

    @Test func followsAPlayer() {
        let field = LiveField(device: RenderContext.shared.device)
        for (index, pitch) in [UInt8(60), 64, 67].enumerated() { field.noteOn(pitch, velocity: 90, channel: 0, at: Double(index) * 0.5) }
        #expect(field.dot(at: 1.4).from == 67)
        #expect(field.chord(at: 1.4)?.name(in: Key(tonic: 0, isMinor: false)) == "C")
        #expect(field.melody(from: 0, to: 2).count == 3)
        #expect(field.keys(at: 1.4)[64].held == 1)
        field.noteOff(64, channel: 0, at: 1.5)
        #expect(field.keys(at: 1.6)[64].held == 0)
    }

    @Test func aTakeHoldsEverythingThatWasPlayed() throws {
        let field = LiveField(device: RenderContext.shared.device)
        #expect(field.take(until: 3) == nil)
        field.control(0xB0, 64, 127, at: 4.5)
        field.noteOn(60, velocity: 90, channel: 0, at: 5)
        field.noteOff(60, channel: 0, at: 5.5)
        #expect(field.pedal(at: 5.6) == 1 && field.damped(after: 5.5) == .infinity)
        field.control(0xB0, 64, 0, at: 6)
        field.noteOn(64, velocity: 70, channel: 0, at: 6.5)
        #expect(field.pedal(at: 6.2) == 0 && field.damped(after: 5.5) == 6)

        let take = try #require(field.take(until: 8))
        #expect(take.notes.map(\.start) == [0, 1.5] && take.notes.map(\.end) == [0.5, 3])
        #expect(take.events.map(\.time) == [0, 1] && take.events.map(\.data2) == [127, 0])
    }

    @Test func drumsAloneAreStillDrawn() {
        let track = Track(id: 0, name: "Drums", channel: 9, program: 0)
        let notes = (0..<8).map { Note(id: 0, pitch: 36, velocity: 100, channel: 9, track: 0, start: Double($0) * 0.5, end: Double($0) * 0.5 + 0.1) }
        let song = Song(title: "Beat", notes: notes, tracks: [track], tempo: TempoMap(ticksPerQuarter: 480, tempoEvents: [], meterEvents: []))
        #expect(song.lead.count == 8 && song.pitchRange == 36...36)
    }
}

@Suite(.serialized) struct GrandTests {
    private static let gpu = RenderContext.shared

    private func song(_ pitches: [UInt8], pedal: ClosedRange<Double>? = nil) -> Song {
        let notes = pitches.map { Note(id: 0, pitch: $0, velocity: 110, channel: 0, track: 0, start: 1, end: 2) }
        var events: [ControlEvent] = []
        if let pedal { events = [(pedal.lowerBound, 127), (pedal.upperBound, 0)].map { ControlEvent(time: $0.0, status: 0xB0, data1: 64, data2: $0.1, track: 0) } }
        return Song(title: "Test", notes: notes, tracks: [Track(id: 0, name: "Piano", channel: 0, program: 0)], tempo: TempoMap(ticksPerQuarter: 480, tempoEvents: [], meterEvents: []), events: events)
    }

    @Test(arguments: ["overhead", "keys"]) func isAWholeInstrument(view: String) {
        let sheet = GrandPictures.load(view, small: true, gpu: Self.gpu).sheet
        #expect(sheet.wires.count == 243)
        #expect(Set(sheet.wires.map(\.note)) == Set(1...88))
    }

    /// Where the picture changes when one key goes down: the middle of the change, among pixels that `counts` accepts, as shares of the picture.
    private func change(_ look: Look, _ pitch: UInt8, counts: (Double, Double) -> Bool) -> (x: Double, y: Double, total: Double) {
        let still = StillRenderer(width: 600, height: 400)
        func picture(_ time: Double) -> [UInt8] {
            let field = SongField(device: Self.gpu.device, song: song([pitch]))
            var look = look
            look.words = []
            look.set(Schema.shared[6], 0)
            look.set(Schema.shared[0], 0)
            field.recolor(look, hidden: [])
            return [UInt8](still.image(FrameInput(field: field, look: look, time: time, dt: 0, wall: 0)).dataProvider!.data! as Data)
        }
        let rest = picture(0.5), held = picture(1.2)
        #expect(picture(0.5) == rest)
        var x = 0.0, y = 0.0, total = 0.0
        for v in 0..<400 { for u in 0..<600 where counts((Double(u) + 0.5) / 600, (Double(v) + 0.5) / 400) {
            let i = (v * 600 + u) * 4, d = Double(abs(Int(rest[i]) - Int(held[i])) + abs(Int(rest[i + 1]) - Int(held[i + 1])) + abs(Int(rest[i + 2]) - Int(held[i + 2])))
            guard d > 12 else { continue }
            total += d
            x += d * (Double(u) + 0.5) / 600
            y += d * (Double(v) + 0.5) / 400
        } }
        return (x / total, y / total, total)
    }

    /// Pressing one key must change that key, and leave the others alone.
    @Test(arguments: [UInt8(28), 60, 61, 96]) func playsTheRightKey(pitch: UInt8) {
        let key = View.overhead.project(SIMD3(Keys.x(Int(pitch) - 20), Keys.front, 0)).uv, back = View.overhead.project(SIMD3(0, Keys.back, 0)).uv
        let found = change(LookLibrary.builtIn.first { $0.scene == .grand }!, pitch) { x, _ in x < Double(back.x) }
        #expect(found.total > 200)
        #expect(abs(found.y - Double(key.y)) < 0.012)
    }

    /// The same through a camera that has no prepared pictures, where notes, keys and strings all go through its perspective.
    @Test(arguments: [("Pianist", UInt8(40)), ("Keyboard", 76)]) func playsTheRightKeyFromAnywhere(place: String, pitch: UInt8) {
        var look = LookLibrary.builtIn.first { $0.scene == .keys }!
        look.camera = PianoCamera.places.first { $0.name == place }!.camera
        let view = look.camera!.view(aspect: 1.5), x = Keys.x(Int(pitch) - 20)
        let front = view.project(SIMD3(x, Keys.front, -0.005)).uv
        let found = change(look, pitch) { u, v in hypot(u - Double(front.x), v - Double(front.y)) < 0.12 && v > Double(front.y) - 0.03 }
        #expect(found.total > 200)
        #expect(abs(found.x - Double(front.x)) < 0.02)
        #expect(abs(found.y - Double(front.y)) < 0.03)
    }

    /// Wide windows show the keyboard and tall ones the whole piano. A window can change shape while the first of them is still loading.
    @Test func showsTheRightPictureAfterAResize() async throws {
        let look = LookLibrary.builtIn.first { $0.scene == .keys }!, field = SongField(device: Self.gpu.device, song: song([60]))
        field.recolor(look, hidden: [])
        var input = FrameInput(field: field, look: look, time: 0.5, dt: 1.0 / 60, wall: 0)
        let screen = Renderer(Self.gpu), still = StillRenderer(width: 300, height: 480)
        func frame(_ width: Int, _ height: Int) -> Data {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .shared
            let target = Self.gpu.device.makeTexture(descriptor: descriptor)!, commands = Self.gpu.queue.makeCommandBuffer()!
            screen.draw(input, to: target, commands: commands, output: .file)
            commands.commit()
            commands.waitUntilCompleted()
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            target.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            return Data(bytes)
        }
        _ = frame(480, 300)
        var isRight = false
        for _ in 0..<60 where !isRight {
            input.wall += 1
            isRight = frame(300, 480) == still.image(input).dataProvider!.data! as Data
            if !isRight { try await Task.sleep(for: .milliseconds(50)) }
        }
        #expect(isRight)
    }

    /// A picture from a new place can take a minute, and whoever stopped a film should not have to wait for it.
    @Test func canBeCalledOff() throws {
        let view = PianoCamera(turn: 12, tilt: 37, distance: 2, y: 0.4).view(aspect: 1.5)
        let order = Darkroom.Order(view: view, width: 1920, height: 1280, samples: 64), began = Date()
        #expect(try Darkroom.shared.develop(order, gpu: Self.gpu, isCancelled: { Date().timeIntervalSince(began) > 0.3 }) == nil)
        #expect(Date().timeIntervalSince(began) < 2)
    }

    @Test func cameraStaysInTheRoom() throws {
        var camera = PianoCamera.above(.keys)
        camera.orbit(200, 40)
        #expect(camera.turn == -160 && camera.tilt == 90)
        camera.orbit(0, -200); camera.zoom(100)
        #expect(camera.tilt == PianoCamera.tilts.lowerBound && camera.distance == PianoCamera.distances.upperBound)
        for _ in 0..<50 { camera.slide(1, 1) }
        #expect(PianoCamera.xs.contains(camera.x) && PianoCamera.ys.contains(camera.y) && PianoCamera.zs.contains(camera.z))
        // Far enough that the piano, 1.5 m wide, can leave the middle altogether.
        #expect(abs(camera.x) == PianoCamera.xs.upperBound)
        #expect(camera.nearXs.contains(camera.x) && PianoCamera.places[1].camera.nearXs.upperBound < 1.5)
        var look = LookLibrary.builtIn[0]
        look.camera = camera
        #expect(try JSONDecoder().decode(Look.self, from: JSONEncoder().encode(look)).camera == camera)
        // What the camera aims at is in the middle of its picture.
        let place = PianoCamera.places[2].camera, middle = place.view(aspect: 1.5).project(SIMD3(place.x, place.y, place.z)).uv
        #expect(abs(middle.x - 0.5) < 0.01 && abs(middle.y - 0.5) < 0.01)
    }

    /// Every pedal moves its own part of the picture and leaves the others alone.
    @Test(arguments: [false, true]) func pedalsGoDown(isSymbol: Bool) {
        var look = LookLibrary.builtIn[0]
        for i in look.words.indices { look.words[i].isOn = look.words[i].kind == .pedals }
        look.words[look.words.count - 1].isSymbol = isSymbol
        look.words[look.words.count - 1].size = 0.25
        look.set(Schema.shared[6], 0)
        func picture(_ controller: UInt8?) -> [UInt8] {
            let events = controller.map { [ControlEvent(time: 1, status: 0xB0, data1: $0, data2: 127, track: 0)] } ?? []
            let song = Song(title: "", notes: [Note(id: 0, pitch: 60, velocity: 90, channel: 0, track: 0, start: 0, end: 4)], tracks: [Track(id: 0, name: "Piano", channel: 0, program: 0)],
                            tempo: TempoMap(ticksPerQuarter: 480, tempoEvents: [], meterEvents: []), events: events)
            let field = SongField(device: Self.gpu.device, song: song)
            return [UInt8](StillRenderer(width: 960, height: 600).image(FrameInput(field: field, look: look, time: 3, dt: 0, wall: 0)).dataProvider!.data! as Data)
        }
        let rest = picture(nil)
        var middles: [Double] = []
        for controller in [UInt8(67), 66, 64] {
            let down = picture(controller), changed = stride(from: 0, to: rest.count, by: 4).filter { k in (0..<3).contains { abs(Int(rest[k + $0]) - Int(down[k + $0])) > 24 } }.map { $0 / 4 % 960 }
            #expect(changed.count > 200, "\(controller)")
            middles.append(Double(changed.reduce(0, +)) / Double(max(1, changed.count)))
        }
        #expect(middles[1] - middles[0] > 40 && middles[2] - middles[1] > 40)
    }

    @Test func lidCoversTheStrings() throws {
        var look = LookLibrary.builtIn[0]
        look.hasLid = true
        #expect(try JSONDecoder().decode(Look.self, from: JSONEncoder().encode(look)).hasLid)
        #expect(PianoCamera.place(2, hasLid: true) != PianoCamera.places[2].camera && PianoCamera.place(0, hasLid: true) == PianoCamera.places[0].camera)
        // Seen from above, the bass strings are behind it. It must not share its stored pictures with the open piano.
        let view = look.standpoint.view(aspect: 1.5), order = Darkroom.Order(view: view, width: 360, height: 240, samples: 1), lidded = Darkroom.Order(view: view, width: 360, height: 240, samples: 1, hasLid: true)
        #expect(order.name != lidded.name)
        let studio = Studio(shader: GrandPictures.assets.appending(path: "Trace.metal"), denoiser: nil)
        func open() throws -> Int { try studio.preview(PianoCamera.above(.grand).view(aspect: 1.5), width: 360, height: 240, samples: 1).keys.count { $0 == 254 } }
        let without = try open()
        studio.hasLid = true
        #expect(try without > 500 && open() * 5 < without)
    }

    @Test func dampersFollowThePedal() {
        let field = SongField(device: Self.gpu.device, song: song([60], pedal: 1.5...4))
        #expect(field.pedal(at: 1.4) == 0 && field.pedal(at: 3) == 1 && field.pedal(at: 4.1) == 0)
        #expect(field.damped(after: 2) == 4 && field.damped(after: 1.2) == 1.2)
    }
}
