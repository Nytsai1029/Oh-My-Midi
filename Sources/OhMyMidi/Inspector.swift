import AppKit
import AVFoundation
import OMMCore
import OMMRender

/// Drives the running app from a script and photographs its own window. For checking the interface without a person present.
/// `OMM_INSPECT=/folder OMM_STEPS="wait:2,shot:a,mode:stage,…"`.
enum Inspector {
    static var gpuCost = 0.0
    private(set) static var isActive = false

    static var isRequested: Bool { ProcessInfo.processInfo.environment["OMM_INSPECT"] != nil }

    static func startIfAsked(_ model: AppModel) {
        guard let folder = ProcessInfo.processInfo.environment["OMM_INSPECT"] else { return }
        isActive = true
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        model.player.volume = 0
        let steps = (ProcessInfo.processInfo.environment["OMM_STEPS"] ?? "wait:2,shot:window").split(separator: ",").map(String.init)
        // Stay out of the way of whoever is using the Mac, including Stage Manager's side strip.
        for window in NSApp.windows {
            window.collectionBehavior = [.canJoinAllApplications, .auxiliary]
            window.orderBack(nil)
        }
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { drawUnseen(model) }
        Task { @MainActor in
            for step in steps {
                let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
                await run(parts[0], parts.count > 1 ? parts[1] : "", model, URL(fileURLWithPath: folder))
            }
            exit(0)
        }
    }

