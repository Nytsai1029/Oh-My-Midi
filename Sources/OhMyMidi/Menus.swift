import OMMCore
import OMMRender
import SwiftUI

// The menu bar, and the menu that opens on the picture. Both are made of the same submenus.

struct MenuCommands: Commands {
    let model: AppModel
    private let language = Language.shared

    var body: some Commands {
        CommandGroup(after: .appSettings) {
            // Named in English as well, for anyone who has landed in a language they cannot read.
            Menu(language.code == "en" ? "Language" : "\(tr("Language")) (Language)", systemImage: "globe") {
                Toggle(tr("Same as the Mac"), isOn: Binding(get: { language.choice == nil }, set: { _ in language.choose(nil) }))
                Divider()
                ForEach(Language.all, id: \.code) { item in
                    Toggle(item.name, isOn: Binding(get: { language.choice == item.code }, set: { _ in language.choose(item.code) }))
                }
            }
        }
        CommandGroup(replacing: .newItem) {
            Button(tr("Open…"), systemImage: "folder") { model.openPanel() }.keyboardShortcut("o")
            Menu(tr("Open Recent"), systemImage: "clock") {
                ForEach(model.recents, id: \.self) { url in Button(url.deletingPathExtension().lastPathComponent) { model.open(url) } }
                if !model.recents.isEmpty { Divider() }
                Button(tr("Clear Menu")) { model.clearRecents() }.disabled(model.recents.isEmpty)
            }
            Button(tr("Play Live"), systemImage: "pianokeys") { model.goLive() }.keyboardShortcut("l")
        }
        CommandGroup(replacing: .saveItem) {
            Button(tr("Export Movie…"), systemImage: "square.and.arrow.up") { model.panel = .export }.keyboardShortcut("e")
            Button(tr("Save Frame…"), systemImage: "photo") { model.saveFrame() }.keyboardShortcut("e", modifiers: [.command, .shift])
        }
        // There is no help book to open.
        CommandGroup(replacing: .help) {}
        CommandGroup(replacing: .undoRedo) {
            Button(tr("Undo"), systemImage: "arrow.uturn.backward") { model.undo() }.keyboardShortcut("z").disabled(!model.canUndo)
            Button(tr("Redo"), systemImage: "arrow.uturn.forward") { model.redo() }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!model.canRedo)
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button(tr("Copy Look"), systemImage: "paintbrush") { model.copyLook() }.keyboardShortcut("c", modifiers: [.command, .option])
            Button(tr("Paste Look"), systemImage: "paintbrush.fill") { model.pasteLook() }.keyboardShortcut("v", modifiers: [.command, .option])
        }
        CommandGroup(before: .toolbar) {
            Button(tr("Library"), systemImage: "sidebar.left") { model.showsLibrary.toggle() }.keyboardShortcut("b")
            Button(model.panel == nil ? tr("Show Panel") : tr("Hide Panel"), systemImage: "sidebar.right") { model.panel = model.panel == nil ? .adjust : nil }.keyboardShortcut("i")
            Section(tr("Adjust")) {
                ForEach(Array(AdjustTab.allCases.enumerated()), id: \.element) { index, tab in
                    Button(tr(tab.rawValue), systemImage: tab.symbol) { model.show(tab) }.keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command, .option])
                }
            }
        }
        CommandMenu(tr("Playback")) {
            Button(tr(model.isPlaying ? "Pause" : "Play"), systemImage: model.isPlaying ? "pause.fill" : "play.fill") { model.togglePlay() }.keyboardShortcut("p")
            Button(tr("From the Start"), systemImage: "backward.end.fill") { model.restart() }.keyboardShortcut("r")
            Divider()
            Toggle(tr("Loop Four Bars"), systemImage: "repeat", isOn: Binding(get: { model.loop != nil }, set: { _ in model.toggleLoop() })).keyboardShortcut("l", modifiers: [.command, .shift]).disabled(model.isLive)
            SpeedMenu(model: model)
            Divider()
            SoundMenu(model: model)
        }
        CommandMenu(tr("Look")) {
            Picker(tr("Mode"), selection: Binding(get: { model.mode }, set: { model.set($0) })) {
                Text(tr("Piano Roll")).tag(Mode.roll).keyboardShortcut("1")
                Text(tr("Stage")).tag(Mode.stage).keyboardShortcut("2")
            }
            .pickerStyle(.inline)
            Section {
                LooksMenu(model: model)
                Button(tr("Next Look"), systemImage: "chevron.right") { model.step(1) }.keyboardShortcut("]")
                Button(tr("Previous Look"), systemImage: "chevron.left") { model.step(-1) }.keyboardShortcut("[")
                Button(tr("Surprise Me"), systemImage: "dice") { model.surprise() }.keyboardShortcut("d")
            }
            Section(tr("Adjust")) {
                ColourMenu(model: model)
                Button(tr("Background Picture…"), systemImage: "photo") { model.chooseBackdrop() }.disabled(model.look.scene == .lab)
                if model.look.scene.isReal { CameraMenu(model: model) }
            }
            Section {
                Button(tr("Save Look"), systemImage: "square.and.arrow.down") { model.saveLook() }.keyboardShortcut("s")
                Button(tr("Share Look…"), systemImage: "square.and.arrow.up.on.square") { model.shareLook() }
            }
        }
    }
}

