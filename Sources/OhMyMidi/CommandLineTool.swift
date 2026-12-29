import Foundation
import OMMCore
import OMMRender

/// `OhMyMidi snapshot`, `export`, `bench`, `icon` and `check-shaders` run without opening a window.
enum CommandLineTool {
    static func run(_ arguments: [String]) -> Bool {
        if arguments.count > 1, arguments[1] == "check-shaders" {
            let errors = RenderContext.shared.shaderErrors()
            print(errors.isEmpty ? "All shaders compile" : errors.joined(separator: "\n"))
            exit(errors.isEmpty ? 0 : 1)
        }
        if arguments.count > 2, arguments[1] == "icon" {
            do { try IconArt.writeIconset(to: URL(fileURLWithPath: arguments[2])) } catch { print(error); exit(1) }
            return true
        }
        guard arguments.count > 1, ["snapshot", "export", "bench"].contains(arguments[1]) else { return false }
        var options: [String: String] = [:]
        var index = 2
        while index + 1 < arguments.count {
            options[arguments[index].trimmingCharacters(in: CharacterSet(charactersIn: "-"))] = arguments[index + 1].replacingOccurrences(of: "+", with: " ")
            index += 2
        }
        if arguments[1] == "bench" {
            bench(options)
            return true
        }
        let song = song(options["song"] ?? "voyage")
        let size = (options["size"] ?? "1600x1000").split(separator: "x").compactMap { Int($0) }
        let output = URL(fileURLWithPath: options["out"] ?? "snapshot.png")
        let scale = Float(options["scale"] ?? "") ?? Float(size[1]) / 900

        var look = LookLibrary.builtIn[0]
        if let name = options["look"], let match = LookLibrary.builtIn.first(where: { $0.name.lowercased() == name.lowercased() }) { look = match }
        if let scene = options["scene"].flatMap(SceneKind.init(rawValue:)), look.scene != scene {
            look = LookLibrary.builtIn.first { $0.scene == scene } ?? look
        }
        for pair in (options["set"] ?? "").split(separator: ",") {
            let parts = pair.split(separator: "=").map(String.init)
            if parts.count == 2, let spec = Schema.all(for: look.scene).first(where: { $0.key == parts[0] }), let value = Float(parts[1]) { look.set(spec, value) }
        }
        look.hasLid = options["lid"] == "1"
        // turn,tilt,distance,x,y,z, or the name of a place
        if let camera = options["camera"] {
            let v = camera.split(separator: ",").compactMap { Float($0) }
            look.camera = v.count == 6 ? PianoCamera(turn: v[0], tilt: v[1], distance: v[2], x: v[3], y: v[4], z: v[5]) : PianoCamera.places.firstIndex { $0.name.lowercased() == camera.lowercased() }.map { PianoCamera.place($0, hasLid: look.hasLid) }
        }
        // A picture's path, and how dim and how soft it is: photo.jpg,0.3,0
        if let parts = options["backdrop"]?.split(separator: ",").map(String.init), let file = try? Backdrops.shared.add(URL(fileURLWithPath: parts[0])) {
            look.backdrop = Backdrop(file: file)
            if parts.count > 1 { look.backdrop?.dimming = Float(parts[1]) ?? 0 }
            if parts.count > 2 { look.backdrop?.blur = Float(parts[2]) ?? 0 }
        }
        if options["words"] == nil { for i in look.words.indices { look.words[i].isOn = false } }
        // `--words 1` shows the usual ones, `--words lyric+bar` exactly those.
        if let words = options["words"] {
            let named = words.split(separator: " ").compactMap { WordItem.Kind(rawValue: String($0)) }
            // `--symbol 1` draws the pedals as a symbol.
            for i in look.words.indices where options["symbol"] == "1" { look.words[i].isSymbol = true }
            for i in look.words.indices { look.words[i].isOn = (named.isEmpty ? [.title, .composer, .chord] : named).contains(look.words[i].kind) || named.isEmpty && look.words[i].isOn }
        }

        // Applies to the title and the composer: a family, and any of italic, capitals, accent.
        if let font = options["font"]?.split(separator: ",").map(String.init) {
            for i in look.words.indices where [.title, .composer].contains(look.words[i].kind) {
                look.words[i].family = font[0]
                look.words[i].isItalic = font.contains("italic")
                look.words[i].isUppercase = font.contains("capitals")
                look.words[i].color = font.contains("accent") ? "accent" : nil
                look.words[i].spacing = font.contains("capitals") ? 0.12 : 0
            }
        }

        if arguments[1] == "export" {
            var settings = ExportSettings()
            settings.lines = min(size[0], size[1])
            settings.shape = size[0] == size[1] ? .square : size[0] < size[1] ? .tall : .wide
            settings.fps = Int(options["fps"] ?? "") ?? 60
            settings.codec = output.pathExtension == "mov" ? .prores : options["codec"] == "h264" ? .h264 : .hevc
            settings.isTransparent = options["transparent"] != nil
            let from = Double(options["from"] ?? "") ?? -0.8, to = Double(options["to"] ?? "") ?? song.duration + 1.8
            let bank = options["bank"].map { SoundBank(name: "", url: URL(fileURLWithPath: $0)) } ?? .system
            let started = Date()
            do {
                try Exporter().run(.init(song: song, look: look, hidden: [], leadTrack: nil, bank: bank, recording: nil, range: from...to, settings: settings, url: output))
                print("\(output.lastPathComponent): \(String(format: "%.1f", to - from))s of video in \(String(format: "%.1f", Date().timeIntervalSince(started)))s")
            } catch { print("Export failed: \(error.localizedDescription)"); exit(1) }
            return true
        }

        let field = SongField(device: RenderContext.shared.device, song: song)
        field.recolor(look, hidden: [])
        let still = StillRenderer(width: size[0], height: size[1])
        let started = Date()
        for value in (options["time"] ?? "20").split(separator: ",") {
            let time = Double(value) ?? 20
            var input = FrameInput(field: field, look: look, time: time, dt: 1.0 / 60, wall: time + 3)
            input.transparent = options["transparent"] != nil
            input.scale = scale
            input.title = song.title
            input.composer = song.composer
            input.lyric = song.lyricLines.last { $0.start <= input.time && input.time < $0.end }
            let many = (options["time"] ?? "").contains(",")
            let url = many ? output.deletingPathExtension().appendingPathExtension("\(value).png") : output
            do { try StillRenderer.writePNG(still.image(input), to: url) } catch { print("Could not write \(url.path): \(error)") }
        }
        print("\(look.name) · \(song.title) · \(String(format: "%.2f", Date().timeIntervalSince(started)))s")
        return true
    }

