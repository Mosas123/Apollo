import SwiftUI

struct NewUIDestinationView: View {
    let route: NewUIRoute
    let session: DeezerCatalogueScreenSession?

    var body: some View {
        switch route {
        case .album(let id):
            NewUIAlbumDetailView(id: id, session: session)
        case .artist(let id):
            NewUIArtistDetailView(id: id, session: session)
        case .playlist(let id):
            NewUIPlaylistDetailView(id: id, session: session)
        case .settings:
            NewUISettingsView()
        case .downloads:
            NewUIDownloadsView()
        case .history:
            HistoryScreenView()
        case .likedSongs:
            NewUILikedSongsView(session: session)
        case .library(let filter):
            NewUILibraryFilterView(filter: filter, session: session)
        case .radio:
            NewUIRadioView()
        case .explore:
            NewUIExploreView(session: session)
        case .playlistImport:
            NewUIPlaylistImportView()
        case .podcasts:
            NewUIPodcastsView()
        case .podcastShow(let id):
            NewUIPodcastShowView(browseId: id)
        }
    }
}

struct NewUIDetailHeader: View {
    let artwork: String?
    let title: String
    let subtitle: String
    var meta: String? = nil
    var circle = false

    var body: some View {
        VStack(spacing: 0) {
            NewUIArtwork(url: artwork, size: 196, radius: 18, circle: circle)
                .shadow(color: .black.opacity(0.45), radius: 22, y: 12)
                .padding(.top, 12)
            Text(title)
                .mono(.headlineMedium)
                .foregroundStyle(Mono.text)
                .multilineTextAlignment(.center)
                .padding(.top, 18)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .mono(.bodyLarge)
                    .foregroundStyle(Mono.muted)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)
            }
            if let meta, !meta.isEmpty {
                Text(meta)
                    .mono(.bodySmall)
                    .foregroundStyle(Mono.faint)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
    }
}

private struct NewUIDetailActions: View {
    let onPlay: () -> Void
    let onShuffle: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            NewUIPillButton(title: "Play", icon: "play.fill", filled: true, action: onPlay)
            NewUIPillButton(title: "Shuffle", icon: "shuffle", action: onShuffle)
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 8)
    }
}

struct NewUIAlbumDetailView: View {
    let id: String
    let session: DeezerCatalogueScreenSession?

    @State private var content: NewUIAlbumContent?
    @State private var isLoading = true
    @State private var nowPlaying = NowPlaying.shared

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if isLoading {
                    NewUILoadingState()
                } else if let content {
                    NewUIDetailHeader(
                        artwork: content.artwork,
                        title: content.title,
                        subtitle: content.subtitle,
                        meta: [content.year.map(String.init), content.songs.isEmpty ? nil : newUIPlural(content.songs.count, "song")]
                            .compactMap { $0 }.joined(separator: " · ")
                    )
                    NewUIDetailActions(
                        onPlay: { NewUIData.play(content.songs, index: 0, context: "Album") },
                        onShuffle: { NewUIData.playShuffled(content.songs, context: "Album shuffle") }
                    )
                    HStack(spacing: 10) {
                        NewUIDownloadAllButton(songs: content.songs)
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
                    if let note = content.sourceNote {
                        Text(note)
                            .mono(.bodySmall)
                            .foregroundStyle(Mono.muted)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 8)
                    }
                    if content.songs.isEmpty {
                        NewUIMessageState(icon: "music.note", title: "No tracks available", message: "This album has no playable tracks in the current library.")
                    } else {
                        ForEach(Array(content.songs.enumerated()), id: \.offset) { index, song in
                            NewUITrackRow(
                                song: song,
                                index: index,
                                isCurrent: nowPlaying.videoId == song.videoId,
                                isPlaying: nowPlaying.isPlaying,
                                onTap: { NewUIData.play(content.songs, index: index, context: "Album") }
                            )
                        }
                    }
                } else {
                    NewUIMessageState(icon: "square.stack", title: "Album unavailable", message: "Couldn't load this album.")
                }
                Color.clear.frame(height: 112)
            }
        }
        .scrollIndicators(.hidden)
        .background(Mono.black.ignoresSafeArea())
        .navigationTitle("Album")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Mono.black, for: .navigationBar)
        .task(id: id) { await load() }
    }

    private func load() async {
        isLoading = true
        content = await NewUIData.loadAlbum(id: id, session: session)
        isLoading = false
    }
}

struct NewUIArtistDetailView: View {
    let id: String
    let session: DeezerCatalogueScreenSession?

