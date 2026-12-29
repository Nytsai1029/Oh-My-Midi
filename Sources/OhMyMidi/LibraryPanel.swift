import OMMCore
import SwiftUI

struct LibraryPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { model.showsLibrary = false } label: {
                HStack(spacing: 6) {
                    Text(model.displayTitle).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Image(systemName: "chevron.up").font(.system(size: 9, weight: .bold)).opacity(0.6)
                }
            }
            .buttonStyle(.word)
            .padding(.leading, 84)
            .frame(height: Metric.topBar)
            list
        }
        .frame(width: Metric.panel, alignment: .leading)
        .frame(maxHeight: .infinity)
        .background(theme.ground)
        .background { Color.clear.contentShape(.rect).frame(width: 10_000).onTapGesture { model.showsLibrary = false }.frame(width: 0, alignment: .leading) }
    }

    private var list: some View {
        @Bindable var model = model
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Button(tr("Open…")) { model.openPanel() }.buttonStyle(.bar)
                    Button(tr("Play live")) { model.goLive(); model.showsLibrary = false }.buttonStyle(.bar(isOn: model.isLive))
                }

                GroupLabel(tr("Pieces"))
                Group {
                    Row(title: tr("Prelude in C major"), detail: "J. S. Bach", isOn: isOpen(Self.prelude)) { pick(Self.prelude) }
                    Row(title: tr("Canon in D"), detail: "J. Pachelbel", isOn: isOpen(Self.canon)) { pick(Self.canon) }
                }
                .belongsAbove()

                if !model.recents.isEmpty {
                    GroupLabel(tr("Recent"))
                    Group {
                        ForEach(model.recents, id: \.self) { url in
                            Row(title: url.deletingPathExtension().lastPathComponent, isOn: !model.isLive && model.songFile == url) { model.open(url); model.showsLibrary = false }
                                .contextMenu {
                                    Button(tr("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                                    Button(tr("Delete")) { model.forget(url) }
                                }
                        }
                    }
                    .belongsAbove()
                }

                GroupLabel(tr("Sound"), hint: tr("Add SoundFonts from files or folders"), add: model.recordingName == nil ? { model.addSoundsPanel() } : nil)
                Group {
                    if let name = model.recordingName {
                        Row(title: name, isOn: true) {}
                        ValueRow(name: tr("Starts at"), range: startRange, standard: Float(model.foundStart ?? 0),
                                 value: Binding(get: { Float(model.recordingStart) }, set: { model.recordingStart = Double($0) }), readout: Readout(unit: " s", digits: 2))
                        Row(title: tr("Use the synth instead")) { model.detachRecording() }
                    } else {
                        ForEach(model.banks) { bank in
                            Row(title: bank.name, isOn: bank == model.bank) { model.choose(bank) }
                                .contextMenu { if bank != .system { Button(tr("Delete")) { model.remove(bank) } } }
                        }
                        if model.bank != .system { SwitchRow(name: tr("Use it for every part"), isOn: $model.fontForAll).belongsAbove() }
                    }
                    VStack(spacing: 2) {
                        ValueRow(name: tr("Volume", in: "sound"), range: 0...1, standard: 1, value: $model.volume, readout: Readout(scale: 100, digits: 0))
                        // A recording brings its own.
                        if model.recordingName == nil { ValueRow(name: tr("Hall"), range: 0...0.6, standard: AppModel.standardRoom, value: $model.room, readout: Readout(scale: 100, digits: 0)) }
                    }
                    .padding(.top, 8)
                }
                .belongsAbove()
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.never)
    }

    /// A second either way is plenty to correct what was found.
    private var startRange: ClosedRange<Float> {
        guard let found = model.foundStart else { return Float(-Alignment.reach)...Float(Alignment.reach) }
        return Float(found) - 1...Float(found) + 1
    }

    private static let prelude = Composer.preludeInC(), canon = Composer.canonInD()
    private func isOpen(_ song: Song) -> Bool { !model.isLive && model.song.id == song.id }
    private func pick(_ song: Song) { model.load(song); model.showsLibrary = false }

    private struct Row: View {
        let title: String
        var detail: String?
        var isOn = false
        let action: () -> Void
        @Environment(\.theme) private var theme

        var body: some View {
            Button(action: action) {
                HStack(spacing: 8) {
                    Text(title).fontWeight(isOn ? .semibold : .regular).foregroundStyle(theme.ink).lineLimit(1)
                    Spacer(minLength: 8)
                    if let detail { Text(detail).foregroundStyle(theme.quiet).lineLimit(1) }
                }
                .font(.body13)
                .padding(.horizontal, 8)
                .frame(height: Metric.row)
            }
            .buttonStyle(.list(isOn: isOn))
            .accessibilityAddTraits(isOn ? .isSelected : [])
        }
    }
}
