import AppKit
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
        case "open": model.open(URL(fileURLWithPath: value))
        case "song": model.load(value == "canon" ? Composer.canonInD() : value == "prelude" ? Composer.preludeInC() : Composer.compose(seed: 7, mood: Mood(rawValue: value)))
        case "words": model.edit { look in for i in look.words.indices { look.words[i].isOn = value.contains(look.words[i].kind.rawValue) } }
        case "patch":
            let parts = value.split(separator: "+").map(String.init)
            if parts.count == 2, let signal = Signal(rawValue: parts[0]) { model.edit { $0.patches.append(Patch(signal: signal, target: parts[1], amount: 0.35)) } }
        case "size":
            let parts = value.split(separator: "x").compactMap { Double($0) }
            if parts.count == 2 { NSApp.windows.first { $0.isVisible }?.setContentSize(NSSize(width: parts[0], height: parts[1])) }
        case "cost": print("GPU \(value): \(String(format: "%.2f", gpuCost * 1000)) ms")
        case "hit": // which view would take a click at x+y, measured from the top left
            let parts = value.split(separator: "+").compactMap { Double($0) }
            if parts.count == 2, let window = NSApp.windows.first(where: \.isVisible), let frame = window.contentView?.superview {
                let point = NSPoint(x: parts[0], y: frame.bounds.height - parts[1])
                print("hit \(value):", frame.hitTest(point).map { String(describing: type(of: $0)) } ?? "nothing")
            }
        case "surprise": model.surprise()
        default: print("Unknown step \(name)")
        }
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
