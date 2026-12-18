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
                if DeezerNavigation.canSelectCanonicalSong(song), let deezerDetails,
                   let id = DeezerPlaybackBoundary.trackID(song.videoId) {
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
            if DeezerNavigation.blocksSong(song) {
                let ids = Set(song.artists.filter { $0.name == name }.compactMap(\.id))
                if ids.count == 1, let key = ids.first,
                   DeezerDetailTarget(key: key, kind: .artist) != nil {
                    collection(key, kind: .artist) { deezerUnavailable }
                } else { deezerUnavailable }
            } else { SongArtistDestinationView(song: song, artistName: name) }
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
            if let target = DeezerDetailTarget(key: key, kind: kind), deezerDetails != nil {
                switch target.kind {
                case .artist: ArtistDetailView(browseId: target.key)
                case .album: AlbumDetailView(browseId: target.key)
                case .playlist: PlaylistDetailView(playlistId: target.key)
                case .track: deezerUnavailable
                }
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
            case .song(let song) where DeezerNavigation.canSelectCanonicalSong(song):
                playSong(song)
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

/// Explicit local playlist picker for a canonical catalogue row. No remote
/// playlist mutation, download, player or account dependency.
struct DeezerLocalPlaylistPicker: View {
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
private struct CatalogRecordingAliasVerifierKey: EnvironmentKey {
    static let defaultValue: CatalogRecordingAliasVerifier? = nil
}
extension EnvironmentValues {
    var catalogRecordingAliasVerifier: CatalogRecordingAliasVerifier? {
        get { self[CatalogRecordingAliasVerifierKey.self] }
        set { self[CatalogRecordingAliasVerifierKey.self] = newValue }
    }
}

private struct DeezerTrackMetadataView: View {
    let trackID: Int64
    let client: DeezerUnifiedCatalogue
    @State private var track: CatalogTrack?
    @State private var enrichment: CatalogEnrichment?
    @State private var verifiedAlias: CatalogVerifiedRecordingAlias?
    @Environment(\.catalogRecordingAliasVerifier) private var aliasVerifier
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
                        if let mbid = enrichment.mbid, verifiedAlias == nil {
                            LabeledContent("MusicBrainz recording (supplemental)",value:mbid)
                        }
                        if let genre = enrichment.genre { LabeledContent("iTunes genre",value:genre) }
                        if let date = enrichment.releaseDate { LabeledContent("iTunes release date",value:date) }
                        if verifiedAlias == nil && enrichment.mbid == nil && enrichment.genre == nil && enrichment.releaseDate == nil {
                            Text("No verified additional metadata").foregroundStyle(.secondary)
                        }
                    } else { ProgressView() }
                    if let alias = verifiedAlias, alias.selectedID == track.id, alias.proof.valid(at: Date()) {
                        LabeledContent("Verified MusicBrainz recording",value:alias.proof.mbid.uuidString)
                        LabeledContent("Equivalent Deezer track",value:alias.alternate.id)
                        if let album = alias.alternate.album,
                           DeezerDetailTarget(key: album.id, kind: .album) != nil {
                            NavigationLink(value: DetailRoute.album(browseId: album.id)) {
                                LabeledContent("Other edition",value:album.title)
                            }
                        }
                    }
                }
            } else if failed {
                ContentUnavailableView("Catalogue unavailable",systemImage:"music.note")
            } else { ProgressView() }
        }
        .navigationTitle("Track metadata")
        .task(id:trackID) {
            track = nil
            enrichment = nil
            verifiedAlias = nil
            failed = false
            do {
                let start = ContinuousClock().now
                let evidence = try await DeezerRecordingEvidenceLoader(catalogue:client).load(trackID:trackID)
                try Task.checkCancellation()
                let elapsed = start.duration(to: ContinuousClock().now).components
                Log.player.info("CATALOGUE_DETAIL track dataMs=\(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000)")
                track = evidence.catalogueTrack
                var includeLegacyRecording = true
                if let aliasVerifier {
                    // Avoid a second legacy MB request when a distinct
                    // native candidate was evaluated or verification failed.
                    do {
                        let result = try await aliasVerifier.verify(evidence)
                        try Task.checkCancellation()
                        guard track?.id == evidence.catalogueID else { return }
                        switch result {
                        case .notApplicable: break
                        case .unverified: includeLegacyRecording = false
                        case .verified(let alias):
                            includeLegacyRecording = false
                            verifiedAlias = alias
                            Log.player.info("CATALOGUE_IDENTITY track verifiedRecordingAlias")
                        }
                    } catch is CancellationError { return }
                    catch {
                        includeLegacyRecording = false
                        Log.player.info("CATALOGUE_IDENTITY track alias unavailable")
                    }
                }
                try Task.checkCancellation()
                if let cached = await CatalogIdentityStore.deezerEnrichment(for:evidence.catalogueTrack) {
                    try Task.checkCancellation()
                    enrichment = cached
                } else {
                    let extra = await CatalogEnricher().enrich(evidence.catalogueTrack, includeDeezerRecording: includeLegacyRecording)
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
