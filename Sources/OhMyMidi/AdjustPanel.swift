import OMMCore
import OMMRender
import SwiftUI

struct AdjustPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                ForEach(AdjustTab.allCases, id: \.self) { tab in
                    Button(tr(tab.rawValue)) { model.tab = tab }.buttonStyle(.word(isOn: model.tab == tab))
                        .accessibilityAddTraits(model.tab == tab ? .isSelected : [])
                }
            }
            .padding(.horizontal, 14)
            .frame(height: Metric.topBar)
            switch model.tab {
            case .look: LookTab()
            case .shape: ShapeTab()
            case .words: WordsTab()
            case .tracks: TracksTab()
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// Shared scrolling body: same insets on every tab.
private struct TabBody<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
        }
        .scrollIndicators(.never)
    }
}

// MARK: Look

private struct LookTab: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    private let columns = [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)]

    var body: some View {
        VStack(spacing: 0) {
            TabBody {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(model.looks) { look in LookCell(look: look) }
                }
                .padding(.horizontal, 8)
                .padding(.top, 4)

                GroupLabel(tr("Palette"))
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(LookLibrary.palettes) { palette in PaletteCell(palette: palette) }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
                well(tr("Ground"), \.ground)
                well(tr("Ink"), \.ink)
                well(tr("Accent"), \.accent)

                ChoiceRow(name: tr("Colour follows"), options: ColorMapping.allCases.map { tr($0.name) }, selection: Binding(
                    get: { ColorMapping.allCases.firstIndex(of: model.look.mapping) ?? 0 },
                    set: { index in model.edit { $0.mapping = ColorMapping.allCases[index] } }
                ))
                .padding(.top, 16)
            }
            HStack(spacing: 0) {
                Button(tr("Surprise me")) { model.surprise() }.buttonStyle(.word)
                Button(tr("Save")) { model.saveLook() }.buttonStyle(.word)
                Button(tr("Share")) { model.shareLook() }.buttonStyle(.word)
            }
            .padding(.horizontal, 14)
            .frame(height: 56, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func well(_ name: String, _ path: WritableKeyPath<Palette, String>) -> some View {
        ColorPicker(selection: Binding(
            get: { Color(hex: model.look.palette[keyPath: path]) },
            set: { color in
                model.edit { look in
                    look.palette[keyPath: path] = color.hex
                    if path == \.ground { look.palette.ground2 = color.hex }
                    if path == \.accent, !look.palette.colors.isEmpty { look.palette.colors[0] = color.hex }
                    look.palette.name = "Own"
                }
            }
        ), supportsOpacity: false) { Text(name).font(.body13).foregroundStyle(theme.ink).frame(maxWidth: .infinity, alignment: .leading) }
            .padding(.horizontal, 8)
            .frame(height: 32)
    }
}

private struct LookCell: View {
    let look: Look
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var hovers = false
    private var isCurrent: Bool { model.look.id == look.id }

    var body: some View {
        Button { model.apply(look) } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    Color(hex: look.palette.ground)
                    if let image = model.thumbnails.images[Thumbnails.key(look)] {
                        Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fill).transition(.opacity)
                    }
                }
                .aspectRatio(1.6, contentMode: .fit)
                .clipShape(.rect(cornerRadius: Metric.corner))
                .scaleEffect(hovers ? 1.03 : 1)
                HStack(spacing: 6) {
                    if isCurrent { Circle().fill(theme.accent).frame(width: 6, height: 6).transition(.scale) }
                    Text(trName(look.name, in: "look")).font(.small).fontWeight(isCurrent ? .semibold : .regular).foregroundStyle(isCurrent ? theme.ink : theme.quiet).lineLimit(1)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovers = $0 }
        .animation(.settle, value: hovers)
        .animation(.settle, value: isCurrent)
        .onAppear { model.thumbnails.request(look, song: model.song) }
        .onChange(of: model.song.id) { model.thumbnails.request(look, song: model.song) }
        .contextMenu {
            if model.savedLooks.contains(where: { $0.id == look.id }) { Button(tr("Delete"), role: .destructive) { model.deleteLook(look) } }
        }
        .accessibilityLabel(trName(look.name, in: "look"))
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

private struct PaletteCell: View {
    let palette: Palette
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        Button { model.edit { $0.palette = palette } } label: {
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: Metric.corner).fill(Color(hex: palette.ground))
                    .strokeBorder(theme.ink.opacity(0.10), lineWidth: 1)
                HStack(alignment: .bottom, spacing: 4) {
                    RoundedRectangle(cornerRadius: 1).fill(Color(hex: palette.ink)).frame(width: 4, height: 18)
                    RoundedRectangle(cornerRadius: 1).fill(Color(hex: palette.ink).opacity(0.35)).frame(width: 4, height: 10)
                    Spacer()
                    Circle().fill(Color(hex: palette.accent)).frame(width: 10, height: 10)
                }
                .padding(8)
            }
            .frame(height: 40)
        }
        .buttonStyle(.plain)
        .help(trName(palette.name, in: "look"))
        .accessibilityLabel(trName(palette.name, in: "look"))
        .accessibilityAddTraits(model.look.palette.name == palette.name ? .isSelected : [])
    }
}

