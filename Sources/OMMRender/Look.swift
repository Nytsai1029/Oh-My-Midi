import Foundation
import OMMCore
import OMMGrand
import simd

public enum SceneKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case roll, keys, zenith, stream, grand, line, ink, strings, record, lattice, nave, garden, lab
    public var id: String { rawValue }
    public static let rolls: [SceneKind] = [.roll, .keys, .zenith, .stream]
    public static let stage: [SceneKind] = allCases.filter { !rolls.contains($0) }
    public var isRoll: Bool { Self.rolls.contains(self) }
    /// Scenes built from pictures of a real instrument.
    public var isReal: Bool { self == .keys || self == .grand }

    public var name: String {
        switch self {
        case .roll: "Drawn"
        case .keys: "Real Piano"
        case .zenith: "Zenith"
        case .stream: "Stream"
        case .grand: "Concert Grand"
        case .line: "Line"
        case .ink: "Ink"
        case .strings: "Strings"
        case .record: "Record"
        case .lattice: "Lattice"
        case .nave: "Nave"
        case .garden: "Garden"
        case .lab: "Shader Lab"
        }
    }

    /// Scenes whose picture is lit by the notes themselves.
    public var isLit: Bool { [.roll, .keys, .grand, .line, .strings, .record, .lattice].contains(self) }
}

public enum ColorMapping: String, Codable, CaseIterable, Sendable, Identifiable {
    case lead, track, pitch, register, velocity, harmony
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .lead: "Melody"
        case .track: "Track"
        case .pitch: "Pitch"
        case .register: "Register"
        case .velocity: "Velocity"
        case .harmony: "Harmony"
        }
    }
}

public struct Palette: Codable, Hashable, Sendable, Identifiable {
    public var name: String
    /// Lower and upper colour of the background.
    public var ground: String
    public var ground2: String
    public var ink: String
    public var accent: String
    /// Used only by the multi-colour mappings.
    public var colors: [String]
    public var id: String { name }

    public init(_ name: String, ground: String, ground2: String, ink: String, accent: String, colors: [String]) {
        self.name = name
        self.ground = ground
        self.ground2 = ground2
        self.ink = ink
        self.accent = accent
        self.colors = colors
    }

    /// Dark ink on a light ground. Decides whether sounding notes deepen or light up.
    public var isLight: Bool { LCH(LinearColor(hex: ground)).l > LCH(LinearColor(hex: ink)).l }

    /// The colour, moved towards the ink where it would be lost on the ground. Blends between two colours can run right through that.
    func standingOut(_ color: LinearColor) -> LinearColor {
        let ground = LCH(LinearColor(hex: ground))
        var lch = LCH(color)
        func ab(_ c: LCH) -> SIMD2<Float> { SIMD2(cos(c.h * 2 * .pi), sin(c.h * 2 * .pi)) * c.c }
        let apart: Float = 0.16, aside = simd_length_squared(ab(lch) - ab(ground)), step = lch.l - ground.l
        guard aside + step * step < apart * apart else { return color }
        lch.l = ground.l + (isLight ? -1 : 1) * (apart * apart - aside).squareRoot()
        return lch.color
    }

    public static func contrast(_ a: String, _ b: String) -> Float {
        func y(_ hex: String) -> Float {
            let s = LinearColor(hex: hex).srgb
            return 0.2126 * LinearColor.decode(s.x) + 0.7152 * LinearColor.decode(s.y) + 0.0722 * LinearColor.decode(s.z)
        }
        let (low, high) = (min(y(a), y(b)), max(y(a), y(b)))
        return (high + 0.05) / (low + 0.05)
    }

    /// One colour over another at an opacity, as the interface mixes them.
    static func over(_ ground: String, _ ink: String, _ opacity: Float) -> String {
        let a = LinearColor(hex: ground).srgb, b = LinearColor(hex: ink).srgb, m = a + (b - a) * opacity
        return [m.x, m.y, m.z].map { String(format: "%02X", Int(min(1, max(0, $0)) * 255 + 0.5)) }.joined()
    }

