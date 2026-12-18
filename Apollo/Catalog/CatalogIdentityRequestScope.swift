import Foundation

/// One explicitly owned set of provider evidence requests. Keep this instance
/// for the lifetime of its consumer, not per row. The injected native catalogue
/// remains the sole native transport/cache/admission owner (opt in to exact
/// sharing when constructing that catalogue). No global or runtime adoption.
struct CatalogIdentityRequestScope: Sendable {
    private let catalogue: DeezerUnifiedCatalogue
    private let musicBrainz: MusicBrainzClient
    private let releases = MusicBrainzReleaseEvidenceRequests()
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

    func appleReleaseEvidence(upc: String, country: String = "US") async throws -> AppleReleaseEvidence? {
        try await apple.releaseEvidence(upc: upc, country: country, requests: appleReleases)
    }
}
