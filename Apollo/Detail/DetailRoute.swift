//
//  DetailRoute.swift
//  Apollo
//
//  Created by 686udjie on 03/07/2026.
//

import Foundation
import SwiftUI

/// Route destinations for detail view navigation.
/// Used with NavigationStack + NavigationPath to push detail screens.
enum DetailRoute: Hashable, Identifiable {
    var id: String {
        switch self {
        case .songDetails(let song): return "song_details_\(song.videoId)"
        case .songAlbum(let song): return "song_album_\(song.videoId)"
        case .songArtist(let song, let name): return "song_artist_\(song.videoId)_\(name)"
        case .album(let browseId): return "album_\(browseId)"
        case .artist(let browseId): return "artist_\(browseId)"
        case .playlist(let playlistId): return "playlist_\(playlistId)"
        case .podcast(let browseId): return "podcast_\(browseId)"
        case .autoPlaylist(let route): return "autoPlaylist_\(String(describing: route))"
        case .history: return "history"
        case .settings: return "settings"
        case .downloads: return "downloads"
        case .libraryPlaylists: return "library_playlists"
        case .libraryArtists: return "library_artists"
        case .libraryAlbums: return "library_albums"
        case .libraryPodcasts: return "library_podcasts"
        case .librarySongs: return "library_songs"
        }
    }

    case album(browseId: String)
    case songDetails(SongItem)
    case songAlbum(SongItem)
    case songArtist(SongItem, name: String)
    case artist(browseId: String)
    case playlist(playlistId: String)
    case podcast(browseId: String)
    case autoPlaylist(AutoPlaylistRoute)
    case history
    case settings
    case downloads
    case libraryPlaylists
    case libraryArtists
    case libraryAlbums
    case libraryPodcasts
    case librarySongs
}

/// Shared view resolving a `DetailRoute` to its target destination view.
struct DetailRouteDestinationView: View {
    let route: DetailRoute
    @Environment(\.deezerDetails) private var deezerDetails

    var body: some View {
        switch route {
        case .songDetails(let song):
            if DeezerNavigation.blocksSong(song) { deezerUnavailable }
            else { SongDetailsView(song: song) }
        case .songAlbum(let song):
            if DeezerNavigation.blocksSong(song) {
                if let key = song.albumId, DeezerDetailTarget(key: key, kind: .album) != nil {
                    collection(key, kind: .album) { deezerUnavailable }
                } else { deezerUnavailable }
            } else { SongAlbumDestinationView(song: song) }
        case .songArtist(let song, let name):
            if DeezerNavigation.blocksSong(song) { deezerUnavailable }
            else { SongArtistDestinationView(song: song, artistName: name) }
        case .album(let browseId):
            collection(browseId, kind: .album) { AlbumDetailView(browseId: browseId) }
        case .artist(let browseId):
            collection(browseId, kind: .artist) { ArtistDetailView(browseId: browseId) }
        case .playlist(let playlistId):
            collection(playlistId, kind: .playlist) { PlaylistDetailView(playlistId: playlistId) }
        case .podcast(let browseId):
            PodcastDetailView(browseId: browseId)
        case .autoPlaylist(let autoRoute):
            PlaylistDetailView(autoPlaylistRoute: autoRoute)
        case .history:
            HistoryScreenView()
        case .settings:
            SettingsView()
        case .downloads:
            DownloadsView()
        case .libraryPlaylists:
            LibraryListScreen(kind: .playlists)
        case .libraryArtists:
            LibraryListScreen(kind: .artists)
        case .libraryAlbums:
            LibraryListScreen(kind: .albums)
        case .libraryPodcasts:
            LibraryListScreen(kind: .podcasts)
        case .librarySongs:
            LibrarySongsView()
        }
    }

