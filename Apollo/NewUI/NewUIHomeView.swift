import SwiftUI

struct NewUIHomeView: View {
    let deezerSession: DeezerCatalogueScreenSession?

    @Environment(SettingsStore.self) private var settings
    @State private var path: [NewUIRoute] = []

    @State private var liked: [SongItem] = []
    @State private var recent: [SongItem] = []
    @State private var quickPicks: [SongItem] = []
    @State private var albums: [AlbumEntity] = []
    @State private var artists: [ArtistEntity] = []
    @State private var playlists: [PlaylistEntity] = []
    @State private var catalogueShelves: [NewUICatalogShelf] = []
    @State private var isLoading = true

    private var accent: Color { settings.accentColor }

    private var hasActivity: Bool {
        !liked.isEmpty || !recent.isEmpty || !albums.isEmpty || !artists.isEmpty || !playlists.isEmpty
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    header
                    shortcuts
                    if isLoading {
                        NewUILoadingState()
                    } else {
                        if !catalogueShelves.isEmpty {
                            catalogueContent
                        }
                        if hasActivity {
                            localContent
                        } else if catalogueShelves.isEmpty {
                            welcome
                        }
                    }
                    Color.clear.frame(height: 32)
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
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 0) {
            Text(greeting)
                .mono(.headlineLarge)
                .foregroundStyle(Mono.text)
                .frame(maxWidth: .infinity, alignment: .leading)
            NewUIIconButton(icon: "clock.arrow.circlepath", size: 19) {
                path.append(.history)
            }
            .accessibilityLabel("History")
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

    private var greeting: String {
        switch Calendar.current.component(.hour, from: .now) {
        case 5...11: "Good morning"
        case 12...17: "Good afternoon"
        default: "Good evening"
        }
    }

    // MARK: - Shortcuts

    private var shortcuts: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            shortcutTile(title: "Liked Songs", subtitle: newUIPlural(liked.count, "song"), icon: "heart.fill", tint: Color(hex: 0xFF4D6D)) {
                path.append(.likedSongs)
            }
            shortcutTile(title: "Downloads", subtitle: "Offline", icon: "arrow.down.circle.fill", tint: Color(hex: 0x38BDF8)) {
                path.append(.downloads)
            }
            shortcutTile(title: "Playlists", subtitle: newUIPlural(playlists.count, "playlist"), icon: "music.note.list", tint: Color(hex: 0xA78BFA)) {
                path.append(.library(.playlists))
            }
            shortcutTile(title: "Recently played", subtitle: newUIPlural(recent.count, "song"), icon: "clock.fill", tint: Color(hex: 0x34D399)) {
                path.append(.history)
            }
            shortcutTile(title: "Radio", subtitle: "Live stations", icon: "dot.radiowaves.left.and.right", tint: Color(hex: 0xF59E0B)) {
                path.append(.radio)
            }
            shortcutTile(title: "Explore", subtitle: "Charts & moods", icon: "flame.fill", tint: Color(hex: 0xFB7185)) {
                path.append(.explore)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func shortcutTile(title: String, subtitle: String, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(tint.opacity(0.18))
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(tint)
                }
                .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .mono(.titleSmall)
                        .foregroundStyle(Mono.text)
                        .lineLimit(1)
                    Text(subtitle)
                        .mono(.bodySmall)
                        .foregroundStyle(Mono.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Mono.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Mono.line, lineWidth: 0.5))
        }
        .buttonStyle(PressStyle(scale: 0.97))
    }

    // MARK: - Content

    @ViewBuilder private var catalogueContent: some View {
        ForEach(catalogueShelves) { shelf in
            if !shelf.cards.isEmpty {
                NewUISectionHeader(title: shelf.title)
                NewUIHScroller {
                    ForEach(shelf.cards) { card in
                        NavigationLink(value: card.route) {
                            NewUIMediaCardView(card: card)
                        }
                        .buttonStyle(PressStyle(scale: 0.96))
                    }
                }
            }
            if !shelf.songs.isEmpty {
                NewUISectionHeader(title: shelf.cards.isEmpty ? shelf.title : "\(shelf.title) · songs")
                ForEach(Array(shelf.songs.prefix(5).enumerated()), id: \.element.videoId) { index, song in
                    NewUITrackRow(song: song, index: index, onTap: {
                        NewUIData.play(shelf.songs, index: index, context: "Home \(shelf.title)")
                    })
                }
            }
        }
    }

    @ViewBuilder private var localContent: some View {
        if !quickPicks.isEmpty {
            NewUISectionHeader(title: "Quick picks", action: "Shuffle", onAction: {
                NewUIData.playShuffled(liked, context: "Home quick picks")
            })
            ForEach(Array(quickPicks.enumerated()), id: \.element.videoId) { index, song in
                NewUITrackRow(song: song, index: index, onTap: {
                    NewUIData.play(quickPicks, index: index, context: "Home quick picks")
                })
            }
        }

        if !recent.isEmpty {
            NewUISectionHeader(title: "Recently played", action: "History") { path.append(.history) }
            ForEach(Array(recent.prefix(8).enumerated()), id: \.element.videoId) { index, song in
                NewUITrackRow(song: song, index: nil, onTap: {
                    NewUIData.play(recent, index: index, context: "Home recently played")
                })
            }
        }

        if !playlists.isEmpty {
            NewUISectionHeader(title: "Playlists", action: "See all") { path.append(.library(.playlists)) }
            let cards = playlists.map {
                NewUIMediaCard(kind: .playlist, id: $0.id, title: $0.name,
                               subtitle: $0.remoteSongCount.map { newUIPlural($0, "song") }, artwork: $0.thumbnailUrl)
            }
            NewUIHScroller {
                ForEach(cards) { card in
                    NavigationLink(value: card.route) {
                        NewUIMediaCardView(card: card)
                    }
                    .buttonStyle(PressStyle(scale: 0.96))
                }
            }
        }

        if !albums.isEmpty {
            NewUISectionHeader(title: "Albums", action: "See all") { path.append(.library(.albums)) }
            let cards = albums.map {
                NewUIMediaCard(kind: .album, id: $0.id, title: $0.title,
                               subtitle: $0.songCount > 0 ? newUIPlural($0.songCount, "song") : nil, artwork: $0.thumbnailUrl)
            }
            NewUIHScroller {
                ForEach(cards) { card in
                    NavigationLink(value: card.route) {
                        NewUIMediaCardView(card: card)
                    }
                    .buttonStyle(PressStyle(scale: 0.96))
                }
            }
        }

        if !artists.isEmpty {
            NewUISectionHeader(title: "Artists", action: "See all") { path.append(.library(.artists)) }
            let cards = artists.map {
                NewUIMediaCard(kind: .artist, id: $0.id, title: $0.name, subtitle: "Artist", artwork: $0.thumbnailUrl)
            }
            NewUIHScroller {
                ForEach(cards) { card in
                    NavigationLink(value: card.route) {
                        NewUIMediaCardView(card: card)
                    }
                    .buttonStyle(PressStyle(scale: 0.96))
                }
            }
        }
    }

    private var welcome: some View {
        VStack(spacing: 0) {
            NewUIArtwork(url: nil, size: 88, radius: 24)
                .overlay(Image(systemName: "sparkles").font(.system(size: 30)).foregroundStyle(accent))
            Text("Your music, in one place")
                .mono(.headlineSmall)
                .foregroundStyle(Mono.text)
                .padding(.top, 18)
            Text("Like songs, save albums and play them offline. Your library will show up here.")
                .mono(.bodyMedium)
                .foregroundStyle(Mono.muted)
                .multilineTextAlignment(.center)
                .padding(.top, 6)
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 32)
        .frame(maxWidth: .infinity)
    }

    // MARK: - Loading

    private func load() async {
        async let likedTask = NewUIData.likedSongs()
        async let recentTask = NewUIData.recentSongs()
        async let albumsTask = DatabaseService.shared.fetchAlbums(limit: 12)
        async let artistsTask = DatabaseService.shared.fetchArtists(limit: 12)
        async let playlistsTask = DatabaseService.shared.fetchPlaylists(limit: 12)

        let loadedLiked = await likedTask
        let loadedRecent = await recentTask
        let loadedAlbums = (try? await albumsTask) ?? []
        let loadedArtists = (try? await artistsTask) ?? []
        let loadedPlaylists = (try? await playlistsTask) ?? []

        liked = loadedLiked
        quickPicks = Array(loadedLiked.shuffled().prefix(10))
        recent = loadedRecent
        albums = loadedAlbums
        artists = loadedArtists
        playlists = loadedPlaylists
        isLoading = false

        if let deezerSession {
            await loadCatalogue(deezerSession)
        }
    }

    private func loadCatalogue(_ session: DeezerCatalogueScreenSession) async {
        var order: [String] = []
        var shelves: [String: NewUICatalogShelf] = [:]
        do {
            try await DeezerProgressiveDiscovery(client: session.client).load(
                includeGenres: false,
                asOf: Date()
            ) { update in
                guard case .shelf(let key, let section) = update else { return }
                let shelf = NewUIData.cards(section: section)
                guard !shelf.cards.isEmpty || !shelf.songs.isEmpty else { return }
                if shelves[shelf.id] == nil { order.append(shelf.id) }
                shelves[shelf.id] = shelf
            }
        } catch {
            Log.homeScreenView.error("NewUI catalogue home unavailable: \(error)")
        }
        catalogueShelves = order.compactMap { shelves[$0] }
    }
}

 struct NewUIHScroller<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 14) {
                content()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 2)
        }
        .scrollClipDisabled()
    }
}
