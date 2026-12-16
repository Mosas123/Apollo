import SwiftUI

struct NewUIAddToPlaylistSheet: View {
    let song: SongItem

    @Environment(\.dismiss) private var dismiss
    @State private var playlists: [PlaylistEntity] = []
    @State private var added = Set<String>()
    @State private var isLoading = true
    @State private var showNewPrompt = false
    @State private var newName = ""
    @State private var errorText: String?

    var body: some View {
        ZStack {
            Mono.black.ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Add to playlist")
                            .mono(.headlineSmall)
                            .foregroundStyle(Mono.text)
                        Text(song.title)
                            .mono(.bodySmall)
                            .foregroundStyle(Mono.muted)
                            .lineLimit(1)
                    }
                    Spacer()
                    NewUIIconButton(icon: "plus", size: 17) {
                        newName = ""
                        showNewPrompt = true
                    }
                    .accessibilityLabel("New playlist")
                    NewUIIconButton(icon: "xmark", size: 16) { dismiss() }
                        .accessibilityLabel("Close")
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 10)

                if let errorText {
                    Text(errorText)
                        .mono(.bodySmall)
                        .foregroundStyle(Mono.error)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 6)
                }

                if isLoading {
                    NewUILoadingState()
                    Spacer()
                } else if playlists.isEmpty {
                    NewUIMessageState(
                        icon: "music.note.list",
                        title: "No playlists yet",
                        message: "Create a playlist to start adding songs.",
                        actionTitle: "New playlist"
                    ) {
                        newName = ""
                        showNewPrompt = true
                    }
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(playlists, id: \.id) { playlist in
                                playlistRow(playlist)
                            }
                        }
                        .padding(.bottom, 24)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task { await reload() }
        .alert("New Playlist", isPresented: $showNewPrompt) {
            TextField("Playlist name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                Task { await createAndAdd() }
            }
        } message: {
            Text("Adds “\(song.title)” once created.")
        }
    }

    private func playlistRow(_ playlist: PlaylistEntity) -> some View {
        let isAdded = added.contains(playlist.id)
        return Button {
            Task { await add(playlist) }
        } label: {
            HStack(spacing: 12) {
                NewUIArtwork(url: playlist.thumbnailUrl, size: 46, radius: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Text(playlist.name)
                        .mono(.titleSmall)
                        .foregroundStyle(Mono.text)
                        .lineLimit(1)
                    Text(playlist.remoteSongCount.map { newUIPlural($0, "song") } ?? "Playlist")
                        .mono(.bodySmall)
                        .foregroundStyle(Mono.muted)
                }
                Spacer()
                Image(systemName: isAdded ? "checkmark.circle.fill" : "plus.circle")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(isAdded ? Color(hex: 0x34D399) : Mono.muted)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.985))
        .disabled(isAdded)
    }

    private func reload() async {
        playlists = (try? await DatabaseService.shared.fetchPlaylists(limit: 100)) ?? []
        isLoading = false
    }

    private func add(_ playlist: PlaylistEntity) async {
        guard !added.contains(playlist.id) else { return }
        errorText = nil
        do {
            try await NewUIData.addSong(song, to: playlist.id)
            added.insert(playlist.id)
            await reload()
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func createAndAdd() async {
        do {
            let playlist = try await NewUIData.createPlaylist(name: newName)
            try await NewUIData.addSong(song, to: playlist.id)
            added.insert(playlist.id)
            await reload()
        } catch {
            errorText = error.localizedDescription
        }
    }
}

struct NewUIAddSongsSheet: View {
    let playlistId: String
    let onDone: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var submittedQuery = ""
    @State private var localSongs: [SongItem] = []
    @State private var externalSongs: [SongItem] = []
    @State private var searchSongs: [SongItem] = []
    @State private var added = Set<String>()
    @State private var isLoading = true
    @State private var isSearching = false
    @State private var errorText: String?
    @FocusState private var focused: Bool

    private var showingSearch: Bool {
        !submittedQuery.isEmpty
    }

    private var visibleSongs: [SongItem] {
        showingSearch ? searchSongs : localSongs
    }

    var body: some View {
        ZStack {
            Mono.black.ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Text("Add songs")
                        .mono(.headlineSmall)
                        .foregroundStyle(Mono.text)
                    Spacer()
                    NewUIIconButton(icon: "xmark", size: 16) {
                        onDone()
                        dismiss()
                    }
                    .accessibilityLabel("Close")
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 8)

                searchField

                if let errorText {
                    Text(errorText)
                        .mono(.bodySmall)
                        .foregroundStyle(Mono.error)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.top, 6)
                }

                if isLoading || isSearching {
                    NewUILoadingState()
                    Spacer()
                } else if visibleSongs.isEmpty {
                    NewUIMessageState(
                        icon: "magnifyingglass",
                        title: showingSearch ? "No results" : "No songs",
                        message: showingSearch ? "Try another title, artist or album." : "Songs in your library will appear here."
                    )
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if showingSearch && !externalSongs.isEmpty {
                                Text("From add-ons & open catalogues")
                                    .mono(.labelSmall)
                                    .foregroundStyle(Mono.faint)
                                    .padding(.horizontal, 20)
                                    .padding(.top, 10)
                                    .padding(.bottom, 2)
                                ForEach(externalSongs, id: \.videoId) { song in
                                    songRow(song)
                                }
                                if !visibleSongs.isEmpty {
                                    Text("Your library")
                                        .mono(.labelSmall)
                                        .foregroundStyle(Mono.faint)
                                        .padding(.horizontal, 20)
                                        .padding(.top, 14)
                                        .padding(.bottom, 2)
                                }
                            }
                            ForEach(visibleSongs, id: \.videoId) { song in
                                songRow(song)
                            }
                        }
                        .padding(.bottom, 24)
                    }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task { await loadInitial() }
        .onSubmit(of: .text) { submit() }
        .onChange(of: query) { _, newValue in
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                submittedQuery = ""
                externalSongs = []
                searchSongs = []
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Mono.muted)
            TextField("", text: $query, prompt: Text("Search songs or artists").foregroundStyle(Mono.faint))
                .mono(.bodyMedium)
                .foregroundStyle(Mono.text)
                .tint(Mono.text)
                .focused($focused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit { submit() }
            if focused || showingSearch {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Mono.faint)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 42)
        .background(Mono.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    private func songRow(_ song: SongItem) -> some View {
        let isAdded = added.contains(song.videoId)
        return HStack(spacing: 12) {
            NewUIArtwork(url: song.thumbnailUrl, size: 46, radius: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title)
                    .mono(.titleSmall)
                    .foregroundStyle(Mono.text)
                    .lineLimit(1)
                Text(song.artists.isEmpty ? "Unknown artist" : song.artists.map(\.name).joined(separator: ", "))
                    .mono(.bodySmall)
                    .foregroundStyle(Mono.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            if song.duration > 0 {
                Text(newUIFormatDuration(seconds: song.duration))
                    .mono(.bodySmall)
                    .foregroundStyle(Mono.faint)
                    .monospacedDigit()
            }
            Button {
                Task { await add(song) }
            } label: {
                Image(systemName: isAdded ? "checkmark.circle.fill" : "plus.circle")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(isAdded ? Color(hex: 0x34D399) : Mono.muted)
                    .frame(width: 38, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isAdded)
            .accessibilityLabel(isAdded ? "Added" : "Add \(song.title)")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 7)
    }

    private func loadInitial() async {
        let rows = (try? await DatabaseService.shared.fetchAll(
            SongEntity.self,
            sql: "SELECT * FROM song WHERE title != '' ORDER BY create_date DESC LIMIT 80"
        )) ?? []
        localSongs = NewUIData.songItems(rows)
        isLoading = false
    }

    private func submit() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        focused = false
        submittedQuery = text
        Task { await search(text) }
    }

    private func search(_ text: String) async {
        isSearching = true
        errorText = nil
        let local = try? await SearchService.shared.localSearch(query: text)
        let localMatches = local.map { NewUIData.songItems($0.songs) } ?? []
        let external = await NewUIData.externalSongs(query: text)
        guard text == submittedQuery, !Task.isCancelled else { return }
        let localIds = Set(localMatches.map(\.videoId))
        searchSongs = localMatches
        externalSongs = external.filter { !localIds.contains($0.videoId) }
        isSearching = false
    }

    private func add(_ song: SongItem) async {
        guard !added.contains(song.videoId) else { return }
        errorText = nil
        do {
            try await NewUIData.addSong(song, to: playlistId)
            added.insert(song.videoId)
            onDone()
        } catch {
            errorText = error.localizedDescription
        }
    }
}
