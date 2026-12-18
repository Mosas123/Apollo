import Foundation

/// Raw scoped discovery only. A relation is a candidate, not a verified alias.
struct MusicBrainzArtistReleaseHint: Hashable, Sendable {
    let albumID: Int64
    let groupID: UUID
}

extension MusicBrainzClient {
    /// One bounded browse page, never name search or pagination. Missing
    /// relations do not prove absence from the artist's discography.
    func artistReleaseHints(artistID: UUID) async throws -> [MusicBrainzArtistReleaseHint] {
        guard let data = try await identityRequest("release", items: [
            .init(name: "artist", value: artistID.uuidString.lowercased()),
            .init(name: "inc", value: "artist-credits+release-groups+url-rels"),
            .init(name: "limit", value: "25"), .init(name: "offset", value: "0")
        ]) else { return [] }
        return try MusicBrainzArtistReleaseBrowse.decode(data, artistID: artistID)
    }
}

enum MusicBrainzArtistReleaseBrowse {
    private struct Response: Decodable {
        let count: Int
        let offset: Int
        let releases: [Release]
        enum CodingKeys: String, CodingKey {
            case count = "release-count", offset = "release-offset", releases
        }
    }
    private struct Entity: Decodable { let id: UUID }
    private struct Credit: Decodable { let artist: Entity }
    private struct Relation: Decodable {
        struct Resource: Decodable { let resource: String }
        let type: String
        let targetType: String
        let ended: Bool?
        let url: Resource?
        enum CodingKeys: String, CodingKey {
            case type, ended, url
            case targetType = "target-type"
        }
    }
    private struct Release: Decodable {
        let id: UUID
        let group: Entity
        let credits: [Credit]
        let relations: [Relation]?
        enum CodingKeys: String, CodingKey {
            case id, relations
            case group = "release-group", credits = "artist-credit"
        }
    }
    static func decode(_ data: Data, artistID: UUID) throws -> [MusicBrainzArtistReleaseHint] {
        guard data.count <= 2_000_000 else { throw MusicBrainzError.invalidResponse }
        let page = try JSONDecoder().decode(Response.self, from: data)
        guard page.offset == 0, page.count >= page.releases.count,
              page.releases.count <= 25, Set(page.releases.map(\.id)).count == page.releases.count else {
            throw MusicBrainzError.invalidResponse
        }
        var groups: [Int64: Set<UUID>] = [:]
        var order: [Int64] = []
        for release in page.releases where release.credits.contains(where: { $0.artist.id == artistID }) {
            for relation in release.relations ?? [] where relation.targetType == "url" && relation.ended != true &&
                ["free streaming", "streaming"].contains(relation.type) {
                guard let resource = relation.url?.resource, let id = albumID(resource) else { continue }
                if groups[id] == nil { order.append(id) }
                groups[id, default: []].insert(release.group.id)
            }
        }
        return order.compactMap { id in
            guard let matches = groups[id], matches.count == 1, let group = matches.first else { return nil }
            return .init(albumID: id, groupID: group)
        }
    }
    private static func albumID(_ raw: String) -> Int64? {
        guard let url = URLComponents(string: raw), url.scheme == "https",
              ["www.deezer.com", "deezer.com"].contains(url.host ?? ""),
              url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil else { return nil }
        let path = url.percentEncodedPath
        let prefix = "/album/"
        guard path.hasPrefix(prefix) else { return nil }
        let digits = String(path.dropFirst(prefix.count))
        guard let id = Int64(digits), id > 0, String(id) == digits else { return nil }
        return id
    }
}
