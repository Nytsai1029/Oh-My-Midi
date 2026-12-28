import OMMCore
import OMMRender
import SwiftUI
import UniformTypeIdentifiers

struct Shell: View {
    @Bindable var model: AppModel
    @State private var chromeIsAwake = true
    @State private var sleepTask: Task<Void, Never>?

    private var theme: Theme { Theme(model.look.palette) }
    private var showsChrome: Bool { !model.isPresenting || chromeIsAwake }

    var body: some View {
        ZStack(alignment: .bottom) {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    ZStack(alignment: .topLeading) {
                        CanvasView(model: model)
                        if showsChrome { TopBar().transition(.opacity) }
                        if model.showsShaderEditor { ShaderEditor().transition(.move(edge: .leading)) }
                        if model.showsLibrary { LibraryPanel().transition(.move(edge: .leading)) }
                        if let notice = model.notice { Notice(text: notice) }
                    }
                    .clipped()
                    if !model.isPresenting { Deck().background(theme.ground) }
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
                Deck().background(theme.ground).transition(.move(edge: .bottom))
            }
            if model.isDropTarget { DropCurtain() }
        }
        .background(theme.ground)
        .environment(model)
        .environment(\.theme, theme)
        .preferredColorScheme(theme.isLight ? .light : .dark)
        .tint(theme.ink)
        .ignoresSafeArea()
        // Scrubbing and sliders should work on the first press, even when another app is in front.
        .allowsWindowActivationEvents(true)
        .frame(minWidth: 940, minHeight: 620)
        .animation(.settle, value: model.showsLibrary)
        .animation(.settle, value: model.showsShaderEditor)
        .animation(.settle, value: model.notice)
        .animation(.settle, value: chromeIsAwake)
        .onContinuousHover { _ in if model.isPresenting { wake() } }
        .onChange(of: model.isPresenting) { wake() }
        .onDrop(of: [.fileURL], isTargeted: $model.isDropTarget) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url { DispatchQueue.main.async { model.open(url) } }
                }
            }
            return true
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
                    Text(model.displayTitle).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).opacity(0.6)
                }
            }
            .buttonStyle(.word)
            .accessibilityLabel("Library, \(model.displayTitle)")

            Spacer().frame(width: 24)
            if !model.showsLibrary {
                ForEach(Mode.allCases, id: \.self) { mode in
                    Button(mode.rawValue) { model.set(mode) }.buttonStyle(.word(isOn: model.mode == mode))
                        .accessibilityAddTraits(model.mode == mode ? .isSelected : [])
                }
            }
            Spacer(minLength: 24)
            Button("Export") { model.panel = model.panel == .export ? nil : .export }.buttonStyle(.word(isOn: model.panel == .export))
            Button("Adjust") { model.panel = model.panel == .adjust ? nil : .adjust }.buttonStyle(.word(isOn: model.panel == .adjust))
        }
        .padding(.leading, model.isPresenting ? 14 : 84)
        .padding(.trailing, 14)
        .frame(height: Metric.topBar)
        // Notes come out from under the title instead of running through it.
        .background(alignment: .top) {
            LinearGradient(stops: [.init(color: theme.sky, location: 0.62), .init(color: theme.sky.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
                .frame(height: Metric.topBar + 16)
                .allowsHitTesting(false)
        }
        .contentShape(.rect)
        .gesture(WindowDragGesture())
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
                Text("Drop it").font(.system(size: 72, weight: .bold)).foregroundStyle(theme.ink)
            }
            .padding(48)
        }
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}
