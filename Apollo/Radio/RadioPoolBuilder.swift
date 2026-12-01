import Foundation

/// Candidates plus the playable songs behind them.
struct RadioPool: Sendable {
    var candidates: [RadioCandidate] = []
    var songs: [String: SongItem] = [:]
    /// Keys already in the session's pool that a co-listening source confirmed.
    var coListenedKeys: Set<String> = []
    /// Co-listened songs left out because no other source links their artist.
    var heldBackCoListened = 0

    var isEmpty: Bool { candidates.isEmpty }
}

/// Identity helpers shared by the session and the builder.
enum RadioKeys {
    static func key(_ song: SongItem) -> String {
        song.catalogID ?? song.videoId
    }

    static func artistKey(_ song: SongItem) -> String {
        TextMatch.normalizeArtist(song.artists.first?.name ?? "")
    }

    /// Every credited act, primary first: listed artists, acts joined in one
    /// name, and a "feat." in the title.
    static func artistKeys(_ song: SongItem) -> [String] {
        let primary = artistKey(song)
        var keys = primary.isEmpty ? [] : [primary]
        let names = song.artists.flatMap { RadioArtistCredits.acts(in: $0.name) }
            + RadioArtistCredits.featured(inTitle: song.title)
        for name in names {
            let key = TextMatch.normalizeArtist(name)
            if !key.isEmpty, !keys.contains(key) { keys.append(key) }
        }
        return keys
    }

    static func titleKey(_ song: SongItem) -> String {
        "\(TextMatch.normalizeTitle(song.title))|\(artistKey(song))"
    }
}

