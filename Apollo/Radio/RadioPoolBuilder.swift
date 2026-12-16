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

    static func repeatsSeed(_ song: SongItem, seed: SongItem) -> Bool {
        RadioRecordingPolicy.repeatsSeed(title:TextMatch.normalizeTitle(song.title),
            segments:song.title.components(separatedBy:" - ").map(TextMatch.normalizeTitle),
            seedTitle:TextMatch.normalizeTitle(seed.title),seedArtist:artistKey(seed))
    }
}

/// All network work of a song radio. One instance per session: it remembers
/// which artists it already fetched, so background refills only add new music
/// and starting a station costs one parallel burst of requests.
private struct DeezerStationSnapshot: Sendable {
    let artist: CatalogArtist
    let radioTracks: [SongItem]
    let topTracks: [SongItem]
    let related: [CatalogArtist]
    let relatedAvailable: Bool
    let radioAvailable: Bool
}

/// Reuse the typed public catalogue and its shared cache. A station artist
/// is already known by qualified ID; no redundant artist-detail request.
private struct DeezerStationSource: Sendable {
    func snapshot(artistID: String, name: String, includeRadio: Bool) async -> DeezerStationSnapshot? {
        guard let client = DeezerNativeTransport.sharedCatalogue,
              artistID.hasPrefix("deezer:artist:"),
              let id = Int64(artistID.dropFirst("deezer:artist:".count)),
              id > 0, artistID == DeezerApolloMapper.id(.artist,id)
        else { return nil }
        let result = await DeezerArtistRadioSources(client:client).load(artistID:id,includeRadio:includeRadio)
        guard !Task.isCancelled else { return nil }
        let radio = result.radio.compactMap(DeezerApolloMapper.radioTrack)
            .compactMap { try? DeezerCatalogueUIMapper.song(from:$0) }
        let top = result.top.map(DeezerApolloMapper.track)
            .compactMap { try? DeezerCatalogueUIMapper.song(from:$0) }
        let related = result.related.map(DeezerApolloMapper.artist)
        Log.player.info("RADIO_SOURCES artist=\(name) id=\(artistID) radio=\(result.radioStatus) mapped=\(radio.count) top=\(result.topStatus) related=\(result.relatedStatus)")
        guard !radio.isEmpty || !top.isEmpty || !related.isEmpty else { return nil }
        return .init(artist:.init(id:artistID,name:name,artworkURL:nil),radioTracks:radio,topTracks:top,
                     related:related,relatedAvailable:result.relatedAvailable,radioAvailable:result.radioAvailable)
    }
}

