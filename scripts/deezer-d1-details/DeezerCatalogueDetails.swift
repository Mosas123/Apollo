import Foundation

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
    enum CodingKeys: String, CodingKey {
        case id, title, duration, artist, album, isrc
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
    enum CodingKeys: String, CodingKey {
        case id, title, isrc, duration, readable, artist, album, contributors
        case titleVersion = "title_version", explicitLyrics = "explicit_lyrics"
        case trackPosition = "track_position", diskNumber = "disk_number"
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
        (contributors?.allSatisfy(\.valid) ?? true)
    }
}

struct DeezerAlbumDetail: DeezerDetailEntity {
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
    enum CodingKeys: String, CodingKey {
        case id, title, upc, label, artist, contributors, genres, tracks
        case releaseDate = "release_date", coverXL = "cover_xl"
    }
    var valid: Bool {
        id > 0 && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        (artist.map { $0.id > 0 && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? true) &&
        (contributors?.allSatisfy(\.valid) ?? true) &&
        (genres?.data.allSatisfy { $0.id >= 0 && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? true) &&
        (tracks?.valid ?? true)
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
        guard data.count <= DeezerHTTPPolicy.maxBytes else { throw DeezerDetailError.oversized }
        guard expectedID > 0 else { throw DeezerRouteError.invalidID }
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
        guard entity.id == expectedID else { throw DeezerDetailError.identityMismatch }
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
}
