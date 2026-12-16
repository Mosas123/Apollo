import Foundation
import GRDB

enum NewUILibraryFilter: String, Hashable, CaseIterable, Identifiable {
    case all, songs, albums, artists, playlists

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .songs: "Songs"
        case .albums: "Albums"
        case .artists: "Artists"
        case .playlists: "Playlists"
        }
    }
}

enum NewUIRoute: Hashable {
    case album(String)
    case artist(String)
    case playlist(String)
    case settings
    case likedSongs
    case downloads
    case history
    case library(NewUILibraryFilter)
}

struct NewUIAlbumContent: Sendable {
    var title: String
    var subtitle: String
    var artwork: String?
    var year: Int?
    var songs: [SongItem]
    var sourceNote: String?
}

struct NewUIArtistContent: Sendable {
    var name: String
    var subtitle: String
    var artwork: String?
    var topSongs: [SongItem]
    var albums: [NewUIMediaCard]
    var sourceNote: String?
}

struct NewUIPlaylistContent: Sendable {
    var title: String
    var subtitle: String
    var artwork: String?
    var songs: [SongItem]
    var sourceNote: String?
}

struct NewUISearchBundle: Sendable {
    var songs: [SongItem] = []
    var albums: [NewUIMediaCard] = []
    var artists: [NewUIMediaCard] = []
    var playlists: [NewUIMediaCard] = []
    var note: String?

    var isEmpty: Bool {
        songs.isEmpty && albums.isEmpty && artists.isEmpty && playlists.isEmpty
    }
}

struct NewUICatalogShelf: Identifiable, Sendable {
    let id: String
    let title: String
    let songs: [SongItem]
    let cards: [NewUIMediaCard]
}

@MainActor
enum NewUIData {
    static func cards(section: HomePage.Section) -> NewUICatalogShelf {
        var songs: [SongItem] = []
        var cards: [NewUIMediaCard] = []
        for item in section.items {
            switch item {
            case .song(let song):
                songs.append(song)
            case .album(let album):
                cards.append(.init(kind: .album, id: album.browseId, title: album.title,
                                   subtitle: album.artists.map(\.name).joined(separator: ", "),
                                   artwork: album.thumbnailUrl))
            case .artist(let artist):
                cards.append(.init(kind: .artist, id: artist.browseId, title: artist.name,
                                   subtitle: "Artist", artwork: artist.thumbnailUrl))
            case .playlist(let playlist):
                cards.append(.init(kind: .playlist, id: playlist.id, title: playlist.title,
                                   subtitle: playlist.author, artwork: playlist.thumbnailUrl))
            case .podcast, .episode:
                continue
            }
        }
        return NewUICatalogShelf(id: section.title, title: section.title, songs: songs, cards: cards)
    }

    static func bundle(sections: [SearchSection]) -> NewUISearchBundle {
        var bundle = NewUISearchBundle()
        var seenSongs = Set<String>()
        var seenCards = Set<String>()
        for section in sections {
            for item in section.items {
                switch item {
                case .song(let song):
                    if seenSongs.insert(song.videoId).inserted { bundle.songs.append(song) }
                case .album(let album):
                    let card = NewUIMediaCard(kind: .album, id: album.browseId, title: album.title,
                                              subtitle: album.artists.map(\.name).joined(separator: ", "),
                                              artwork: album.thumbnailUrl)
                    if seenCards.insert("album:\(card.id)").inserted { bundle.albums.append(card) }
                case .artist(let artist):
                    let card = NewUIMediaCard(kind: .artist, id: artist.browseId, title: artist.name,
                                              subtitle: "Artist", artwork: artist.thumbnailUrl)
                    if seenCards.insert("artist:\(card.id)").inserted { bundle.artists.append(card) }
                case .playlist(let playlist):
                    let card = NewUIMediaCard(kind: .playlist, id: playlist.id, title: playlist.title,
                                              subtitle: playlist.author, artwork: playlist.thumbnailUrl)
                    if seenCards.insert("playlist:\(card.id)").inserted { bundle.playlists.append(card) }
                case .podcast, .episode:
                    continue
                }
            }
        }
        return bundle
    }

    static func songItems(_ entities: [SongEntity]) -> [SongItem] {
        entities.map { SongItem(entity: $0) }
    }

    static func likedSongs() async -> [SongItem] {
        let rows = (try? await DatabaseService.shared.fetchAllLikedSongs(sort: .recentlyAdded)) ?? []
        return songItems(rows)
    }

    static func recentSongs() async -> [SongItem] {
        let rows = (try? await DatabaseService.shared.fetchRecentSongs(days: 120, limit: 24)) ?? []
        return songItems(rows)
    }

    static func localAlbumSongs(title: String) async -> [SongItem] {
        let rows = (try? await DatabaseService.shared.fetchAll(
            SongEntity.self,
            sql: "SELECT * FROM song WHERE album_name = ? COLLATE NOCASE ORDER BY title COLLATE NOCASE LIMIT 200",
            arguments: [title]
        )) ?? []
        return songItems(rows)
    }

