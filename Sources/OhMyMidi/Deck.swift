import OMMCore
import OMMRender
import SwiftUI

/// Transport: the dot that plays, the whole piece at a glance, and the time.
struct Deck: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 24) {
            if model.isLive { liveBody } else { songBody }
        }
        .padding(.horizontal, 24)
        .frame(height: Metric.deck)
    }

    @ViewBuilder private var songBody: some View {
        PlayDot(isPlaying: model.isPlaying) { model.togglePlay() }
        ScoreStrip().frame(height: 48)
        HStack(spacing: 0) {
            TimeLabel().padding(.trailing, 8)
            Button { model.toggleLoop() } label: { Image(systemName: "repeat").font(.system(size: 12, weight: .semibold)) }
                .buttonStyle(.word(isOn: model.loop != nil))
                .opacity(model.loop == nil ? 0.7 : 1)
                .accessibilityLabel(tr("Loop"))
                .help(tr("Loop four bars from here"))
            Menu {
                SpeedPicker(model: model)
            } label: { Text(SpeedMenu.label(model.speed)).monospacedDigit() }
                .menuStyle(.button).buttonStyle(.word(isOn: model.speed != 1)).menuIndicator(.hidden).fixedSize()
                .accessibilityRepresentation { Picker(tr("Speed"), selection: Bindable(model).speed) { ForEach(SpeedMenu.speeds, id: \.self) { Text(SpeedMenu.label($0)).tag($0) } }.pickerStyle(.menu).labelsHidden() }
        }
    }

    @ViewBuilder private var liveBody: some View {
        PlayDot(isPlaying: true, name: tr("Stop and keep")) { model.keepLiveTake() }
        VStack(alignment: .leading, spacing: 4) {
            Text(model.liveSources.isEmpty ? tr("Play with %@ to %@ on this keyboard", Keyboard.ends.first, Keyboard.ends.last) : model.liveSources.joined(separator: ", "))
                .font(.lead).foregroundStyle(theme.ink)
            Text(tr("Other apps can send notes to “Oh My Midi”.")).font(.body13).foregroundStyle(theme.quiet)
        }
        Spacer()
        Button(tr("Keep this take")) { model.keepLiveTake() }.buttonStyle(.word)
    }
}

struct PlayDot: View {
    let isPlaying: Bool
    var name: String?
    let action: () -> Void
    @Environment(\.theme) private var theme
    @State private var landing = 1.0
    @State private var hovers = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(theme.accent)
                PlayGlyph(progress: isPlaying ? 1 : 0).fill(theme.ground).frame(width: 14, height: 16)
            }
            .frame(width: 48, height: 48)
            .scaleEffect(x: 2 - landing, y: landing, anchor: .bottom)
            .scaleEffect(hovers ? 1.05 : 1)
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .onHover { hovers = $0 }
        .animation(.settle, value: isPlaying)
        .animation(.quick, value: hovers)
        .onChange(of: isPlaying) {
            landing = 0.80
            withAnimation(.spring(response: 0.42, dampingFraction: 0.42)) { landing = 1 }
        }
        .accessibilityLabel(name ?? tr(isPlaying ? "Pause" : "Play"))
    }
}

/// Two bars that lean together into a triangle.
private struct PlayGlyph: Shape {
    var progress: Double
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }
    func path(in r: CGRect) -> Path {
        let p = CGFloat(progress)
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * p }
        let shift: CGFloat = mix(2, 0)
        var path = Path()
        path.addLines([
            CGPoint(x: r.minX + shift, y: r.minY), CGPoint(x: r.minX + shift + mix(r.width / 2, r.width * 0.34), y: mix(r.minY + r.height * 0.25, r.minY)),
            CGPoint(x: r.minX + shift + mix(r.width / 2, r.width * 0.34), y: mix(r.maxY - r.height * 0.25, r.maxY)), CGPoint(x: r.minX + shift, y: r.maxY),
        ])
        path.closeSubpath()
        path.addLines([
            CGPoint(x: r.minX + shift + mix(r.width / 2 - 0.5, r.width * 0.66), y: mix(r.minY + r.height * 0.25, r.minY)), CGPoint(x: r.maxX + shift, y: mix(r.midY, r.minY)),
            CGPoint(x: r.maxX + shift, y: mix(r.midY, r.maxY)), CGPoint(x: r.minX + shift + mix(r.width / 2 - 0.5, r.width * 0.66), y: mix(r.maxY - r.height * 0.25, r.maxY)),
        ])
        path.closeSubpath()
        return path
    }
}