// MARK: Shape, with signals that can be dragged onto any value

private struct RowFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) { value.merge(nextValue()) { _, new in new } }
}

private struct Cable: Equatable { var signal: Signal; var from: CGPoint; var to: CGPoint }

private struct ShapeTab: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var frames: [String: CGRect] = [:]
    @State private var cable: Cable?

    private var target: String? {
        guard let cable else { return nil }
        return frames.first { $0.value.contains(cable.to) }?.key
    }

    var body: some View {
        VStack(spacing: 0) {
            TabBody {
                let scenes = model.mode == .stage ? SceneKind.stage : SceneKind.rolls
                ChoiceRow(name: tr("Scene"), options: scenes.map { tr($0.name, in: "scene") }, selection: Binding(
                    get: { scenes.firstIndex(of: model.look.scene) ?? 0 },
                    set: { index in model.edit { $0.scene = scenes[index] } }
                ))
                .padding(.bottom, 16)
                if model.look.scene == .lab {
                    Button(tr("Edit the shader")) { model.showsShaderEditor.toggle() }.buttonStyle(.word(isOn: model.showsShaderEditor)).padding(.top, 8)
                }
                if model.look.scene.isReal { CameraRows() }
                rows(Schema.scene(model.look.scene).filter { model.look.camera == nil || !["zoom", "position"].contains($0.key) })
                row(Schema.dot)
                if model.look.scene != .zenith { GroupLabel(tr(model.look.scene.isLit ? "Light" : "Surface")) }
                rows(model.look.scene == .zenith ? [] : model.look.scene.isReal ? Array(Schema.light[0...1]) : model.look.scene.isLit ? Schema.light : Schema.light.filter { ["glow", "ambient", "relief"].contains($0.key) && ($0.key != "glow" || model.look.scene == .nave) })
                GroupLabel(tr("Film"))
                rows(Schema.lens)
            }
            .onPreferenceChange(RowFrames.self) { value in MainActor.assumeIsolated { frames = value } }
            SignalDock(cable: $cable) { signal in
                if let target { withAnimation(.settle) { connect(signal, to: target) } }
            }
        }
        .coordinateSpace(.named("shape"))
        .overlay { if let cable { CableView(cable: cable, isOver: target != nil) } }
    }

    private func connect(_ signal: Signal, to key: String) {
        model.edit { look in
            look.patches.removeAll { $0.signal == signal && $0.target == key }
            look.patches.append(Patch(signal: signal, target: key, amount: 0.35))
        }
    }

    private func name(_ spec: ParameterSpec) -> String { tr(spec.name, in: model.look.scene.rawValue) }
    private func rows(_ specs: [ParameterSpec]) -> some View { ForEach(specs) { row($0) } }

    @ViewBuilder private func row(_ spec: ParameterSpec) -> some View {
        if spec.isChoice {
            ChoiceRow(name: name(spec), options: spec.options.map { tr($0, in: model.look.scene.rawValue) }, selection: Binding(
                get: { Int(model.look.value(spec) + 0.5) },
                set: { index in model.edit { $0.set(spec, Float(index)) } }
            ))
        } else {
            let patches = model.look.patches(for: spec)
            let key = model.look.storageKey(spec)
            VStack(spacing: 0) {
                ValueRow(name: name(spec), range: spec.range, standard: spec.standard,
                         value: Binding(get: { model.look.value(spec) }, set: { value in model.edit { $0.set(spec, value) } }),
                         live: patches.isEmpty ? nil : { [look = model.look] in look.resolved(spec, $0) },
                         isTarget: target == key)
                .background { GeometryReader { Color.clear.preference(key: RowFrames.self, value: [key: $0.frame(in: .named("shape"))]) } }
                ForEach(patches) { PatchRow(patch: $0) }
            }
        }
    }
}