actor RadioPoolBuilder {
    private enum Source {
        static let deezer = "deezer"
        static let listenBrainz = "listenbrainz"
        static let youTube = "youtube"
    }

    private let seed: SongItem
    private let allowExplicit: Bool
    private let source = DeezerStationSource()
    private let musicBrainz = MusicBrainzClient()
    private let seedArtistName: String
    private let seedArtistKey: String

    /// Artists linked to the seed, with the independent sources that agree.
    private var artistSources: [String: Set<String>] = [:]
    /// Deezer artist ids already turned into candidates.
    private var fetchedArtistIDs = Set<String>()
    private var radioLoadedArtistIDs = Set<String>()
    /// Related artists of every snapshot seen, for later expansions.
    private var relatedIndex: [String: [CatalogArtist]] = [:]
    /// Not-yet-fetched artists and how many fetched artists point at them.
    private var frontier: [String: (artist: CatalogArtist, count: Int)] = [:]
    private var knownKeys = Set<String>()
    private var knownTitles = Set<String>()
    private var knownArtists = Set<String>()
    /// Song key per title key, to recognise a co-listened song already pooled.
    private var keyByTitle: [String: String] = [:]
    /// Deezer artist id per song key, so re-centring does not search again.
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

    /// `quick` skips ListenBrainz and second-degree artists: used for
    /// one-off "similar songs" lists where a few requests are enough.
    func build(quick: Bool = false) async -> RadioPool {
        guard let artistID = await resolveArtistID(for: seed) else {
            Log.player.info("RADIO_POOL seed artist unresolved id=\(RadioKeys.key(seed))")
            return await fallback(around: seed)
        }
        guard let snapshot = await source.snapshot(artistID:artistID,name:seedArtistName,includeRadio:true) else {
            Log.player.info("RADIO_POOL native sources empty id=\(artistID)")
            return await fallback(around: seed)
        }
        register(snapshot, id: artistID)
        let artistName = seedArtistName.isEmpty ? snapshot.artist.name : seedArtistName

        let related = Array(snapshot.related.prefix(6))
        for artist in snapshot.related {
            addSource(Source.deezer, to: artist.name)
        }
        // Direct related artists beyond the first six are the best next
        // expansions: give them a head start in the frontier.
        for artist in snapshot.related.dropFirst(6) {
            noteFrontier(artist, weight: 3)
        }

        var pool = RadioPool()
        // Deezer's artist radio is the primary recommendation source. Its
        // actual artist credits establish the near ring before enrichment.
        addRadio(snapshot, linksSeed:true, to:&pool)
        let nativeCount = pool.candidates.count
        for (rank, song) in snapshot.topTracks.prefix(10).enumerated() {
            add(song, ring: .anchor, rank: rank, popularity: popularity(rank, of: 10), to: &pool)
        }
        // A useful native station should not wait for a large artist graph
        // or the external cache. Radio V2 still picks from this pool and the
        // normal background expansion enriches subsequent batches.
        if nativeCount >= 8, Set(pool.candidates.map(\.artistKey)).count >= 4 {
            Log.player.info("RADIO_POOL nativeReady \(summary(pool)) native=\(nativeCount)")
            return pool
        }

        async let albumSongs = albumTracks()
        async let relatedSnapshots = snapshots(related)
        async let listenBrainz = listenBrainzNames(artistName: artistName, enabled: !quick)
        let album = await albumSongs
        let nearSnapshots = await relatedSnapshots
        let similarNames = await listenBrainz
        for name in similarNames {
            addSource(Source.listenBrainz, to: name)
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

        // ListenBrainz co-listening and second-degree artists open discovery.
        let inPool = Set(pool.candidates.map(\.artistKey))
        let missingSimilar = similarNames
            .filter { !inPool.contains(TextMatch.normalizeArtist($0)) }
            .prefix(4)
        // Discovery: true second-degree artists, the ones no source links to
        // the seed. (The seed's own related artists also sit in the frontier
        // with a head start, but they are near, not discovery.)
        let secondDegree = takeFrontier(4, preferUnlinked: true)

        async let similarSongs = topSongs(for: Array(missingSimilar))
        async let discoverySnapshots = snapshots(secondDegree)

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
            if relatedIndex[anchorID] == nil || !radioLoadedArtistIDs.contains(anchorID),
               let snapshot = await source.snapshot(artistID:anchorID,
                name:song.artists.first?.name ?? "",includeRadio:!radioLoadedArtistIDs.contains(anchorID)) {
                register(snapshot, id: anchorID)
                addRadio(snapshot, linksSeed:anchorID == seed.artists.first?.id, hops:hops, to:&pool)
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

        async let expansionSnapshots = snapshots(targets)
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
    /// matched exactly in Deezer; songs already pooled are only marked.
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

    /// Last resort: only independently linked ListenBrainz artists. Never
    /// feed raw catalogue title/artist search results into Discovery.
    func fallback(around song: SongItem, depth: Int = 0) async -> RadioPool {
        let names = await listenBrainzNames(artistName:seedArtistName)
        for name in names { addSource(Source.listenBrainz, to:name) }
        var pool = RadioPool()
        let linked = names.filter { !knownArtists.contains(TextMatch.normalizeArtist($0)) }
        for (rank, track) in (await topSongs(for:Array(linked.prefix(6)))).enumerated() {
            add(track,ring:ring(forArtist:RadioKeys.artistKey(track)),rank:rank,
                popularity:0.6,hops:depth+1,to:&pool)
        }
        Log.player.info("RADIO_POOL verifiedFallback around=\(song.title) \(summary(pool))")
        return pool
    }

    private func addRadio(_ snapshot: DeezerStationSnapshot, linksSeed: Bool, hops: Int = 0, to pool: inout RadioPool) {
        for (rank, track) in snapshot.radioTracks.enumerated() {
            guard !RadioKeys.repeatsSeed(track,seed:seed), allowExplicit || !track.isExplicit,
                  !RadioRecordingPolicy.unrequestedUtilityTrack(title:TextMatch.normalize(track.title),
                    seedTitle:TextMatch.normalize(seed.title)) else { continue }
            if linksSeed, let name = track.artists.first?.name { addSource(Source.deezer,to:name) }
            let before = pool.candidates.count
            add(track,ring:ring(forArtist:RadioKeys.artistKey(track)),rank:rank,
                popularity:popularity(rank,of:max(snapshot.radioTracks.count,1)),hops:hops,
                to:&pool)
            if pool.candidates.count > before {
                Log.player.info("RADIO_NATIVE_ACCEPT id=\(RadioKeys.key(track)) title=\(track.title) artist=\(track.artists.first?.name ?? "")")
            }
        }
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
        guard !song.artists.isEmpty, !RadioKeys.artistKey(song).isEmpty,
              !RadioKeys.repeatsSeed(song,seed:seed),
              !RadioRecordingPolicy.unrequestedUtilityTrack(title:TextMatch.normalize(song.title),
                   seedTitle:TextMatch.normalize(seed.title)) else { return }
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

    private func register(_ snapshot: DeezerStationSnapshot, id: String) {
        let raw = Self.rawID(id)
        fetchedArtistIDs.insert(raw)
        frontier[raw] = nil
        if snapshot.relatedAvailable { relatedIndex[raw] = snapshot.related }
        if snapshot.radioAvailable { radioLoadedArtistIDs.insert(raw) }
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
        if let id = song.artists.first?.id, Self.validArtistID(id) {
            return id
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
        guard let client = DeezerNativeTransport.sharedCatalogue,
              let name = song.artists.first?.name, !name.isEmpty,
              let window = try? DeezerPageWindow(limit:20),
              let id = try? await client.resolveRadioArtist(name:name,window:window)
        else { return nil }
        return DeezerApolloMapper.id(.artist,id)
    }

    private static func validArtistID(_ id: String) -> Bool {
        guard id.hasPrefix("deezer:artist:"),
              let raw = Int64(id.dropFirst("deezer:artist:".count)), raw > 0 else { return false }
        return id == DeezerApolloMapper.id(.artist,raw)
    }

    private static func rawID(_ id: String) -> String { id }

    // MARK: - Network helpers

    private func albumTracks() async -> [SongItem] {
        guard let client = DeezerNativeTransport.sharedCatalogue,
              let key = seed.albumId, key.hasPrefix("deezer:album:"),
              let id = Int64(key.dropFirst("deezer:album:".count)), id > 0,
              key == DeezerApolloMapper.id(.album,id),
              let window = try? DeezerPageWindow(limit:20),
              case .relationTracks(let page) = try? await client.discover(.albumTracks(id:id),window:window)
        else { return [] }
        return page.items.compactMap { row in
            let track = CatalogTrack(id:DeezerApolloMapper.id(.track,row.id),source:.deezer,
                title:row.title,artists:row.artist.map { [DeezerApolloMapper.artist($0)] } ?? [],
                album:seed.album.map { CatalogAlbumRef(id:key,title:$0,artworkURL:nil) },
                durationMS:(row.duration ?? 0)*1000,isrc:DeezerApolloMapper.normalizedISRC(row.isrc),
                artworkURL:nil,externalURL:nil,isExplicit:row.explicitLyrics ?? true)
            return try? DeezerCatalogueUIMapper.song(from:track)
        }
    }

    private func snapshots(_ artists: [CatalogArtist]) async -> [(Int, DeezerStationSnapshot)] {
        var result: [(Int, DeezerStationSnapshot)] = []
        for (index,artist) in artists.enumerated() {
            guard !Task.isCancelled else { break }
            if let snapshot = await source.snapshot(artistID:artist.id,name:artist.name,includeRadio:false) {
                result.append((index,snapshot))
            }
        }
        return result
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
        var result: [SongItem] = []
        for pair in pairs {
            guard !Task.isCancelled else { break }
            if let song = await Self.catalogueSong(title:pair.title,artist:pair.artist,allowExplicit:allowExplicit) {
                result.append(song)
            }
        }
        return result
    }

    private func topSongs(for artistNames: [String]) async -> [SongItem] {
        var result: [SongItem] = []
        for name in artistNames {
            guard !Task.isCancelled else { break }
            if let song = await Self.catalogueTopSong(artistName:name,allowExplicit:allowExplicit) { result.append(song) }
        }
        return result
    }

    private static func searchTracks(_ query: String, limit: Int) async -> [SongItem] {
        guard let client = DeezerNativeTransport.sharedCatalogue,
              let window = try? DeezerPageWindow(limit:limit),
              case .tracks(let page) = try? await client.search(.track,query:query,window:window)
        else { return [] }
        return page.items.compactMap { try? DeezerCatalogueUIMapper.song(from:DeezerApolloMapper.track($0)) }
    }

    private static func catalogueSong(title: String, artist: String, allowExplicit: Bool) async -> SongItem? {
        let query = [title,artist].filter { !$0.isEmpty }.joined(separator:" ")
        guard !query.isEmpty else { return nil }
        let songs = await searchTracks(query,limit:5)
        let matches = songs.filter {
            TextMatch.normalize($0.title) == TextMatch.normalize(title) &&
            $0.artists.contains { TextMatch.normalizeArtist($0.name) == TextMatch.normalizeArtist(artist) } &&
            (allowExplicit || !$0.isExplicit)
        }
        return matches.count == 1 ? matches.first : nil
    }

    private static func catalogueTopSong(artistName: String, allowExplicit: Bool) async -> SongItem? {
        guard let client = DeezerNativeTransport.sharedCatalogue,
              let window = try? DeezerPageWindow(limit:20),
              let id = try? await client.resolveRadioArtist(name:artistName,window:window),
              case .tracks(let page) = try? await client.discover(.artistTop(id:id),window:window)
        else { return nil }
        return page.items.lazy.filter { $0.artist.id == id }
            .map(DeezerApolloMapper.track)
            .compactMap { try? DeezerCatalogueUIMapper.song(from:$0) }
            .first { allowExplicit || !$0.isExplicit }
    }
}
