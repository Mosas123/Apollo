import SwiftUI

struct NewUIPodcastsView: View {
    @State private var query = ""
    @State private var submittedQuery = ""
    @State private var selectedCategory = "All"
    @State private var cards: [NewUIMediaCard] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @FocusState private var focused: Bool

    private let categories = ["All", "Arts", "Business", "Comedy", "Education", "News", "Music"]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                searchField
                if submittedQuery.isEmpty {
                    categoryChips
                }
                content
                Color.clear.frame(height: 110)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollIndicators(.hidden)
        .background(Mono.black.ignoresSafeArea())
        .navigationTitle("Podcasts")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Mono.black, for: .navigationBar)
        .task(id: loadKey) {
            if !submittedQuery.isEmpty {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
            }
            await load()
        }
    }

    private var loadKey: String {
        submittedQuery.isEmpty ? "category:\(selectedCategory)" : "search:\(submittedQuery)"
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Mono.muted)
            TextField("", text: $query, prompt: Text("Search podcasts and episodes").foregroundStyle(Mono.faint))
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
                        submittedQuery = ""
                    }
                }
            if !query.isEmpty {
                Button {
                    query = ""
                    submittedQuery = ""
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
        .frame(height: 46)
        .background(Mono.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Mono.line, lineWidth: 0.5))
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private var categoryChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(categories, id: \.self) { category in
                    NewUIChip(title: category, selected: selectedCategory == category) {
                        selectedCategory = category
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 4)
        }
        .scrollClipDisabled()
    }

    @ViewBuilder private var content: some View {
        if isLoading && cards.isEmpty {
            NewUILoadingState()
        } else if let errorMessage {
            NewUIMessageState(
                icon: "exclamationmark.triangle",
                title: "Couldn't load podcasts",
                message: errorMessage,
                actionTitle: "Try again"
            ) {
                Task { await load() }
            }
        } else if cards.isEmpty {
            NewUIMessageState(
                icon: "mic",
                title: submittedQuery.isEmpty ? "No shows found" : "No podcasts match “\(submittedQuery)”",
                message: "Try another search or category."
            )
        } else {
            NewUISectionHeader(title: submittedQuery.isEmpty ? (selectedCategory == "All" ? "Top shows" : "\(selectedCategory) shows") : "Results")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], alignment: .leading, spacing: 20) {
                ForEach(cards) { card in
                    NavigationLink(value: card.route) {
                        VStack(alignment: .leading, spacing: 8) {
                            NewUIFlexibleArtwork(url: card.artwork, circle: false)
                                .shadow(color: .black.opacity(0.3), radius: 10, y: 6)
                            Text(card.title)
                                .mono(.titleSmall)
                                .foregroundStyle(Mono.text)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            if let author = card.subtitle, !author.isEmpty {
                                Text(author)
                                    .mono(.bodySmall)
                                    .foregroundStyle(Mono.muted)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .buttonStyle(PressStyle(scale: 0.96))
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 4)
        }
    }

    private func submit() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        focused = false
        submittedQuery = text
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        let term = submittedQuery
        let category = selectedCategory
        if !term.isEmpty {
            cards = await NewUIData.searchPodcastCards(term, limit: 20)
        } else if category == "All" {
            cards = await NewUIData.podcastCards(limit: 20)
        } else {
            cards = await NewUIData.searchPodcastCards(category, limit: 20)
        }
        guard !Task.isCancelled, term == submittedQuery, category == selectedCategory else { return }
        if cards.isEmpty && term.isEmpty && category == "All" {
            errorMessage = "The podcast directory didn't return any shows. Check your connection and try again."
        }
        isLoading = false
    }
}

struct NewUIPodcastShowView: View {
    let browseId: String

    @State private var show: PodcastShowContent?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var nowPlaying = NowPlaying.shared

