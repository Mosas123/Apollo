import Combine
import SwiftUI

struct NewUILibraryView: View {
    let deezerSession: DeezerCatalogueScreenSession?

    @State private var path: [NewUIRoute] = []
    @State private var filter: NewUILibraryFilter = .all
    @State private var liked: [SongItem] = []
    @State private var albums: [AlbumEntity] = []
    @State private var artists: [ArtistEntity] = []
    @State private var playlists: [PlaylistEntity] = []
    @State private var isLoading = true
    @State private var showNewPlaylistAlert = false
    @State private var newPlaylistName = ""
    @State private var actionError: String?
    @State private var isSyncing = false
    @ObservedObject private var downloadManager = DownloadManager.shared
    @ObservedObject private var likeStore = LikeStore.shared

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    header
                    filterBar
                    if let actionError {
                        Text(actionError)
                            .mono(.bodySmall)
                            .foregroundStyle(Mono.error)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 6)
                    }
                    if isLoading {
                        NewUILoadingState()
                    } else {
                        switch filter {
                        case .all: allContent
                        case .songs: songsContent
                        case .albums: albumsContent
                        case .artists: artistsContent
                        case .playlists: playlistsContent
                        }
                    }
                    Color.clear.frame(height: 112)
                }
            }
            .scrollIndicators(.hidden)
            .background(Mono.black.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: NewUIRoute.self) { route in
                NewUIDestinationView(route: route, session: deezerSession)
            }
            .refreshable { await load() }
            .task { await load() }
            .onReceive(NotificationCenter.default.publisher(for: NewUIData.playlistsChanged)) { _ in
                Task { await load() }
            }
            .onReceive(likeStore.$liked.dropFirst()) { _ in
                Task { await load() }
            }
            .alert("New Playlist", isPresented: $showNewPlaylistAlert) {
                TextField("Playlist name", text: $newPlaylistName)
                Button("Cancel", role: .cancel) {}
                Button("Create") {
                    Task { await createPlaylist() }
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Text("Library")
                .mono(.headlineLarge)
                .foregroundStyle(Mono.text)
            Spacer()
            NewUIIconButton(icon: "plus", size: 19) {
                newPlaylistName = ""
                showNewPlaylistAlert = true
            }
            .accessibilityLabel("New playlist")
            Menu {
                Button {
                    path.append(.playlistImport)
                } label: {
                    Label("Import playlist", systemImage: "doc.badge.plus")
                }
                Button {
                    Task { await syncLibrary() }
                } label: {
                    Label(isSyncing ? "Syncing…" : "Sync library", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(isSyncing)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Mono.text)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Library options")
            NewUIIconButton(icon: "gearshape", size: 19) {
                path.append(.settings)
            }
            .accessibilityLabel("Settings")
        }
        .padding(.leading, 20)
        .padding(.trailing, 8)
        .padding(.top, 14)
        .padding(.bottom, 8)
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(NewUILibraryFilter.allCases) { item in
                    NewUIChip(title: item.title, selected: filter == item) {
                        withAnimation(.spring(ratio: 0.85, stiffness: 420)) { filter = item }
                    }
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollClipDisabled()
        .padding(.bottom, 10)
    }

    // MARK: - Sections

    @ViewBuilder private var allContent: some View {
        if liked.isEmpty && albums.isEmpty && artists.isEmpty && playlists.isEmpty {
            NewUIMessageState(
                icon: "music.note.list",
                title: "Your library is empty",
                message: "Songs you like, playlists, albums and artists you save will appear here."
            )
        }

        if !liked.isEmpty {
            NewUISectionHeader(title: "Liked Songs", action: "Play", onAction: {
                NewUIData.playShuffled(liked, context: "Library liked shuffle")
            })
            ForEach(Array(liked.prefix(6).enumerated()), id: \.element.videoId) { index, song in
                NewUITrackRow(song: song, index: nil, onTap: {
                    NewUIData.play(liked, index: index, context: "Library liked")
                })
            }
            if liked.count > 6 {
                NewUIPillButton(title: "Show all \(liked.count)", icon: "chevron.down") {
                    withAnimation(.spring(ratio: 0.85, stiffness: 420)) { filter = .songs }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
            }
        }

        if !playlists.isEmpty {
            NewUISectionHeader(title: "Playlists", action: "See all") {
                withAnimation(.spring(ratio: 0.85, stiffness: 420)) { filter = .playlists }
            }
            NewUIHScroller {
                ForEach(playlistCards) { card in
                    NavigationLink(value: card.route) {
                        NewUIMediaCardView(card: card)
                    }
                    .buttonStyle(PressStyle(scale: 0.96))
                }
            }
        }

        if !albums.isEmpty {
            NewUISectionHeader(title: "Albums", action: "See all") {
                withAnimation(.spring(ratio: 0.85, stiffness: 420)) { filter = .albums }
            }
            NewUIHScroller {
                ForEach(albumCards) { card in
                    NavigationLink(value: card.route) {
                        NewUIMediaCardView(card: card)
                    }
                    .buttonStyle(PressStyle(scale: 0.96))
                }
            }
        }

        if !artists.isEmpty {
            NewUISectionHeader(title: "Artists", action: "See all") {
                withAnimation(.spring(ratio: 0.85, stiffness: 420)) { filter = .artists }
            }
            NewUIHScroller {
                ForEach(artistCards) { card in
                    NavigationLink(value: card.route) {
                        NewUIMediaCardView(card: card)
                    }
                    .buttonStyle(PressStyle(scale: 0.96))
                }
            }
        }

        NewUISectionHeader(title: "Offline")
        Button {
            path.append(.downloads)
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(hex: 0x38BDF8).opacity(0.18))
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Color(hex: 0x38BDF8))
                }
                .frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Downloads")
                        .mono(.titleMedium)
                        .foregroundStyle(Mono.text)
                    Text(newUIPlural(downloadManager.tracks.count, "downloaded track"))
                        .mono(.bodySmall)
                        .foregroundStyle(Mono.muted)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Mono.faint)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.985))
    }

    @ViewBuilder private var songsContent: some View {
        if liked.isEmpty {
            NewUIMessageState(icon: "heart", title: "No liked songs", message: "Songs you like are saved here.")
        } else {
            HStack(spacing: 10) {
                NewUIPillButton(title: "Play", icon: "play.fill", filled: true) {
                    NewUIData.play(liked, index: 0, context: "Library songs")
                }
                NewUIPillButton(title: "Shuffle", icon: "shuffle") {
                    NewUIData.playShuffled(liked, context: "Library songs shuffle")
                }
                NewUIDownloadAllButton(songs: liked)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 10)
            ForEach(Array(liked.enumerated()), id: \.element.videoId) { index, song in
                NewUITrackRow(song: song, index: index, onTap: {
                    NewUIData.play(liked, index: index, context: "Library songs")
                })
            }
        }
    }

    @ViewBuilder private var albumsContent: some View {
        if albums.isEmpty {
            NewUIMessageState(icon: "square.stack", title: "No albums", message: "Albums you save appear here.")
        } else {
            NewUIMediaGrid(cards: albumCards)
        }
    }

    @ViewBuilder private var artistsContent: some View {
        if artists.isEmpty {
            NewUIMessageState(icon: "person.2", title: "No artists", message: "Artists you follow appear here.")
        } else {
            NewUIMediaGrid(cards: artistCards)
        }
    }

    @ViewBuilder private var playlistsContent: some View {
        if playlists.isEmpty {
            NewUIMessageState(icon: "music.note.list", title: "No playlists", message: "Playlists you save or create appear here.")
        } else {
            NewUIMediaGrid(cards: playlistCards)
        }
    }

    private var albumCards: [NewUIMediaCard] {
        albums.map {
            NewUIMediaCard(kind: .album, id: $0.id, title: $0.title,
                           subtitle: $0.songCount > 0 ? newUIPlural($0.songCount, "song") : nil,
                           artwork: $0.thumbnailUrl)
        }
    }

    private var artistCards: [NewUIMediaCard] {
        artists.map {
            NewUIMediaCard(kind: .artist, id: $0.id, title: $0.name, subtitle: "Artist", artwork: $0.thumbnailUrl)
        }
    }

    private var playlistCards: [NewUIMediaCard] {
        playlists.map {
            NewUIMediaCard(kind: .playlist, id: $0.id, title: $0.name,
                           subtitle: $0.remoteSongCount.map { newUIPlural($0, "song") },
                           artwork: $0.thumbnailUrl)
        }
    }

    private func syncLibrary() async {
        guard !isSyncing else { return }
        isSyncing = true
        actionError = nil
        await SyncBridge.checkAndSyncIfStale()
        await load()
        isSyncing = false
    }

    private func createPlaylist() async {
        actionError = nil
        do {
            let playlist = try await NewUIData.createPlaylist(name: newPlaylistName)
            await load()
            filter = .playlists
            path.append(.playlist(playlist.id))
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func load() async {
        async let likedTask = NewUIData.likedSongs()
        async let albumsTask = DatabaseService.shared.fetchAll(AlbumEntity.self)
        async let artistsTask = DatabaseService.shared.fetchAll(ArtistEntity.self)
        async let playlistsTask = DatabaseService.shared.fetchAll(PlaylistEntity.self)

        liked = await likedTask
        let allAlbums = (try? await albumsTask) ?? []
        let allArtists = (try? await artistsTask) ?? []
        let allPlaylists = (try? await playlistsTask) ?? []
        albums = Array(allAlbums.prefix(60))
        artists = Array(allArtists.prefix(60))
        playlists = Array(allPlaylists.prefix(60))
        isLoading = false
    }
}

struct NewUIMediaGrid: View {
    let cards: [NewUIMediaCard]

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14),
    ]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
            ForEach(cards) { card in
                NavigationLink(value: card.route) {
                    VStack(alignment: .leading, spacing: 8) {
                        NewUIFlexibleArtwork(url: card.artwork, circle: card.circle)
                            .shadow(color: .black.opacity(0.35), radius: 10, y: 6)
                        Text(card.title)
                            .mono(.titleSmall)
                            .foregroundStyle(Mono.text)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        if let subtitle = card.subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .mono(.bodySmall)
                                .foregroundStyle(Mono.muted)
                                .lineLimit(1)
                        }
                    }
                }
                .buttonStyle(PressStyle(scale: 0.96))
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 6)
    }
}