    @State private var content: NewUIArtistContent?
    @State private var isLoading = true
    @State private var nowPlaying = NowPlaying.shared

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if isLoading {
                    NewUILoadingState()
                } else if let content {
                    NewUIDetailHeader(
                        artwork: content.artwork,
                        title: content.name,
                        subtitle: content.subtitle,
                        circle: true
                    )
                    if !content.topSongs.isEmpty {
                        NewUIDetailActions(
                            onPlay: { NewUIData.play(content.topSongs, index: 0, context: "Artist") },
                            onShuffle: { NewUIData.playShuffled(content.topSongs, context: "Artist shuffle") }
                        )
                    }
                    if let note = content.sourceNote {
                        Text(note)
                            .mono(.bodySmall)
                            .foregroundStyle(Mono.muted)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 8)
                    }
                    if !content.topSongs.isEmpty {
                        NewUISectionHeader(title: "Top songs")
                        ForEach(Array(content.topSongs.enumerated()), id: \.offset) { index, song in
                            NewUITrackRow(
                                song: song,
                                index: index,
                                isCurrent: nowPlaying.videoId == song.videoId,
                                isPlaying: nowPlaying.isPlaying,
                                onTap: { NewUIData.play(content.topSongs, index: index, context: "Artist") }
                            )
                        }
                    }
                    if !content.albums.isEmpty {
                        NewUISectionHeader(title: "Discography")
                        NewUIMediaGrid(cards: content.albums)
                    }
                    if content.topSongs.isEmpty && content.albums.isEmpty {
                        NewUIMessageState(icon: "person.2", title: "Nothing here yet", message: "No songs or albums are available for this artist.")
                    }
                } else {
                    NewUIMessageState(icon: "person.2", title: "Artist unavailable", message: "Couldn't load this artist.")
                }
                Color.clear.frame(height: 112)
            }
        }
        .scrollIndicators(.hidden)
        .background(Mono.black.ignoresSafeArea())
        .navigationTitle("Artist")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Mono.black, for: .navigationBar)
        .task(id: id) { await load() }
    }

    private func load() async {
        isLoading = true
        content = await NewUIData.loadArtist(id: id, session: session)
        isLoading = false
    }
}

struct NewUIPlaylistDetailView: View {
    let id: String
    let session: DeezerCatalogueScreenSession?

    @Environment(\.dismiss) private var dismiss
    @State private var content: NewUIPlaylistContent?
    @State private var isLoading = true
    @State private var nowPlaying = NowPlaying.shared
    @State private var showAddSongs = false
    @State private var showRename = false
    @State private var editedName = ""
    @State private var showDelete = false
    @State private var actionError: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if isLoading {
                    NewUILoadingState()
                } else if let content {
                    NewUIDetailHeader(
                        artwork: content.artwork,
                        title: content.title,
                        subtitle: content.subtitle
                    )
                    if !content.songs.isEmpty {
                        NewUIDetailActions(
                            onPlay: { NewUIData.play(content.songs, index: 0, context: "Playlist") },
                            onShuffle: { NewUIData.playShuffled(content.songs, context: "Playlist shuffle") }
                        )
                    }
                    if content.isEditable || !content.songs.isEmpty {
                        HStack(spacing: 10) {
                            if content.isEditable {
                                NewUIPillButton(title: "Add songs", icon: "plus") {
                                    showAddSongs = true
                                }
                            }
                            NewUIDownloadAllButton(songs: content.songs)
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, content.songs.isEmpty ? 18 : 0)
                        .padding(.bottom, 8)
                    }
                    if let actionError {
                        Text(actionError)
                            .mono(.bodySmall)
                            .foregroundStyle(Mono.error)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 8)
                    }
                    if let note = content.sourceNote {
                        Text(note)
                            .mono(.bodySmall)
                            .foregroundStyle(Mono.muted)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 8)
                    }
                    if content.songs.isEmpty {
                        NewUIMessageState(
                            icon: "music.note.list",
                            title: "Empty playlist",
                            message: content.isEditable ? "Add songs from your library or your installed add-ons." : "There are no playable tracks here yet."
                        )
                    } else {
                        ForEach(Array(content.songs.enumerated()), id: \.offset) { index, song in
                            NewUITrackRow(
                                song: song,
                                index: index,
                                isCurrent: nowPlaying.videoId == song.videoId,
                                isPlaying: nowPlaying.isPlaying,
                                removeAction: content.isEditable ? {
                                    Task { await remove(song) }
                                } : nil,
                                onTap: { NewUIData.play(content.songs, index: index, context: "Playlist") }
                            )
                        }
                    }
                } else {
                    NewUIMessageState(icon: "music.note.list", title: "Playlist unavailable", message: "Couldn't load this playlist.")
                }
                Color.clear.frame(height: 112)
            }
        }
        .scrollIndicators(.hidden)
        .background(Mono.black.ignoresSafeArea())
        .navigationTitle("Playlist")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Mono.black, for: .navigationBar)
        .toolbar {
            if content?.isEditable == true {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button {
                            editedName = content?.title ?? ""
                            showRename = true
                        } label: {
                            Label("Rename Playlist", systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            showDelete = true
                        } label: {
                            Label("Delete Playlist", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Playlist options")
                }
            }
        }
        .task(id: id) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: NewUIData.playlistsChanged)) { _ in
            Task { await load() }
        }
        .sheet(isPresented: $showAddSongs) {
            NewUIAddSongsSheet(playlistId: id) {
                Task { await load() }
            }
        }
        .alert("Rename Playlist", isPresented: $showRename) {
            TextField("Playlist name", text: $editedName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                Task { await rename() }
            }
        }
        .confirmationDialog("Delete playlist?", isPresented: $showDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                Task { await deletePlaylist() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the playlist and its entries from this device.")
        }
    }

    private func load() async {
        isLoading = content == nil
        content = await NewUIData.loadPlaylist(id: id, session: session)
        isLoading = false
    }

    private func remove(_ song: SongItem) async {
        actionError = nil
        do {
            try await NewUIData.removeSong(songId: song.videoId, from: id)
            await load()
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func rename() async {
        actionError = nil
        do {
            try await NewUIData.renamePlaylist(id: id, newName: editedName)
            await load()
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func deletePlaylist() async {
        actionError = nil
        do {
            try await NewUIData.deletePlaylist(id: id)
            dismiss()
        } catch {
            actionError = error.localizedDescription
        }
    }
}
