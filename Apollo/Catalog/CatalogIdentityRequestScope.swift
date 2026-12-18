import Foundation

/// One explicitly owned set of provider evidence requests. Keep this instance
/// for the lifetime of its consumer, not per row. The injected native catalogue
/// remains the sole native transport/cache/admission owner (opt in to exact
/// sharing when constructing that catalogue). No global or runtime adoption.
struct CatalogIdentityRequestScope: Sendable {
    private let catalogue: DeezerUnifiedCatalogue
    private let musicBrainz: MusicBrainzClient
    private let releases = MusicBrainzReleaseEvidenceRequests()
    private let artistHints = CatalogEvidenceRequests<UUID, [MusicBrainzArtistReleaseHint]>(retain: { !$0.isEmpty })
    private let apple: AppleCatalogClient
    private let appleReleases = AppleReleaseEvidenceRequests()

    init(catalogue: DeezerUnifiedCatalogue, musicBrainzSession: URLSession = .shared,
         appleSession: URLSession = .shared) {
        self.catalogue = catalogue
        self.musicBrainz = MusicBrainzClient(session: musicBrainzSession,
            recordingEvidenceRequests: .init(), urlRelationRequests: .init())
        self.apple = AppleCatalogClient(session: appleSession)
    }

    func nativeRecording(trackID: Int64) async throws -> DeezerRecordingEvidence {
        try await DeezerRecordingEvidenceLoader(catalogue: catalogue).load(trackID: trackID)
    }

    func nativeExactRecording(isrc: String) async throws -> DeezerRecordingEvidence {
        try Task.checkCancellation()
        guard case .track(let detail) = try await catalogue.exact(.isrc(isrc)) else {
            throw CatalogError.invalidResponse
        }
        try Task.checkCancellation()
        return try DeezerRecordingEvidence(detail: detail, expectedID: detail.id)
    }

    func artistIdentity(artistID: Int64, selectedTrackID: Int64? = nil) async throws
        -> CatalogArtistIdentityPolicy.Decision {
        try await DeezerRecordingEvidenceLoader(catalogue: catalogue).artistIdentity(
            artistID: artistID, selectedTrackID: selectedTrackID, musicBrainz: musicBrainz)
    }

    func releaseIdentity(native: CatalogReleaseIdentityPolicy.NativeRelease,
                         artist: CatalogReleaseIdentityPolicy.ArtistEvidence) async throws
        -> CatalogReleaseIdentityPolicy.Decision {
        try await musicBrainz.releaseIdentity(native: native, artist: artist, requests: releases)
    }

    func recordingIdentity(_ left: CatalogRecordingIdentityPolicy.NativeRecording,
                           _ right: CatalogRecordingIdentityPolicy.NativeRecording,
                           artists: [CatalogRecordingIdentityPolicy.ArtistEvidence]) async throws
        -> CatalogRecordingIdentityPolicy.Decision {
        try await musicBrainz.recordingIdentity(left, right, artists: artists)
    }

    func verifiedArtist(artistID: Int64, selectedTrackID: Int64? = nil) async throws -> CatalogVerifiedIdentity? {
        guard artistID > 0 else { return nil }
        var native: CatalogArtistIdentityPolicy.NativeRecording?
        if let selectedTrackID {
            guard selectedTrackID > 0 else { return nil }
            native = try await nativeRecording(trackID: selectedTrackID).artistIdentityRecording
        }
        return try await verifiedArtist(artistID: artistID, native: native)
    }

    func verifiedArtist(artistID: Int64, native: CatalogArtistIdentityPolicy.NativeRecording?) async throws -> CatalogVerifiedIdentity? {
        guard artistID > 0 else { return nil }
        let assessment = try await musicBrainz.artistAssessment(deezerArtistID: artistID, nativeRecording: native)
        try Task.checkCancellation()
        return try CatalogVerifiedIdentity.artist(id: artistID, assessment: assessment)
    }

    func verifiedRelease(native: CatalogReleaseIdentityPolicy.NativeRelease,
                         artist: CatalogVerifiedIdentity) async throws -> CatalogIdentityEvaluation {
        let now = Date()
        guard try CatalogIdentityFingerprint.release(native, artist: artist, now: now) != nil else { return .unknown }
        let assessment = try await musicBrainz.releaseAssessment(native: native,
            artist: .init(nativeArtistID: native.artistID, decision: .verified(artist.mbid)), requests: releases)
        try Task.checkCancellation()
        return try CatalogVerifiedIdentity.release(native, artist: artist, assessment: assessment)
    }

    func verifiedRecording(_ left: CatalogRecordingIdentityPolicy.NativeRecording,
                           _ right: CatalogRecordingIdentityPolicy.NativeRecording,
                           artists: [CatalogVerifiedIdentity]) async throws -> CatalogIdentityEvaluation {
        let now = Date()
        guard try CatalogIdentityFingerprint.recording(left, right, artists: artists, now: now) != nil else { return .unknown }
        let ids = Set(left.artistIDs + right.artistIDs)
        let evidence: [CatalogRecordingIdentityPolicy.ArtistEvidence] = ids.compactMap { id in
            artists.first { $0.fingerprint.key == "artist:\(id)" && $0.valid(at: now) }.map {
                .init(nativeArtistID: id, decision: .verified($0.mbid))
            }
        }
        let assessment = try await musicBrainz.recordingAssessment(left, right, artists: evidence)
        try Task.checkCancellation()
        return try CatalogVerifiedIdentity.recording(left, right, artists: artists, assessment: assessment)
    }

    func releaseHints(artistMBID: UUID) async throws -> [MusicBrainzArtistReleaseHint] {
        try await artistHints.value(for: artistMBID) {
            try await self.musicBrainz.artistReleaseHints(artistID: artistMBID)
        } ?? []
    }

    func appleReleaseEvidence(upc: String, country: String = "US") async throws -> AppleReleaseEvidence? {
        try await apple.releaseEvidence(upc: upc, country: country, requests: appleReleases)
    }
}
