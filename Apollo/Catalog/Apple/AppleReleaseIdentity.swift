import Foundation

/// Storefront and exact requested digits are part of the provider request scope.
/// A canonical barcode alone does not guarantee iTunes returns the same rows for both digit forms.
struct AppleReleaseEvidenceKey: Hashable, Sendable {
    let canonicalUPC: String
    let requestedUPC: String
    let country: String
}

typealias AppleReleaseEvidenceRequests = CatalogEvidenceRequests<AppleReleaseEvidenceKey, AppleReleaseEvidence>

/// Corroboration only, not artist/release-group/recording identity. No audio,
/// artwork, alias persistence or replacement of the native Deezer inventory.
struct AppleReleaseEvidence: Encodable, Sendable {
    struct Track: Encodable, Sendable {
        let id: Int
        let artistID: Int
        let title: String
        let durationMS: Int
        let explicitness: String?
        let disc: Int
        let position: Int
    }
    let country: String
    let queriedUPC: String
    let collectionID: Int
    let artistID: Int
    let artist: String
    let title: String
    let tracks: [Track]

    /// Descriptive evidence only, even if all rows agree. Positions, title
    /// variants, duration and explicitness must agree rather than just title.
    func corroborates(_ album: DeezerCatalogueAlbumDetail, expectedID: Int64) -> Bool {
        guard let native = CatalogReleaseIdentityPolicy.NativeRelease(album: album, expectedID: expectedID),
              let upc = native.upc.flatMap(DeezerExactCode.normalizedUPC), upc == queriedUPC,
              let name = album.artist?.name, Self.normalized(name) == Self.normalized(artist),
              Self.normalized(album.title) == Self.normalized(title),
              native.trackCount == tracks.count, let rows = album.tracks?.data
        else { return false }
        for (row, track) in zip(rows, tracks) {
            guard let duration = row.duration, duration > 0,
                  let explicit = row.explicitLyrics,
                  let actual = Self.explicit(track.explicitness),
                  actual == explicit,
                  Self.normalized(row.title) == Self.normalized(track.title),
                  abs(duration * 1000 - track.durationMS) <= 2000,
                  row.diskNumber.map({ $0 == track.disc }) ?? true,
                  row.trackPosition.map({ $0 == track.position }) ?? true else { return false }
            if let version = row.titleVersion, !Self.normalized(version).isEmpty,
               !Self.normalized(track.title).contains(Self.normalized(version)) { return false }
        }
        return true
    }

    private static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }
    private static func explicit(_ text: String?) -> Bool? {
        switch text {
        case "explicit": return true
        case "notExplicit": return false
        default: return nil // Never equate an unknown or censored edition.
        }
    }
}

extension AppleCatalogClient {
    /// Exact UPC lookup including songs, one request, no name search or retries.
    /// The query UPC is provenance, not an independently returned barcode.
    func releaseEvidence(upc raw: String, country: String = "US",
                         requests: AppleReleaseEvidenceRequests? = nil) async throws -> AppleReleaseEvidence? {
        try Task.checkCancellation()
        guard let normalized = DeezerExactCode.normalizedUPC(raw) else { return nil }
        let store = country.uppercased()
        guard store.utf8.count == 2, store.utf8.allSatisfy({ (65...90).contains($0) }) else { return nil }
        let key = AppleReleaseEvidenceKey(canonicalUPC: normalized,
            requestedUPC: raw.trimmingCharacters(in: .whitespacesAndNewlines), country: store)
        if let requests {
            return try await requests.value(for: key) { try await self.loadReleaseEvidence(key) }
        }
        return try await loadReleaseEvidence(key)
    }

    private func loadReleaseEvidence(_ key: AppleReleaseEvidenceKey) async throws -> AppleReleaseEvidence? {
        var parts = URLComponents(string: "https://itunes.apple.com/lookup")
        parts?.queryItems = [
            .init(name: "upc", value: key.requestedUPC),
            .init(name: "entity", value: "song"),
            .init(name: "country", value: key.country),
            .init(name: "limit", value: "100")
        ]
        guard let url = parts?.url else { throw AppleCatalogError.invalidResponse }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw AppleCatalogError.invalidResponse }
        guard http.statusCode == 200 else { throw AppleCatalogError.http(http.statusCode) }
        let payload = try JSONDecoder().decode(AppleReleasePayload.self, from: data)
        guard payload.resultCount == payload.results.count else { throw AppleCatalogError.invalidResponse }
        let albums = payload.results.filter { $0.wrapperType == "collection" && $0.collectionType == "Album" }
        guard albums.count == 1, let album = albums.first,
              let cid = album.collectionId, cid > 0, let aid = album.artistId, aid > 0,
              let name = album.artistName, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let title = album.collectionName, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let count = album.trackCount, (1...100).contains(count),
              payload.results.count == count + 1 else { return nil }
        var tracks: [AppleReleaseEvidence.Track] = []
        for row in payload.results where row.wrapperType == "track" {
            guard row.kind == "song", row.collectionId == cid,
                  let id = row.trackId, id > 0, let artistID = row.artistId, artistID > 0,
                  let title = row.trackName, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let duration = row.trackTimeMillis, duration > 0,
                  let disc = row.discNumber, disc > 0,
                  let position = row.trackNumber, position > 0 else { return nil }
            tracks.append(.init(id: id, artistID: artistID, title: title, durationMS: duration,
                                explicitness: row.trackExplicitness, disc: disc, position: position))
        }
        guard tracks.count == count, Set(tracks.map(\.id)).count == count else { return nil }
        tracks.sort { ($0.disc, $0.position) < ($1.disc, $1.position) }
        var disc = 1, position = 1
        for track in tracks {
            if track.disc == disc + 1 && track.position == 1 { disc += 1; position = 1 }
            guard track.disc == disc, track.position == position else { return nil }
            position += 1
        }
        return .init(country: key.country, queriedUPC: key.canonicalUPC, collectionID: cid,
                     artistID: aid, artist: name, title: title, tracks: tracks)
    }
}

private struct AppleReleasePayload: Decodable {
    let resultCount: Int
    let results: [Row]
    struct Row: Decodable {
        let wrapperType: String?
        let collectionType: String?
        let kind: String?
        let collectionId: Int?
        let artistId: Int?
        let trackId: Int?
        let artistName: String?
        let collectionName: String?
        let trackName: String?
        let trackCount: Int?
        let trackTimeMillis: Int?
        let trackExplicitness: String?
        let discNumber: Int?
        let trackNumber: Int?
    }
}
