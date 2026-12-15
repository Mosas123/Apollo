import Foundation

/// AI recommendations: the model suggests from the listener's profile and each
/// music suggestion is validated against the canonical Deezer catalogue before
/// it's shown. Two separate shelves:
/// songs ("For You") and new artists ("Artistas para ti"). Cached, built lazily.
@MainActor
enum ForYouService {
    private static var cachedSongs: (date: Date, songs: [SongItem])?
    private static var cachedArtists: (date: Date, artists: [ArtistItem])?
    private static var cachedPodcasts: (date: Date, items: [YTItem])?
    private struct ListenerProfile {
        let artists: [String]
        let liked: [String]
        let genres: [String]
    }

    private static var cachedProfile: (date: Date, profile: ListenerProfile)?
    private static let profileTTL: TimeInterval = 60
    private static let ttl: TimeInterval = 60 * 60 * 6

    // MARK: - Songs

    static func musicSongs(force: Bool = false) async -> [SongItem] {
        guard DeezerNativeTransport.sharedCatalogue != nil else { return [] }
        if !force, let cached = cachedSongs, Date().timeIntervalSince(cached.date) < ttl {
            return cached.songs
        }
        guard let client = AIProviderClient.configured() else {
            return cachedSongs?.songs ?? []
        }

        let profile = await loadProfile()
        guard !profile.artists.isEmpty || !profile.liked.isEmpty else {
            return cachedSongs?.songs ?? []
        }

        let genreNote = profile.genres.isEmpty ? "" : " Genres they enjoy: \(profile.genres.joined(separator: ", "))."
        let prompt = """
        You are a music recommendation engine. The listener follows these artists: \
        \(profile.artists.joined(separator: ", ")).\(genreNote) Their liked songs: \(profile.liked.joined(separator: "; ")).
        Recommend 20 songs they likely haven't heard, mixing familiar artists with closely related ones.
        Reply ONLY with a JSON array of objects: [{"artist":"...","title":"..."}]. No prose.
        """

        guard let text = try? await client.complete(prompt),
              let suggestions = parseSuggestions(text), !suggestions.isEmpty else {
            return cachedSongs?.songs ?? []
        }

        var songs: [SongItem] = []
        var seen = Set<String>()
        let batchSize = 1
        var start = 0
        while start < min(suggestions.count,20), songs.count < 15, !Task.isCancelled {
            let end = min(start + batchSize, min(suggestions.count,20))
            let batch = suggestions[start..<end]
            let resolved = await withTaskGroup(of: SongItem?.self) { group -> [SongItem] in
                for suggestion in batch {
                    let artist = suggestion.artist
                    let title = suggestion.title
                    group.addTask { await resolveSuggestion(artist: artist, title: title) }
                }
                var out: [SongItem] = []
                for await song in group {
                    if let song { out.append(song) }
                }
                return out
            }
            for song in resolved {
                guard seen.insert(song.videoId).inserted else { continue }
                songs.append(song)
                if songs.count >= 15 { break }
            }
            start = end
        }

        if !songs.isEmpty {
            cachedSongs = (Date(), songs)
            return songs
        }
        return cachedSongs?.songs ?? []
    }

    // MARK: - Artists

    static func artists(force: Bool = false) async -> [ArtistItem] {
        guard DeezerNativeTransport.sharedCatalogue != nil else { return [] }
        if !force, let cached = cachedArtists, Date().timeIntervalSince(cached.date) < ttl {
            return cached.artists
        }
        guard let client = AIProviderClient.configured() else {
            return cachedArtists?.artists ?? []
        }

        let profile = await loadProfile()
        guard !profile.artists.isEmpty || !profile.liked.isEmpty else {
            return cachedArtists?.artists ?? []
        }
        let known = Set(profile.artists.map { $0.lowercased() })

        let genreNote = profile.genres.isEmpty ? "" : " Genres they enjoy: \(profile.genres.joined(separator: ", "))."
        let prompt = """
        You are a music discovery engine. The listener follows: \(profile.artists.joined(separator: ", ")).\(genreNote) \
        Their liked songs: \(profile.liked.joined(separator: "; ")).
        Suggest 12 artists they would likely enjoy but probably do NOT know yet \
        (avoid these: \(profile.artists.joined(separator: ", "))).
        Reply ONLY with a JSON array of artist names: ["Artist", ...]. No prose.
        """

        guard let text = try? await client.complete(prompt),
              let names = parseNames(text), !names.isEmpty else {
            return cachedArtists?.artists ?? []
        }

        // Use the shared catalogue admission budget, without parallel bursts.
        var resolved: [ArtistItem] = []
        var seen = Set<String>()
        let pending = names.filter { !known.contains($0.lowercased()) }
        let batchSize = 1
        var start = 0
        while start < min(pending.count,12), resolved.count < 10, !Task.isCancelled {
            let end = min(start + batchSize, min(pending.count,12))
            let batch = pending[start..<end]
            let results = await withTaskGroup(of: ArtistItem?.self) { group -> [ArtistItem] in
                for name in batch {
                    group.addTask { await resolveArtist(name) }
                }
                var out: [ArtistItem] = []
                for await artist in group { if let artist { out.append(artist) } }
                return out
            }
            for artist in results {
                if seen.insert(artist.name.lowercased()).inserted {
                    resolved.append(artist)
                    if resolved.count >= 10 { break }
                }
            }
            start = end
        }

        if !resolved.isEmpty {
            cachedArtists = (Date(), resolved)
            return resolved
        }
        return cachedArtists?.artists ?? []
    }

