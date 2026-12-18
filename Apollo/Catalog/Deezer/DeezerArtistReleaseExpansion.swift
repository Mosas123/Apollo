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


/// Other releases in the *same* independently verified release group.
/// The current native album and every sibling retain their own track list,
/// identifier, version and explicitness. No representative audio is selected.
struct DeezerVerifiedAlbumEdition: Sendable {
    let album: CatalogAlbum
    let explicitLyrics: Bool?
    let trackCount: Int?
}

extension DeezerArtistReleaseExpansion {
    func otherEditions(albumID: Int64) async throws -> [DeezerVerifiedAlbumEdition] {
        try Task.checkCancellation()
        guard albumID > 0, let selected = try await album(albumID), selected.available != false,
              let native = CatalogReleaseIdentityPolicy.NativeRelease(album: selected, expectedID: albumID),
              let rootArtist = try await verifiedArtist(for: native, detail: selected),
              let rootGroup = try await release(native, rootArtist),
              rootGroup.fingerprint.key == "release:\(albumID)",
              try await stillCurrent(rootArtist), try await stillCurrent(rootGroup)
        else { return [] }

        let candidates = try await hints(rootArtist.mbid)
        let grouped = Dictionary(grouping: candidates, by: \.albumID)
        var seen: Set<Int64> = [albumID]
        let siblings = candidates.filter { hint in
            hint.albumID > 0 && hint.groupID == rootGroup.mbid &&
                Set(grouped[hint.albumID, default: []].map(\.groupID)).count == 1 &&
                seen.insert(hint.albumID).inserted
        }.prefix(Self.maxCandidates)
        var accepted: [(DeezerVerifiedAlbumEdition, CatalogVerifiedIdentity, CatalogVerifiedIdentity)] = []
        for hint in siblings {
            try Task.checkCancellation()
            guard try await stillCurrent(rootArtist), try await stillCurrent(rootGroup),
                  let detail = try await album(hint.albumID), detail.available != false,
                  let candidate = CatalogReleaseIdentityPolicy.NativeRelease(album: detail, expectedID: hint.albumID),
                  let rowArtist = detail.artist
            else { continue }
            let candidateArtist: CatalogVerifiedIdentity
            if candidate.artistID == native.artistID {
                candidateArtist = rootArtist
            } else {
                guard let proof = try await verifiedArtist(for: candidate, detail: detail),
                      proof.mbid == rootArtist.mbid else { continue }
                candidateArtist = proof
            }
            guard let candidateGroup = try await release(candidate, candidateArtist),
                  candidateGroup.fingerprint.key == "release:\(candidate.id)", candidateGroup.mbid == rootGroup.mbid,
                  try await stillCurrent(candidateArtist), try await stillCurrent(candidateGroup)
            else { continue }
            let item = CatalogAlbum(id: DeezerApolloMapper.id(.album, detail.id), source: .deezer,
                title: detail.title, artists: [DeezerApolloMapper.artist(rowArtist)], releaseDate: detail.releaseDate,
                artworkURL: DeezerApolloMapper.artwork(detail.coverXL) ?? DeezerApolloMapper.artwork(detail.coverBig),
                externalURL: nil)
            accepted.append((.init(album: item, explicitLyrics: detail.explicitLyrics,
                                   trackCount: detail.trackCount), candidateArtist, candidateGroup))
        }
        try Task.checkCancellation()
        var current: [DeezerVerifiedAlbumEdition] = []
        for (edition, proof, group) in accepted {
            if try await stillCurrent(proof), try await stillCurrent(group) { current.append(edition) }
        }
        try Task.checkCancellation()
        guard try await stillCurrent(rootArtist), try await stillCurrent(rootGroup) else { return [] }
        return current
    }

    private func verifiedArtist(for native: CatalogReleaseIdentityPolicy.NativeRelease,
                                detail: DeezerCatalogueAlbumDetail) async throws -> CatalogVerifiedIdentity? {
        let rows = detail.tracks?.data.filter { $0.artist?.id == native.artistID } ?? []
        let seed = rows.first { TextMatch.normalize($0.title) == TextMatch.normalize(detail.title) } ?? rows.first
        guard let proof = try await artist(native.artistID, seed?.id),
              proof.fingerprint.key == "artist:\(native.artistID)", proof.valid(at: Date())
        else { return nil }
        return proof
    }
}


/// Existing visible native rows only. The title is a cheap discovery
/// heuristic, never an identity assertion or an edition-selection rule.
struct DeezerProfileReleaseCandidate: Sendable {
    let albumID: Int64
    let title: String
    let isSingle: Bool
}

