import Foundation

/// Local recommendations from the learned taste profile — used when the AI is
/// off (or returns nothing). Artists come from YouTube Music's "related
/// artists"; podcasts from Podcast Index trending / iTunes and publisher RSS feeds.
@MainActor
enum LocalDiscoveryService {
    // MARK: - Artists

    static func artists(limit: Int = 10) async -> [ArtistItem] {
        let seeds = await seedArtistNames()
        guard !seeds.isEmpty else { return [] }

        var results: [ArtistItem] = []
        var seen = Set<String>()
        let known = Set(seeds.map { $0.lowercased() })

        for name in seeds.prefix(3) {
            guard let seed = await resolveArtist(name),
                  let json = try? await InnerTubeClient.apolloShared.browse(browseId: seed.browseId).value else { continue }
            let detail = ArtistDetailViewModel.parseArtistDetail(from: json, browseId: seed.browseId)
            for related in detail.relatedArtists {
                guard !known.contains(related.name.lowercased()),
                      seen.insert(related.browseId).inserted else { continue }
                results.append(related)
                if results.count >= limit { return results }
            }
        }
        return results
    }

    private static func seedArtistNames() async -> [String] {
        var seeds = TasteProfileStore.shared.topArtists(limit: 6)
        if seeds.isEmpty {
            seeds = (try? await DatabaseService.shared.fetchArtists(limit: 6))?.map(\.name) ?? []
        }
        if seeds.isEmpty {
            let liked = (try? await DatabaseService.shared.fetchAllLikedSongs()) ?? []
            var seen = Set<String>()
            for song in liked {
                guard let artist = song.artistName, !artist.isEmpty,
                      seen.insert(artist).inserted else { continue }
                seeds.append(artist)
                if seeds.count >= 6 { break }
            }
        }
        return seeds
    }

    private static func resolveArtist(_ name: String) async -> ArtistItem? {
        guard !name.isEmpty, let raw = try? await SearchService.shared.search(query: name) else { return nil }
        for section in SearchParser.parseSearchResults(from: raw) {
            for item in section.items {
                if case .artist(let artist) = item { return artist }
            }
        }
        return nil
    }

    // MARK: - Podcasts

    /// Native RSS directory results. Neither provider requires matching a
    /// podcast to a YouTube Music episode, and no credentials are embedded.
    static func podcasts(limit: Int = 8) async -> [YTItem] {
        guard limit > 0 else { return [] }
        if let client = PodcastIndexClient.fromSettings(),
           let feeds = try? await client.trending(max:min(limit + 4,60)) {
            let shows = podcastItems(feeds:feeds)
            if !shows.isEmpty { return Array(shows.prefix(limit)) }
        }
        var terms = TasteProfileStore.shared.topArtists(limit:2)
        terms += TasteProfileStore.shared.topGenres(limit:3)
        terms += ["music","culture","comedy","news"]
        var items: [YTItem] = []
        var seen = Set<String>()
        for term in terms {
            guard !Task.isCancelled else { return [] }
            let rows = await iTunesPodcasts(term:term,limit:6)
            for row in rows where seen.insert(row.browseId).inserted {
                items.append(.podcast(row))
                if items.count >= limit { return items }
            }
        }
        return items
    }

    /// Shared directory entry point for the native podcast search screen.
    /// Music search and matching remain independent of these results.
    static func searchPodcasts(_ query: String, limit: Int = 20) async -> [YTItem] {
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !term.isEmpty, limit > 0 else { return [] }
        let bounded = min(limit,60)
        if let client = PodcastIndexClient.fromSettings(),
           let feeds = try? await client.search(term,max:bounded) {
            let shows = podcastItems(feeds:feeds)
            if !shows.isEmpty { return Array(shows.prefix(bounded)) }
        }
        guard !Task.isCancelled else { return [] }
        return await iTunesPodcasts(term:term,limit:bounded).map(YTItem.podcast)
    }

