import Foundation

enum DeezerCarrierHandoffError: Error, Equatable {
    case invalidSelection, staleContext, evidenceChanged, expiredOrIneligible
}

/// Transient identity projection only. No URL, no Codable conformance, no
/// playback authorization or library writes. The selected catalogue SongItem
/// stays canonical, while the distinct carrier ID is kept out of that row.
struct DeezerPreparedCarrierHandoff {
    let catalogueSong: SongItem
    let carrierID: CatalogueCarrierID
    let context: CatalogueAddonResolutionContext
    let attemptID: UUID
    let qualityRank: Int

    var catalogueID: String { catalogueSong.videoId }
}

enum DeezerCarrierHandoff {
    @MainActor
    static func prepare(
        selected: SongItem,
        evidence: DeezerRecordingEvidence,
        resolution: CatalogueBoundAddonResolution,
        current: CatalogueAddonResolutionContext,
        now: Date
    ) throws -> DeezerPreparedCarrierHandoff {
        try Task.checkCancellation()
        guard let rawID = DeezerPlaybackBoundary.trackID(evidence.catalogueID),
              DeezerPlaybackBoundary.route(playbackID: selected.videoId, catalogueID: selected.catalogID) == .catalogueTrack(rawID),
              selected.contentKind == nil || selected.contentKind == .music,
              selected.recordingPreference != .musicVideo, selected.isVideo != true else {
            throw DeezerCarrierHandoffError.invalidSelection
        }
        guard resolution.context == current, current.catalogueID == evidence.catalogueID else {
            throw DeezerCarrierHandoffError.staleContext
        }
        guard resolution.request == evidence.carrierRequest else {
            throw DeezerCarrierHandoffError.evidenceChanged
        }
        let offer = resolution.provisional.offer
        guard let rechecked = CatalogueAddonShortlist.eligible(
            for: evidence.carrierRequest, offers: [offer], enabledKeys: current.enabledKeys,
            configurationRevision: current.configurationRevision, policy: current.policy, now: now
        ).first,
              resolution.provisional.evidence.catalogueID == evidence.catalogueID,
              let ref = AddonPlaybackID.decode(resolution.provisional.evidence.carrierID.playbackID),
              let newRef = AddonPlaybackID.decode(rechecked.evidence.carrierID.playbackID),
              ref == newRef else {
            throw DeezerCarrierHandoffError.expiredOrIneligible
        }
        // Rebuild recording metadata from canonical detail, not the addon.
        // Preserve only selection-local annotations from the original row.
        var song = try DeezerCatalogueUIMapper.song(from: evidence.catalogueTrack)
        song.playlistId = selected.playlistId
        song.likeStatus = selected.likeStatus
        song.stationReason = selected.stationReason
        try Task.checkCancellation()
        return DeezerPreparedCarrierHandoff(catalogueSong: song,
            carrierID: resolution.provisional.evidence.carrierID, context: current,
            attemptID: resolution.attemptID, qualityRank: rechecked.qualityRank)
    }
}


/// D5.3C.3B.1: resolve canonical recording metadata before asking one
/// explicitly chosen independent source for candidates. A prepared candidate
/// is not a playable stream and cannot enter the legacy playback queue.
enum DeezerIndependentSource: Sendable {
    case apolloTube, jioSaavn
}

enum DeezerIndependentPreparationError: Error, Equatable {
    case invalidSelection, staleContext, ineligibleQuality, tooManyCandidates
    case noMatch, ambiguousMatch, wrongEvidence
}

struct DeezerIndependentCandidateHandoff {
    let catalogueSong: SongItem
    let carrier: CatalogueAcceptedCarrier
    let context: CatalogueAddonResolutionContext
    let attemptID: UUID
}

@MainActor
struct DeezerIndependentAudioPreparation {
    let loader: DeezerRecordingEvidenceLoader
    static let candidateLimit = 50

    private func validate(_ selected: SongItem, expected: CatalogueAddonResolutionContext,
                          current: () -> CatalogueAddonResolutionContext) throws -> Int64 {
        try Task.checkCancellation()
        guard expected == current() else { throw DeezerIndependentPreparationError.staleContext }
        guard let id = DeezerPlaybackBoundary.trackID(expected.catalogueID),
              DeezerPlaybackBoundary.route(playbackID: selected.videoId, catalogueID: selected.catalogID) == .catalogueTrack(id),
              selected.contentKind == nil || selected.contentKind == .music,
              selected.recordingPreference != .musicVideo, selected.isVideo != true else {
            throw DeezerIndependentPreparationError.invalidSelection
        }
        return id
    }

