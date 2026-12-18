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

/// One scoped owner for all three exact M2 request kinds; values are raw
/// provider evidence, never a decision about a specific native album.
struct MusicBrainzReleaseEvidenceRequests: Sendable {
    fileprivate let lookups = CatalogEvidenceRequests<M2LookupKey, M2LookupEvidence>(
        retain: { $0.isCompleteForReuse }
    )
}

fileprivate enum M2LookupKey: Hashable, Sendable {
    case barcode(String), release(UUID), group(UUID)
}

fileprivate enum M2LookupEvidence: Sendable {
    case barcode(Set<UUID>)
    case release(M2Release)
    case group([UUID])

    var isCompleteForReuse: Bool {
        switch self {
        case .barcode(let ids): return !ids.isEmpty
        case .release(let row):
            return M2Credit.ids(row.credits) != nil && row.orderedCodes != nil &&
                row.barcode.flatMap(DeezerExactCode.normalizedUPC) != nil
        case .group(let ids): return !ids.isEmpty
        }
    }
}

extension MusicBrainzClient {
    /// M2 isolated evidence assembly. Uses the existing session and gate.
    /// At most 3 candidates, 8 cold calls; no pagination or retries.
    /// Optional scoped reuse retains only complete provider evidence.
    /// Candidate search is discovery only. Missing or incomplete evidence abstains.
    func releaseIdentity(native: CatalogReleaseIdentityPolicy.NativeRelease,
                         artist: CatalogReleaseIdentityPolicy.ArtistEvidence,
                         requests: MusicBrainzReleaseEvidenceRequests? = nil) async throws
        -> CatalogReleaseIdentityPolicy.Decision {
        try await releaseAssessment(native: native, artist: artist, requests: requests).decision
    }