/// Opens on the picture with a right click.
struct PictureMenu: View {
    let model: AppModel

    var body: some View {
        if !model.isLive { Button(tr(model.isPlaying ? "Pause" : "Play"), systemImage: model.isPlaying ? "pause.fill" : "play.fill") { model.togglePlay() } }
        Divider()
        LooksMenu(model: model)
        Button(tr("Surprise Me"), systemImage: "dice") { model.surprise() }
        Divider()
        ColourMenu(model: model)
        if model.look.scene.isReal { CameraMenu(model: model) }
        Divider()
        Button(tr("Save Frame…"), systemImage: "photo") { model.saveFrame() }
        Divider()
        Button(model.panel == .adjust ? tr("Hide Panel") : tr("Show Panel"), systemImage: "sidebar.right") { model.panel = model.panel == .adjust ? nil : .adjust }
        Button(tr(model.isPresenting ? "Leave Full Screen" : "Full Screen"), systemImage: "arrow.up.left.and.arrow.down.right") { NSApp.mainWindow?.toggleFullScreen(nil) }
    }
}

private struct LooksMenu: View {
    let model: AppModel
    var body: some View {
        Menu(tr("Looks"), systemImage: "photo.on.rectangle") {
            Picker(tr("Looks"), selection: Binding(get: { model.look.id }, set: { id in if let look = model.looks.first(where: { $0.id == id }) { model.pick(look) } })) {
                ForEach(model.looks) { Text(trName($0.name, in: "look")).tag($0.id) }
            }
            .pickerStyle(.inline).labelsHidden()
        }
    }
}

private struct ColourMenu: View {
    let model: AppModel
    var body: some View {
        Menu(tr("Colours"), systemImage: "paintpalette") {
            Picker(tr("Palette"), selection: Binding(get: { model.look.palette.name }, set: { name in model.edit { $0.palette = LookLibrary.palette(name) } })) {
                ForEach(LookLibrary.palettes) { Text(trName($0.name, in: "look")).tag($0.name) }
            }
            .pickerStyle(.inline)
            Picker(tr("Colour follows"), selection: Binding(get: { model.look.mapping }, set: { mapping in model.edit { $0.mapping = mapping } })) {
                ForEach(ColorMapping.allCases) { Text(tr($0.name)).tag($0) }
            }
            .pickerStyle(.inline)
        }
    }
}

private struct CameraMenu: View {
    let model: AppModel
    var body: some View {
        Menu(tr("Camera"), systemImage: "camera") {
            Picker(tr("Camera"), selection: Binding(get: { model.cameraPlace ?? -1 }, set: { model.setCamera($0) })) {
                ForEach(AppModel.cameraPlaces.indices, id: \.self) { Text(tr(AppModel.cameraPlaces[$0], in: "camera")).tag($0) }
            }
            .pickerStyle(.inline).labelsHidden()
            Divider()
            Toggle(tr("Lid"), isOn: Binding(get: { model.look.hasLid }, set: { model.setLid($0) }))
        }
    }
}

struct SpeedMenu: View {
    let model: AppModel
    static let speeds = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2]
    static func label(_ speed: Double) -> String { speed.formatted(.number.precision(.fractionLength(0...2))) + "×" }
    var body: some View { Menu(tr("Speed"), systemImage: "gauge.with.dots.needle.50percent") { SpeedPicker(model: model) } }
}

struct SpeedPicker: View {
    @Bindable var model: AppModel
    var body: some View {
        Picker(tr("Speed"), selection: $model.speed) { ForEach(SpeedMenu.speeds, id: \.self) { Text(SpeedMenu.label($0)).tag($0) } }.pickerStyle(.inline).labelsHidden()
    }
}

private struct SoundMenu: View {
    let model: AppModel
    var body: some View {
        Menu(tr("Sound"), systemImage: "speaker.wave.2") {
            Picker(tr("Sound"), selection: Binding(get: { model.bank }, set: { model.choose($0) })) { ForEach(model.banks) { Text($0.name).tag($0) } }.pickerStyle(.inline).labelsHidden()
            Divider()
            Button(tr("Add SoundFonts…")) { model.addSoundsPanel() }
        }
        .disabled(model.recordingName != nil)
    }
}