    private func evidence(_ selected: SongItem, expected: CatalogueAddonResolutionContext,
                          current: () -> CatalogueAddonResolutionContext) async throws -> DeezerRecordingEvidence {
        let id = try validate(selected, expected: expected, current: current)
        let result = try await loader.load(trackID: id)
        _ = try validate(selected, expected: expected, current: current)
        guard result.catalogueID == expected.catalogueID else {
            throw DeezerIndependentPreparationError.wrongEvidence
        }
        return result
    }

    private func belongs(_ carrier: CatalogueCarrierID, to source: DeezerIndependentSource) -> Bool {
        switch (source, carrier) {
        case (.apolloTube, .youtube): return true
        case (.jioSaavn, .external(let id)): return id.source == .jiosaavn
        default: return false
        }
    }

    /// ApolloTube/Jio metadata admission only. Neither source is presumed
    /// lossless or Atmos. Off disables upgrades, not base ApolloTube audio.
    /// The exchange must be an authorized source adapter; it is not installed
    /// by this type. No URL, automatic retry, fallback, or queue mutation.
    func prepare(
        selected: SongItem, source: DeezerIndependentSource,
        expected: CatalogueAddonResolutionContext,
        current: @MainActor () -> CatalogueAddonResolutionContext,
        search: @MainActor (CatalogueRecordingRequest, Int) async throws -> [CatalogueCarrierCandidate]
    ) async throws -> DeezerIndependentCandidateHandoff {
        _ = try validate(selected, expected: expected, current: current)
        guard !expected.mode.prefersLossless, !expected.preferAtmos else {
            throw DeezerIndependentPreparationError.ineligibleQuality
        }
        if case .jioSaavn = source, expected.mode == .off {
            throw DeezerIndependentPreparationError.ineligibleQuality
        }
        let recording = try await evidence(selected, expected: expected, current: current)
        let attemptID = UUID()
        let candidates = try await search(recording.carrierRequest, Self.candidateLimit)
        _ = try validate(selected, expected: expected, current: current)
        guard candidates.count <= Self.candidateLimit else { throw DeezerIndependentPreparationError.tooManyCandidates }
        // Do not select a favorable row when another row with that ID
        // contradicts it. A duplicate ID is conservatively quarantined.
        var counts: [String: Int] = [:]
        for candidate in candidates { counts[candidate.playbackID, default: 0] += 1 }
        var eligible: [CatalogueAcceptedCarrier] = []
        for candidate in candidates where counts[candidate.playbackID] == 1 {
            guard case .success(let match) = CatalogueCarrierMatching.evaluate(recording.carrierRequest, candidate),
                  belongs(match.carrierID, to: source) else { continue }
            eligible.append(match)
        }
        guard !eligible.isEmpty else { throw DeezerIndependentPreparationError.noMatch }
        // No first-result heuristic; an exact ISRC alone does not settle
        // competing source IDs. Keep ambiguity visible until corroborated.
        guard eligible.count == 1, let match = eligible.first else {
            throw DeezerIndependentPreparationError.ambiguousMatch
        }
        var song = try DeezerCatalogueUIMapper.song(from: recording.catalogueTrack)
        song.playlistId = selected.playlistId
        song.likeStatus = selected.likeStatus
        song.stationReason = selected.stationReason
        _ = try validate(selected, expected: expected, current: current)
        return .init(catalogueSong: song, carrier: match, context: expected, attemptID: attemptID)
    }

    /// The existing addon quality/expiry/receipt checks remain authoritative.
    /// The caller explicitly selects one addon metadata row. No live adapter,
    /// media verification or stream playback is introduced here.
    func prepareAddon(
        selected: SongItem, track: AddonTrack,
        expected: CatalogueAddonResolutionContext,
        current: @MainActor () -> CatalogueAddonResolutionContext,
        now: @MainActor () -> Date,
        exchange: @MainActor (CatalogueAddonResolutionTicket) async throws -> CatalogueAddonResolutionReceipt
    ) async throws -> DeezerPreparedCarrierHandoff {
        _ = try validate(selected, expected: expected, current: current)
        guard expected.mode != .off, expected.enabledKeys.contains(track.installationKey) else {
            throw CatalogueAddonResolutionError.ineligibleTrack
        }
        let recording = try await evidence(selected, expected: expected, current: current)
        let bound = try await CatalogueAddonResolution.resolve(request: recording.carrierRequest,
            track: track, expected: expected, current: current, now: now, exchange: exchange)
        _ = try validate(selected, expected: expected, current: current)
        return try DeezerCarrierHandoff.prepare(selected: selected, evidence: recording,
            resolution: bound, current: current(), now: now())
    }
}