struct NewUILibraryFilterView: View {
    let filter: NewUILibraryFilter
    let session: DeezerCatalogueScreenSession?

    @State private var liked: [SongItem] = []
    @State private var albums: [AlbumEntity] = []
    @State private var artists: [ArtistEntity] = []
    @State private var playlists: [PlaylistEntity] = []
    @State private var isLoading = true

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if isLoading {
                    NewUILoadingState()
                } else {
                    switch filter {
                    case .songs, .all:
                        songsList
                    case .albums:
                        albumsList
                    case .artists:
                        artistsList
                    case .playlists:
                        playlistsList
                    }
                }
                Color.clear.frame(height: 112)
            }
        }
        .scrollIndicators(.hidden)
        .background(Mono.black.ignoresSafeArea())
        .navigationTitle(filter.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Mono.black, for: .navigationBar)
        .task { await load() }
    }

    @ViewBuilder private var songsList: some View {
        if liked.isEmpty {
            NewUIMessageState(icon: "heart", title: "No liked songs")
        } else {
            ForEach(Array(liked.enumerated()), id: \.element.videoId) { index, song in
                NewUITrackRow(song: song, index: index, onTap: {
                    NewUIData.play(liked, index: index, context: "Library liked")
                })
            }
        }
    }

    @ViewBuilder private var albumsList: some View {
        if albums.isEmpty {
            NewUIMessageState(icon: "square.stack", title: "No albums")
        } else {
            let cards = albums.map {
                NewUIMediaCard(kind: .album, id: $0.id, title: $0.title,
                               subtitle: $0.songCount > 0 ? newUIPlural($0.songCount, "song") : nil,
                               artwork: $0.thumbnailUrl)
            }
            NewUIMediaGrid(cards: cards)
        }
    }

    @ViewBuilder private var artistsList: some View {
        if artists.isEmpty {
            NewUIMessageState(icon: "person.2", title: "No artists")
        } else {
            let cards = artists.map {
                NewUIMediaCard(kind: .artist, id: $0.id, title: $0.name, subtitle: "Artist", artwork: $0.thumbnailUrl)
            }
            NewUIMediaGrid(cards: cards)
        }
    }

    @ViewBuilder private var playlistsList: some View {
        if playlists.isEmpty {
            NewUIMessageState(icon: "music.note.list", title: "No playlists")
        } else {
            let cards = playlists.map {
                NewUIMediaCard(kind: .playlist, id: $0.id, title: $0.name,
                               subtitle: $0.remoteSongCount.map { newUIPlural($0, "song") },
                               artwork: $0.thumbnailUrl)
            }
            NewUIMediaGrid(cards: cards)
        }
    }

    private func load() async {
        async let likedTask = NewUIData.likedSongs()
        async let albumsTask = DatabaseService.shared.fetchAll(AlbumEntity.self)
        async let artistsTask = DatabaseService.shared.fetchAll(ArtistEntity.self)
        async let playlistsTask = DatabaseService.shared.fetchAll(PlaylistEntity.self)

        liked = await likedTask
        albums = Array(((try? await albumsTask) ?? []).prefix(200))
        artists = Array(((try? await artistsTask) ?? []).prefix(200))
        playlists = Array(((try? await playlistsTask) ?? []).prefix(200))
        isLoading = false
    }
}