private struct CameraRows: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ChoiceRow(name: tr("Camera"), options: AppModel.cameraPlaces.map { tr($0, in: "camera") }, selection: Binding(get: { model.cameraPlace ?? -1 }, set: { model.setCamera($0) }))
            .help(tr("Drag the picture to turn it, scroll to move closer, hold Option to slide"))
            .overlay(alignment: .topTrailing) {
                if let share = model.developing {
                    ZStack(alignment: .leading) {
                        Capsule().fill(theme.faint)
                        Capsule().fill(theme.accent).frame(width: 56 * share)
                    }
                    .frame(width: 56, height: 2)
                    .padding(.trailing, 8)
                    .padding(.top, 12)
                    .transition(.opacity)
                    .accessibilityLabel(tr("Sharpening the picture"))
                    .accessibilityValue("\(Int(share * 100))%")
                }
            }
            if let camera = model.look.camera {
                row(tr("Turn"), camera, \.turn, PianoCamera.turns, "°")
                row(tr("Tilt"), camera, \.tilt, PianoCamera.tilts, "°")
                row(tr("Distance"), camera, \.distance, PianoCamera.distances, " m")
            }
        }
        .animation(.settle, value: model.developing)
        .animation(.settle, value: model.look.camera == nil)
        .padding(.bottom, 16)
    }

    private func row(_ name: String, _ camera: PianoCamera, _ path: WritableKeyPath<PianoCamera, Float>, _ range: ClosedRange<Float>, _ unit: String) -> some View {
        ValueRow(name: name, range: range, standard: PianoCamera.places[0].camera[keyPath: path],
                 value: Binding(get: { camera[keyPath: path] }, set: { value in model.edit { $0.camera?[keyPath: path] = value } }),
                 format: { unit == "°" ? "\(Int($0.rounded()))°" : String(format: "%.1f m", $0) })
    }
}

private struct PatchRow: View {
    let patch: Patch
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var startAmount: Float?

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(theme.accent).frame(width: 6, height: 6)
            Text(tr(patch.signal.name, in: "signal"))
            Spacer()
            Text("\(patch.amount >= 0 ? "+" : "−")\(Int(abs(patch.amount) * 100))%").monospacedDigit()
                .frame(width: 48, height: 24, alignment: .trailing)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 1).onChanged { drag in
                    let start = startAmount ?? patch.amount
                    startAmount = start
                    change { $0.amount = min(1, max(-1, start + Float(drag.translation.width) / 150)) }
                }.onEnded { _ in startAmount = nil })
                .pointerStyle(.frameResize(position: .trailing))
                .help(tr("Drag to change"))
            Button { withAnimation(.settle) { model.edit { $0.patches.removeAll { $0.id == patch.id } } } } label: {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).frame(width: 24, height: 24).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tr("Disconnect %@", tr(patch.signal.name, in: "signal")))
        }
        .font(.small)
        .foregroundStyle(theme.quiet)
        .padding(.leading, 8)
        .frame(height: 24)
    }

    private func change(_ body: (inout Patch) -> Void) {
        model.edit { look in if let index = look.patches.firstIndex(where: { $0.id == patch.id }) { body(&look.patches[index]) } }
    }
}

private struct SignalDock: View {
    @Binding var cable: Cable?
    let drop: (Signal) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tr("Drag a signal onto a value")).font(.small).foregroundStyle(theme.quiet).padding(.horizontal, 8)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 5), spacing: 0) {
                ForEach(Signal.allCases) { signal in
                    SignalChip(signal: signal)
                        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("shape")).onChanged { drag in
                            cable = Cable(signal: signal, from: drag.startLocation, to: drag.location)
                        }.onEnded { _ in
                            drop(signal)
                            cable = nil
                        })
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
        .background(theme.wash)
    }
}

