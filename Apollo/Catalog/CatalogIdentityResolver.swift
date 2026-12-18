import Foundation
import GRDB

/// One read-through boundary for explicitly requested metadata identity.
/// Pass the existing request scope, not a new catalogue/client per screen row.
struct CatalogIdentityResolver: Sendable {
    typealias Store = CatalogVerifiedIdentityPersistence
    let scope: CatalogIdentityRequestScope
    let read: @Sendable (CatalogIdentityFingerprint, Date) async throws -> CatalogVerifiedIdentity?
    let snapshot: @Sendable (CatalogIdentityFingerprint, Date) async throws -> Store.Snapshot
    let apply: @Sendable (CatalogIdentityEvaluation, Store.Snapshot, Date) async throws -> CatalogVerifiedIdentity?

    func artist(id: Int64, selectedTrackID: Int64? = nil) async throws -> CatalogVerifiedIdentity? {
        try Task.checkCancellation()
        guard id > 0 else { return nil }
        let direct = try CatalogIdentityFingerprint.artist(id: id)
        if let hit = try await read(direct, Date()) { try Task.checkCancellation(); return hit }
        let directSnapshot = try await snapshot(direct, Date())
        var native: CatalogArtistIdentityPolicy.NativeRecording?
        var fallbackSnapshot: Store.Snapshot?
        if let trackID = selectedTrackID, trackID > 0 {
            let evidence = try await scope.nativeRecording(trackID: trackID)
            if let candidate = evidence.artistIdentityRecording, candidate.artistID == id {
                native = candidate
                let fallback = try CatalogIdentityFingerprint.artist(id: id, native: candidate)
                if let hit = try await read(fallback, Date()) { try Task.checkCancellation(); return hit }
                fallbackSnapshot = try await snapshot(fallback, Date())
            }
        }
        guard let proof = try await scope.verifiedArtist(artistID: id, native: native) else { return nil }
        try Task.checkCancellation()
        let target = proof.fingerprint == direct ? directSnapshot : fallbackSnapshot
        guard let target, target.fingerprint == proof.fingerprint else { return nil }
        return try await apply(.verified(proof), target, Date())
    }

    func release(_ native: CatalogReleaseIdentityPolicy.NativeRelease,
                 artist: CatalogVerifiedIdentity) async throws -> CatalogVerifiedIdentity? {
        try Task.checkCancellation()
        guard let fingerprint = try CatalogIdentityFingerprint.release(native, artist: artist, now: Date()),
              try await currentArtist(artist) else { return nil }
        if let hit = try await read(fingerprint, Date()) { try Task.checkCancellation(); return hit }
        let initial = try await snapshot(fingerprint, Date())
        let evaluation = try await scope.verifiedRelease(native: native, artist: artist)
        try Task.checkCancellation()
        return try await apply(evaluation, initial, Date())
    }

    func recording(_ left: CatalogRecordingIdentityPolicy.NativeRecording,
                   _ right: CatalogRecordingIdentityPolicy.NativeRecording,
                   artists: [CatalogVerifiedIdentity]) async throws -> CatalogVerifiedIdentity? {
        try Task.checkCancellation()
        guard let fingerprint = try CatalogIdentityFingerprint.recording(left, right, artists: artists, now: Date()),
              let required = fingerprint.requiredArtists() else { return nil }
        for dependency in required {
            guard let artist = artists.first(where: { $0.fingerprint == dependency.fingerprint && $0.mbid == dependency.mbid }),
                  try await currentArtist(artist) else { return nil }
        }
        if let hit = try await read(fingerprint, Date()) { try Task.checkCancellation(); return hit }
        let initial = try await snapshot(fingerprint, Date())
        let evaluation = try await scope.verifiedRecording(left, right, artists: artists)
        try Task.checkCancellation()
        return try await apply(evaluation, initial, Date())
    }

    private func currentArtist(_ proof: CatalogVerifiedIdentity) async throws -> Bool {
        try await isCurrentProof(proof)
    }

    func isCurrentProof(_ proof: CatalogVerifiedIdentity) async throws -> Bool {
        guard proof.valid(at: Date()), let current = try await read(proof.fingerprint, Date()) else { return false }
        return current.mbid == proof.mbid && current.observedAt == proof.observedAt && current.expiresAt == proof.expiresAt
    }
}

extension CatalogIdentityResolver {
    func artistReleaseExpansion(catalogue: DeezerUnifiedCatalogue) -> DeezerArtistReleaseExpansion {
        .init(artist: { id, track in try await self.artist(id: id, selectedTrackID: track) },
              hints: { mbid in try await self.scope.releaseHints(artistMBID: mbid) },
              album: { id in
                  guard case .album(let detail) = try await catalogue.detail(.album, id: id) else { return nil }
                  return detail
              },
              release: { native, proof in try await self.release(native, artist: proof) },
              stillCurrent: { proof in try await self.isCurrentProof(proof) })
    }
}
