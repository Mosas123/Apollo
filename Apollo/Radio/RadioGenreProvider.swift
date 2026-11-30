import Foundation

/// Apple's per-song genre, cached on disk. Uses the same iTunes search the
/// catalogue enrichment uses, with a small budget per run because that
/// service is rate limited.
actor RadioGenreProvider {
    static let shared = RadioGenreProvider()

    private static let ttl: TimeInterval = 30 * 24 * 60 * 60
    private let apple = AppleCatalogClient()
    private var memory: [String: String] = [:]
    private var misses = Set<String>()

    /// `allowNetwork` false only reads what is already known.
    func genre(for song: SongItem, allowNetwork: Bool) async -> String? {
        let songKey = RadioKeys.key(song)
        guard !songKey.isEmpty else { return nil }
        if let known = memory[songKey] { return known }
        let cacheKey = "genre.\(songKey)"
        if let cached = await RadioDiscoveryCache.shared.load(String.self, for: cacheKey) {
            memory[songKey] = cached
            return cached
        }
        guard allowNetwork, !misses.contains(songKey) else { return nil }

        let artist = song.artists.first?.name ?? ""
        let term = [song.title, artist].filter { !$0.isEmpty }.joined(separator: " ")
        let items = (try? await apple.search(term: term, entity: .song, limit: 5)) ?? []
        guard let genre = Self.bestMatch(for: song, artist: artist, in: items)?.genre,
              RadioGenrePolicy.normalize(genre) != nil else {
            misses.insert(songKey)
            return nil
        }
        memory[songKey] = genre
        await RadioDiscoveryCache.shared.store(genre, for: cacheKey, ttl: Self.ttl)
        return genre
    }

    private static func bestMatch(
        for song: SongItem,
        artist: String,
        in items: [AppleCatalogItem]
    ) -> AppleCatalogItem? {
        let wantedTitle = TextMatch.normalizeTitle(song.title)
        let wantedArtist = TextMatch.normalizeArtist(artist)
        guard !wantedTitle.isEmpty else { return nil }
        return items.first { item in
            let title = TextMatch.normalizeTitle(item.title)
            guard title == wantedTitle || title.contains(wantedTitle) else { return false }
            if !wantedArtist.isEmpty, let name = item.artistName {
                let normalized = TextMatch.normalizeArtist(name)
                guard normalized == wantedArtist || normalized.contains(wantedArtist) else { return false }
            }
            if song.duration > 0, let duration = item.durationMS, duration > 0 {
                guard abs(duration - song.duration * 1000) <= 20_000 else { return false }
            }
            return true
        }
    }
}