    // MARK: - Podcasts

    static func podcasts(force: Bool = false) async -> [YTItem] {
        if !force, let cached = cachedPodcasts, Date().timeIntervalSince(cached.date) < ttl {
            return cached.items
        }
        guard let client = AIProviderClient.configured() else {
            return cachedPodcasts?.items ?? []
        }

        let profile = await loadProfile()
        guard !profile.artists.isEmpty || !profile.liked.isEmpty else {
            return cachedPodcasts?.items ?? []
        }

        let genreNote = profile.genres.isEmpty ? "" : " Genres they enjoy: \(profile.genres.joined(separator: ", "))."
        let prompt = """
        You are a podcast discovery engine. The listener follows: \(profile.artists.prefix(6).joined(separator: ", ")).\(genreNote)
        Suggest 10 podcasts they might enjoy, spanning their interests. Reply ONLY with a JSON array of podcast names: ["Podcast", ...]. No prose.
        """

        guard let text = try? await client.complete(prompt),
              let names = parseNames(text), !names.isEmpty else {
            return cachedPodcasts?.items ?? []
        }

        // Resolve in small concurrent batches instead of one search per name
        // serially.
        var items: [YTItem] = []
        var seen = Set<String>()
        let batchSize = 4
        var start = 0
        while start < names.count, items.count < 8 {
            let end = min(start + batchSize, names.count)
            let batch = names[start..<end]
            let results = await withTaskGroup(of: EpisodeItem?.self) { group -> [EpisodeItem] in
                for name in batch {
                    group.addTask { await resolvePodcastEpisode(name) }
                }
                var out: [EpisodeItem] = []
                for await episode in group { if let episode { out.append(episode) } }
                return out
            }
            for episode in results {
                if seen.insert(episode.videoId).inserted {
                    items.append(.episode(episode))
                    if items.count >= 8 { break }
                }
            }
            start = end
        }

        if !items.isEmpty {
            cachedPodcasts = (Date(), items)
            return items
        }
        return cachedPodcasts?.items ?? []
    }

    // MARK: - Helpers

    private static func resolvePodcastEpisode(_ name: String) async -> EpisodeItem? {
        guard !name.isEmpty, let raw = try? await SearchService.shared.search(query: name) else { return nil }
        return SearchParser.parseSearchResults(from: raw)
            .flatMap(\.items)
            .compactMap { item -> EpisodeItem? in
                if case .episode(let episode) = item { return episode }
                return nil
            }
            .first
    }

    private static func resolveArtist(_ name: String) async -> ArtistItem? {
        guard !name.isEmpty, !Task.isCancelled,
              let catalogue = DeezerNativeTransport.sharedCatalogue,
              let window = try? DeezerPageWindow(limit:20),
              let id = try? await catalogue.resolveRadioArtist(name:name,window:window),
              case .artist(let artist) = try? await catalogue.detail(.artist,id:id)
        else { return nil }
        return try? DeezerCatalogueUIMapper.artist(from:.init(id:DeezerApolloMapper.id(.artist,id),
            name:artist.name,artworkURL:DeezerApolloMapper.artwork(artist.pictureXL)))
    }

    private static func loadProfile() async -> ListenerProfile {
        if let cached = cachedProfile, Date().timeIntervalSince(cached.date) < profileTTL {
            return cached.profile
        }
        var artists = (try? await DatabaseService.shared.fetchArtists(limit: 12))?.map(\.name) ?? []
        for artist in TasteProfileStore.shared.topArtists(limit: 8) where !artists.contains(artist) {
            artists.append(artist)
        }
        let liked = (try? await DatabaseService.shared.fetchAllLikedSongs())?
            .prefix(20)
            .map { "\($0.title) — \($0.artistName ?? "")" } ?? []
        let profile = ListenerProfile(
            artists: artists,
            liked: liked,
            genres: TasteProfileStore.shared.topGenres(limit: 5)
        )
        cachedProfile = (Date(), profile)
        return profile
    }

    private static func resolveSuggestion(artist: String, title: String) async -> SongItem? {
        let query = "\(artist) \(title)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !Task.isCancelled,
              let catalogue = DeezerNativeTransport.sharedCatalogue,
              let window = try? DeezerPageWindow(limit:10),
              case .tracks(let page) = try? await catalogue.search(.track,query:query,window:window)
        else { return nil }
        let matches = page.items.map(DeezerApolloMapper.track).filter {
            TextMatch.normalize($0.title) == TextMatch.normalize(title) &&
            $0.artists.contains { TextMatch.normalizeArtist($0.name) == TextMatch.normalizeArtist(artist) }
        }
        guard matches.count == 1, let match = matches.first else { return nil }
        return try? DeezerCatalogueUIMapper.song(from:match)
    }

    private static func parseSuggestions(_ text: String) -> [(artist: String, title: String)]? {
        guard let jsonText = extractArray(from: text),
              let data = jsonText.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }
        return array.compactMap { object in
            guard let artist = object["artist"] as? String,
                  let title = object["title"] as? String else { return nil }
            let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanArtist.isEmpty, !cleanTitle.isEmpty else { return nil }
            return (cleanArtist, cleanTitle)
        }
    }

    private static func parseNames(_ text: String) -> [String]? {
        guard let jsonText = extractArray(from: text),
              let data = jsonText.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [String] else {
            return nil
        }
        return array
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func extractArray(from text: String) -> String? {
        guard let start = text.firstIndex(of: "["),
              let end = text.lastIndex(of: "]"),
              start < end else { return nil }
        return String(text[start...end])
    }
}
