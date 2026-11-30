import Foundation

struct DeezerRadioTrack: Sendable, Decodable {
    let id: Int
    let title: String
    let duration: Int?
    let explicit_lyrics: Bool?
    let artist: DeezerRadioArtist?
}

struct DeezerRadioArtist: Sendable, Decodable {
    let id: Int
    let name: String
}

private struct DeezerRadioResponse: Decodable {
    let data: [DeezerRadioTrack]
}

/// Tempo and gain of one Deezer track. Deezer reports 0 when it has no value.
struct DeezerTrackFeatures: Sendable, Decodable {
    let id: Int
    let bpm: Double?
    let gain: Double?
}

private struct DeezerArtistSearchResponse: Decodable {
    let data: [DeezerRadioArtist]
}

private struct DeezerRelatedResponse: Decodable {
    let data: [DeezerRadioArtist]
}

/// Free Deezer radio/related endpoints. The artist id is cached on disk, so a
/// radio start normally costs one or two fast JSON requests.
actor DeezerRadioClient {
    static let shared = DeezerRadioClient()

    private let session: URLSession
    private let decoder = JSONDecoder()

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        session = URLSession(configuration: config)
    }

    func relatedArtistNames(artistName: String, limit: Int = 10) async -> [String] {
        guard let id = await artistID(for: artistName),
              let response: DeezerRelatedResponse = await get(
                  "https://api.deezer.com/artist/\(id)/related",
                  query: [URLQueryItem(name: "limit", value: String(limit))]
              ) else { return [] }
        return response.data.map(\.name)
    }

    func radioTracks(artistName: String, limit: Int = 24) async -> [DeezerRadioTrack] {
        guard let id = await artistID(for: artistName),
              let response: DeezerRadioResponse = await get(
                  "https://api.deezer.com/artist/\(id)/radio",
                  query: [URLQueryItem(name: "limit", value: String(limit))]
              ) else { return [] }
        return response.data
    }

    /// Tempo and gain for a song: exact match by ISRC first, then a title +
    /// artist search whose result must match the title and one of the song's
    /// credited artists exactly. A few small JSON requests at most.
    func trackFeatures(isrc: String?, title: String, artists: [String]) async -> DeezerTrackFeatures? {
        if let isrc = isrc?.trimmingCharacters(in: .whitespacesAndNewlines), !isrc.isEmpty,
           let features: DeezerTrackFeatures = await get("https://api.deezer.com/track/isrc:\(isrc)", query: []),
           features.id > 0 {
            return features
        }
        let names = artists
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !title.isEmpty, let lead = names.first else { return nil }
        let wantedTitle = TextMatch.normalizeTitle(title)
        // Deezer may credit a different artist of the song as the main one.
        let wantedArtists = Set(names.map(TextMatch.normalizeArtist))
        // Strict search first; a plain one only when it finds nothing.
        let queries = ["artist:\"\(lead)\" track:\"\(title)\"", "\(lead) \(title)"]
        for query in queries {
            guard let search: DeezerRadioResponse = await get(
                "https://api.deezer.com/search/track",
                query: [
                    URLQueryItem(name: "q", value: query),
                    URLQueryItem(name: "limit", value: "10")
                ]
            ) else { continue }
            let match = search.data.first { track in
                TextMatch.normalizeTitle(track.title) == wantedTitle
                    && wantedArtists.contains(TextMatch.normalizeArtist(track.artist?.name ?? ""))
            }
            if let match {
                return await get("https://api.deezer.com/track/\(match.id)", query: [])
            }
        }
        return nil
    }

    private func artistID(for name: String) async -> Int? {
        let key = "deezer.artist.\(name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines))"
        if let cached = await RadioDiscoveryCache.shared.load(Int.self, for: key) {
            return cached
        }
        guard let response: DeezerArtistSearchResponse = await get(
            "https://api.deezer.com/search/artist",
            query: [
                URLQueryItem(name: "q", value: name),
                URLQueryItem(name: "limit", value: "5")
            ]
        ) else { return nil }
        let wanted = TextMatch.normalizeArtist(name)
        let match = response.data.first {
            TextMatch.normalizeArtist($0.name) == wanted
        } ?? response.data.first
        guard let id = match?.id else { return nil }
        await RadioDiscoveryCache.shared.store(id, for: key, ttl: 30 * 24 * 60 * 60)
        return id
    }

    private func get<T: Decodable>(_ base: String, query: [URLQueryItem]) async -> T? {
        var components = URLComponents(string: base)
        if !query.isEmpty {
            components?.queryItems = query
        }
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              http.mimeType?.contains("json") == true,
              let decoded = try? decoder.decode(T.self, from: data) else {
            return nil
        }
        return decoded
    }
}
