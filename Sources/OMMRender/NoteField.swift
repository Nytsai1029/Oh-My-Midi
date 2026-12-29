import Foundation
import Metal
import OMMCore
import simd

/// Everything a scene can ask about the music, whether it comes from a file or from a keyboard being played.
public class NoteField {
    let device: MTLDevice
    public fileprivate(set) var buffer: MTLBuffer
    public fileprivate(set) var count = 0
    /// Goes up when notes change their colour or part.
    fileprivate(set) var revision = 0
    public var duration: Double { 0 }
    public var trackCount: Int { 1 }
    var pitchRange: ClosedRange<Int> { 36...84 }

    fileprivate init(device: MTLDevice, capacity: Int) {
        self.device = device
        buffer = device.makeBuffer(length: max(1, capacity) * MemoryLayout<GPUNote>.stride, options: .storageModeShared)!
    }

    var notes: UnsafeMutableBufferPointer<GPUNote> {
        UnsafeMutableBufferPointer(start: buffer.contents().assumingMemoryBound(to: GPUNote.self), count: count)
    }

    func window(from: Double, to: Double) -> Range<Int> { 0..<0 }
    func keys(at time: Double) -> [GPUKey] { Array(repeating: GPUKey(), count: 128) }
    func beats(from: Double, to: Double) -> [GPUBeat] { [] }
    func chord(at time: Double) -> Chord? { nil }
    /// Notes struck so far, in all, during the last second, and sounding now.
    func tally(at time: Double) -> (struck: Int, total: Int, perSecond: Int, sounding: Int)? { nil }
    /// How far down the soft, the sostenuto and the sustain pedal are.
    func feet(at time: Double) -> SIMD3<Float> { .zero }
    /// Whether the sustain pedal is down.
    func pedal(at time: Double) -> Float { 0 }
    /// When a note released at `end` is damped.
    func damped(after end: Double) -> Double { end }
    func chords(before time: Double, count: Int) -> [Chord] { [] }
    var chordCount: Int { 0 }
    public func signals(at time: Double) -> SignalFrame { SignalFrame() }
    func position(at time: Double) -> TempoMap.Position { .init(bar: 0, beat: 0, beatPhase: 0, barPhase: 0) }
    func bpm(at time: Double) -> Double { 120 }
    func dot(at time: Double) -> DotState { DotState() }
    /// Pitch under the dot, moving between melody notes as it hops.
    public func melodyPitch(at time: Double) -> Double {
        let dot = dot(at: time)
        return Double(dot.from + (dot.to - dot.from) * dot.phase)
    }
    /// Onsets of the notes the dot is travelling between.
    func dotTimes(at time: Double) -> (from: Double, to: Double) { (time, time) }
    /// Bounds of the group of `bars` bars that contains `time`.
    func section(at time: Double, bars: Int) -> ClosedRange<Double> {
        let length = 16.0, start = floor(max(0, time) / length) * length
        return start...(start + length)
    }
    /// Consecutive melody notes whose span touches the window.
    func melody(from: Double, to: Double) -> [(GPUNote, GPUNote)] { [] }
    var key: OMMCore.Key { .init(tonic: 0, isMinor: false) }
    public func recolor(_ look: Look, hidden: Set<Int>) {}

    /// Notes struck in `(from, to]`.
    func struck(from: Double, to: Double) -> [GPUNote] {
        guard to > from else { return [] }
        let range = window(from: from, to: to + 0.001)
        return range.compactMap { index in
            let note = notes[index]
            return Double(note.start) > from && Double(note.start) <= to && note.color.w > 0 ? note : nil
        }
    }

    fileprivate func envelope(_ velocity: Float, age: Double, sinceEnd: Double) -> Float {
        let body = velocity * (0.55 + 0.45 * Float(exp(-age * 1.4)))
        return sinceEnd <= 0 ? body : body * Float(exp(-sinceEnd * 6))
    }
}

public final class SongField: NoteField {
    public private(set) var song: Song
    private var path: [Int] = []
    private let allBeats: [(time: Double, isBar: Bool, bar: Int)]
    private let barTimes: [Double]

