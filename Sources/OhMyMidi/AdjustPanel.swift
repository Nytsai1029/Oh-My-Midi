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
                    Button(tr(tab.rawValue)) { model.tab = tab }.buttonStyle(.tab(isOn: model.tab == tab))
                        .accessibilityAddTraits(model.tab == tab ? .isSelected : [])
                }
            }
            // Their words begin where the names of the parts do.
            .padding(.horizontal, 6)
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
    // Three to a row leave colours and background in sight.
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)

    var body: some View {
        VStack(spacing: 0) {
            TabBody {
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(model.looks) { look in LookCell(look: look) }
                }
                .padding(.top, 4)
                .padding(.bottom, 8)

                PanelSection(tr("Colours"), key: "colours") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: LookLibrary.palettes.count), spacing: 4) {
                        ForEach(LookLibrary.palettes) { palette in PaletteCell(palette: palette) }
                    }
                    .padding(.vertical, 6)
                    HStack(spacing: 8) {
                        well(tr("Ground"), \.ground)
                        well(tr("Upper"), \.ground2)
                        well(tr("Ink"), \.ink)
                        well(tr("Accent"), \.accent)
                    }
                    .padding(.bottom, 8)
                    MenuRow(name: tr("Colour follows"), options: ColorMapping.allCases.map { tr($0.name) }, selection: Binding(
                        get: { ColorMapping.allCases.firstIndex(of: model.look.mapping) ?? 0 },
                        set: { index in model.edit { $0.mapping = ColorMapping.allCases[index] } }
                    ))
                }
                // The shader lab paints its own.
                if model.look.scene != .lab { BackdropSection() }
            }
            HStack(spacing: 8) {
                Button(tr("Surprise me")) { model.surprise() }.buttonStyle(.bar)
                Button(tr("Save")) { model.saveLook() }.buttonStyle(.bar)
                Button(tr("Share")) { model.shareLook() }.buttonStyle(.bar)
            }
            .padding(.horizontal, 16)
            .frame(height: 60)
        }
    }

    private func well(_ name: String, _ path: WritableKeyPath<Palette, String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Swatch(name: name, hex: model.look.palette[keyPath: path]) { hex in
                model.edit { look in
                    // The upper ground follows the lower one until it is given a colour of its own.
                    if path == \.ground, look.palette.ground2 == look.palette.ground || look.palette.name != "Own" { look.palette.ground2 = hex }
                    look.palette[keyPath: path] = hex
                    if path == \.accent, !look.palette.colors.isEmpty { look.palette.colors[0] = hex }
                    look.palette.name = "Own"
                }
            }
            .frame(height: 32)
            WellLabel(text: name)
        }
        .frame(maxWidth: .infinity)
    }
}

/// A picture of one's own behind the music.
private struct BackdropSection: View {
    @Environment(AppModel.self) private var model
    @State private var thumbnail: CGImage?

    var body: some View {
        PanelSection(tr("Background"), key: "backdrop") {
            Group {
                if let backdrop = model.look.backdrop {
                    HStack(spacing: 4) {
                        ZStack { if let thumbnail { Image(decorative: thumbnail, scale: 2).resizable().aspectRatio(contentMode: .fill) } }
                            .frame(width: 48, height: Metric.row).clipShape(.rect(cornerRadius: 6))
                        Button(tr("Change…")) { model.chooseBackdrop() }.buttonStyle(.bar)
                        Button(tr("Remove")) { model.edit { $0.backdrop = nil } }.buttonStyle(.bar)
                    }
                    .task(id: backdrop.file) { thumbnail = Backdrops.shared.thumbnail(backdrop.file, longest: 160) }
                    let dimming = Backdrops.shared.dimming(backdrop.file, for: model.look)
                    // Double-clicking puts back the value that follows the look and the picture.
                    row(tr("Dimming"), backdrop.dimming ?? dimming, dimming) { $0.dimming = abs($1 - dimming) < 0.001 ? nil : $1 }
                    row(tr("Blur"), backdrop.blur, 0) { $0.blur = $1 }
                    Button(tr("Take its colours")) { model.takeBackdropColours() }.buttonStyle(.bar)
                } else {
                    Button(tr("Choose a picture…")) { model.chooseBackdrop() }.buttonStyle(.bar)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first else { return false }
                model.setBackdrop(url)
                return true
            }
        }
    }

    private func row(_ name: String, _ value: Float, _ standard: Float, set: @escaping (inout Backdrop, Float) -> Void) -> some View {
        ValueRow(name: name, range: 0...1, standard: standard, value: Binding(get: { value }, set: { new in model.edit { look in if look.backdrop != nil { set(&look.backdrop!, new) } } }),
                 readout: Readout(scale: 100, digits: 0))
    }
}

private struct WellLabel: View {
    let text: String
    @Environment(\.theme) private var theme
    var body: some View { Text(text).font(.small).foregroundStyle(theme.quiet).lineLimit(1).minimumScaleFactor(0.7) }
}

private struct LookCell: View {
    let look: Look
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var hovers = false
    @State private var isNaming = false
    @State private var isDeleting = false
    @State private var name = ""
    private var isCurrent: Bool { model.look.id == look.id }

