import Foundation

// D2.0C: real Apollo catalogue adapter; no UI caller or native exchange.
// Uses the actual CatalogSource and unified injected client, not a model copy.
enum DeezerApolloMapper {
    static func id(_ kind: DeezerSearchKind, _ raw: Int64) -> String {
        "deezer:\(kind.rawValue):\(raw)"
    }

    static func artwork(_ value: String?) -> URL? {
        guard let value, let parts = URLComponents(string: value),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil else { return nil }
        return parts.url
    }

    static func normalizedISRC(_ value: String?) -> String? {
        guard let value else { return nil }
        let code = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard code.range(of: "^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$", options: .regularExpression) != nil,
              code.utf8.count == 12 else { return nil }
        return code
    }

    static func artist(_ a: DeezerSearchArtist) -> CatalogArtist {
        CatalogArtist(id: id(.artist, a.id), name: a.name, artworkURL: artwork(a.pictureXL))
    }

    static func track(_ t: DeezerSearchTrack) -> CatalogTrack {
        let album = t.album.map {
            CatalogAlbumRef(id: id(.album, $0.id), title: $0.title,
                            artworkURL: artwork($0.coverXL) ?? artwork($0.coverBig))
        }
        return CatalogTrack(id: id(.track, t.id), source: .deezer, title: t.title,
                            artists: [artist(t.artist)], album: album,
                            durationMS: t.durationMS ?? 0, isrc: normalizedISRC(t.isrc),
                            artworkURL: album?.artworkURL, externalURL: nil,
                            isExplicit: t.explicitLyrics ?? true, explicitClassification: t.explicitLyrics)
    }

    /// Radio rows may be sparse; an absent artist must not be guessed from
    /// the station seed. Preserve the track's own catalogue identity.
    static func radioTrack(_ row: DeezerDetailTrackRow) -> CatalogTrack? {
        guard row.valid, let artist = row.artist else { return nil }
        let album = row.album.map {
            CatalogAlbumRef(id:id(.album,$0.id),title:$0.title,
                            artworkURL:artwork($0.coverXL) ?? artwork($0.coverBig))
        }
        return CatalogTrack(id:id(.track,row.id),source:.deezer,title:row.title,
                            artists:[Self.artist(artist)],album:album,
                            durationMS:(row.duration ?? 0)*1000,isrc:normalizedISRC(row.isrc),
                            artworkURL:album?.artworkURL,externalURL:nil,isExplicit:row.explicitLyrics ?? true, explicitClassification:row.explicitLyrics)
    }

    static func album(_ a: DeezerAlbumSearchItem) -> CatalogAlbum {
        CatalogAlbum(id: id(.album, a.id), source: .deezer, title: a.title,
                     artists: a.artist.map { [artist($0)] } ?? [],
                     releaseDate: a.releaseDate,
                     artworkURL: artwork(a.coverXL) ?? artwork(a.coverBig), externalURL: nil)
    }

    static func artist(_ a: DeezerArtistSearchItem) -> CatalogArtist {
        CatalogArtist(id: id(.artist, a.id), name: a.name, artworkURL: artwork(a.pictureXL))
    }

    static func playlist(_ p: DeezerPlaylistSearchItem) -> CatalogPlaylist {
        CatalogPlaylist(id: id(.playlist, p.id), source: .deezer, title: p.title,
                        owner: p.creator?.name, artworkURL: artwork(p.pictureXL), externalURL: nil)
    }
}

// Music search only. No alternate catalogue fallback or native default.
// Serial requests obey the unified client's shared admission policy. Failure of
// any requested section is explicit; no silently empty section on error.
struct DeezerApolloSearchAdapter: CatalogSearching {
    let source: CatalogSource = .deezer
    private let client: DeezerUnifiedCatalogue

    init(client: DeezerUnifiedCatalogue) { self.client = client }

    func search(_ query: String, limit: Int) async throws -> CatalogSearchResults {
        let window = try DeezerPageWindow(limit: limit)
        var results = CatalogSearchResults()
        guard case .tracks(let tracks) = try await client.search(.track, query: query, window: window),
              case .albums(let albums) = try await client.search(.album, query: query, window: window),
              case .artists(let artists) = try await client.search(.artist, query: query, window: window),
              case .playlists(let playlists) = try await client.search(.playlist, query: query, window: window)
        else { throw CatalogError.invalidResponse }
        try Task.checkCancellation()
        results.tracks = tracks.items.map(DeezerApolloMapper.track)
        results.albums = albums.items.map(DeezerApolloMapper.album)
        results.artists = artists.items.map(DeezerApolloMapper.artist)
        results.playlists = playlists.items.filter { $0.isPublic != false }.map(DeezerApolloMapper.playlist)
        return results
    }
}