    public init(device: MTLDevice, song: Song) {
        self.song = song
        allBeats = song.tempo.beats(until: song.duration + 4)
        barTimes = allBeats.filter(\.isBar).map(\.time)
        super.init(device: device, capacity: song.notes.count)
        count = song.notes.count
        let drawn = notes
        inParallel(count) { range in
            for index in range {
                let note = song.notes[index]
                drawn[index] = GPUNote(start: Float(note.start), end: Float(note.end), pitch: Float(note.pitch), velocity: Float(note.velocity) / 127,
                                       color: SIMD4(1, 1, 1, 1), track: Int32(note.track), voice: Int32(note.voice), next: Int32(note.next),
                                       flags: song.isPitched(note) ? 0 : 1)
            }
        }
        applyLead(hidden: [])
    }

    public func setLead(track: Int?) { song.setLead(track: track); revision += 1 }

    /// The melody's track first, so that it takes the palette's strongest colour, then file order.
    private var trackOrder: [Int] {
        var lengths: [Int: Double] = [:]
        for index in song.lead { lengths[song.notes[index].track, default: 0] += min(2, song.notes[index].duration) }
        let first = lengths.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
        return song.tracks.map(\.id).filter { $0 == first } + song.tracks.map(\.id).filter { $0 != first }
    }
    public var slots: [Int: Int] { Dictionary(trackOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a }) }

    private func applyLead(hidden: Set<Int>) {
        for index in path { notes[index].flags &= ~2 }
        path = song.lead.filter { !hidden.contains(song.notes[$0].track) }
        for index in path { notes[index].flags |= 2 }
    }

    /// Longest time the dot spends in the air. Before that it waits on the note it landed on.
    private static let flight = 0.62

    override func dot(at time: Double) -> DotState {
        guard !path.isEmpty else { return DotState() }
        let next = partitionPoint(path.count) { song.notes[path[$0]].start <= time }
        var state = DotState()
        if next == 0 {
            let first = song.notes[path[0]]
            let ahead = first.start - time
            state.from = Float(first.pitch); state.to = state.from
            state.phase = Float(max(0.5, 1 - ahead / Self.flight * 0.5))
            state.hop = 1.6
            state.show = Float(min(1, max(0, (Self.flight - ahead) * 5)))
            return state
        }
        let here = song.notes[path[next - 1]]
        state.from = Float(here.pitch); state.to = state.from
        state.rest = Float(time - here.start)
        state.velocity = Float(here.velocity) / 127
        state.show = 1
        guard next < path.count else {
            state.show = Float(min(1, max(0, 1 - (time - here.end - 0.6) / 0.8)))
            return state
        }
        let there = song.notes[path[next]]
        let flight = min(Self.flight, there.start - here.start)
        let launched = time - (there.start - flight)
        if launched > 0 {
            state.to = Float(there.pitch)
            state.phase = Float(min(1, launched / flight))
            // True gravity would square this; a little less keeps quick notes visibly hopping.
            state.hop = Float(pow(flight / Self.flight, 1.4))
        }
        return state
    }

    public override var duration: Double { song.duration }
    public override var trackCount: Int { song.tracks.count }
    override var pitchRange: ClosedRange<Int> { song.pitchRange }
    override var key: OMMCore.Key { song.analysis.key }
    override func window(from: Double, to: Double) -> Range<Int> { song.window(from: from, to: to) }
    override func chord(at time: Double) -> Chord? { song.analysis.chord(at: time) }
    override func tally(at time: Double) -> (struck: Int, total: Int, perSecond: Int, sounding: Int)? {
        func struck(_ t: Double) -> Int { partitionPoint(song.notes.count) { song.notes[$0].start <= t } }
        let now = struck(time)
        return (now, song.notes.count, now - struck(time - 1), window(from: time, to: time).reduce(0) { $0 + (song.notes[$1].start <= time && song.notes[$1].end > time ? 1 : 0) })
    }
    override func feet(at time: Double) -> SIMD3<Float> { song.feet.depths(at: time) }
    private func pedalSpan(at time: Double) -> TimeSpan? {
        let next = partitionPoint(song.pedal.count) { song.pedal[$0].start <= time }
        return next > 0 && time < song.pedal[next - 1].end ? song.pedal[next - 1] : nil
    }
    override func pedal(at time: Double) -> Float { pedalSpan(at: time) == nil ? 0 : 1 }
    override func damped(after end: Double) -> Double { pedalSpan(at: end)?.end ?? end }
    override func position(at time: Double) -> TempoMap.Position { song.tempo.position(at: time) }
    override func bpm(at time: Double) -> Double { song.tempo.bpm(at: time) }
    public override func signals(at time: Double) -> SignalFrame { song.analysis.frame(at: time, tempo: song.tempo) }

    override var chordCount: Int { song.analysis.chords.count }
    override func chords(before time: Double, count: Int) -> [Chord] {
        let all = song.analysis.chords
        let end = partitionPoint(all.count) { all[$0].start <= time }
        return Array(all[max(0, end - count)..<end])
    }

    override func beats(from: Double, to: Double) -> [GPUBeat] {
        let low = partitionPoint(allBeats.count) { allBeats[$0].time < from }
        let high = partitionPoint(allBeats.count) { allBeats[$0].time < to }
        return allBeats[low..<max(low, high)].prefix(600).map { GPUBeat(time: Float($0.time), bar: $0.isBar ? 1 : 0) }
    }

    override func keys(at time: Double) -> [GPUKey] {
        var keys = [GPUKey](repeating: GPUKey(), count: 128)
        let notes = self.notes
        for pitch in 0..<128 {
            let list = song.byPitch[pitch]
            guard !list.isEmpty else { continue }
            let end = partitionPoint(list.count) { song.notes[list[$0]].start <= time }
            // Several tracks can hold the same pitch; the loudest of the last few wins.
            for index in list[max(0, end - 4)..<end].reversed() {
                let note = song.notes[index]
                let color = notes[index].color
                guard color.w > 0, song.isPitched(note) else { continue }
                let level = envelope(Float(note.velocity) / 127, age: time - note.start, sinceEnd: time - note.end)
                if level > keys[pitch].level || keys[pitch].age > 900 {
                    keys[pitch] = GPUKey(level: level < 0.0005 ? 0 : level, age: Float(time - note.start), held: time < note.end ? 1 : 0,
                                         velocity: Float(note.velocity) / 127, color: color)
                }
            }
        }
        return keys
    }

    override func dotTimes(at time: Double) -> (from: Double, to: Double) {
        guard !path.isEmpty else { return (time, time) }
        let next = partitionPoint(path.count) { song.notes[path[$0]].start <= time }
        let from = song.notes[path[max(0, next - 1)]].start
        return (from, next < path.count ? song.notes[path[next]].start : from)
    }

    override func section(at time: Double, bars: Int) -> ClosedRange<Double> {
        guard !barTimes.isEmpty else { return super.section(at: time, bars: bars) }
        let bar = max(0, partitionPoint(barTimes.count) { barTimes[$0] <= time } - 1)
        let first = bar / bars * bars
        let start = barTimes[first]
        let end = first + bars < barTimes.count ? barTimes[first + bars] : start + (barTimes.count > 1 ? barTimes[1] - barTimes[0] : 2) * Double(bars)
        return start...max(start + 0.5, end)
    }

    override func melody(from: Double, to: Double) -> [(GPUNote, GPUNote)] {
        guard path.count > 1 else { return [] }
        let low = max(0, partitionPoint(path.count) { song.notes[path[$0]].start < from } - 1)
        let high = min(path.count - 1, partitionPoint(path.count) { song.notes[path[$0]].start < to })
        guard low < high else { return [] }
        return (low..<high).map { (notes[path[$0]], notes[path[$0 + 1]]) }
    }

    public override func recolor(_ look: Look, hidden: Set<Int>) {
        revision += 1
        applyLead(hidden: hidden)
        let painter = Painter(look, pitchRange: song.pitchRange, trackIDs: trackOrder)
        let song = song, key = key, drawn = notes, isHarmony = look.mapping == .harmony, hidesAny = !hidden.isEmpty
        inParallel(count) { range in
            for index in range {
                let note = song.notes[index]
                let chord = isHarmony ? song.analysis.chord(at: note.start + 0.01) : nil
                drawn[index].color = hidesAny && hidden.contains(note.track) ? .zero
                    : painter.color(note, isLead: drawn[index].flags & 2 != 0, chord: chord, key: key)
            }
        }
    }
}

