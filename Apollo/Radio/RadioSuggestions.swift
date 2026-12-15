import Foundation

/// One-off "songs like this one" lists, without starting a station:
/// "Similar to this song" and Surprise me's stations. Built by the brain's
/// engine (`Brain.recommend`), so blocks and variety rules apply.
enum RadioSuggestions {
    /// Up to `limit` songs close to `song`, spread across artists. `quick`
    /// builds a smaller pool (primary catalogue only) for background sections.
    static func similarSongs(to song: SongItem, limit: Int, quick: Bool = false) async -> [SongItem] {
        await Brain.recommend(.similar(limit: limit), seeds: [song], quick: quick)
    }
}
