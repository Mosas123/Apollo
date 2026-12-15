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
            if DeezerNavigation.blocksSong(song) {
                if let deezerDetails, let id = DeezerPlaybackBoundary.trackID(song.videoId),
                   song.catalogID == song.videoId {
                    DeezerTrackMetadataView(trackID:id,client:deezerDetails.client)
                } else { deezerUnavailable }
            } else { SongDetailsView(song: song) }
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
    @State private var artistCursors: [DeezerArtistRelation: Int] = [:]
    @State private var artistRequest: UUID?
    @State private var artistRelation: DeezerArtistRelation?
    @State private var artistFailure: DeezerArtistRelation?
    @State private var extraTop: [SongItem] = []
    @State private var extraAlbums: [AlbumItem] = []
    @State private var extraSingles: [AlbumItem] = []
    @State private var extraRelated: [ArtistItem] = []
    @State private var extraPlaylists: [PlaylistItem] = []
    private struct LibraryIntent: Equatable {
        let token = UUID()
        let key: String
        let action: DeezerLibraryAction
    }
    @State private var libraryIntent: LibraryIntent?
    @State private var libraryMessage: String?
    private struct PlaylistSelection: Identifiable {
        let song: SongItem
        var id: String { song.videoId }
    }
    @State private var playlistSelection: PlaylistSelection?

    var body: some View {
        Group {
            if let page {
                List {
                    Text("Music metadata only · Playback not enabled")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let libraryMessage {
                        Text(libraryMessage).font(.footnote).foregroundStyle(.secondary)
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
                        tracks(p.value.songs + extraTop)
                        artistContinuation(.top, title: "Load more tracks")
                        albums(p.value.albums + extraAlbums, title: "Albums")
                        albums(p.value.singles + extraSingles, title: "Singles")
                        artistContinuation(.releases, title: "Load more releases")
                        Section("Related artists") {
                            let rows = p.value.relatedArtists + extraRelated
                            ForEach(rows.indices, id: \.self) { i in
                                let a = rows[i]
                                NavigationLink(a.name, value: DetailRoute.artist(browseId: a.browseId))
                            }
                        }
                        artistContinuation(.related, title: "Load more related artists")
                        Section("Playlists") {
                            let rows = p.value.playlists + extraPlaylists
                            ForEach(rows.indices, id: \.self) { i in
                                let list = rows[i]
                                NavigationLink(list.title, value: DetailRoute.playlist(playlistId: list.id))
                            }
                        }
                        artistContinuation(.playlists, title: "Load more playlists")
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
            artistCursors = [:]
            artistRequest = nil
            artistRelation = nil
            artistFailure = nil
            extraTop = []
            extraAlbums = []
            extraSingles = []
            extraRelated = []
            extraPlaylists = []
            libraryIntent = nil
            libraryMessage = nil
            playlistSelection = nil
            do {
                let loaded = try await composition.load(target)
                try Task.checkCancellation()
                page = loaded
                switch loaded {
                case .album(let p): nextOffset = p.nextOffset; reachedBound = p.reachedOffsetBound
                case .playlist(let p): nextOffset = p.nextOffset; reachedBound = p.reachedOffsetBound
                case .artist(let p): artistCursors = p.cursors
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
        .task(id: artistRequest) {
            guard let request = artistRequest, let relation = artistRelation,
                  let offset = artistCursors[relation], case .artist(let initial)? = page else { return }
            defer { if artistRequest == request { artistRequest = nil; artistRelation = nil } }
            do {
                let result = try await composition.moreArtist(target,initial:initial,relation:relation,offset:offset)
                try Task.checkCancellation()
                guard artistRequest == request, artistCursors[relation] == offset else { return }
                switch result.value {
                case .top(let rows): extraTop.append(contentsOf:rows)
                case .releases(let albums,let singles):
                    extraAlbums.append(contentsOf:albums)
                    extraSingles.append(contentsOf:singles)
                case .related(let rows): extraRelated.append(contentsOf:rows)
                case .playlists(let rows): extraPlaylists.append(contentsOf:rows)
                }
                artistCursors[relation] = result.nextOffset
            } catch is CancellationError {
                // Retain earlier pages.
            } catch {
                if !Task.isCancelled && artistRequest == request { artistFailure = relation }
            }
        }
        .sheet(item: $playlistSelection) { selection in
            DeezerLocalPlaylistPicker(song:selection.song,client:composition.client)
        }
        .task(id: libraryIntent?.token) {
            guard let intent = libraryIntent else { return }
            defer { if libraryIntent == intent { libraryIntent = nil } }
            do {
                guard let id = DeezerPlaybackBoundary.trackID(intent.key) else {
                    throw DeezerLibraryIdentityError.invalidIdentity
                }
                let evidence: DeezerRecordingEvidence?
                if intent.action.requiresEvidence {
                    evidence = try await DeezerRecordingEvidenceLoader(catalogue:composition.client).load(trackID:id)
                } else {
                    evidence = nil
                }
                try Task.checkCancellation()
                guard libraryIntent == intent else { return }
                _ = try await DatabaseService.shared.applyDeezerLibraryAction(intent.action,key:intent.key,evidence:evidence)
                // Existing Library views reload these local state notifications.
                switch intent.action {
                case .favorite: NotificationCenter.default.post(name:Notification.Name("apollo.likeChanged"),object:nil)
                case .library: NotificationCenter.default.post(name:Notification.Name("apollo.libraryChanged"),object:nil)
                }
                guard !Task.isCancelled, libraryIntent == intent else { return }
                switch intent.action {
                case .favorite(true): libraryMessage = "Added to local favorites."
                case .favorite(false): libraryMessage = "Removed from local favorites."
                case .library(true): libraryMessage = "Added to local library."
                case .library(false): libraryMessage = "Removed from local library."
                }
            } catch is CancellationError {
                // A committed explicit local write is not rolled back by navigation.
            } catch {
                if !Task.isCancelled && libraryIntent == intent {
                    libraryMessage = "Could not update the local library."
                }
            }
        }
    }

    @ViewBuilder
    private func artistContinuation(_ relation: DeezerArtistRelation, title: String) -> some View {
        if artistCursors[relation] != nil {
            if artistFailure == relation {
                Text("Could not load more results. Previous results are preserved.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if artistRequest != nil && artistRelation == relation {
                ProgressView()
            } else {
                Button(artistFailure == relation ? "Retry" : title) {
                    artistFailure = nil
                    artistRelation = relation
                    artistRequest = UUID()
                }
                .disabled(artistRequest != nil)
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
                HStack {
                    VStack(alignment: .leading) {
                        Text(rows[i].title)
                        Text(rows[i].artistNamesDisplay).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if DeezerPlaybackBoundary.trackID(rows[i].videoId) != nil,
                       rows[i].catalogID == rows[i].videoId {
                        Menu {
                            NavigationLink("Track metadata",value:DetailRoute.songDetails(rows[i]))
                            libraryButton("Add to favorites", action:.favorite(true), song:rows[i])
                            libraryButton("Remove from favorites", action:.favorite(false), song:rows[i])
                            libraryButton("Add to library", action:.library(true), song:rows[i])
                            libraryButton("Remove from library", action:.library(false), song:rows[i])
                            Button("Manage local playlists") {
                                playlistSelection = .init(song:rows[i])
                            }
                        } label: {
                            Image(systemName:"ellipsis.circle")
                                .accessibilityLabel("Local library actions")
                        }
                        .disabled(libraryIntent != nil)
                    }
                }
            }
        }
    }

    private func libraryButton(_ title: String, action: DeezerLibraryAction, song: SongItem) -> some View {
        Button(title) {
            guard libraryIntent == nil else { return }
            libraryMessage = nil
            libraryIntent = .init(key:song.videoId,action:action)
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


/// Explicit local playlist picker for a canonical catalogue row. No remote
/// playlist mutation, download, player or account dependency.
private struct DeezerLocalPlaylistPicker: View {
    let song: SongItem
    let client: DeezerUnifiedCatalogue
    @Environment(\.dismiss) private var dismiss
    @State private var choices: [DeezerLocalPlaylistChoice] = []
    @State private var name = ""
    @State private var loading = true
    @State private var message: String?
    private struct Intent: Identifiable {
        let id = UUID()
        let action: DeezerLocalPlaylistAction
    }
    @State private var intent: Intent?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(song.title)
                    if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                }
                Section("Local playlists") {
                    if loading { ProgressView() }
                    else if choices.isEmpty { Text("No local playlists").foregroundStyle(.secondary) }
                    ForEach(choices) { choice in
                        Button {
                            intent = .init(action:choice.containsTrack ? .remove(choice.id) : .add(choice.id))
                        } label: {
                            HStack {
                                Text(choice.name)
                                Spacer()
                                Image(systemName:choice.containsTrack ? "checkmark.circle.fill" : "plus.circle")
                            }
                        }
                        .disabled(intent != nil || loading)
                    }
                }
                Section("New playlist") {
                    TextField("Playlist name",text:$name)
                    Button("Create and add song") { intent = .init(action:.create(name)) }
                        .disabled(loading || intent != nil || name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle("Local playlists")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.confirmationAction) { Button("Done") { dismiss() } } }
            .task { await reload() }
            .task(id:intent?.id) {
                guard let request = intent else { return }
                defer { if intent?.id == request.id { intent = nil } }
                do {
                    let evidence: DeezerRecordingEvidence?
                    if case .remove = request.action { evidence = nil }
                    else {
                        guard let id = DeezerPlaybackBoundary.trackID(song.videoId), song.catalogID == song.videoId else {
                            throw DeezerLibraryIdentityError.invalidIdentity
                        }
                        evidence = try await DeezerRecordingEvidenceLoader(catalogue:client).load(trackID:id)
                    }
                    try Task.checkCancellation()
                    guard intent?.id == request.id else { return }
                    try await DatabaseService.shared.applyDeezerLocalPlaylist(request.action,key:song.videoId,evidence:evidence)
                    NotificationCenter.default.post(name:Notification.Name("apollo.libraryChanged"),object:nil)
                    guard !Task.isCancelled, intent?.id == request.id else { return }
                    if case .create = request.action { name = "" }
                    message = "Local playlist updated."
                    await reload()
                } catch is CancellationError {
                    // Explicit committed writes survive dismissal.
                } catch {
                    if !Task.isCancelled && intent?.id == request.id { message = "Could not update the local playlist." }
                }
            }
        }
    }

    private func reload() async {
        loading = true
        defer { loading = false }
        do {
            let loaded = try await DatabaseService.shared.deezerLocalPlaylistChoices(for:song.videoId)
            try Task.checkCancellation()
            choices = loaded
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { message = "Could not load local playlists." }
        }
    }
}

/// Lazy metadata hydration only for a selected canonical song. Never calls
/// audio resolvers or writes provider identities into the legacy merger.
private struct DeezerTrackMetadataView: View {
    let trackID: Int64
    let client: DeezerUnifiedCatalogue
    @State private var track: CatalogTrack?
    @State private var enrichment: CatalogEnrichment?
    @State private var failed = false

    var body: some View {
        List {
            if let track {
                Section("Deezer") {
                    Text(track.title)
                    Text(track.artists.map(\.name).joined(separator:", "))
                    if let album = track.album { LabeledContent("Album",value:album.title) }
                    if track.durationMS > 0 { LabeledContent("Duration (s)",value:String(track.durationMS / 1000)) }
                    if let isrc = track.isrc { LabeledContent("ISRC",value:isrc) }
                }
                Section("Additional metadata") {
                    if let enrichment {
                        if let mbid = enrichment.mbid { LabeledContent("MusicBrainz recording",value:mbid) }
                        if let genre = enrichment.genre { LabeledContent("iTunes genre",value:genre) }
                        if let date = enrichment.releaseDate { LabeledContent("iTunes release date",value:date) }
                        if enrichment.mbid == nil && enrichment.genre == nil && enrichment.releaseDate == nil {
                            Text("No verified additional metadata").foregroundStyle(.secondary)
                        }
                    } else { ProgressView() }
                }
            } else if failed {
                ContentUnavailableView("Catalogue unavailable",systemImage:"music.note")
            } else { ProgressView() }
        }
        .navigationTitle("Track metadata")
        .task(id:trackID) {
            track = nil
            enrichment = nil
            failed = false
            do {
                let evidence = try await DeezerRecordingEvidenceLoader(catalogue:client).load(trackID:trackID)
                try Task.checkCancellation()
                track = evidence.catalogueTrack
                if let cached = await CatalogIdentityStore.deezerEnrichment(for:evidence.catalogueTrack) {
                    try Task.checkCancellation()
                    enrichment = cached
                } else {
                    let extra = await CatalogEnricher().enrich(evidence.catalogueTrack)
                    try Task.checkCancellation()
                    try? await CatalogIdentityStore.saveDeezerEnrichment(extra,for:evidence.catalogueTrack)
                    try Task.checkCancellation()
                    enrichment = extra
                }
            } catch is CancellationError {
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}
