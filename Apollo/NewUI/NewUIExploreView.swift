import SwiftUI

struct NewUIExploreView: View {
    let session: DeezerCatalogueScreenSession?

    @State private var shelves: [NewUICatalogShelf] = []
    @State private var isLoading = true
    @State private var note: String?
    @State private var errorMessage: String?
    @State private var nowPlaying = NowPlaying.shared

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if isLoading {
                    NewUILoadingState()
                } else {
                    if let note {
                        Text(note)
                            .mono(.bodySmall)
                            .foregroundStyle(Mono.muted)
                            .padding(.horizontal, 20)
                            .padding(.top, 10)
                    }
                    if let errorMessage {
                        NewUIMessageState(
                            icon: "exclamationmark.triangle",
                            title: "Explore unavailable",
                            message: errorMessage,
                            actionTitle: "Retry"
                        ) {
                            Task { await load() }
                        }
                    } else if shelves.isEmpty {
                        NewUIMessageState(
                            icon: "flame",
                            title: "Nothing to explore yet",
                            message: "Play or like a few songs and local discovery will show up here."
                        )
                    } else {
                        ForEach(shelves) { shelf in
                            section(shelf)
                        }
                    }
                }
                Color.clear.frame(height: 32)
            }
        }
        .scrollIndicators(.hidden)
        .background(Mono.black.ignoresSafeArea())
        .navigationTitle("Explore")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Mono.black, for: .navigationBar)
        .refreshable { await load() }
        .task { await load() }
    }

    @ViewBuilder private func section(_ shelf: NewUICatalogShelf) -> some View {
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
            ForEach(Array(shelf.songs.prefix(8).enumerated()), id: \.element.videoId) { index, song in
                NewUITrackRow(
                    song: song,
                    index: index,
                    isCurrent: nowPlaying.videoId == song.videoId,
                    isPlaying: nowPlaying.isPlaying,
                    onTap: { NewUIData.play(shelf.songs, index: index, context: "Explore \(shelf.title)") }
                )
            }
        }
    }

    private func load() async {
        isLoading = shelves.isEmpty
        note = nil
        errorMessage = nil
        var loaded: [NewUICatalogShelf] = []
        var seenIds = Set<String>()

        if let session {
            let viewModel = ExploreViewModel(
                deezerDiscovery: DeezerProgressiveDiscovery(client: session.client)
            )
            await viewModel.refresh()
            guard !Task.isCancelled else { return }
            switch viewModel.phase {
            case .loaded, .empty:
                for section in viewModel.sections {
                    if case .moods = section.kind { continue }
                    let shelf = NewUIData.shelf(title: section.title, items: section.items)
                    guard !shelf.cards.isEmpty || !shelf.songs.isEmpty else { continue }
                    if seenIds.insert(shelf.id).inserted { loaded.append(shelf) }
                }
            default:
                break
            }
        }

        if loaded.isEmpty {
            if let session {
                note = "Catalogue unavailable · showing local discovery"
            } else {
                note = "Showing local discovery"
            }
            loaded = await localDiscoverySections()
        }

        guard !Task.isCancelled else { return }
        shelves = loaded
        isLoading = false
    }

    private func localDiscoverySections() async -> [NewUICatalogShelf] {
        var result: [NewUICatalogShelf] = []

        let liked = await NewUIData.likedSongs()
        if !liked.isEmpty {
            result.append(NewUICatalogShelf(
                id: "made-for-you",
                title: "Made for you",
                songs: Array(liked.shuffled().prefix(12)),
                cards: []
            ))
        }

        let artists = await LocalDiscoveryService.artists(limit: 12)
        if !artists.isEmpty {
            let cards = artists.map {
                NewUIMediaCard(kind: .artist, id: $0.browseId, title: $0.name, subtitle: "Artist", artwork: $0.thumbnailUrl)
            }
            result.append(NewUICatalogShelf(id: "artists-for-you", title: "Artists for you", songs: [], cards: cards))
        }

        let albums = (try? await DatabaseService.shared.fetchAlbums(limit: 12)) ?? []
        if !albums.isEmpty {
            let cards = albums.map {
                NewUIMediaCard(kind: .album, id: $0.id, title: $0.title,
                               subtitle: $0.songCount > 0 ? newUIPlural($0.songCount, "song") : nil,
                               artwork: $0.thumbnailUrl)
            }
            result.append(NewUICatalogShelf(id: "albums", title: "Your albums", songs: [], cards: cards))
        }

        let playlists = (try? await DatabaseService.shared.fetchPlaylists(limit: 12)) ?? []
        if !playlists.isEmpty {
            let cards = playlists.map {
                NewUIMediaCard(kind: .playlist, id: $0.id, title: $0.name,
                               subtitle: $0.remoteSongCount.map { newUIPlural($0, "song") },
                               artwork: $0.thumbnailUrl)
            }
            result.append(NewUICatalogShelf(id: "playlists", title: "Your playlists", songs: [], cards: cards))
        }

        return result
    }
}
