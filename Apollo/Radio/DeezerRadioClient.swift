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
        components?.queryItems = query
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