    /// What panels are painted with, so that everything on them can be read whatever the look's colours.
    public struct Panel: Sendable {
        /// The look's own ground, or a deeper one where that leaves no room between full and quiet text.
        public var ground: String
        /// The look's accent, or its ink where the accent would be lost on that ground.
        public var accent: String
        /// Opacity of the ink in quiet text and in marks, here and in quiet text over the picture.
        public var quiet: Float, mark: Float, quietOverPicture: Float
    }
    public var panel: Panel {
        var ground = ground
        for depth in stride(from: Float(0.04), through: 0.8, by: 0.04) where Self.contrast(ink, ground) < 7 { ground = Self.over(self.ground, isLight ? "FFFFFF" : "000000", depth) }
        // Text lies on the filled part of a bar at worst.
        let bar = Self.over(Self.over(ground, ink, 0.06), ink, 0.08)
        func least(_ from: Float, _ contrast: Float, on ground: String) -> Float { stride(from: from, to: 1, by: 0.02).first { Self.contrast(Self.over(ground, ink, $0), ground) >= contrast } ?? 1 }
        return Panel(ground: ground, accent: Self.contrast(accent, ground) >= 3 ? accent : ink, quiet: least(0.72, 4.5, on: bar), mark: least(0.58, 3, on: bar), quietOverPicture: least(0.72, 4.5, on: self.ground))
    }
}

public struct Patch: Codable, Hashable, Sendable, Identifiable {
    public var signal: Signal
    public var target: String
    /// Share of the parameter's range added when the signal is at full scale. May be negative.
    public var amount: Float
    public var id: String { target + "." + signal.rawValue }
    public init(signal: Signal, target: String, amount: Float) {
        self.signal = signal
        self.target = target
        self.amount = amount
    }
}

public struct WordItem: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case title, composer, chord, lyric, bar, counter, custom, pedals }
    public enum Face: String, Codable, CaseIterable, Sendable { case sans, wide, serif, rounded, condensed }

    public var kind: Kind
    public var isOn = false
    public var text = ""
    public var face: Face = .sans
    public var weight: Float = 0.5
    /// Cap size as a share of the picture's height.
    public var size: Float = 0.05
    public var x: Float = 0.5
    public var y: Float = 0.5
    /// Titles can leave once the music is under way.
    public var introOnly = false
    /// An installed font family. Without one, or where it is not installed, `face` is used.
    public var family: String?
    public var isItalic = false
    public var isUppercase = false
    /// Extra space between letters, as a share of the type size.
    public var spacing: Float = 0
    public var opacity: Float = 1
    /// Nil for the look's ink, "accent" for its accent, or a colour of its own.
    public var color: String?
    /// Whether the pedals are a plain symbol in that colour instead of a photograph.
    public var isSymbol = false
    public var id: String { kind.rawValue }

    public init(_ kind: Kind, isOn: Bool = false, face: Face = .sans, weight: Float = 0.5, size: Float = 0.05, x: Float, y: Float, introOnly: Bool = false) {
        self.kind = kind
        self.isOn = isOn
        self.face = face
        self.weight = weight
        self.size = size
        self.x = x
        self.y = y
        self.introOnly = introOnly
    }

    /// Looks saved by earlier versions lack the newer settings.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(Kind.self, forKey: .kind)
        self = Self.defaults.first { $0.kind == kind } ?? WordItem(kind, x: 0.5, y: 0.5)
        isOn = try c.decodeIfPresent(Bool.self, forKey: .isOn) ?? isOn
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? text
        face = try c.decodeIfPresent(Face.self, forKey: .face) ?? face
        weight = try c.decodeIfPresent(Float.self, forKey: .weight) ?? weight
        size = try c.decodeIfPresent(Float.self, forKey: .size) ?? size
        x = try c.decodeIfPresent(Float.self, forKey: .x) ?? x
        y = try c.decodeIfPresent(Float.self, forKey: .y) ?? y
        introOnly = try c.decodeIfPresent(Bool.self, forKey: .introOnly) ?? false
        family = try c.decodeIfPresent(String.self, forKey: .family)
        isItalic = try c.decodeIfPresent(Bool.self, forKey: .isItalic) ?? false
        isUppercase = try c.decodeIfPresent(Bool.self, forKey: .isUppercase) ?? false
        spacing = try c.decodeIfPresent(Float.self, forKey: .spacing) ?? 0
        opacity = try c.decodeIfPresent(Float.self, forKey: .opacity) ?? 1
        color = try c.decodeIfPresent(String.self, forKey: .color)
        isSymbol = try c.decodeIfPresent(Bool.self, forKey: .isSymbol) ?? false
    }

    public static let defaults: [WordItem] = [
        WordItem(.title, isOn: true, face: .sans, weight: 0.70, size: 0.072, x: 0.05, y: 0.115, introOnly: true),
        WordItem(.composer, isOn: true, face: .sans, weight: 0.42, size: 0.018, x: 0.05, y: 0.185, introOnly: true),
        WordItem(.chord, face: .sans, weight: 0.42, size: 0.072, x: 0.95, y: 0.115),
        WordItem(.lyric, face: .serif, weight: 0.42, size: 0.045, x: 0.05, y: 0.86),
        WordItem(.bar, face: .sans, weight: 0.42, size: 0.018, x: 0.95, y: 0.95),
        WordItem(.counter, face: .condensed, weight: 0.6, size: 0.022, x: 0.98, y: 0.12),
        WordItem(.custom, face: .sans, weight: 0.5, size: 0.018, x: 0.05, y: 0.95),
        WordItem(.pedals, size: 0.10, x: 0.95, y: 0.86),
    ]
}

