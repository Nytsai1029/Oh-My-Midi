import AppKit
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
}

/// Single-key commands. They stay out of the way while text is being typed.
private final class Keyboard {
    private let model: AppModel
    private var held: [UInt16: UInt8] = [:]
    /// Two rows laid out like a piano: letters are white keys, the row above holds the black ones.
    private static let piano: [String: UInt8] = [
        "a": 60, "w": 61, "s": 62, "e": 63, "d": 64, "f": 65, "t": 66, "g": 67, "y": 68, "h": 69, "u": 70, "j": 71, "k": 72, "o": 73, "l": 74, "p": 75, ";": 76,
    ]

    init(model: AppModel) { self.model = model }

    func handle(_ event: NSEvent) -> Bool {
        if event.type == .keyUp {
            guard let pitch = held.removeValue(forKey: event.keyCode) else { return false }
            model.liveKey(pitch, down: false)
            return true
        }
        // Save dialogs and the colour picker are panels with keys of their own.
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty, !(event.window is NSPanel),
              !(event.window?.firstResponder is NSText) else { return false }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if model.isLive, let pitch = Self.piano[key] {
            if !event.isARepeat {
                held[event.keyCode] = pitch
                model.liveKey(pitch, down: true)
            }
            return true
        }
        let isShifted = event.modifierFlags.contains(.shift)
        switch event.keyCode {
        case 49: model.togglePlay()
        case 123: model.nudge(isShifted ? -10 : -2)
        case 124: model.nudge(isShifted ? 10 : 2)
        case 48: model.set(model.mode == .roll ? .stage : .roll)
        case 53:
            if model.showsLibrary { model.showsLibrary = false } else if model.showsShaderEditor { model.showsShaderEditor = false } else if model.panel != nil { model.panel = nil } else { return false }
        default:
            switch key {
            case "[": model.step(-1)
            case "]": model.step(1)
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

private struct MenuCommands: Commands {
    let model: AppModel
    private let language = Language.shared

    var body: some Commands {
        CommandGroup(after: .appSettings) {
            // Named in English as well, for anyone who has landed in a language they cannot read.
            Menu(language.code == "en" ? "Language" : "\(tr("Language")) (Language)") {
                Toggle(tr("Same as the Mac"), isOn: Binding(get: { language.choice == nil }, set: { _ in language.choose(nil) }))
                Divider()
                ForEach(Language.all, id: \.code) { item in
                    Toggle(item.name, isOn: Binding(get: { language.choice == item.code }, set: { _ in language.choose(item.code) }))
                }
            }
        }
        CommandGroup(replacing: .newItem) {
            Button(tr("Open…")) { model.openPanel() }.keyboardShortcut("o")
            Menu(tr("Compose")) { ForEach(Mood.allCases) { mood in Button(tr(mood.name)) { model.compose(mood) } } }
            Button(tr("Play Live")) { model.goLive() }.keyboardShortcut("l")
        }
        CommandGroup(replacing: .saveItem) {
            Button(tr("Save Look")) { model.saveLook() }.keyboardShortcut("s")
            Button(tr("Share Look…")) { model.shareLook() }
            Divider()
            Button(tr("Export…")) { model.panel = .export }.keyboardShortcut("e")
        }
        CommandGroup(replacing: .undoRedo) {
            Button(tr("Undo")) { model.undo() }.keyboardShortcut("z").disabled(!model.canUndo)
            Button(tr("Redo")) { model.redo() }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!model.canRedo)
        }
        CommandMenu(tr("Playback")) {
            Button(tr("Play or Pause")) { model.togglePlay() }.keyboardShortcut("p")
            Button(tr("From the Start")) { model.restart() }.keyboardShortcut("r")
            Button(tr("Loop Four Bars")) { model.toggleLoop() }.keyboardShortcut("l", modifiers: [.command, .shift])
        }
        CommandMenu(tr("Look")) {
            Button(tr("Piano Roll")) { model.set(.roll) }.keyboardShortcut("1")
            Button(tr("Stage")) { model.set(.stage) }.keyboardShortcut("2")
            Divider()
            Button(tr("Next")) { model.step(1) }.keyboardShortcut("]")
            Button(tr("Previous")) { model.step(-1) }.keyboardShortcut("[")
            Button(tr("Surprise Me")) { model.surprise() }.keyboardShortcut("d")
            Divider()
            Menu(tr("Camera")) { ForEach(AppModel.cameraPlaces.indices, id: \.self) { place in Button(tr(AppModel.cameraPlaces[place], in: "camera")) { model.setCamera(place) } } }
                .disabled(!model.look.scene.isReal)
            Button(tr("Adjust")) { model.panel = model.panel == .adjust ? nil : .adjust }.keyboardShortcut("i")
        }
    }
}
