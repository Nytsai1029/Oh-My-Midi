import AppKit
import Observation
import OMMCore
import OMMRender
import SwiftUI
import UniformTypeIdentifiers

enum Mode: String, CaseIterable { case roll = "Roll", stage = "Stage" }
enum Panel { case adjust, export }
enum AdjustTab: String, CaseIterable {
    case look = "Look", shape = "Shape", words = "Words", tracks = "Tracks"
    var symbol: String {
        switch self {
        case .look: "photo.on.rectangle"
        case .shape: "slider.horizontal.3"
        case .words: "textformat"
        case .tracks: "list.bullet"
        }
    }
}

/// Values that change every frame, kept apart so that only the views showing them refresh.
@Observable final class Clock {
    @ObservationIgnored private(set) var time = 0.0
    @ObservationIgnored private(set) var signals = SignalFrame()
    /// For views, which should not be laid out again for every frame.
    private(set) var second = 0
    @ObservationIgnored let followers = NSHashTable<FollowerView>.weakObjects()

    func move(to time: Double, _ signals: SignalFrame) {
        self.time = time
        self.signals = signals
        if second != Int(max(0, time)) { second = Int(max(0, time)) }
        for follower in followers.allObjects { follower.follow() }
    }
}

@Observable final class AppModel {
    // MARK: State

    private(set) var song: Song
    private(set) var isPlaying = false
    private(set) var isLive = false
    private(set) var liveSources: [String] = []
    var look: Look { didSet { lookDidChange(from: oldValue) } }
    private var lookFile = LookFile()
    private(set) var savedLooks: [Look] { get { lookFile.looks } set { lookFile.looks = newValue } }
    private(set) var hiddenTracks: Set<Int> = []
    private(set) var leadTrack: Int?
    var loop: ClosedRange<Double>? { didSet { player.loop = loop } }
    var speed = 1.0 { didSet { player.rate = speed } }

    var panel: Panel?
    var tab = AdjustTab.look
    var exportSettings = ExportSettings() {
        didSet { if Self.remembers, exportSettings != oldValue { UserDefaults.standard.set(try? JSONEncoder().encode(exportSettings), forKey: "export") } }
    }
    /// The text whose settings are open.
    var openWord: WordItem.Kind? = .title
    var showsLibrary = false
    var showsShaderEditor = false
    var isPresenting = false
    var isDropTarget = false
    var notice: String?
    var labError: String?
    /// Share of the piano's picture that is done, while one is being made.
    private(set) var developing: Double?
    private(set) var recents: [URL] = []
    /// The file the piece came from, if it is one.
    private(set) var songFile: URL?
    private(set) var banks = SoundBank.installed()
    private(set) var bank = SoundBank.system
    /// Files of the sounds added by hand, and of those taken off the list. Added ones on a disk that is away stay in here, but not among the `banks`.
    private var addedSounds = UserDefaults.standard.stringArray(forKey: "sounds") ?? [] {
        didSet { if Self.remembers { UserDefaults.standard.set(addedSounds, forKey: "sounds") } }
    }
    private var removedSounds = UserDefaults.standard.stringArray(forKey: "removedSounds") ?? [] {
        didSet { if Self.remembers { UserDefaults.standard.set(removedSounds, forKey: "removedSounds") } }
    }
    private(set) var recordingName: String?
    var recordingStart = 0.0 { didSet { player.recordingStart = recordingStart; player.ending = ending } }
    /// When the recording falls silent, in its own time.
    private var soundEnds: Double? { didSet { player.ending = ending } }
    /// Seconds that go on sounding after the last note. A quarter of a minute is enough for any chord, but not for applause.
    var ending: Double { min(15, max(1.5, soundEnds.map { $0 + recordingStart - song.duration } ?? 0)) }
    /// Where the recording was found to begin, or nil when it does not seem to belong to the piece.
    private(set) var foundStart: Double?
    var fontForAll = false { didSet { player.fontForAll = fontForAll } }
    /// Kept between launches, unlike the harness's silence.
    var volume: Float = 1 {
        didSet {
            guard Self.remembers else { return }
            player.volume = volume
            UserDefaults.standard.set(volume, forKey: "volume")
        }
    }
    /// How much of the hall is heard, 0...1.
    var room: Float = AppModel.standardRoom {
        didSet {
            player.room = room
            if Self.remembers { UserDefaults.standard.set(room, forKey: "room") }
        }
    }
    static let standardRoom: Float = 0.16