/// Where a free camera stands, seen from the point it looks at. Angles in degrees, lengths in metres.
public struct PianoCamera: Codable, Hashable, Sendable {
    /// 0 is the player's side, 90 the treble side, 180 the tail.
    public var turn: Float
    /// 90 looks straight down.
    public var tilt: Float
    public var distance: Float
    /// The point it looks at: from bass to treble, from the player to the tail, and up from the key tops.
    public var x: Float, y: Float, z: Float

    public init(turn: Float, tilt: Float, distance: Float, x: Float = 0, y: Float, z: Float = 0) {
        self.turn = turn; self.tilt = tilt; self.distance = distance; self.x = x; self.y = y; self.z = z
    }

    public static let turns: ClosedRange<Float> = -180...180, tilts: ClosedRange<Float> = 4...90, distances: ClosedRange<Float> = 0.6...6
    /// Far enough to put the piano at any edge of the picture.
    public static let xs: ClosedRange<Float> = -4...4, ys: ClosedRange<Float> = -4...6, zs: ClosedRange<Float> = -0.6...1.5
    /// The part of that in which some of the piano stays in sight from this far, so that a slider is fine enough close up.
    public var nearXs: ClosedRange<Float> { Self.reach(0, 0.75 + distance * 0.5, x, Self.xs) }
    public var nearYs: ClosedRange<Float> { Self.reach(1.05, 1.65 + distance * 0.4, y, Self.ys) }
    private static func reach(_ middle: Float, _ half: Float, _ now: Float, _ all: ClosedRange<Float>) -> ClosedRange<Float> {
        max(all.lowerBound, min(now, middle - half))...min(all.upperBound, max(now, middle + half))
    }

    public static let places: [(name: String, camera: PianoCamera)] = [
        ("Pianist", PianoCamera(turn: 0, tilt: 40, distance: 1.6, y: 0.50, z: 0.05)),
        ("Keyboard", PianoCamera(turn: -34, tilt: 24, distance: 1.15, x: 0.02, y: 0.20)),
        ("Audience", PianoCamera(turn: 62, tilt: 20, distance: 3.9, y: 1.15, z: -0.12)),
        ("Strings", PianoCamera(turn: 35, tilt: 30, distance: 1.25, x: 0, y: 0.92, z: 0.13)),
        ("Tail", PianoCamera(turn: -158, tilt: 32, distance: 3.4, y: 1.25)),
    ]

