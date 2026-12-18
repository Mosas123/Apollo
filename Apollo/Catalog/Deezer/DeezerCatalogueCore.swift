import Foundation

// D2.0B: consolidated app-side catalogue core; no live transport or default exchange.
// D1 source snapshots remain in scripts as historical evidence until the cutover passes.
// All active requests in this stage use explicit offline fixture injection.

enum DeezerSearchCacheError: Error, Equatable {
    case busy
    case duplicateInFlight
}

// MARK: - DeezerTrackParser
// D1.1 laboratory DTOs: deliberately not wired to the production catalogue.
struct DeezerSearchArtist: Decodable, Sendable {
    let id: Int64
    let name: String
    let pictureXL: String?
    enum CodingKeys: String, CodingKey {
        case id, name
        case pictureXL = "picture_xl"
    }
}

struct DeezerSearchAlbum: Decodable, Sendable {
    let id: Int64
    let title: String
    let coverXL: String?
    let coverBig: String?
    enum CodingKeys: String, CodingKey {
        case id, title
        case coverXL = "cover_xl"
        case coverBig = "cover_big"
    }
}

struct DeezerSearchTrack: Decodable, Sendable {
    let id: Int64
    let title: String
    let titleShort: String?
    let titleVersion: String?
    let isrc: String?
    let duration: Int?
    let readable: Bool?
    let explicitLyrics: Bool?
    let rank: Int?
    let artist: DeezerSearchArtist
    let album: DeezerSearchAlbum?

    enum CodingKeys: String, CodingKey {
        case id, title, isrc, duration, readable, rank, artist, album
        case titleShort = "title_short"
        case titleVersion = "title_version"
        case explicitLyrics = "explicit_lyrics"
    }

    var durationMS: Int? {
        guard let duration, duration >= 0, duration <= Int.max / 1000 else { return nil }
        return duration * 1000
    }
    // Experimental namespace only; production identity migration is a later gate.
    var qualifiedID: String { "deezer:track:\(id)" }
}

enum DeezerSearchParseError: Error, Equatable {
    case api(code: Int?)
    case malformed
    case invalidTrack(index: Int)
    case oversized
}

struct DeezerTrackPage: Sendable {
    let tracks: [DeezerSearchTrack]
    let total: Int?
    // Pagination URL deliberately not retained or followed in this stage.
}

enum DeezerTrackParser {
    private struct ErrorEnvelope: Decodable {
        let code: Int?
    }
    private struct Envelope: Decodable {
        let data: [DeezerSearchTrack]?
        let total: Int?
        let error: ErrorEnvelope?
    }

    static func parse(_ data: Data) throws -> DeezerTrackPage {
        guard data.count <= 2_000_000 else { throw DeezerSearchParseError.oversized }
        let decoder = JSONDecoder()
        // Check API error first, even when data is malformed.
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           root.keys.contains("error") {
            guard let error = root["error"] as? [String: Any],
                  JSONSerialization.isValidJSONObject(error),
                  let bytes = try? JSONSerialization.data(withJSONObject: error),
                  let value = try? decoder.decode(ErrorEnvelope.self, from: bytes) else {
                throw DeezerSearchParseError.malformed
            }
            throw DeezerSearchParseError.api(code: value.code)
        }
        guard let envelope = try? decoder.decode(Envelope.self, from: data),
              let tracks = envelope.data,
              envelope.total.map({ $0 >= 0 }) ?? true else {
            throw DeezerSearchParseError.malformed
        }
        for (index, track) in tracks.enumerated() {
            let nonempty: (String) -> Bool = { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            guard track.id > 0, track.artist.id > 0,
                  nonempty(track.title), nonempty(track.artist.name),
                  track.album.map({ $0.id > 0 && nonempty($0.title) }) ?? true,
                  track.duration == nil || track.durationMS != nil else {
                throw DeezerSearchParseError.invalidTrack(index: index)
            }
        }
        return DeezerTrackPage(tracks: tracks, total: envelope.total)
    }
}

// MARK: - DeezerTrackHTTPClient
enum DeezerHTTPError: Error, Equatable {
    case invalidQuery
    case invalidLimit
    case invalidResponse
    case http(Int)
    case unexpectedContentType
    case oversized
}

struct DeezerHTTPPayload: Sendable {
    let status: Int
    let mimeType: String?
    let body: Data
}

enum DeezerHTTPPolicy {
    static let maxBytes = 2_000_000