    func releaseAssessment(native: CatalogReleaseIdentityPolicy.NativeRelease,
                           artist: CatalogReleaseIdentityPolicy.ArtistEvidence,
                           requests: MusicBrainzReleaseEvidenceRequests? = nil) async throws
        -> CatalogReleaseIdentityPolicy.Assessment {
        typealias P = CatalogReleaseIdentityPolicy
        try Task.checkCancellation()
        guard native.id > 0, native.artistID > 0, native.artistID == artist.nativeArtistID,
              case .verified = artist.decision, native.trackCount > 0,
              native.trackIDs.count == native.trackCount,
              native.trackIDs.allSatisfy({ $0 > 0 }),
              Set(native.trackIDs).count == native.trackCount else { return .init(.unknown) }
        let url = URL(string: "https://www.deezer.com/album/\(native.id)")!
        let direct = try await identityURL(url, target: "release")
        guard direct.count <= 3 else { return .init(.unknown) }
        let barcode = native.upc.flatMap(DeezerExactCode.normalizedUPC)
        // No active relation and no recording inventory: a UPC search cannot
        // prove the group. Do not spend calls obtaining unpromotable metadata.
        if direct.isEmpty {
            guard barcode != nil, let codes = native.orderedISRCs,
                  codes.count == native.trackCount,
                  codes.allSatisfy({ DeezerExactCode.normalizedISRC($0) != nil })
            else { return .init(.unknown) }
        }
        var searched = Set<UUID>()
        if let barcode {
            guard case .barcode(let ids)? = try await m2Evidence(.barcode(barcode), requests: requests)
            else { return .init(.unknown) }
            searched = ids
        }
        let candidates = direct.union(searched)
        guard !candidates.isEmpty, candidates.count <= 3 else { return .init(.unknown) }
        var groups: [UUID: [UUID]] = [:]
        var evidence: [P.ReleaseEvidence] = []
        for id in candidates.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard case .release(let release)? = try await m2Evidence(.release(id), requests: requests)
            else { return .init(.unknown) }
            if searched.contains(id) {
                guard let barcode, let actual = release.barcode,
                      DeezerExactCode.normalizedUPC(actual) == barcode else { return .init(.unknown) }
            }
            let groupID = release.group.id
            guard let releaseArtists = M2Credit.ids(release.credits) else { return .init(.unknown) }
            if groups[groupID] == nil {
                guard case .group(let ids)? = try await m2Evidence(.group(groupID), requests: requests)
                else { return .init(.unknown) }
                groups[groupID] = ids
            }
            let codes = release.orderedCodes
            evidence.append(.init(releaseID: id, groupID: groupID,
                groupArtistIDs: groups[groupID]!, releaseArtistIDs: releaseArtists,
                deezerURLs: direct.contains(id) ? [url] : [], barcode: release.barcode,
                trackCount: codes?.count, orderedISRCs: codes))
        }
        try Task.checkCancellation()
        return .init(P.identify(native: native, artist: artist, candidates: evidence, complete: true), candidates: evidence)
    }
    private func m2Evidence(_ key: M2LookupKey,
                            requests: MusicBrainzReleaseEvidenceRequests?) async throws -> M2LookupEvidence? {
        if let requests {
            return try await requests.lookups.value(for: key) { try await self.loadM2Evidence(key) }
        }
        return try await loadM2Evidence(key)
    }

    private func loadM2Evidence(_ key: M2LookupKey) async throws -> M2LookupEvidence? {
        switch key {
        case .barcode(let barcode):
            let query = barcode.hasPrefix("0")
                ? "(barcode:\(barcode) OR barcode:\(barcode.dropFirst()))"
                : "barcode:\(barcode)"
            guard let data = try await identityRequest("release", items: [
                .init(name: "query", value: query), .init(name: "limit", value: "3"),
                .init(name: "offset", value: "0")
            ]) else { return nil }
            let row = try JSONDecoder().decode(M2Search.self, from: data)
            guard row.offset == 0, (0...3).contains(row.count), row.releases.count == row.count
            else { return nil }
            let ids = Set(row.releases.map(\.id))
            guard ids.count == row.count else { return nil }
            return .barcode(ids)
        case .release(let id):
            guard let data = try await identityRequest("release/\(id.uuidString.lowercased())",
                items: [.init(name: "inc", value: "release-groups+artist-credits+recordings+isrcs")])
            else { return nil }
            let row = try JSONDecoder().decode(M2Release.self, from: data)
            guard row.id == id else { throw MusicBrainzError.invalidResponse }
            return .release(row)
        case .group(let id):
            guard let data = try await identityRequest("release-group/\(id.uuidString.lowercased())",
                items: [.init(name: "inc", value: "artist-credits")]) else { return nil }
            let row = try JSONDecoder().decode(M2Group.self, from: data)
            guard row.id == id else { throw MusicBrainzError.invalidResponse }
            guard let ids = M2Credit.ids(row.credits) else { return nil }
            return .group(ids)
        }
    }
}

fileprivate struct M2Entity: Decodable, Sendable { let id: UUID }
fileprivate struct M2Credit: Decodable, Sendable {
    let artist: M2Entity
    static func ids(_ credits: [Self]) -> [UUID]? {
        let ids = credits.map { $0.artist.id }
        return ids.isEmpty ? nil : ids
    }
}
fileprivate struct M2Search: Decodable, Sendable {
    let count: Int
    let offset: Int
    let releases: [M2Entity]
}
fileprivate struct M2Group: Decodable, Sendable {
    let id: UUID
    let credits: [M2Credit]
    enum CodingKeys: String, CodingKey { case id; case credits = "artist-credit" }
}
fileprivate struct M2Release: Decodable, Sendable {
    let id: UUID
    let group: M2Entity
    let credits: [M2Credit]
    let barcode: String?
    let media: [Medium]?
    enum CodingKeys: String, CodingKey {
        case id, barcode, media
        case group = "release-group", credits = "artist-credit"
    }
    struct Medium: Decodable, Sendable {
        let position: Int
        let trackCount: Int
        let tracks: [Track]?
        enum CodingKeys: String, CodingKey { case position, tracks; case trackCount = "track-count" }
        struct Track: Decodable, Sendable {
            let position: Int
            let recording: Recording
            struct Recording: Decodable, Sendable { let isrcs: [String]? }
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