    /// Two of them have to stand elsewhere to take in the lid.
    private static let withLid = ["Audience": PianoCamera(turn: 68, tilt: 15, distance: 4.8, y: 1.15, z: 0.25), "Tail": PianoCamera(turn: 140, tilt: 17, distance: 4.6, y: 1.25, z: 0.27)]
    public static func place(_ index: Int, hasLid: Bool) -> PianoCamera { hasLid ? withLid[places[index].name] ?? places[index].camera : places[index].camera }

    /// The free camera closest to the fixed one above the keys or above the whole instrument. The raised lid comes nearer to it, and so needs more room.
    public static func above(_ scene: SceneKind, hasLid: Bool = false, isTall: Bool = false) -> PianoCamera {
        // Tall pictures stand the whole instrument on its keyboard.
        if isTall { return PianoCamera(turn: 0, tilt: 90, distance: 4.4, y: 1.335, z: 0.1) }
        return scene == .keys ? PianoCamera(turn: 0, tilt: 90, distance: 1.62, y: 0.405, z: 0.1) : PianoCamera(turn: 90, tilt: 90, distance: hasLid ? 3.8 : 3.3, y: 1.335, z: 0.1)
    }

    /// Moves round the point it looks at.
    public mutating func orbit(_ across: Float, _ down: Float) {
        turn = (turn + across + 540).truncatingRemainder(dividingBy: 360) - 180
        tilt = min(Self.tilts.upperBound, max(Self.tilts.lowerBound, tilt + down))
    }
    public mutating func zoom(_ factor: Float) { distance = min(Self.distances.upperBound, max(Self.distances.lowerBound, distance * factor)) }
    /// Slides sideways and up in the picture, by shares of its height.
    public mutating func slide(_ across: Float, _ up: Float) {
        let view = view(aspect: 1.5), step = distance * view.spread.y * 2, move = view.right * across * step + view.up * up * step
        func kept(_ v: Float, _ range: ClosedRange<Float>) -> Float { min(range.upperBound, max(range.lowerBound, v)) }
        x = kept(x + move.x, Self.xs); y = kept(y + move.y, Self.ys); z = kept(z + move.z, Self.zs)
    }

    /// Rounded, so that cameras no one could tell apart share their pictures.
    func view(aspect: Float) -> View {
        func round_(_ v: Float, _ step: Float) -> Float { (v / step).rounded() * step }
        return .around(SIMD3(round_(x, 0.005), round_(y, 0.005), round_(z, 0.005)), turn: round_(turn, 0.25), tilt: round_(tilt, 0.25), distance: round_(distance, 0.01), aspect: aspect)
    }
}

/// A picture in place of the ground.
public struct Backdrop: Codable, Hashable, Sendable {
    /// Its name among the `Backdrops`.
    public var file: String
    /// How far it recedes into the ground. Nil for as far as it takes to keep notes and words readable.
    public var dimming: Float?
    public var blur: Float
    public init(file: String, dimming: Float? = nil, blur: Float = 0) { self.file = file; self.dimming = dimming; self.blur = blur }
}

public struct ParameterSpec: Hashable, Sendable, Identifiable {
    /// How a value is told. Most have no unit of their own and count in hundredths.
    public enum Unit: Sendable { case share, count, seconds, metres, times, stops }

    public var key: String
    public var name: String
    public var range: ClosedRange<Float>
    public var standard: Float
    public var options: [String]
    public var unit = Unit.share
    public var id: String { key }
    public var isChoice: Bool { !options.isEmpty }

