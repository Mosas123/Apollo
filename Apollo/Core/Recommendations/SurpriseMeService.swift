import Foundation

/// "Surprise me": when the listener can't decide, pick something for them.
/// Mirrors the Surprise Me algorithm of the reference project: build a taste
/// profile, score candidates by affinity, keep a shortlist and pick at random
/// from it (so it varies), excluding what was just offered.
@MainActor
enum SurpriseMeService {
    /// A longer queue for a "Surprise me" session, built by the brain's
    /// engine from two sources: the AI's picks (when configured) and
    /// stations around what's playing (or the listener's top and liked
    /// songs). Songs both agree on rise. Never just replays the user's
    /// library; blocks, the memory against repetition and variety rules
    /// apply.
    static func musicQueue(
        seedVideoId: String?,
        excluding: String? = nil,
        refreshAI: Bool = false,
        shelf: BrainShelf = .surprise
    ) async -> [SongItem] {
        var sources: [BrainSource] = []

        // 1) AI picks, fresh on refill so it keeps learning from the profile.
        if AIProviderClient.configured() != nil {
            let picks = await ForYouService.musicSongs(force: refreshAI)
            if !picks.isEmpty {
                sources.append(.songs(picks, ring: .near, vibe: 0.8))
            }
        }

        // 2) Apollo stations around the seeds.
        let seeds = await stationSeeds(preferred: seedVideoId, excluding: excluding)
        if !seeds.isEmpty {
            sources.append(.seeds(seeds))
        }

        var objective = BrainObjective.surprise
        objective.shelf = shelf
        var items = await Brain.recommend(objective, sources: sources)

        // 3) Last resort: songs by the listener's learned artists and genres.
        if items.count < 8 {
            let taste = await tasteSongs()
            if !taste.isEmpty {
                items = await Brain.recommend(objective, sources: sources + [.songs(taste, ring: .anchor, vibe: 0.6)])
            }
        }
        return items.filter { $0.videoId != excluding && $0.videoId != seedVideoId }
    }

    /// Songs by the listener's learned artists and genres, from search.
    private static func tasteSongs() async -> [SongItem] {
        let queries = TasteProfileStore.shared.topArtists(limit: 4) + TasteProfileStore.shared.topGenres(limit: 2)
        var songs: [SongItem] = []
        var seen = Set<String>()
        guard let catalogue = DeezerNativeTransport.sharedCatalogue,
              let window = try? DeezerPageWindow(limit:10) else { return [] }
        for query in queries {
            guard !Task.isCancelled else { break }
            guard case .tracks(let page) = try? await catalogue.search(.track,query:query,window:window) else { continue }
            let found = page.items.compactMap { try? DeezerCatalogueUIMapper.song(from:DeezerApolloMapper.track($0)) }
            for song in found where seen.insert(song.videoId).inserted {
                songs.append(song)
            }
            if songs.count >= 15 { break }
        }
        return songs
    }

    /// Top-played and liked songs act as station seeds (not as the queue itself).
    private static func stationSeeds(preferred: String?, excluding: String?) async -> [SongItem] {
        var seeds: [SongItem] = []
        var seen = Set<String>()

        if let preferred {
            let current = NowPlaying.shared.queueSongs.first {
                $0.videoId == preferred || $0.catalogID == preferred
            }
            if let current, seen.insert(current.videoId).inserted {
                seeds.append(current)
            } else if let entity = try? await DatabaseService.shared.fetchOne(SongEntity.self, key: preferred),
                      seen.insert(entity.id).inserted {
                seeds.append(SongItem(entity: entity))
            }
        }

        if seeds.count < 2 {
            let top = (try? await DatabaseService.shared.fetchTopSongs(limit: 10)) ?? []
            for entity in top.shuffled() where entity.id != excluding && seen.insert(entity.id).inserted {
                seeds.append(SongItem(entity: entity))
                if seeds.count >= 2 { break }
            }
        }

        if seeds.count < 2 {
            let liked = (try? await DatabaseService.shared.fetchAllLikedSongs()) ?? []
            for entity in liked.shuffled() where entity.id != excluding && seen.insert(entity.id).inserted {
                seeds.append(SongItem(entity: entity))
                if seeds.count >= 2 { break }
            }
        }

        return Array(seeds.prefix(2))
    }

    /// All episodes available in the current sections, deduped.
    static func episodes(from sections: [HomeSection]) -> [SongItem] {
        var seen = Set<String>()
        return sections.flatMap(\.items).compactMap { item -> SongItem? in
            guard case .episode(let episode) = item else { return nil }
            guard seen.insert(episode.videoId).inserted else { return nil }
            return episode.toSongItem()
        }
    }

    static func audiobook(from sections: [HomeSection]) -> AlbumItem? {
        let books = sections.flatMap(\.items).compactMap { item -> AlbumItem? in
            if case .album(let album) = item, album.isAudiobook { return album }
            return nil
        }
        return books.randomElement()
    }
}