/// Notes arriving from a MIDI device. Times are seconds since the field was created.
public final class LiveField: NoteField {
    private static let capacity = 16_384
    private var painter: Painter?
    private var open: [Int: Int] = [:]
    private var levels = SignalFrame()
    private var levelTime = 0.0
    private let lock = NSLock()
    private var dotFrom: (pitch: Float, time: Double, velocity: Float) = (60, -100, 0)
    private var dotTo: (pitch: Float, time: Double, velocity: Float) = (60, -100, 0)
    private var now = 0.0
    private var recorded: [Note] = []
    private var controls: [ControlEvent] = []
    private var pedals: [TimeSpan] = []
    private var motion = PedalMotion()

    override func feet(at time: Double) -> SIMD3<Float> { lock.lock(); defer { lock.unlock() }; return motion.depths(at: time) }
    private func pedalSpan(at time: Double) -> TimeSpan? {
        lock.lock(); defer { lock.unlock() }
        return pedals.last { $0.start <= time }.flatMap { time < $0.end ? $0 : nil }
    }
    override func pedal(at time: Double) -> Float { pedalSpan(at: time) == nil ? 0 : 1 }
    override func damped(after end: Double) -> Double { pedalSpan(at: end)?.end ?? end }

    override func dotTimes(at time: Double) -> (from: Double, to: Double) {
        lock.lock(); defer { lock.unlock() }
        return time - dotTo.time < 0.13 ? (dotFrom.time, dotTo.time) : (dotTo.time, dotTo.time)
    }