    @MainActor private static func run(_ name: String, _ value: String, _ model: AppModel, _ folder: URL) async {
        switch name {
        case "wait": try? await Task.sleep(for: .seconds(Double(value) ?? 1))
        case "shot": capture(to: folder.appending(path: value + ".png"), isLight: model.look.palette.isLight)
        case "mode": model.set(value == "roll" ? .roll : .stage)
        case "look": if let look = LookLibrary.builtIn.first(where: { $0.name == value }) { model.apply(look) }
        case "save": model.saveLook()
        case "saved": if let look = model.savedLooks.first(where: { $0.name == value }) { model.pick(look) } else { print("no saved look called \(value)") }
        case "panel": model.panel = value == "adjust" ? .adjust : value == "export" ? .export : nil
        case "tab": model.tab = AdjustTab(rawValue: value) ?? .look
        case "library": model.showsLibrary = value == "on"
        case "shader": model.showsShaderEditor = value == "on"
        case "play": value == "on" ? model.play() : model.pause()
        case "seek": model.seek(Double(value) ?? 0)
        case "loop": model.toggleLoop()
        case "live": model.goLive()
        case "key": model.liveKey(UInt8(value) ?? 60, down: true)
        case "press", "release": // key code+what that key types, so that other keyboards can be tried
            let parts = value.split(separator: "+", maxSplits: 1).map(String.init)
            guard parts.count == 2, let code = UInt16(parts[0]), let window = NSApp.windows.first(where: \.isVisible),
                  let event = NSEvent.keyEvent(with: name == "press" ? .keyDown : .keyUp, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                               context: nil, characters: parts[1], charactersIgnoringModifiers: parts[1], isARepeat: false, keyCode: code) else { return }
            NSApp.postEvent(event, atStart: false)
            try? await Task.sleep(for: .milliseconds(60))
        case "voice": // everything VoiceOver can reach, with what it reads out
            func list(_ element: Any, _ depth: Int) {
                guard depth < 40, let item = element as? NSObject else { return }
                func ask(_ name: String) -> Any? { item.responds(to: Selector(name)) ? item.value(forKey: name) : nil }
                let role = ask("accessibilityRole") as? String ?? "", label = ask("accessibilityLabel") as? String ?? "", title = ask("accessibilityTitle") as? String ?? ""
                if !["AXGroup", "AXUnknown", "AXScrollArea", ""].contains(role) || !label.isEmpty {
                    print("voice \(value): \(role) “\(label.isEmpty ? title : label)” \(ask("accessibilityValue").map { "\($0)".prefix(60) } ?? "")")
                }
                for child in ask("accessibilityChildren") as? [Any] ?? [] { list(child, depth + 1) }
            }
            // The interface describes itself only once someone seems to listen.
            NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
            try? await Task.sleep(for: .seconds(1))
            if let view = NSApp.windows.first(where: \.isVisible)?.contentView { list(view, 0) }
        case "held": print("\(value): keys down", (model.field as? LiveField)?.held ?? [])
        case "leave": NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        case "midi": // status+data+data in hexadecimal, as an instrument would send it
            let bytes = value.split(separator: "+").compactMap { UInt8($0, radix: 16) }
            if bytes.count == 3 { model.received(bytes[0], bytes[1], bytes[2]) }
        case "drop": model.isDropTarget = value == "on"
        case "present": model.isPresenting = value == "on"
        case "open": model.open(value.split(separator: "+").map { URL(fileURLWithPath: String($0)) })
        case "song": model.load(value == "canon" ? Composer.canonInD() : value == "prelude" ? Composer.preludeInC() : Composer.compose(seed: 7, mood: Mood(rawValue: value)))
        case "words": model.edit { look in for i in look.words.indices { look.words[i].isOn = value.contains(look.words[i].kind.rawValue) } }
        case "patch":
            let parts = value.split(separator: "+").map(String.init)
            if parts.count == 2, let signal = Signal(rawValue: parts[0]) { model.edit { $0.patches.append(Patch(signal: signal, target: parts[1], amount: 0.35)) } }
        case "size":
            let parts = value.split(separator: "x").compactMap { Double($0) }
            if parts.count == 2, let window = NSApp.windows.first(where: { $0.isVisible }) {
                // The size is for the test only and must not be remembered.
                window.setFrameAutosaveName("")
                window.setContentSize(NSSize(width: parts[0], height: parts[1]))
            }
        case "cost": print("GPU \(value): \(String(format: "%.2f", gpuCost * 1000)) ms")
        case "hit": // which view would take a click at x+y, measured from the top left
            let parts = value.split(separator: "+").compactMap { Double($0) }
            if parts.count == 2, let window = NSApp.windows.first(where: \.isVisible), let frame = window.contentView?.superview {
                let point = NSPoint(x: parts[0], y: frame.bounds.height - parts[1])
                print("hit \(value):", frame.hitTest(point).map { String(describing: type(of: $0)) } ?? "nothing")
            }
        case "language": Language.shared.use(value)
        case "type": // into the field that is being edited
            (NSApp.windows.first(where: \.isVisible)?.firstResponder as? NSTextView)?.insertText(value, replacementRange: NSRange(location: 0, length: 100))
        case "symbol": model.edit { look in for i in look.words.indices { look.words[i].isSymbol = value == "on" } }
        case "font": model.edit { look in for i in look.words.indices where [.title, .composer].contains(look.words[i].kind) { look.words[i].family = value.replacingOccurrences(of: "+", with: " ") } }
        case "values": print("\(value):", model.look.values.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "), model.look.words.first { $0.kind == .title }.map { "title in \($0.family ?? $0.face.rawValue) at \($0.x), \($0.y)" } ?? "", model.look.camera.map { "camera turned \(Int($0.turn)), tilted \(Int($0.tilt))" } ?? "")
        case "popover": // photographs whatever is open beside the window
            let others = NSApp.windows.filter(\.isVisible).dropFirst()
            print("popover windows:", others.count)
            if let window = others.last, let view = window.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: image)
                if let picture = image.cgImage { try? StillRenderer.writePNG(picture, to: folder.appending(path: value + ".png")) }
            }
        case "missing": print("missing in \(Language.shared.code):", Language.shared.missing.sorted())
        case "menus": // every menu's title and items
            func list(_ menu: NSMenu, _ depth: Int) {
                // Their items are filled in when they open.
                menu.delegate?.menuNeedsUpdate?(menu); menu.update()
                for item in menu.items where !item.isHidden { print(String(repeating: "  ", count: depth) + (item.isSeparatorItem ? "—" : item.isSectionHeader ? "[\(item.title)]" : item.title)); if let sub = item.submenu { list(sub, depth + 1) } }
            }
            if let menu = NSApp.mainMenu { list(menu, 0) }
        case "code": model.edit { $0.shader = value.replacingOccurrences(of: "+", with: " ") }
        case "sound": model.exportSettings.hasSound = value == "on"
        case "quality": if let quality = ExportSettings.Quality(rawValue: value) { model.exportSettings.quality = quality }
        case "export": // seconds from the current position, or "part" for the part chosen in the panel, into the inspection folder; "stop" cancels
            if value == "stop" { model.exporter.cancel(); return }
            let start = max(0, model.clock.time)
            // "bad" aims at a folder nobody may write to.
            var url = value == "bad" ? URL(fileURLWithPath: "/System/inside.mp4") : folder.appending(path: "inside.mp4")
            var settings = model.exportSettings
            settings.lines = 1080
            if settings.fileType == .mov, value != "bad" { url = folder.appending(path: "inside.mov") }
            model.exporter.start(.init(song: model.song, look: model.look, hidden: model.hiddenTracks, leadTrack: model.leadTrack, bank: model.bank, recording: model.recording, recordingStart: model.recordingStart,
                                       range: value == "part" ? model.exportRange : start...(start + (Double(value) ?? 3)), settings: settings, url: url))
        case "shape": if let shape = ExportSettings.Shape(rawValue: value.replacing("x", with: ":")) { model.exportSettings.shape = shape }
        case "transparent": model.exportSettings.isTransparent = true
        case "codec": if let codec = ExportSettings.Codec.allCases.first(where: { $0.name == value }) { model.exportSettings.codec = codec }
        case "part": // from+to, in seconds
            let ends = value.split(separator: "+").compactMap { Double($0) }
            if ends.count == 2 { model.exportSettings.start = ends[0]; model.exportSettings.end = ends[1] }
        case "exported": // waits for the end, and tells how long it took
            let began = Date()
            while model.exporter.progress != nil { try? await Task.sleep(for: .milliseconds(20)) }
            print("exported \(value): \(String(format: "%.1f s", -began.timeIntervalSinceNow)), failure \(model.exporter.failure ?? "none")")
        case "exporting": print("\(value): progress \(model.exporter.progress.map { String(format: "%.2f", $0) } ?? "none"), finished \(model.exporter.finished?.lastPathComponent ?? "none"), failure \(model.exporter.failure ?? "none")")
        case "frame": // saves the picture, and tells how long that took and how long the app did not react
            let began = Date()
            var last = began, pause = 0.0
            model.writeFrame(to: folder.appending(path: value + ".png"))
            while model.isSavingFrame { try? await Task.sleep(for: .milliseconds(10)); pause = max(pause, -last.timeIntervalSinceNow); last = Date() }
            print("frame \(value): \(String(format: "%.1f s, longest pause %.2f s", -began.timeIntervalSinceNow, pause)), notice \(model.notice ?? "none")")
        case "camera": // turn+tilt+distance+x+y+z, or the name of a place
            let v = value.split(separator: "+").compactMap { Float($0) }
            if v.count == 6 { model.edit { $0.camera = PianoCamera(turn: v[0], tilt: v[1], distance: v[2], x: v[3], y: v[4], z: v[5]) } }
            else { model.setCamera(AppModel.cameraPlaces.firstIndex(of: value) ?? 0) }
        case "lid": model.setLid(value == "on")
        case "stall": // the longest time the app did not react since the last time this was asked
            if watch == nil {
                let new = Watch()
                watch = new
                Thread.detachNewThread { while true { new.ask(); usleep(4000) } }
            }
            try? await Task.sleep(for: .milliseconds(50))
            print("stall \(value): \(String(format: "%.0f ms", (watch?.take() ?? 0) * 1000))")
        case "backdrop": if value == "none" { model.edit { $0.backdrop = nil } } else { model.setBackdrop(URL(fileURLWithPath: value)) }
        case "colours": model.takeBackdropColours()
        case "undo": model.undo()
        case "close": NSApp.windows.first(where: \.isVisible)?.performClose(nil)
        case "quit": // from a timer, so that the steps go on while the app asks
            NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
        case "answer": NSApp.stopModal(withCode: value == "1" ? .alertFirstButtonReturn : .alertSecondButtonReturn)
        case "listen": // level of the synth every 4 seconds for so many seconds, with the number of notes that should be sounding
            let lock = NSLock()
            nonisolated(unsafe) var sum = 0.0, count = 0
            model.player.dry.installTap(onBus: 0, bufferSize: 4096, format: nil) { buffer, _ in
                lock.lock(); defer { lock.unlock() }
                for i in stride(from: 0, to: Int(buffer.frameLength), by: 4) { let v = Double(buffer.floatChannelData![0][i]); sum += v * v; count += 1 }
            }
            let began = Date()
            while Date().timeIntervalSince(began) < (Double(value) ?? 20) {
                let from = model.player.position
                try? await Task.sleep(for: .seconds(4))
                let to = model.player.position
                lock.lock()
                let level = (sum / Double(max(1, count))).squareRoot()
                sum = 0; count = 0
                lock.unlock()
                print("listen \(String(format: "%6.1f", to)): level \(String(format: "%.4f", level)), \(model.player.samplerState.map { "voices \($0.voices), late \($0.missed), " } ?? "")notes struck \(model.song.notes.filter { $0.start >= from && $0.start < to }.count)")
            }
            model.player.dry.removeTap(onBus: 0)
        case "tape": // plays for so many seconds, and tells how far the clicks of a recording are from the notes
            let lock = NSLock()
            nonisolated(unsafe) var clicks: [Double] = []
            model.player.tapeOutput.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, when in
                lock.lock(); defer { lock.unlock() }
                let start = AVAudioTime.seconds(forHostTime: when.hostTime)
                for i in 0..<Int(buffer.frameLength) where abs(buffer.floatChannelData![0][i]) > 0.1 {
                    let time = start + Double(i) / buffer.format.sampleRate
                    if time - (clicks.last ?? 0) > 0.2 { clicks.append(time) }
                }
            }
            model.play()
            try? await Task.sleep(for: .seconds(Double(value) ?? 5))
            model.player.tapeOutput.removeTap(onBus: 0)
            lock.lock()
            let late = clicks.map { click -> Double in
                let at = model.player.position(at: click), note = model.song.notes.min { abs($0.start - at) < abs($1.start - at) }!
                return (at - note.start) / model.speed * 1000
            }
            lock.unlock()
            model.pause()
            print("tape at \(model.speed)×, starts at \(String(format: "%.3f", model.recordingStart)): late by", late.map { String(format: "%+.0f", $0) }.joined(separator: " "), "ms")
        case "speed": model.speed = Double(value) ?? 1
        case "finish": // plays the last seconds before the final note's end, and tells how the sound goes out
            let lock = NSLock(), began = Date()
            nonisolated(unsafe) var level: [Double] = []
            model.seek(model.song.duration - (Double(value) ?? 2))
            model.player.tapeOutput.installTap(onBus: 0, bufferSize: 24_000, format: nil) { buffer, _ in
                let samples = UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
                lock.lock(); level.append(10 * log10(samples.reduce(0) { $0 + Double($1 * $1) } / Double(max(1, samples.count)) + 1e-12)); lock.unlock()
            }
            model.play()
            while model.isPlaying, Date().timeIntervalSince(began) < 30 { try? await Task.sleep(for: .milliseconds(50)) }
            model.player.tapeOutput.removeTap(onBus: 0)
            lock.lock()
            print("finish: ending \(String(format: "%.1f", model.ending)) s, played \(String(format: "%.1f", Date().timeIntervalSince(began))) s, level", level.map { String(format: "%.0f", $0) }.joined(separator: " "))
            lock.unlock()
        case "bank": if let bank = model.banks.first(where: { $0.name.hasPrefix(value) }) { model.choose(bank) }
        case "sound": // loudness and brightness of one note, enough to tell instruments apart
            var peak: Float = 0, crossings = 0, count = 0, last: Float = 0
            let lock = NSLock()
            model.player.dry.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
                lock.lock(); defer { lock.unlock() }
                let samples = buffer.floatChannelData![0]
                for i in 0..<Int(buffer.frameLength) {
                    peak = max(peak, abs(samples[i]))
                    if (samples[i] > 0) != (last > 0) { crossings += 1 }
                    last = samples[i]
                    count += 1
                }
            }
            model.player.liveSend(0x90, 60, 100)
            try? await Task.sleep(for: .milliseconds(700))
            model.player.liveSend(0x80, 60, 0)
            model.player.dry.removeTap(onBus: 0)
            lock.lock()
            print("sound \(value): peak \(String(format: "%.3f", peak)), crossings \(crossings * 1000 / max(1, count)) per 1000 samples")
            lock.unlock()
            try? await Task.sleep(for: .milliseconds(300))
        case "click", "drag": // x+y, or x1+y1+x2+y2, in points from the top left; sent as real mouse events
            let p = value.split(separator: "+").compactMap { Double($0) }
            guard p.count >= 2, let window = NSApp.windows.first(where: \.isVisible) else { return }
            let from = CGPoint(x: p[0], y: p[1]), to = p.count == 4 ? CGPoint(x: p[2], y: p[3]) : from
            await mouse(.leftMouseDown, from, window)
            if to != from { for k in 1...12 { await mouse(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * Double(k) / 12, y: from.y + (to.y - from.y) * Double(k) / 12), window) } }
            if name == "drag" { capture(to: folder.appending(path: "drag.png")) }
            await mouse(.leftMouseUp, to, window)
            try? await Task.sleep(for: .milliseconds(250))
        case "hover": // x+y; handed to whoever tracks the pointer there, as the window only does that for the real one
            let p = value.split(separator: "+").compactMap { Double($0) }
            guard p.count == 2, let window = NSApp.windows.first(where: \.isVisible), let content = window.contentView,
                  let event = NSEvent.mouseEvent(with: .mouseMoved, location: NSPoint(x: p[0], y: content.bounds.height - p[1]), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return }
            func tell(_ view: NSView) {
                for area in view.trackingAreas where area.options.contains(.mouseMoved) { (area.owner as? NSResponder)?.mouseMoved(with: event) }
                view.subviews.forEach(tell)
            }
            tell(content)
        case "context": // x+y, and the words of an item to choose; prints the menu that a right click opens there
            let parts = value.split(separator: "+", maxSplits: 2).map(String.init), p = parts.prefix(2).compactMap { Double($0) }
            guard p.count == 2, let window = NSApp.windows.first(where: \.isVisible), let content = window.contentView else { return }
            let at = NSPoint(x: p[0], y: content.bounds.height - p[1])
            guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
            var view = content.hitTest(at), menu: NSMenu?
            while let here = view, menu == nil { menu = here.menu(for: event); view = here.superview }
            menu?.delegate?.menuNeedsUpdate?(menu!); menu?.update()
            print("context \(value):", menu?.items.map(\.title).joined(separator: ", ") ?? "no menu")
            if parts.count == 3, let menu, let index = menu.items.firstIndex(where: { $0.title == parts[2] }) { menu.performActionForItem(at: index) }
        case "state":
            print("\(value): mode \(model.mode.rawValue), playing \(model.isPlaying), time \(String(format: "%.1f", model.clock.time)), panel \(model.panel.map { "\($0)" } ?? "none"), tab \(model.tab.rawValue), mapping \(model.look.mapping), bank \(model.bank.name), library \(model.showsLibrary),",
                  "patches \(model.look.patches.map(\.id)), song \(model.song.title), recording \(model.recordingName ?? "none"), loop \(model.loop.map { String(format: "%.1f-%.1f", $0.lowerBound, $0.upperBound) } ?? "none"), look \(model.look.name)")
        case "cpu":
            var before = rusage(), after = rusage()
            getrusage(RUSAGE_SELF, &before)
            try? await Task.sleep(for: .seconds(2))
            getrusage(RUSAGE_SELF, &after)
            func seconds(_ r: rusage) -> Double { Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6 }
            print("CPU \(value): \(Int((seconds(after) - seconds(before)) / 2 * 100))% of one core")
        case "developed": // waits until the piano's picture is finished, and says how long that took
            let started = Date.now
            waits = []
            while model.developing != nil || Date.now.timeIntervalSince(started) < 1, Date.now.timeIntervalSince(started) < 170 { try? await Task.sleep(for: .milliseconds(100)) }
            print("developed \(value): \(String(format: "%.1f", Date.now.timeIntervalSince(started)))s, frames \(times(waits))")
        case "frames":
            waits = []
            try? await Task.sleep(for: .seconds(3))
            print("frames \(value): \(times(waits))")
        case "surprise": model.surprise()
        default: print("Unknown step \(name)")
        }
    }

    private static func times(_ list: [Double]) -> String {
        let sorted = list.sorted()
        guard !sorted.isEmpty else { return "none" }
        return String(format: "%.0f ms, slowest tenth %.0f ms", sorted[sorted.count / 2], sorted[sorted.count * 9 / 10])
    }

    @MainActor private static func mouse(_ type: NSEvent.EventType, _ point: CGPoint, _ window: NSWindow) async {
        let location = NSPoint(x: point.x, y: window.frame.height - point.y)
        if let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { window.sendEvent(event) }
        try? await Task.sleep(for: .milliseconds(16))
    }

    // MARK: Stalls

    private static var watch: Watch?
    /// Asks the main thread over and over, and remembers the longest it took to answer.
    private final class Watch: @unchecked Sendable {
        private let lock = NSLock()
        private var longest = 0.0
        func ask() {
            let asked = CACurrentMediaTime(), answered = DispatchSemaphore(value: 0)
            DispatchQueue.main.async { answered.signal() }
            answered.wait()
            lock.lock(); longest = max(longest, CACurrentMediaTime() - asked); lock.unlock()
        }
        func take() -> Double { lock.lock(); defer { longest = 0; lock.unlock() }; return longest }
    }

    /// An app may photograph its own windows without screen recording permission.
    // MARK: Without a display

    private static var unseen: (renderer: StillRenderer, picture: CGImage?)?
    /// Milliseconds each of those frames took, its copy back from the GPU included.
    private static var waits: [Double] = []

    /// A sleeping display asks for no frames and shows no windows, so the picture is drawn aside, twenty times a second.
    private static func drawUnseen(_ model: AppModel) {
        var last = CACurrentMediaTime()
        Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
            guard let size = canvas()?.bounds.size else { return }
            let width = Int(size.width) * 2, height = Int(size.height) * 2
            if unseen?.renderer.width != width || unseen?.renderer.height != height {
                let renderer = StillRenderer(width: width, height: height, renderer: unseen?.renderer.renderer)
                renderer.renderer.transition = 0.6
                unseen = (renderer, nil)
                // It knows where the texts are, which is what a drag asks for.
                (canvas() as? MetalCanvas)?.renderer = renderer.renderer
            }
            let now = CACurrentMediaTime()
            let begin = CACurrentMediaTime(), picture = unseen?.renderer.image(model.frame(at: now, dt: min(0.1, now - last), scale: 2, headroom: 1), isNext: true)
            unseen?.picture = picture
            waits.append((CACurrentMediaTime() - begin) * 1000)
            last = now
        }
    }

    private static func canvas() -> NSView? {
        func search(_ view: NSView) -> NSView? { view is MetalCanvas ? view : view.subviews.lazy.compactMap(search).first }
        return NSApp.windows.first { $0.isVisible && $0.contentView != nil }?.contentView.flatMap(search)
    }

    private static func captureUnseen(to url: URL, isLight: Bool) {
        guard let picture = unseen?.picture, let canvas = canvas(), let view = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil })?.contentView,
              let interface = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: interface)
        let width = Int(view.bounds.width) * 2, height = Int(view.bounds.height) * 2, place = canvas.convert(canvas.bounds, to: nil)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.displayP3)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let front = interface.cgImage else { return }
        context.draw(front, in: CGRect(x: 0, y: 0, width: width, height: height))
        // The interface comes with an opaque ground, so controls over the picture show only where they stand out from it.
        context.setBlendMode(isLight ? .darken : .lighten)
        context.draw(picture, in: CGRect(x: place.minX * 2, y: place.minY * 2, width: place.width * 2, height: place.height * 2))
        if let image = context.makeImage() { try? StillRenderer.writePNG(image, to: url) }
    }

    private static func capture(to url: URL, isLight: Bool = false) {
        if unseen != nil { return captureUnseen(to: url, isLight: isLight) }
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
              let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { print("No window"); return }
        let create = unsafeBitCast(symbol, to: Capture.self)
        guard let image = create(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0)?.takeRetainedValue() else { print("Capture refused"); return }
        try? StillRenderer.writePNG(image, to: url)
    }
}