    var body: some View {
        Button { model.pick(look) } label: {
            VStack(alignment: .leading, spacing: 4) {
                ZStack {
                    Color(hex: look.palette.ground)
                    if let image = model.thumbnails.images[Thumbnails.key(look)] {
                        Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fill).transition(.opacity)
                    }
                }
                .aspectRatio(1.6, contentMode: .fit)
                .clipShape(.rect(cornerRadius: Metric.corner))
                .overlay { if isCurrent { RoundedRectangle(cornerRadius: Metric.corner).strokeBorder(theme.ink.opacity(0.9), lineWidth: 2) } }
                .scaleEffect(hovers ? 1.03 : 1)
                Text(trName(look.name, in: "look")).font(.small).fontWeight(isCurrent ? .semibold : .regular).foregroundStyle(isCurrent ? theme.ink : theme.quiet).lineLimit(1).minimumScaleFactor(0.8)
                    .frame(height: 14)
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
            if model.savedLooks.contains(where: { $0.id == look.id }) {
                Button(tr("Rename…")) { name = trName(look.name, in: "look"); isNaming = true }
                Button(tr("Delete…"), role: .destructive) { isDeleting = true }
            }
        }
        .alert(tr("Delete “%@”?", trName(look.name, in: "look")), isPresented: $isDeleting) {
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Delete"), role: .destructive) { model.deleteLook(look) }
        }
        .alert(tr("Rename"), isPresented: $isNaming) {
            TextField(tr("Name"), text: $name)
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Rename")) { model.rename(look, to: name) }
        }
        .accessibilityLabel(trName(look.name, in: "look"))
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

private struct PaletteCell: View {
    let palette: Palette
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    private var isCurrent: Bool { model.look.palette.name == palette.name }

    var body: some View {
        Button { model.edit { $0.palette = palette } } label: {
            // Ground, ink and accent as three bands.
            VStack(spacing: 0) {
                Color(hex: palette.ground)
                Color(hex: palette.ink).frame(height: 5)
                Color(hex: palette.accent).frame(height: 5)
            }
            .frame(height: 28)
            .clipShape(.rect(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(theme.ink.opacity(isCurrent ? 0.9 : 0.14), lineWidth: isCurrent ? 2 : 1) }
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
    @State private var listHeight: CGFloat = 0

    private var target: String? {
        // Rows that are scrolled out of sight lie behind the tabs and the signals.
        guard let cable, 0..<listHeight ~= cable.to.y else { return nil }
        return frames.first { $0.value.contains(cable.to) }?.key
    }

    var body: some View {
        VStack(spacing: 0) {
            TabBody {
                let scenes = model.mode == .stage ? SceneKind.stage : SceneKind.rolls, scene = model.look.scene
                PanelSection(tr("Scene"), key: "scene") {
                    SceneGrid(scenes: scenes)
                    if scene == .lab {
                        Button(tr("Edit the shader")) { model.showsShaderEditor.toggle() }.buttonStyle(.bar)
                    }
                }
                if scene.isReal { CameraSection() }
                ForEach(Schema.sections(scene)) { section in
                    let specs = section.specs.filter { (model.look.camera == nil && !model.look.hasLid) || !["zoom", "position"].contains($0.key) }
                    part(tr(section.name, in: "scene"), key: section.name == scene.name ? "own" : section.name.lowercased(), specs)
                }
                part(tr("Film"), key: "film", Schema.lens)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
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

    private func part(_ title: String, key: String, _ specs: [ParameterSpec]) -> some View {
        let isChanged = specs.contains { abs(model.look.value($0) - $0.standard) > 0.001 }
        return PanelSection(title, key: key, reset: isChanged ? { model.edit { look in for spec in specs { look.set(spec, spec.standard) } } } : nil) {
            ForEach(specs) { row($0) }
        }
    }

    @ViewBuilder private func row(_ spec: ParameterSpec) -> some View {
        if spec.isChoice {
            ChoiceRow(name: name(spec), options: spec.options.map { tr($0, in: model.look.scene.rawValue) }, selection: Binding(
                get: { Int(model.look.value(spec) + 0.5) },
                set: { index in model.edit { $0.set(spec, Float(index)) } }
            ))
        } else {
            let patches = model.look.patches(for: spec)
            let key = model.look.storageKey(spec)
            VStack(spacing: 2) {
                ValueRow(name: name(spec), range: spec.range, standard: spec.standard,
                         value: Binding(get: { model.look.value(spec) }, set: { value in model.edit { $0.set(spec, value) } }), readout: Readout(spec.unit),
                         live: patches.isEmpty ? nil : { [look = model.look] in look.resolved(spec, $0) },
                         isTarget: target == key)
                .background { GeometryReader { Color.clear.preference(key: RowFrames.self, value: [key: $0.frame(in: .named("shape"))]) } }
                ForEach(patches) { PatchRow(patch: $0).belongsAbove() }
            }
        }
    }
}

/// The scenes as a grid of names, two to a line.
private struct SceneGrid: View {
    let scenes: [SceneKind]
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: scenes.count > 3 ? 2 : 3), spacing: 2) {
            ForEach(scenes) { scene in
                let isOn = scene == model.look.scene
                Button { model.edit { $0.scene = scene } } label: {
                    Text(tr(scene.name, in: "scene")).font(.body13).fontWeight(isOn ? .medium : .regular).foregroundStyle(isOn ? theme.ink : theme.quiet)
                        .lineLimit(1).minimumScaleFactor(0.75).padding(.horizontal, scenes.count > 3 ? 8 : 4)
                        .frame(maxWidth: .infinity, alignment: scenes.count > 3 ? .leading : .center).frame(height: Metric.row)
                        .background(theme.wash, in: .rect(cornerRadius: Metric.corner))
                        .overlay { if isOn { RoundedRectangle(cornerRadius: Metric.corner).strokeBorder(theme.ink.opacity(0.9), lineWidth: 2) } }
                }
                .buttonStyle(.list())
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .animation(.quick, value: model.look.scene)
    }
}

private struct CameraSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        PanelSection(tr("Camera"), key: "camera") {
            MenuRow(name: tr("Place"), options: AppModel.cameraPlaces.map { tr($0, in: "camera") } + (model.cameraPlace == nil ? [tr("By hand")] : []),
                    selection: Binding(get: { model.cameraPlace ?? AppModel.cameraPlaces.count }, set: { if $0 < AppModel.cameraPlaces.count { model.setCamera($0) } }))
                .help(tr("Drag the picture to turn it, scroll to move closer, hold Option to slide"))
                .overlay(alignment: .bottom) {
                    if let share = model.developing {
                        GeometryReader { Rectangle().fill(theme.accent).frame(width: $0.size.width * share) }
                            .frame(height: 2).padding(.horizontal, 4)
                            .transition(.opacity)
                            .accessibilityLabel(tr("Sharpening the picture"))
                            .accessibilityValue("\(Int(share * 100))%")
                    }
                }
            // The numbers of that place.
            Group {
                row(tr("Position X"), \.x, camera.nearXs, Readout(unit: " m", digits: 2))
                row(tr("Position Y"), \.y, camera.nearYs, Readout(unit: " m", digits: 2))
                row(tr("Height"), \.z, PianoCamera.zs, Readout(unit: " m", digits: 2))
                row(tr("Turn"), \.turn, PianoCamera.turns, Readout(unit: "°", digits: 0))
                row(tr("Tilt"), \.tilt, PianoCamera.tilts, Readout(unit: "°", digits: 0))
                row(tr("Distance"), \.distance, PianoCamera.distances, Readout(unit: " m", digits: 1))
            }
            .belongsAbove()
            SwitchRow(name: tr("Lid"), isOn: Binding(get: { model.look.hasLid }, set: { model.setLid($0) }))
        }
        .animation(.settle, value: model.developing)
        .animation(.quick, value: model.look.camera == nil)
    }

    private var camera: PianoCamera { model.look.standpoint }

    private func row(_ name: String, _ path: WritableKeyPath<PianoCamera, Float>, _ range: ClosedRange<Float>, _ readout: Readout) -> some View {
        let above = PianoCamera.above(model.look.scene, hasLid: model.look.hasLid)
        return ValueRow(name: name, range: range, standard: above[keyPath: path], value: Binding(get: { camera[keyPath: path] }, set: { value in
            model.edit { look in
                var camera = look.standpoint
                camera[keyPath: path] = value
                look.camera = camera
            }
        }), readout: readout)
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
        .settingBar()
    }

    private func change(_ body: (inout Patch) -> Void) {
        model.edit { look in if let index = look.patches.firstIndex(where: { $0.id == patch.id }) { body(&look.patches[index]) } }
    }
}

private struct SignalDock: View {
    @Binding var cable: Cable?
    let drop: (Signal) -> Void
    @Environment(\.theme) private var theme
    /// Most looks do without, so the values get the room until someone asks.
    @AppStorage("folded.signals") private var isFolded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.quick) { isFolded.toggle() } } label: {
                HStack(spacing: 6) {
                    Text(tr("Signals")).font(.section).foregroundStyle(theme.ink)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(theme.quiet).rotationEffect(.degrees(isFolded ? 180 : 0))
                    Spacer(minLength: 8)
                    if !isFolded { Text(tr("Drag a signal onto a value")).font(.small).foregroundStyle(theme.quiet).lineLimit(1) }
                }
                .frame(height: Metric.row).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(tr("Drag a signal onto a value"))
            .accessibilityValue(tr(isFolded ? "Folded" : "Open", in: "section"))
            if !isFolded {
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
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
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
                Follower(color: theme.ink, radius: 3) { CGRect(x: 0, y: 16 - CGFloat($0.signals[signal]) * 16, width: 6, height: 6) }.frame(width: 6)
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
            // Level with the first heading of the other tabs.
            VStack(spacing: 2) {
                ForEach(model.look.words) { item in
                    WordHeader(name: Self.name(item.kind), item: item, isOpen: model.openWord == item.kind) {
                        withAnimation(.quick) {
                            change(item.kind) { $0.isOn.toggle() }
                            model.openWord = item.isOn ? nil : item.kind
                        }
                    } open: {
                        withAnimation(.quick) { model.openWord = model.openWord == item.kind ? nil : item.kind }
                    }
                    if item.isOn, model.openWord == item.kind { details(item) }
                }
            }
            .padding(.top, 6)
        }
    }

    @ViewBuilder private func details(_ item: WordItem) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if [.title, .composer, .custom].contains(item.kind) {
                TextField(item.kind == .title ? model.displayTitle : item.kind == .composer ? model.song.shownComposer : tr("Your words"), text: binding(item.kind, \.text))
                    .accessibilityLabel(Self.name(item.kind))
                    .textFieldStyle(.plain).font(.body13).foregroundStyle(theme.ink)
                    .padding(.horizontal, 8).frame(height: Metric.row)
                    .overlay { RoundedRectangle(cornerRadius: Metric.corner).strokeBorder(theme.ink.opacity(0.18), lineWidth: 1) }
            }
            let isText = item.kind != .pedals
            if isText {
                FontRow(name: tr("Font"), item: item) { family, face in change(item.kind) { $0.family = family; $0.face = face } }
            } else {
                Segments(options: [tr("Realistic"), tr("Symbol")], selection: Binding(get: { item.isSymbol ? 1 : 0 }, set: { index in change(item.kind) { $0.isSymbol = index == 1 } }), fills: true).settingBar()
            }
            ValueRow(name: tr("Size"), range: 0.01...0.25, standard: standard(item).size, value: binding(item.kind, \.size), readout: Readout(scale: 1000, digits: 0))
            if isText {
                ValueRow(name: tr("Weight"), range: 0...1, standard: standard(item).weight, value: binding(item.kind, \.weight), readout: Readout(scale: 100, digits: 0))
                ValueRow(name: tr("Letter spacing"), range: -0.1...0.6, standard: 0, value: binding(item.kind, \.spacing), readout: Readout(scale: 100, digits: 0))
            }
            ValueRow(name: tr("Opacity"), range: 0.05...1, standard: 1, value: binding(item.kind, \.opacity), readout: Readout(scale: 100, digits: 0))
            if isText || item.isSymbol {
                HStack(spacing: 8) {
                    Text(tr("Colour")).font(.body13).foregroundStyle(theme.quiet).padding(.leading, 8)
                    Spacer(minLength: 0)
                    Segments(options: [tr("Ink"), tr("Accent")], selection: Binding(
                        get: { item.color == nil ? 0 : item.color == "accent" ? 1 : -1 }, set: { index in change(item.kind) { $0.color = index == 0 ? nil : "accent" } }
                    ))
                    let own = item.color.flatMap { $0 == "accent" ? nil : $0 }
                    Swatch(name: tr("Own colour"), hex: own, start: model.look.palette.ink) { hex in change(item.kind) { $0.color = hex } }
                        .frame(width: 28, height: Metric.row)
                }
                .frame(height: Metric.row)
                .settingBar()
            }
            HStack(alignment: .top, spacing: 8) {
                Text(tr("Place")).font(.body13).foregroundStyle(theme.quiet).padding(.leading, 8).frame(height: Metric.row)
                Spacer(minLength: 0)
                PlacePicker(x: item.x, y: item.y) { x, y in withAnimation(.settle) { change(item.kind) { $0.x = x; $0.y = y } } }
            }
            .settingBar()
            .help(tr("Drag words in the picture to place them."))
            if isText {
                SwitchRow(name: tr("Italic"), isOn: binding(item.kind, \.isItalic))
                SwitchRow(name: tr("Capitals"), isOn: binding(item.kind, \.isUppercase))
            }
            if [.title, .composer].contains(item.kind) { SwitchRow(name: tr("Only at the start"), isOn: binding(item.kind, \.introOnly)) }
        }
        .belongsAbove()
        .padding(.bottom, 16)
    }

    private func standard(_ item: WordItem) -> WordItem { WordItem.defaults.first { $0.kind == item.kind }! }

    private static func name(_ kind: WordItem.Kind) -> String {
        switch kind {
        case .title: tr("Title")
        case .composer: tr("Composer")
        case .chord: tr("Chords")
        case .lyric: tr("Lyrics")
        case .bar: tr("Bar number")
        case .counter: tr("Note counter")
        case .custom: tr("Your own")
        case .pedals: tr("Pedals")
        }
    }

    private func change(_ kind: WordItem.Kind, _ body: (inout WordItem) -> Void) {
        model.edit { look in if let index = look.words.firstIndex(where: { $0.kind == kind }) { body(&look.words[index]) } }
    }

    private func binding<Value>(_ kind: WordItem.Kind, _ path: WritableKeyPath<WordItem, Value>) -> Binding<Value> {
        Binding(get: { model.look.words.first { $0.kind == kind }![keyPath: path] }, set: { value in change(kind) { $0[keyPath: path] = value } })
    }
}

/// A text's name and switch. Clicking the name shows its settings.
private struct WordHeader: View {
    let name: String, item: WordItem, isOpen: Bool
    let toggle: () -> Void, open: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovers = false