/// Apart from the strip, which would otherwise be laid out again every second.
private struct SpokenPosition: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let duration = max(1, model.song.duration), now = min(max(0, Double(model.clock.second)), duration)
        Slider(value: Binding(get: { now }, set: { model.seek($0) }), in: 0...duration) { Text(tr("Playback position")) }.accessibilityValue(TimeLabel.text(now))
    }
}

private struct TimeLabel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    static func text(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        return "\(s / 60):" + String(format: "%02d", s % 60)
    }
    var body: some View {
        HStack(spacing: 6) {
            Text(Self.text(min(Double(model.clock.second), model.song.duration))).foregroundStyle(theme.ink).fontWeight(.medium)
            Text(Self.text(model.song.duration)).foregroundStyle(theme.quiet)
        }
        .font(.body13).monospacedDigit()
        .accessibilityElement(children: .combine)
    }
}

/// The piece drawn small: accompaniment as hairlines, melody in the accent, and a playhead.
struct ScoreStrip: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var art: CGImage?
    @State private var hover: CGFloat?
    @State private var loopEdge: LoopEdge?
    private enum LoopEdge { case start, end }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let duration = max(1, model.song.duration)
            ZStack(alignment: .topLeading) {
                if let art {
                    Image(decorative: art, scale: 2).opacity(0.34)
                    Follower(image: art) { clock in CGRect(x: 0, y: 0, width: played(clock.time) * size.width, height: size.height) }
                }
                if let loop = model.loop {
                    Rectangle().fill(theme.ink.opacity(0.10))
                        .overlay(alignment: .leading) { Rectangle().fill(theme.ink).frame(width: 2) }
                        .overlay(alignment: .trailing) { Rectangle().fill(theme.ink).frame(width: 2) }
                        .frame(width: max(4, size.width * (loop.upperBound - loop.lowerBound) / duration))
                        .offset(x: size.width * loop.lowerBound / duration)
                }
                if let hover {
                    let time = hover / size.width * duration
                    Rectangle().fill(theme.ink.opacity(0.35)).frame(width: 1).offset(x: hover)
                    Text(caption(at: time)).font(.small).monospacedDigit().foregroundStyle(theme.ink)
                        .fixedSize().padding(.horizontal, 6).frame(height: 18).background(theme.ground)
                        .offset(x: min(max(0, hover - 24), size.width - 80), y: -20)
                }
                if model.look.value(Schema.dot) > 0.01 {
                    Follower(color: theme.accent, radius: 5) { clock in
                        let y = StripArt.y(model.melodyHeight(at: clock.time), range: model.song.pitchRange, height: size.height)
                        return CGRect(x: played(clock.time) * size.width - 5, y: y - 5, width: 10, height: 10)
                    }
                } else {
                    Follower(color: theme.accent, radius: 1) { clock in CGRect(x: played(clock.time) * size.width - 1, y: 0, width: 2, height: size.height) }
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .contentShape(.rect)
            .onContinuousHover { phase in if case .active(let point) = phase { hover = min(size.width, max(0, point.x)) } else { hover = nil } }
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let time = Double(min(1, max(0, drag.location.x / size.width))) * duration
                if drag.translation == .zero || loopEdge == nil, let loop = model.loop, drag.translation == .zero {
                    let a = size.width * loop.lowerBound / duration, b = size.width * loop.upperBound / duration
                    loopEdge = abs(drag.startLocation.x - a) < 7 ? .start : abs(drag.startLocation.x - b) < 7 ? .end : nil
                }
                if let loopEdge, let loop = model.loop {
                    model.loop = loopEdge == .start ? min(time, loop.upperBound - 0.4)...loop.upperBound : loop.lowerBound...max(time, loop.lowerBound + 0.4)
                } else {
                    model.seek(time)
                }
            }.onEnded { _ in loopEdge = nil })
            .task(id: subject(size)) { await redraw(subject(size)) }
        }
        .accessibilityRepresentation { SpokenPosition() }
    }

    private func played(_ time: Double) -> Double { min(1, max(0, time / max(1, model.song.duration))) }

    private func caption(at time: Double) -> String {
        let chord = model.song.analysis.chord(at: time)?.name(in: model.song.analysis.key)
        let bar = model.song.tempo.position(at: time).bar + 1
        return [tr("Bar %@", "\(bar)"), chord].compactMap { $0 }.joined(separator: "  ")
    }

    /// Everything the picture of the piece depends on.
    private struct Subject: Equatable { var size: CGSize, song: UUID, palette: Palette, trackColors: [Int: String], hidden: Set<Int>, lead: Int? }
    private func subject(_ size: CGSize) -> Subject {
        Subject(size: size, song: model.song.id, palette: model.look.palette,
                trackColors: model.look.colorsTracks(of: model.song.tracks.count) ? Dictionary(uniqueKeysWithValues: model.song.tracks.map { ($0.id, model.trackColor($0.id)) }) : [:],
                hidden: model.hiddenTracks, lead: model.leadTrack)
    }

    /// Drawn aside, because a piece can have a million notes. A newer change calls off an older one.
    private func redraw(_ subject: Subject) async {
        guard subject.size.width > 10 else { return }
        func color(_ hex: String) -> CGColor { NSColor(Color(hex: hex)).cgColor }
        let picture = await StripArt.draw(model.song, lead: model.leadNotes, hidden: subject.hidden, ink: color(subject.palette.ink), accent: color(subject.palette.accent),
                                          trackColors: subject.trackColors.mapValues(color), size: subject.size)
        if !Task.isCancelled { art = picture }
    }
}