struct NewUILikedSongsView: View {
    let session: DeezerCatalogueScreenSession?
    @State private var songs: [SongItem] = []
    @State private var isLoading = true
    @ObservedObject private var likeStore = LikeStore.shared

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if isLoading {
                    NewUILoadingState()
                } else if songs.isEmpty {
                    NewUIMessageState(icon: "heart", title: "No liked songs", message: "Songs you like are saved here.")
                } else {
                    HStack(spacing: 10) {
                        NewUIPillButton(title: "Play", icon: "play.fill", filled: true) {
                            NewUIData.play(songs, index: 0, context: "Liked songs")
                        }
                        NewUIPillButton(title: "Shuffle", icon: "shuffle") {
                            NewUIData.playShuffled(songs, context: "Liked songs shuffle")
                        }
                        NewUIDownloadAllButton(songs: songs)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 10)
                    ForEach(Array(songs.enumerated()), id: \.element.videoId) { index, song in
                        NewUITrackRow(song: song, index: index, onTap: {
                            NewUIData.play(songs, index: index, context: "Liked songs")
                        })
                    }
                }
                Color.clear.frame(height: 112)
            }
        }
        .scrollIndicators(.hidden)
        .background(Mono.black.ignoresSafeArea())
        .navigationTitle("Liked Songs")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Mono.black, for: .navigationBar)
        .task {
            songs = await NewUIData.likedSongs()
            isLoading = false
        }
        .onReceive(likeStore.$liked.dropFirst()) { _ in
            Task {
                songs = await NewUIData.likedSongs()
            }
        }
    }
}
