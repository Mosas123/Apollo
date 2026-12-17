import SwiftUI

struct NewUISearchView: View {
    let deezerSession: DeezerCatalogueScreenSession?

    @State private var path: [NewUIRoute] = []
    @State private var query = ""
    @State private var submittedQuery = ""
    @State private var bundle = NewUISearchBundle()
    @State private var recentSearches: [String] = []
    @State private var isSearching = false
    @State private var statusNote: String?
    @State private var errorText: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Text("Search")
                        .mono(.headlineLarge)
                        .foregroundStyle(Mono.text)
                        .padding(.leading, 20)
                        .padding(.trailing, 20)
                        .padding(.top, 14)
                        .padding(.bottom, 10)
                    searchField
                    if let statusNote, !submittedQuery.isEmpty {
                        Text(statusNote)
                            .mono(.bodySmall)
                            .foregroundStyle(Mono.muted)
                            .padding(.horizontal, 20)
                            .padding(.top, 10)
                    }
                    if let errorText {
                        Text(errorText)
                            .mono(.bodySmall)
                            .foregroundStyle(Mono.error)
                            .padding(.horizontal, 20)
                            .padding(.top, 10)
                    }
                    content
                    Color.clear.frame(height: 112)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollIndicators(.hidden)
            .background(Mono.black.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: NewUIRoute.self) { route in
                NewUIDestinationView(route: route, session: deezerSession)
            }
            .task {
                recentSearches = NewUIData.recentSearches()
            }
        }
    }

    // MARK: - Search field

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Mono.muted)
            TextField(
                "",
                text: $query,
                prompt: Text("Artists, songs or albums").foregroundStyle(Mono.faint)
            )
            .mono(.bodyLarge)
            .foregroundStyle(Mono.text)
            .tint(Mono.text)
            .focused($focused)
            .submitLabel(.search)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .onSubmit { submit() }
            .onChange(of: query) { _, newValue in
                if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    resetSearch()
                }
            }
            if !query.isEmpty {
                Button {
                    query = ""
                    resetSearch()
                    focused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Mono.faint)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
        .background(Mono.raised, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Mono.line, lineWidth: 0.5))
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
    }

    // MARK: - Content

    @ViewBuilder private var content: some View {
        if isSearching {
            NewUILoadingState()
        } else if submittedQuery.isEmpty {
            idleContent
        } else if bundle.isEmpty {
            NewUIMessageState(
                icon: "magnifyingglass",
                title: "No results",
                message: statusNote ?? "Nothing matched “\(submittedQuery)”."
            )
        } else {
            resultsContent
        }
    }

    private var idleContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            podcastsCard
            if !recentSearches.isEmpty {
                HStack {
                    Text("Recent searches")
                        .mono(.titleMedium)
                        .foregroundStyle(Mono.text)
                    Spacer()
                    Button("Clear") {
                        NewUIData.clearSearchHistory()
                        recentSearches = []
                    }
                    .mono(.bodyMedium)
                    .foregroundStyle(Mono.muted)
                }
                .padding(.horizontal, 20)
                .padding(.top, 24)
                .padding(.bottom, 8)

                ForEach(recentSearches, id: \.self) { term in
                    recentRow(term)
                }
            }
        }
    }

    private var podcastsCard: some View {
        NavigationLink(value: NewUIRoute.podcasts) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Mono.elevated)
                    Image(systemName: "mic.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Mono.text)
                }
                .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Podcasts")
                        .mono(.titleMedium)
                        .foregroundStyle(Mono.text)
                    Text("Top shows, genres and episodes")
                        .mono(.bodySmall)
                        .foregroundStyle(Mono.muted)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Mono.faint)
            }
            .padding(12)
            .background(Mono.raised, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Mono.line, lineWidth: 0.5))
            .padding(.horizontal, 16)
            .padding(.top, 10)
        }
        .buttonStyle(PressStyle(scale: 0.985))
    }

    private func recentRow(_ term: String) -> some View {
        HStack(spacing: 12) {
            Button {
                startSearch(term)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Mono.muted)
                        .frame(width: 22)
                    Text(term)
                        .mono(.bodyLarge)
                        .foregroundStyle(Mono.text)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                NewUIData.removeSearch(term)
                recentSearches = NewUIData.recentSearches()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Mono.faint)
                    .frame(width: 36, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(term) from recent searches")
        }
        .padding(.leading, 20)
        .padding(.trailing, 8)
        .frame(height: 52)
    }

    @ViewBuilder private var resultsContent: some View {
        if !bundle.songs.isEmpty {
            NewUISectionHeader(title: "Songs")
            ForEach(Array(bundle.songs.enumerated()), id: \.element.videoId) { index, song in
                NewUISongRow(
                    song: song,
                    isPlaying: false,
                    onTap: { NewUIData.play(bundle.songs, index: index, context: "Search songs") }
                )
            }
        }
        if !bundle.externalSongs.isEmpty {
            NewUISectionHeader(title: "From add-ons & open catalogues")
            ForEach(Array(bundle.externalSongs.enumerated()), id: \.element.videoId) { index, song in
                NewUISongRow(
                    song: song,
                    onTap: { NewUIData.play(bundle.externalSongs, index: index, context: "Search external") }
                )
            }
        }
        if !bundle.albums.isEmpty {
            NewUISectionHeader(title: "Albums")
            cardScroller(bundle.albums)
        }
        if !bundle.artists.isEmpty {
            NewUISectionHeader(title: "Artists")
            cardScroller(bundle.artists)
        }
        if !bundle.playlists.isEmpty {
            NewUISectionHeader(title: "Playlists")
            cardScroller(bundle.playlists)
        }
    }

    private func cardScroller(_ cards: [NewUIMediaCard]) -> some View {
        NewUIHScroller {
            ForEach(cards) { card in
                NavigationLink(value: card.route) {
                    NewUIMediaCardView(card: card)
                }
                .buttonStyle(PressStyle(scale: 0.96))
            }
        }
    }

    // MARK: - Search execution

    private func resetSearch() {
        submittedQuery = ""
        bundle = NewUISearchBundle()
        statusNote = nil
        errorText = nil
        isSearching = false
    }

    private func submit() {
        startSearch(query)
    }

    private func startSearch(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        query = text
        focused = false
        submittedQuery = text
        NewUIData.recordSearch(text)
        recentSearches = NewUIData.recentSearches()
        Task { await runSearch(text) }
    }

    private func runSearch(_ text: String) async {
        isSearching = true
        errorText = nil
        statusNote = nil
        var merged = NewUISearchBundle()

        let local = try? await SearchService.shared.localSearch(query: text)
        if let local {
            merged.songs = NewUIData.songItems(local.songs)
            merged.albums = local.albums.map {
                NewUIMediaCard(kind: .album, id: $0.id, title: $0.title,
                               subtitle: $0.songCount > 0 ? newUIPlural($0.songCount, "song") : nil,
                               artwork: $0.thumbnailUrl)
            }
            merged.artists = local.artists.map {
                NewUIMediaCard(kind: .artist, id: $0.id, title: $0.name, subtitle: "Artist", artwork: $0.thumbnailUrl)
            }
            merged.playlists = local.playlists.map {
                NewUIMediaCard(kind: .playlist, id: $0.id, title: $0.name,
                               subtitle: $0.remoteSongCount.map { newUIPlural($0, "song") }, artwork: $0.thumbnailUrl)
            }
        }

        let external = await NewUIData.externalSongs(query: text)

        var remoteAvailable = false
        if let deezerSession {
            do {
                let sections = try await deezerSession.screen.search(query: text, limit: 30)
                remoteAvailable = true
                let remote = NewUIData.bundle(sections: sections)
                merge(remote: remote, into: &merged)
            } catch {
                Log.searchView.error("NewUI catalogue search unavailable: \(error)")
            }
        }

        let songIds = Set(merged.songs.map(\.videoId))
        merged.externalSongs = external.filter { !songIds.contains($0.videoId) }

        guard text == submittedQuery, !Task.isCancelled else { return }
        bundle = merged
        if !remoteAvailable {
            let hasFallback = !merged.songs.isEmpty || !merged.externalSongs.isEmpty
                || !merged.albums.isEmpty || !merged.artists.isEmpty || !merged.playlists.isEmpty
            if !hasFallback {
                statusNote = "The music catalogue is not available right now."
            } else if merged.externalSongs.isEmpty {
                statusNote = "Showing results from your local library. The music catalogue is not available right now."
            } else {
                statusNote = "Showing results from your library and installed add-ons. The music catalogue is not available right now."
            }
        }
        isSearching = false
    }

    private func merge(remote: NewUISearchBundle, into merged: inout NewUISearchBundle) {
        var seenSongs = Set(merged.songs.map(\.videoId))
        for song in remote.songs where seenSongs.insert(song.videoId).inserted {
            merged.songs.append(song)
        }
        var seenCards = Set(merged.albums.map { "album:\($0.id)" } + merged.artists.map { "artist:\($0.id)" } + merged.playlists.map { "playlist:\($0.id)" })
        for card in remote.albums where seenCards.insert("album:\(card.id)").inserted { merged.albums.append(card) }
        for card in remote.artists where seenCards.insert("artist:\(card.id)").inserted { merged.artists.append(card) }
        for card in remote.playlists where seenCards.insert("playlist:\(card.id)").inserted { merged.playlists.append(card) }
    }
}
