import Foundation

struct ListenBrainzSimilarArtist: Sendable, Decodable {
    let name: String
    let score: Int?
}

/// ListenBrainz Labs is useful but slow. It is only a complement: the caller
/// reads cached names synchronously and starts a background prefetch.
actor ListenBrainzClient {
    static let shared = ListenBrainzClient()

    private let session: URLSession
    private let decoder = JSONDecoder()
    private let algorithm = "session_based_days_7500_session_300_contribution_3_threshold_10_limit_100_filter_True_skip_30"
    private let ttl: TimeInterval = 7 * 24 * 60 * 60

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 10
        session = URLSession(configuration: config)
    }

    func cachedSimilarArtistNames(mbid: String, limit: Int = 5) async -> [String] {
        await RadioDiscoveryCache.shared.load(
            [String].self,
            for: cacheKey(mbid: mbid, limit: limit)
        ) ?? []
    }

    func prefetch(mbid: String, limit: Int = 5) async {
        if !(await cachedSimilarArtistNames(mbid: mbid, limit: limit)).isEmpty { return }
        _ = await fetchSimilarArtistNames(mbid: mbid, limit: limit)
    }

    func fetchSimilarArtistNames(mbid: String, limit: Int = 5) async -> [String] {
        var components = URLComponents(string: "https://labs.api.listenbrainz.org/similar-artists/json")
        components?.queryItems = [
            URLQueryItem(name: "artist_mbids", value: mbid),
            URLQueryItem(name: "algorithm", value: algorithm),
            URLQueryItem(name: "max_similar_artists", value: String(limit))
        ]
        guard let url = components?.url else { return [] }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              http.mimeType == "application/json",
              let artists = try? decoder.decode([ListenBrainzSimilarArtist].self, from: data) else {
            return []
        }
        let names = artists
            .sorted { ($0.score ?? 0) > ($1.score ?? 0) }
            .map(\.name)
            .filter { !$0.isEmpty }
            .prefix(limit)
        let result = Array(names)
        await RadioDiscoveryCache.shared.store(
            result,
            for: cacheKey(mbid: mbid, limit: limit),
            ttl: ttl
        )
        return result
    }

    private func cacheKey(mbid: String, limit: Int) -> String {
        "listenbrainz.\(mbid).\(limit)"
    }
}
