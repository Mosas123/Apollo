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
                Color.clear.frame(height: 112)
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
                NewUISongRow(song: song, onTap: {
                    NewUIData.play(shelf.songs, index: index, context: "Explore \(shelf.title)")
                })
            }
        }
    }

    private func load() async {
        isLoading = shelves.isEmpty
        let result = await NewUIData.exploreShelves(session: session)
        guard !Task.isCancelled else { return }
        note = result.note
        shelves = result.shelves
        isLoading = false
    }
}
