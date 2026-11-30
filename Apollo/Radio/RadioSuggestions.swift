import Foundation

/// One-off "songs like this one" lists built with the radio engine, without
/// starting a station: "Similar to this song", Surprise me and Daily Discover.
enum RadioSuggestions {
    /// Up to `limit` songs close to `song`, spread across artists. `quick`
    /// builds a smaller pool (Spotify only) for background sections.
    static func similarSongs(to song: SongItem, limit: Int, quick: Bool = false) async -> [SongItem] {
        let builder = RadioPoolBuilder(seed: song, allowExplicit: !ExplicitContentPolicy.hidesExplicit)
        let pool = await builder.build(quick: quick)
        // Blocked artists (also as guests) and songs never show up.
        let blocks = await MainActor.run { BrainBlockStore.shared.blocks }
        let allowed = blocks.isEmpty ? pool.candidates : pool.candidates.filter { candidate in
            let songKeys = pool.songs[candidate.key].map(BrainFatigueStore.keys(for:)) ?? [candidate.key]
            return !blocks.blocks(artistKeys: candidate.artistKeys, songKeys: songKeys)
        }
        var picker = RadioPicker(tuning: RadioTuning(discovery: .balanced, variety: .varied))
        picker.artistHistory = [RadioKeys.artistKeys(song)]
        picker.used = [RadioKeys.key(song)]
        var generator = SystemRandomNumberGenerator()
        return picker.pick(limit, from: allowed, using: &generator).compactMap { pool.songs[$0.key] }
    }
}