    let clock = Clock()
    let exporter = Exporter()
    let thumbnails = Thumbnails()

    @ObservationIgnored let player = Player()
    @ObservationIgnored let midi = MIDIInput()
    @ObservationIgnored private(set) var field: NoteField
    @ObservationIgnored private var liveField: LiveField?
    @ObservationIgnored private var liveStart = 0.0
    @ObservationIgnored private var titleShade: Float = 1
    @ObservationIgnored private var chapter = 0
    @ObservationIgnored private var undoStack: [Look] = []
    @ObservationIgnored private var redoStack: [Look] = []
    @ObservationIgnored private var lastEdit = Date.distantPast
    @ObservationIgnored private var isTravelling = false
    @ObservationIgnored private var lastLook: [Mode: Look] = [:]

    private var device: MTLDevice { RenderContext.shared.device }

    init() {
        let song = Composer.compose(seed: 7, mood: .voyage)
        self.song = song
        look = LookLibrary.builtIn[0]
        field = SongField(device: RenderContext.shared.device, song: song)
        field.recolor(look, hidden: [])
        player.load(song)
        player.onFinish = { [weak self] in self?.finished() }
        midi.onMessage = { [weak self] status, a, b in self?.received(status, a, b) }
        midi.onSourcesChange = { [weak self] in self?.liveSources = $0 }
        Darkroom.shared.onProgress = { [weak self] share in
            guard let self else { return }
            developing = share
            if isSavingFrame, let share { notice = "\(tr("Saving the frame…")) \(Int(share * 100))%" }
        }
        lookFile = LookStore.load()
        UserDefaults.standard.register(defaults: ["volume": 1, "room": Self.standardRoom])
        volume = UserDefaults.standard.float(forKey: "volume")
        room = UserDefaults.standard.float(forKey: "room")
        if let data = UserDefaults.standard.data(forKey: "export"), let saved = try? JSONDecoder().decode(ExportSettings.self, from: data) { exportSettings = saved }
        recents = (UserDefaults.standard.stringArray(forKey: "recents") ?? []).map(URL.init(fileURLWithPath:))
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        banks.removeAll { removedSounds.contains($0.url.path) }
        banks += SoundBank.found(in: addedSounds.filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }).filter { !banks.contains($0) }
        if let path = UserDefaults.standard.string(forKey: "bank"), let saved = banks.first(where: { $0.url.path == path }) { choose(saved) }
    }

    var mode: Mode { look.scene.isRoll ? .roll : .stage }
    var displayTitle: String { isLive ? tr("Live") : song.shownTitle }
    var looks: [Look] { (LookLibrary.builtIn + savedLooks).filter { $0.scene.isRoll == (mode == .roll) } }
    var recording: URL? { player.recordingURL }

    // MARK: Transport

    func togglePlay() { isLive ? keepLiveTake() : isPlaying ? pause() : play() }

    func play() {
        guard !isLive else { return }
        player.play()
        isPlaying = true
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    /// Back to the title page, ready to play again.
    private func finished() {
        isPlaying = false
        chapter += 1
        player.seek(-1.2)
    }

    func seek(_ time: Double) { player.seek(time) }
    func nudge(_ seconds: Double) { seek(player.position + seconds) }
    func restart() { seek(-0.6) }

    func toggleLoop() {
        loop = loop == nil && !isLive ? song.tempo.bars(4, from: player.position, until: song.duration) : nil
    }

    // MARK: Songs

    /// A MIDI file replaces the song, so it has to come before a recording opened along with it.
    func open(_ urls: [URL]) {
        let songs = ["mid", "midi", "kar", "rmi", "smf"]
        func isSong(_ url: URL) -> Bool { songs.contains(url.pathExtension.lowercased()) }
        let sounds = urls.filter(SoundBank.mayHold), others = urls.filter { !SoundBank.mayHold($0) }
        (others.filter(isSong) + others.filter { !isSong($0) }).forEach(open)
        if !sounds.isEmpty { addSounds(sounds) }
    }

    func open(_ url: URL) {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        switch url.pathExtension.lowercased() {
        case "mid", "midi", "kar", "rmi", "smf":
            do {
                load(try MIDIFile.load(url))
                songFile = url
                remember(url)
            } catch { say(trName(error.localizedDescription)) }
        case "mp3", "wav", "m4a", "aif", "aiff", "flac", "caf":
            do {
                if isLive { load(song, autoplay: false) }
                try player.attach(recording: url)
                recordingName = url.deletingPathExtension().lastPathComponent
                lineUp(url)
            } catch { say(tr("That recording could not be read.")) }
        case "sf2", "dls": addSounds([url])
        case "ommlook":
            do {
                var imported = try LookStore.read(url)
                imported.id = UUID()
                savedLooks.append(imported)
                storeLooks()
                pick(imported)
            } catch { say(tr("That look could not be read.")) }
        case "png", "jpg", "jpeg", "heic", "tiff", "webp":
            guard let palette = Palette.from(image: url) else { say(tr("No usable colours in that picture.")); return }
            edit { $0.palette = palette }
        default:
            say(tr("Oh My Midi opens MIDI, audio, SoundFonts, pictures and looks."))
        }
    }

    func load(_ song: Song, autoplay: Bool = true) {
        leaveLive()
        pause()
        chapter += 1
        self.song = song
        songFile = nil
        exportSettings.start = nil
        exportSettings.end = nil
        // Names that were typed belong to the piece before, also in the steps that undo leads back to.
        func forgetNames(_ look: Look) -> Look {
            var look = look
            for i in look.words.indices where [.title, .composer].contains(look.words[i].kind) { look.words[i].text = "" }
            return look
        }
        look = forgetNames(look)
        undoStack = undoStack.map(forgetNames)
        redoStack = redoStack.map(forgetNames)
        hiddenTracks = []
        leadTrack = nil
        loop = nil
        recordingName = nil
        soundEnds = nil
        field = SongField(device: device, song: song)
        field.recolor(look, hidden: [])
        player.load(song)
        thumbnails.invalidate()
        if autoplay { play() }
    }

    /// Finds where in the piece a recording begins.
    private func lineUp(_ url: URL) {
        recordingStart = 0
        soundEnds = nil
        foundStart = nil
        let song = song, name = url.deletingPathExtension().lastPathComponent
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = Alignment.samples(of: url, seconds: 660)
                .flatMap { Alignment.start(of: Alignment.onsets(in: $0, sampleRate: Alignment.sampleRate), in: song.notes, duration: song.duration) }
                .flatMap { $0.likeness > Alignment.match ? $0 : nil }
            let last = song.duration - (found?.seconds ?? 0)
            let ends = Alignment.samples(of: url, from: last, seconds: 17).map { last + (Alignment.silence(in: $0, sampleRate: Alignment.sampleRate) ?? Double($0.count) / Alignment.sampleRate) }
            DispatchQueue.main.async {
                guard let self, self.song.id == song.id, self.recording == url else { return }
                self.soundEnds = ends
                guard let found else { return self.say(tr("“%@” does not seem to match the notes. Set where it starts under Sound.", name)) }
                self.foundStart = found.seconds
                self.recordingStart = found.seconds
                self.say(tr("“%@” now plays in time with the notes.", name))
            }
        }
    }

    func detachRecording() {
        try? player.attach(recording: nil)
        recordingName = nil
        soundEnds = nil
    }

    /// Self-tests must not change what the app remembers.
    static let remembers = ProcessInfo.processInfo.environment["OMM_INSPECT"] == nil

    func choose(_ bank: SoundBank) {
        do {
            try player.use(bank)
            self.bank = bank
        } catch {
            self.bank = .system
            say(trName(error.localizedDescription))
            return
        }
        if Self.remembers { UserDefaults.standard.set(bank.url.path, forKey: "bank") }
    }

    /// Lists the SoundFonts among these files and folders. A single one is put to use at once.
    private func addSounds(_ places: [URL]) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = SoundBank.found(in: places)
            DispatchQueue.main.async { self?.add(found) }
        }
    }
    private func add(_ found: [SoundBank]) {
        guard let first = found.first else { say(tr("There are no SoundFonts in that folder.")); return }
        let new = found.filter { !banks.contains($0) }
        banks += new
        addedSounds += new.map(\.url.path)
        removedSounds.removeAll(where: addedSounds.contains)
        if found.count > 1 { say(tr("SoundFonts added: %@", "\(new.count)")); return }
        choose(first)
        // One that cannot be played is not worth listing.
        if bank != first { remove(first) }
    }
    /// Takes a sound off the list. Its file stays.
    func remove(_ bank: SoundBank) {
        if self.bank == bank { choose(.system) }
        banks.removeAll { $0 == bank }
        addedSounds.removeAll { $0 == bank.url.path }
        removedSounds.append(bank.url.path)
    }
    func addSoundsPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = SoundBank.extensions.compactMap { UTType(filenameExtension: $0) }
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        addSounds(panel.urls)
    }

    func openPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["mid", "midi", "kar", "rmi", "mp3", "wav", "m4a", "aiff", "flac", "sf2", "dls", "ommlook", "png", "jpg", "heic"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        open(panel.urls)
        showsLibrary = false
    }

    func show(_ tab: AdjustTab) { self.tab = tab; panel = .adjust }

    /// Takes a piece off the recent ones. Its file stays.
    func forget(_ url: URL) {
        recents.removeAll { $0 == url }
        if Self.remembers { UserDefaults.standard.set(recents.map(\.path), forKey: "recents") }
    }
    func clearRecents() {
        recents = []
        if Self.remembers { UserDefaults.standard.removeObject(forKey: "recents") }
    }

    func say(_ text: String) {
        notice = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in if self?.notice == text { self?.notice = nil } }
    }

    // MARK: Live

    func goLive() {
        guard !isLive else { return }
        pause()
        chapter += 1
        let live = LiveField(device: device)
        live.recolor(look, hidden: [])
        liveField = live
        liveStart = CACurrentMediaTime()
        field = live
        isLive = true
        player.livePrepare()
        midi.start()
    }

    func leaveLive() {
        guard isLive else { return }
        player.liveSilence()
        // Someone may reach for another piece without having kept what they played. A few seconds were only a try of the keys.
        if let take = liveTake(), take.notes.contains(where: { $0.end > 10 }) {
            do {
                remember(try store(take))
                say(tr("The take is under Recent."))
            } catch { say(tr("The take could not be saved.")) }
        }
        liveField = nil
        isLive = false
    }

    private var liveTime: Double { CACurrentMediaTime() - liveStart }

    /// May run on a CoreMIDI thread.
    func received(_ status: UInt8, _ a: UInt8, _ b: UInt8) {
        guard let live = liveField else { return }
        let channel = status & 15
        switch status & 0xF0 {
        case 0x90 where b > 0: live.noteOn(a, velocity: b, channel: channel, at: liveTime)
        case 0x80, 0x90: live.noteOff(a, channel: channel, at: liveTime)
        // The last eight controllers are commands to an instrument, such as silencing it.
        case 0xB0 where a >= 120: break
        case 0xA0..<0xF0: live.control(status, a, b, at: liveTime)
        default: break
        }
        player.liveSend(status, a, b)
    }

    func liveKey(_ pitch: UInt8, down: Bool) { received(down ? 0x90 : 0x80, pitch, down ? 92 : 0) }

    /// Stops, and turns what was played into a piece that can be played again and exported.
    func keepLiveTake() {
        guard let take = liveTake() else { return load(song, autoplay: false) }
        liveField = nil
        do { open(try store(take)) } catch {
            load(take)
            say(tr("The take could not be saved."))
        }
    }

    private func liveTake() -> Song? {
        guard let take = liveField?.take(until: liveTime) else { return nil }
        // The same in every language and region, so that files sort by date.
        let clock = Date.VerbatimFormatStyle(format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits)",
                                             timeZone: .current, calendar: Calendar(identifier: .gregorian))
        return Song(title: tr("Take %@", Date.now.formatted(clock)), notes: take.notes, tracks: [Track(id: 0, name: GeneralMIDI.name(0), channel: 0, program: 0)],
                    tempo: TempoMap(ticksPerQuarter: 960, tempoEvents: [], meterEvents: []), events: take.events)
    }

    /// Writes a take where other music apps keep theirs.
    private func store(_ take: Song) throws -> URL {
        let folder = ProcessInfo.processInfo.environment["OMM_INSPECT"].map { URL(fileURLWithPath: $0) } ?? .musicDirectory.appending(path: "Oh My Midi")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = (1...999).lazy.map { folder.appending(path: $0 == 1 ? "\(take.title).mid" : "\(take.title) (\($0)).mid") }.first { !FileManager.default.fileExists(atPath: $0.path) }
        guard let url else { throw CocoaError(.fileWriteFileExists) }
        try MIDIFile.data(from: take).write(to: url, options: .withoutOverwriting)
        return url
    }

    private func remember(_ url: URL) {
        recents = ([url] + recents.filter { $0 != url }).prefix(8).map { $0 }
        if Self.remembers { UserDefaults.standard.set(recents.map(\.path), forKey: "recents") }
    }

    // MARK: Looks

    /// One undo step per gesture: edits close together in time collapse into one.
    func edit(_ change: (inout Look) -> Void) {
        var next = look
        change(&next)
        guard next != look else { return }
        if Date.now.timeIntervalSince(lastEdit) > 0.6 { undoStack.append(look); redoStack = [] }
        lastEdit = .now
        look = next
    }

    /// Without `words`, the texts on screen survive the change of look, except the counter, which is part of the look itself.
    func apply(_ look: Look, words: [WordItem]? = nil) {
        var next = look
        next.words = words ?? self.look.words.map { word in word.kind == .counter ? look.words.first { $0.kind == .counter } ?? word : word }
        guard next != self.look else { return }
        undoStack.append(self.look)
        redoStack = []
        lastEdit = .distantPast
        self.look = next
    }

    /// Puts on a look from the library. One that someone saved comes with its texts the way they were styled.
    func pick(_ look: Look) {
        apply(look, words: savedLooks.contains { $0.id == look.id } ? look.words(keepingNamesFrom: self.look.words) : nil)
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(look)
        look = previous
        lastEdit = .distantPast
    }
    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(look)
        look = next
        lastEdit = .distantPast
    }

    func set(_ mode: Mode) {
        guard mode != self.mode else { return }
        lastLook[self.mode] = look
        let remembered = lastLook[mode] ?? LookLibrary.builtIn.first { $0.scene.isRoll == (mode == .roll) }!
        apply(remembered)
    }

    func step(_ offset: Int) {
        let all = looks
        let index = all.firstIndex { $0.id == look.id } ?? all.firstIndex { $0.name == look.name } ?? 0
        pick(all[(index + offset + all.count) % all.count])
    }

    func surprise() { apply(Look.surprise(mode: mode)) }

    /// Ready places for the real piano's camera. The first is the fixed one above it.
    static let cameraPlaces = ["Above"] + PianoCamera.places.map(\.name)
    /// The place the camera is in, or nil after it was moved by hand.
    var cameraPlace: Int? {
        guard let camera = look.camera else { return 0 }
        return PianoCamera.places.indices.first { PianoCamera.place($0, hasLid: look.hasLid) == camera }.map { $0 + 1 }
    }
    func setCamera(_ place: Int) { edit { $0.camera = place == 0 ? nil : PianoCamera.place(place - 1, hasLid: $0.hasLid) } }
    /// A camera in one of the ready places moves to where it takes in the lid; one placed by hand stays.
    func setLid(_ isOn: Bool) {
        let place = cameraPlace ?? 0
        edit {
            $0.hasLid = isOn
            if place > 0 { $0.camera = PianoCamera.place(place - 1, hasLid: isOn) }
        }
    }

    func saveLook() {
        var copy = look
        copy.id = UUID()
        let names = Set((LookLibrary.builtIn + savedLooks).map(\.name))
        let base = look.name.replacing(#/ \d+$/#, with: "")
        copy.name = (2...999).lazy.map { "\(base) \($0)" }.first { !names.contains($0) } ?? base
        savedLooks.append(copy)
        storeLooks()
        look = copy
    }

    private func storeLooks() {
        do { try LookStore.save(lookFile) } catch { say(tr("The look could not be saved there.")) }
    }

    func rename(_ target: Look, to name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let index = savedLooks.firstIndex(where: { $0.id == target.id }) else { return }
        savedLooks[index].name = name
        storeLooks()
        if look.id == target.id { look.name = name }
    }

    private static let lookType = NSPasteboard.PasteboardType("io.github.nytsai1029.ohmymidi.look")
    func copyLook() {
        guard let data = try? look.packed() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(data, forType: Self.lookType)
    }
    func pasteLook() {
        guard let data = NSPasteboard.general.data(forType: Self.lookType), var pasted = try? Look(packed: data) else { return NSSound.beep() }
        pasted.id = UUID()
        apply(pasted)
    }

    // MARK: Background picture

    func chooseBackdrop() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setBackdrop(url)
    }
    func setBackdrop(_ url: URL) {
        do {
            let file = try Backdrops.shared.add(url)
            edit { $0.backdrop = Backdrop(file: file, dimming: $0.backdrop?.dimming, blur: $0.backdrop?.blur ?? 0) }
        } catch { say(tr("That picture could not be read.")) }
    }
    func takeBackdropColours() {
        guard let url = look.backdrop.flatMap({ Backdrops.shared.url($0.file) }), let palette = Palette.from(image: url) else { return say(tr("No usable colours in that picture.")) }
        edit { $0.palette = palette }
    }

    func deleteLook(_ target: Look) {
        savedLooks.removeAll { $0.id == target.id }
        storeLooks()
    }

    func shareLook() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = trName(look.name, in: "look") + ".ommlook"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try LookStore.write(look, to: url) } catch { say(tr("The look could not be saved there.")) }
    }

    private func lookDidChange(from old: Look) {
        if old.palette != look.palette || old.mapping != look.mapping || old.trackColors != look.trackColors || old.scene != look.scene || old.values["roll.waiting"] != look.values["roll.waiting"] { field.recolor(look, hidden: hiddenTracks) }
        if look.scene != .lab { showsShaderEditor = false; labError = nil }
    }

    // MARK: Pictures

    /// From a moment before the first note until the last sound has faded, or the part that was chosen.
    var exportRange: ClosedRange<Double> {
        if exportSettings.usesLoop, let loop { return loop }
        let start = exportSettings.start ?? -0.8
        return start...max(start + 0.5, exportSettings.end ?? song.duration + max(1.8, ending))
    }

    /// Asks where to save, and proposes a name.
    func destination(_ type: UTType) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = "\(song.shownTitle) – \(trName(look.name, in: "look"))"
        return panel.runModal() == .OK ? panel.url : nil
    }

    private(set) var isSavingFrame = false
    @ObservationIgnored var shownInk: () -> MTLTexture? = { nil }

    func saveFrame() {
        guard !isSavingFrame, let url = destination(.png) else { return }
        writeFrame(to: url)
    }

    /// Made aside, because the piano from a new place takes a minute.
    func writeFrame(to url: URL) {
        let (width, height) = exportSettings.size
        var input = frame(at: CACurrentMediaTime(), dt: 1.0 / 60, scale: Float(min(width, height)) / 900, headroom: 1)
        input.transparent = exportSettings.isTransparent
        input.titleShade = 0
        input.ink = shownInk()
        let song = song, lead = leadTrack, hidden = hiddenTracks, isLive = isLive
        isSavingFrame = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [self] in if isSavingFrame { notice = tr("Saving the frame…") } }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            // The notes on screen may be coloured anew meanwhile.
            if !isLive {
                let field = SongField(device: RenderContext.shared.device, song: song)
                field.setLead(track: lead)
                field.recolor(input.look, hidden: hidden)
                input.field = field
            }
            var isSaved = true
            do { try StillRenderer.writePNG(StillRenderer(width: width, height: height).image(input), to: url) } catch { isSaved = false }
            DispatchQueue.main.async { [self] in
                isSavingFrame = false
                say(tr(isSaved ? "The frame is saved." : "The picture could not be saved there."))
            }
        }
    }

    // MARK: Tracks

    func toggleTrack(_ id: Int) {
        hiddenTracks.formSymmetricDifference([id])
        tracksChanged()
    }

    func solo(_ id: Int) {
        let others = Set(song.tracks.map(\.id)).subtracting([id])
        hiddenTracks = hiddenTracks == others ? [] : others
        tracksChanged()
    }

    func follow(_ id: Int?) {
        leadTrack = id
        (field as? SongField)?.setLead(track: id)
        tracksChanged()
    }

    /// Colour a track is drawn in when colours follow tracks.
    func trackColor(_ id: Int) -> String { look.trackColor(slot: trackSlots[id] ?? 0) }
    func setTrackColor(_ id: Int, _ hex: String) {
        edit { look in
            look.mapping = .track
            look.trackColors[trackSlots[id] ?? 0] = hex
        }
    }
    private var trackSlots: [Int: Int] { (field as? SongField)?.slots ?? [:] }

    var leadNotes: [Int] { (field as? SongField)?.song.lead ?? song.lead }

    /// Pitch under the dot, gliding between melody notes.
    func melodyHeight(at time: Double) -> Double { field.melodyPitch(at: time) }

    private func tracksChanged() {
        field.recolor(look, hidden: hiddenTracks)
        player.mutedTracks = hiddenTracks
    }

    // MARK: Frames

    private var lyrics: [(text: String, start: Double, end: Double)] { song.lyricLines }

    func frame(at host: Double, dt: Double, scale: Float, headroom: Float) -> FrameInput {
        let time = isLive ? liveTime : player.audiblePosition(at: host)
        var input = FrameInput(field: field, look: look, time: time, dt: dt, wall: host)
        input.isPlaying = isPlaying || isLive
        input.scale = scale
        input.titleIsSettled = true
        input.chapter = chapter
        titleShade += ((isPresenting ? 0 : 1) - titleShade) * min(1, Float(dt) * 7)
        input.titleBar = Float(Metric.topBar)
        input.titleShade = titleShade
        input.headroom = look.palette.isLight ? 1 : min(headroom, 2.5)
        input.title = isLive ? "" : song.shownTitle
        input.composer = isLive ? "" : song.shownComposer
        if !song.lyrics.isEmpty, !isLive { input.lyric = lyrics.last { $0.start <= time && time < $0.end } }
        if clock.time != time || isLive { clock.move(to: time, field.signals(at: time)) }
        return input
    }
}

