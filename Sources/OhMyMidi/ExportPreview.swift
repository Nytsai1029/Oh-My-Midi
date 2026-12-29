import OMMCore
import OMMRender
import SwiftUI

/// Small pictures of what an export will hold, in its own shape. While a movie is made they show how far it is.
@Observable final class ExportPreview {
    private struct Subject: Equatable {
        var song: Song, look: Look, hidden: Set<Int>, lead: Int?, settings: ExportSettings, time: Double
        static func == (a: Subject, b: Subject) -> Bool {
            a.time == b.time && a.song.id == b.song.id && a.look == b.look && a.hidden == b.hidden && a.lead == b.lead && a.settings.shape == b.settings.shape && a.settings.isTransparent == b.settings.isTransparent
        }
        /// Whether the notes have to be coloured anew.
        func sharesNotes(with other: Subject) -> Bool {
            var mine = look
            mine.words = other.look.words; mine.backdrop = other.look.backdrop; mine.camera = other.look.camera
            return song.id == other.song.id && mine == other.look && hidden == other.hidden && lead == other.lead
        }
    }

    static let area = CGSize(width: Metric.panel - 32, height: 160)
    private(set) var image: CGImage?
    @ObservationIgnored private let queue = DispatchQueue(label: "export.preview", qos: .userInitiated)
    // Used only on the queue.
    @ObservationIgnored private var notes: (subject: Subject, field: SongField)?
    @ObservationIgnored private var still: StillRenderer?

    static func size(_ shape: (width: Int, height: Int)) -> CGSize {
        let share = min(area.width / CGFloat(shape.width), area.height / CGFloat(shape.height))
        return CGSize(width: CGFloat(shape.width) * share, height: CGFloat(shape.height) * share)
    }

    /// Draws whenever something changed and the last picture is done, so slow looks simply get fewer.
    func follow(_ model: AppModel) async {
        var shown: Subject?
        while !Task.isCancelled {
            let subject = Self.subject(model), isExporting = model.exporter.progress != nil
            if let subject, subject != shown {
                let ink = isExporting ? nil : model.shownInk()
                let picture = await withCheckedContinuation { done in queue.async { done.resume(returning: self.draw(subject, ink)) } }
                shown = subject
                if !Task.isCancelled { image = picture }
            }
            try? await Task.sleep(for: .milliseconds(isExporting ? 800 : 100))
        }
    }

    private static func subject(_ model: AppModel) -> Subject? {
        if let progress = model.exporter.progress, let job = model.exporter.job {
            return Subject(song: job.song, look: job.look, hidden: job.hidden, lead: job.leadTrack, settings: job.settings, time: job.range.lowerBound + progress * (job.range.upperBound - job.range.lowerBound))
        }
        guard !model.isLive else { return nil }
        return Subject(song: model.song, look: model.look, hidden: model.hiddenTracks, lead: model.leadTrack, settings: model.exportSettings, time: model.clock.time)
    }

    private func draw(_ subject: Subject, _ ink: MTLTexture?) -> CGImage {
        let size = Self.size(subject.settings.size), width = Int(size.width) * 2, height = Int(size.height) * 2
        let field: SongField
        if let notes, notes.subject.sharesNotes(with: subject) { field = notes.field } else {
            field = SongField(device: RenderContext.shared.device, song: subject.song)
            field.setLead(track: subject.lead)
            field.recolor(subject.look, hidden: subject.hidden)
            notes = (subject, field)
        }
        if still?.width != width || still?.height != height { still = StillRenderer(width: width, height: height) }
        var input = FrameInput(field: field, look: subject.look, time: subject.time, dt: 1.0 / 60, wall: subject.time)
        input.scale = Float(min(width, height)) / 900
        input.transparent = subject.settings.isTransparent
        input.title = subject.song.shownTitle
        input.composer = subject.song.shownComposer
        input.lyric = subject.song.lyricLines.last { $0.start <= subject.time && subject.time < $0.end }
        input.ink = ink
        return still!.image(input)
    }
}

/// Stands for what will be see-through.
struct Checkers: View {
    @Environment(\.theme) private var theme
    var body: some View {
        Canvas { context, size in
            for y in 0...Int(size.height / 8) { for x in 0...Int(size.width / 8) where (x + y) % 2 == 0 { context.fill(Path(CGRect(x: x * 8, y: y * 8, width: 8, height: 8)), with: .color(theme.ink.opacity(0.10))) } }
        }
    }
}
