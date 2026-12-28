import Foundation

public struct Note: Identifiable, Hashable, Sendable {
    public var id: Int
    public var pitch: UInt8
    public var velocity: UInt8
    public var channel: UInt8
    public var track: Int
    public var start: Double
    public var end: Double
    /// Monophonic line this note belongs to within its track, and the note that follows it there.
    public var voice: Int = 0
    public var next: Int = -1

    public var duration: Double { end - start }
    public var pitchClass: Int { Int(pitch) % 12 }

    public init(id: Int, pitch: UInt8, velocity: UInt8, channel: UInt8, track: Int, start: Double, end: Double) {
        self.id = id
        self.pitch = pitch
        self.velocity = velocity
        self.channel = channel
        self.track = track
        self.start = start
        self.end = end
    }
}

public struct Track: Identifiable, Hashable, Sendable {
    public var id: Int
    public var name: String
    public var channel: UInt8
    public var program: UInt8
    public var noteCount: Int = 0
    public var lowest: UInt8 = 127
    public var highest: UInt8 = 0
    public var isDrums: Bool { channel == 9 }

    public init(id: Int, name: String, channel: UInt8, program: UInt8) {
        self.id = id
        self.name = name
        self.channel = channel
        self.program = program
    }
}

public struct ControlEvent: Hashable, Sendable {
    public var time: Double
    public var status: UInt8
    public var data1: UInt8
    public var data2: UInt8
    public var track: Int
    public var channel: UInt8 { status & 0x0F }
    public var kind: UInt8 { status & 0xF0 }
}

public struct TextEvent: Hashable, Sendable {
    public var time: Double
    public var text: String
}

public struct TimeSpan: Hashable, Sendable {
    public var start: Double
    public var end: Double
    public init(start: Double, end: Double) { self.start = start; self.end = end }
}

public struct TempoMap: Hashable, Sendable {
    public struct Tempo: Hashable, Sendable {
        public var tick: Int
        public var seconds: Double
        public var secondsPerTick: Double
        public var bpm: Double
    }
    public struct Meter: Hashable, Sendable {
        public var tick: Int
        public var bar: Int
        public var numerator: Int
        public var denominator: Int
    }
    public struct Position: Hashable, Sendable {
        public var bar: Int
        public var beat: Int
        public var beatPhase: Double
        public var barPhase: Double
        public init(bar: Int, beat: Int, beatPhase: Double, barPhase: Double) {
            self.bar = bar
            self.beat = beat
            self.beatPhase = beatPhase
            self.barPhase = barPhase
        }
    }

    public private(set) var tempos: [Tempo]
    public private(set) var meters: [Meter]
    public let ticksPerQuarter: Int

    public init(ticksPerQuarter: Int, tempoEvents: [(tick: Int, microseconds: Int)], meterEvents: [(tick: Int, numerator: Int, denominator: Int)]) {
        self.ticksPerQuarter = max(1, ticksPerQuarter)
        let tpq = Double(self.ticksPerQuarter)

        var tempos: [Tempo] = [Tempo(tick: 0, seconds: 0, secondsPerTick: 0.5 / tpq, bpm: 120)]
        for event in tempoEvents.sorted(by: { $0.tick < $1.tick }) where event.microseconds > 0 {
            let last = tempos[tempos.count - 1]
            let seconds = last.seconds + Double(event.tick - last.tick) * last.secondsPerTick
            let quarter = Double(event.microseconds) / 1_000_000
            let tempo = Tempo(tick: event.tick, seconds: seconds, secondsPerTick: quarter / tpq, bpm: 60 / quarter)
            if event.tick == last.tick { tempos[tempos.count - 1] = tempo } else { tempos.append(tempo) }
        }
        self.tempos = tempos

        var meters: [Meter] = [Meter(tick: 0, bar: 0, numerator: 4, denominator: 4)]
        for event in meterEvents.sorted(by: { $0.tick < $1.tick }) where event.numerator > 0 && event.denominator > 0 {
            let last = meters[meters.count - 1]
            let ticksPerBar = max(1, self.ticksPerQuarter * 4 * last.numerator / last.denominator)
            let bars = Int((Double(event.tick - last.tick) / Double(ticksPerBar)).rounded(.up))
            let meter = Meter(tick: event.tick, bar: last.bar + bars, numerator: event.numerator, denominator: event.denominator)
            if event.tick == last.tick { meters[meters.count - 1] = meter } else { meters.append(meter) }
        }
        self.meters = meters
    }

