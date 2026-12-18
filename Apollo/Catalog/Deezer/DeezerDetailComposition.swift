import Foundation

/// First-page projection, not a complete collection or a playback queue.
struct DeezerCollectionProjection<Value> {
    let value: Value
    let nextOffset: Int?
    let reachedOffsetBound: Bool
}

struct DeezerArtistProjection {
    let value: ArtistDetailInfo
    let topNextOffset: Int?
    let albumsNextOffset: Int?
    let relatedNextOffset: Int?
    let playlistsNextOffset: Int?
}

/// Injected composition only. No runtime screen activation or transport.
@MainActor
struct DeezerDetailComposition {
    let client: DeezerUnifiedCatalogue

    static func rawID(_ key: String, kind: DeezerSearchKind) throws -> Int64 {
        let prefix = "deezer:\(kind.rawValue):"
        guard key.hasPrefix(prefix) else { throw CatalogError.invalidResponse }
        let raw = String(key.dropFirst(prefix.count))
        guard let id = Int64(raw), id > 0, String(id) == raw else { throw CatalogError.invalidResponse }
        return id
    }

    private func song(_ row: DeezerDetailTrackRow, parent: CatalogAlbumRef? = nil) throws -> SongItem {
        // Parent album metadata is known for album relations. Never invent
        // performer credits from the album artist, or an album for a playlist.
        let album = row.album.map {
            CatalogAlbumRef(id: DeezerApolloMapper.id(.album,$0.id), title:$0.title,
                            artworkURL:DeezerApolloMapper.artwork($0.coverXL) ?? DeezerApolloMapper.artwork($0.coverBig))
        } ?? parent
        let track = CatalogTrack(id:DeezerApolloMapper.id(.track,row.id),source:.deezer,title:row.title,
            artists:row.artist.map { [DeezerApolloMapper.artist($0)] } ?? [],album:album,
            durationMS:(row.duration ?? 0) * 1000,isrc:DeezerApolloMapper.normalizedISRC(row.isrc),
            artworkURL:album?.artworkURL ?? parent?.artworkURL,externalURL:nil,isExplicit:row.explicitLyrics ?? true, explicitClassification:row.explicitLyrics)
        return try DeezerCatalogueUIMapper.song(from:track)
    }

    private func duration(_ songs: [SongItem]) throws -> Int {
        var sum = 0
        for song in songs {
            let (next, overflow) = sum.addingReportingOverflow(song.duration)
            guard !overflow else { throw CatalogError.invalidResponse }
            sum = next
        }
        return sum
    }

    func album(_ key: String, limit: Int = 50) async throws -> DeezerCollectionProjection<AlbumDetailInfo> {
        let id = try Self.rawID(key,kind:.album), window = try DeezerPageWindow(limit:limit)
        try Task.checkCancellation()
        guard case .album(let a) = try await client.detail(.album,id:id) else { throw CatalogError.invalidResponse }
        try Task.checkCancellation()
        guard case .relationTracks(let page) = try await client.discover(.albumTracks(id:id),window:window) else {
            throw CatalogError.invalidResponse
        }
        try Task.checkCancellation()
        let cover = DeezerApolloMapper.artwork(a.coverXL) ?? DeezerApolloMapper.artwork(a.coverBig)
        let parent = CatalogAlbumRef(id:key,title:a.title,artworkURL:cover)
        let songs = try page.items.map { try song($0,parent:parent) }
        let artists = a.artist.map { [YTArtist(name:$0.name,id:DeezerApolloMapper.id(.artist,$0.id))] } ?? []
        let value = AlbumDetailInfo(title:a.title,artists:artists,
            year:a.releaseDate.flatMap { Int($0.prefix(4)) }.flatMap { (1901...2099).contains($0) ? $0 : nil },
            songCount:page.total ?? a.trackCount ?? songs.count,duration:try duration(songs),
            thumbnailUrl:cover?.absoluteString,playlistId:nil,browseId:key,songs:songs,
            genre:a.genres?.data.first(where: { $0.id > 0 })?.name)
        return .init(value:value,nextOffset:page.nextOffset,reachedOffsetBound:page.reachedOffsetBound)
    }

