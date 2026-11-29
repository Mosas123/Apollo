import Foundation

/// Apollo's own station engine. It builds a seed-based queue from Spotify's
/// catalogue, ranks it with local taste and diversifies the result. Audio is
/// resolved later by the normal playback pipeline.
actor StationService {
    static let shared = StationService()

    private struct Seed {
        let artistID: String
        let albumID: String?
        let trackID: String?
    }

    private typealias ScoredCandidate = (
        SongItem, Double, String, String, String, RadioFeatureVector, String, StationIntent
    )

    private struct Candidate {
        let song: SongItem
        let base: Double
        let popularity: Double
        let group: Group
        var reason: String = ""
        let intent: StationIntent
    }

    private enum Group {
        case seedTop
        case album
        case related
        case search

        var base: Double {
            switch self {
            case .seedTop: return 1.0
            case .album: return 0.9
            case .related: return 0.8
            case .search: return 0.4
            }
        }

        var label: String {
            switch self {
            case .seedTop: return "artist"
            case .album: return "album"
            case .related: return "related"
            case .search: return "search"
            }
        }
    }

    private let source = SpotifyStationSource()
    private let taste = RadioTasteStore.shared
    private let musicBrainz = MusicBrainzClient()
    private let embeddings = CatalogEmbeddingStore.shared
    private let learning = RadioLearningStore.shared
    private let bandit = RadioBanditStore.shared
    private var cache: [String: (songs: [SongItem], at: Date)] = [:]
    private let ttl: TimeInterval = 10 * 60

    func radio(for song: SongItem, options: RadioOptions) async -> [SongItem] {
        let key = cacheKey(song: song, options: options)
        if let cached = cache[key], Date().timeIntervalSince(cached.at) < ttl {
            return cached.songs
        }

        let startedAt = Date()
        var candidates: [Candidate] = []
        if let seed = await resolveSeed(song) {
            let artistName = song.artists.first?.name ?? ""
            if let mbid = await musicBrainz.artistMBID(name: artistName) {
                Task { await ListenBrainzClient.shared.prefetch(mbid: mbid) }
            }
            candidates = await candidatePool(seed: seed, seedSong: song, options: options)
        }

        let candidateCount = candidates.count
        var sourceMix: [String: Int] = [:]
        for candidate in candidates {
            sourceMix[candidate.group.label, default: 0] += 1
        }

        var ranked = await rank(candidates, seedSong: song, options: options)
        if ranked.isEmpty {
            ranked = await fallbackSearch(song: song, options: options)
        }

        let artistCounts = Dictionary(
            grouping: ranked.compactMap { $0.artists.first?.name },
            by: { TextMatch.normalizeArtist($0) }
        ).mapValues(\.count)
        let albumNames = Set(ranked.compactMap { $0.album.map(TextMatch.normalizeTitle) })

        let metric = RadioStationMetric(
            id: UUID(),
            date: Date(),
            seedTitle: song.title,
            style: options.style.rawValue,
            candidateCount: candidateCount,
            selectedCount: ranked.count,
            uniqueArtists: artistCounts.count,
            uniqueAlbums: albumNames.count,
            maxArtistRepeat: artistCounts.values.max() ?? 0,
            sourceMix: sourceMix,
            latencyMS: Int(Date().timeIntervalSince(startedAt) * 1000)
        )
        await RadioMetricsStore.shared.record(metric)

        cache[key] = (ranked, Date())
        return ranked
    }

    // MARK: - Seed

    private func resolveSeed(_ song: SongItem) async -> Seed? {
        var trackID: String?
        if let catalog = song.catalogID, catalog.hasPrefix("spotify:track:") {
            trackID = SpotifyCatalogID.rawID(catalog)
        } else if song.videoId.hasPrefix("spotify:track:") {
            trackID = SpotifyCatalogID.rawID(song.videoId)
        }

        var albumID: String?
        if let album = song.albumId, album.hasPrefix("spotify:album:") {
            albumID = SpotifyCatalogID.rawID(album)
        }

        var artistID: String?
        if let artist = song.artists.first(where: { $0.id?.hasPrefix("spotify:artist:") == true }),
           let id = artist.id {
            artistID = SpotifyCatalogID.rawID(id)
        }

        if artistID == nil {
            let artistName = song.artists.first?.name ?? ""
            let query = [song.title, artistName].filter { !$0.isEmpty }.joined(separator: " ")
            if !query.isEmpty,
               let results = try? await SpotifyCatalogProvider().search(query, limit: 5) {
                let wanted = TextMatch.normalizeArtist(artistName)
                if !wanted.isEmpty,
                   let exact = results.artists.first(where: { TextMatch.normalizeArtist($0.name) == wanted }) {
                    artistID = exact.id
                } else if let track = results.tracks.first {
                    artistID = track.artists.first?.id
                    albumID = track.album?.id
                    if trackID == nil { trackID = track.id }
                } else if let artist = results.artists.first {
                    artistID = artist.id
                }
            }
        }

        guard let artistID, !artistID.isEmpty else { return nil }
        return Seed(artistID: artistID, albumID: albumID, trackID: trackID)
    }

    // MARK: - Candidates

    private func candidatePool(seed: Seed, seedSong: SongItem, options: RadioOptions) async -> [Candidate] {
        guard let snapshot = try? await source.snapshot(artistID: seed.artistID) else { return [] }

        var candidates: [Candidate] = []
        let style = options.style

        let seedTopLimit = style == .variety ? 6 : 10
        let seedTopBase = style == .variety ? 0.75 : 1.0
        let top = snapshot.topTracks.enumerated()
        for (index, song) in top.prefix(seedTopLimit) {
            if style == .deepCuts, index < 2 { continue }
            candidates.append(Candidate(
                song: song,
                base: seedTopBase,
                popularity: popularity(index: index, count: max(snapshot.topTracks.count, 1)),
                group: .seedTop,
                reason: "More from \(snapshot.artist.name)",
                intent: .familiar
            ))
        }

        if let albumID = seed.albumID,
           let album = try? await SpotifyDetailService.shared.albumDetail(id: albumID) {
            let albumBase = style == .variety ? 0.45 : (style == .deepCuts ? 1.0 : 0.9)
            for (index, song) in album.songs.prefix(15).enumerated() {
                candidates.append(Candidate(
                    song: song,
                    base: albumBase,
                    popularity: popularity(index: index, count: max(album.songs.count, 1)),
                    group: .album,
                    reason: "From \(album.title)",
                    intent: .deepCuts
                ))
            }
        }

        let relatedLimit = style == .variety ? 5 : (style == .deepCuts ? 2 : 3)
        let related = Array(snapshot.related.prefix(relatedLimit))
        let relatedSnapshots = await relatedSnapshots(related, source: source)

        for (rank, relatedSnapshot) in relatedSnapshots {
            let base = (style == .variety ? 0.7 : (style == .deepCuts ? 0.85 : 0.8))
                - Double(rank) * 0.05
            for (index, song) in relatedSnapshot.topTracks.prefix(10).enumerated() {
                candidates.append(Candidate(
                    song: song,
                    base: base,
                    popularity: popularity(index: index, count: max(relatedSnapshot.topTracks.count, 1)),
                    group: .related,
                    reason: "Similar to \(relatedSnapshot.artist.name)",
                    intent: rank < 2 ? .popular : .discover
                ))
            }
        }

        let seedArtistName = seedSong.artists.first?.name ?? snapshot.artist.name
        candidates.append(contentsOf: await deezerCandidates(
            seedArtistName: seedArtistName,
            allowExplicit: options.allowExplicit,
            limit: 6
        ))
        candidates.append(contentsOf: await listenBrainzCandidates(
            seedArtistName: seedArtistName,
            allowExplicit: options.allowExplicit,
            limit: 4
        ))

        // Genre continuity: MusicBrainz tags of the seed artist are searched in
        // Spotify so a salsa station keeps serving salsa, not just one artist.
        var tags = await musicBrainz.artistTags(name: seedArtistName, limit: 6)
        if tags.isEmpty,
           let catalogID = seedSong.catalogID,
           SpotifyCatalogID.isSpotify(catalogID),
           let rawID = SpotifyCatalogID.rawID(catalogID),
           let localGenre = await CatalogIdentityStore.genre(forSpotifyTrackID: rawID),
           !localGenre.isEmpty {
            tags = [localGenre]
        }
        for tag in tags.prefix(2) {
            let searchTerm = tag
            guard let results = try? await SpotifyCatalogProvider().search(searchTerm, limit: 12) else {
                continue
            }
            for track in results.tracks.prefix(8) {
                candidates.append(Candidate(
                    song: SpotifyCatalogMapper.song(from: track),
                    base: 0.68,
                    popularity: 0.5,
                    group: .search,
                    reason: "\(tag.capitalized) · same genre",
                    intent: .genre
                ))
            }
        }

        // Mood flavours keep the seed's genre so they stay relevant: a salsa
        // seed gets "salsa romantic" and "salsa party" rather than global hits.
        let primaryTag = tags.first
        let energy = options.tuning.energy
        let moods: [(StationIntent, String)]
        if energy >= 0.25 {
            moods = [
                (.party, primaryTag.map { "\($0) party" } ?? "party songs"),
                (.discover, primaryTag.map { "\($0) dance" } ?? "dance music")
            ]
        } else if energy <= -0.25 {
            moods = [
                (.romance, primaryTag.map { "\($0) chill" } ?? "chill songs"),
                (.discover, primaryTag.map { "\($0) acoustic" } ?? "acoustic songs")
            ]
        } else {
            moods = [
                (.romance, primaryTag.map { "\($0) romantic" } ?? "romantic songs"),
                (.party, primaryTag.map { "\($0) party" } ?? "party songs")
            ]
        }
        for (intent, term) in moods {
            guard let results = try? await SpotifyCatalogProvider().search(term, limit: 10) else {
                continue
            }
            for track in results.tracks.prefix(5) {
                candidates.append(Candidate(
                    song: SpotifyCatalogMapper.song(from: track),
                    base: 0.55,
                    popularity: 0.45,
                    group: .search,
                    reason: intent.rawValue.capitalized,
                    intent: intent
                ))
            }
        }

        let excluded = options.excludedSongs
        return candidates.filter {
            !isSeed($0.song, seedSong: seedSong, seedTrackID: seed.trackID)
                && !excluded.contains($0.song.catalogID ?? $0.song.videoId)
        }
    }

    private func relatedSnapshots(
        _ artists: [CatalogArtist],
        source: SpotifyStationSource
    ) async -> [(Int, SpotifyStationSnapshot)] {
        await withTaskGroup(of: (Int, SpotifyStationSnapshot?).self) { group in
            for (index, artist) in artists.enumerated() {
                group.addTask {
                    (index, try? await source.snapshot(artistID: artist.id))
                }
            }
            var result: [(Int, SpotifyStationSnapshot)] = []
            for await (index, snapshot) in group {
                if let snapshot { result.append((index, snapshot)) }
            }
            return result.sorted { $0.0 < $1.0 }
        }
    }

    private func isSeed(_ candidate: SongItem, seedSong: SongItem, seedTrackID: String?) -> Bool {
        if let seedTrackID,
           let raw = candidate.catalogID.flatMap(SpotifyCatalogID.rawID),
           raw == seedTrackID {
            return true
        }
        let title = TextMatch.normalizeTitle(candidate.title)
        let seedTitle = TextMatch.normalizeTitle(seedSong.title)
        let artist = candidate.artists.first.map { TextMatch.normalizeArtist($0.name) } ?? ""
        let seedArtist = seedSong.artists.first.map { TextMatch.normalizeArtist($0.name) } ?? ""
        return title == seedTitle
            && artist == seedArtist
            && abs(candidate.duration - seedSong.duration) <= 2
    }

    // MARK: - Ranking

    private func rank(
        _ candidates: [Candidate],
        seedSong: SongItem,
        options: RadioOptions
    ) async -> [SongItem] {
        _ = await taste.snapshot()
        let seedText = CatalogEmbeddingStore.text(for: seedSong)
        let weights = await learning.weights(for: options.style.rawValue)
        let style = options.style.rawValue
        let pure = options.tuning.pure
        let artistMultiplier = pure ? 1.0 : await bandit.multiplier(style: style, source: "artist")
        let albumMultiplier = pure ? 1.0 : await bandit.multiplier(style: style, source: "album")
        let relatedMultiplier = pure ? 1.0 : await bandit.multiplier(style: style, source: "related")
        let searchMultiplier = pure ? 1.0 : await bandit.multiplier(style: style, source: "search")
        let banditMultipliers: [String: Double] = [
            "artist": artistMultiplier,
            "album": albumMultiplier,
            "related": relatedMultiplier,
            "search": searchMultiplier
        ]
        let seedMood = RadioMood.from(tags: await musicBrainz.artistTags(
            name: seedSong.artists.first?.name ?? "",
            limit: 6
        ))
        let session = await MainActor.run {
            let recent = NowPlaying.shared.queueSongs.suffix(6)
            var artists = Set<String>()
            var albums = Set<String>()
            for song in recent {
                if let artist = song.artists.first?.name {
                    artists.insert(TextMatch.normalizeArtist(artist))
                }
                if let album = song.album { albums.insert(TextMatch.normalizeTitle(album)) }
            }
            return (artists, albums)
        }

        var seen = Set<String>()
        var scored: [ScoredCandidate] = []

        for candidate in candidates {
            if !options.allowExplicit, candidate.song.isExplicit == true { continue }

            let identity = "\(TextMatch.normalizeTitle(candidate.song.title))|"
                + "\(candidate.song.artists.first.map { TextMatch.normalizeArtist($0.name) } ?? "")|"
                + "\(candidate.song.duration / 2)"
            guard seen.insert(identity).inserted else { continue }

            let affinity = pure ? 0 : await taste.affinity(for: candidate.song.artists)
            let recent = pure ? false : await taste.isRecent(
                title: candidate.song.title,
                artists: candidate.song.artists
            )
            let artistNames = candidate.song.artists.map(\.name)
            var profileWeight = 0.0
            var profileSkips = 0
            if !pure {
                let profile = await MainActor.run {
                    TasteProfileStore.shared.signals(for: artistNames)
                }
                guard profile.skips < 5 else { continue }
                profileWeight = profile.weight
                profileSkips = profile.skips
            }

            let candidateText = CatalogEmbeddingStore.text(for: candidate.song)
            let rawSimilarity = await embeddings.similarity(seedText, candidateText)
            let embeddingSimilarity = rawSimilarity.map { ($0 + 1) / 2 } ?? 0

            var isSeedTop = 0.0
            var isAlbum = 0.0
            var isRelated = 0.0
            var isSearch = 0.0
            switch candidate.group {
            case .seedTop: isSeedTop = 1
            case .album: isAlbum = 1
            case .related: isRelated = 1
            case .search: isSearch = 1
            }

            let features = RadioFeatureVector(values: [
                1,
                affinity,
                min(max(profileWeight / 12, 0), 1),
                candidate.popularity,
                recent ? 0 : 1,
                embeddingSimilarity,
                isSeedTop,
                isAlbum,
                isRelated,
                isSearch,
                min(Double(profileSkips) / 5, 1)
            ])

            var score = weights.score(features)
            score *= banditMultipliers[candidate.group.label] ?? 1

            let artistKey = candidate.song.artists.first.map { TextMatch.normalizeArtist($0.name) } ?? ""
            let albumKey = TextMatch.normalizeTitle(candidate.song.album ?? "")
            if options.suppressedArtists.contains(artistKey) { score *= 0.12 }
            if options.boostedArtists.contains(artistKey) { score *= 1.45 }
            let styleKey = RadioStyleKey.songKey(candidate.song)
            if options.suppressedStyles.contains(styleKey) { score *= 0.18 }
            if options.boostedStyles.contains(styleKey) { score *= 1.35 }
            score += Double.random(in: 0...0.08)
            // Do not reward artists already in the queue: that is exactly
            // what caused the same artist to appear again and again.
            if !albumKey.isEmpty, !session.1.contains(albumKey) { score += 0.03 }
            scored.append((candidate.song, score, artistKey, albumKey, candidate.reason, features, candidate.group.label, candidate.intent))
        }

        scored.sort { $0.1 > $1.1 }

        let caps = StationDiversityPolicy.caps(
            style: options.style.rawValue,
            maxPerArtist: options.maxPerArtist,
            maxPerAlbum: options.maxPerAlbum
        )
        let varietyBonus = Int((options.tuning.artistVariety * 2).rounded())
        var diversity = StationDiversityPolicy(
            maxPerArtist: caps.artist + varietyBonus,
            maxPerAlbum: caps.album + max(0, varietyBonus / 2)
        )
        var result: [SongItem] = []
        var selected = Set<Int>()

        @discardableResult
        func take(_ index: Int, item: ScoredCandidate) async -> Bool {
            guard result.count < options.limit, !selected.contains(index) else { return false }
            let (song, _, artistKey, albumKey, reason, features, source, _) = item
            guard diversity.select(artistKey: artistKey, albumKey: albumKey) else { return false }

            var stamped = song
            stamped.stationReason = reason
            result.append(stamped)
            selected.insert(index)

            await learning.snapshot(
                key: stamped.catalogID ?? stamped.videoId,
                style: options.style.rawValue,
                source: source,
                features: features
            )
            return true
        }

        let leadPolicy = RadioLeadInPolicy(
            seedMood: seedMood,
            energyOverride: abs(options.tuning.energy) > 0.25
        )
        let arcSlots = RadioArcPolicy.slots(
            offset: options.positionOffset,
            limit: options.limit,
            tuning: options.tuning
        )
        for slot in arcSlots {
            guard result.count < options.limit else { break }
            guard let slot else { break }
            let viable = scored.indices.filter {
                !selected.contains($0)
                    && slot.intents.contains(scored[$0].7)
                    && leadPolicy.allows(scored[$0].7)
            }
            // Rotate among the best few in this slot so a new radio session
            // does not replay the exact same anchor/similarity queue.
            guard let index = viable.prefix(4).randomElement() else { continue }
            await take(index, item: scored[index])
        }

        // Steady state after the 12-track arc: score order, not a random
        // flavour mixer. Discovery nudges the score; artist windows and mood
        // continuity still filter the result.
        let discovery = min(max(options.tuning.discovery, 0), 1)
        let remaining = scored.indices
            .filter { !selected.contains($0) }
            .sorted { lhs, rhs in
                let left = steadyScore(lhs, scored: scored, discovery: discovery)
                let right = steadyScore(rhs, scored: scored, discovery: discovery)
                return left > right
            }
        for index in remaining {
            guard result.count < options.limit else { break }
            await take(index, item: scored[index])
        }

        return result
    }

    private func steadyScore(
        _ index: Int,
        scored: [ScoredCandidate],
        discovery: Double
    ) -> Double {
        let candidate = scored[index]
        var score = candidate.1
        switch candidate.7 {
        case .discover: score += discovery * 0.35
        case .familiar: score -= discovery * 0.15
        case .popular: score -= discovery * 0.10
        case .deepCuts: score += discovery * 0.05
        case .genre, .romance, .party: break
        }
        return score + Double.random(in: 0...0.04)
    }

    private func popularity(index: Int, count: Int) -> Double {
        guard count > 1 else { return 1 }
        return max(0, 1 - Double(index) / Double(count - 1))
    }

    private func deezerCandidates(
        seedArtistName: String,
        allowExplicit: Bool,
        limit: Int
    ) async -> [Candidate] {
        var tracks = await DeezerRadioClient.shared.radioTracks(
            artistName: seedArtistName,
            limit: max(limit * 3, 18)
        )
        if tracks.isEmpty {
            // /related is the fallback when /radio has no data for the artist.
            let names = await DeezerRadioClient.shared.relatedArtistNames(
                artistName: seedArtistName,
                limit: 5
            )
            for name in names.prefix(2) {
                if let song = await spotifyTopSong(artistName: name, allowExplicit: allowExplicit) {
                    tracks.append(DeezerRadioTrack(
                        id: 0,
                        title: song.title,
                        duration: song.duration,
                        explicit_lyrics: song.isExplicit,
                        artist: DeezerRadioArtist(id: 0, name: name)
                    ))
                }
            }
        }

        var result: [Candidate] = []
        for (index, track) in tracks.prefix(limit).enumerated() {
            if !allowExplicit, track.explicit_lyrics == true { continue }
            guard let song = await spotifySong(
                title: track.title,
                artist: track.artist?.name ?? seedArtistName,
                allowExplicit: allowExplicit
            ) else { continue }
            result.append(Candidate(
                song: song,
                base: 0.74 - Double(index) * 0.02,
                popularity: 0.65,
                group: .related,
                reason: "Deezer Radio",
                intent: .discover
            ))
        }
        return result
    }

    private func listenBrainzCandidates(
        seedArtistName: String,
        allowExplicit: Bool,
        limit: Int
    ) async -> [Candidate] {
        guard let mbid = await musicBrainz.artistMBID(name: seedArtistName) else { return [] }
        let names = await ListenBrainzClient.shared.cachedSimilarArtistNames(
            mbid: mbid,
            limit: max(limit, 5)
        )
        guard !names.isEmpty else { return [] }

        var result: [Candidate] = []
        for (index, name) in names.prefix(limit).enumerated() {
            guard let song = await spotifyTopSong(artistName: name, allowExplicit: allowExplicit) else {
                continue
            }
            result.append(Candidate(
                song: song,
                base: 0.66 - Double(index) * 0.02,
                popularity: 0.55,
                group: .related,
                reason: "Co-escucha · \(name)",
                intent: .discover
            ))
        }
        return result
    }

    private func spotifySong(
        title: String,
        artist: String,
        allowExplicit: Bool
    ) async -> SongItem? {
        let query = [title, artist].filter { !$0.isEmpty }.joined(separator: " ")
        guard !query.isEmpty,
              let results = try? await SpotifyCatalogProvider().search(query, limit: 5) else {
            return nil
        }
        let wantedTitle = TextMatch.normalizeTitle(title)
        let wantedArtist = TextMatch.normalizeArtist(artist)
        let match = results.tracks.first { track in
            (wantedTitle.isEmpty || TextMatch.normalizeTitle(track.title) == wantedTitle)
                && (wantedArtist.isEmpty
                    || track.artists.contains { TextMatch.normalizeArtist($0.name) == wantedArtist })
                && (allowExplicit || !track.isExplicit)
                && MusicVersionPolicy.isCompatible(
                    candidateTitle: track.title,
                    requestedExplicit: track.isExplicit
                )
        }
        return match.map(SpotifyCatalogMapper.song(from:))
    }

    private func spotifyTopSong(artistName: String, allowExplicit: Bool) async -> SongItem? {
        guard let results = try? await SpotifyCatalogProvider().search(artistName, limit: 8) else {
            return nil
        }
        let wanted = TextMatch.normalizeArtist(artistName)
        // Do not accept an arbitrary first result: ListenBrainz can return
        // songwriters/producers and Spotify search can surface another artist.
        let match = results.tracks.first { track in
            (allowExplicit || !track.isExplicit)
                && track.artists.contains {
                    TextMatch.normalizeArtist($0.name) == wanted
                }
        }
        return match.map(SpotifyCatalogMapper.song(from:))
    }

    // MARK: - Fallback

    private func fallbackSearch(song: SongItem, options: RadioOptions) async -> [SongItem] {
        let query = [song.title, song.artists.first?.name ?? ""]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !query.isEmpty,
              let results = try? await SpotifyCatalogProvider().search(query, limit: max(options.limit, 10)) else {
            return []
        }

        var seen = Set<String>()
        var songs: [SongItem] = []
        for track in results.tracks {
            if !options.allowExplicit, track.isExplicit { continue }
            var item = SpotifyCatalogMapper.song(from: track)
            item.stationReason = "Related to \(song.title)"
            let key = "\(TextMatch.normalizeTitle(item.title))|\(item.duration / 2)"
            guard seen.insert(key).inserted, !isSeed(item, seedSong: song, seedTrackID: nil) else { continue }
            songs.append(item)
            if songs.count >= options.limit { break }
        }
        return songs
    }

    private func cacheKey(song: SongItem, options: RadioOptions) -> String {
        let suppressed = options.suppressedArtists.sorted().joined(separator: ",")
        let boosted = options.boostedArtists.sorted().joined(separator: ",")
        let suppressedStyles = options.suppressedStyles.sorted().joined(separator: ",")
        let boostedStyles = options.boostedStyles.sorted().joined(separator: ",")
        let excluded = options.excludedSongs.sorted().joined(separator: ",")
        return "\(options.sessionToken)|\(song.catalogID ?? song.videoId)|\(options.style.rawValue)|\(options.limit)|\(options.allowExplicit)|\(options.tuning.discovery)|\(options.tuning.artistVariety)|\(options.tuning.energy)|\(options.tuning.pure)|\(options.tuning.mode.rawValue)|\(suppressed)|\(boosted)|\(suppressedStyles)|\(boostedStyles)|\(excluded)|\(options.positionOffset)|\(options.maxPerArtist)|\(options.maxPerAlbum)"
    }
}