private struct SignalChip: View {
    let signal: Signal
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var hovers = false

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .bottom) {
                Capsule().fill(theme.faint).frame(width: 2, height: 22)
                Circle().fill(theme.ink).frame(width: 6, height: 6).offset(y: -CGFloat(model.clock.signals[signal]) * 16)
            }
            .frame(height: 22)
            Text(tr(signal.name, in: "signal")).font(.system(size: 10)).foregroundStyle(theme.quiet).fixedSize()
        }
        .frame(maxWidth: .infinity)
        .frame(height: 48)
        .background(theme.ink.opacity(hovers ? 0.07 : 0), in: .rect(cornerRadius: Metric.corner))
        .contentShape(.rect)
        .onHover { hovers = $0 }
        .pointerStyle(.grabIdle)
        .accessibilityElement()
        .accessibilityLabel(tr(signal.name, in: "signal"))
    }
}

private struct CableView: View {
    let cable: Cable
    let isOver: Bool
    @Environment(\.theme) private var theme
    var body: some View {
        Canvas { context, _ in
            var path = Path()
            path.move(to: cable.from)
            // The slack hangs, as a cable would.
            let sag = max(24, hypot(cable.to.x - cable.from.x, cable.to.y - cable.from.y) * 0.18)
            path.addCurve(to: cable.to, control1: CGPoint(x: cable.from.x, y: cable.from.y + sag), control2: CGPoint(x: cable.to.x, y: cable.to.y + sag * 1.6))
            context.stroke(path, with: .color(theme.ink), lineWidth: 1.5)
            let r: CGFloat = isOver ? 8 : 5
            context.fill(Path(ellipseIn: CGRect(x: cable.to.x - r, y: cable.to.y - r, width: r * 2, height: r * 2)), with: .color(theme.accent))
        }
        .allowsHitTesting(false)
    }
}

// MARK: Words

private struct WordsTab: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        TabBody {
            ForEach(model.look.words) { item in
                SwitchRow(name: Self.name(item.kind), isOn: binding(item.kind, \.isOn))
                if item.isOn {
                    VStack(alignment: .leading, spacing: 0) {
                        if [.title, .composer, .custom].contains(item.kind) {
                            TextField(item.kind == .title ? model.displayTitle : item.kind == .composer ? model.song.shownComposer : tr("Your words"), text: binding(item.kind, \.text))
                                .textFieldStyle(.plain)
                                .font(.body13)
                                .foregroundStyle(theme.ink)
                                .padding(.horizontal, 8)
                                .frame(height: 32)
                                .background(theme.wash, in: .rect(cornerRadius: Metric.corner))
                                .padding(.vertical, 4)
                        }
                        ValueRow(name: tr("Size"), range: 0.01...0.25, standard: 0.05, value: binding(item.kind, \.size)) { "\(Int($0 * 1000))" }
                        ValueRow(name: tr("Weight"), range: 0...1, standard: 0.5, value: binding(item.kind, \.weight))
                        ChoiceRow(name: tr("Face"), options: WordItem.Face.allCases.map { tr($0.rawValue.capitalized) }, selection: Binding(
                            get: { WordItem.Face.allCases.firstIndex(of: item.face) ?? 0 },
                            set: { index in change(item.kind) { $0.face = WordItem.Face.allCases[index] } }
                        ))
                        if [.title, .composer].contains(item.kind) { SwitchRow(name: tr("Only at the start"), isOn: binding(item.kind, \.introOnly)) }
                    }
                    .padding(.bottom, 24)
                }
            }
            Text(tr("Drag words in the picture to place them.")).font(.small).foregroundStyle(theme.quiet).padding(8).padding(.top, 8)
        }
    }

    private static func name(_ kind: WordItem.Kind) -> String {
        switch kind {
        case .title: tr("Title")
        case .composer: tr("Composer")
        case .chord: tr("Chords")
        case .lyric: tr("Lyrics")
        case .bar: tr("Bar number")
        case .counter: tr("Note counter")
        case .custom: tr("Your own")
        }
    }

    private func change(_ kind: WordItem.Kind, _ body: (inout WordItem) -> Void) {
        model.edit { look in if let index = look.words.firstIndex(where: { $0.kind == kind }) { body(&look.words[index]) } }
    }

    private func binding<Value>(_ kind: WordItem.Kind, _ path: WritableKeyPath<WordItem, Value>) -> Binding<Value> {
        Binding(get: { model.look.words.first { $0.kind == kind }![keyPath: path] }, set: { value in change(kind) { $0[keyPath: path] = value } })
    }
}

// MARK: Tracks

