import OMMCore
import AppKit
import OMMRender
import SwiftUI
import UniformTypeIdentifiers

struct ExportPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    private static let lines = [1080, 1440, 2160]

    @State private var preview = ExportPreview()
    private var settings: ExportSettings { model.exportSettings }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    picture
                    // They no longer reach a movie that is under way.
                    choices.disabled(model.exporter.progress != nil)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            .padding(.top, Metric.topBar)
            footer.padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 16)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .disabled(model.isLive)
        .task { await preview.follow(model) }
    }

    private var picture: some View {
        let job = model.exporter.progress == nil ? nil : model.exporter.job, shown = job?.settings ?? settings, size = ExportPreview.size(shown.size)
        return VStack(spacing: 8) {
            ZStack {
                theme.wash
                if shown.isTransparent { Checkers() }
                if let image = job == nil ? preview.image : model.exporter.glimpse ?? preview.image { Image(decorative: image, scale: 2).resizable() }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(.rect(cornerRadius: Metric.corner))
            .frame(maxWidth: .infinity, minHeight: ExportPreview.area.height)
            .animation(.settle, value: shown.shape)
            HStack(spacing: 0) {
                Text(verbatim: "\(settings.size.width) × \(settings.size.height)")
                Spacer()
                Text(Duration.seconds(range.upperBound - range.lowerBound).formatted(.time(pattern: .minuteSecond)))
                Spacer()
                Text(tr("about %@", settings.bytes(seconds: range.upperBound - range.lowerBound).formatted(.byteCount(style: .file))))
            }
            .font(.small).monospacedDigit().foregroundStyle(theme.quiet)
            .padding(.horizontal, 8)
            .accessibilityElement(children: .combine)
        }
        .padding(.bottom, 8)
    }

    @ViewBuilder private var choices: some View {
        @Bindable var model = model
        PanelSection(tr("Picture"), key: "exportPicture") {
            choice(tr("Shape", in: "export"), ExportSettings.Shape.allCases.map(\.rawValue), ExportSettings.Shape.allCases.firstIndex(of: settings.shape)!) { model.exportSettings.shape = ExportSettings.Shape.allCases[$0] }
            choice(tr("Size", in: "export"), ["1080p", "1440p", "4K"], Self.lines.firstIndex(of: settings.lines) ?? 2) { model.exportSettings.lines = Self.lines[$0] }
            choice(tr("Frames per second"), ["30", "60", "120"], [30, 60, 120].firstIndex(of: settings.fps) ?? 1) { model.exportSettings.fps = [30, 60, 120][$0] }
        }
        PanelSection(tr("Part"), key: "exportPart", reset: settings.start == nil && settings.end == nil ? nil : { model.exportSettings.start = nil; model.exportSettings.end = nil }) {
            if model.loop != nil { SwitchRow(name: tr("Only the loop"), isOn: $model.exportSettings.usesLoop) }
            if model.loop == nil || !settings.usesLoop {
                edge(tr("From"), standard: 0, get: { $0.start }) { $0.start = $1 <= 0 ? nil : min($1, ($0.end ?? model.song.duration) - 1) }
                edge(tr("To"), standard: model.song.duration, get: { $0.end }) { $0.end = $1 >= model.song.duration ? nil : max($1, ($0.start ?? 0) + 1) }
            }
        }
        PanelSection(tr("File"), key: "exportFile") {
            choice(tr("Format"), ExportSettings.Codec.allCases.map(\.name), ExportSettings.Codec.allCases.firstIndex(of: settings.codec)!) {
                model.exportSettings.codec = ExportSettings.Codec.allCases[$0]
                if !settings.codec.carriesTransparency { model.exportSettings.isTransparent = false }
            }
            if settings.codec != .prores {
                choice(tr("Quality"), ExportSettings.Quality.allCases.map { tr($0.rawValue, in: "export") }, ExportSettings.Quality.allCases.firstIndex(of: settings.quality)!) { model.exportSettings.quality = ExportSettings.Quality.allCases[$0] }
            }
            SwitchRow(name: tr("Sound"), isOn: $model.exportSettings.hasSound)
            SwitchRow(name: tr("Transparent background"), isOn: Binding(get: { settings.isTransparent }, set: {
                model.exportSettings.isTransparent = $0
                if $0, !settings.codec.carriesTransparency { model.exportSettings.codec = .hevc }
            }))
        }
    }

    private func edge(_ name: String, standard: Double, get: @escaping (ExportSettings) -> Double?, set: @escaping (inout ExportSettings, Double) -> Void) -> some View {
        ValueRow(name: name, range: 0...Float(max(1, model.song.duration)), standard: Float(standard),
                 value: Binding(get: { Float(get(settings) ?? standard) }, set: { set(&model.exportSettings, Double($0)) }), readout: Readout(isTime: true))
    }

    @ViewBuilder private var footer: some View {
        if let progress = model.exporter.progress {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(Int(progress * 100))%").font(.system(size: 56, weight: .bold)).monospacedDigit().foregroundStyle(theme.ink).contentTransition(.numericText())
                    Spacer()
                    if let remaining = model.exporter.remaining {
                        Text(tr("about %@ left", Self.words(remaining))).font(.body13).monospacedDigit().foregroundStyle(theme.quiet)
                    }
                }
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
                if let failure = model.exporter.failure { Text(failure).font(.body13).foregroundStyle(theme.ink).padding(.horizontal, 8) }
                if let url = model.exporter.finished {
                    Text(url.lastPathComponent).font(.heading).foregroundStyle(theme.ink).lineLimit(1).truncationMode(.middle).padding(.horizontal, 8)
                    HStack(spacing: 8) {
                        Button(tr("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }.buttonStyle(.bar)
                        ShareLink(item: url) { Text(tr("Share")) }.buttonStyle(.bar)
                    }
                    .padding(.bottom, 8)
                }
                Button(tr("Save this frame as PNG")) { model.saveFrame() }.buttonStyle(.bar).disabled(model.isSavingFrame)
                Button(tr("Export movie")) { exportMovie() }.buttonStyle(.mainBar)
            }
        }
    }

    /// Minutes from two of them on, and seconds in steps of five, so it does not flicker.
    private static func words(_ seconds: Double) -> String {
        let rounded = seconds >= 90 ? (seconds / 60).rounded() * 60 : max(5, (seconds / 5).rounded() * 5)
        let units: Set<Duration.UnitsFormatStyle.Unit> = seconds >= 90 ? [.hours, .minutes] : [.seconds]
        return Duration.seconds(rounded).formatted(.units(allowed: units, width: .abbreviated).locale(Locale(identifier: Language.shared.code)))
    }

    private var range: ClosedRange<Double> { model.exportRange }

    private func choice(_ name: String, _ options: [String], _ index: Int, _ set: @escaping (Int) -> Void) -> some View {
        ChoiceRow(name: name, options: options, selection: Binding(get: { index }, set: set))
    }


    private func exportMovie() {
        guard let url = model.destination(settings.fileType == .mov ? .quickTimeMovie : .mpeg4Movie) else { return }
        model.pause()
        model.exporter.start(.init(song: model.song, look: model.look, hidden: model.hiddenTracks, leadTrack: model.leadTrack, bank: model.bank, fontForAll: model.fontForAll, room: model.room,
                                   recording: model.recording, recordingStart: model.recordingStart, range: range, settings: settings, url: url))
    }

}
