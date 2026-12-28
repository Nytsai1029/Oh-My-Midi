import OMMCore
import AppKit
import OMMRender
import SwiftUI
import UniformTypeIdentifiers

struct ExportPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var settings = ExportSettings()
    private static let lines = [1080, 1440, 2160]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                choice(tr("Shape", in: "export"), ExportSettings.Shape.allCases.map(\.rawValue), ExportSettings.Shape.allCases.firstIndex(of: settings.shape)!) { settings.shape = ExportSettings.Shape.allCases[$0] }
                choice(tr("Size", in: "export"), ["1080p", "1440p", "4K"], Self.lines.firstIndex(of: settings.lines)!) { settings.lines = Self.lines[$0] }
                choice(tr("Frames per second"), ["30", "60", "120"], [30, 60, 120].firstIndex(of: settings.fps)!) { settings.fps = [30, 60, 120][$0] }
                choice(tr("Format"), ExportSettings.Codec.allCases.map(\.rawValue), ExportSettings.Codec.allCases.firstIndex(of: settings.codec)!) { settings.codec = ExportSettings.Codec.allCases[$0] }
                if settings.codec == .prores { SwitchRow(name: tr("Transparent background"), isOn: $settings.isTransparent) }
                if model.loop != nil { SwitchRow(name: tr("Only the loop"), isOn: $settings.usesLoop) }
            }
            .padding(.horizontal, 16)
            .padding(.top, Metric.topBar)
            Spacer()
            footer.padding(.horizontal, 24).padding(.bottom, 24)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .disabled(model.isLive)
    }

    @ViewBuilder private var footer: some View {
        if let progress = model.exporter.progress {
            VStack(alignment: .leading, spacing: 16) {
                Text("\(Int(progress * 100))%").font(.system(size: 56, weight: .bold)).monospacedDigit().foregroundStyle(theme.ink).contentTransition(.numericText())
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(theme.faint).frame(height: 2)
                        Circle().fill(theme.accent).frame(width: 12, height: 12).offset(x: (geometry.size.width - 12) * progress)
                    }
                }
                .frame(height: 12)
                Button(tr("Stop")) { model.exporter.cancel() }.buttonStyle(.word).padding(.leading, -10)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if let failure = model.exporter.failure { Text(failure).font(.body13).foregroundStyle(theme.ink) }
                if let url = model.exporter.finished {
                    Button(tr("Show %@", url.lastPathComponent)) { NSWorkspace.shared.activateFileViewerSelecting([url]) }.buttonStyle(.word).padding(.leading, -10).lineLimit(1)
                }
                Button { exportStill() } label: { Text(tr("Save this frame as PNG")) }.buttonStyle(.word(isOn: false)).padding(.leading, -10)
                Button { exportMovie() } label: {
                    Text(tr("Export movie")).font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.ground)
                        .frame(maxWidth: .infinity).frame(height: 40).background(theme.ink, in: .rect(cornerRadius: Metric.corner))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func choice(_ name: String, _ options: [String], _ index: Int, _ set: @escaping (Int) -> Void) -> some View {
        ChoiceRow(name: name, options: options, selection: Binding(get: { index }, set: set))
    }

    private func destination(_ type: UTType) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = "\(model.song.shownTitle) – \(trName(model.look.name, in: "look"))"
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func exportMovie() {
        guard let url = destination(settings.codec == .prores ? .quickTimeMovie : .mpeg4Movie) else { return }
        model.pause()
        let whole = -0.8...(model.song.duration + 1.8)
        model.exporter.start(.init(song: model.song, look: model.look, hidden: model.hiddenTracks, leadTrack: model.leadTrack, bank: model.bank, fontForAll: model.fontForAll,
                                   recording: model.recording, range: settings.usesLoop ? model.loop ?? whole : whole, settings: settings, url: url))
    }

    private func exportStill() {
        guard let url = destination(.png) else { return }
        let (width, height) = settings.size
        var input = model.frame(at: CACurrentMediaTime(), dt: 1.0 / 60, scale: Float(min(width, height)) / 900, headroom: 1)
        input.transparent = settings.isTransparent && settings.codec == .prores
        input.titleShade = 0
        do { try StillRenderer.writePNG(StillRenderer(width: width, height: height).image(input), to: url) } catch { model.say(tr("The picture could not be saved there.")) }
    }
}