    private var melodyLine: [GPUNote] = []
    private var found: [Chord] = []

    override var chordCount: Int { lock.lock(); defer { lock.unlock() }; return found.count }
    override func chord(at time: Double) -> Chord? { chords(before: time, count: 1).last }
    override func chords(before time: Double, count: Int) -> [Chord] {
        lock.lock(); defer { lock.unlock() }
        return Array(found.suffix(count))
    }

    /// Watches the held notes and records each new chord they form.
    private func listen(at time: Double) {
        let held = open.values.filter { $0 < count }.map { Int(notes[$0].pitch) }
        guard let chord = SongAnalysis.chord(of: held, at: time) else { return }
        if let last = found.last, last.root == chord.root, last.quality == chord.quality, last.bass == chord.bass { return }
        if !found.isEmpty { found[found.count - 1].end = time }
        found.append(chord)
        if found.count > 400 { found.removeFirst(100) }
    }

    override func melody(from: Double, to: Double) -> [(GPUNote, GPUNote)] {
        lock.lock(); defer { lock.unlock() }
        guard let last = melodyLine.last else { return [] }
        var links = zip(melodyLine, melodyLine.dropFirst()).filter { Double($1.start) > from && $1.start - $0.start < 4 }.map { ($0, $1) }
        // The line runs on from the last note for as long as it is held.
        var tip = last
        let end = min(Double(open.values.contains { $0 < count && notes[$0].start == last.start } ? Float(now) : last.end), now)
        tip.start = Float(max(Double(last.start) + 0.001, end))
        links.append((last, tip))
        return links
    }

    /// Played notes cannot be foreseen, so the dot darts to each one instead of anticipating it.
    override func dot(at time: Double) -> DotState {
        lock.lock(); defer { lock.unlock() }
        now = time
        let age = time - dotTo.time
        guard age < 90 else { return DotState() }
        let flight = 0.13
        var state = DotState(from: dotFrom.pitch, to: dotTo.pitch, phase: Float(min(1, age / flight)), hop: 0.35,
                             rest: 100, show: Float(min(1, max(0, 6 - age))), velocity: dotTo.velocity)
        if age >= flight { state.from = dotTo.pitch; state.phase = 0; state.hop = 0; state.rest = Float(age - flight) }
        return state
    }