    func playlist(_ key: String, limit: Int = 50) async throws -> DeezerCollectionProjection<PlaylistDetailInfo> {
        let id = try Self.rawID(key,kind:.playlist), window = try DeezerPageWindow(limit:limit)
        try Task.checkCancellation()
        guard case .playlist(let p) = try await client.detail(.playlist,id:id), p.isPublic == true else {
            throw CatalogError.unsupported
        }
        try Task.checkCancellation()
        guard case .relationTracks(let page) = try await client.discover(.playlistTracks(id:id),window:window) else {
            throw CatalogError.invalidResponse
        }
        try Task.checkCancellation()
        let songs = try page.items.map { try song($0) }
        let value = PlaylistDetailInfo(title:p.title,authorName:nil,authorBrowseId:nil,authorAvatarUrl:nil,
            descriptionText:nil,songCount:page.total ?? p.trackCount ?? songs.count,duration:try duration(songs),
            thumbnailUrl:nil,playlistId:key,songs:songs)
        return .init(value:value,nextOffset:page.nextOffset,reachedOffsetBound:page.reachedOffsetBound)
    }

    /// Use the exact catalogue track's verified credits, never a global
    /// name search to infer which artist performed a recording.
    func artistDestinations(trackKey: String, name: String) async throws -> [ArtistItem] {
        let id = try Self.rawID(trackKey, kind: .track)
        let wanted = TextMatch.normalizeArtist(name)
        guard !wanted.isEmpty else { return [] }
        let evidence = try await DeezerRecordingEvidenceLoader(catalogue: client).load(trackID: id)
        return try evidence.performers.filter {
            TextMatch.normalizeArtist($0.name) == wanted
        }.map { try DeezerCatalogueUIMapper.artist(from: $0) }
    }

    func albumDestination(trackKey: String) async throws -> String? {
        let id = try Self.rawID(trackKey, kind: .track)
        let evidence = try await DeezerRecordingEvidenceLoader(catalogue: client).load(trackID: id)
        return evidence.album?.id
    }

    private func releaseGroups(_ rows: [DeezerAlbumSearchItem]) throws -> (albums: [AlbumItem], singles: [AlbumItem]) {
        var albums: [AlbumItem] = [], singles: [AlbumItem] = []
        for row in rows {
            let item = try DeezerCatalogueUIMapper.album(from: DeezerApolloMapper.album(row))
            let type = row.recordType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if type == "single" || type == "ep" { singles.append(item) }
            else { albums.append(item) }
        }
        return (albums, singles)
    }

    func artist(_ key: String, limit: Int = 20) async throws -> DeezerArtistProjection {
        let id = try Self.rawID(key,kind:.artist), w = try DeezerPageWindow(limit:limit)
        try Task.checkCancellation()
        guard case .artist(let a) = try await client.detail(.artist,id:id) else { throw CatalogError.invalidResponse }
        try Task.checkCancellation()
        guard case .tracks(let top) = try await client.discover(.artistTop(id:id),window:w) else { throw CatalogError.invalidResponse }
        try Task.checkCancellation()
        guard case .albums(let releases) = try await client.discover(.artistAlbums(id:id),window:w) else { throw CatalogError.invalidResponse }
        try Task.checkCancellation()
        guard case .artists(let related) = try await client.discover(.artistRelated(id:id),window:w) else { throw CatalogError.invalidResponse }
        try Task.checkCancellation()
        guard case .playlists(let lists) = try await client.discover(.artistPlaylists(id:id),window:w) else { throw CatalogError.invalidResponse }
        try Task.checkCancellation()
        let songs = try top.items.map { try DeezerCatalogueUIMapper.song(from:DeezerApolloMapper.track($0)) }
        let (albums, singles) = try releaseGroups(releases.items)
        let artists = try related.items.map { try DeezerCatalogueUIMapper.artist(from:DeezerApolloMapper.artist($0)) }
        let playlists = try lists.items.filter { $0.isPublic == true }.map { try DeezerCatalogueUIMapper.playlist(from:DeezerApolloMapper.playlist($0)) }
        let cover = DeezerApolloMapper.artwork(a.pictureXL)?.absoluteString
        let value = ArtistDetailInfo(name:a.name,thumbnailUrl:cover,subscriberCountText:a.fanCount.map { "\($0) fans" },
            descriptionText:nil,isSubscribed:false,browseId:key,songs:songs,albums:albums,singles:singles,
            playlists:playlists,relatedArtists:artists,heroImageResolved:true)
        return .init(value:value,topNextOffset:top.nextOffset,albumsNextOffset:releases.nextOffset,
                     relatedNextOffset:related.nextOffset,playlistsNextOffset:lists.nextOffset)
    }

