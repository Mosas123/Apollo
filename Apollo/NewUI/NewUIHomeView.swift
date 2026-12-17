import Combine
import SwiftUI

enum NewUIHomeCategory: String, CaseIterable, Identifiable {
    case home = "Home"
    case explore = "Explore"
    case editorsPicks = "Editor's picks"
    case podcasts = "Podcasts"

    var id: String { rawValue }
}

private struct NewUIMixTile: Identifiable {
    let id: String
    let title: String
    let subtitle: String?
    let artwork: String?
    let fallbackIcon: String
    let fallbackTint: Color
    let route: NewUIRoute
}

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
    @State private var selectedCategory: NewUIHomeCategory = .home

    @State private var exploreShelves: [NewUICatalogShelf] = []
    @State private var exploreNote: String?
    @State private var exploreLoaded = false
    @State private var exploreLoading = false

    @State private var podcastCards: [NewUIMediaCard] = []
    @State private var podcastsLoaded = false
    @State private var podcastsLoading = false

    @ObservedObject private var likeStore = LikeStore.shared

    private var accent: Color { settings.accentColor }

    private var hasActivity: Bool {
        !liked.isEmpty || !recent.isEmpty || !albums.isEmpty || !artists.isEmpty || !playlists.isEmpty
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    header
                    categoryChips
                    switch selectedCategory {
                    case .home:
                        homeTabContent
                    case .explore:
                        exploreTabContent
                    case .editorsPicks:
                        editorsPicksTabContent
                    case .podcasts:
                        podcastsTabContent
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
            .refreshable {
                await load()
                await loadCategory(selectedCategory, force: true)
            }
            .task { await load() }
            .task(id: selectedCategory) { await loadCategory(selectedCategory) }
            .onReceive(NotificationCenter.default.publisher(for: NewUIData.playlistsChanged)) { _ in
                Task { await loadLocal() }
            }
            .onReceive(likeStore.$liked.dropFirst()) { _ in
                Task { await loadLocal() }
            }
        }
    }

    // MARK: - Header & categories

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

    private var categoryChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(NewUIHomeCategory.allCases) { category in
                    NewUIChip(title: category.rawValue, selected: selectedCategory == category) {
                        withAnimation(.spring(ratio: 0.85, stiffness: 420)) {
                            selectedCategory = category
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
        .scrollClipDisabled()
    }

    // MARK: - Home tab

    @ViewBuilder private var homeTabContent: some View {
        if isLoading {
            NewUILoadingState()
        } else {
            mixesGrid
            if !catalogueShelves.isEmpty {
                catalogueContent
            }
            if !quickPicks.isEmpty {
                NewUISectionHeader(title: "Recommended songs", action: "Shuffle", actionIcon: "arrow.clockwise") {
                    withAnimation(.spring(ratio: 0.9, stiffness: 320)) {
                        quickPicks = Array(liked.shuffled().prefix(10))
                    }
                }
                ForEach(Array(quickPicks.enumerated()), id: \.element.videoId) { index, song in
                    NewUISongRow(song: song, onTap: {
                        NewUIData.play(quickPicks, index: index, context: "Home recommended songs")
                    })
                }
            }
            if !recent.isEmpty {
                NewUISectionHeader(title: "Recently played", action: "History") {
                    path.append(.history)
                }
                let rows = Array(recent.prefix(8))
                ForEach(Array(rows.enumerated()), id: \.element.videoId) { index, song in
                    NewUISongRow(song: song, onTap: {
                        NewUIData.play(recent, index: index, context: "Home recently played")
                    })
                }
            }
            if !albums.isEmpty {
                NewUISectionHeader(title: "Recommended albums", action: "Refresh", actionIcon: "arrow.clockwise") {
                    Task { await load() }
                }
                NewUIHScroller {
                    ForEach(albumCards) { card in
                        NavigationLink(value: card.route) {
                            NewUIMediaCardView(card: card, width: 172)
                        }
                        .buttonStyle(PressStyle(scale: 0.96))
                    }
                }
            }
            if !playlists.isEmpty {
                NewUISectionHeader(title: "Your playlists", action: "See all") {
                    path.append(.library(.playlists))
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
            if !artists.isEmpty {
                NewUISectionHeader(title: "Artists", action: "See all") {
                    path.append(.library(.artists))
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
            if !hasActivity && catalogueShelves.isEmpty && quickPicks.isEmpty && recent.isEmpty {
                NewUIMessageState(
                    icon: "sparkles",
                    title: "Your music, in one place",
                    message: "Like songs, save albums and playlists. Your mixes and recommendations will show up here."
                )
            }
        }
    }

    private var mixesGrid: some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
            spacing: 10
        ) {
            ForEach(mixTiles) { tile in
                NavigationLink(value: tile.route) {
                    mixTileView(tile)
                }
                .buttonStyle(PressStyle(scale: 0.97))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }

    private func mixTileView(_ tile: NewUIMixTile) -> some View {
        HStack(spacing: 0) {
            Group {
                if let artwork = tile.artwork, !artwork.isEmpty {
                    AsyncImageView(url: artwork)
                } else {
                    ZStack {
                        LinearGradient(
                            colors: [tile.fallbackTint.opacity(0.42), Mono.elevated],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        Image(systemName: tile.fallbackIcon)
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(tile.fallbackTint)
                    }
                }
            }
            .frame(width: 82, height: 82)
            .clipped()

            VStack(alignment: .leading, spacing: 3) {
                Text(tile.title)
                    .mono(.titleMedium)
                    .foregroundStyle(Mono.text)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let subtitle = tile.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .mono(.bodySmall)
                        .foregroundStyle(Mono.muted)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            Spacer(minLength: 0)
        }
        .frame(height: 82)
        .background(Mono.raised)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Mono.line, lineWidth: 0.5))
    }

    private var lastAlbumCards: [NewUIMediaCard] {
        albums.prefix(2).map {
            NewUIMediaCard(kind: .album, id: $0.id, title: $0.title,
                           subtitle: $0.songCount > 0 ? newUIPlural($0.songCount, "song") : nil,
                           artwork: $0.thumbnailUrl)
        }
    }

    private var lastPlaylistCards: [NewUIMediaCard] {
        playlists.prefix(2).map {
            NewUIMediaCard(kind: .playlist, id: $0.id, title: $0.name,
                           subtitle: $0.remoteSongCount.map { newUIPlural($0, "song") },
                           artwork: $0.thumbnailUrl)
        }
    }

    private var mixTiles: [NewUIMixTile] {
        var tiles: [NewUIMixTile] = []

        tiles.append(NewUIMixTile(
            id: "liked",
            title: "Liked Songs",
            subtitle: liked.isEmpty ? "Your favorites" : newUIPlural(liked.count, "song"),
            artwork: liked.first?.thumbnailUrl,
            fallbackIcon: "heart.fill",
            fallbackTint: Color(hex: 0xFF4D6D),
            route: .likedSongs
        ))
        tiles.append(NewUIMixTile(
            id: "recent",
            title: "Recently played",
            subtitle: recent.isEmpty ? "Your history" : newUIPlural(recent.count, "song"),
            artwork: recent.first?.thumbnailUrl,
            fallbackIcon: "clock.fill",
            fallbackTint: Color(hex: 0x34D399),
            route: .history
        ))

        let albumTiles = lastAlbumCards.map { card in
            NewUIMixTile(id: "album-\(card.id)", title: card.title, subtitle: "Album", artwork: card.artwork,
                         fallbackIcon: "square.stack.fill", fallbackTint: Color(hex: 0xA78BFA), route: card.route)
        }
        let playlistTiles = lastPlaylistCards.map { card in
            NewUIMixTile(id: "playlist-\(card.id)", title: card.title, subtitle: "Playlist", artwork: card.artwork,
                         fallbackIcon: "music.note.list", fallbackTint: Color(hex: 0xA78BFA), route: card.route)
        }
        let libraryTiles = albumTiles + playlistTiles
        for tile in libraryTiles.prefix(2) { tiles.append(tile) }
        if tiles.count < 4 {
            tiles.append(NewUIMixTile(
                id: "playlists",
                title: "Playlists",
                subtitle: newUIPlural(playlists.count, "playlist"),
                artwork: nil,
                fallbackIcon: "music.note.list",
                fallbackTint: Color(hex: 0xA78BFA),
                route: .library(.playlists)
            ))
        }
        if tiles.count < 4 {
            tiles.append(NewUIMixTile(
                id: "explore",
                title: "Explore",
                subtitle: "Charts & moods",
                artwork: nil,
                fallbackIcon: "flame.fill",
                fallbackTint: Color(hex: 0xFB7185),
                route: .explore
            ))
        }
        tiles.append(NewUIMixTile(
            id: "downloads",
            title: "Downloads",
            subtitle: "Offline",
            artwork: nil,
            fallbackIcon: "arrow.down.circle.fill",
            fallbackTint: Color(hex: 0x38BDF8),
            route: .downloads
        ))
        tiles.append(NewUIMixTile(
            id: "radio",
            title: "Radio",
            subtitle: "Live stations",
            artwork: nil,
            fallbackIcon: "dot.radiowaves.left.and.right",
            fallbackTint: Color(hex: 0xF59E0B),
            route: .radio
        ))
        return Array(tiles.prefix(6))
    }

    private var albumCards: [NewUIMediaCard] {
        albums.map {
            NewUIMediaCard(kind: .album, id: $0.id, title: $0.title,
                           subtitle: $0.songCount > 0 ? newUIPlural($0.songCount, "song") : nil,
                           artwork: $0.thumbnailUrl)
        }
    }

    private var playlistCards: [NewUIMediaCard] {
        playlists.map {
            NewUIMediaCard(kind: .playlist, id: $0.id, title: $0.name,
                           subtitle: $0.remoteSongCount.map { newUIPlural($0, "song") },
                           artwork: $0.thumbnailUrl)
        }
    }

    private var artistCards: [NewUIMediaCard] {
        artists.map {
            NewUIMediaCard(kind: .artist, id: $0.id, title: $0.name, subtitle: "Artist", artwork: $0.thumbnailUrl)
        }
    }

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
                    NewUISongRow(song: song, onTap: {
                        NewUIData.play(shelf.songs, index: index, context: "Home \(shelf.title)")
                    })
                }
            }
        }
    }

    // MARK: - Explore tab content

    @ViewBuilder private var exploreTabContent: some View {
        if exploreLoading && exploreShelves.isEmpty {
            NewUILoadingState()
        } else {
            if let exploreNote {
                Text(exploreNote)
                    .mono(.bodySmall)
                    .foregroundStyle(Mono.muted)
                    .padding(.horizontal, 20)
                    .padding(.top, 10)
            }
            if exploreShelves.isEmpty {
                NewUIMessageState(
                    icon: "flame",
                    title: "Nothing to explore yet",
                    message: "Play or like a few songs and local discovery will show up here."
                )
            } else {
                ForEach(exploreShelves) { shelf in
                    if !shelf.cards.isEmpty {
                        NewUISectionHeader(title: shelf.title)
                        NewUIHScroller {
                            ForEach(shelf.cards) { card in
                                NavigationLink(value: card.route) {
                                    NewUIMediaCardView(card: card, width: 166)
                                }
                                .buttonStyle(PressStyle(scale: 0.96))
                            }
                        }
                    }
                    if !shelf.songs.isEmpty {
                        NewUISectionHeader(title: shelf.cards.isEmpty ? shelf.title : "\(shelf.title) · songs")
                        ForEach(Array(shelf.songs.prefix(6).enumerated()), id: \.element.videoId) { index, song in
                            NewUISongRow(song: song, onTap: {
                                NewUIData.play(shelf.songs, index: index, context: "Home explore \(shelf.title)")
                            })
                        }
                    }
                }
            }
        }
    }

    // MARK: - Editor's picks

    private var editorsPicksTabContent: some View {
        NewUIMessageState(
            icon: "sparkles",
            title: "Editor's picks",
            message: deezerSession == nil
                ? "Editor's picks need the music catalogue, which is not available right now."
                : "No editorial picks are available from the catalogue right now."
        )
    }

    // MARK: - Podcasts tab content

    @ViewBuilder private var podcastsTabContent: some View {
        if podcastsLoading && podcastCards.isEmpty {
            NewUILoadingState()
        } else if podcastCards.isEmpty {
            NewUIMessageState(
                icon: "mic",
                title: "No podcasts found",
                message: "The podcast directory didn't return any shows. Pull to refresh or try again later.",
                actionTitle: "Open Podcasts"
            ) {
                path.append(.podcasts)
            }
        } else {
            NewUISectionHeader(title: "Top shows", action: "See all") {
                path.append(.podcasts)
            }
            NewUIMediaGrid(cards: podcastCards)
        }
    }

    // MARK: - Loading

    private func loadLocal() async {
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
        let pickSource = loadedLiked.isEmpty ? loadedRecent : loadedLiked
        quickPicks = Array(pickSource.prefix(10))
        recent = loadedRecent
        albums = loadedAlbums
        artists = loadedArtists
        playlists = loadedPlaylists
        isLoading = false
    }

    private func load() async {
        await loadLocal()
        if let deezerSession {
            await loadCatalogue(deezerSession)
        }
    }

    private func loadCategory(_ category: NewUIHomeCategory, force: Bool = false) async {
        switch category {
        case .explore:
            if exploreLoaded && !force { return }
            exploreLoading = true
            let result = await NewUIData.exploreShelves(session: deezerSession)
            guard !Task.isCancelled, selectedCategory == .explore else { return }
            exploreShelves = result.shelves
            exploreNote = result.note
            exploreLoaded = true
            exploreLoading = false
        case .podcasts:
            if podcastsLoaded && !force { return }
            podcastsLoading = true
            let loaded = await NewUIData.podcastCards(limit: 12)
            guard !Task.isCancelled, selectedCategory == .podcasts else { return }
            podcastCards = loaded
            podcastsLoaded = true
            podcastsLoading = false
        default:
            break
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
