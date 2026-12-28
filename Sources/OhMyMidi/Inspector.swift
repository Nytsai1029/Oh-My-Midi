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
        model.player.volume = 0
        let steps = (ProcessInfo.processInfo.environment["OMM_STEPS"] ?? "wait:2,shot:window").split(separator: ",").map(String.init)
        // Stay out of the way of whoever is using the Mac, including Stage Manager's side strip.
        for window in NSApp.windows {
            window.collectionBehavior = [.canJoinAllApplications, .auxiliary]
            window.orderBack(nil)
        }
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
        case "shot": capture(to: folder.appending(path: value + ".png"))
        case "mode": model.set(value == "roll" ? .roll : .stage)
        case "look": if let look = LookLibrary.builtIn.first(where: { $0.name == value }) { model.apply(look) }
        case "panel": model.panel = value == "adjust" ? .adjust : value == "export" ? .export : nil
        case "tab": model.tab = AdjustTab(rawValue: value) ?? .look
        case "library": model.showsLibrary = value == "on"
        case "shader": model.showsShaderEditor = value == "on"
        case "play": value == "on" ? model.play() : model.pause()
        case "seek": model.seek(Double(value) ?? 0)
        case "loop": model.toggleLoop()
        case "live": model.goLive()
        case "key": model.liveKey(UInt8(value) ?? 60, down: true)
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
        case "code": model.edit { $0.shader = value.replacingOccurrences(of: "+", with: " ") }
        case "export": // seconds from the current position, into the inspection folder; "stop" cancels
            if value == "stop" { model.exporter.cancel(); return }
            let start = max(0, model.clock.time)
            // "bad" aims at a folder nobody may write to.
            let url = value == "bad" ? URL(fileURLWithPath: "/System/inside.mp4") : folder.appending(path: "inside.mp4")
            var settings = ExportSettings()
            settings.lines = 1080
            model.exporter.start(.init(song: model.song, look: model.look, hidden: model.hiddenTracks, leadTrack: model.leadTrack, bank: model.bank, recording: nil,
                                       range: start...(start + (Double(value) ?? 3)), settings: settings, url: url))
        case "exporting": print("\(value): progress \(model.exporter.progress.map { String(format: "%.2f", $0) } ?? "none"), finished \(model.exporter.finished?.lastPathComponent ?? "none"), failure \(model.exporter.failure ?? "none")")
        case "undo": model.undo()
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
        case "surprise": model.surprise()
        default: print("Unknown step \(name)")
        }
    }

    @MainActor private static func mouse(_ type: NSEvent.EventType, _ point: CGPoint, _ window: NSWindow) async {
        let location = NSPoint(x: point.x, y: window.frame.height - point.y)
        if let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { window.sendEvent(event) }
        try? await Task.sleep(for: .milliseconds(16))
    }

    /// An app may photograph its own windows without screen recording permission.
    private static func capture(to url: URL) {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
              let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { print("No window"); return }
        let create = unsafeBitCast(symbol, to: Capture.self)
        guard let image = create(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0)?.takeRetainedValue() else { print("Capture refused"); return }
        try? StillRenderer.writePNG(image, to: url)
    }
}