extension Song {
    /// Karaoke files mark new lines with a slash; others just leave a pause.
    var lyricLines: [(text: String, start: Double, end: Double)] {
        var lines: [(text: String, start: Double, end: Double)] = []
        var last = -10.0
        for event in lyrics where !event.text.hasPrefix("@") {
            let breaks = event.text.contains { "/\\\r\n".contains($0) } || event.time - last > 3
            let text = event.text.filter { !"/\\\r\n".contains($0) }
            if breaks || lines.isEmpty {
                if !lines.isEmpty { lines[lines.count - 1].end = min(event.time, last + 3) }
                lines.append((text, event.time, event.time + 4))
            } else {
                lines[lines.count - 1].text += text
                lines[lines.count - 1].end = event.time + 3
            }
            last = event.time
        }
        return lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}

enum LookStore {
    // Self-tests keep their looks to themselves.
    private static let folder = ProcessInfo.processInfo.environment["OMM_INSPECT"].map { URL(fileURLWithPath: $0) } ?? .applicationSupportDirectory.appending(path: "OhMyMidi")
    private static var file: URL {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "Looks.json")
    }
    static func load() -> LookFile {
        Backdrops.shared.folder = folder.appending(path: "Backgrounds")
        guard let data = try? Data(contentsOf: file) else { return LookFile() }
        if let looks = try? LookFile(data) { return looks }
        // Out of the way of the next save, for whoever still wants to repair it.
        try? FileManager.default.moveItem(at: file, to: file.deletingLastPathComponent().appending(path: "Looks damaged \(Int(Date.now.timeIntervalSince1970)).json"))
        return LookFile()
    }
    static func save(_ looks: LookFile) throws { try looks.data().write(to: file, options: .atomic) }
    static func read(_ url: URL) throws -> Look { try Look(packed: Data(contentsOf: url)) }
    static func write(_ look: Look, to url: URL) throws { try look.packed().write(to: url, options: .atomic) }
}

