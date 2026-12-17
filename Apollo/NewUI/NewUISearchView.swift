import SwiftUI

enum NewUISearchFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case songs = "Songs"
    case albums = "Albums"
    case artists = "Artists"
    case playlists = "Playlists"

    var id: String { rawValue }
}

private enum NewUISearchTopResult {
    case card(NewUIMediaCard)
    case song(SongItem)
}

struct NewUISearchView: View {
    let deezerSession: DeezerCatalogueScreenSession?

    @State private var path: [NewUIRoute] = []
    @State private var query = ""
    @State private var submittedQuery = ""
    @State private var bundle = NewUISearchBundle()
    @State private var resultFilter: NewUISearchFilter = .all
    @State private var recentSearches: [String] = []
    @State private var isSearching = false
    @State private var statusNote: String?
    @State private var errorText: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        content
                        Color.clear.frame(height: 112)
                    } header: {
                        headerView
                    }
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

    // MARK: - Pinned header

    private var headerView: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Search")
                .mono(.headlineLarge)
                .foregroundStyle(Mono.text)
                .padding(.leading, 20)
                .padding(.trailing, 20)
                .padding(.top, 14)
                .padding(.bottom, 10)
            searchField
            if !submittedQuery.isEmpty && !isSearching {
                filterChips
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Mono.black.ignoresSafeArea(edges: .top))
    }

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
        .padding(.bottom, 10)
    }

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(NewUISearchFilter.allCases) { filter in
                    NewUIChip(title: filter.rawValue, selected: resultFilter == filter) {
                        withAnimation(.spring(ratio: 0.85, stiffness: 420)) {
                            resultFilter = filter
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
        .scrollClipDisabled()
    }

    // MARK: - Content

    @ViewBuilder private var content: some View {
        if isSearching {
            NewUILoadingState()
        } else if submittedQuery.isEmpty {
            idleContent
        } else if bundle.isEmpty {
            if let statusNote {
                statusText(statusNote, color: Mono.muted)
            }
            if let errorText {
                statusText(errorText, color: Mono.error)
            }
            NewUIMessageState(
                icon: "magnifyingglass",
                title: "No results",
                message: "Nothing matched “\(submittedQuery)”."
            )
        } else {
            resultsContent
        }
    }

    private func statusText(_ text: String, color: Color) -> some View {
        Text(text)
            .mono(.bodySmall)
            .foregroundStyle(color)
            .padding(.horizontal, 20)
            .padding(.top, 8)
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

    // MARK: - Results

    @ViewBuilder private var resultsContent: some View {
        if let statusNote {
            statusText(statusNote, color: Mono.muted)
        }
        if let errorText {
            statusText(errorText, color: Mono.error)
        }
        switch resultFilter {
        case .all:
            if let topResult {
                topResultView(topResult)
            }
            songsSection
            externalSection
            artistsSection(showHeader: true)
            albumsSection(showHeader: true)
            playlistsSection(showHeader: true)
        case .songs:
            if bundle.songs.isEmpty && bundle.externalSongs.isEmpty {
                emptyFilterMessage("No songs found", icon: "music.note")
            } else {
                songsSection
                externalSection
            }
        case .albums:
            if bundle.albums.isEmpty {
                emptyFilterMessage("No albums found", icon: "square.stack")
            } else {
                albumsSection(showHeader: false)
            }
        case .artists:
            if bundle.artists.isEmpty {
                emptyFilterMessage("No artists found", icon: "person.2")
            } else {
                artistsSection(showHeader: false)
            }
        case .playlists:
            if bundle.playlists.isEmpty {
                emptyFilterMessage("No playlists found", icon: "music.note.list")
            } else {
                playlistsSection(showHeader: false)
            }
        }
    }

    private func emptyFilterMessage(_ title: String, icon: String) -> some View {
        NewUIMessageState(icon: icon, title: title, message: "Try another search or switch the filter.")
    }

    private var topResult: NewUISearchTopResult? {
        if let artist = bundle.artists.first { return .card(artist) }
        if let album = bundle.albums.first { return .card(album) }
        if let playlist = bundle.playlists.first { return .card(playlist) }
        if let song = bundle.songs.first { return .song(song) }
        if let song = bundle.externalSongs.first { return .song(song) }
        return nil
    }

    @ViewBuilder private func topResultView(_ result: NewUISearchTopResult) -> some View {
        switch result {
        case .card(let card):
            topResultCard(
                title: card.title,
                subtitle: card.subtitle ?? card.kind.rawValue.capitalized,
                artwork: card.artwork,
                circle: card.circle,
                arrowIcon: "arrow.up.right",
                action: { path.append(card.route) }
            )
        case .song(let song):
            topResultCard(
                title: song.title,
                subtitle: song.artists.map(\.name).joined(separator: ", "),
                artwork: song.thumbnailUrl,
                circle: false,
                arrowIcon: "play.fill",
                action: { NewUIData.play([song], index: 0, context: "Search top result") }
            )
        }
    }

    private func topResultCard(
        title: String,
        subtitle: String,
        artwork: String?,
        circle: Bool,
        arrowIcon: String,
        action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Top result")
                .mono(.titleLarge)
                .foregroundStyle(Mono.text)
            Button(action: action) {
                HStack(spacing: 14) {
                    NewUIArtwork(url: artwork, size: 86, radius: circle ? 43 : 12, circle: circle)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
                            .mono(.headlineSmall)
                            .foregroundStyle(Mono.text)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(subtitle.isEmpty ? "Artist" : subtitle)
                            .mono(.bodyLarge)
                            .foregroundStyle(Mono.muted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    ZStack {
                        Circle()
                            .fill(Mono.text)
                            .frame(width: 48, height: 48)
                        Image(systemName: arrowIcon)
                            .font(.system(size: 19, weight: .bold))
                            .foregroundStyle(Mono.black)
                    }
                }
                .padding(14)
                .background(Mono.raised, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Mono.line, lineWidth: 0.5))
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.985))
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    @ViewBuilder private var songsSection: some View {
        if !bundle.songs.isEmpty {
            NewUISectionHeader(title: "Songs")
            ForEach(Array(bundle.songs.enumerated()), id: \.element.videoId) { index, song in
                NewUISongRow(song: song, onTap: {
                    NewUIData.play(bundle.songs, index: index, context: "Search songs")
                })
            }
        }
    }

    @ViewBuilder private var externalSection: some View {
        if !bundle.externalSongs.isEmpty {
            NewUISectionHeader(title: "From add-ons & open catalogues")
            ForEach(Array(bundle.externalSongs.enumerated()), id: \.element.videoId) { index, song in
                NewUISongRow(song: song, onTap: {
                    NewUIData.play(bundle.externalSongs, index: index, context: "Search external")
                })
            }
        }
    }

    @ViewBuilder private func artistsSection(showHeader: Bool) -> some View {
        if !bundle.artists.isEmpty {
            if showHeader {
                NewUISectionHeader(title: "Artists")
            } else {
                Color.clear.frame(height: 14)
            }
            NewUIHScroller {
                ForEach(bundle.artists) { card in
                    NavigationLink(value: card.route) {
                        NewUIMediaCardView(card: card, width: 132)
                    }
                    .buttonStyle(PressStyle(scale: 0.96))
                }
            }
        }
    }

    @ViewBuilder private func albumsSection(showHeader: Bool) -> some View {
        if !bundle.albums.isEmpty {
            if showHeader {
                NewUISectionHeader(title: "Albums")
            } else {
                Color.clear.frame(height: 14)
            }
            NewUIHScroller {
                ForEach(bundle.albums) { card in
                    NavigationLink(value: card.route) {
                        NewUIMediaCardView(card: card, width: 172)
                    }
                    .buttonStyle(PressStyle(scale: 0.96))
                }
            }
        }
    }

    @ViewBuilder private func playlistsSection(showHeader: Bool) -> some View {
        if !bundle.playlists.isEmpty {
            if showHeader {
                NewUISectionHeader(title: "Playlists")
            } else {
                Color.clear.frame(height: 14)
            }
            NewUIHScroller {
                ForEach(bundle.playlists) { card in
                    NavigationLink(value: card.route) {
                        NewUIMediaCardView(card: card, width: 160)
                    }
                    .buttonStyle(PressStyle(scale: 0.96))
                }
            }
        }
    }

    // MARK: - Search execution

    private func resetSearch() {
        submittedQuery = ""
        bundle = NewUISearchBundle()
        resultFilter = .all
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
        resultFilter = .all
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
