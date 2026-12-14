import Foundation

// D1.4: provisional public search response shapes, offline only.
// No pagination links, audio URLs, account data or production identity mapping.
protocol DeezerCatalogEntity: Decodable, Sendable {
    var id: Int64 { get }
    var displayName: String { get }
    static var kind: String { get }
    var validMetadata: Bool { get }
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