/// Small stills of every look, drawn by the real renderer with the current song.
@Observable final class Thumbnails {
    private(set) var images: [String: CGImage] = [:]
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var requested: Set<String> = []
    @ObservationIgnored private let queue = DispatchQueue(label: "thumbnails", qos: .utility)
    @ObservationIgnored private lazy var still = StillRenderer(width: 384, height: 240)

    static func key(_ look: Look) -> String { "\(look.scene)|\(look.palette.hashValue)|\(look.mapping)|\(look.values.hashValue)|\(look.shader.hashValue)|\(look.camera.hashValue)|\(look.hasLid)|\(look.backdrop.hashValue)" }

    func invalidate() {
        generation += 1
        requested = []
    }

    func request(_ look: Look, song: Song) {
        let key = Self.key(look)
        guard requested.insert(key).inserted else { return }
        let generation = generation
        queue.async { [self] in
            guard generation == self.generation else { return }
            let field = SongField(device: RenderContext.shared.device, song: song)
            field.recolor(look, hidden: [])
            // The liveliest moment makes the most honest preview.
            let moments = stride(from: 4.0, to: max(5, song.duration - 4), by: 1.0)
            let time = moments.max { song.analysis.value(.loudness, at: $0) < song.analysis.value(.loudness, at: $1) } ?? 5
            var input = FrameInput(field: field, look: look, time: time, dt: 1.0 / 60, wall: time)
            input.look.words = []
            input.scale = 0.42
            still.renderer.reset()
            let image = still.image(input)
            DispatchQueue.main.async { if generation == self.generation { self.images[key] = image } }
        }
    }
}
