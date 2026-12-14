import Foundation

/// Snapshot supplied by the future authorized playback composition.
/// Selection generation invalidates a late answer even when the same song
/// is reselected. Revision/keys/quality are checked again after the await.
struct CatalogueAddonResolutionContext: Equatable, Sendable {
    let catalogueID: String
    let selectionGeneration: UUID
    let configurationRevision: UInt64
    let enabledKeys: Set<String>
    let mode: MusicQualityMode
    let preferHiRes: Bool
    let preferAtmos: Bool

    var policy: AddonStreamQualityPolicy {
        .init(mode: mode, preferHiRes: preferHiRes, preferAtmos: preferAtmos)
    }
}

struct CatalogueAddonResolutionTicket: Sendable {
    let attemptID: UUID
    let ref: AddonPlaybackRef
    let context: CatalogueAddonResolutionContext
    var requestedQuality: AddonStreamQuality { context.policy.requestedQuality }
    var allowHiRes: Bool { context.policy.allowHiRes }
    var allowAtmos: Bool { context.policy.allowAtmos }
    var requireLossless: Bool { context.mode.prefersLossless }
}

/// Correlation supplied by the exchange adapter, not a server attestation
/// and not independent proof of the recording. Do not manufacture a server ID
/// from the URL or use matching metadata as a fingerprint.
struct CatalogueAddonResolutionReceipt: Sendable {
    let attemptID: UUID
    let ref: AddonPlaybackRef
    let stream: AddonStream
}

/// Keep the returned provisional offer bound to the exact request and
/// selection snapshot that produced it. Only the resolver constructs this.
struct CatalogueBoundAddonResolution: Sendable {
    let request: CatalogueRecordingRequest
    let context: CatalogueAddonResolutionContext
    let attemptID: UUID
    let provisional: CatalogueProvisionalAddon

    fileprivate init(request: CatalogueRecordingRequest, context: CatalogueAddonResolutionContext,
                     attemptID: UUID, provisional: CatalogueProvisionalAddon) {
        self.request = request
        self.context = context
        self.attemptID = attemptID
        self.provisional = provisional
    }
}

enum CatalogueAddonResolutionError: Error, Equatable, Sendable {
    case staleContext, ineligibleTrack, mismatchedReceipt, rejectedStream
}

enum CatalogueAddonResolution {
    /// Resolve ONE selected metadata-eligible track. No auto retry, race,
    /// fallback, winner, native transport or cache publication here.
    @MainActor
    static func resolve(
        request: CatalogueRecordingRequest,
        track: AddonTrack,
        expected: CatalogueAddonResolutionContext,
        current: @MainActor () -> CatalogueAddonResolutionContext,
        now: @MainActor () -> Date,
        exchange: @MainActor (CatalogueAddonResolutionTicket) async throws -> CatalogueAddonResolutionReceipt
    ) async throws -> CatalogueBoundAddonResolution {
        try Task.checkCancellation()
        guard expected == current(), request.catalogueID == expected.catalogueID else {
            throw CatalogueAddonResolutionError.staleContext
        }
        guard expected.mode != .off, expected.enabledKeys.contains(track.installationKey),
              let evidence = CatalogueAddonShortlist.metadataEvidence(for: request, track: track),
              let ref = AddonPlaybackID.decode(evidence.carrierID.playbackID) else {
            throw CatalogueAddonResolutionError.ineligibleTrack
        }
        let ticket = CatalogueAddonResolutionTicket(attemptID: UUID(), ref: ref, context: expected)
        let receipt = try await exchange(ticket)
        try Task.checkCancellation()
        guard expected == current() else { throw CatalogueAddonResolutionError.staleContext }
        guard receipt.attemptID == ticket.attemptID, receipt.ref == ticket.ref else {
            throw CatalogueAddonResolutionError.mismatchedReceipt
        }
        // Match the existing HTTP(S) syntax gate; transport-level checks,
        // redirects, actual media and authorization remain separate.
        guard case .url(let url) = receipt.stream.kind,
              let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else {
            throw CatalogueAddonResolutionError.rejectedStream
        }
        let offer = CatalogueAddonOffer(track: track, stream: receipt.stream,
                                        configurationRevision: expected.configurationRevision)
        guard let result = CatalogueAddonShortlist.eligible(
            for: request, offers: [offer], enabledKeys: expected.enabledKeys,
            configurationRevision: expected.configurationRevision, policy: expected.policy, now: now()
        ).first else { throw CatalogueAddonResolutionError.rejectedStream }
        try Task.checkCancellation()
        guard expected == current() else { throw CatalogueAddonResolutionError.staleContext }
        return CatalogueBoundAddonResolution(request: request, context: expected,
                                             attemptID: ticket.attemptID, provisional: result)
    }
}