    public init(device: MTLDevice) { super.init(device: device, capacity: Self.capacity) }

    public override var duration: Double { 0 }
    /// A steady two-second pulse stands in for bars.
    override func beats(from: Double, to: Double) -> [GPUBeat] {
        stride(from: (from / 2).rounded(.up) * 2, to: to, by: 2).map { GPUBeat(time: Float($0), bar: 1) }
    }
    override var pitchRange: ClosedRange<Int> { 21...108 }

    public func noteOn(_ pitch: UInt8, velocity: UInt8, channel: UInt8, at time: Double) {
        lock.lock(); defer { lock.unlock() }
        close(pitch, channel, at: time)
        if count == Self.capacity { discardOldest() }
        let note = Note(id: recorded.count, pitch: pitch, velocity: velocity, channel: channel, track: 0, start: time, end: time)
        // The top of whatever is being held leads.
        let isLead = !open.values.contains { $0 < count && notes[$0].pitch > Float(pitch) }
        let color = painter?.color(note, isLead: isLead, chord: nil, key: key) ?? SIMD4(1, 1, 1, 1)
        count += 1
        notes[count - 1] = GPUNote(start: Float(time), end: 1e7, pitch: Float(pitch), velocity: Float(velocity) / 127,
                                   color: color, track: Int32(channel), voice: 0, next: -1, flags: isLead ? 2 : 0)
        if isLead {
            if let index = melodyLine.indices.last { melodyLine[index].end = min(melodyLine[index].end, Float(time)) }
            melodyLine.append(notes[count - 1])
            if melodyLine.count > 400 { melodyLine.removeFirst(100) }
            dotFrom = dotTo
            dotTo = (Float(pitch), time, Float(velocity) / 127)
        }
        open[Int(channel) * 128 + Int(pitch)] = count - 1
        recorded.append(note)
        bump(pitch, velocity, time)
        listen(at: time)
    }

    public func noteOff(_ pitch: UInt8, channel: UInt8, at time: Double) {
        lock.lock(); defer { lock.unlock() }
        close(pitch, channel, at: time)
    }

    private func close(_ pitch: UInt8, _ channel: UInt8, at time: Double) {
        guard let index = open.removeValue(forKey: Int(channel) * 128 + Int(pitch)), index < count else { return }
        notes[index].end = Float(max(time, Double(notes[index].start) + 0.03))
        if let tip = melodyLine.indices.last, melodyLine[tip].start == notes[index].start, melodyLine[tip].pitch == notes[index].pitch { melodyLine[tip].end = notes[index].end }
        if let slot = recorded.lastIndex(where: { $0.pitch == pitch && $0.channel == channel && $0.end == $0.start }) {
            recorded[slot].end = max(time, recorded[slot].start + 0.03)
        }
    }

    private func discardOldest() {
        let drop = Self.capacity / 4
        let base = buffer.contents()
        memmove(base, base + drop * MemoryLayout<GPUNote>.stride, (count - drop) * MemoryLayout<GPUNote>.stride)
        count -= drop
        open = open.compactMapValues { $0 >= drop ? $0 - drop : nil }
    }

    private func bump(_ pitch: UInt8, _ velocity: UInt8, _ time: Double) {
        decay(to: time)
        let v = Float(velocity) / 127
        func add(_ signal: Signal, _ amount: Float) { levels[signal] = min(1, levels[signal] + amount) }
        add(.loudness, v * v * 0.35)
        add(.attack, v * 0.8)
        add(.density, 0.1)
        add(pitch < 48 ? .bass : pitch >= 72 ? .treble : .mids, v * 0.5)
        levels[.height] += (Float(pitch) / 127 - levels[.height]) * 0.3
    }

