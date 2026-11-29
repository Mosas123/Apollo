import Foundation

/// Queue-level guardrails applied after candidates leave the station engine.
/// This is what prevents three identical artists in a row even when the ranker
/// likes them.
enum RadioSequencePolicy {
    static let consecutiveLimit = 2
    static let windowSize = 10

    static func maxPerWindow(variety: Double) -> Int {
        // Balanced radio is strict by default; only the explicit low-variety
        // end allows a third appearance in a 10-track window.
        variety >= 0.35 ? 2 : 3
    }

    static func filter(
        _ candidates: [SongItem],
        against history: [SongItem],
        variety: Double,
        energyOverride: Bool,
        minArtistGap: Int = 0
    ) -> [SongItem] {
        var accepted: [SongItem] = []
        for candidate in candidates {
            guard allows(
                candidate,
                in: history + accepted,
                variety: variety,
                energyOverride: energyOverride,
                minArtistGap: minArtistGap
            ) else { continue }
            accepted.append(candidate)
        }
        return accepted
    }

    private static func allows(
        _ candidate: SongItem,
        in history: [SongItem],
        variety: Double,
        energyOverride: Bool,
        minArtistGap: Int = 0
    ) -> Bool {
        let artist = artistKey(candidate)
        if !artist.isEmpty {
            let recent = history.suffix(consecutiveLimit)
            if recent.count == consecutiveLimit,
               recent.allSatisfy({ artistKey($0) == artist }) {
                return false
            }
            let window = history.suffix(windowSize)
            let count = window.filter { artistKey($0) == artist }.count
            if count >= maxPerWindow(variety: variety) { return false }
            if minArtistGap > 0,
               let last = history.lastIndex(where: { artistKey($0) == artist }),
               history.count - 1 - last < minArtistGap {
                return false
            }
        }

        if !energyOverride,
           let previous = history.last,
           mood(previous) != .neutral,
           mood(candidate) != .neutral,
           mood(previous) != mood(candidate) {
            return false
        }
        return true
    }

    static func artistKey(_ song: SongItem) -> String {
        TextMatch.normalizeArtist(song.artists.first?.name ?? "")
    }

    static func mood(_ song: SongItem) -> RadioMood {
        let reason = song.stationReason?.lowercased() ?? ""
        if reason.contains("party") || reason.contains("energetic") { return .energetic }
        if reason.contains("romance") || reason.contains("romantic") { return .calm }
        return .neutral
    }
}
