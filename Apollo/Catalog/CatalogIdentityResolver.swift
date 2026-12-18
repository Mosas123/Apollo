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


/// Metadata-only verified alternative for an explicit canonical song detail.
/// Never substitutes the selected track, its album, queue or playback URL.
struct CatalogVerifiedRecordingAlias: Sendable {
    let selectedID: String
    let alternate: CatalogTrack
    let proof: CatalogVerifiedIdentity
}

enum CatalogRecordingAliasResult: Sendable {
    case notApplicable
    case unverified
    case verified(CatalogVerifiedRecordingAlias)
}

/// One exact ISRC candidate, bounded complete artist credits, existing
/// transactional identity resolver. No title search or best-match fallback.
struct CatalogRecordingAliasVerifier: Sendable {
    typealias Native = CatalogRecordingIdentityPolicy.NativeRecording
    static let maxArtists = 6
    let exact: @Sendable (String) async throws -> DeezerRecordingEvidence
    let artist: @Sendable (Int64, Int64?) async throws -> CatalogVerifiedIdentity?
    let recording: @Sendable (Native, Native, [CatalogVerifiedIdentity]) async throws -> CatalogVerifiedIdentity?
    let stillCurrent: @Sendable (CatalogVerifiedIdentity) async throws -> Bool

    func verify(_ selected: DeezerRecordingEvidence) async throws -> CatalogRecordingAliasResult {
        try Task.checkCancellation()
        guard let left = selected.recordingIdentitySelection,
              left.artistIDs.count <= Self.maxArtists,
              case .ready(let code) = CatalogRecordingIdentityPolicy.nativePreparation(left, left)
        else { return .notApplicable }
        let alternate = try await exact(code)
        try Task.checkCancellation()
        if alternate.catalogueID == selected.catalogueID { return .notApplicable }
        guard let right = alternate.recordingIdentitySelection,
              left.trackID != right.trackID,
              left.artistIDs.count == right.artistIDs.count,
              case .ready = CatalogRecordingIdentityPolicy.nativePreparation(left, right)
        else { return .unverified }
        let ids = Set(left.artistIDs + right.artistIDs).sorted()
        guard ids.count <= Self.maxArtists else { return .unverified }
        var artists: [CatalogVerifiedIdentity] = []
        for id in ids {
            try Task.checkCancellation()
            // Only an exact primary recording may seed M1 fallback. Other
            // contributors must have their own direct verified artist proof.
            let seed: Int64?
            if id == left.artistIDs.first { seed = left.trackID }
            else if id == right.artistIDs.first { seed = right.trackID }
            else { seed = nil }
            guard let proof = try await artist(id, seed),
                  proof.fingerprint.key == "artist:\(id)", proof.valid(at: Date())
            else { return .unverified }
            artists.append(proof)
        }
        let evidence = artists.compactMap { proof -> CatalogRecordingIdentityPolicy.ArtistEvidence? in
            guard let id = ids.first(where: { proof.fingerprint.key == "artist:\($0)" }) else { return nil }
            return .init(nativeArtistID: id, decision: .verified(proof.mbid))
        }
        guard case .ready = CatalogRecordingIdentityPolicy.prepare(left, right, artists: evidence),
              let expected = try CatalogIdentityFingerprint.recording(left, right, artists: artists, now: Date()),
              let proof = try await recording(left, right, artists),
              proof.fingerprint == expected, proof.path == .recordingISRC,
              try await stillCurrent(proof)
        else { return .unverified }
        for artistProof in artists {
            guard try await stillCurrent(artistProof) else { return .unverified }
        }
        try Task.checkCancellation()
        guard try await stillCurrent(proof) else { return .unverified }
        return .verified(.init(selectedID: selected.catalogueID, alternate: alternate.catalogueTrack, proof: proof))
    }
}

extension CatalogIdentityResolver {
    func recordingAliasVerifier() -> CatalogRecordingAliasVerifier {
        .init(exact: { code in try await self.scope.nativeExactRecording(isrc: code) },
              artist: { id, track in try await self.artist(id: id, selectedTrackID: track) },
              recording: { left, right, artists in try await self.recording(left, right, artists: artists) },
              stillCurrent: { proof in try await self.isCurrentProof(proof) })
    }
}
