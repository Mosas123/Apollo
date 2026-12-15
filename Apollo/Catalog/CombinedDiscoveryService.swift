import Foundation

/// Phase 4: blend another catalogue into Apollo's discovery without giving it
/// audio. Apple charts provide editorial movement; each entry is resolved to
/// an exact Deezer catalogue object; audio remains independent.
@MainActor
enum CombinedDiscoveryService {
    private static var cache: [String: (sections: [ExploreSection], at: Date)] = [:]
    private static let ttl: TimeInterval = 6 * 60 * 60

    static func appleChartSections(limit: Int = 6) async -> [ExploreSection] {
        guard DeezerNativeTransport.sharedCatalogue != nil else { return [] }
        let storefront = SettingsStore.shared.contentCountry
        let country = storefront.isEmpty ? "us" : storefront.lowercased()
        let key = "\(country)|\(limit)"

        if let cached = cache[key], Date().timeIntervalSince(cached.at) < ttl {
            return cached.sections
        }

        let songs = await appleSections(kind:.songs,country:country,limit:limit)
        let albums = await appleSections(kind:.albums,country:country,limit:limit)
        let sections = [songs, albums].compactMap { $0 }
        if !sections.isEmpty && !Task.isCancelled { cache[key] = (sections, Date()) }
        return sections
    }

    private static func appleSections(
        kind: AppleChartKind,
        country: String,
        limit: Int
    ) async -> ExploreSection? {
        let charts = await AppleChartsClient().top(kind: kind, country: country, limit: limit)
        guard !charts.isEmpty, let catalogue = DeezerNativeTransport.sharedCatalogue,
              let window = try? DeezerPageWindow(limit:10) else { return nil }

        var items: [YTItem] = []
        var seen = Set<String>()

        for chart in charts {
            guard !Task.isCancelled else { break }
            let query = "\(chart.title) \(chart.artist)"
            let item: YTItem
            switch kind {
            case .songs:
                guard case .tracks(let page) = try? await catalogue.search(.track,query:query,window:window) else { continue }
                let matches = page.items.map(DeezerApolloMapper.track).filter {
                    TextMatch.normalize($0.title) == TextMatch.normalize(chart.title) &&
                    $0.artists.contains { TextMatch.normalizeArtist($0.name) == TextMatch.normalizeArtist(chart.artist) }
                }
                guard matches.count == 1, let track = matches.first,
                      let song = try? DeezerCatalogueUIMapper.song(from:track) else { continue }
                item = .song(song)
            case .albums:
                guard case .albums(let page) = try? await catalogue.search(.album,query:query,window:window) else { continue }
                let matches = page.items.map(DeezerApolloMapper.album).filter {
                    TextMatch.normalize($0.title) == TextMatch.normalize(chart.title) &&
                    $0.artists.contains { TextMatch.normalizeArtist($0.name) == TextMatch.normalizeArtist(chart.artist) }
                }
                guard matches.count == 1, let album = matches.first,
                      let mapped = try? DeezerCatalogueUIMapper.album(from:album) else { continue }
                item = .album(mapped)
            }
            guard seen.insert(item.id).inserted else { continue }
            items.append(item)
        }

        guard !items.isEmpty else { return nil }
        let title = kind == .songs ? "Apple Music · Top Songs" : "Apple Music · Top Albums"
        return ExploreSection(title: title, kind: .cards, items: items, moods: [])
    }
}