    /// Editorial IDs are not genre IDs. Explicit scope only; no fabricated
    /// personalized feed or inferred mapping between directories.
    func editorial(_ scope: DeezerExploreScope, limit: Int = 20) async throws -> [HomePage.Section] {
        guard case .editorial(let id) = scope, id >= 0 else { throw CatalogError.invalidResponse }
        let w = try DeezerPageWindow(limit:limit)
        try Task.checkCancellation()
        guard case .albums(let selection) = try await client.discover(.editorialSelection(id:id),window:w) else { throw CatalogError.invalidResponse }
        try Task.checkCancellation()
        guard case .albums(let releases) = try await client.discover(.editorialReleases(id:id),window:w) else { throw CatalogError.invalidResponse }
        try Task.checkCancellation()
        return try [("Editorial picks",selection.items),("New releases",releases.items)].compactMap { title, items in
            guard !items.isEmpty else { return nil }
            return HomePage.Section(title:title,items:try items.map { .album(try DeezerCatalogueUIMapper.album(from:DeezerApolloMapper.album($0))) })
        }
    }
}

 
/// A validated read-only detail destination. Tracks and unsupported kinds
/// deliberately cannot enter this screen or the independent audio resolver.
struct DeezerDetailTarget: Hashable, Sendable {
    let key: String
    let kind: DeezerSearchKind

    init?(key: String, kind: DeezerSearchKind) {
        guard kind != .track else { return nil }
        let prefix = "deezer:\(kind.rawValue):"
        guard key.hasPrefix(prefix) else { return nil }
        let raw = String(key.dropFirst(prefix.count))
        guard !raw.isEmpty, raw.utf8.allSatisfy({ (48...57).contains($0) }),
              let id = Int64(raw), id > 0, String(id) == raw else { return nil }
        self.key = key
        self.kind = kind
    }
}

enum DeezerDetailPage {
    case album(DeezerCollectionProjection<AlbumDetailInfo>)
    case artist(DeezerArtistProjection)
    case playlist(DeezerCollectionProjection<PlaylistDetailInfo>)

    var title: String {
        switch self {
        case .album(let p): return p.value.title
        case .artist(let p): return p.value.name
        case .playlist(let p): return p.value.title
        }
    }

    var isPartial: Bool {
        switch self {
        case .album(let p): return p.nextOffset != nil || p.reachedOffsetBound
        case .playlist(let p): return p.nextOffset != nil || p.reachedOffsetBound
        case .artist(let p):
            return [p.topNextOffset, p.albumsNextOffset, p.relatedNextOffset, p.playlistsNextOffset].contains { $0 != nil }
        }
    }
}

extension DeezerDetailComposition {
    func load(_ target: DeezerDetailTarget) async throws -> DeezerDetailPage {
        try Task.checkCancellation()
        switch target.kind {
        case .album: return .album(try await album(target.key))
        case .artist: return .artist(try await artist(target.key))
        case .playlist: return .playlist(try await playlist(target.key))
        case .track: throw CatalogError.unsupported
        }
    }
}


/// Explicit next-page composition. Keep the original parent identity and
/// playlist order; never follow a server-supplied URL or invent artist credits.
extension DeezerDetailComposition {
    func moreTracks(_ target: DeezerDetailTarget, initial: DeezerDetailPage,
                    offset: Int, limit: Int = 50) async throws -> DeezerCollectionProjection<[SongItem]> {
        try Task.checkCancellation()
        guard offset > 0 else { throw DeezerRouteError.invalidOffset }
        let window = try DeezerPageWindow(offset:offset,limit:limit)
        let parent: CatalogAlbumRef?
        let route: DeezerDiscoveryRoute
        switch (target.kind, initial) {
        case (.album, .album(let page)) where page.value.browseId == target.key:
            let id = try Self.rawID(target.key,kind:.album)
            parent = CatalogAlbumRef(id:target.key,title:page.value.title,
                artworkURL:page.value.thumbnailUrl.flatMap { URL(string:$0) })
            route = .albumTracks(id:id)
        case (.playlist, .playlist(let page)) where page.value.playlistId == target.key:
            let id = try Self.rawID(target.key,kind:.playlist)
            parent = nil
            route = .playlistTracks(id:id)
        default: throw CatalogError.invalidResponse
        }
        guard case .relationTracks(let page) = try await client.discover(route,window:window) else {
            throw CatalogError.invalidResponse
        }
        try Task.checkCancellation()
        return .init(value:try page.items.map { try song($0,parent:parent) },
                     nextOffset:page.nextOffset,reachedOffsetBound:page.reachedOffsetBound)
    }
}