    private func decay(to time: Double) {
        let dt = Float(max(0, time - levelTime))
        levelTime = max(levelTime, time)
        for (signal, seconds) in [(Signal.loudness, Float(0.9)), (.attack, 0.14), (.density, 1.2), (.bass, 0.45), (.mids, 0.4), (.treble, 0.3)] {
            levels[signal] *= exp(-dt / seconds)
        }
    }

    public override func signals(at time: Double) -> SignalFrame {
        lock.lock(); defer { lock.unlock() }
        decay(to: time)
        return levels
    }

    override func window(from: Double, to: Double) -> Range<Int> {
        lock.lock(); defer { lock.unlock() }
        var low = count
        while low > 0, Double(notes[low - 1].end) >= from || count - low < 256 { low -= 1 }
        return low..<count
    }

    override func keys(at time: Double) -> [GPUKey] {
        lock.lock(); defer { lock.unlock() }
        var keys = [GPUKey](repeating: GPUKey(), count: 128)
        for index in max(0, count - 256)..<count {
            let note = notes[index]
            let level = envelope(note.velocity, age: time - Double(note.start), sinceEnd: time - Double(note.end))
            let pitch = Int(note.pitch)
            if level > keys[pitch].level {
                keys[pitch] = GPUKey(level: level, age: Float(time) - note.start, held: Float(time) < note.end ? 1 : 0, velocity: note.velocity, color: note.color)
            }
        }
        return keys
    }

    public override func recolor(_ look: Look, hidden: Set<Int>) {
        lock.lock(); defer { lock.unlock() }
        var look = look
        // One keyboard is one track and its chords are not known in advance.
        if look.mapping == .track || look.mapping == .harmony { look.mapping = .lead }
        painter = Painter(look, pitchRange: 21...108, trackIDs: [0])
        let color = LinearColor(hex: look.palette.accent).rgb
        if look.mapping == .lead { for index in melodyLine.indices { melodyLine[index].color = SIMD4(color, 0.62) } }
        for index in 0..<count {
            let n = notes[index]
            let note = Note(id: 0, pitch: UInt8(n.pitch), velocity: UInt8(n.velocity * 127), channel: 0, track: 0, start: 0, end: 0)
            notes[index].color = painter!.color(note, isLead: n.flags & 2 != 0, chord: nil, key: key)
        }
    }

    /// Pitches of the keys that are down.
    public var held: [Int] { lock.lock(); defer { lock.unlock() }; return open.keys.map { $0 % 128 }.sorted() }

    /// Pedals, wheels and the like.
    public func control(_ status: UInt8, _ data1: UInt8, _ data2: UInt8, at time: Double) {
        lock.lock(); defer { lock.unlock() }
        controls.append(ControlEvent(time: time, status: status, data1: data1, data2: data2, track: 0))
        guard status & 0xF0 == 0xB0 else { return }
        motion.add(status & 0x0F, data1, data2, at: time)
        guard data1 == 64 else { return }
        let isDown = pedals.last.map { $0.end == .infinity } ?? false
        if data2 >= 64, !isDown { pedals.append(TimeSpan(start: time, end: .infinity)) }
        if data2 < 64, isDown { pedals[pedals.count - 1].end = time }
    }

    /// What was played so far, beginning with its first note. Keys that are still down are let go here.
    public func take(until time: Double) -> (notes: [Note], events: [ControlEvent])? {
        lock.lock(); defer { lock.unlock() }
        guard let first = recorded.first?.start else { return nil }
        let notes = recorded.map { note -> Note in
            var note = note
            if note.end == note.start { note.end = max(time, note.start + 0.03) }
            note.start -= first
            note.end -= first
            return note
        }
        // A pedal that was down before the first note counts from there.
        return (notes, controls.map { ControlEvent(time: max(0, $0.time - first), status: $0.status, data1: $0.data1, data2: $0.data2, track: $0.track) })
    }
}