    init(_ key: String, _ name: String, _ range: ClosedRange<Float>, _ standard: Float, _ unit: Unit = .share) {
        self.key = key; self.name = name; self.range = range; self.standard = standard; self.unit = unit; options = []
    }
    init(_ key: String, _ name: String, options: [String], _ standard: Float = 0) {
        self.key = key; self.name = name; self.options = options; self.standard = standard
        range = 0...Float(max(1, options.count - 1))
    }
}

public enum Schema {
    /// Order matches `SharedParam` in Common.metal.
    public static let shared: [ParameterSpec] = [
        .init("glow", "Strength", 0...2, 0.8),
        .init("reach", "Reach", 0...1, 0.75),
        .init("ambient", "Daylight", 0...1, 0.5),
        .init("relief", "Texture", 0...1, 0.12),
        .init("wall", "Surface", options: ["Smooth", "Plaster", "Linen", "Brushed", "Paper"], 1),
        .init("bloom", "Bloom", 0...1, 0.08),
        .init("grain", "Grain", 0...1, 0.10),
        .init("vignette", "Vignette", 0...1, 0),
        .init("fringe", "Fringe", 0...1, 0),
        .init("exposure", "Exposure", -2...2, 0, .stops),
        .init("saturation", "Saturation", -1...1, 0),
        .init("contrast", "Contrast", -0.5...0.5, 0),
        .init("dot", "Melody ball", 0...2, 0),
        .init("temperature", "Temperature", -1...1, 0),
        .init("fade", "Faded blacks", 0...1, 0),
        .init("cinema", "Cinema bars", 0...1, 0),
    ]
    public static let light = Array(shared[0...4])
    public static let lens = [shared[9], shared[11], shared[10], shared[13], shared[14]] + shared[5...8] + [shared[15]]
    public static let dot = shared[12]

    /// Lights and playing of the real piano, in the order GrandScene reads them.
    private static func studio(softbox: Float, lamps: Float, room: Float, strings: Float, keys: Float) -> [ParameterSpec] {
        [
            .init("softbox", "Softbox", 0...2, softbox),
            .init("lamps", "Stage lamps", 0...2, lamps),
            .init("room", "Room light", 0...2, room),
            .init("warmth", "Warmth", -1...1, 0),
            .init("swing", "String swing", 0...4, 1.5),
            .init("stringLight", "String light", 0...2, strings),
            .init("keyLight", "Key light", 0...2, keys),
        ]
    }

