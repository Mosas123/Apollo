//
//  RadioViews.swift
//  Apollo
//
//  Created by 686udjie on 26/09/2026.
//

import SwiftUI

/// "Similar to X" list built with the song radio engine.
struct SimilarSongsView: View {
    let song: SongItem
    var onNavigate: ((DetailRoute) -> Void)?
    var onPlaySong: ((SongItem, [SongItem]) -> Void)?

    @State private var songs: [SongItem] = []
    @State private var isLoading = true

    var body: some View {
        Group {
            if isLoading {
                VStack(spacing: 12) {
                    ProgressView()
                                Text(LocalizedStringKey("Finding similar tracks…"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if songs.isEmpty {
                ContentUnavailableView(
                    "No similar tracks",
                    systemImage: "dot.radiowaves.left.and.right",
                    description: Text(LocalizedStringKey("Try again later."))
                )
            } else {
                List {
                    ForEach(songs, id: \.videoId) { similar in
                        SongRowView(
                            song: similar,
                            onTap: {
                                if let onPlaySong {
                                    onPlaySong(similar, songs)
                                } else {
                                    PlaybackQueue.play(similar, in: songs, log: Log.search, context: "SimilarTo tap")
                                }
                            },
                            onNavigate: onNavigate
                        )
                        .listRowInsets(.init(top: 4, leading: 16, bottom: 4, trailing: 8))
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle(
            String(format: NSLocalizedString("Similar to %@", comment: "Similar song page title"), song.title)
        )
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        defer { isLoading = false }
        songs = await RadioSuggestions.similarSongs(to: song, limit: 25)
    }
}
