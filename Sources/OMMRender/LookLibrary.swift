import OMMCore

public enum LookLibrary {
    private typealias Ink = (l: Float, c: Float, h: Float)

    /// Written in OKLCH with hue in degrees. See docs/DESIGN.md for the rules these follow.
    private static func palette(_ name: String, ground: Ink, _ ground2: Ink, ink: Ink, accent: Ink, _ others: [Ink]) -> Palette {
        func hex(_ v: Ink) -> String { LCH(l: v.l, c: v.c, h: v.h / 360).color.hex }
        return Palette(name, ground: hex(ground), ground2: hex(ground2), ink: hex(ink), accent: hex(accent), colors: ([accent] + others).map(hex))
    }

    public static let palettes: [Palette] = [
        palette("Daylight", ground: (0.940, 0.010, 85), (0.920, 0.012, 82), ink: (0.270, 0.012, 60), accent: (0.610, 0.205, 32),
                [(0.50, 0.130, 256), (0.71, 0.135, 78), (0.56, 0.105, 156), (0.47, 0.115, 330), (0.60, 0.085, 210)]),
        palette("Lamplight", ground: (0.235, 0.007, 65), (0.195, 0.006, 60), ink: (0.900, 0.016, 85), accent: (0.800, 0.140, 70),
                [(0.72, 0.100, 240), (0.70, 0.140, 30), (0.78, 0.110, 155), (0.73, 0.110, 325), (0.88, 0.050, 95)]),
        palette("Cyanotype", ground: (0.360, 0.085, 253), (0.315, 0.085, 256), ink: (0.930, 0.018, 95), accent: (0.890, 0.105, 95),
                [(0.76, 0.095, 200), (0.80, 0.110, 45), (0.92, 0.015, 95), (0.78, 0.100, 330), (0.80, 0.110, 150)]),
        palette("Terracotta", ground: (0.545, 0.105, 38), (0.505, 0.104, 36), ink: (0.955, 0.020, 80), accent: (0.225, 0.020, 40),
                [(0.96, 0.025, 85), (0.84, 0.120, 85), (0.36, 0.080, 260), (0.80, 0.070, 190), (0.40, 0.100, 15)]),
        palette("Celadon", ground: (0.850, 0.030, 165), (0.825, 0.032, 168), ink: (0.300, 0.022, 185), accent: (0.500, 0.155, 28),
                [(0.40, 0.095, 250), (0.62, 0.125, 70), (0.42, 0.070, 160), (0.45, 0.120, 330), (0.97, 0.010, 150)]),
        palette("Bordeaux", ground: (0.275, 0.062, 14), (0.235, 0.058, 12), ink: (0.900, 0.022, 60), accent: (0.745, 0.130, 28),
                [(0.85, 0.095, 80), (0.72, 0.090, 235), (0.92, 0.020, 70), (0.76, 0.090, 160), (0.70, 0.120, 340)]),
        palette("Moss", ground: (0.315, 0.032, 140), (0.275, 0.030, 145), ink: (0.910, 0.025, 110), accent: (0.800, 0.140, 100),
                [(0.80, 0.090, 190), (0.74, 0.130, 45), (0.92, 0.025, 110), (0.72, 0.100, 330), (0.74, 0.130, 145)]),
        palette("Graphite", ground: (0.905, 0.002, 90), (0.885, 0.002, 90), ink: (0.250, 0.003, 90), accent: (0.250, 0.003, 90),
                [(0.48, 0.003, 90), (0.62, 0.003, 90), (0.36, 0.003, 90), (0.72, 0.003, 90), (0.55, 0.003, 90)]),
        palette("Midnight", ground: (0.185, 0.018, 258), (0.160, 0.016, 262), ink: (0.955, 0.012, 240), accent: (0.725, 0.105, 222),
                [(0.715, 0.150, 50), (0.640, 0.190, 292), (0.735, 0.145, 148), (0.740, 0.130, 350), (0.850, 0.115, 90)]),
        neon,
    ]

    /// Pure black and full-strength colours, for the Zenith looks.
    static let neon = Palette("Neon", ground: "#000000", ground2: "#000000", ink: "#F4F4F6", accent: "#FF3B30",
                              colors: ["#3D7BFF", "#FF7A2E", "#2FE36A", "#FF3D86", "#27D7F2", "#C94BFF", "#A6F22E", "#FFD02E"])

    public static func palette(_ name: String) -> Palette { palettes.first { $0.name == name } ?? palettes[0] }

    private static let zenith: Look = {
        var look = Look("Zenith", .zenith, neon, .track, ["bloom": 0, "grain": 0])
        for i in look.words.indices { look.words[i].isOn = look.words[i].kind == .counter }
        return look
    }()

    /// What a camera adds.
    private static let film: [String: Float] = ["vignette": 0.4, "grain": 0.14, "bloom": 0.05, "saturation": -0.12]

    public static let builtIn: [Look] = [
        Look("Daylight", .roll, palette("Daylight"), .track),
        Look("Lamplight", .roll, palette("Lamplight"), .track, ["glow": 1.1]),
        Look("Cyanotype", .roll, palette("Cyanotype"), .track, ["direction": 2, "keyboard": 0.6, "wall": 4, "relief": 0.2]),
        Look("Real Piano", .keys, palette("Lamplight"), .track, film),
        zenith,
        Look("Stream", .stream, palette("Midnight"), .track, ["grain": 0.05]),
        Look("Concert Grand", .grand, palette("Lamplight"), .track, film),
        Look("Grand by Night", .grand, palette("Lamplight"), .track, film.merging(["softbox": 0.03, "lamps": 0.16, "room": 0.16, "stringLight": 1.1, "keyLight": 1, "glow": 1.7]) { $1 }),
        Look("Line Drawing", .line, palette("Daylight")),
        Look("Night Line", .line, palette("Lamplight"), .lead, ["glow": 1.1]),
        Look("Harp", .strings, palette("Celadon")),
        Look("Oxblood Strings", .strings, palette("Bordeaux"), .lead, ["curve": 0.2, "lean": 0.7]),
        Look("Pressing", .record, palette("Terracotta")),
        Look("Night Pressing", .record, palette("Lamplight")),
        Look("Sumi", .ink, palette("Daylight")),
        Look("Milk", .ink, palette("Cyanotype")),
        Look("Meadow", .garden, palette("Daylight")),
        Look("Night Garden", .garden, palette("Moss")),
        Look("Harmony Map", .lattice, palette("Celadon")),
        Look("Night Map", .lattice, palette("Lamplight")),
        Look("White Nave", .nave, palette("Daylight")),
        Look("Red Nave", .nave, palette("Bordeaux"), .lead, ["glow": 1.3]),
        Look("Ripple", .lab, palette("Graphite")),
        Look("Terracotta", .roll, palette("Terracotta"), .track, ["round": 0]),
        Look("Celadon", .roll, palette("Celadon"), .track, ["direction": 1, "keyboard": 1.1]),
        Look("Filament", .roll, palette("Graphite"), .lead, ["material": 2, "grid": 0]),
        Look("Greenhouse", .roll, palette("Moss"), .track, ["material": 1, "glow": 1.1]),
    ]
}