    private struct PodcastShowContent: Sendable {
        let title: String
        let author: String?
        let artwork: String?
        let episodes: [EpisodeItem]
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if isLoading {
                    NewUILoadingState()
                } else if let show {
                    NewUIDetailHeader(
                        artwork: show.artwork,
                        title: show.title,
                        subtitle: show.author ?? "",
                        meta: show.episodes.isEmpty ? "No episodes" : newUIPlural(show.episodes.count, "episode")
                    )
                    if !show.episodes.isEmpty {
                        HStack(spacing: 10) {
                            NewUIPillButton(title: "Play latest", icon: "play.fill", filled: true) {
                                play(episodeIndex: 0, in: show)
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 16)
                        .padding(.bottom, 6)
                        NewUISectionHeader(title: "Episodes")
                        ForEach(Array(show.episodes.enumerated()), id: \.offset) { index, episode in
                            let song = podcastSong(episode, show: show.artwork)
                            NewUISongRow(
                                song: song,
                                leading: nowPlaying.videoId == song.videoId ? .equalizer : .index(index),
                                subtitleOverride: episodeSubtitle(episode),
                                isPlaying: nowPlaying.isPlaying,
                                showMenu: false,
                                onTap: { play(episodeIndex: index, in: show) }
                            )
                        }
                    } else {
                        NewUIMessageState(icon: "mic", title: "No episodes", message: "This show has no playable episodes yet.")
                    }
                } else {
                    NewUIMessageState(
                        icon: "exclamationmark.triangle",
                        title: "Couldn't load podcast",
                        message: errorMessage ?? "This podcast isn't available right now.",
                        actionTitle: "Try again"
                    ) {
                        Task { await load() }
                    }
                }
                Color.clear.frame(height: 110)
            }
        }
        .scrollIndicators(.hidden)
        .background(Mono.black.ignoresSafeArea())
        .navigationTitle("Podcast")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Mono.black, for: .navigationBar)
        .task(id: browseId) { await load() }
    }

    private func podcastSong(_ episode: EpisodeItem, show: String?) -> SongItem {
        var song = episode.toSongItem()
        if let existing = song.thumbnailUrl, !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return song
        }
        if let show, !show.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            song.thumbnailUrl = show
        }
        return song
    }

    private func episodeSubtitle(_ episode: EpisodeItem) -> String {
        var parts: [String] = []
        if let date = episode.publishDate, !date.isEmpty { parts.append(date) }
        if episode.duration > 0 { parts.append(newUIFormatDuration(seconds: episode.duration)) }
        return parts.isEmpty ? (show?.author ?? "Episode") : parts.joined(separator: " · ")
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        show = nil
        guard let feedURL = PodcastRSSIdentity.feedURL(browseId),
              let feed = await PodcastRSSFeedLoader.shared.content(for: feedURL) else {
            errorMessage = "The podcast feed couldn't be loaded."
            isLoading = false
            return
        }
        var seen = Set<String>()
        let episodes = feed.episodes.compactMap { episode -> EpisodeItem? in
            guard let id = PodcastRSSIdentity.episodeID(feed: feedURL, episode: episode),
                  seen.insert(id).inserted,
                  PodcastRSSIdentity.match(id, episodes: feed.episodes) != nil else { return nil }
            return EpisodeItem(
                videoId: id,
                title: episode.title,
                artists: [YTArtist(name: feed.title)],
                duration: episode.duration ?? 0,
                thumbnailUrl: feed.artworkURL?.absoluteString,
                publishDate: nil,
                descriptionText: nil,
                viewsText: nil
            )
        }
        guard !Task.isCancelled else { return }
        show = PodcastShowContent(
            title: feed.title,
            author: feed.author,
            artwork: feed.artworkURL?.absoluteString,
            episodes: episodes
        )
        isLoading = false
        await EpisodePlaybackStore.shared.syncKnownEpisodes(episodes, podcastId: browseId, podcastName: feed.title)
    }

    private func play(episodeIndex: Int, in show: PodcastShowContent) {
        guard show.episodes.indices.contains(episodeIndex) else { return }
        let episodes = show.episodes
        let songs = episodes.map { podcastSong($0, show: show.artwork) }
        guard songs.indices.contains(episodeIndex) else { return }
        let song = songs[episodeIndex]
        Task { @MainActor in
            let saved = await EpisodePlaybackStore.shared.position(for: song.videoId)
            PlaybackQueue.play(song, in: songs, log: Log.podcastDetail, context: "NewUI podcast")
            if let saved, saved.position > 10, !saved.isFinished {
                NowPlaying.shared.requestPodcastResumePosition(saved.position, for: song.videoId)
            }
        }
    }
}