private struct TracksTab: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        TabBody {
            if model.isLive {
                Text(tr("Live notes arrive on one track.")).font(.body13).foregroundStyle(theme.quiet).padding(8)
            } else {
                HStack {
                    Text(tr("Melody")).font(.body13).foregroundStyle(theme.ink)
                    Spacer()
                    Menu(model.song.tracks.first { $0.id == model.leadTrack }.map { trName($0.name, in: "instrument") } ?? tr("Found automatically")) {
                        Button(tr("Found automatically")) { model.follow(nil) }
                        Divider()
                        ForEach(model.song.tracks.filter { !$0.isDrums }) { track in Button(trName(track.name, in: "instrument")) { model.follow(track.id) } }
                    }
                    .menuStyle(.button).buttonStyle(.word).fixedSize()
                }
                .padding(.leading, 8)
                .frame(height: 32)
                ChoiceRow(name: tr("Colour follows"), options: [tr("Melody"), tr("Track")], selection: Binding(
                    get: { [.lead, .track].firstIndex(of: model.look.mapping) ?? -1 },
                    set: { index in model.edit { $0.mapping = index == 0 ? .lead : .track } }
                ))
                .padding(.bottom, 16)
                ForEach(model.song.tracks) { TrackRow(track: $0) }
            }
        }
    }
}

private struct TrackRow: View {
    let track: Track
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var hovers = false
    private var isHidden: Bool { model.hiddenTracks.contains(track.id) }
    private var sound: String? {
        if model.player.usesFont(track) { return model.bank.name }
        let name = GeneralMIDI.name(track.program)
        return track.isDrums || name == track.name ? nil : tr(name, in: "instrument")
    }

    var body: some View {
        HStack(spacing: 0) {
            ColorPicker(tr("Colour of %@", trName(track.name, in: "instrument")), selection: Binding(
                get: { Color(hex: model.trackColor(track.id)) }, set: { model.setTrackColor(track.id, $0.hex) }
            ), supportsOpacity: false)
                .labelsHidden()
                .padding(.trailing, 8)
                .opacity(isHidden || model.look.mapping != .track ? 0.45 : 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(trName(track.name, in: "instrument")).font(.body13).foregroundStyle(theme.ink).lineLimit(1)
                if let sound {
                    Text(sound).font(.small).foregroundStyle(theme.quiet).lineLimit(1)
                }
            }
            .opacity(isHidden ? 0.45 : 1)
            Spacer(minLength: 8)
            Button(tr("Solo")) { model.solo(track.id) }.buttonStyle(.word(isOn: false)).opacity(hovers ? 1 : 0)
            Button { model.toggleTrack(track.id) } label: { Image(systemName: isHidden ? "eye.slash" : "eye").font(.system(size: 12)).frame(width: 16) }
                .buttonStyle(.word(isOn: !isHidden))
                .accessibilityLabel(tr(isHidden ? "Show %@" : "Hide %@", trName(track.name, in: "instrument")))
        }
        .padding(.leading, 8)
        .frame(height: 44)
        .background(theme.ink.opacity(hovers ? 0.045 : 0), in: .rect(cornerRadius: Metric.corner))
        .contentShape(.rect)
        .onHover { hovers = $0 }
    }
}

// MARK: Shader editor

struct ShaderEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var text = ""
    @State private var pending: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextEditor(text: $text)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(theme.ink)
                .scrollContentBackground(.hidden)
                .autocorrectionDisabled()
            if let error = model.labError {
                Text(error).font(.system(size: 11, design: .monospaced)).foregroundStyle(theme.ground).textSelection(.enabled)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(theme.ink)
            }
            HStack(spacing: 0) {
                Button(tr("Done")) { model.showsShaderEditor = false }.buttonStyle(.word)
                Button(tr("Start over")) { text = LabSource.standard }.buttonStyle(.word(isOn: false))
            }
            .padding(8)
        }
        .padding(.top, Metric.topBar + 8)
        .padding(.horizontal, 16)
        .frame(width: 560)
        .frame(maxHeight: .infinity)
        .background(theme.ground)
        .onAppear { text = model.look.shader.isEmpty ? LabSource.standard : model.look.shader }
        .onChange(of: text) {
            pending?.cancel()
            pending = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                if !Task.isCancelled { model.edit { $0.shader = text == LabSource.standard ? "" : text } }
            }
        }
    }
}
