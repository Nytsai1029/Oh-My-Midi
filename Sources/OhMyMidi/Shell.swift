import OMMCore
import OMMRender
import SwiftUI
import UniformTypeIdentifiers

struct Shell: View {
    @Bindable var model: AppModel
    @State private var chromeIsAwake = true
    @State private var sleepTask: Task<Void, Never>?

    /// Which sections are folded. Self-tests start with none of it and leave nothing behind for the app.
    private static let store: UserDefaults = {
        if AppModel.remembers { return .standard }
        let name = "OhMyMidi.test", store = UserDefaults(suiteName: name)!
        store.removePersistentDomain(forName: name)
        return store
    }()
    @Environment(\.colorSchemeContrast) private var contrast
    private var theme: Theme { Theme(model.look.palette, isStrong: contrast == .increased) }
    private var showsChrome: Bool { !model.isPresenting || chromeIsAwake }

    var body: some View {
        ZStack(alignment: .bottom) {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    ZStack(alignment: .topLeading) {
                        CanvasView(model: model).contextMenu { PictureMenu(model: model) }
                        if showsChrome { TopBar().environment(\.theme, theme.overPicture).transition(.opacity) }
                        if model.showsShaderEditor { ShaderEditor().transition(.move(edge: .leading)) }
                        if model.showsLibrary { LibraryPanel().transition(.move(edge: .leading)) }
                        if let notice = model.notice { Notice(text: notice) }
                    }
                    .clipped()
                    if !model.isPresenting { Deck().environment(\.theme, theme.overPicture).background(theme.overPicture.ground) }
                }
                if let panel = model.panel, !model.isPresenting {
                    Group {
                        switch panel {
                        case .adjust: AdjustPanel()
                        case .export: ExportPanel()
                        }
                    }
                    .frame(width: Metric.panel)
                    .background(theme.ground)
                }
            }
            if model.isPresenting, chromeIsAwake {
                Deck().environment(\.theme, theme.overPicture).background(theme.overPicture.ground).transition(.move(edge: .bottom))
            }
            if model.isDropTarget { DropCurtain() }
        }
        .background(theme.ground)
        .environment(model)
        .environment(\.theme, theme)
        .defaultAppStorage(Self.store)
        .preferredColorScheme(theme.isLight ? .light : .dark)
        .tint(theme.ink)
        .ignoresSafeArea()
        // Scrubbing and sliders should work on the first press, even when another app is in front.
        .allowsWindowActivationEvents(true)
        .animation(.smooth(duration: 0.55), value: model.look.palette)
        .animation(.settle, value: model.showsLibrary)
        .animation(.settle, value: model.showsShaderEditor)
        .animation(.settle, value: model.notice)
        .animation(.settle, value: chromeIsAwake)
        // Chinese, Japanese and Korean share characters that each draws in its own way.
        .typesettingLanguage(Locale.Language(identifier: Language.shared.code))
        .onContinuousHover { _ in if model.isPresenting { wake() } }
        .onChange(of: model.isPresenting) { wake() }
        .onDrop(of: [.fileURL], isTargeted: $model.isDropTarget) { providers in
            Task { @MainActor in
                var urls: [URL] = []
                for provider in providers { if let url = await Self.url(from: provider) { urls.append(url) } }
                model.open(urls)
            }
            return true
        }
    }

    private static func url(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
        }
    }

    private func wake() {
        chromeIsAwake = true
        sleepTask?.cancel()
        guard model.isPresenting else { return }
        sleepTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled, model.isPresenting else { return }
            chromeIsAwake = false
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }
}

private struct TopBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 4) {
            Button { model.showsLibrary.toggle() } label: {
                HStack(spacing: 6) {
                    AtMost(width: 360) { Text(model.displayTitle).font(.system(size: 13, weight: .semibold)).lineLimit(1) }
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).opacity(0.6)
                }
            }
            .buttonStyle(.word)
            // The library has its own copy in the same place, which can be shorter.
            .opacity(model.showsLibrary ? 0 : 1)
            .help(model.displayTitle)
            .accessibilityLabel(tr("Library, %@", model.displayTitle))

            Spacer().frame(width: 24)
            if !model.showsLibrary {
                ForEach(Mode.allCases, id: \.self) { mode in
                    Button(tr(mode.rawValue)) { model.set(mode) }.buttonStyle(.tab(isOn: model.mode == mode))
                        .accessibilityAddTraits(model.mode == mode ? .isSelected : [])
                }
            }
            Spacer(minLength: 24)
            Button(export) { model.panel = model.panel == .export ? nil : .export }.buttonStyle(.tab(isOn: model.panel == .export)).monospacedDigit()
            Button(tr("Adjust")) { model.panel = model.panel == .adjust ? nil : .adjust }.buttonStyle(.tab(isOn: model.panel == .adjust))
        }
        .padding(.leading, model.isPresenting ? 14 : 84)
        .padding(.trailing, 14)
        .frame(height: Metric.topBar)
        .contentShape(.rect)
        .gesture(WindowDragGesture())
    }

    /// The panel shows how far a movie is. Without it, this does.
    private var export: String {
        guard let progress = model.exporter.progress, model.panel != .export else { return tr("Export") }
        return "\(tr("Export")) \(Int(progress * 100))%"
    }
}

private struct Notice: View {
    let text: String
    @Environment(\.theme) private var theme
    var body: some View {
        Text(text).font(.body13).foregroundStyle(theme.ground)
            .padding(.horizontal, 12).frame(height: 32)
            .background(theme.ink, in: .rect(cornerRadius: Metric.corner))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(24)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

private struct DropCurtain: View {
    @Environment(\.theme) private var theme
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            theme.ground.opacity(0.94)
            HStack(alignment: .lastTextBaseline, spacing: 16) {
                Circle().fill(theme.accent).frame(width: 40, height: 40)
                Text(tr("Drop it")).font(.system(size: 72, weight: .bold)).foregroundStyle(theme.ink)
            }
            .padding(48)
        }
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}
