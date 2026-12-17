import Foundation

extension CatalogReleaseIdentityPolicy.NativeRelease {
    /// Exact native album detail only. No track-detail fan-out to fill codes.
    init?(album: DeezerCatalogueAlbumDetail, expectedID: Int64) {
        guard album.id == expectedID, album.valid, let artist = album.artist,
              let count = album.trackCount, count > 0, let list = album.tracks,
              list.data.count == count, list.total.map({ $0 == count }) ?? true,
              Set(list.data.map(\.id)).count == count,
              list.data.allSatisfy({ $0.album?.id == nil || $0.album?.id == expectedID })
        else { return nil }
        id = album.id
        artistID = artist.id
        upc = album.upc
        trackCount = count
        trackIDs = list.data.map(\.id)
        // Explicit disc/track positions are required for the stronger UPC path.
        var disc = 1, position = 1
        var codes: [String] = []
        for row in list.data {
            if row.diskNumber == disc + 1 && row.trackPosition == 1 {
                disc += 1
                position = 1
            }
            guard row.diskNumber == disc, row.trackPosition == position,
                  let raw = row.isrc, let code = DeezerExactCode.normalizedISRC(raw)
            else { orderedISRCs = nil; return }
            codes.append(code)
            position += 1
        }
        orderedISRCs = codes
    }
}

extension MusicBrainzClient {
    /// M2 isolated evidence assembly. Uses the existing session and gate.
    /// At most 3 candidates, 8 calls; no pagination, retries or cache writes.
    /// Candidate search is discovery only. Missing or incomplete evidence abstains.
    func releaseIdentity(native: CatalogReleaseIdentityPolicy.NativeRelease,
                         artist: CatalogReleaseIdentityPolicy.ArtistEvidence) async throws
        -> CatalogReleaseIdentityPolicy.Decision {
        typealias P = CatalogReleaseIdentityPolicy
        try Task.checkCancellation()
        guard native.id > 0, native.artistID > 0, native.artistID == artist.nativeArtistID,
              case .verified = artist.decision, native.trackCount > 0,
              native.trackIDs.count == native.trackCount,
              native.trackIDs.allSatisfy({ $0 > 0 }),
              Set(native.trackIDs).count == native.trackCount else { return .unknown }
        let url = URL(string: "https://www.deezer.com/album/\(native.id)")!
        let direct = try await identityURL(url, target: "release")
        guard direct.count <= 3 else { return .unknown }
        let barcode = native.upc.flatMap(DeezerExactCode.normalizedUPC)
        // No active relation and no recording inventory: a UPC search cannot
        // prove the group. Do not spend calls obtaining unpromotable metadata.
        if direct.isEmpty {
            guard barcode != nil, let codes = native.orderedISRCs,
                  codes.count == native.trackCount,
                  codes.allSatisfy({ DeezerExactCode.normalizedISRC($0) != nil })
            else { return .unknown }
        }
        var searched = Set<UUID>()
        if let barcode {
            let query = barcode.hasPrefix("0")
                ? "(barcode:\(barcode) OR barcode:\(barcode.dropFirst()))"
                : "barcode:\(barcode)"
            guard let data = try await identityRequest("release", items: [
                .init(name: "query", value: query), .init(name: "limit", value: "3"),
                .init(name: "offset", value: "0")
            ]) else { return .unknown }
            let search = try JSONDecoder().decode(M2Search.self, from: data)
            guard search.offset == 0, (0...3).contains(search.count),
                  search.releases.count == search.count else { return .unknown }
            searched = Set(search.releases.map(\.id))
            guard searched.count == search.count else { return .unknown }
        }
        let candidates = direct.union(searched)
        guard !candidates.isEmpty, candidates.count <= 3 else { return .unknown }
        var groups: [UUID: [UUID]] = [:]
        var evidence: [P.ReleaseEvidence] = []
        for id in candidates.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard let data = try await identityRequest("release/\(id.uuidString.lowercased())",
                items: [.init(name: "inc", value: "release-groups+artist-credits+recordings+isrcs")])
            else { return .unknown }
            let release = try JSONDecoder().decode(M2Release.self, from: data)
            guard release.id == id else { throw MusicBrainzError.invalidResponse }
            if searched.contains(id) {
                guard let barcode, let actual = release.barcode,
                      DeezerExactCode.normalizedUPC(actual) == barcode else { return .unknown }
            }
            let groupID = release.group.id
            guard let releaseArtists = M2Credit.ids(release.credits) else { return .unknown }
            if groups[groupID] == nil {
                guard let data = try await identityRequest("release-group/\(groupID.uuidString.lowercased())",
                    items: [.init(name: "inc", value: "artist-credits")]) else { return .unknown }
                let group = try JSONDecoder().decode(M2Group.self, from: data)
                guard group.id == groupID else { throw MusicBrainzError.invalidResponse }
                guard let ids = M2Credit.ids(group.credits) else { return .unknown }
                groups[groupID] = ids
            }
            let codes = release.orderedCodes
            evidence.append(.init(releaseID: id, groupID: groupID,
                groupArtistIDs: groups[groupID]!, releaseArtistIDs: releaseArtists,
                deezerURLs: direct.contains(id) ? [url] : [], barcode: release.barcode,
                trackCount: codes?.count, orderedISRCs: codes))
        }
        return P.identify(native: native, artist: artist, candidates: evidence, complete: true)
    }
}

private struct M2Entity: Decodable { let id: UUID }
private struct M2Credit: Decodable {
    let artist: M2Entity
    static func ids(_ credits: [Self]) -> [UUID]? {
        let ids = credits.map { $0.artist.id }
        return ids.isEmpty ? nil : ids
    }
}
private struct M2Search: Decodable {
    let count: Int
    let offset: Int
    let releases: [M2Entity]
}
private struct M2Group: Decodable {
    let id: UUID
    let credits: [M2Credit]
    enum CodingKeys: String, CodingKey { case id; case credits = "artist-credit" }
}
private struct M2Release: Decodable {
    let id: UUID
    let group: M2Entity
    let credits: [M2Credit]
    let barcode: String?
    let media: [Medium]?
    enum CodingKeys: String, CodingKey {
        case id, barcode, media
        case group = "release-group", credits = "artist-credit"
    }
    struct Medium: Decodable {
        let position: Int
        let trackCount: Int
        let tracks: [Track]?
        enum CodingKeys: String, CodingKey { case position, tracks; case trackCount = "track-count" }
        struct Track: Decodable {
            let position: Int
            let recording: Recording
            struct Recording: Decodable { let isrcs: [String]? }
        }
    }
    var orderedCodes: [String]? {
        guard let media, !media.isEmpty else { return nil }
        var result: [String] = []
        for (index, medium) in media.enumerated() {
            guard medium.position == index + 1, medium.trackCount > 0,
                  let tracks = medium.tracks, tracks.count == medium.trackCount else { return nil }
            for (index, track) in tracks.enumerated() {
                guard track.position == index + 1, let raw = track.recording.isrcs,
                      raw.count == 1, let code = DeezerExactCode.normalizedISRC(raw[0]) else { return nil }
                result.append(code)
            }
        }
        return result
    }
}