enum StripArt {
    static func y(_ pitch: Double, range: ClosedRange<Int>, height: CGFloat) -> CGFloat {
        let t = (pitch - Double(range.lowerBound)) / Double(max(1, range.count - 1))
        return height * 0.92 - CGFloat(min(1, max(0, t))) * height * 0.84
    }

    static func draw(_ song: Song, lead: [Int], hidden: Set<Int>, ink: CGColor, accent: CGColor, trackColors: [Int: CGColor], size: CGSize) async -> CGImage? {
        let scale: CGFloat = 2
        guard let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: 0, y: -size.height)
        let duration = max(1, song.duration), range = song.pitchRange
        let leading = Set(lead)
        func bar(_ note: Note, _ thickness: CGFloat) -> CGRect {
            CGRect(x: note.start / duration * size.width, y: y(Double(note.pitch), range: range, height: size.height) - thickness / 2,
                   width: max(1, note.duration / duration * size.width - 0.5), height: thickness)
        }
        let strength: CGFloat = trackColors.isEmpty ? 0.42 : 0.6
        let faint = trackColors.mapValues { $0.copy(alpha: strength)! }, faintInk = ink.copy(alpha: strength)!
        for (index, note) in song.notes.enumerated() where song.isPitched(note) && !leading.contains(note.id) && !hidden.contains(note.track) {
            if index % 4096 == 0, Task.isCancelled { return nil }
            context.setFillColor(faint[note.track] ?? faintInk)
            context.fill(bar(note, 1))
        }
        for index in lead where !hidden.contains(song.notes[index].track) {
            context.setFillColor(trackColors[song.notes[index].track] ?? accent)
            context.fill(bar(song.notes[index], 2))
        }
        return context.makeImage()
    }
}