    public func seconds(atTick tick: Int) -> Double {
        let tempo = tempos[lastIndex(tempos.count) { tempos[$0].tick <= tick }]
        return tempo.seconds + Double(tick - tempo.tick) * tempo.secondsPerTick
    }

    public func tick(atSeconds seconds: Double) -> Double {
        let tempo = tempos[lastIndex(tempos.count) { tempos[$0].seconds <= seconds }]
        return Double(tempo.tick) + (seconds - tempo.seconds) / tempo.secondsPerTick
    }

    public func bpm(at seconds: Double) -> Double {
        tempos[lastIndex(tempos.count) { tempos[$0].seconds <= seconds }].bpm
    }

    public func position(at seconds: Double) -> Position {
        let tick = max(0, tick(atSeconds: seconds))
        let meter = meters[lastIndex(meters.count) { Double(meters[$0].tick) <= tick }]
        let ticksPerBeat = Double(ticksPerQuarter) * 4 / Double(meter.denominator)
        let beats = (tick - Double(meter.tick)) / ticksPerBeat
        let bars = beats / Double(meter.numerator)
        let bar = Int(bars.rounded(.down))
        let beatInBar = beats - Double(bar * meter.numerator)
        return Position(
            bar: meter.bar + bar,
            beat: Int(beatInBar.rounded(.down)),
            beatPhase: beats - beats.rounded(.down),
            barPhase: bars - bars.rounded(.down)
        )
    }

    /// Start time of every beat up to `duration`, flagged when it opens a bar.
    public func beats(until duration: Double) -> [(time: Double, isBar: Bool, bar: Int)] {
        var result: [(time: Double, isBar: Bool, bar: Int)] = []
        for (index, meter) in meters.enumerated() {
            let ticksPerBeat = Double(ticksPerQuarter) * 4 / Double(meter.denominator)
            let limit = index + 1 < meters.count ? Double(meters[index + 1].tick) : .infinity
            var beat = 0
            while result.count < 200_000 {
                let tick = Double(meter.tick) + Double(beat) * ticksPerBeat
                let time = seconds(atTick: Int(tick.rounded()))
                if tick >= limit || time > duration { break }
                result.append((time, beat % meter.numerator == 0, meter.bar + beat / meter.numerator))
                beat += 1
            }
        }
        return result
    }
}

/// Largest index in `0..<count` for which `predicate` holds, assuming it is true for a prefix. Returns 0 if none.
@inline(__always)
func lastIndex(_ count: Int, where predicate: (Int) -> Bool) -> Int {
    var low = 0, high = count
    while low < high {
        let mid = (low + high) / 2
        if predicate(mid) { low = mid + 1 } else { high = mid }
    }
    return max(0, low - 1)
}

public struct Song: Identifiable, Sendable {
    public var id = UUID()
    public var title: String
    public var composer: String
    public var notes: [Note]
    public var tracks: [Track]
    public var tempo: TempoMap
    public var events: [ControlEvent]
    public var lyrics: [TextEvent]
    public var markers: [TextEvent]
    public var duration: Double
    public var pedal: [TimeSpan] = []
    public var analysis: SongAnalysis = .empty
    /// `reach[i]` is the latest end among notes `0...i`, which bounds how far back a visible window must look.
    public private(set) var reach: [Double] = []
    public private(set) var byPitch: [[Int]] = []
    /// A file with nothing but drums is drawn as if its drums were notes; otherwise there would be nothing to see.
    public private(set) var isOnlyDrums = false
    /// Note indices of the melody, in order and never overlapping in onset.
    public private(set) var lead: [Int] = []

