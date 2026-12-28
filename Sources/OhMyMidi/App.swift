import AppKit
import Carbon
import OMMCore
import OMMRender
import SwiftUI

struct OhMyMidiApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Oh My Midi", id: "main") {
            ShellHost(model: delegate.model)
                .ignoresSafeArea()
                .frame(minWidth: 940, minHeight: 620)
                .preferredColorScheme(delegate.model.look.palette.isLight ? .light : .dark)
                .onOpenURL { delegate.model.open($0) }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1360, height: 860)
        .commands { MenuCommands(model: delegate.model) }
    }
}

/// Hosts the interface without a title-bar safe area. With one, every scroll view grows up under the title bar
/// and swallows clicks meant for the controls there.
private struct ShellHost: NSViewRepresentable {
    let model: AppModel
    func makeNSView(context: Context) -> NSHostingView<Shell> {
        let view = NSHostingView(rootView: Shell(model: model))
        view.safeAreaRegions = []
        view.sizingOptions = []
        return view
    }
    func updateNSView(_ view: NSHostingView<Shell>, context: Context) {}
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private var keys: Any?
    private var observers: [Any] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(Inspector.isRequested ? .accessory : .regular)
        if !Inspector.isRequested { NSApp.activate() }
        DispatchQueue.global(qos: .userInitiated).async { RenderContext.shared.warmUp() }
        let keyboard = Keyboard(model: model)
        keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { keyboard.handle($0) ? nil : $0 }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: nil, queue: .main) { [model] note in
                (note.object as? NSWindow)?.toolbar?.isVisible = false
                model.isPresenting = true
            },
            center.addObserver(forName: NSWindow.willExitFullScreenNotification, object: nil, queue: .main) { [model] note in
                (note.object as? NSWindow)?.toolbar?.isVisible = true
                model.isPresenting = false
            },
        ]
        Inspector.startIfAsked(model)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) { model.leaveLive() }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.exporter.progress != nil else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = tr("The movie is not finished. Quitting now discards it.")
        alert.addButton(withTitle: tr("Keep exporting"))
        alert.addButton(withTitle: tr("Quit anyway"))
        if alert.runModal() == .alertSecondButtonReturn {
            model.exporter.abandon()
            return .terminateNow
        }
        // Closing the window is what may have brought us here.
        sender.windows.first { $0.styleMask.contains(.titled) && !($0 is NSPanel) }?.makeKeyAndOrderFront(nil)
        return .terminateCancel
    }
}

/// Single-key commands. They stay out of the way while text is being typed.
final class Keyboard {
    private let model: AppModel
    private var held: [UInt16: UInt8] = [:]
    private var observer: Any?
    /// Two rows laid out like a piano, white keys below and black ones above. They go by place, because the letters there differ from country to country.
    private static let piano: [UInt16: UInt8] = [
        0: 60, 13: 61, 1: 62, 14: 63, 2: 64, 3: 65, 17: 66, 5: 67, 16: 68, 4: 69, 32: 70, 38: 71, 40: 72, 31: 73, 37: 74, 35: 75, 41: 76,
    ]

    init(model: AppModel) {
        self.model = model
        // Another app gets to see the keys come up.
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            for pitch in held.values { model.liveKey(pitch, down: false) }
            held = [:]
        }
    }

    /// What stands on the first and the last white key of the piano.
    static var ends: (first: String, last: String) { (letter(0).uppercased(), letter(41).uppercased()) }

    /// What a key types without any other held down. `latin` asks the layout that stands in when the chosen one has no Latin letters.
    private static func letter(_ code: UInt16, latin: Bool = false) -> String {
        guard let source = (latin ? TISCopyCurrentASCIICapableKeyboardLayoutInputSource() : TISCopyCurrentKeyboardLayoutInputSource())?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "" }
        let layout = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        var dead: UInt32 = 0, count = 0, text = [UniChar](repeating: 0, count: 4)
        layout.withUnsafeBytes { bytes in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return }
            _ = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, text.count, &count, &text)
        }
        return String(utf16CodeUnits: text, count: count)
    }

    func handle(_ event: NSEvent) -> Bool {
        if event.type == .keyUp {
            guard let pitch = held.removeValue(forKey: event.keyCode) else { return false }
            model.liveKey(pitch, down: false)
            return true
        }
        // Save dialogs and the colour picker are panels with keys of their own.
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty, !(event.window is NSPanel),
              !(event.window?.firstResponder is NSText) else { return false }
        if model.isLive, let pitch = Self.piano[event.keyCode] {
            if !event.isARepeat {
                held[event.keyCode] = pitch
                model.liveKey(pitch, down: true)
            }
            return true
        }
        let isShifted = event.modifierFlags.contains(.shift)
        // Whoever moves through the controls by keyboard needs these two for that.
        if NSApp.isFullKeyboardAccessEnabled, [48, 49].contains(event.keyCode) { return false }
        switch event.keyCode {
        case 49: model.togglePlay()
        case 123: model.nudge(isShifted ? -10 : -2)
        case 124: model.nudge(isShifted ? 10 : 2)
        case 48: model.set(model.mode == .roll ? .stage : .roll)
        case 53:
            if model.showsLibrary { model.showsLibrary = false } else if model.showsShaderEditor { model.showsShaderEditor = false } else if model.panel != nil { model.panel = nil } else { return false }
        case 33: model.step(-1)
        case 30: model.step(1)
        default:
            let typed = event.charactersIgnoringModifiers?.lowercased() ?? ""
            switch typed.allSatisfy(\.isASCII) ? typed : Self.letter(event.keyCode, latin: true) {
            case "l": model.toggleLoop()
            case "r": model.restart()
            case "x": model.surprise()
            case "c" where model.look.scene.isReal: model.setCamera(((model.cameraPlace ?? 0) + 1) % AppModel.cameraPlaces.count)
            case "a": model.panel = model.panel == .adjust ? nil : .adjust
            default: return false
            }
        }
        return true
    }
}