    var body: some View {
        HStack(spacing: 0) {
            Button { item.isOn ? open() : toggle() } label: {
                HStack(spacing: 6) {
                    Text(name).font(.section).foregroundStyle(item.isOn || hovers ? theme.ink : theme.quiet)
                    if item.isOn {
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(theme.quiet).rotationEffect(.degrees(isOpen ? 0 : -90))
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            Button(action: toggle) { SwitchMark(isOn: item.isOn, isMain: true).contentShape(.rect) }
                .buttonStyle(.plain)
                .accessibilityLabel(name).accessibilityAddTraits(.isToggle).accessibilityValue(tr(item.isOn ? "On" : "Off"))
        }
        .padding(.trailing, 8)
        .frame(height: 32)
        .onHover { hovers = $0 }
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
                PanelSection(tr("Colours"), key: "trackColours", reset: model.look.trackColors.isEmpty ? nil : { model.edit { $0.trackColors = [:] } }) {
                    let voices = model.song.tracks.filter { !$0.isDrums }
                    MenuRow(name: tr("Melody"), options: [tr("Found automatically")] + voices.map { trName($0.name, in: "instrument") }, selection: Binding(
                        get: { (voices.firstIndex { $0.id == model.leadTrack } ?? -1) + 1 }, set: { model.follow($0 == 0 ? nil : voices[$0 - 1].id) }
                    ))
                    MenuRow(name: tr("Colour follows"), options: ColorMapping.allCases.map { tr($0.name) }, selection: Binding(
                        get: { ColorMapping.allCases.firstIndex(of: model.look.mapping) ?? 0 },
                        set: { index in model.edit { $0.mapping = ColorMapping.allCases[index] } }
                    ))
                }
                .padding(.bottom, 8)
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
    /// Drums are heard but not drawn, unless there is nothing else.
    private var isOnlyHeard: Bool { track.isDrums && !model.song.isOnlyDrums }
    private var sound: String? {
        if model.player.usesFont(track) { return model.bank.name }
        let name = GeneralMIDI.name(track.program)
        return track.isDrums || name == track.name ? nil : tr(name, in: "instrument")
    }

    var body: some View {
        HStack(spacing: 0) {
            Swatch(name: tr("Colour of %@", trName(track.name, in: "instrument")), hex: model.trackColor(track.id)) { model.setTrackColor(track.id, $0) }
                .frame(width: 28, height: 28)
                .padding(.trailing, 10)
                .opacity(isOnlyHeard ? 0 : isHidden || model.look.mapping != .track ? 0.45 : 1)
                .disabled(isOnlyHeard).accessibilityHidden(isOnlyHeard)
            VStack(alignment: .leading, spacing: 1) {
                Text(trName(track.name, in: "instrument")).font(.body13).foregroundStyle(theme.ink).lineLimit(1)
                if let sound {
                    Text(sound).font(.small).foregroundStyle(theme.quiet).lineLimit(1)
                }
            }
            .opacity(isHidden ? 0.45 : 1)
            Spacer(minLength: 8)
            Button(tr("Solo")) { model.solo(track.id) }.buttonStyle(.word(isOn: false)).opacity(hovers ? 1 : 0)
            Button { model.toggleTrack(track.id) } label: { Image(systemName: isOnlyHeard ? isHidden ? "speaker.slash" : "speaker.wave.2" : isHidden ? "eye.slash" : "eye").font(.system(size: 12)).frame(width: 16) }
                .buttonStyle(.word(isOn: !isHidden))
                .accessibilityLabel(isOnlyHeard ? tr(isHidden ? "Unmute %@" : "Mute %@", trName(track.name, in: "instrument")) : tr(isHidden ? "Show %@" : "Hide %@", trName(track.name, in: "instrument")))
        }
        .frame(height: 40)
        .background { RoundedRectangle(cornerRadius: Metric.corner).fill(theme.ink.opacity(hovers ? 0.045 : 0)).padding(.leading, -6) }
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
    private var source: String { model.look.shader.isEmpty ? LabSource.standard : model.look.shader }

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
        .onAppear { text = source }
        // Another look, or a step back, brings its own code.
        .onChange(of: source) {
            guard source != text else { return }
            pending?.cancel()
            text = source
        }
        .onChange(of: text) {
            pending?.cancel()
            pending = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                if !Task.isCancelled { model.edit { $0.shader = text == LabSource.standard ? "" : text } }
            }
        }
    }
}
