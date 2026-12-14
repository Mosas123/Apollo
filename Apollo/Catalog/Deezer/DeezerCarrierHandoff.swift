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
        guard !expected.mode.prefersLossless, !expected.policy.allowAtmos else {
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
        // Identical top-card/shelf copies are one candidate. Contradictory
        // observations for the same ID are quarantined before matching.
        var unique: [String: CatalogueCarrierCandidate] = [:]
        var conflicts = Set<String>()
        for candidate in candidates {
            if let previous = unique[candidate.playbackID], previous != candidate {
                conflicts.insert(candidate.playbackID)
            } else { unique[candidate.playbackID] = candidate }
        }
        var eligible: [CatalogueAcceptedCarrier] = []
        for candidate in unique.values where !conflicts.contains(candidate.playbackID) {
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


/// D5.3C.3B.2: bridge existing provider result models without inventing
/// recording evidence. No transport factory, stream URL or playback call.
enum DeezerIndependentSourceAdapterError: Error, Equatable {
    case invalidQuery, excessiveRows
}

@MainActor
enum DeezerIndependentSourceAdapter {
    static func query(_ request: CatalogueRecordingRequest) throws -> String {
        let artist = request.performers.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = TextMatch.queryTitle(request.title).trimmingCharacters(in: .whitespacesAndNewlines)
        let query = artist + " " + title
        guard !artist.isEmpty, !title.isEmpty, query.utf8.count <= 512,
              !query.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw DeezerIndependentSourceAdapterError.invalidQuery
        }
        return query
    }

    static func apolloTube(_ sections: [SearchSection], limit: Int) throws -> [CatalogueCarrierCandidate] {
        guard (1...50).contains(limit) else { throw DeezerIndependentSourceAdapterError.excessiveRows }
        var count = 0
        var candidates: [CatalogueCarrierCandidate] = []
        for section in sections {
            for item in section.items {
                count += 1
                guard count <= limit else { throw DeezerIndependentSourceAdapterError.excessiveRows }
                guard case .song(let row) = item,
                      let id = CatalogueCarrierID(playbackID: row.videoId),
                      case .youtube = id else { continue }
                let kind: CatalogueCarrierKind
                if row.isVideo == true || ["MUSIC_VIDEO_TYPE_OMV","MUSIC_VIDEO_TYPE_UGC"].contains(row.musicVideoType ?? "") {
                    kind = .video
                } else if row.musicVideoType == "MUSIC_VIDEO_TYPE_ATV" {
                    kind = .studioAudio
                } else { kind = .unknown }
                // SongItem.isExplicit is nonoptional and legacy parsers may
                // default absent evidence to false. Do not assert it here.
                candidates.append(.init(playbackID:row.videoId,title:row.title,
                    performers:row.artists.map(\.name),album:row.album,
                    durationSeconds:row.duration > 0 ? row.duration : nil,
                    isrc:row.isrc,explicit:nil,kind:kind))
            }
        }
        return candidates
    }

    static func jioSaavn(_ rows: [MusicCatalogTrack], limit: Int) throws -> [CatalogueCarrierCandidate] {
        guard (1...50).contains(limit), rows.count <= limit else {
            throw DeezerIndependentSourceAdapterError.excessiveRows
        }
        return rows.compactMap { row in
            guard row.id.source == .jiosaavn, row.isStreamable else { return nil }
            // The existing model has no album or explicit fields. Never copy
            // those values from Deezer to manufacture corroboration.
            return .init(playbackID:row.id.storageKey,title:row.title,
                performers:[row.artist],album:nil,
                durationSeconds:row.durationSeconds > 0 ? row.durationSeconds : nil,
                isrc:row.isrc,explicit:nil,kind:.declaredAudio)
        }
    }
}

extension DeezerIndependentAudioPreparation {
    func prepareApolloTube(
        selected: SongItem, expected: CatalogueAddonResolutionContext,
        current: @MainActor () -> CatalogueAddonResolutionContext,
        search: @MainActor (String, Int) async throws -> [SearchSection]
    ) async throws -> DeezerIndependentCandidateHandoff {
        try await prepare(selected:selected,source:.apolloTube,expected:expected,current:current) { request, limit in
            let rows = try await search(DeezerIndependentSourceAdapter.query(request),limit)
            try Task.checkCancellation()
            return try DeezerIndependentSourceAdapter.apolloTube(rows,limit:limit)
        }
    }

    func prepareJioSaavn(
        selected: SongItem, expected: CatalogueAddonResolutionContext,
        current: @MainActor () -> CatalogueAddonResolutionContext,
        search: @MainActor (String, Int) async throws -> [MusicCatalogTrack]
    ) async throws -> DeezerIndependentCandidateHandoff {
        try await prepare(selected:selected,source:.jioSaavn,expected:expected,current:current) { request, limit in
            let rows = try await search(DeezerIndependentSourceAdapter.query(request),limit)
            try Task.checkCancellation()
            return try DeezerIndependentSourceAdapter.jioSaavn(rows,limit:limit)
        }
    }
}