    static func localArtistSongs(name: String) async -> [SongItem] {
        let rows = (try? await DatabaseService.shared.fetchAll(
            SongEntity.self,
            sql: "SELECT * FROM song WHERE artist_name LIKE ? ORDER BY total_play_time DESC, title COLLATE NOCASE LIMIT 100",
            arguments: ["%\(name)%"]
        )) ?? []
        return songItems(rows)
    }

    static func localPlaylistSongs(id: String) async -> [SongItem] {
        let maps = (try? await DatabaseService.shared.fetchAll(
            PlaylistSongMap.self,
            sql: "SELECT * FROM playlist_song_map WHERE playlist_id = ? ORDER BY position ASC LIMIT 500",
            arguments: [id]
        )) ?? []
        var songs: [SongItem] = []
        for map in maps {
            guard let entity = try? await DatabaseService.shared.fetchOne(SongEntity.self, key: map.songId) else { continue }
            songs.append(SongItem(entity: entity))
        }
        return songs
    }

    static func loadAlbum(id: String, session: DeezerCatalogueScreenSession?) async -> NewUIAlbumContent? {
        if id.hasPrefix("deezer:album:"), let session {
            if let projection = try? await session.details.album(id) {
                let info = projection.value
                return NewUIAlbumContent(
                    title: info.title,
                    subtitle: info.artists.map(\.name).joined(separator: ", "),
                    artwork: info.thumbnailUrl,
                    year: info.year,
                    songs: info.songs,
                    sourceNote: nil
                )
            }
        }
        guard let entity = try? await DatabaseService.shared.fetchOne(AlbumEntity.self, key: id) else {
            return nil
        }
        let songs = await localAlbumSongs(title: entity.title)
        let artists = songs.first?.artists.map(\.name).joined(separator: ", ") ?? ""
        return NewUIAlbumContent(
            title: entity.title,
            subtitle: artists,
            artwork: entity.thumbnailUrl,
            year: nil,
            songs: songs,
            sourceNote: id.hasPrefix("deezer:album:") ? "Catalogue unavailable · showing local library" : nil
        )
    }

    static func loadArtist(id: String, session: DeezerCatalogueScreenSession?) async -> NewUIArtistContent? {
        if id.hasPrefix("deezer:artist:"), let session {
            if let projection = try? await session.details.artist(id) {
                let info = projection.value
                let albums = info.albums.map {
                    NewUIMediaCard(kind: .album, id: $0.browseId, title: $0.title,
                                   subtitle: $0.year.map(String.init), artwork: $0.thumbnailUrl)
                }
                let singles = info.singles.map {
                    NewUIMediaCard(kind: .album, id: $0.browseId, title: $0.title,
                                   subtitle: $0.year.map(String.init), artwork: $0.thumbnailUrl)
                }
                return NewUIArtistContent(
                    name: info.name,
                    subtitle: info.subscriberCountText ?? "Artist",
                    artwork: info.heroImageURL ?? info.thumbnailUrl,
                    topSongs: info.songs,
                    albums: albums + singles,
                    sourceNote: nil
                )
            }
        }
        guard let entity = try? await DatabaseService.shared.fetchOne(ArtistEntity.self, key: id) else {
            return nil
        }
        let songs = await localArtistSongs(name: entity.name)
        return NewUIArtistContent(
            name: entity.name,
            subtitle: "Artist",
            artwork: entity.thumbnailUrl,
            topSongs: songs,
            albums: [],
            sourceNote: id.hasPrefix("deezer:artist:") ? "Catalogue unavailable · showing local library" : nil
        )
    }

    static func loadPlaylist(id: String, session: DeezerCatalogueScreenSession?) async -> NewUIPlaylistContent? {
        if id.hasPrefix("deezer:playlist:"), let session {
            if let projection = try? await session.details.playlist(id) {
                let info = projection.value
                return NewUIPlaylistContent(
                    title: info.title,
                    subtitle: newUIPlural(info.songCount, "song"),
                    artwork: info.thumbnailUrl,
                    songs: info.songs,
                    sourceNote: nil
                )
            }
        }
        guard let entity = try? await DatabaseService.shared.fetchOne(PlaylistEntity.self, key: id) else {
            return nil
        }
        let songs = await localPlaylistSongs(id: id)
        return NewUIPlaylistContent(
            title: entity.name,
            subtitle: newUIPlural(songs.count, "song"),
            artwork: entity.thumbnailUrl,
            songs: songs,
            sourceNote: id.hasPrefix("deezer:playlist:") ? "Catalogue unavailable · showing local library" : nil
        )
    }

    static func play(_ songs: [SongItem], index: Int, context: String) {
        guard songs.indices.contains(index) else { return }
        PlaybackQueue.play(songs, startIndex: index, log: Log.player, context: context)
    }

    static func playShuffled(_ songs: [SongItem], context: String) {
        guard !songs.isEmpty else { return }
        PlaybackQueue.playShuffled(songs, log: Log.player, context: context)
    }
}
