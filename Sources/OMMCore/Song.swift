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

/// How far down the soft, the sostenuto and the sustain pedal are, over time. Where several channels use one, the lowest foot counts.
public struct PedalMotion: Sendable {
    private static let controllers: [UInt8] = [67, 66, 64]
    /// Seconds a foot takes from top to bottom.
    private static let travel = 0.07
    private var times = [[Double]](repeating: [], count: 3), depths = [[Float]](repeating: [], count: 3)
    private var now = [[UInt8]](repeating: [UInt8](repeating: 0, count: 16), count: 3)

    public init() {}

    /// Changes have to come in order of time. Other controllers are ignored.
    public mutating func add(_ channel: UInt8, _ controller: UInt8, _ value: UInt8, at time: Double) {
        for k in 0..<3 where controller == Self.controllers[k] || controller == 121 {
            now[k][Int(channel)] = controller == 121 ? 0 : value
            let depth = Float(now[k].max()!) / 127
            if depth != depths[k].last ?? 0 { times[k].append(time); depths[k].append(depth) }
        }
    }

    /// From 0 to 1 for each pedal. The mean of the last moments, which turns switches into movements and leaves half-pedalling as it is.
    public func depths(at time: Double) -> SIMD3<Float> {
        var out = SIMD3<Float>()
        for k in 0..<3 {
            var low = 0, high = times[k].count
            while low < high { let middle = (low + high) / 2; if times[k][middle] <= time { low = middle + 1 } else { high = middle } }
            let from = time - Self.travel
            var end = time, sum = 0.0
            while low > 0, end > from {
                low -= 1
                let start = max(times[k][low], from)
                sum += Double(depths[k][low]) * (end - start)
                end = start
            }
            out[k] = Float(sum / Self.travel)
        }
        return out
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

    public init(time: Double, status: UInt8, data1: UInt8, data2: UInt8, track: Int) {
        self.time = time; self.status = status; self.data1 = data1; self.data2 = data2; self.track = track
    }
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

    /// Whole bars from the one that sounds at a moment. At the very end, and while the last notes ring out after it, the last bar.
    public func bars(_ count: Int, from seconds: Double, until end: Double) -> ClosedRange<Double>? {
        let starts = beats(until: end).filter(\.isBar).map(\.time)
        guard end > 0, var first = starts.lastIndex(where: { $0 <= seconds + 0.001 }) ?? starts.indices.first else { return nil }
        if first > 0, end - starts[first] < (starts[first] - starts[first - 1]) / 2 { first -= 1 }
        return starts[first]...(first + count < starts.count ? starts[first + count] : end)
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
    public private(set) var feet = PedalMotion()
    public var analysis: SongAnalysis = .empty
    /// `reach[i]` is the latest end among notes `0...i`, which bounds how far back a visible window must look.
    public private(set) var reach: [Double] = []
    public private(set) var byPitch: [[Int]] = []
    /// A file with nothing but drums is drawn as if its drums were notes; otherwise there would be nothing to see.
    public private(set) var isOnlyDrums = false
    /// Lowest and highest note, drums aside.
    public private(set) var pitchRange = 36...84
    /// Note indices of the melody, in order and never overlapping in onset.
    public private(set) var lead: [Int] = []

    public init(title: String, composer: String = "", notes: [Note], tracks: [Track], tempo: TempoMap,
                events: [ControlEvent] = [], lyrics: [TextEvent] = [], markers: [TextEvent] = []) {
        self.title = title
        self.composer = composer
        self.tempo = tempo
        self.events = events.withUnsafeBufferPointer { events in order(events.count, start: { events[$0].time }, rank: { _ in 0 }).map { events[Int($0)] } }
        self.lyrics = lyrics
        self.markers = markers

        let order = notes.withUnsafeBufferPointer { notes in order(notes.count, start: { notes[$0].start }, rank: { notes[$0].pitch }) }
        var sorted = notes.withUnsafeBufferPointer { notes in order.parallelMap { notes[Int($0)] } }
        for index in sorted.indices { sorted[index].id = index }
        let members = Song.byTrack(sorted)
        Song.assignVoices(&sorted, members: members)
        self.notes = sorted

        var tracks = tracks
        for index in tracks.indices {
            let own = members[tracks[index].id] ?? []
            tracks[index].noteCount = own.count
            for id in own {
                tracks[index].lowest = min(tracks[index].lowest, sorted[Int(id)].pitch)
                tracks[index].highest = max(tracks[index].highest, sorted[Int(id)].pitch)
            }
        }
        self.tracks = tracks

        var latest = 0.0
        reach = sorted.map { latest = max(latest, $0.end); return latest }
        // Not the last reach: a piece can end before zero.
        self.duration = sorted.lazy.map(\.end).max() ?? 0
        byPitch = Array(repeating: [], count: 128)
        for note in sorted { byPitch[Int(note.pitch)].append(note.id) }
        isOnlyDrums = sorted.allSatisfy { $0.channel == 9 }
        var low = Int.max, high = Int.min
        for note in sorted where isPitched(note) { low = min(low, Int(note.pitch)); high = max(high, Int(note.pitch)) }
        if low <= high { pitchRange = low...high }
        pedal = Song.pedalSpans(self.events, end: duration)
        for event in self.events where event.kind == 0xB0 { feet.add(event.channel, event.data1, event.data2, at: event.time) }
        analysis = SongAnalysis(notes: sorted, tempo: tempo, duration: duration, drumTracks: Set(tracks.filter(\.isDrums).map(\.id)), pedal: pedal)
        lead = MelodyFinder.find(in: self, track: nil)
    }

    /// Follows one track as the melody, or finds the melody when `track` is nil.
    public mutating func setLead(track: Int?) { lead = MelodyFinder.find(in: self, track: track) }

    public func isPitched(_ note: Note) -> Bool { note.channel != 9 || isOnlyDrums }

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

    /// Positions of the notes of each track, in order.
    static func byTrack(_ notes: [Note]) -> [Int: [Int32]] {
        guard let low = notes.lazy.map(\.track).min(), let high = notes.lazy.map(\.track).max() else { return [:] }
        var lists = [[Int32]](repeating: [], count: high - low + 1)
        for index in notes.indices { lists[notes[index].track - low].append(Int32(index)) }
        return Dictionary(uniqueKeysWithValues: lists.indices.lazy.filter { !lists[$0].isEmpty }.map { ($0 + low, lists[$0]) })
    }

    /// Greedy voice separation: each note continues the free line whose last pitch is nearest.
    private static func assignVoices(_ notes: inout [Note], members: [Int: [Int32]]) {
        struct Line { var last: Int; var start: Double; var end: Double; var voice: Int }
        let tracks = members.values.sorted { $0.count > $1.count }
        notes.withUnsafeMutableBufferPointer { buffer in
            let notes = buffer.baseAddress!
            // A line never leaves its track, so tracks can be followed at the same time.
            inParallel(tracks.count, run: 1) { range in
                for track in range {
                    // Kept by the pitch they stopped on, because only nearby lines can be continued.
                    var open = [[Line]](repeating: [], count: 128), voices = 0
                    for index in tracks[track].lazy.map(Int.init) where notes[index].channel != 9 {
                        let note = notes[index]
                        let pitch = Int(note.pitch)
                        var best = (pitch: -1, slot: 0), bestCost = 15.0, bestVoice = Int.max
                        for distance in 0..<15 where Double(distance) <= bestCost {
                            for near in distance == 0 ? [pitch] : [pitch - distance, pitch + distance] where (0..<128).contains(near) {
                                // Later notes are no closer to a line that has already been silent for too long.
                                open[near].removeAll { note.start - $0.end >= 1.6 }
                                for slot in open[near].indices {
                                    let line = open[near][slot], gap = note.start - line.end
                                    guard gap > -0.06, note.start > line.start + 0.02 else { continue }
                                    let cost = Double(distance) + max(0, gap) * 5
                                    if cost < bestCost || cost == bestCost && line.voice < bestVoice { (best, bestCost, bestVoice) = ((near, slot), cost, line.voice) }
                                }
                            }
                        }
                        if bestCost < 15 {
                            notes[open[best.pitch].remove(at: best.slot).last].next = index
                        } else {
                            bestVoice = voices
                            voices += 1
                        }
                        notes[index].voice = bestVoice
                        open[pitch].append(Line(last: index, start: note.start, end: note.end, voice: bestVoice))
                    }
                }
            }
        }
    }
}