    /// GPU and CPU time per look at the native resolution of a 14-inch MacBook Pro, and the time it takes to open the song.
    private static func bench(_ options: [String: String]) {
        func timed<T>(_ label: String, _ work: () -> T) -> T {
            let start = Date(), result = work()
            print("\(label.padding(toLength: 18, withPad: " ", startingAt: 0)) \(String(format: "%8.2f", Date().timeIntervalSince(start) * 1000)) ms")
            return result
        }
        let song = timed("open") { song(options["song"] ?? "voyage") }
        let field = timed("prepare") { SongField(device: RenderContext.shared.device, song: song) }
        timed("colour") { field.recolor(LookLibrary.builtIn[0], hidden: []) }
        for look in LookLibrary.builtIn where options["look"] == nil || look.name == options["look"] {
            field.recolor(look, hidden: [])
            var input = FrameInput(field: field, look: look, time: Double(options["time"] ?? "") ?? 66, dt: 1.0 / 60, wall: 66)
            input.scale = 2
            let cost = StillRenderer(width: 3024, height: 1800).cost(input)
            print("\(look.name.padding(toLength: 18, withPad: " ", startingAt: 0)) \(String(format: "%5.2f", cost.gpu * 1000)) ms GPU \(String(format: "%6.3f", cost.cpu * 1000)) ms CPU")
        }
    }

    private static func song(_ name: String) -> Song {
        switch name {
        case "prelude": return Composer.preludeInC()
        case "canon": return Composer.canonInD()
        default:
            if let mood = Mood(rawValue: name) { return Composer.compose(seed: 7, mood: mood) }
            do { return try MIDIFile.load(URL(fileURLWithPath: name)) } catch { print("\(name): \(error.localizedDescription)"); exit(1) }
        }
    }
}