    @ViewBuilder
    private func collection<Legacy: View>(_ key: String, kind: DeezerSearchKind,
                                           @ViewBuilder legacy: () -> Legacy) -> some View {
        if DeezerPlaybackBoundary.reserves(key) {
            if let target = DeezerDetailTarget(key: key, kind: kind), let deezerDetails {
                DeezerReadOnlyDetailView(target: target, composition: deezerDetails)
            } else { deezerUnavailable }
        } else { legacy() }
    }

    private var deezerUnavailable: some View {
        ContentUnavailableView("Catalogue unavailable", systemImage: "music.note",
                               description: Text("This Deezer destination is not enabled."))
    }
}

enum AutoPlaylistRoute: Hashable {
    case likedSongs
    case topSongs(limit: Int)
}

/// Dispatches a tapped `YTItem` to playback or a pushed detail route.
/// Collapses the per-tab `handleItemTap`/`openItem` switches (Home/Search/Explore).
enum YTItemRouter {
    static func route(
        _ item: YTItem,
        playSong: (SongItem) -> Void,
        appendRoute: (DetailRoute) -> Void
    ) {
        if DeezerNavigation.blocksItem(item) {
            switch item {
            case .album(let a) where DeezerDetailTarget(key: a.browseId, kind: .album) != nil:
                appendRoute(.album(browseId: a.browseId))
            case .artist(let a) where DeezerDetailTarget(key: a.browseId, kind: .artist) != nil:
                appendRoute(.artist(browseId: a.browseId))
            case .playlist(let p) where DeezerDetailTarget(key: p.id, kind: .playlist) != nil:
                appendRoute(.playlist(playlistId: p.id))
            default: break
            }
            return
        }
        switch item {
        case .song(let s):
            playSong(s)
        case .episode(let e):
            playSong(e.toSongItem())
        case .album(let a):
            appendRoute(.album(browseId: a.browseId))
        case .artist(let a):
            appendRoute(.artist(browseId: a.browseId))
        case .playlist(let p):
            appendRoute(.playlist(playlistId: p.id))
        case .podcast(let p):
            appendRoute(.podcast(browseId: p.browseId))
        }
    }
}

enum TopPeriod: String, CaseIterable, Hashable, Identifiable {
    case allTime = "All Time"
    case year = "Past Year"
    case month = "Past Month"
    case day = "Past 24 Hours"

    var id: String { rawValue }
    var displayName: String { rawValue }

    var dateFrom: Date {
        let now = Date()
        switch self {
        case .allTime: return Date.distantPast
        case .year: return Calendar.current.date(byAdding: .year, value: -1, to: now) ?? now
        case .month: return Calendar.current.date(byAdding: .month, value: -1, to: now) ?? now
        case .day: return Calendar.current.date(byAdding: .day, value: -1, to: now) ?? now
        }
    }
}


// An explicitly injected catalogue client is shared with the parent screen.
// No default factory, account session, playback, downloads or library mutations.
private struct DeezerDetailsKey: EnvironmentKey {
    static let defaultValue: DeezerDetailComposition? = nil
}
extension EnvironmentValues {
    var deezerDetails: DeezerDetailComposition? {
        get { self[DeezerDetailsKey.self] }
        set { self[DeezerDetailsKey.self] = newValue }
    }
}

private struct DeezerReadOnlyDetailView: View {
    let target: DeezerDetailTarget
    let composition: DeezerDetailComposition
    @State private var page: DeezerDetailPage?
    @State private var failed = false
    @State private var additionalTracks: [SongItem] = []
    @State private var nextOffset: Int?
    @State private var reachedBound = false
    @State private var moreRequest: UUID?
    @State private var moreFailed = false