/// All network work of a song radio. One instance per session: it remembers
/// which artists it already fetched, so background refills only add new music
/// and starting a station costs one parallel burst of requests.
actor RadioPoolBuilder {
    private enum Source {
        static let spotify = "spotify"
        static let deezerRadio = "deezer-radio"
        static let deezerRelated = "deezer-related"
        static let listenBrainz = "listenbrainz"
        static let youTube = "youtube"
        static let style = "style"
    }

    private let seed: SongItem
    private let allowExplicit: Bool
    private let source = SpotifyStationSource()
    private let musicBrainz = MusicBrainzClient()
    private let seedArtistName: String
    private let seedArtistKey: String

    /// Artists linked to the seed, with the independent sources that agree.
    private var artistSources: [String: Set<String>] = [:]
    /// Spotify artist ids already turned into candidates.
    private var fetchedArtistIDs = Set<String>()
    /// Related artists of every snapshot seen, for later expansions.
    private var relatedIndex: [String: [CatalogArtist]] = [:]
    /// Not-yet-fetched artists and how many fetched artists point at them.
    private var frontier: [String: (artist: CatalogArtist, count: Int)] = [:]
    private var knownKeys = Set<String>()
    private var knownTitles = Set<String>()
    private var knownArtists = Set<String>()
    /// Song key per title key, to recognise a co-listened song already pooled.
    private var keyByTitle: [String: String] = [:]
    /// Spotify artist id per song key, so re-centring does not search again.
    private var artistIDBySong: [String: String] = [:]

    init(seed: SongItem, allowExplicit: Bool) {
        self.seed = seed
        self.allowExplicit = allowExplicit
        seedArtistName = seed.artists.first?.name ?? ""
        seedArtistKey = RadioKeys.artistKey(seed)
        // The seed itself never comes back in its own station.
        knownKeys = [RadioKeys.key(seed)]
        knownTitles = [RadioKeys.titleKey(seed)]
    }

    // MARK: - Initial pool

    /// `quick` skips Deezer, ListenBrainz and second-degree artists: used for
    /// one-off "similar songs" lists where a few requests are enough.
    func build(quick: Bool = false) async -> RadioPool {
        guard let artistID = await resolveArtistID(for: seed),
              let snapshot = try? await source.snapshot(artistID: artistID) else {
            Log.player.info("RADIO_POOL seed artist unresolved, using fallback")
            return await fallback(around: seed)
        }
        register(snapshot, id: artistID)
        let artistName = seedArtistName.isEmpty ? snapshot.artist.name : seedArtistName

        let related = Array(snapshot.related.prefix(6))
        for artist in snapshot.related {
            addSource(Source.spotify, to: artist.name)
        }
        // Direct related artists beyond the first six are the best next
        // expansions: give them a head start in the frontier.
        for artist in snapshot.related.dropFirst(6) {
            noteFrontier(artist, weight: 3)
        }

        async let albumSongs = albumTracks()
        async let relatedSnapshots = snapshots(related.map(\.id))
        async let deezerTracks = deezerRadio(artistName: artistName, enabled: !quick)
        async let deezerRelated = deezerRelatedNames(artistName: artistName, enabled: !quick)
        async let listenBrainz = listenBrainzNames(artistName: artistName, enabled: !quick)

        let album = await albumSongs
        let nearSnapshots = await relatedSnapshots
        let deezer = await deezerTracks
        for track in deezer {
            if let name = track.artist?.name { addSource(Source.deezerRadio, to: name) }
        }
        for name in await deezerRelated {
            addSource(Source.deezerRelated, to: name)
        }
        let similarNames = await listenBrainz
        for name in similarNames {
            addSource(Source.listenBrainz, to: name)
        }

        var pool = RadioPool()

        // Ring 0: the seed artist's hits and the seed's album.
        for (rank, song) in snapshot.topTracks.prefix(10).enumerated() {
            add(song, ring: .anchor, rank: rank, popularity: popularity(rank, of: 10), to: &pool)
        }
        // Same album is not same sound: albums often mix genres (salsa next
        // to reggaeton). Album mates enter as near, one hop away, and only
        // lead the station once their own energy matches the seed's.
        for (rank, song) in album.prefix(12).enumerated() {
            let albumReason = song.album.map { String(localized: "From \($0)") }
            add(song, ring: .near, rank: rank + 2, popularity: 0.35, hops: 1, reason: albumReason, to: &pool)
        }

        // Ring 1: related artists of the same sound.
        for (index, relatedSnapshot) in nearSnapshots {
            register(relatedSnapshot, id: relatedSnapshot.artist.id)
            for (rank, song) in relatedSnapshot.topTracks.prefix(8).enumerated() {
                add(song, ring: .near, rank: rank + index, popularity: popularity(rank, of: 8), to: &pool)
            }
        }
        if quick {
            if pool.isEmpty {
                return await fallback(around: seed)
            }
            return pool
        }

        // Deezer's seed radio and ListenBrainz co-listening add artists that
        // Spotify did not surface; second-degree artists open discovery.
        let inPool = Set(pool.candidates.map(\.artistKey))
        let deezerPairs = deezer
            .compactMap { track -> (title: String, artist: String)? in
                guard let name = track.artist?.name else { return nil }
                let key = TextMatch.normalizeArtist(name)
                guard key != seedArtistKey, !inPool.contains(key) else { return nil }
                return (track.title, name)
            }
            .prefix(6)
        let missingSimilar = similarNames
            .filter { !inPool.contains(TextMatch.normalizeArtist($0)) }
            .prefix(4)
        // Discovery: true second-degree artists, the ones no source links to
        // the seed. (The seed's own related artists also sit in the frontier
        // with a head start, but they are near, not discovery.)
        let secondDegree = takeFrontier(4, preferUnlinked: true)

        async let deezerSongs = resolveTracks(Array(deezerPairs))
        async let similarSongs = topSongs(for: Array(missingSimilar))
        async let discoverySnapshots = snapshots(secondDegree.map(\.id))

        for (rank, song) in (await deezerSongs).enumerated() {
            add(song, ring: .near, rank: rank, popularity: 0.6, to: &pool)
        }
        for (rank, song) in (await similarSongs).enumerated() {
            add(song, ring: ring(forArtist: RadioKeys.artistKey(song)), rank: rank, popularity: 0.6, to: &pool)
        }
        for (index, discovery) in await discoverySnapshots {
            register(discovery, id: discovery.artist.id)
            let artistRing = ring(forArtist: TextMatch.normalizeArtist(discovery.artist.name))
            for (rank, song) in discovery.topTracks.prefix(5).enumerated() {
                add(song, ring: artistRing, rank: rank + index, popularity: popularity(rank, of: 5), to: &pool)
            }
        }

        Log.player.info("RADIO_POOL built \(summary(pool))")
        if pool.isEmpty {
            return await fallback(around: seed)
        }
        return pool
    }

    // MARK: - Background expansion

    /// New candidates around `song` (normally the current or last enjoyed
    /// track): its artist's related artists first, then the frontier.
    /// `depth` is how many hops `song` already is from the seed: each hop
    /// lowers the vibe of what it brings, which is what keeps long sessions
    /// on a leash.
    func expand(around song: SongItem, depth: Int = 0) async -> RadioPool {
        let hops = depth + 1
        var pool = RadioPool()
        var targets: [CatalogArtist] = []

        if let anchorID = await resolveArtistID(for: song) {
            if relatedIndex[anchorID] == nil, let snapshot = try? await source.snapshot(artistID: anchorID) {
                register(snapshot, id: anchorID)
                let artistRing = ring(forArtist: TextMatch.normalizeArtist(snapshot.artist.name))
                for (rank, track) in snapshot.topTracks.prefix(6).enumerated() {
                    add(track, ring: artistRing, rank: rank, popularity: popularity(rank, of: 6), hops: hops, to: &pool)
                }
            }
            targets = Array(
                (relatedIndex[anchorID] ?? [])
                    .filter { !fetchedArtistIDs.contains(Self.rawID($0.id)) }
                    .prefix(4)
            )
        }
        let targetIDs = Set(targets.map { Self.rawID($0.id) })
        let missing = max(4 - targets.count, 0)
        if missing > 0 {
            for artist in takeFrontier(missing) where !targetIDs.contains(Self.rawID(artist.id)) {
                targets.append(artist)
            }
        }

        // Co-listening names prefetched at start are usually ready by now.
        let similarNames = await listenBrainzNames(artistName: seedArtistName)
        for name in similarNames {
            addSource(Source.listenBrainz, to: name)
        }
        let inPool = knownArtists
        let missingSimilar = similarNames
            .filter { !inPool.contains(TextMatch.normalizeArtist($0)) }
            .prefix(3)

        async let expansionSnapshots = snapshots(targets.map(\.id))
        async let similarSongs = topSongs(for: Array(missingSimilar))

        for (index, expansion) in await expansionSnapshots {
            register(expansion, id: expansion.artist.id)
            let artistRing = ring(forArtist: TextMatch.normalizeArtist(expansion.artist.name))
            for (rank, track) in expansion.topTracks.prefix(6).enumerated() {
                let score = popularity(rank, of: 6)
                add(track, ring: artistRing, rank: rank + index, popularity: score, hops: hops, to: &pool)
            }
        }
        for (rank, track) in (await similarSongs).enumerated() {
            add(track, ring: ring(forArtist: RadioKeys.artistKey(track)), rank: rank, popularity: 0.6, to: &pool)
        }

        Log.player.info("RADIO_POOL expanded around=\(song.title) \(summary(pool))")
        if pool.isEmpty {
            return await fallback(around: song, depth: depth)
        }
        return pool
    }

    /// Songs YouTube Music listeners play together with the seed. Names are
    /// matched exactly in Spotify; songs already pooled are only marked.
    /// `allowNewArtists`: the seed doesn't sound like its artist (a salsa
    /// song by a reggaeton artist), so its artist's neighbours are the wrong
    /// company and this song's own mix may bring new artists.
    func youTubeNeighbours(videoID: String, allowNewArtists: Bool = false) async -> RadioPool {
        let neighbours = await RadioYouTubeSignal.shared.neighbours(ofVideoID: videoID, limit: 20)
        var pool = RadioPool()
        var missing: [(title: String, artist: String)] = []
        var unlinked = 0
        for neighbour in neighbours {
            let artistKey = TextMatch.normalizeArtist(neighbour.artist)
            // YouTube only confirms: its mixes of famous songs drift into
            // party hits, so it never brings an artist that no other source
            // links to the seed (Bob Marley → Rihanna, J.Lo…).
            let linked = RadioCoListeningPolicy.isLinked(
                artistKey,
                seedArtist: seedArtistKey,
                linkedArtists: Set(artistSources.keys)
            )
            let titleKey = "\(TextMatch.normalizeTitle(neighbour.title))|\(artistKey)"
            if let key = keyByTitle[titleKey] {
                pool.coListenedKeys.insert(key)
            } else if linked || allowNewArtists {
                missing.append((neighbour.title, neighbour.artist))
            } else {
                unlinked += 1
            }
            if linked || allowNewArtists {
                addSource(Source.youTube, to: neighbour.artist)
            }
        }
        let resolved = await resolveTracks(Array(missing.prefix(12)))
        for (rank, song) in resolved.enumerated() {
            let artistRing = ring(forArtist: RadioKeys.artistKey(song)) == .anchor ? RadioRing.anchor : .near
            add(
                song,
                ring: artistRing,
                rank: rank,
                popularity: 0.6,
                reason: String(localized: "Listened together"),
                coListened: true,
                to: &pool
            )
        }
        pool.heldBackCoListened = unlinked
        Log.player.info(
            "RADIO_YOUTUBE marked=\(pool.coListenedKeys.count) added=\(pool.candidates.count) unlinked=\(unlinked)"
        )
        return pool
    }

    /// Songs of the style the seed was heard as, when the seed doesn't
    /// sound like its artist (a salsa song by a reggaeton artist): the
    /// artist's neighbours are the wrong company, so a Deezer playlist of
    /// that style stands in. The first `limit` count as near (two per artist
    /// at most); up to `discovery` more, by artists no source links to the
    /// seed (one each), count as discovery, so that ring isn't only the
    /// artist's second-degree neighbours (reggaeton next to BAILE
    /// INoLVIDABLE's salsa).
    func styleNeighbours(style: String, limit: Int = 12, discovery: Int = 6) async -> RadioPool {
        var pool = RadioPool()
        let found = await DeezerRadioClient.shared.styleTracks(style: style)
        var perArtist: [String: Int] = [:]
        var near: [(title: String, artist: String)] = []
        var further: [(title: String, artist: String)] = []
        for track in found.tracks {
            guard let name = track.artist?.name, allowExplicit || track.explicit_lyrics != true else { continue }
            let key = TextMatch.normalizeArtist(name)
            guard !key.isEmpty, key != seedArtistKey else { continue }
            if near.count < limit {
                guard perArtist[key, default: 0] < 2 else { continue }
                perArtist[key, default: 0] += 1
                near.append((track.title, name))
            } else if further.count < discovery, perArtist[key] == nil, artistSources[key] == nil {
                perArtist[key] = 1
                further.append((track.title, name))
            }
            if near.count >= limit, further.count >= discovery { break }
        }
        let reason = String(localized: "Same style: \(style)")
        for (rank, song) in (await resolveTracks(near)).enumerated() {
            addSource(Source.style, to: song.artists.first?.name ?? "")
            add(song, ring: .near, rank: rank, popularity: 0.6, reason: reason, to: &pool)
        }
        for (rank, song) in (await resolveTracks(further)).enumerated() {
            add(song, ring: .discovery, rank: rank, popularity: 0.5, reason: reason, to: &pool)
        }
        Log.player.info("RADIO_POOL style=\(style) playlist=\(found.playlist) \(summary(pool))")
        return pool
    }

    /// Re-centring: new candidates around `song` plus the artists of its
    /// neighbourhood (its artist and its related artists), which the picker
    /// prefers for the next songs.
    func neighborhood(of song: SongItem, depth: Int = 0) async -> (pool: RadioPool, artists: Set<String>) {
        let pool = await expand(around: song, depth: depth)
        var artists: Set<String> = [RadioKeys.artistKey(song)]
        if let id = await resolveArtistID(for: song) {
            for artist in (relatedIndex[id] ?? []).prefix(10) {
                artists.insert(TextMatch.normalizeArtist(artist.name))
            }
        }
        artists.remove("")
        return (pool, artists)
    }

    /// Last resort when no artist data is reachable: a plain catalogue
    /// search around `song`. The artist rule still spreads the results.
    func fallback(around song: SongItem, depth: Int = 0) async -> RadioPool {
        let artistName = song.artists.first?.name ?? ""
        let titleQuery = [song.title, artistName].filter { !$0.isEmpty }.joined(separator: " ")
        var pool = RadioPool()
        for query in [artistName, titleQuery] where !query.isEmpty {
            guard let results = try? await SpotifyCatalogProvider().search(query, limit: 20) else { continue }
            for (rank, track) in results.tracks.enumerated() {
                let item = SpotifyCatalogMapper.song(from: track)
                let artistRing = ring(forArtist: RadioKeys.artistKey(item))
                let score = popularity(rank, of: 20)
                add(item, ring: artistRing, rank: rank, popularity: score, hops: depth + 1, to: &pool)
            }
        }
        Log.player.info("RADIO_POOL fallback around=\(song.title) \(summary(pool))")
        return pool
    }

    // MARK: - Candidates

    private func add(
        _ song: SongItem,
        ring: RadioRing,
        rank: Int,
        popularity: Double,
        hops: Int = 0,
        reason customReason: String? = nil,
        coListened: Bool = false,
        to pool: inout RadioPool
    ) {
        if !allowExplicit, song.isExplicit { return }
        let key = RadioKeys.key(song)
        let titleKey = RadioKeys.titleKey(song)
        guard !key.isEmpty,
              !knownKeys.contains(key),
              knownTitles.insert(titleKey).inserted else { return }
        knownKeys.insert(key)
        keyByTitle[titleKey] = key

        let artistKey = RadioKeys.artistKey(song)
        knownArtists.insert(artistKey)
        let sources = artistKey == seedArtistKey ? 1 : max(artistSources[artistKey]?.count ?? 1, 1)
        var stamped = song
        stamped.stationReason = customReason ?? reason(for: ring, song: song)
        pool.candidates.append(RadioCandidate(
            key: key,
            artistKey: artistKey,
            ring: ring,
            vibe: RadioVibePolicy.score(ring: ring, rank: rank, sourceCount: sources, hops: hops),
            popularity: popularity,
            coListened: coListened,
            otherArtistKeys: Array(RadioKeys.artistKeys(song).dropFirst())
        ))
        pool.songs[key] = stamped
    }

    /// Seed artist → anchor; any artist a source links to the seed → near;
    /// everything else is discovery.
    private func ring(forArtist key: String) -> RadioRing {
        if key == seedArtistKey { return .anchor }
        return artistSources[key] == nil ? .discovery : .near
    }

    private func reason(for ring: RadioRing, song: SongItem) -> String {
        switch ring {
        case .anchor:
            let name = song.artists.first?.name ?? seedArtistName
            return String(localized: "More from \(name)")
        case .near:
            return String(localized: "Similar to \(seedArtistName)")
        case .discovery:
            return String(localized: "Discovery")
        }
    }

    private func popularity(_ rank: Int, of count: Int) -> Double {
        guard count > 1 else { return 1 }
        return max(0, 1 - Double(rank) / Double(count))
    }

    private func addSource(_ name: String, to artist: String) {
        let key = TextMatch.normalizeArtist(artist)
        guard !key.isEmpty, key != seedArtistKey else { return }
        artistSources[key, default: []].insert(name)
    }

    private func summary(_ pool: RadioPool) -> String {
        var rings = [0, 0, 0]
        for candidate in pool.candidates {
            rings[candidate.ring.rawValue] += 1
        }
        let artists = Set(pool.candidates.map(\.artistKey)).count
        return "count=\(pool.candidates.count) rings=\(rings) artists=\(artists)"
    }

    // MARK: - Artists

    private func register(_ snapshot: SpotifyStationSnapshot, id: String) {
        let raw = Self.rawID(id)
        fetchedArtistIDs.insert(raw)
        frontier[raw] = nil
        relatedIndex[raw] = snapshot.related
        for artist in snapshot.related {
            noteFrontier(artist, weight: 1)
        }
    }

    private func noteFrontier(_ artist: CatalogArtist, weight: Int) {
        let raw = Self.rawID(artist.id)
        guard !raw.isEmpty,
              !fetchedArtistIDs.contains(raw),
              TextMatch.normalizeArtist(artist.name) != seedArtistKey else { return }
        let count = (frontier[raw]?.count ?? 0) + weight
        frontier[raw] = (artist, count)
    }

    /// The most-referenced artists not fetched yet, removed from the frontier.
    /// `preferUnlinked` puts artists no source links to the seed first.
    private func takeFrontier(_ count: Int, preferUnlinked: Bool = false) -> [CatalogArtist] {
        let entries = frontier.map { element in
            RadioFrontierEntry(
                id: element.key,
                weight: element.value.count,
                linked: artistSources[TextMatch.normalizeArtist(element.value.artist.name)] != nil
            )
        }
        let picked = RadioFrontierPolicy.pick(entries, count: count, preferUnlinked: preferUnlinked)
        let artists = picked.compactMap { frontier[$0]?.artist }
        for id in picked {
            frontier[id] = nil
        }
        return artists
    }

    private func resolveArtistID(for song: SongItem) async -> String? {
        if let id = song.artists.first(where: { $0.id?.hasPrefix("spotify:artist:") == true })?.id {
            return Self.rawID(id)
        }
        let songKey = RadioKeys.key(song)
        if let cached = artistIDBySong[songKey] {
            return cached
        }
        let resolved = await searchArtistID(for: song)
        if let resolved {
            artistIDBySong[songKey] = resolved
        }
        return resolved
    }

    private func searchArtistID(for song: SongItem) async -> String? {
        let artistName = song.artists.first?.name ?? ""
        let wanted = TextMatch.normalizeArtist(artistName)
        let query = [song.title, artistName].filter { !$0.isEmpty }.joined(separator: " ")
        guard !query.isEmpty,
              let results = try? await SpotifyCatalogProvider().search(query, limit: 5) else { return nil }
        if !wanted.isEmpty,
           let exact = results.artists.first(where: { TextMatch.normalizeArtist($0.name) == wanted }) {
            return Self.rawID(exact.id)
        }
        let track = results.tracks.first { track in
            track.artists.contains { TextMatch.normalizeArtist($0.name) == wanted }
        } ?? results.tracks.first
        return track?.artists.first.map { Self.rawID($0.id) }
    }

    private static func rawID(_ id: String) -> String {
        SpotifyCatalogID.rawID(id) ?? id
    }

    // MARK: - Network helpers

    private func albumTracks() async -> [SongItem] {
        guard let album = seed.albumId,
              album.hasPrefix("spotify:album:"),
              let id = SpotifyCatalogID.rawID(album),
              let detail = try? await SpotifyDetailService.shared.albumDetail(id: id) else { return [] }
        return detail.songs
    }

    private func snapshots(_ ids: [String]) async -> [(Int, SpotifyStationSnapshot)] {
        let source = self.source
        return await withTaskGroup(of: (Int, SpotifyStationSnapshot?).self) { group in
            for (index, id) in ids.enumerated() {
                group.addTask {
                    (index, try? await source.snapshot(artistID: Self.rawID(id)))
                }
            }
            var result: [(Int, SpotifyStationSnapshot)] = []
            for await (index, snapshot) in group {
                if let snapshot { result.append((index, snapshot)) }
            }
            return result.sorted { $0.0 < $1.0 }
        }
    }

    private func deezerRadio(artistName: String, enabled: Bool) async -> [DeezerRadioTrack] {
        guard enabled else { return [] }
        return await DeezerRadioClient.shared.radioTracks(artistName: artistName, limit: 25)
    }

    private func deezerRelatedNames(artistName: String, enabled: Bool) async -> [String] {
        guard enabled else { return [] }
        return await DeezerRadioClient.shared.relatedArtistNames(artistName: artistName, limit: 10)
    }

    /// ListenBrainz is slow: read the disk cache now and warm it for later.
    private func listenBrainzNames(artistName: String, enabled: Bool = true) async -> [String] {
        guard enabled, let mbid = await musicBrainz.artistMBID(name: artistName) else { return [] }
        let names = await ListenBrainzClient.shared.cachedSimilarArtistNames(mbid: mbid, limit: 8)
        if names.isEmpty {
            Task.detached(priority: .utility) {
                await ListenBrainzClient.shared.prefetch(mbid: mbid, limit: 8)
            }
        }
        return names
    }

    private func resolveTracks(_ pairs: [(title: String, artist: String)]) async -> [SongItem] {
        let allowExplicit = self.allowExplicit
        return await withTaskGroup(of: (Int, SongItem?).self) { group in
            for (index, pair) in pairs.enumerated() {
                group.addTask {
                    let song = await Self.spotifySong(
                        title: pair.title,
                        artist: pair.artist,
                        allowExplicit: allowExplicit
                    )
                    return (index, song)
                }
            }
            var result: [(Int, SongItem)] = []
            for await (index, song) in group {
                if let song { result.append((index, song)) }
            }
            return result.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private func topSongs(for artistNames: [String]) async -> [SongItem] {
        let allowExplicit = self.allowExplicit
        return await withTaskGroup(of: (Int, SongItem?).self) { group in
            for (index, name) in artistNames.enumerated() {
                group.addTask {
                    (index, await Self.spotifyTopSong(artistName: name, allowExplicit: allowExplicit))
                }
            }
            var result: [(Int, SongItem)] = []
            for await (index, song) in group {
                if let song { result.append((index, song)) }
            }
            return result.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// Exact title + artist match only; a near miss is worse than nothing.
    private static func spotifySong(title: String, artist: String, allowExplicit: Bool) async -> SongItem? {
        let query = [title, artist].filter { !$0.isEmpty }.joined(separator: " ")
        guard !query.isEmpty,
              let results = try? await SpotifyCatalogProvider().search(query, limit: 5) else { return nil }
        let wantedTitle = TextMatch.normalizeTitle(title)
        let wantedArtist = TextMatch.normalizeArtist(artist)
        let match = results.tracks.first { track in
            TextMatch.normalizeTitle(track.title) == wantedTitle
                && track.artists.contains { TextMatch.normalizeArtist($0.name) == wantedArtist }
                && (allowExplicit || !track.isExplicit)
        }
        return match.map(SpotifyCatalogMapper.song(from:))
    }

    /// The artist's best track, only if Spotify returns that exact artist:
    /// ListenBrainz can name producers and search can surface namesakes.
    private static func spotifyTopSong(artistName: String, allowExplicit: Bool) async -> SongItem? {
        guard let results = try? await SpotifyCatalogProvider().search(artistName, limit: 8) else { return nil }
        let wanted = TextMatch.normalizeArtist(artistName)
        let match = results.tracks.first { track in
            (allowExplicit || !track.isExplicit)
                && track.artists.first.map { TextMatch.normalizeArtist($0.name) == wanted } == true
        }
        return match.map(SpotifyCatalogMapper.song(from:))
    }
}