    /// Order gives the index into `Frame.p` in each scene's shader.
    public static func scene(_ kind: SceneKind) -> [ParameterSpec] {
        switch kind {
        case .roll: [
            .init("direction", "Motion", options: ["Fall", "Rise", "Across"]),
            .init("seconds", "Look-ahead", 1.2...10, 4, .seconds),
            .init("keyboard", "Size", 0...1.6, 1),
            .init("round", "Corners", 0...1, 0.25),
            .init("width", "Note width", 0.2...1.15, 0.86),
            .init("material", "Material", options: ["Solid", "Glass", "Wire"]),
            .init("sparks", "Sparks", 0...1, 0),
            .init("grid", "Guides", 0...1, 0.4),
            .init("range", "Keys", options: ["Fit song", "All 88"]),
            .init("waiting", "Waiting notes", 0.1...1.6, 1),
        ]
        case .keys: [
            .init("direction", "Motion", options: ["Fall", "Rise"]),
            .init("seconds", "Look-ahead", 1.2...10, 3.5, .seconds),
            .init("width", "Note width", 0.2...1.1, 0.78),
            .init("round", "Corners", 0...1, 0.35),
        ] + studio(softbox: 0.42, lamps: 0.55, room: 0.6, strings: 0.5, keys: 1)
        case .zenith: [
            .init("seconds", "Look-ahead", 0.25...8, 2.4, .seconds),
            .init("keyboard", "Size", 0...1.6, 1),
            .init("border", "Outline", 0...3, 1),
            .init("shade", "Shading", 0...1, 0.8),
            .init("lanes", "Note width", options: ["As the keys", "All equal"]),
            .init("range", "Keys", options: ["Fit song", "All 88", "All 128"], 1),
            .init("flash", "Flash", 0...1, 0.8),
            .init("grid", "Bar lines", 0...1, 0),
        ]
        case .stream: [
            .init("seconds", "Time span", 2...20, 8, .seconds),
            .init("playhead", "Playhead", 0.05...0.95, 0.5),
            .init("spread", "Height", 0.2...1, 0.78),
            .init("weight", "Line weight", 0.4...3.5, 1),
            .init("line", "Line", options: ["Solid", "Fading", "Outline", "Brush"]),
            .init("round", "Corners", 0...1, 0),
            .init("depth", "Depth", 0...1, 0.4),
            .init("guide", "Playhead line", 0...1, 0),
            .init("grid", "Bar lines", 0...1, 0),
            .init("marker", "Marker", options: ["Diamond", "Circle", "Heart", "None"]),
            .init("size", "Marker size", 0.3...3, 1),
            .init("ripple", "Ripples", options: ["Rings", "Flare", "Sparks", "None"]),
            .init("strike", "When struck", options: ["Sink", "Pluck", "Stay"]),
            .init("amount", "Movement", 0...3, 1),
        ]
        case .grand: [
            .init("zoom", "Zoom", 1...2.5, 1, .times),
            .init("position", "Position", 0...1, 0.5),
            .init("drift", "Camera drift", 0...1, 0.3),
        ] + studio(softbox: 1, lamps: 1, room: 1, strings: 0.35, keys: 0.5)
        case .line: [
            .init("seconds", "Time span", 3...20, 9, .seconds),
            .init("playhead", "Playhead", 0.05...0.95, 0.38),
            .init("weight", "Line weight", 0.2...3, 1),
            .init("spread", "Height", 0.2...1, 0.56),
            .init("sway", "Sway", 0...1, 0.5),
            .init("voices", "Other voices", 0...1, 0.7),
            .init("trail", "Afterimage", 0...1, 0.6),
        ]
        case .ink: [
            .init("placement", "Placement", options: ["Keys", "Wander", "Ring"], 1),
            .init("drop", "Drop size", 0.1...2, 1.15),
            .init("flow", "Current", 0...1, 0.45),
            .init("swirl", "Swirl", 0...1, 0.28),
            .init("dry", "Drying", 0...1, 0.35),
            .init("strength", "Strength", 0.2...2, 1),
            .init("granulate", "Granulation", 0...1, 0.4),
            .init("rim", "Edges", 0...1, 0.5),
        ]
        case .strings: [
            .init("swing", "Swing", 0.1...2, 1),
            .init("ring", "Ring", 0.2...4, 1.6),
            .init("gauge", "Gauge", 0.3...3, 1),
            .init("curve", "Curve", 0...1, 0.6),
            .init("lean", "Lean", 0...1, 0.35),
            .init("overtones", "Overtones", 0...1, 0.4),
        ]
        case .record: [
            .init("turn", "Seconds per turn", 4...40, 16, .count),
            .init("groove", "Groove", 0...1, 0.5),
            .init("size", "Size", 0.5...2, 1.25),
            .init("offset", "Offset", 0...1, 0.62),
            .init("thick", "Note width", 0.3...2, 1),
            .init("memory", "Memory", 0...1, 0.75),
        ]
        case .lattice: [
            .init("zoom", "Zoom", 0.5...2, 1, .times),
            .init("follow", "Follow", 0...1, 0.6),
            .init("weight", "Weight", 0.3...2, 1),
            .init("path", "Path", 0...1, 0.7),
            .init("names", "Names", 0...1, 1),
        ]
        case .nave: [
            .init("speed", "Speed", 2...20, 7, .count),
            .init("eye", "Eye height", 0.2...3, 1.0, .metres),
            .init("haze", "Haze", 0...1, 0.45),
            .init("ribs", "Ribs", 0...1, 0.7),
            .init("floor", "Polish", 0...1, 0.45),
            .init("sway", "Camera sway", 0...1, 0.3),
        ]
        case .garden: [
            .init("bars", "Bars per bed", 2...32, 8, .count),
            .init("bloom", "Bloom size", 0.4...2, 1),
            .init("stems", "Stems", 0...1, 1),
            .init("wind", "Wind", 0...1, 0.4),
            .init("lift", "Paper lift", 0...1, 0.5),
            .init("cut", "Scissor cut", 0...1, 0.5),
        ]
        case .lab: (1...6).map { ParameterSpec("knob\($0)", "Knob \($0)", 0...1, 0.5) }
        }
    }