    public init(title: String, composer: String = "", notes: [Note], tracks: [Track], tempo: TempoMap,
                events: [ControlEvent] = [], lyrics: [TextEvent] = [], markers: [TextEvent] = []) {
        self.title = title
        self.composer = composer
        self.tempo = tempo
        self.events = events.sorted { $0.time < $1.time }
        self.lyrics = lyrics
        self.markers = markers

        var sorted = notes.sorted { ($0.start, $0.pitch) < ($1.start, $1.pitch) }
        for index in sorted.indices { sorted[index].id = index }
        Song.assignVoices(&sorted)
        self.notes = sorted

        var tracks = tracks
        for index in tracks.indices { tracks[index].noteCount = 0 }
        let slots = Dictionary(tracks.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        for note in sorted {
            guard let slot = slots[note.track] else { continue }
            tracks[slot].noteCount += 1
            tracks[slot].lowest = min(tracks[slot].lowest, note.pitch)
            tracks[slot].highest = max(tracks[slot].highest, note.pitch)
        }
        self.tracks = tracks
        self.duration = sorted.map(\.end).max() ?? 0

        var latest = 0.0
        reach = sorted.map { latest = max(latest, $0.end); return latest }
        byPitch = Array(repeating: [], count: 128)
        for note in sorted { byPitch[Int(note.pitch)].append(note.id) }
        isOnlyDrums = sorted.allSatisfy { $0.channel == 9 }
        pedal = Song.pedalSpans(self.events, end: duration)
        analysis = SongAnalysis(notes: sorted, tempo: tempo, duration: duration, drumTracks: Set(tracks.filter(\.isDrums).map(\.id)), pedal: pedal)
        lead = MelodyFinder.find(in: self, track: nil)
    }

    /// Follows one track as the melody, or finds the melody when `track` is nil.
    public mutating func setLead(track: Int?) { lead = MelodyFinder.find(in: self, track: track) }

    public func isPitched(_ note: Note) -> Bool { note.channel != 9 || isOnlyDrums }

    public var pitchRange: ClosedRange<Int> {
        let melodic = notes.lazy.filter { isPitched($0) }
        guard let low = melodic.map(\.pitch).min(), let high = melodic.map(\.pitch).max() else { return 36...84 }
        return Int(low)...Int(high)
    }

    /// Indices of notes that may overlap the window. Every overlapping note is inside; a few extras can be too.
    public func window(from: Double, to: Double) -> Range<Int> {
        let upper = partition(notes.count) { notes[$0].start < to }
        let lower = partition(upper) { reach[$0] < from }
        return lower..<max(lower, upper)
    }

    private func partition(_ count: Int, _ predicate: (Int) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let mid = (low + high) / 2
            if predicate(mid) { low = mid + 1 } else { high = mid }
        }
        return low
    }

    private static func pedalSpans(_ events: [ControlEvent], end: Double) -> [TimeSpan] {
        var down: [UInt8: Double] = [:]
        var spans: [TimeSpan] = []
        for event in events where event.kind == 0xB0 && event.data1 == 64 {
            if event.data2 >= 64 {
                if down[event.channel] == nil { down[event.channel] = event.time }
            } else if let start = down.removeValue(forKey: event.channel) {
                spans.append(TimeSpan(start: start, end: event.time))
            }
        }
        for start in down.values { spans.append(TimeSpan(start: start, end: end)) }
        return spans.sorted { $0.start < $1.start }
    }

    /// Greedy voice separation: each note continues the free line whose last pitch is nearest.
    private static func assignVoices(_ notes: inout [Note]) {
        struct Line { var last: Int; var pitch: Int; var end: Double; var voice: Int }
        var lines: [Int: [Line]] = [:]
        for index in notes.indices where notes[index].channel != 9 {
            let note = notes[index]
            var open = lines[note.track] ?? []
            var best = -1, bestCost = Double.infinity
            for (slot, line) in open.enumerated() {
                let gap = note.start - line.end
                guard gap > -0.06, gap < 1.6, note.start > notes[line.last].start + 0.02 else { continue }
                let cost = Double(abs(line.pitch - Int(note.pitch))) + max(0, gap) * 5
                if cost < bestCost { bestCost = cost; best = slot }
            }
            if best >= 0, bestCost < 15 {
                notes[open[best].last].next = index
                notes[index].voice = open[best].voice
                open[best].last = index
                open[best].pitch = Int(note.pitch)
                open[best].end = note.end
            } else {
                notes[index].voice = open.count
                open.append(Line(last: index, pitch: Int(note.pitch), end: note.end, voice: open.count))
            }
            lines[note.track] = open
        }
    }
}
