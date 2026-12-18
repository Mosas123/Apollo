import Foundation

/// D2.0D: clean Deezer music projection into existing Apollo display models.
/// Not wired to live screens: qualified catalogue IDs still need detail/audio
/// routing before being handed to playback or sharing.
enum DeezerCatalogueUIMapper {
    private static func validate(_ id: String, kind: DeezerSearchKind) throws {
        let prefix = "deezer:\(kind.rawValue):"
        guard id.hasPrefix(prefix) else { throw CatalogError.invalidResponse }
        let raw = String(id.dropFirst(prefix.count))
        guard let number = Int64(raw), number > 0, String(number) == raw else {
            throw CatalogError.invalidResponse
        }
    }

    private static func artists(_ artists: [CatalogArtist]) throws -> [YTArtist] {
        try artists.map {
            try validate($0.id, kind: .artist)
            return YTArtist(name: $0.name, id: $0.id)
        }
    }

    static func song(from track: CatalogTrack) throws -> SongItem {
        guard track.source == .deezer, track.durationMS >= 0 else { throw CatalogError.invalidResponse }
        try validate(track.id, kind: .track)
        if let album = track.album { try validate(album.id, kind: .album) }
        return SongItem(
            videoId: track.id, title: track.title, artists: try artists(track.artists),
            album: track.album?.title, albumId: track.album?.id,
            duration: track.durationMS / 1000, thumbnailUrl: track.artworkURL?.absoluteString,
            isExplicit: track.isExplicit, playlistId: nil, isVideo: false,
            recordingPreference: .albumAudio, contentKind: .music,
            catalogID: track.id, isrc: track.isrc,
            explicitClassification: track.explicitClassification
        )
    }

    static func album(from album: CatalogAlbum) throws -> AlbumItem {
        guard album.source == .deezer else { throw CatalogError.invalidResponse }
        try validate(album.id, kind: .album)
        let year = album.releaseDate.flatMap { Int($0.prefix(4)) }.flatMap { (1901...2099).contains($0) ? $0 : nil }
        return AlbumItem(browseId: album.id, title: album.title,
                         artists: try artists(album.artists), year: year,
                         thumbnailUrl: album.artworkURL?.absoluteString,
                         playlistId: nil, isExplicit: false)
    }

    static func artist(from artist: CatalogArtist) throws -> ArtistItem {
        try validate(artist.id, kind: .artist)
        return ArtistItem(browseId: artist.id, name: artist.name,
                          thumbnailUrl: artist.artworkURL?.absoluteString, isSubscribed: false)
    }

    static func playlist(from playlist: CatalogPlaylist) throws -> PlaylistItem {
        guard playlist.source == .deezer else { throw CatalogError.invalidResponse }
        try validate(playlist.id, kind: .playlist)
        return PlaylistItem(id: playlist.id, title: playlist.title, author: playlist.owner,
                            thumbnailUrl: playlist.artworkURL?.absoluteString, songCount: nil)
    }

    static func searchSections(from results: CatalogSearchResults) throws -> [SearchSection] {
        // Music-only adapter must not silently discard unexpected nonmusic rows.
        guard results.podcasts.isEmpty, results.episodes.isEmpty, results.audiobooks.isEmpty else {
            throw CatalogError.unsupported
        }
        var sections: [SearchSection] = []
        if !results.tracks.isEmpty {
            sections.append(SearchSection(title: "Songs", items: try results.tracks.map { .song(try song(from: $0)) }))
        }
        if !results.albums.isEmpty {
            sections.append(SearchSection(title: "Albums", items: try results.albums.map { .album(try album(from: $0)) }))
        }
        if !results.artists.isEmpty {
            sections.append(SearchSection(title: "Artists", items: try results.artists.map { .artist(try artist(from: $0)) }))
        }
        if !results.playlists.isEmpty {
            sections.append(SearchSection(title: "Playlists", items: try results.playlists.map { .playlist(try playlist(from: $0)) }))
        }
        return sections
    }
}