    static func searchRequest(query: String, limit: Int) throws -> URLRequest {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 512 else {
            throw DeezerHTTPError.invalidQuery
        }
        guard (1...50).contains(limit) else { throw DeezerHTTPError.invalidLimit }
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "api.deezer.com"
        parts.path = "/search/track"
        parts.queryItems = [
            URLQueryItem(name: "q", value: trimmed),
            URLQueryItem(name: "limit", value: String(limit))
        ]
        // Encode literal plus to avoid form-decoding ambiguity.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw DeezerHTTPError.invalidQuery }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        return request
    }

    static func validate(status: Int, mimeType: String?) throws {
        guard status == 200 else { throw DeezerHTTPError.http(status) }
        guard let mime = mimeType?.lowercased(), mime == "application/json" || mime.hasSuffix("+json") else {
            throw DeezerHTTPError.unexpectedContentType
        }
    }
}

struct DeezerTrackHTTPClient: Sendable {
    typealias Exchange = @Sendable (URLRequest) async throws -> DeezerHTTPPayload
    private let exchange: Exchange

    init(exchange: @escaping Exchange) {
        self.exchange = exchange
    }

    func search(query: String, limit: Int = 20) async throws -> DeezerTrackPage {
        try Task.checkCancellation()
        let request = try DeezerHTTPPolicy.searchRequest(query: query, limit: limit)
        let payload = try await exchange(request)
        try Task.checkCancellation()
        try DeezerHTTPPolicy.validate(status: payload.status, mimeType: payload.mimeType)
        guard payload.body.count <= DeezerHTTPPolicy.maxBytes else { throw DeezerHTTPError.oversized }
        return try DeezerTrackParser.parse(payload.body)
    }
}

// MARK: - DeezerCatalogPageParser
// D1.4: provisional public search response shapes, offline only.
// No pagination links, audio URLs, account data or production identity mapping.
protocol DeezerCatalogEntity: Decodable, Sendable {
    var id: Int64 { get }
    var displayName: String { get }
    static var kind: String { get }
    var validMetadata: Bool { get }
    var validIdentity: Bool { get }
}

extension DeezerCatalogEntity {
    var qualifiedID: String { "deezer:\(Self.kind):\(id)" }
    var validMetadata: Bool { true }
    var validIdentity: Bool {
        id > 0 && !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct DeezerAlbumSearchItem: DeezerCatalogEntity {
    static let kind = "album"
    let id: Int64
    let title: String
    let artist: DeezerSearchArtist?
    let coverXL: String?
    let coverBig: String?
    let trackCount: Int?
    let releaseDate: String?
    let recordType: String?
    var displayName: String { title }
    var validMetadata: Bool {
        (trackCount.map { $0 >= 0 } ?? true) &&
        (artist.map { $0.id > 0 && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? true)
    }
    enum CodingKeys: String, CodingKey {
        case id, title, artist
        case coverXL = "cover_xl", coverBig = "cover_big"
        case trackCount = "nb_tracks", releaseDate = "release_date", recordType = "record_type"
    }
}

struct DeezerArtistSearchItem: DeezerCatalogEntity {
    static let kind = "artist"
    let id: Int64
    let name: String
    let pictureXL: String?
    let albumCount: Int?
    let fanCount: Int?
    var displayName: String { name }
    var validMetadata: Bool {
        (albumCount.map { $0 >= 0 } ?? true) && (fanCount.map { $0 >= 0 } ?? true)
    }
    enum CodingKeys: String, CodingKey {
        case id, name
        case pictureXL = "picture_xl", albumCount = "nb_album", fanCount = "nb_fan"
    }
}

struct DeezerPlaylistSearchItem: DeezerCatalogEntity {
    static let kind = "playlist"
    struct Creator: Decodable, Sendable {
        let id: Int64?
        let name: String?
    }
    let id: Int64
    let title: String
    let pictureXL: String?
    let trackCount: Int?
    let isPublic: Bool?
    let creator: Creator?
    var displayName: String { title }
    var validMetadata: Bool { trackCount.map { $0 >= 0 } ?? true }
    enum CodingKeys: String, CodingKey {
        case id, title, creator
        case pictureXL = "picture_xl", trackCount = "nb_tracks", isPublic = "public"
    }
}

enum DeezerCatalogPageError: Error, Equatable {
    case api(code: Int?)
    case malformed
    case invalidEntity(index: Int)
    case duplicateID(index: Int)
    case oversized
}

struct DeezerCatalogPage<Item: DeezerCatalogEntity>: Sendable {
    let items: [Item]
    let total: Int?
}

enum DeezerCatalogPageParser {
    private struct APIError: Decodable { let code: Int? }
    private struct Envelope<Item: DeezerCatalogEntity>: Decodable {
        let data: [Item]
        let total: Int?
        enum CodingKeys: String, CodingKey { case data, total, error }
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if container.contains(.error) {
                let error = try container.decode(APIError.self, forKey: .error)
                throw DeezerCatalogPageError.api(code: error.code)
            }
            data = try container.decode([Item].self, forKey: .data)
            total = try container.decodeIfPresent(Int.self, forKey: .total)
        }
    }

    static func parse<Item: DeezerCatalogEntity>(_ type: Item.Type, data: Data) throws -> DeezerCatalogPage<Item> {
        guard data.count <= 2_000_000 else { throw DeezerCatalogPageError.oversized }
        let envelope: Envelope<Item>
        do {
            envelope = try JSONDecoder().decode(Envelope<Item>.self, from: data)
        } catch let error as DeezerCatalogPageError {
            throw error
        } catch {
            throw DeezerCatalogPageError.malformed
        }
        guard envelope.total.map({ $0 >= 0 }) ?? true else { throw DeezerCatalogPageError.malformed }
        var seen = Set<Int64>()
        for (index, item) in envelope.data.enumerated() {
            guard item.validIdentity, item.validMetadata else { throw DeezerCatalogPageError.invalidEntity(index: index) }
            guard seen.insert(item.id).inserted else { throw DeezerCatalogPageError.duplicateID(index: index) }
        }
        return DeezerCatalogPage(items: envelope.data, total: envelope.total)
    }
}

// MARK: - DeezerPublicRoutes
// D1.5: provisional public route contract. No URLs from remote JSON are used.
enum DeezerSearchKind: String, CaseIterable, Sendable {
    case track, album, artist, playlist
}

enum DeezerRouteError: Error, Equatable {
    case invalidOffset
    case invalidID
    case invalidPageCount
}

struct DeezerPageWindow: Sendable, Equatable {
    static let maxOffset = 1000
    let offset: Int
    let limit: Int

    init(offset: Int = 0, limit: Int = 20) throws {
        guard (0...Self.maxOffset).contains(offset) else { throw DeezerRouteError.invalidOffset }
        guard (1...50).contains(limit) else { throw DeezerHTTPError.invalidLimit }
        self.offset = offset
        self.limit = limit
    }

    // Explicit caller-driven pagination: no auto-fetch, no remote next URL.
    // A known total allows a short page; an unknown total ends at a short page.
    func nextOffset(count: Int, total: Int?) throws -> Int? {
        guard (0...limit).contains(count), total.map({ $0 >= 0 }) ?? true else {
            throw DeezerRouteError.invalidPageCount
        }
        guard count > 0 else { return nil }
        let next = offset + count
        guard next <= Self.maxOffset else { return nil }
        if let total { return next < total ? next : nil }
        return count == limit ? next : nil
    }
}

enum DeezerPublicRoutes {
    static func search(_ kind: DeezerSearchKind, query: String, window: DeezerPageWindow) throws -> URLRequest {
        // Reuse D1.2 encoding, bounds, headers and timeout.
        var request = try DeezerHTTPPolicy.searchRequest(query: query, limit: window.limit)
        guard let url = request.url,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw DeezerHTTPError.invalidQuery
        }
        parts.path = "/search/\(kind.rawValue)"
        // Preserve already encoded query (especially literal +).
        if window.offset > 0 {
            parts.percentEncodedQuery = (parts.percentEncodedQuery ?? "") + "&index=\(window.offset)"
        }
        guard let resolved = parts.url else { throw DeezerHTTPError.invalidQuery }
        request.url = resolved
        return request
    }

    // Request construction only; detail decoding is deliberately a separate gate.
    static func detail(_ kind: DeezerSearchKind, id: Int64) throws -> URLRequest {
        guard id > 0 else { throw DeezerRouteError.invalidID }
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "api.deezer.com"
        parts.path = "/\(kind.rawValue)/\(id)"
        guard let url = parts.url else { throw DeezerHTTPError.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        return request
    }
}

struct DeezerRoutedPage<Item: Sendable>: Sendable {
    let items: [Item]
    let total: Int?
    let nextOffset: Int?
}

// Offline integration contract using the existing injected HTTP exchange.
// No automatic fallback, retry, concurrency fan-out or live requests in tests.
struct DeezerCatalogueSearch: Sendable {
    private let exchange: DeezerTrackHTTPClient.Exchange

    init(exchange: @escaping DeezerTrackHTTPClient.Exchange) {
        self.exchange = exchange
    }

    private func fetch(_ kind: DeezerSearchKind, query: String, window: DeezerPageWindow) async throws -> Data {
        try Task.checkCancellation()
        let request = try DeezerPublicRoutes.search(kind, query: query, window: window)
        let payload = try await exchange(request)
        try Task.checkCancellation()
        try DeezerHTTPPolicy.validate(status: payload.status, mimeType: payload.mimeType)
        guard payload.body.count <= DeezerHTTPPolicy.maxBytes else { throw DeezerHTTPError.oversized }
        return payload.body
    }

    func tracks(query: String, window: DeezerPageWindow) async throws -> DeezerRoutedPage<DeezerSearchTrack> {
        let data = try await fetch(.track, query: query, window: window)
        let page = try DeezerTrackParser.parse(data)
        return DeezerRoutedPage(items: page.tracks, total: page.total,
                                nextOffset: try window.nextOffset(count: page.tracks.count, total: page.total))
    }

    private func entities<Item: DeezerCatalogEntity>(_ type: Item.Type, kind: DeezerSearchKind,
                         query: String, window: DeezerPageWindow) async throws -> DeezerRoutedPage<Item> {
        let data = try await fetch(kind, query: query, window: window)
        let page = try DeezerCatalogPageParser.parse(type, data: data)
        return DeezerRoutedPage(items: page.items, total: page.total,
                                nextOffset: try window.nextOffset(count: page.items.count, total: page.total))
    }

    func albums(query: String, window: DeezerPageWindow) async throws -> DeezerRoutedPage<DeezerAlbumSearchItem> {
        try await entities(DeezerAlbumSearchItem.self, kind: .album, query: query, window: window)
    }

    func artists(query: String, window: DeezerPageWindow) async throws -> DeezerRoutedPage<DeezerArtistSearchItem> {
        try await entities(DeezerArtistSearchItem.self, kind: .artist, query: query, window: window)
    }

    func playlists(query: String, window: DeezerPageWindow) async throws -> DeezerRoutedPage<DeezerPlaylistSearchItem> {
        try await entities(DeezerPlaylistSearchItem.self, kind: .playlist, query: query, window: window)
    }
}

// MARK: - DeezerCatalogueDetails
// D1.6: offline detail contracts; nested track rows may omit album/artist.
// No preview URLs, account access, or remote pagination links retained.
struct DeezerDetailContributor: Decodable, Sendable {
    let id: Int64
    let name: String
    let role: String?
    var valid: Bool { id > 0 && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

struct DeezerDetailTrackRow: Decodable, Sendable {
    let id: Int64
    let title: String
    let duration: Int?
    let artist: DeezerSearchArtist?
    let album: DeezerSearchAlbum?
    let trackPosition: Int?
    let diskNumber: Int?
    let isrc: String?
    let titleVersion: String?
    let readable: Bool?
    let explicitLyrics: Bool?
    let rank: Int?
    enum CodingKeys: String, CodingKey {
        case id, title, duration, artist, album, isrc, readable, rank
        case titleVersion = "title_version", explicitLyrics = "explicit_lyrics"
        case trackPosition = "track_position", diskNumber = "disk_number"
    }
    var valid: Bool {
        id > 0 && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        (duration.map { $0 >= 0 && $0 <= Int.max / 1000 } ?? true) &&
        (trackPosition.map { $0 > 0 } ?? true) && (diskNumber.map { $0 > 0 } ?? true) &&
        (artist.map { $0.id > 0 && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? true) &&
        (album.map { $0.id > 0 && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? true)
    }
}

struct DeezerDetailTrackList: Decodable, Sendable {
    let data: [DeezerDetailTrackRow]
    let total: Int?
    var valid: Bool { (total.map { $0 >= 0 } ?? true) && data.allSatisfy(\.valid) }
}

protocol DeezerDetailEntity: Decodable, Sendable {
    static var kind: DeezerSearchKind { get }
    var id: Int64 { get }
    var valid: Bool { get }
}

/// An alternative is a provider hint only, never a verified substitution.
struct DeezerAlternativeReference: Decodable, Sendable {
    let id: Int64
    let title: String?
    let isrc: String?
    let readable: Bool?
    var valid: Bool { id > 0 }
}

struct DeezerTrackDetail: DeezerDetailEntity {
    static let kind = DeezerSearchKind.track
    let id: Int64
    let title: String
    let titleVersion: String?
    let isrc: String?
    let duration: Int?
    let readable: Bool?
    let explicitLyrics: Bool?
    let artist: DeezerSearchArtist
    let album: DeezerSearchAlbum?
    let contributors: [DeezerDetailContributor]?
    let trackPosition: Int?
    let diskNumber: Int?
    let titleShort: String?
    let rank: Int?
    let releaseDate: String?
    let bpm: Double?
    let gain: Double?
    let availableCountries: [String]?
    let alternative: DeezerAlternativeReference?
    let explicitContentLyrics: Int?
    let explicitContentCover: Int?
    let md5Image: String?
    let unseen: Bool?
    enum CodingKeys: String, CodingKey {
        case id, title, isrc, duration, readable, artist, album, contributors
        case rank, bpm, gain, alternative, unseen
        case titleShort = "title_short", releaseDate = "release_date"
        case availableCountries = "available_countries"
        case explicitContentLyrics = "explicit_content_lyrics", explicitContentCover = "explicit_content_cover"
        case md5Image = "md5_image"
        case titleVersion = "title_version", explicitLyrics = "explicit_lyrics"
        case trackPosition = "track_position", diskNumber = "disk_number"
    }
    // Zero BPM is unknown; gain zero remains raw metadata (may be a valid
    // measurement or a provider sentinel). Never apply it to another carrier.
    var tempoBPM: Double? {
        guard let bpm, bpm.isFinite, bpm > 0, bpm <= 1000 else { return nil }
        return bpm
    }
    // nil = unknown, [] = provider reported no countries. Not a license or
    // a guarantee that an addon can resolve authorized full-length audio.
    func reportedAvailability(country: String) -> Bool? {
        let normalized = country.uppercased()
        guard normalized.utf8.count == 2,
              normalized.utf8.allSatisfy({ (65...90).contains($0) }),
              let availableCountries else { return nil }
        return availableCountries.contains(normalized)
    }
    var durationMS: Int? {
        guard let duration, duration >= 0, duration <= Int.max / 1000 else { return nil }
        return duration * 1000
    }
    var valid: Bool {
        id > 0 && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        artist.id > 0 && !artist.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        (album.map { $0.id > 0 && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? true) &&
        (duration == nil || durationMS != nil) &&
        (trackPosition.map { $0 > 0 } ?? true) && (diskNumber.map { $0 > 0 } ?? true) &&
        (contributors?.allSatisfy(\.valid) ?? true) &&
        (alternative?.valid ?? true) &&
        (bpm.map { $0.isFinite && $0 >= 0 } ?? true) &&
        (gain.map { $0.isFinite } ?? true) &&
        (rank.map { $0 >= 0 } ?? true) &&
        (availableCountries.map { countries in
            countries.count <= 300 && countries.allSatisfy {
                $0.utf8.count == 2 && $0.utf8.allSatisfy { (65...90).contains($0) }
            }
        } ?? true)
    }
}

struct DeezerCatalogueAlbumDetail: DeezerDetailEntity {
    static let kind = DeezerSearchKind.album
    struct Genre: Decodable, Sendable {
        let id: Int64
        let name: String
    }
    struct Genres: Decodable, Sendable { let data: [Genre] }
    let id: Int64
    let title: String
    let upc: String?
    let releaseDate: String?
    let label: String?
    let artist: DeezerSearchArtist?
    let contributors: [DeezerDetailContributor]?
    let genres: Genres?
    let tracks: DeezerDetailTrackList?
    let coverXL: String?
    let cover: String?
    let coverSmall: String?
    let coverMedium: String?
    let coverBig: String?
    let md5Image: String?
    let genreID: Int64?
    let trackCount: Int?
    let duration: Int?
    let fans: Int?
    let recordType: String?
    let available: Bool?
    let alternative: DeezerAlternativeReference?
    let explicitLyrics: Bool?
    let explicitContentLyrics: Int?
    let explicitContentCover: Int?
    enum CodingKeys: String, CodingKey {
        case id, title, upc, label, artist, contributors, genres, tracks
        case cover, duration, fans, available, alternative
        case releaseDate = "release_date", coverXL = "cover_xl"
        case coverSmall = "cover_small", coverMedium = "cover_medium", coverBig = "cover_big"
        case md5Image = "md5_image", genreID = "genre_id", trackCount = "nb_tracks", recordType = "record_type"
        case explicitLyrics = "explicit_lyrics"
        case explicitContentLyrics = "explicit_content_lyrics", explicitContentCover = "explicit_content_cover"
    }
    var valid: Bool {
        id > 0 && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        (artist.map { $0.id > 0 && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? true) &&
        (contributors?.allSatisfy(\.valid) ?? true) &&
        (genres?.data.allSatisfy { $0.id >= 0 && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? true) &&
        (tracks?.valid ?? true) &&
        (alternative?.valid ?? true) &&
        (genreID.map { $0 >= 0 } ?? true) &&
        (trackCount.map { $0 >= 0 } ?? true) &&
        (duration.map { $0 >= 0 && $0 <= Int.max / 1000 } ?? true) &&
        (fans.map { $0 >= 0 } ?? true)
    }
}

struct DeezerArtistDetail: DeezerDetailEntity {
    static let kind = DeezerSearchKind.artist
    let id: Int64
    let name: String
    let pictureXL: String?
    let albumCount: Int?
    let fanCount: Int?
    enum CodingKeys: String, CodingKey {
        case id, name
        case pictureXL = "picture_xl", albumCount = "nb_album", fanCount = "nb_fan"
    }
    var valid: Bool {
        id > 0 && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        (albumCount.map { $0 >= 0 } ?? true) && (fanCount.map { $0 >= 0 } ?? true)
    }
}

struct DeezerPlaylistDetail: DeezerDetailEntity {
    static let kind = DeezerSearchKind.playlist
    let id: Int64
    let title: String
    let isPublic: Bool?
    let trackCount: Int?
    let tracks: DeezerDetailTrackList?
    enum CodingKeys: String, CodingKey {
        case id, title, tracks
        case isPublic = "public", trackCount = "nb_tracks"
    }
    var valid: Bool {
        id > 0 && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        (trackCount.map { $0 >= 0 } ?? true) && (tracks?.valid ?? true)
    }
}

enum DeezerDetailError: Error, Equatable {
    case api(code: Int?)
    case malformed
    case invalidEntity
    case identityMismatch
    case oversized
}

enum DeezerDetailParser {
    private struct APIError: Decodable { let code: Int? }
    private struct Envelope: Decodable {
        let error: APIError
    }
    static func parse<T: DeezerDetailEntity>(_ type: T.Type, data: Data, expectedID: Int64) throws -> T {
        guard expectedID > 0 else { throw DeezerRouteError.invalidID }
        let entity = try decode(type, data: data)
        guard entity.id == expectedID else { throw DeezerDetailError.identityMismatch }
        return entity
    }

    fileprivate static func decode<T: DeezerDetailEntity>(_ type: T.Type, data: Data) throws -> T {
        guard data.count <= DeezerHTTPPolicy.maxBytes else { throw DeezerDetailError.oversized }
        let decoder = JSONDecoder()
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw DeezerDetailError.malformed
        }
        if root.keys.contains("error") {
            guard let envelope = try? decoder.decode(Envelope.self, from: data) else { throw DeezerDetailError.malformed }
            throw DeezerDetailError.api(code: envelope.error.code)
        }
        guard let entity = try? decoder.decode(type, from: data) else { throw DeezerDetailError.malformed }
        guard entity.valid else { throw DeezerDetailError.invalidEntity }
        return entity
    }
}

struct DeezerCatalogueDetails: Sendable {
    private let exchange: DeezerTrackHTTPClient.Exchange
    init(exchange: @escaping DeezerTrackHTTPClient.Exchange) { self.exchange = exchange }

    func detail<T: DeezerDetailEntity>(_ type: T.Type, id: Int64) async throws -> T {
        try Task.checkCancellation()
        let request = try DeezerPublicRoutes.detail(T.kind, id: id)
        let payload = try await exchange(request)
        try Task.checkCancellation()
        try DeezerHTTPPolicy.validate(status: payload.status, mimeType: payload.mimeType)
        return try DeezerDetailParser.parse(type, data: payload.body, expectedID: id)
    }

    func exact(_ code: DeezerExactCode) async throws -> DeezerUnifiedResult {
        try Task.checkCancellation()
        let request = try code.request()
        let payload = try await exchange(request)
        try Task.checkCancellation()
        try DeezerHTTPPolicy.validate(status: payload.status, mimeType: payload.mimeType)
        switch code {
        case .isrc:
            let track = try DeezerDetailParser.decode(DeezerTrackDetail.self, data: payload.body)
            guard code.matches(track.isrc) else { throw DeezerDetailError.identityMismatch }
            return .track(track)
        case .upc:
            let album = try DeezerDetailParser.decode(DeezerCatalogueAlbumDetail.self, data: payload.body)
            guard code.matches(album.upc) else { throw DeezerDetailError.identityMismatch }
            return .album(album)
        }
    }
}

// MARK: - DeezerUnifiedCatalogue
enum DeezerUnifiedResult: Sendable {
    case tracks(DeezerRoutedPage<DeezerSearchTrack>)
    case albums(DeezerRoutedPage<DeezerAlbumSearchItem>)
    case artists(DeezerRoutedPage<DeezerArtistSearchItem>)
    case playlists(DeezerRoutedPage<DeezerPlaylistSearchItem>)
    case track(DeezerTrackDetail)
    case album(DeezerCatalogueAlbumDetail)
    case artist(DeezerArtistDetail)
    case playlist(DeezerPlaylistDetail)
    case genres(DeezerRoutedPage<DeezerGenreItem>)
    case genre(DeezerGenreItem)
    case editorials(DeezerRoutedPage<DeezerEditorialItem>)
    case editorialChart(DeezerEditorialChart)
    case relationTracks(DeezerRelationTrackPage)
    case stations(DeezerRoutedPage<DeezerStationItem>)
    case station(DeezerStationItem)
    case radioTracks(DeezerRadioPage)
    case podcasts(DeezerRoutedPage<DeezerPodcastItem>)
    case podcast(DeezerPodcastItem)
    case podcastEpisodes(DeezerPodcastEpisodePage)
    case episode(DeezerEpisodeItem)

    var isEmpty: Bool {
        switch self {
        case .tracks(let p): return p.items.isEmpty
        case .albums(let p): return p.items.isEmpty
        case .artists(let p): return p.items.isEmpty
        case .playlists(let p): return p.items.isEmpty
        case .genres(let p): return p.items.isEmpty
        case .editorials(let p): return p.items.isEmpty
        case .editorialChart(let chart): return chart.isEmpty
        case .relationTracks(let p): return p.items.isEmpty
        case .stations(let p): return p.items.isEmpty
        case .radioTracks(let p): return p.items.isEmpty
        case .podcasts(let p): return p.items.isEmpty
        case .podcastEpisodes(let p): return p.page.items.isEmpty
        default: return false
        }
    }
}

struct DeezerUnifiedCache {
    private struct Entry {
        let result: DeezerUnifiedResult
        let expires: ContinuousClock.Instant
    }
    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    let capacity: Int
    let ttl: Duration
    let emptyTTL: Duration

    init(capacity: Int = 32, ttl: Duration = .seconds(120), emptyTTL: Duration = .seconds(15)) {
        self.capacity = max(0, min(capacity, 64))
        self.ttl = max(.zero, min(ttl, .seconds(600)))
        self.emptyTTL = max(.zero, min(emptyTTL, self.ttl))
    }

    mutating func get(_ key: String, now: ContinuousClock.Instant) -> DeezerUnifiedResult? {
        guard let entry = entries[key] else { return nil }
        guard entry.expires > now else { remove(key); return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return entry.result
    }

    mutating func insert(_ result: DeezerUnifiedResult, key: String, now: ContinuousClock.Instant) {
        remove(key)
        let lifetime = result.isEmpty ? emptyTTL : ttl
        guard capacity > 0, lifetime > .zero else { return }
        for expired in order.filter({ entries[$0].map { $0.expires <= now } ?? true }) {
            remove(expired)
        }
        while entries.count >= capacity, let oldest = order.first { remove(oldest) }
        entries[key] = Entry(result: result, expires: now.advanced(by: lifetime))
        order.append(key)
    }

    private mutating func remove(_ key: String) {
        entries.removeValue(forKey: key)
        order.removeAll { $0 == key }
    }
}

/// Optional exact-request sharing. One instance belongs to one catalogue/transport.
/// The catalogue remains the only owner of native cache and admission.
protocol DeezerExactRequestSharing: Sendable {
    func share(key: String, load: @escaping @Sendable () async throws -> DeezerUnifiedResult) async throws -> DeezerUnifiedResult
}

// D1.7 offline integration: one admission and cache owner for all eight routes.
// Cache keys are generated locally from fixed routes and encoded parameters.
// No detached work, implicit retry, fallback, disk cache or default live exchange.
actor DeezerUnifiedCatalogue {
    private let searches: DeezerCatalogueSearch
    private let details: DeezerCatalogueDetails
    private let discovery: DeezerCatalogueDiscovery
    private var cache: DeezerUnifiedCache
    private var inFlight: Set<String> = []
    private let maxConcurrent: Int
    private let exactRequestSharing: (any DeezerExactRequestSharing)?
    private let clock = ContinuousClock()

    init(exchange: @escaping DeezerTrackHTTPClient.Exchange,
         capacity: Int = 32, ttl: Duration = .seconds(120),
         emptyTTL: Duration = .seconds(15), maxConcurrent: Int = 2,
         exactRequestSharing: (any DeezerExactRequestSharing)? = nil) {
        self.exactRequestSharing = exactRequestSharing
        self.searches = DeezerCatalogueSearch(exchange: exchange)
        self.details = DeezerCatalogueDetails(exchange: exchange)
        self.discovery = DeezerCatalogueDiscovery(exchange: exchange)
        self.cache = DeezerUnifiedCache(capacity: capacity, ttl: ttl, emptyTTL: emptyTTL)
        self.maxConcurrent = max(1, min(maxConcurrent, 4))
    }

    private func resolve(_ request: URLRequest,
                         load: @Sendable () async throws -> DeezerUnifiedResult) async throws -> DeezerUnifiedResult {
        try Task.checkCancellation()
        guard let key = request.url?.absoluteString else { throw DeezerHTTPError.invalidResponse }
        if let hit = cache.get(key, now: clock.now) { return hit }
        guard !inFlight.contains(key) else { throw DeezerSearchCacheError.duplicateInFlight }
        guard inFlight.count < maxConcurrent else { throw DeezerSearchCacheError.busy }
        inFlight.insert(key)
        defer { inFlight.remove(key) }
        let result = try await load()
        try Task.checkCancellation()
        cache.insert(result, key: key, now: clock.now)
        return result
    }

    /// Keep one existing cache and admission limit for all routes. Check warm
    /// cache before coalescing so unrelated saturated work cannot block a hit.
    private func resolveExact(_ request: URLRequest,
                              load: @escaping @Sendable () async throws -> DeezerUnifiedResult) async throws -> DeezerUnifiedResult {
        guard let sharing = exactRequestSharing else { return try await resolve(request, load: load) }
        try Task.checkCancellation()
        guard let key = request.url?.absoluteString else { throw DeezerHTTPError.invalidResponse }
        if let hit = cache.get(key, now: clock.now) { return hit }
        return try await sharing.share(key: key) {
            // Re-enter existing admission/cache owner; cache is checked again
            // if another caller completed between the first check and admission.
            try await self.resolve(request, load: load)
        }
    }

    func search(_ kind: DeezerSearchKind, query: String, window: DeezerPageWindow) async throws -> DeezerUnifiedResult {
        let request = try DeezerPublicRoutes.search(kind, query: query, window: window)
        let client = searches
        return try await resolve(request) {
            switch kind {
            case .track: return .tracks(try await client.tracks(query: query, window: window))
            case .album: return .albums(try await client.albums(query: query, window: window))
            case .artist: return .artists(try await client.artists(query: query, window: window))
            case .playlist: return .playlists(try await client.playlists(query: query, window: window))
            }
        }
    }

    func discover(_ route: DeezerDiscoveryRoute, window: DeezerPageWindow) async throws -> DeezerUnifiedResult {
        let request = try route.request(window: window)
        let client = discovery
        return try await resolve(request) {
            try await client.load(route, window: window)
        }
    }

    func resolveRadioArtist(name: String, window: DeezerPageWindow) async throws -> Int64? {
        // Name-only resolution is deliberately incomplete: no second page or
        // alternate query is fetched implicitly. Use a selected catalogue ID
        // for ambiguous results. A truncated page cannot prove uniqueness.
        guard window.offset == 0 else { throw DeezerRouteError.invalidOffset }
        guard case .artists(let page) = try await search(.artist, query: name, window: window) else {
            throw DeezerHTTPError.invalidResponse
        }
        guard let total = page.total, total == page.items.count, page.nextOffset == nil else { return nil }
        return DeezerRadioArtistResolution.uniqueID(name: name, candidates: page.items)
    }

    func advancedSearch(_ query: DeezerAdvancedQuery, window: DeezerPageWindow) async throws -> DeezerUnifiedResult {
        try await search(.track, query: query.encodedQuery(), window: window)
    }

    func exact(_ code: DeezerExactCode) async throws -> DeezerUnifiedResult {
        let request = try code.request()
        let client = details
        return try await resolveExact(request) {
            try await client.exact(code)
        }
    }

    func detail(_ kind: DeezerSearchKind, id: Int64) async throws -> DeezerUnifiedResult {
        let request = try DeezerPublicRoutes.detail(kind, id: id)
        let client = details
        return try await resolveExact(request) {
            switch kind {
            case .track: return .track(try await client.detail(DeezerTrackDetail.self, id: id))
            case .album: return .album(try await client.detail(DeezerCatalogueAlbumDetail.self, id: id))
            case .artist: return .artist(try await client.detail(DeezerArtistDetail.self, id: id))
            case .playlist: return .playlist(try await client.detail(DeezerPlaylistDetail.self, id: id))
            }
        }
    }
}
