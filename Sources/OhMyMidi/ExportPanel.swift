import OMMCore
import AppKit
import OMMRender
import SwiftUI
import UniformTypeIdentifiers

struct ExportPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    private static let lines = [1080, 1440, 2160]

    private var settings: ExportSettings { model.exportSettings }

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                PanelSection(tr("Picture"), key: "exportPicture") {
                    choice(tr("Shape", in: "export"), ExportSettings.Shape.allCases.map(\.rawValue), ExportSettings.Shape.allCases.firstIndex(of: settings.shape)!) { model.exportSettings.shape = ExportSettings.Shape.allCases[$0] }
                    choice(tr("Size", in: "export"), ["1080p", "1440p", "4K"], Self.lines.firstIndex(of: settings.lines)!) { model.exportSettings.lines = Self.lines[$0] }
                    choice(tr("Frames per second"), ["30", "60", "120"], [30, 60, 120].firstIndex(of: settings.fps)!) { model.exportSettings.fps = [30, 60, 120][$0] }
                }
                PanelSection(tr("File"), key: "exportFile") {
                    choice(tr("Format"), ExportSettings.Codec.allCases.map(\.rawValue), ExportSettings.Codec.allCases.firstIndex(of: settings.codec)!) { model.exportSettings.codec = ExportSettings.Codec.allCases[$0] }
                    if settings.codec == .prores { SwitchRow(name: tr("Transparent background"), isOn: $model.exportSettings.isTransparent) }
                    if model.loop != nil { SwitchRow(name: tr("Only the loop"), isOn: $model.exportSettings.usesLoop) }
                }
                VStack(spacing: 0) {
                    fact(tr("Dimensions"), "\(settings.size.width) × \(settings.size.height)")
                    fact(tr("Length"), Duration.seconds(range.upperBound - range.lowerBound).formatted(.time(pattern: .minuteSecond)))
                    fact(tr("File size"), tr("about %@", settings.bytes(seconds: range.upperBound - range.lowerBound).formatted(.byteCount(style: .file))))
                }
                .padding(.top, 8)
            }
            .padding(.horizontal, 16)
            .padding(.top, Metric.topBar - 8)
            // They no longer reach a movie that is under way.
            .disabled(model.exporter.progress != nil)
            Spacer()
            footer.padding(.horizontal, 16).padding(.bottom, 16)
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
                // A piano seen from a new place has to be made first, which can take a minute.
                if progress == 0, let share = model.developing {
                    Text("\(tr("Sharpening the picture")) \(Int(share * 100))%").font(.small).monospacedDigit().foregroundStyle(theme.quiet)
                }
                Button(tr("Stop")) { model.exporter.cancel() }.buttonStyle(.bar)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if let failure = model.exporter.failure { Text(failure).font(.body13).foregroundStyle(theme.ink) }
                if let url = model.exporter.finished {
                    Button(tr("Show %@", url.lastPathComponent)) { NSWorkspace.shared.activateFileViewerSelecting([url]) }.buttonStyle(.bar)
                }
                Button(tr("Save this frame as PNG")) { model.saveFrame() }.buttonStyle(.bar).disabled(model.isSavingFrame)
                Button(tr("Export movie")) { exportMovie() }.buttonStyle(.mainBar)
            }
        }
    }

    private var range: ClosedRange<Double> {
        let whole = -0.8...(model.song.duration + max(1.8, model.ending))
        return settings.usesLoop ? model.loop ?? whole : whole
    }

    private func fact(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name).foregroundStyle(theme.quiet)
            Spacer()
            Text(value).monospacedDigit().foregroundStyle(theme.ink)
        }
        .font(.body13).padding(.horizontal, 8).frame(height: 24)
        .accessibilityElement(children: .combine)
    }

    private func choice(_ name: String, _ options: [String], _ index: Int, _ set: @escaping (Int) -> Void) -> some View {
        ChoiceRow(name: name, options: options, selection: Binding(get: { index }, set: set))
    }


    private func exportMovie() {
        guard let url = model.destination(settings.codec == .prores ? .quickTimeMovie : .mpeg4Movie) else { return }
        model.pause()
        model.exporter.start(.init(song: model.song, look: model.look, hidden: model.hiddenTracks, leadTrack: model.leadTrack, bank: model.bank, fontForAll: model.fontForAll, room: model.room,
                                   recording: model.recording, recordingStart: model.recordingStart, range: range, settings: settings, url: url))
    }

}