/// Independent cursors for each artist relation. Albums and singles share
/// one provider cursor, including rows filtered out of either display group.
enum DeezerArtistRelation: String, CaseIterable, Hashable, Sendable {
    case top, releases, related, playlists
}

enum DeezerArtistRelationRows {
    case top([SongItem])
    case releases(albums: [AlbumItem], singles: [AlbumItem])
    case related([ArtistItem])
    case playlists([PlaylistItem])
}

extension DeezerArtistProjection {
    var cursors: [DeezerArtistRelation: Int] {
        var result: [DeezerArtistRelation: Int] = [:]
        result[.top] = topNextOffset
        result[.releases] = albumsNextOffset
        result[.related] = relatedNextOffset
        result[.playlists] = playlistsNextOffset
        return result
    }
}

extension DeezerDetailComposition {
    func moreArtist(_ target: DeezerDetailTarget, initial: DeezerArtistProjection,
                    relation: DeezerArtistRelation, offset: Int, limit: Int = 20)
                    async throws -> DeezerCollectionProjection<DeezerArtistRelationRows> {
        try Task.checkCancellation()
        guard target.kind == .artist, initial.value.browseId == target.key else {
            throw CatalogError.invalidResponse
        }
        guard offset > 0 else { throw DeezerRouteError.invalidOffset }
        let id = try Self.rawID(target.key,kind:.artist)
        let window = try DeezerPageWindow(offset:offset,limit:limit)
        let route: DeezerDiscoveryRoute
        switch relation {
        case .top: route = .artistTop(id:id)
        case .releases: route = .artistAlbums(id:id)
        case .related: route = .artistRelated(id:id)
        case .playlists: route = .artistPlaylists(id:id)
        }
        let result = try await client.discover(route,window:window)
        try Task.checkCancellation()
        // These relation pages expose nextOffset, but not an explicit
        // truncation flag. A nil cursor is not a completeness guarantee.
        switch (relation,result) {
        case (.top,.tracks(let page)):
            return .init(value:.top(try page.items.map { try DeezerCatalogueUIMapper.song(from:DeezerApolloMapper.track($0)) }),
                         nextOffset:page.nextOffset,reachedOffsetBound:false)
        case (.releases,.albums(let page)):
            let (albums, singles) = try releaseGroups(page.items)
            return .init(value:.releases(albums:albums,singles:singles),nextOffset:page.nextOffset,reachedOffsetBound:false)
        case (.related,.artists(let page)):
            return .init(value:.related(try page.items.map { try DeezerCatalogueUIMapper.artist(from:DeezerApolloMapper.artist($0)) }),
                         nextOffset:page.nextOffset,reachedOffsetBound:false)
        case (.playlists,.playlists(let page)):
            return .init(value:.playlists(try page.items.filter { $0.isPublic == true }.map { try DeezerCatalogueUIMapper.playlist(from:DeezerApolloMapper.playlist($0)) }),
                         nextOffset:page.nextOffset,reachedOffsetBound:false)
        default: throw CatalogError.invalidResponse
        }
    }
}


/// A single catalogue actor for the lifetime of an explicitly selected
/// screen session. All projections share the same cache and admission.
@MainActor
struct DeezerCatalogueScreenSession {
    let client: DeezerUnifiedCatalogue

    var screen: DeezerScreenComposition { .init(client:client) }
    var details: DeezerDetailComposition { .init(client:client) }
    var evidence: DeezerRecordingEvidenceLoader { .init(catalogue:client) }
}
