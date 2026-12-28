import Foundation

/// Decides which notes the ear follows: the most melodic track in each passage, and the top line of that track.
enum MelodyFinder {
    static func find(in song: Song, track chosen: Int?) -> [Int] {
        let melodic = song.notes.filter(song.isPitched)
        guard !melodic.isEmpty else { return [] }
        if song.isOnlyDrums {
            // Kick and snare carry a beat; cymbals only fill it in.
            let backbone = melodic.filter { (35...40).contains($0.pitch) }
            return topLine(backbone.isEmpty ? melodic : backbone)
        }
        if let chosen { return topLine(melodic.filter { $0.track == chosen }) }
        let tracks = Song.byTrack(melodic)
        guard tracks.count > 1 else { return topLine(melodic) }

        let scores = Dictionary(uniqueKeysWithValues: tracks.map { id, members in
            (id, score(members.map { melodic[Int($0)] }, name: song.tracks.first { $0.id == id }?.name ?? ""))
        })
        // A passage is long enough to hold a phrase, so the lead does not flicker between parts.
        let passage = max(3.0, song.duration / 400)
        var result: [Note] = []
        var current: Int?
        var rest = melodic[...]
        while let first = rest.first {
            let index = Int(first.start / passage)
            let chunk = rest.prefix { Int($0.start / passage) == index }
            rest = rest[chunk.endIndex...]
            let best = Set(chunk.lazy.map(\.track)).max { a, b in
                (scores[a]! + (a == current ? 0.8 : 0), b) < (scores[b]! + (b == current ? 0.8 : 0), a)
            }!
            current = best
            result += chunk.lazy.filter { $0.track == best }
        }
        return topLine(result)
    }

    private static func score(_ notes: [Note], name: String) -> Double {
        let name = name.lowercased()
        var score = 0.0
        if ["melod", "lead", "vocal", "voice", "solo", "sing", "旋律", "主"].contains(where: name.contains) { score += 3 }
        if ["bass", "pad", "drum", "chord", "harmon", "counter", "accomp"].contains(where: name.contains) { score -= 2.5 }
        let mean = notes.reduce(0.0) { $0 + Double($1.pitch) } / Double(notes.count)
        score += min(2.2, max(-1.5, (mean - 60) / 12))
        score += notes.reduce(0.0) { $0 + Double($1.velocity) } / Double(notes.count) / 127 * 1.5
        var stacked = 0
        for (a, b) in zip(notes, notes.dropFirst()) where b.start - a.start < 0.03 { stacked += 1 }
        score -= Double(stacked) / Double(notes.count) * 2.5
        let span = max(1, notes[notes.count - 1].start - notes[0].start)
        score -= max(0, Double(notes.count) / span - 5) * 0.25
        return score
    }

    /// Keeps the highest note of each onset, and drops inner notes struck under a higher one that is still held.
    private static func topLine(_ notes: [Note]) -> [Int] {
        var line: [Note] = []
        // Recent high point. Notes far below it are accompaniment even when nothing higher is held.
        var crest = 0.0, crestTime = 0.0
        for note in order(notes.count, start: { notes[$0].start }, rank: { 127 - notes[$0].pitch }).lazy.map({ notes[Int($0)] }) {
            let height = Double(note.pitch)
            crest = max(height, crest - max(0, note.start - crestTime - 1.2) * 4)
            if height >= crest { crestTime = note.start }
            guard let last = line.last else { line.append(note); continue }
            if height < crest - 10 { continue }
            if note.start - last.start < 0.035 {
                if note.pitch > last.pitch { line[line.count - 1] = note }
            } else if note.pitch >= last.pitch || last.end - note.start < 0.06 || Int(last.pitch) - Int(note.pitch) < 5 {
                line.append(note)
            }
        }
        return line.map(\.id)
    }
}