    public struct Section: Identifiable, Sendable {
        public var name: String, specs: [ParameterSpec]
        public var id: String { name }
    }

    /// A scene's values the way its panel shows them. Everything but the film, which all scenes share.
    public static func sections(_ kind: SceneKind) -> [Section] {
        let own = scene(kind)
        func pick(_ keys: String...) -> [ParameterSpec] { keys.compactMap { key in own.first { $0.key == key } } }
        switch kind {
        case .roll: return [
            Section(name: "Notes", specs: pick("direction", "seconds", "width", "round", "material", "waiting", "sparks", "grid") + [dot]),
            Section(name: "Keyboard", specs: pick("keyboard", "range")),
            Section(name: "Light", specs: light),
        ]
        case .zenith: return [
            Section(name: "Notes", specs: pick("seconds", "lanes", "border", "shade", "flash", "grid") + [dot]),
            Section(name: "Keyboard", specs: pick("keyboard", "range")),
        ]
        case .stream: return [
            Section(name: "Notes", specs: pick("seconds", "spread", "line", "weight", "round", "depth", "playhead", "guide", "grid")),
            Section(name: "Playing", specs: pick("marker", "size", "ripple", "strike", "amount") + [dot]),
        ]
        case .keys: return [
            Section(name: "Notes", specs: pick("direction", "seconds", "width", "round") + [dot]),
            Section(name: "Playing", specs: pick("keyLight", "stringLight", "swing")),
            Section(name: "Light", specs: pick("softbox", "lamps", "room", "warmth") + light[0...1]),
        ]
        case .grand: return [
            Section(name: "Framing", specs: pick("zoom", "position", "drift")),
            Section(name: "Playing", specs: pick("keyLight", "stringLight", "swing") + [dot]),
            Section(name: "Light", specs: pick("softbox", "lamps", "room", "warmth") + light[0...1]),
        ]
        default:
            // Unlit scenes use only what shapes their ground.
            let ground = kind.isLit ? light : light.filter { ["ambient", "relief"].contains($0.key) || ($0.key == "glow" && kind == .nave) }
            return [Section(name: kind.name, specs: own + [dot]), Section(name: kind.isLit ? "Light" : "Surface", specs: ground)]
        }
    }

    public static func all(for kind: SceneKind) -> [ParameterSpec] { scene(kind) + shared }
    static func sceneKey(_ kind: SceneKind, _ key: String) -> String { "\(kind.rawValue).\(key)" }
}

