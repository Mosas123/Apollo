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

private struct DeezerPlaylistSearchResponse: Decodable {
    let data: [DeezerPlaylistSummary]
}

struct DeezerPlaylistSummary: Sendable, Decodable {
    let id: Int
    let title: String
    let nb_tracks: Int?
    let user: DeezerRadioArtist?
}

/// Tempo and gain of one Deezer track. Deezer reports 0 when it has no value.
struct DeezerTrackFeatures: Sendable, Decodable {
    let id: Int
    let bpm: Double?
    let gain: Double?
    let album: DeezerAlbumReference?
    /// A 30 s MP3 preview (a signed, expiring address; empty when Deezer
    /// has none).
    let preview: String?
    let title: String?
    let artist: DeezerRadioArtist?
}

/// A track's 30 s preview, and which track it is (for the radio report).
struct DeezerPreview: Sendable {
    let url: URL
    let trackID: Int
    let title: String
    let artist: String
}

struct DeezerAlbumReference: Sendable, Decodable {
    let id: Int
}

/// An album's genres. `id` is required so Deezer's error replies (HTTP 200
/// with an `error` object) never decode as an album without genres.
private struct DeezerAlbumDetail: Decodable {
    struct Genre: Decodable {
        let id: Int
        let name: String
    }

    struct Genres: Decodable {
        let data: [Genre]
    }

    let id: Int
    let genres: Genres?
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
    /// Tracks already matched in this app run: the energy and genre lookups
    /// of one song share a single search.
    private var trackMemo: [String: DeezerTrackFeatures] = [:]
    private var trackMisses = Set<String>()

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

    /// Songs of one style ("salsa"), from the Deezer playlist that best
    /// matches the name: an editorial one ("Deezer … Editor") when there is
    /// one, otherwise the largest. Two small JSON requests.
    func styleTracks(style: String, limit: Int = 50) async -> (playlist: String, tracks: [DeezerRadioTrack]) {
        guard let found: DeezerPlaylistSearchResponse = await get(
            "https://api.deezer.com/search/playlist",
            query: [URLQueryItem(name: "q", value: style), URLQueryItem(name: "limit", value: "10")]
        ) else { return ("", []) }
        let choices = found.data.map { summary in
            RadioStylePlaylist(
                id: summary.id,
                title: summary.title,
                owner: summary.user?.name ?? "",
                tracks: summary.nb_tracks ?? 0
            )
        }
        guard let playlist = RadioStylePolicy.bestPlaylist(choices, style: style) else { return ("", []) }
        guard let response: DeezerRadioResponse = await get(
            "https://api.deezer.com/playlist/\(playlist.id)/tracks",
            query: [URLQueryItem(name: "limit", value: String(limit))]
        ) else { return (playlist.title, []) }
        return (playlist.title, response.data)
    }

    /// Tempo and gain for a song: exact match by ISRC first, then a title +
    /// artist search whose result must match the title and one of the song's
    /// credited artists exactly. A few small JSON requests at most.
    func trackFeatures(isrc: String?, title: String, artists: [String]) async -> DeezerTrackFeatures? {
        let artistKeys = artists.map(TextMatch.normalizeArtist).joined(separator: ",")
        let memoKey = [isrc ?? "", TextMatch.normalizeTitle(title), artistKeys].joined(separator: "|")
        if let known = trackMemo[memoKey] { return known }
        guard !trackMisses.contains(memoKey) else { return nil }
        let found = await matchTrack(isrc: isrc, title: title, artists: artists)
        if trackMemo.count + trackMisses.count > 600 {
            trackMemo.removeAll()
            trackMisses.removeAll()
        }
        if let found {
            trackMemo[memoKey] = found
        } else {
            trackMisses.insert(memoKey)
        }
        return found
    }

    /// The genres of the album a song is on ("Reggae", "Latin Music"…), via
    /// the same track match as `trackFeatures`. Cached per album on disk.
    func albumGenres(isrc: String?, title: String, artists: [String]) async -> [String]? {
        guard let albumID = await trackFeatures(isrc: isrc, title: title, artists: artists)?.album?.id,
              albumID > 0 else { return nil }
        let key = "deezer.album.genres.\(albumID)"
        if let cached = await RadioDiscoveryCache.shared.load([String].self, for: key) {
            return cached
        }
        guard let album: DeezerAlbumDetail = await get("https://api.deezer.com/album/\(albumID)", query: []) else {
            return nil
        }
        let names = (album.genres?.data ?? []).filter { $0.id > 0 }.map(\.name)
        // Albums without genres are rarely fixed: remember that for a week.
        let ttl: TimeInterval = names.isEmpty ? 7 * 24 * 60 * 60 : 90 * 24 * 60 * 60
        await RadioDiscoveryCache.shared.store(names, for: key, ttl: ttl)
        return names
    }

    /// The 30 s preview of a song, via the same track match as
    /// `trackFeatures`.
    func preview(isrc: String?, title: String, artists: [String]) async -> DeezerPreview? {
        guard let track = await trackFeatures(isrc: isrc, title: title, artists: artists),
              let address = track.preview, !address.isEmpty,
              let url = URL(string: address) else { return nil }
        return DeezerPreview(url: url, trackID: track.id, title: track.title ?? "", artist: track.artist?.name ?? "")
    }

    private func matchTrack(isrc: String?, title: String, artists: [String]) async -> DeezerTrackFeatures? {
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
        let wantedCore = Self.coreTitle(title)
        // Deezer may credit a different artist of the song as the main one.
        let wantedArtists = Set(names.map(TextMatch.normalizeArtist))
        // Strict search first; a plain one only when it finds nothing; then
        // the bare title ("Tiroteo" for "Tiroteo - Remix").
        var queries = ["artist:\"\(lead)\" track:\"\(title)\"", "\(lead) \(title)"]
        let bare = Self.bareTitle(title)
        if !bare.isEmpty, bare != title {
            queries.append("artist:\"\(lead)\" track:\"\(bare)\"")
        }
        for query in queries {
            guard let search: DeezerRadioResponse = await get(
                "https://api.deezer.com/search/track",
                query: [
                    URLQueryItem(name: "q", value: query),
                    URLQueryItem(name: "limit", value: "10")
                ]
            ) else { continue }
            let byArtist = search.data.filter { track in
                wantedArtists.contains(TextMatch.normalizeArtist(track.artist?.name ?? ""))
            }
            // The same title first; else the same song in another version:
            // Deezer writes "Tiroteo (Remix)" where we have "Tiroteo -
            // Remix", and its genre and energy are close enough.
            let match = byArtist.first { TextMatch.normalizeTitle($0.title) == wantedTitle }
                ?? byArtist.first { !wantedCore.isEmpty && Self.coreTitle($0.title) == wantedCore }
            if let match {
                return await get("https://api.deezer.com/track/\(match.id)", query: [])
            }
        }
        return nil
    }

    /// A title without its version: no brackets, featured acts or
    /// " - Remix" / " - En Vivo" ending, normalized for comparing.
    static func coreTitle(_ title: String) -> String {
        TextMatch.normalizeTitle(bareTitle(title))
    }

    /// A title without its " - …" version ending, as typed for a search.
    static func bareTitle(_ title: String) -> String {
        let cut = title.replacingOccurrences(of: "\\s+-\\s+.*$", with: "", options: .regularExpression)
        return TextMatch.queryTitle(cut).trimmingCharacters(in: .whitespacesAndNewlines)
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
