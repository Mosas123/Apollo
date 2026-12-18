import Foundation

struct DeezerArtistReleaseAddition: Sendable {
    let album: CatalogAlbum
    let isSingle: Bool
}

/// Explicit artist-profile-only enrichment. No name search, no synthesized
/// native IDs, no removal of original editions or changes to playback.
struct DeezerArtistReleaseExpansion: Sendable {
    static let maxCandidates = 2
    let artist: @Sendable (Int64, Int64?) async throws -> CatalogVerifiedIdentity?
    let hints: @Sendable (UUID) async throws -> [MusicBrainzArtistReleaseHint]
    let album: @Sendable (Int64) async throws -> DeezerCatalogueAlbumDetail?
    let release: @Sendable (CatalogReleaseIdentityPolicy.NativeRelease, CatalogVerifiedIdentity) async throws -> CatalogVerifiedIdentity?
    let stillCurrent: @Sendable (CatalogVerifiedIdentity) async throws -> Bool

    func additionalReleases(artistID: Int64, referenceTrackID: Int64?,
                            existingIDs: Set<Int64>) async throws -> [DeezerArtistReleaseAddition] {
        try Task.checkCancellation()
        guard artistID > 0, let root = try await artist(artistID, referenceTrackID),
              root.fingerprint.key == "artist:\(artistID)", root.valid(at: Date()) else { return [] }
        let candidates = try await hints(root.mbid)
        var seen = existingIDs
        var result: [(DeezerArtistReleaseAddition, CatalogVerifiedIdentity, CatalogVerifiedIdentity)] = []
        // Conflicting groups for the same native ID are never selected.
        let grouped = Dictionary(grouping: candidates, by: \.albumID)
        let missing = candidates.filter { hint in
            hint.albumID > 0 && Set(grouped[hint.albumID, default: []].map(\.groupID)).count == 1 &&
                seen.insert(hint.albumID).inserted
        }.prefix(Self.maxCandidates)
        for hint in missing {
            try Task.checkCancellation()
            guard try await stillCurrent(root),
                  let detail = try await album(hint.albumID), detail.available != false,
                  let native = CatalogReleaseIdentityPolicy.NativeRelease(album: detail, expectedID: hint.albumID),
                  let nativeArtist = detail.artist else { continue }
            let proof: CatalogVerifiedIdentity
            if native.artistID == artistID {
                proof = root
            } else {
                // Only a single exact track can seed M1 fallback. Prefer a
                // native album-title track among primary credits as discovery,
                // never as evidence. M1 must still verify all actual credits.
                let rows = detail.tracks?.data.filter { $0.artist?.id == native.artistID } ?? []
                let seed = rows.first { TextMatch.normalize($0.title) == TextMatch.normalize(detail.title) } ?? rows.first
                guard let candidate = try await artist(native.artistID, seed?.id),
                      candidate.fingerprint.key == "artist:\(native.artistID)",
                      candidate.mbid == root.mbid else { continue }
                proof = candidate
            }
            guard let group = try await release(native, proof),
                  group.mbid == hint.groupID, group.fingerprint.key == "release:\(native.id)",
                  try await stillCurrent(root), try await stillCurrent(proof), try await stillCurrent(group)
            else { continue }
            let item = CatalogAlbum(id: DeezerApolloMapper.id(.album, detail.id), source: .deezer,
                title: detail.title, artists: [DeezerApolloMapper.artist(nativeArtist)], releaseDate: detail.releaseDate,
                artworkURL: DeezerApolloMapper.artwork(detail.coverXL) ?? DeezerApolloMapper.artwork(detail.coverBig),
                externalURL: nil)
            let type = detail.recordType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            result.append((.init(album: item, isSingle: type == "single" || type == "ep"), proof, group))
        }
        try Task.checkCancellation()
        guard try await stillCurrent(root) else { return [] }
        var current: [DeezerArtistReleaseAddition] = []
        for (addition, artist, release) in result {
            if try await stillCurrent(artist), try await stillCurrent(release) { current.append(addition) }
        }
        return current
    }
}