    static func searchPodcastSections(_ query: String) async -> [SearchSection] {
        let shows = await searchPodcasts(query)
        guard !Task.isCancelled else { return [] }
        var sections: [SearchSection] = []
        if !shows.isEmpty { sections.append(SearchSection(title:"Podcasts",items:shows)) }
        let wanted = TextMatch.normalizeTitle(query)
        guard !wanted.isEmpty else { return sections }
        var episodes: [YTItem] = []
        var seen = Set<String>()
        for item in shows.prefix(4) {
            guard !Task.isCancelled else { return [] }
            guard case .podcast(let show) = item,
                  let feedURL = PodcastRSSIdentity.feedURL(show.browseId),
                  let content = await PodcastRSSFeedLoader.shared.content(for:feedURL) else { continue }
            for episode in content.episodes where TextMatch.normalizeTitle(episode.title).contains(wanted) {
                guard let id = PodcastRSSIdentity.episodeID(feed:feedURL,episode:episode),
                      seen.insert(id).inserted,
                      PodcastRSSIdentity.match(id,episodes:content.episodes) != nil else { continue }
                episodes.append(.episode(EpisodeItem(videoId:id,title:episode.title,
                    artists:[YTArtist(name:content.title)],duration:episode.duration ?? 0,
                    thumbnailUrl:content.artworkURL?.absoluteString ?? show.thumbnailUrl,
                    publishDate:nil,descriptionText:nil,viewsText:nil)))
                if episodes.count >= 20 { break }
            }
            if episodes.count >= 20 { break }
        }
        if !episodes.isEmpty { sections.append(SearchSection(title:"Episodes",items:episodes)) }
        return sections
    }

    static func podcastCategory(_ category: String, limit: Int = 12) async -> [YTItem] {
        if let client = PodcastIndexClient.fromSettings(),
           let feeds = try? await client.trending(max:limit,category:category) {
            let rows = podcastItems(feeds:feeds)
            if !rows.isEmpty { return Array(rows.prefix(limit)) }
        }
        return await iTunesPodcasts(term:category,limit:limit).map(YTItem.podcast)
    }

    private static func podcastItems(feeds: [PodcastIndexFeed]) -> [YTItem] {
        var seen = Set<String>()
        return feeds.compactMap { feed in
            guard let title = feed.title, !title.isEmpty,
                  let url = feed.rssURL, let id = PodcastRSSIdentity.showID(url),
                  seen.insert(id).inserted else { return nil }
            return .podcast(PodcastItem(browseId:id,title:title,author:feed.displayAuthor,
                                       thumbnailUrl:feed.artworkURL?.absoluteString))
        }
    }

    private struct ITunesPodcastResponse: Decodable {
        struct Result: Decodable {
            let collectionName: String?
            let artistName: String?
            let feedUrl: String?
            let artworkUrl600: String?
        }
        let results: [Result]?
    }

    private static func iTunesPodcasts(term: String, limit: Int) async -> [PodcastItem] {
        var components = URLComponents(string:"https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name:"term",value:term),
            URLQueryItem(name:"entity",value:"podcast"),
            URLQueryItem(name:"limit",value:"\(min(60,max(1,limit)))"),
            URLQueryItem(name:"country",value:Locale.current.region?.identifier.lowercased() ?? "us")
        ]
        guard let url = components?.url else { return [] }
        var request = URLRequest(url:url)
        request.timeoutInterval = 8
        guard let (data,response) = try? await URLSession.shared.data(for:request),
              !Task.isCancelled, let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(ITunesPodcastResponse.self,from:data) else { return [] }
        var seen = Set<String>()
        return (decoded.results ?? []).compactMap { result in
            guard let title = result.collectionName, !title.isEmpty,
                  let raw = result.feedUrl, let feed = URL(string:raw),
                  let id = PodcastRSSIdentity.showID(feed), seen.insert(id).inserted else { return nil }
            return PodcastItem(browseId:id,title:title,author:result.artistName,thumbnailUrl:result.artworkUrl600)
        }
    }
}