public struct Look: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var scene: SceneKind
    public var palette: Palette
    public var mapping: ColorMapping
    /// Keys are `scene.parameter` for scene parameters and plain names for shared ones. Missing keys take the default.
    public var values: [String: Float] = [:]
    public var patches: [Patch] = []
    public var words: [WordItem] = WordItem.defaults
    public var shader: String = ""
    /// Colours chosen by hand, by track order with the melody's track first.
    public var trackColors: [Int: String] = [:]
    /// The real piano's camera, or nil for the fixed one above it.
    public var camera: PianoCamera?
    /// Whether the real piano has its lid on, raised on its prop.
    public var hasLid = false
    /// Where the real piano is seen from, by whichever camera.
    public var standpoint: PianoCamera { camera ?? .above(scene, hasLid: hasLid) }
    public var backdrop: Backdrop?

    public init(_ name: String, _ scene: SceneKind, _ palette: Palette, _ mapping: ColorMapping = .lead,
                _ values: [String: Float] = [:], patches: [Patch] = []) {
        self.name = name
        self.scene = scene
        self.palette = palette
        self.mapping = mapping
        self.patches = patches
        let own = Set(Schema.scene(scene).map(\.key))
        for (key, value) in values { self.values[own.contains(key) ? Schema.sceneKey(scene, key) : key] = value }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        scene = try c.decode(SceneKind.self, forKey: .scene)
        palette = try c.decode(Palette.self, forKey: .palette)
        mapping = try c.decodeIfPresent(ColorMapping.self, forKey: .mapping) ?? .lead
        values = try c.decodeIfPresent([String: Float].self, forKey: .values) ?? [:]
        patches = try c.decodeIfPresent([Patch].self, forKey: .patches) ?? []
        // Looks saved before a kind of text existed get it switched off.
        let saved = try c.decodeIfPresent([WordItem].self, forKey: .words) ?? []
        words = saved + WordItem.defaults.filter { item in !saved.contains { $0.kind == item.kind } }.map { item in
            var item = item
            if !saved.isEmpty { item.isOn = false }
            return item
        }
        shader = try c.decodeIfPresent(String.self, forKey: .shader) ?? ""
        trackColors = try c.decodeIfPresent([Int: String].self, forKey: .trackColors) ?? [:]
        camera = try c.decodeIfPresent(PianoCamera.self, forKey: .camera)
        hasLid = try c.decodeIfPresent(Bool.self, forKey: .hasLid) ?? false
        backdrop = try c.decodeIfPresent(Backdrop.self, forKey: .backdrop)
    }

    /// The texts of this look for the piece on screen, whose title and composer stay what they are.
    public func words(keepingNamesFrom current: [WordItem]) -> [WordItem] {
        words.map { word in
            guard word.kind == .title || word.kind == .composer else { return word }
            var word = word
            word.text = current.first { $0.kind == word.kind }?.text ?? ""
            return word
        }
    }

    /// Whether each track has its own colour. Colouring one lone track by track would paint everything the same.
    public func colorsTracks(of count: Int) -> Bool { mapping == .track && (count > 1 || !trackColors.isEmpty) }

    /// Past the end of the palette, colours repeat with a shifted lightness so neighbours stay distinct.
    public func trackColor(slot: Int) -> String {
        if let own = trackColors[slot] { return own }
        guard !palette.colors.isEmpty else { return palette.ink }
        let base = palette.standingOut(LinearColor(hex: palette.colors[slot % palette.colors.count])), lap = slot / palette.colors.count
        guard lap > 0 else { return base.hex }
        var lch = LCH(base)
        lch.l = min(0.92, max(0.3, lch.l + (lap % 2 == 1 ? 0.13 : -0.13)))
        lch.h += 0.03 * Float(lap)
        return palette.standingOut(lch.color).hex
    }

    public func storageKey(_ spec: ParameterSpec) -> String {
        Schema.shared.contains { $0.key == spec.key } ? spec.key : Schema.sceneKey(scene, spec.key)
    }
    public func value(_ spec: ParameterSpec) -> Float { values[storageKey(spec)] ?? spec.standard }
    public mutating func set(_ spec: ParameterSpec, _ value: Float) {
        values[storageKey(spec)] = min(spec.range.upperBound, max(spec.range.lowerBound, value))
    }
    public func patches(for spec: ParameterSpec) -> [Patch] { patches.filter { $0.target == storageKey(spec) } }

    /// The value after every patched signal has been added.
    public func resolved(_ spec: ParameterSpec, _ signals: SignalFrame) -> Float {
        var value = value(spec)
        guard !patches.isEmpty, !spec.isChoice else { return value }
        let key = storageKey(spec), span = spec.range.upperBound - spec.range.lowerBound
        for patch in patches where patch.target == key { value += patch.amount * signals[patch.signal] * span }
        return min(spec.range.upperBound, max(spec.range.lowerBound, value))
    }
}
