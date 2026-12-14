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