    var body: some View {
        Group {
            if let page {
                List {
                    Text("Music metadata only · Playback not enabled")
                        .font(.footnote).foregroundStyle(.secondary)
                    if case .artist = page, page.isPartial {
                        Text("Showing the first page of artist results")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    switch page {
                    case .album(let p):
                        if let year = p.value.year { Text(String(year)) }
                        Section("Artists") {
                            ForEach(p.value.artists.indices, id: \.self) { i in
                                let artist = p.value.artists[i]
                                if let id = artist.id, DeezerDetailTarget(key: id, kind: .artist) != nil {
                                    NavigationLink(artist.name, value: DetailRoute.artist(browseId: id))
                                } else { Text(artist.name) }
                            }
                        }
                        tracks(p.value.songs + additionalTracks)
                        continuation
                    case .playlist(let p):
                        tracks(p.value.songs + additionalTracks)
                        continuation
                    case .artist(let p):
                        tracks(p.value.songs)
                        albums(p.value.albums, title: "Albums")
                        albums(p.value.singles, title: "Singles")
                        Section("Related artists") {
                            ForEach(p.value.relatedArtists.indices, id: \.self) { i in
                                let a = p.value.relatedArtists[i]
                                NavigationLink(a.name, value: DetailRoute.artist(browseId: a.browseId))
                            }
                        }
                        Section("Playlists") {
                            ForEach(p.value.playlists.indices, id: \.self) { i in
                                let list = p.value.playlists[i]
                                NavigationLink(list.title, value: DetailRoute.playlist(playlistId: list.id))
                            }
                        }
                    }
                }
            } else if failed {
                ContentUnavailableView("Catalogue unavailable", systemImage: "exclamationmark.triangle",
                                       description: Text("Could not load the Deezer metadata."))
            } else {
                ProgressView()
            }
        }
        .navigationTitle(page?.title ?? "Deezer")
        .task(id: target) {
            page = nil
            failed = false
            additionalTracks = []
            nextOffset = nil
            reachedBound = false
            moreRequest = nil
            moreFailed = false
            do {
                let loaded = try await composition.load(target)
                try Task.checkCancellation()
                page = loaded
                switch loaded {
                case .album(let p): nextOffset = p.nextOffset; reachedBound = p.reachedOffsetBound
                case .playlist(let p): nextOffset = p.nextOffset; reachedBound = p.reachedOffsetBound
                case .artist: break
                }
            } catch is CancellationError {
                // A disappearing or replaced view must not publish stale data.
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .task(id: moreRequest) {
            guard let request = moreRequest, let page, let offset = nextOffset else { return }
            defer { if moreRequest == request { moreRequest = nil } }
            do {
                let loaded = try await composition.moreTracks(target,initial:page,offset:offset)
                try Task.checkCancellation()
                guard moreRequest == request, nextOffset == offset else { return }
                additionalTracks.append(contentsOf:loaded.value)
                nextOffset = loaded.nextOffset
                reachedBound = loaded.reachedOffsetBound
            } catch is CancellationError {
                // Keep the previous pages; a replaced view cannot append.
            } catch {
                if !Task.isCancelled && moreRequest == request { moreFailed = true }
            }
        }
    }

    @ViewBuilder
    private var continuation: some View {
        if reachedBound {
            Text("Catalogue page limit reached")
                .font(.footnote).foregroundStyle(.secondary)
        } else if nextOffset != nil {
            if moreFailed {
                Text("Could not load more tracks. Previous results are preserved.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if moreRequest != nil {
                ProgressView()
            } else {
                Button(moreFailed ? "Retry" : "Load more tracks") {
                    moreFailed = false
                    moreRequest = UUID()
                }
            }
        }
    }

    private func tracks(_ rows: [SongItem]) -> some View {
        Section("Tracks") {
            if rows.isEmpty { Text("No tracks found").foregroundStyle(.secondary) }
            ForEach(rows.indices, id: \.self) { i in
                VStack(alignment: .leading) {
                    Text(rows[i].title)
                    Text(rows[i].artistNamesDisplay).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func albums(_ rows: [AlbumItem], title: String) -> some View {
        Section(title) {
            ForEach(rows.indices, id: \.self) { i in
                let a = rows[i]
                NavigationLink(a.title, value: DetailRoute.album(browseId: a.browseId))
            }
        }
    }
}