/// Ephemeral display group. Every member's original native identifier is
/// retained; the first visible member is a display representative only.
struct DeezerVerifiedProfileReleaseGroup: Sendable {
    let groupID: UUID
    let editions: [DeezerVerifiedAlbumEdition]
    let expiresAt: Date

    func representativeID(in orderedIDs: [String], now: Date = Date()) -> String? {
        guard now < expiresAt, editions.count >= 2 else { return nil }
        let ids = Set(editions.map { $0.album.id })
        guard ids.count == editions.count, ids.isSubset(of: Set(orderedIDs)) else { return nil }
        return orderedIDs.first { ids.contains($0) }
    }

    func visibleIDs(in orderedIDs: [String], now: Date = Date()) -> [String] {
        guard let first = representativeID(in: orderedIDs, now: now) else { return orderedIDs }
        let members = Set(editions.map { $0.album.id })
        return orderedIDs.filter { $0 == first || !members.contains($0) }
    }
}

extension DeezerArtistReleaseExpansion {
    /// One bounded pair per explicit profile. No per-row fan-out or title-only
    /// merge. More differently named editions remain reachable in album detail.
    static func existingReleasePair(_ rows: [DeezerProfileReleaseCandidate]) -> [DeezerProfileReleaseCandidate] {
        var seen: Set<Int64> = []
        let unique = rows.filter { $0.albumID > 0 && seen.insert($0.albumID).inserted }
        for (index, row) in unique.enumerated() {
            let title = TextMatch.normalize(row.title)
            guard !title.isEmpty else { continue }
            if let sibling = unique.dropFirst(index + 1).first(where: {
                $0.isSingle == row.isSingle && TextMatch.normalize($0.title) == title
            }) {
                return [row, sibling]
            }
        }
        return []
    }

    func groupExistingReleases(artistID: Int64, referenceTrackID: Int64?,
                               rows: [DeezerProfileReleaseCandidate]) async throws -> DeezerVerifiedProfileReleaseGroup? {
        try Task.checkCancellation()
        let pair = Self.existingReleasePair(rows)
        guard pair.count == 2, artistID > 0,
              let root = try await artist(artistID, referenceTrackID),
              root.fingerprint.key == "artist:\(artistID)", root.valid(at: Date())
        else { return nil }
        var verified: [(DeezerVerifiedAlbumEdition, CatalogVerifiedIdentity, CatalogVerifiedIdentity)] = []
        for row in pair {
            try Task.checkCancellation()
            guard try await stillCurrent(root),
                  let detail = try await album(row.albumID), detail.available != false,
                  let native = CatalogReleaseIdentityPolicy.NativeRelease(album: detail, expectedID: row.albumID),
                  let nativeArtist = detail.artist
            else { return nil }
            let type = detail.recordType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard (type == "single" || type == "ep") == row.isSingle else { return nil }
            let proof: CatalogVerifiedIdentity
            if native.artistID == artistID {
                proof = root
            } else {
                guard let candidate = try await verifiedArtist(for: native, detail: detail),
                      candidate.mbid == root.mbid else { return nil }
                proof = candidate
            }
            guard let group = try await release(native, proof),
                  group.fingerprint.key == "release:\(native.id)",
                  try await stillCurrent(proof), try await stillCurrent(group)
            else { return nil }
            if let first = verified.first, first.2.mbid != group.mbid { return nil }
            let item = CatalogAlbum(id: DeezerApolloMapper.id(.album, detail.id), source: .deezer,
                title: detail.title, artists: [DeezerApolloMapper.artist(nativeArtist)], releaseDate: detail.releaseDate,
                artworkURL: DeezerApolloMapper.artwork(detail.coverXL) ?? DeezerApolloMapper.artwork(detail.coverBig),
                externalURL: nil)
            verified.append((.init(album: item, explicitLyrics: detail.explicitLyrics,
                                   trackCount: detail.trackCount), proof, group))
        }
        try Task.checkCancellation()
        guard let first = verified.first, verified.count == 2 else { return nil }
        var expiry = root.expiresAt
        for (_, proof, group) in verified {
            guard try await stillCurrent(proof), try await stillCurrent(group) else { return nil }
            expiry = min(expiry, min(proof.expiresAt, group.expiresAt))
        }
        try Task.checkCancellation()
        guard try await stillCurrent(root), expiry > Date() else { return nil }
        return .init(groupID: first.2.mbid, editions: verified.map { $0.0 }, expiresAt: expiry)
    }
}
