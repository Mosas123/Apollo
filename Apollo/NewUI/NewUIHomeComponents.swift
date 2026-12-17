import SwiftUI

enum NewUISongLeading: Equatable {
    case artwork
    case index(Int)
    case equalizer
}

struct NewUISongRow: View {
    let song: SongItem
    var leading: NewUISongLeading = .artwork
    var subtitleOverride: String? = nil
    var isPlaying: Bool = false
    var showMenu: Bool = true
    let onTap: () -> Void

    @State private var nowPlaying = NowPlaying.shared
    @ObservedObject private var likeStore = LikeStore.shared
    @State private var showAddToPlaylist = false

    private var subtitle: String {
        if let subtitleOverride { return subtitleOverride }
        if song.artists.isEmpty { return "Unknown artist" }
        return song.artists.map(\.name).joined(separator: ", ")
    }

    private var liked: Bool { likeStore.isLiked(videoId: song.videoId) }

    var body: some View {
        HStack(spacing: 12) {
            leadingView
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    if song.isExplicit { NewUIExplicitBadge() }
                    Text(song.title)
                        .mono(.titleMedium)
                        .foregroundStyle(Mono.text)
                        .lineLimit(1)
                }
                Text(subtitle)
                    .mono(.bodyMedium)
                    .foregroundStyle(Mono.muted)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onTap)
            Spacer(minLength: 4)
            if showMenu {
                Menu {
                    rowMenu
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Mono.muted)
                        .frame(width: 38, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("More options for \(song.title)")
            }
        }
        .padding(.leading, 20)
        .padding(.trailing, 8)
        .padding(.vertical, 7)
        .frame(minHeight: 70)
        .contentShape(Rectangle())
        .sheet(isPresented: $showAddToPlaylist) {
            NewUIAddToPlaylistSheet(song: song)
        }
    }

    @ViewBuilder private var leadingView: some View {
        switch leading {
        case .artwork:
            NewUIArtwork(url: song.thumbnailUrl, size: 56, radius: 10)
                .contentShape(Rectangle())
                .onTapGesture(perform: onTap)
        case .index(let index):
            Text("\(index + 1)")
                .mono(.bodyMedium)
                .foregroundStyle(Mono.faint)
                .frame(width: 24, alignment: .center)
                .contentShape(Rectangle())
                .onTapGesture(perform: onTap)
        case .equalizer:
            NewUIEqualizerBars(playing: isPlaying, color: Mono.text, size: 18)
                .frame(width: 24, alignment: .center)
                .contentShape(Rectangle())
                .onTapGesture(perform: onTap)
        }
    }

    @ViewBuilder private var rowMenu: some View {
        Button {
            let index = min(nowPlaying.queueIndex + 1, nowPlaying.queueSongs.count)
            nowPlaying.queueSongs.insert(song, at: index)
            nowPlaying.repairQueueIndex()
            nowPlaying.persistQueueState()
        } label: {
            Label("Play Next", systemImage: "text.insert")
        }
        Button {
            nowPlaying.queueSongs.append(song)
            nowPlaying.persistQueueState()
        } label: {
            Label("Add to Queue", systemImage: "list.bullet")
        }
        Button {
            showAddToPlaylist = true
        } label: {
            Label("Add to Playlist", systemImage: "text.badge.plus")
        }
        Button {
            PlaybackQueue.startRadio(for: song)
        } label: {
            Label("Start Radio", systemImage: "dot.radiowaves.left.and.right")
        }
        Button {
            Task { await likeStore.toggle(song: song) }
        } label: {
            Label(liked ? "Unlike" : "Like", systemImage: liked ? "heart.slash" : "heart")
        }
        Button {
            shareSong(song)
        } label: {
            Label("Share", systemImage: "square.and.arrow.up")
        }
    }
}