/// Gives each note its full colour, with its presence while waiting in the alpha channel.
struct Painter {
    let colors: [SIMD3<Float>]
    let accent: SIMD3<Float>, ink: SIMD3<Float>
    let mapping: ColorMapping
    let pitchRange: ClosedRange<Int>
    /// The palette from end to end, round in a circle, and by track, worked out once because files can hold a million notes.
    private let ramp: [SIMD3<Float>], wheel: [SIMD3<Float>], tracks: [(slot: Int, color: SIMD3<Float>)]
    /// How strongly notes show before they sound.
    private let waiting: Float

    init(_ look: Look, pitchRange: ClosedRange<Int>, trackIDs: [Int]) {
        colors = look.palette.colors.map { LinearColor(hex: $0).rgb }
        accent = LinearColor(hex: look.palette.accent).rgb
        ink = LinearColor(hex: look.palette.ink).rgb
        mapping = look.mapping == .track && !look.colorsTracks(of: trackIDs.count) ? .register : look.mapping
        self.pitchRange = pitchRange
        waiting = look.scene == .roll ? look.value(Schema.scene(.roll).first { $0.key == "waiting" }!) : 1
        let slots = Dictionary(trackIDs.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        tracks = (0...(trackIDs.max() ?? 0)).map { id in
            let slot = slots[id] ?? id
            return (slot, LinearColor(hex: look.trackColor(slot: slot)).rgb)
        }
        let colors = colors
        func sample(_ steps: Int, _ span: Float) -> [SIMD3<Float>] {
            guard !colors.isEmpty else { return [.zero] }
            return (0..<steps).map { step in
                let x = Float(step) * span, i = Int(x)
                return look.palette.standingOut(LinearColor(Self.blend(colors[i % colors.count], colors[(i + 1) % colors.count], x - Float(i)))).rgb
            }
        }
        ramp = sample(241, Float(max(0, colors.count - 1)) / 240)
        wheel = sample(240, Float(colors.count) / 240)
    }

    func color(_ note: Note, isLead: Bool, chord: Chord?, key: OMMCore.Key) -> SIMD4<Float> {
        if mapping == .lead || colors.isEmpty {
            return isLead ? SIMD4(accent, min(1, 0.62 * waiting)) : SIMD4(ink, min(1, Self.presence[tracks[note.track].slot % 5] * waiting))
        }
        return SIMD4(chroma(note, chord: chord, key: key), min(1, 0.55 * waiting))
    }

    private static let presence: [Float] = [0.20, 0.30, 0.14, 0.25, 0.17]

    private func chroma(_ note: Note, chord: Chord?, key: OMMCore.Key) -> SIMD3<Float> {
        switch mapping {
        case .lead, .track: return tracks[note.track].color
        case .pitch: return around(Float(note.pitchClass * 7 % 12) / 12)
        case .register: return along(Float(Int(note.pitch) - pitchRange.lowerBound) / Float(max(1, pitchRange.count - 1)))
        case .velocity: return along((Float(note.velocity) / 127 - 0.2) / 0.75)
        case .harmony:
            let root = chord?.root ?? key.tonic
            return around(Float((root - key.tonic + 12) * 7 % 12) / 12)
        }
    }

    private func along(_ t: Float) -> SIMD3<Float> { ramp[Int(min(1, max(0, t)) * Float(ramp.count - 1) + 0.5)] }
    private func around(_ t: Float) -> SIMD3<Float> { wheel[Int((t - floor(t)) * Float(wheel.count) + 0.5) % wheel.count] }

    /// Between two colours, as strong as they are. A plain mix of far-apart hues turns grey halfway.
    private static func blend(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> {
        var lch = LCH(LinearColor(simd_mix(a, b, SIMD3(repeating: t))))
        lch.c = LCH(LinearColor(a)).c * (1 - t) + LCH(LinearColor(b)).c * t
        return t == 0 ? a : lch.color.rgb
    }
}

func partitionPoint(_ count: Int, _ predicate: (Int) -> Bool) -> Int {
    var low = 0, high = count
    while low < high {
        let mid = (low + high) / 2
        if predicate(mid) { low = mid + 1 } else { high = mid }
    }
    return low
}
