import Foundation
import AVFoundation
import AudioToolbox
import CryptoKit
#if canImport(ApolloTube)
import ApolloTube
#endif
#if canImport(ApoloEngine)
import ApoloEngine
import SwiftUI
#endif

enum DeezerCarrierHandoffError: Error, Equatable {
    case invalidSelection, staleContext, evidenceChanged, expiredOrIneligible
}

/// Transient identity projection. The resolved offer is kept private to
/// this file so the subsequent inspector sees the same source attempt.
/// No Codable conformance, playback authorization, cache or library writes.
/// Canonical identity remains distinct from the provider carrier.
struct DeezerPreparedCarrierHandoff {
    let catalogueSong: SongItem
    let carrierID: CatalogueCarrierID
    let context: CatalogueAddonResolutionContext
    let attemptID: UUID
    let qualityRank: Int
    let expiresAt: Date?
    fileprivate let resolvedStream: AddonStream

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
            attemptID: resolution.attemptID, qualityRank: rechecked.qualityRank,
            expiresAt: offer.stream.expiresAt, resolvedStream:offer.stream)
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
        return try await prepareUsingEvidence(selected:selected,source:source,recording:recording,
            expected:expected,current:current,search:search)
    }

    private func prepareUsingEvidence(
        selected: SongItem, source: DeezerIndependentSource, recording: DeezerRecordingEvidence,
        expected: CatalogueAddonResolutionContext,
        current: @MainActor () -> CatalogueAddonResolutionContext,
        search: @MainActor (CatalogueRecordingRequest, Int) async throws -> [CatalogueCarrierCandidate]
    ) async throws -> DeezerIndependentCandidateHandoff {
        _ = try validate(selected,expected:expected,current:current)
        guard recording.catalogueID == expected.catalogueID else {
            throw DeezerIndependentPreparationError.wrongEvidence
        }
        guard !expected.mode.prefersLossless, !expected.policy.allowAtmos else {
            throw DeezerIndependentPreparationError.ineligibleQuality
        }
        if case .jioSaavn = source, expected.mode == .off {
            throw DeezerIndependentPreparationError.ineligibleQuality
        }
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
        return try await prepareAddonUsingEvidence(selected:selected,track:track,recording:recording,
            expected:expected,current:current,now:now,exchange:exchange)
    }

    private func prepareAddonUsingEvidence(
        selected: SongItem, track: AddonTrack, recording: DeezerRecordingEvidence,
        expected: CatalogueAddonResolutionContext,
        current: @MainActor () -> CatalogueAddonResolutionContext,
        now: @MainActor () -> Date,
        exchange: @MainActor (CatalogueAddonResolutionTicket) async throws -> CatalogueAddonResolutionReceipt
    ) async throws -> DeezerPreparedCarrierHandoff {
        _ = try validate(selected,expected:expected,current:current)
        guard recording.catalogueID == expected.catalogueID else {
            throw DeezerIndependentPreparationError.wrongEvidence
        }
        guard expected.mode != .off, expected.enabledKeys.contains(track.installationKey) else {
            throw CatalogueAddonResolutionError.ineligibleTrack
        }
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


/// D5.3C.3B.3: facts reported by an injected media inspector, not
/// provider labels, URL suffixes or a proof of recording/master provenance.
/// No inspector, transport or player is enabled by these types.
enum DeezerObservedCodec: Sendable, Equatable {
    case flac, aac, opus, eac3, mp3, unknown
}

struct DeezerObservedAudio: Sendable, Equatable {
    let codec: DeezerObservedCodec
    let sampleRateHz: Int
    let bitDepth: Int?
    let channels: Int
    let durationSeconds: Double
    let hasVerifiedAtmos: Bool

    // Labels describe inspected source facts, not a provider's advertised
    // quality or a claim of bit-perfect output after DSP.
    var verifiedLosslessLabel: String? {
        guard codec == .flac, let bits = bitDepth else { return nil }
        if bits > 16 || sampleRateHz > 48_000 { return "FLAC · Hi-Res" }
        if bits == 16 && sampleRateHz == 44_100 && channels == 2 { return "FLAC · CD / HiFi" }
        return "FLAC"
    }

    var verifiedQualityLabel: String {
        if codec == .eac3 && hasVerifiedAtmos { return "Dolby Atmos" }
        return verifiedLosslessLabel != nil ? "Lossless" : "Standard"
    }
}

enum DeezerMediaAdmissionError: Error, Equatable {
    case staleContext, mismatchedReceipt, invalidFacts, durationMismatch
    case qualityMismatch, expired
}

struct DeezerMediaProbeTicket: Sendable {
    let probeID: UUID
    let attemptID: UUID
    let carrierID: CatalogueCarrierID
    let context: CatalogueAddonResolutionContext
}

struct DeezerMediaProbeReceipt: Sendable {
    let probeID: UUID
    let attemptID: UUID
    let carrierID: CatalogueCarrierID
    let observed: DeezerObservedAudio
    let expiresAt: Date
}

/// Transient admission result. Still no URL, player invocation, storage,
/// media authorization, or proof that two recordings have identical PCM.
struct DeezerAdmittedMedia {
    let catalogueSong: SongItem
    let ticket: DeezerMediaProbeTicket
    let observed: DeezerObservedAudio
    let expiresAt: Date

    fileprivate init(song: SongItem, ticket: DeezerMediaProbeTicket,
                     observed: DeezerObservedAudio, expiresAt: Date) {
        catalogueSong = song
        self.ticket = ticket
        self.observed = observed
        self.expiresAt = expiresAt
    }

    @MainActor
    func revalidate(current: CatalogueAddonResolutionContext, now: Date) throws {
        try Task.checkCancellation()
        guard current == ticket.context else { throw DeezerMediaAdmissionError.staleContext }
        guard now.timeIntervalSinceReferenceDate.isFinite, now < expiresAt else {
            throw DeezerMediaAdmissionError.expired
        }
    }
}

@MainActor
enum DeezerMediaAdmission {
    /// Metadata selection and media observation are different gates.
    /// The caller must inspect the same authorized carrier attempt; this
    /// correlation is process-local, not a signed provider attestation.
    static func inspect(
        _ prepared: DeezerIndependentCandidateHandoff,
        current: @MainActor () -> CatalogueAddonResolutionContext,
        now: @MainActor () -> Date,
        probe: @MainActor (DeezerMediaProbeTicket) async throws -> DeezerMediaProbeReceipt
    ) async throws -> DeezerAdmittedMedia {
        try await inspect(song:prepared.catalogueSong,carrier:prepared.carrier.carrierID,
            attempt:prepared.attemptID,expected:prepared.context,declaredRank:nil,
            sourceExpiry:nil,current:current,now:now,probe:probe)
    }

    static func inspect(
        _ prepared: DeezerPreparedCarrierHandoff,
        current: @MainActor () -> CatalogueAddonResolutionContext,
        now: @MainActor () -> Date,
        probe: @MainActor (DeezerMediaProbeTicket) async throws -> DeezerMediaProbeReceipt
    ) async throws -> DeezerAdmittedMedia {
        try await inspect(song:prepared.catalogueSong,carrier:prepared.carrierID,
            attempt:prepared.attemptID,expected:prepared.context,declaredRank:prepared.qualityRank,
            sourceExpiry:prepared.expiresAt,current:current,now:now,probe:probe)
    }

    private static func inspect(
        song: SongItem, carrier: CatalogueCarrierID, attempt: UUID,
        expected: CatalogueAddonResolutionContext, declaredRank: Int?, sourceExpiry: Date?,
        current: @MainActor () -> CatalogueAddonResolutionContext, now: @MainActor () -> Date,
        probe: @MainActor (DeezerMediaProbeTicket) async throws -> DeezerMediaProbeReceipt
    ) async throws -> DeezerAdmittedMedia {
        try Task.checkCancellation()
        guard current() == expected,
              let id = DeezerPlaybackBoundary.trackID(expected.catalogueID),
              DeezerPlaybackBoundary.route(playbackID:song.videoId,catalogueID:song.catalogID) == .catalogueTrack(id)
        else { throw DeezerMediaAdmissionError.staleContext }
        let start = now()
        guard start.timeIntervalSinceReferenceDate.isFinite,
              sourceExpiry.map({ $0.timeIntervalSinceReferenceDate.isFinite && $0 > start }) ?? true
        else { throw DeezerMediaAdmissionError.expired }
        let ticket = DeezerMediaProbeTicket(probeID:UUID(),attemptID:attempt,carrierID:carrier,context:expected)
        let result = try await probe(ticket)
        try Task.checkCancellation()
        guard current() == expected else { throw DeezerMediaAdmissionError.staleContext }
        guard result.probeID == ticket.probeID, result.attemptID == attempt, result.carrierID == carrier
        else { throw DeezerMediaAdmissionError.mismatchedReceipt }
        let end = now()
        guard end.timeIntervalSinceReferenceDate.isFinite, end >= start,
              result.expiresAt.timeIntervalSinceReferenceDate.isFinite
        else { throw DeezerMediaAdmissionError.expired }
        // Even a long-lived provider URL cannot make this observation durable.
        // Revalidate at the eventual consumer; unknown source expiry is not
        // replaced by an invented provider expiry.
        let expiry = min(result.expiresAt, sourceExpiry ?? result.expiresAt, end.addingTimeInterval(15))
        guard end < expiry else { throw DeezerMediaAdmissionError.expired }
        let audio = result.observed
        guard (8_000...384_000).contains(audio.sampleRateHz), (1...32).contains(audio.channels),
              audio.durationSeconds.isFinite, audio.durationSeconds > 0,
              audio.bitDepth.map({ (8...32).contains($0) }) ?? true,
              !audio.hasVerifiedAtmos || audio.codec == .eac3
        else { throw DeezerMediaAdmissionError.invalidFacts }
        // Duration corroborates the selection, but cannot identify a master.
        // Unknown catalogue timing remains fail-closed for this experimental gate.
        guard song.duration > 0,
              abs(Double(song.duration) - audio.durationSeconds) <= Double(max(5, song.duration / 30))
        else { throw DeezerMediaAdmissionError.durationMismatch }
        try checkQuality(audio,carrier:carrier,declaredRank:declaredRank,context:expected)
        try Task.checkCancellation()
        guard current() == expected else { throw DeezerMediaAdmissionError.staleContext }
        return DeezerAdmittedMedia(song:song,ticket:ticket,observed:audio,expiresAt:expiry)
    }

    private static func checkQuality(_ a: DeezerObservedAudio, carrier: CatalogueCarrierID,
                                     declaredRank: Int?, context: CatalogueAddonResolutionContext) throws {
        let flac = a.codec == .flac
        let lossy = a.codec == .aac || a.codec == .opus || a.codec == .mp3
        let atmos = a.codec == .eac3 && a.hasVerifiedAtmos
        // FLAC bit depth must come from inspection, not a PCM output format.
        guard !flac || a.bitDepth != nil else { throw DeezerMediaAdmissionError.invalidFacts }
        let hiRes = flac && ((a.bitDepth ?? 0) > 16 || a.sampleRateHz > 48_000)
        let policy = context.policy
        guard flac || lossy || atmos, !hiRes || policy.allowHiRes, !atmos || policy.allowAtmos
        else { throw DeezerMediaAdmissionError.qualityMismatch }

        switch carrier {
        case .youtube:
            guard declaredRank == nil, lossy else { throw DeezerMediaAdmissionError.qualityMismatch }
        case .external(let id):
            switch id.source {
            case .jiosaavn:
                guard declaredRank == nil, (a.codec == .aac || a.codec == .mp3), context.mode != .off
                else { throw DeezerMediaAdmissionError.qualityMismatch }
            case .addon:
                guard context.mode != .off, let ref = AddonPlaybackID.decode(carrier.playbackID),
                      context.enabledKeys.contains(ref.k), let rank = declaredRank,
                      (rank == 5 && atmos) || (rank == 4 && hiRes) ||
                      (rank == 3 && flac && !hiRes) || ((rank == 1 || rank == 2) && lossy)
                else { throw DeezerMediaAdmissionError.qualityMismatch }
            default: throw DeezerMediaAdmissionError.qualityMismatch
            }
        }

        switch context.mode {
        case .cd:
            guard flac, a.bitDepth == 16, a.sampleRateHz == 44_100, a.channels == 2
            else { throw DeezerMediaAdmissionError.qualityMismatch }
        case .lossless:
            guard flac || atmos else { throw DeezerMediaAdmissionError.qualityMismatch }
        case .high, .off:
            guard lossy else { throw DeezerMediaAdmissionError.qualityMismatch }
        case .auto: break
        }
    }
}


/// D5.3C.3B.4: inspect an already-authorized, local native FLAC asset.
/// No download, URLSession, provider access, arbitrary stream fetch or player.
/// Only a bounded prefix and a bounded initial decode are checked; this does
/// not certify the whole file, recording identity or mastering provenance.
enum DeezerLocalMediaInspectionError: Error, Equatable {
    case notLocalRegularFile, sizeOutOfBounds, invalidFLACHeader, inconsistentFormat
    case noDecodedAudio, unsupportedCodec, unsupportedContainer
}

enum DeezerLocalFLACInspector {
    static func observe(_ url: URL) throws -> DeezerObservedAudio {
        try Task.checkCancellation()
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else {
            throw DeezerLocalMediaInspectionError.notLocalRegularFile
        }
        let info = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else {
            throw DeezerLocalMediaInspectionError.notLocalRegularFile
        }
        guard let size = info.fileSize, (43...(256 * 1024 * 1024)).contains(size) else {
            throw DeezerLocalMediaInspectionError.sizeOutOfBounds
        }
        // FLAC STREAMINFO stores the original encoded bit depth; AVAudioFile's
        // processing format can be Float32 even for CD, so never use that.
        let handle = try FileHandle(forReadingFrom:url)
        defer { try? handle.close() }
        let header = try handle.read(upToCount:42) ?? Data()
        let bytes = Array(header)
        guard bytes.count == 42,
              Array(bytes[0..<4]) == [0x66,0x4c,0x61,0x43],
              bytes[4] & 0x7f == 0,
              bytes[5] == 0, bytes[6] == 0, bytes[7] == 34
        else { throw DeezerLocalMediaInspectionError.invalidFLACHeader }
        let minimumBlock = Int(bytes[8]) << 8 | Int(bytes[9])
        let maximumBlock = Int(bytes[10]) << 8 | Int(bytes[11])
        var packed: UInt64 = 0
        for byte in bytes[18..<26] { packed = (packed << 8) | UInt64(byte) }
        let rate = Int((packed >> 44) & 0xfffff)
        let channels = Int((packed >> 41) & 7) + 1
        let bits = Int((packed >> 36) & 31) + 1
        let totalFrames = packed & 0xfffffffff
        guard minimumBlock >= 16, maximumBlock >= minimumBlock,
              (8000...384000).contains(rate), (8...32).contains(bits),
              totalFrames > 0
        else { throw DeezerLocalMediaInspectionError.invalidFLACHeader }

        try Task.checkCancellation()
        // Independent system parser and bounded initial PCM decode. Reject
        // a plausible header if the media cannot actually be opened/read.
        let file = try AVAudioFile(forReading:url)
        let encoded = file.fileFormat
        let processing = file.processingFormat
        guard encoded.streamDescription.pointee.mFormatID == kAudioFormatFLAC,
              encoded.sampleRate == Double(rate), encoded.channelCount == AVAudioChannelCount(channels),
              processing.sampleRate == Double(rate), processing.channelCount == AVAudioChannelCount(channels),
              file.length > 0, UInt64(file.length) == totalFrames
        else { throw DeezerLocalMediaInspectionError.inconsistentFormat }
        let frames = AVAudioFrameCount(min(totalFrames,4096))
        guard let buffer = AVAudioPCMBuffer(pcmFormat:processing,frameCapacity:frames) else {
            throw DeezerLocalMediaInspectionError.noDecodedAudio
        }
        try file.read(into:buffer,frameCount:frames)
        guard buffer.frameLength == frames else { throw DeezerLocalMediaInspectionError.noDecodedAudio }
        try Task.checkCancellation()
        return .init(codec:.flac,sampleRateHz:rate,bitDepth:bits,channels:channels,
                     durationSeconds:Double(totalFrames) / Double(rate),hasVerifiedAtmos:false)
    }
}


/// D5.3C.3B.5: inspect AAC via the native audio file parser and a bounded
/// initial decode. Encoded AAC does not have a source PCM bit depth.
enum DeezerLocalAACInspector {
    static func observe(_ url: URL, expectedFormat: DeezerOwnedAudioFormat? = nil) throws -> DeezerObservedAudio {
        try Task.checkCancellation()
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else {
            throw DeezerLocalMediaInspectionError.notLocalRegularFile
        }
        let info = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else {
            throw DeezerLocalMediaInspectionError.notLocalRegularFile
        }
        guard let size = info.fileSize, (32...(256 * 1024 * 1024)).contains(size) else {
            throw DeezerLocalMediaInspectionError.sizeOutOfBounds
        }
        // The declared transport MIME is not proof of the container. Require
        // the native file parser's actual file type before issuing an exact
        // staged MIME receipt; AAC codec alone cannot distinguish M4A/ADTS.
        if let expectedFormat {
            var opened: AudioFileID?
            let status = AudioFileOpenURL(url as CFURL, .readPermission, 0, &opened)
            guard status == noErr, let opened else {
                throw DeezerLocalMediaInspectionError.unsupportedContainer
            }
            defer { AudioFileClose(opened) }
            var actual: AudioFileTypeID = 0
            var propertySize = UInt32(MemoryLayout<AudioFileTypeID>.size)
            guard AudioFileGetProperty(opened, kAudioFilePropertyFileFormat, &propertySize, &actual) == noErr,
                  propertySize == UInt32(MemoryLayout<AudioFileTypeID>.size) else {
                throw DeezerLocalMediaInspectionError.unsupportedContainer
            }
            switch expectedFormat {
            case .m4a:
                guard actual == kAudioFileM4AType || actual == kAudioFileMPEG4Type else {
                    throw DeezerLocalMediaInspectionError.unsupportedContainer
                }
            case .aac:
                guard actual == kAudioFileAAC_ADTSType else {
                    throw DeezerLocalMediaInspectionError.unsupportedContainer
                }
            case .mp3:
                guard actual == kAudioFileMP3Type else {
                    throw DeezerLocalMediaInspectionError.unsupportedContainer
                }
            default: throw DeezerLocalMediaInspectionError.unsupportedContainer
            }
        }
        let file = try AVAudioFile(forReading:url)
        let encoded = file.fileFormat
        let processing = file.processingFormat
        // Initially admit AAC-LC only; HE-AAC and other variants require
        // their own fixtures before admission. Never infer codec by suffix.
        let codec: DeezerObservedCodec = expectedFormat == .mp3 ? .mp3 : .aac
        let expectedCodec = codec == .mp3 ? kAudioFormatMPEGLayer3 : kAudioFormatMPEG4AAC
        guard encoded.streamDescription.pointee.mFormatID == expectedCodec else {
            throw DeezerLocalMediaInspectionError.unsupportedCodec
        }
        let rate = encoded.sampleRate
        let channels = encoded.channelCount
        let length = file.length
        guard rate.isFinite, (8000...192000).contains(rate), rate.rounded() == rate,
              (1...8).contains(channels), processing.sampleRate == rate,
              processing.channelCount == channels, length > 0 else {
            throw DeezerLocalMediaInspectionError.inconsistentFormat
        }
        let frames = AVAudioFrameCount(min(length,4096))
        guard let buffer = AVAudioPCMBuffer(pcmFormat:processing,frameCapacity:frames) else {
            throw DeezerLocalMediaInspectionError.noDecodedAudio
        }
        try file.read(into:buffer,frameCount:frames)
        guard buffer.frameLength == frames else { throw DeezerLocalMediaInspectionError.noDecodedAudio }
        try Task.checkCancellation()
        return .init(codec:codec,sampleRateHz:Int(rate),bitDepth:nil,channels:Int(channels),
                     durationSeconds:Double(length) / rate,hasVerifiedAtmos:false)
    }
}


/// D5.3C.3B.6: native local CAF/Opus observation. This is deliberately
/// not a claim that AVAudioFile supports Ogg or WebM on every Apple OS.
/// Do not remux, transcode, infer quality from a URL, or invoke the player.
enum DeezerLocalOpusInspector {
    static func observe(_ url: URL) throws -> DeezerObservedAudio {
        try Task.checkCancellation()
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else {
            throw DeezerLocalMediaInspectionError.notLocalRegularFile
        }
        let info = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else {
            throw DeezerLocalMediaInspectionError.notLocalRegularFile
        }
        guard let size = info.fileSize, (32...(256 * 1024 * 1024)).contains(size) else {
            throw DeezerLocalMediaInspectionError.sizeOutOfBounds
        }
        let handle = try FileHandle(forReadingFrom:url)
        defer { try? handle.close() }
        let signature = try handle.read(upToCount:8) ?? Data()
        guard signature == Data([0x63,0x61,0x66,0x66,0,1,0,0]) else {
            throw DeezerLocalMediaInspectionError.unsupportedContainer
        }
        let file = try AVAudioFile(forReading:url)
        let encoded = file.fileFormat
        let processing = file.processingFormat
        guard encoded.streamDescription.pointee.mFormatID == kAudioFormatOpus else {
            throw DeezerLocalMediaInspectionError.unsupportedCodec
        }
        let rate = encoded.sampleRate
        let channels = encoded.channelCount
        let length = file.length
        guard rate.isFinite, rate == 48000,
              (1...8).contains(channels), processing.sampleRate == rate,
              processing.channelCount == channels, length > 0 else {
            throw DeezerLocalMediaInspectionError.inconsistentFormat
        }
        let frames = AVAudioFrameCount(min(length,4096))
        guard let buffer = AVAudioPCMBuffer(pcmFormat:processing,frameCapacity:frames) else {
            throw DeezerLocalMediaInspectionError.noDecodedAudio
        }
        try file.read(into:buffer,frameCount:frames)
        guard buffer.frameLength == frames else { throw DeezerLocalMediaInspectionError.noDecodedAudio }
        try Task.checkCancellation()
        return .init(codec:.opus,sampleRateHz:Int(rate),bitDepth:nil,channels:Int(channels),
                     durationSeconds:Double(length) / rate,hasVerifiedAtmos:false)
    }
}


/// D5.3C.3B.7: demux evidence is deliberately NOT DeezerObservedAudio.
/// MediaProbe discovers streams but does not guarantee a decoded initial
/// buffer, FLAC source bit depth or exact playable duration.
struct DeezerDemuxTrackFacts: Sendable, Equatable {
    let index: Int
    let codec: String
    let sampleRateHz: Int
    let channels: Int
    let isJOCProfile: Bool
}

enum DeezerDemuxEvidenceError: Error, Equatable {
    case ambiguousAudio, unsupportedContainer, unsupportedCodec, invalidFacts, conflictingObservation
}

struct DeezerDemuxEvidence: Sendable, Equatable {
    let container: String
    let codec: DeezerObservedCodec
    let sampleRateHz: Int
    let channels: Int
    let durationSeconds: Double
    let hasJOCProfile: Bool

    fileprivate init(container: String, codec: DeezerObservedCodec, sampleRateHz: Int,
                     channels: Int, durationSeconds: Double, hasJOCProfile: Bool) {
        self.container = container
        self.codec = codec
        self.sampleRateHz = sampleRateHz
        self.channels = channels
        self.durationSeconds = durationSeconds
        self.hasJOCProfile = hasJOCProfile
    }
}

enum DeezerEngineDemuxPolicy {
    /// The pinned engine exposes FFmpeg format names, codec IDs by name,
    /// sample rate/channel count and detected profile. No invented bit depth.
    static func project(container: String, duration: Double,
                        tracks: [DeezerDemuxTrackFacts]) throws -> DeezerDemuxEvidence {
        guard tracks.count == 1, let t = tracks.first else {
            throw DeezerDemuxEvidenceError.ambiguousAudio
        }
        guard t.index >= 0, (8000...384000).contains(t.sampleRateHz),
              (1...32).contains(t.channels), duration.isFinite, duration > 0,
              duration <= 24 * 3600 else { throw DeezerDemuxEvidenceError.invalidFacts }
        let format = container.lowercased()
        let codec: DeezerObservedCodec
        switch (format, t.codec) {
        case ("matroska,webm","opus"), ("ogg","opus"), ("caf","opus"):
            codec = .opus
        case ("mov,mp4,m4a,3gp,3g2,mj2","aac"), ("aac","aac"):
            codec = .aac
        case ("eac3","eac3"), ("mov,mp4,m4a,3gp,3g2,mj2","eac3"):
            codec = .eac3
        case ("flac","flac"): codec = .flac
        case ("matroska,webm",_), ("ogg",_), ("caf",_), ("mov,mp4,m4a,3gp,3g2,mj2",_),
             ("aac",_), ("eac3",_), ("flac",_):
            throw DeezerDemuxEvidenceError.unsupportedCodec
        default: throw DeezerDemuxEvidenceError.unsupportedContainer
        }
        guard !t.isJOCProfile || codec == .eac3,
              codec != .opus || t.sampleRateHz == 48000 else {
            throw DeezerDemuxEvidenceError.invalidFacts
        }
        return .init(container:format,codec:codec,sampleRateHz:t.sampleRateHz,
                     channels:t.channels,durationSeconds:duration,hasJOCProfile:t.isJOCProfile)
    }

    /// Local decode evidence is required, not merely an accepted MIME or
    /// successful demux. Float32 PCM has four bytes per channel per frame.
    static func observedOpus(_ evidence: DeezerDemuxEvidence,
                            decodedPCMBytes: Int) throws -> DeezerObservedAudio {
        guard evidence.codec == .opus, evidence.sampleRateHz == 48_000,
              ["matroska,webm","ogg"].contains(evidence.container),
              (1...32).contains(evidence.channels) else {
            throw DeezerLocalMediaInspectionError.inconsistentFormat
        }
        let stride = evidence.channels * 4
        guard decodedPCMBytes > 0, decodedPCMBytes <= 1_048_576,
              decodedPCMBytes % stride == 0,
              (120...8_192).contains(decodedPCMBytes / stride) else {
            throw DeezerLocalMediaInspectionError.noDecodedAudio
        }
        return .init(codec:.opus,sampleRateHz:evidence.sampleRateHz,bitDepth:nil,
            channels:evidence.channels,durationSeconds:evidence.durationSeconds,
            hasVerifiedAtmos:false)
    }

    /// Optional corroboration of independently observed decoded facts. Never
    /// upgrade Atmos, infer bit depth or manufacture observations from demux.
    static func corroborate(_ demux: DeezerDemuxEvidence,
                            observed: DeezerObservedAudio) throws -> DeezerObservedAudio {
        guard demux.codec == observed.codec, demux.sampleRateHz == observed.sampleRateHz,
              demux.channels == observed.channels, observed.durationSeconds.isFinite,
              abs(demux.durationSeconds - observed.durationSeconds) <= 1,
              !observed.hasVerifiedAtmos || demux.hasJOCProfile else {
            throw DeezerDemuxEvidenceError.conflictingObservation
        }
        return observed
    }
}

#if canImport(ApoloEngine)
/// Actual app-target adapter to the existing pinned engine. Only called for
/// an already-authorized, immutable app-owned local file. Not an access
/// policy for arbitrary user paths or remote URLs; no player or queue calls.
/// Standalone labs test projection; full target build validates this bridge.
enum DeezerEngineLocalDemux {
    static func inspect(_ url: URL) throws -> DeezerDemuxEvidence {
        try Task.checkCancellation()
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else {
            throw DeezerLocalMediaInspectionError.notLocalRegularFile
        }
        let info = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else {
            throw DeezerLocalMediaInspectionError.notLocalRegularFile
        }
        guard let size = info.fileSize, (32...(256 * 1024 * 1024)).contains(size) else {
            throw DeezerLocalMediaInspectionError.sizeOutOfBounds
        }
        // Restrict entry to native Ogg and EBML containers, not playlist
        // files or arbitrary input formats. The result remains demux-only.
        let handle = try FileHandle(forReadingFrom:url)
        defer { try? handle.close() }
        let magic = try handle.read(upToCount:4) ?? Data()
        guard magic == Data([0x4f,0x67,0x67,0x53]) || magic == Data([0x1a,0x45,0xdf,0xa3])
        else { throw DeezerDemuxEvidenceError.unsupportedContainer }
        let media = try MediaProbe.probe(url:url)
        try Task.checkCancellation()
        return try DeezerEngineDemuxPolicy.project(container:media.container,duration:media.duration,
            tracks:media.audioTracks.map {
                .init(index:$0.index,codec:$0.codec,sampleRateHz:$0.sampleRate,
                      channels:$0.channels,isJOCProfile:$0.isAtmos)
            })
    }
}
#endif


/// D5.3C.3B.8: selection lifetime shared by the experimental app composition.
/// A new selection (even the same canonical ID) invalidates prior work.
/// It never mutates the existing player, queue, library or gapless state.
@MainActor
final class DeezerPlaybackSelectionState {
    private var catalogueID = ""
    private var generation = UUID()

    func begin(_ song: SongItem) throws {
        invalidate()
        try Task.checkCancellation()
        guard let id = DeezerPlaybackBoundary.trackID(song.videoId),
              DeezerPlaybackBoundary.route(playbackID:song.videoId,catalogueID:song.catalogID) == .catalogueTrack(id),
              song.contentKind == nil || song.contentKind == .music,
              song.recordingPreference != .musicVideo, song.isVideo != true else {
            throw DeezerIndependentPreparationError.invalidSelection
        }
        catalogueID = song.videoId
    }

    func invalidate() {
        catalogueID = ""
        generation = UUID()
    }

    func snapshot(revision: UInt64, enabledKeys: Set<String>, mode: MusicQualityMode,
                  preferHiRes: Bool, preferAtmos: Bool) -> CatalogueAddonResolutionContext {
        .init(catalogueID:catalogueID,selectionGeneration:generation,
              configurationRevision:revision,enabledKeys:enabledKeys,mode:mode,
              preferHiRes:preferHiRes,preferAtmos:preferAtmos)
    }
}

#if canImport(ApoloEngine)
/// Real app-target settings and installed-addon bridge. No default caller.
/// The Deezer provider authorization gate remains closed. This adapter does
/// not confer permission to retrieve media from a third party.
@MainActor
final class DeezerAppAudioSelection {
    private let state = DeezerPlaybackSelectionState()
    private let downloadAllowsLossless: Bool?

    init(downloadAllowsLossless: Bool? = nil) {
        self.downloadAllowsLossless = downloadAllowsLossless
    }

    func begin(_ song: SongItem) throws -> CatalogueAddonResolutionContext {
        try state.begin(song)
        return current()
    }

    func invalidate() { state.invalidate() }

    func current() -> CatalogueAddonResolutionContext {
        let settings = SettingsStore.shared
        let store = MusicAddonsStore.shared
        let keys = Set(store.enabledStremioInstallations.filter {
            !MusicAddonsStore.isSample($0) && $0.manifest.capabilities.contains(.stream)
        }.map(\.key))
        if let allowLossless = downloadAllowsLossless {
            let lossless = allowLossless && settings.losslessDownloads
            return state.snapshot(revision:store.configurationRevision,enabledKeys:keys,
                mode:lossless ? .lossless : .high,
                preferHiRes:lossless && settings.downloadPreferHiRes,preferAtmos:false)
        }
        return state.snapshot(revision:store.configurationRevision,enabledKeys:keys,
            mode:settings.activeStreamingMode,preferHiRes:settings.activeStreamingPreferHiRes,
            preferAtmos:settings.preferAtmos)
    }

    /// Actual app-side selection composition. Source adapters are supplied
    /// by an authorized caller, never synthesized from untrusted URLs.
    func selectOwned(
        _ song: SongItem, loader: DeezerRecordingEvidenceLoader,
        expected: CatalogueAddonResolutionContext,
        ownsSelection: @MainActor () -> Bool,
        searchApolloTube: @MainActor (String, Int) async throws -> [SearchSection],
        searchJioSaavn: @MainActor (String, Int) async throws -> [MusicCatalogTrack],
        searchAddon: @MainActor (String, String, Int) async throws -> [AddonTrack],
        resolveIndependent: @MainActor (CatalogueCarrierID) async throws -> PlaybackResult
    ) async throws -> DeezerOwnedAudioHandoff {
        try Task.checkCancellation()
        let transportScope = DeezerSourceTransportScope.configuredProduction(enabledKeys:expected.enabledKeys)
        // Metadata availability does not grant rights to an audio host.
        guard DeezerNativeTransport.sharedCatalogue != nil,
              !transportScope.approvedHostsBySource.isEmpty else { throw CatalogError.unsupported }
        guard ownsSelection(), current() == expected else { throw CatalogueAddonResolutionError.staleContext }
        return try await DeezerIndependentAudioPreparation(loader:loader).selectOwnedFromProviders(
            selected:song,expected:expected,current:{
                if !ownsSelection() { self.invalidate() }
                return self.current()
            },now:{ Date() },
            allowedSources:Set(transportScope.approvedHostsBySource.filter { !$0.value.isEmpty }.keys),
            searchApolloTube:searchApolloTube,searchJioSaavn:searchJioSaavn,searchAddon:searchAddon,
            resolveIndependent:resolveIndependent,resolveAddon:{ try await self.resolveSelectedAddon($0) },
            acquire:{ source,descriptor in
                try await transportScope.acquire(source:source,descriptor:descriptor)
            })
    }

    private func prepareLive(song: SongItem, preparation: DeezerIndependentAudioPreparation,
                             context: CatalogueAddonResolutionContext, scope: DeezerSourceTransportScope,
                             owns: @MainActor () -> Bool,
                             resolveIndependent: @MainActor (CatalogueCarrierID, SongItem) async throws -> PlaybackResult
    ) async throws -> DeezerPreparedAudioSelection {
        try Task.checkCancellation()
        guard owns(), current() == context else { throw CancellationError() }
        @MainActor func searchTube(_ query: String, _ limit: Int) async throws -> [SearchSection] {
            guard owns() else { throw CancellationError() }
            let response = try await InnerTubeClient.apolloShared.search(query:query,client:.webRemix)
            try Task.checkCancellation()
            guard owns() else { throw CancellationError() }
            let sections = SearchParser.parseSearchResults(from:response.value)
            let songs = sections.flatMap(\.items).filter { if case .song = $0 { return true }; return false }
            return [SearchSection(title:"Songs",items:Array(songs.prefix(limit)))]
        }
        @MainActor func searchJio(_ query: String, _ limit: Int) async throws -> [MusicCatalogTrack] {
            guard owns() else { throw CancellationError() }
            let rows = try await JioSaavnClient().search(query:query,limit:limit)
            guard owns() else { throw CancellationError() }
            return rows
        }
        @MainActor func searchInstalled(_ key: String, _ query: String, _ limit: Int) async throws -> [AddonTrack] {
            guard owns(), self.current() == context,
                  context.enabledKeys.contains(key),
                  let installation = MusicAddonsStore.shared.installation(key:key),
                  installation.runtimeConfigurationRevision == context.configurationRevision else {
                throw CatalogueAddonResolutionError.staleContext
            }
            let rows = try await MusicAddonClient(installation:installation).search(query,limit:limit)
            guard owns(), self.current() == context else { throw CatalogueAddonResolutionError.staleContext }
            return rows
        }
        return try await preparation.selectPreparedFromProviders(
            selected:song,expected:context,current:{
                if !owns() { self.invalidate() }
                return self.current()
            },now:{ Date() },
            allowedSources:Set(scope.approvedHostsBySource.filter { !$0.value.isEmpty }.keys),
            searchApolloTube:searchTube,searchJioSaavn:searchJio,searchAddon:searchInstalled,
            resolveAddon:{ try await self.resolveSelectedAddon($0) })
    }

    /// Explicit offline request, independent of the current playback queue.
    /// The separate offline scope is a permission to retain bytes, not just stream.
    static func downloadSelected(_ song: SongItem, allowLossless: Bool, confirmedLarge: Bool,
        owns: @MainActor () -> Bool,
        destination: @MainActor (String) async throws -> URL,
        resolveIndependent: @MainActor (CatalogueCarrierID, SongItem) async throws -> PlaybackResult
    ) async throws -> URL {
        let selection = DeezerAppAudioSelection(downloadAllowsLossless:allowLossless)
        let context = try selection.begin(song)
        defer { selection.invalidate() }
        guard DeezerNativeTransportPolicy.permitsRecordingEvidence(DeezerNativeTransport.activeEndpoints),
              let catalogue = DeezerNativeTransport.sharedCatalogue else {
            throw DeezerPlaybackConfigurationError.metadataScopeUnavailable
        }
        let scope = DeezerSourceTransportScope.configuredOfflineProduction(enabledKeys:context.enabledKeys)
        guard try DeezerIndependentAudioPreparation.orderedSources(context).contains(where:{
            scope.approvedHostsBySource[$0]?.isEmpty == false
        }) else { throw DeezerPlaybackConfigurationError.noSourceForSelectedQuality }
        @MainActor func activeContext() -> CatalogueAddonResolutionContext {
            if !owns() { selection.invalidate() }
            return selection.current()
        }
        let preparation = DeezerIndependentAudioPreparation(loader:.init(catalogue:catalogue))
        let prepared = try await selection.prepareLive(song:song,preparation:preparation,
            context:context,scope:scope,owns:owns,resolveIndependent:resolveIndependent)
        let handoff = try await preparation.consumePreparedOwned(prepared,selected:song,
            expected:context,current:activeContext,now:{ Date() },
            resolveIndependent:{ try await resolveIndependent($0,song) },
            acquire:{ source,descriptor in
                try await scope.acquire(source:source,descriptor:descriptor,
                    unconfirmedLimit:confirmedLarge ? nil : 60 * 1024 * 1024)
            })
        guard owns(), activeContext() == context,
              let ext = handoff.stagedFileExtension else { throw CancellationError() }
        let url = try await destination(ext)
        guard owns(), activeContext() == context else { throw CancellationError() }
        try handoff.persistOffline(to:url,current:context,now:Date(),confirmedLarge:confirmedLarge)
        return url
    }

    /// Offline playback is a local, previously persisted recording; no provider
    /// lookup or fresh stream permission is required. The queue must still own it.
    static func playDownloaded(requestedID: String, url: URL,
                               intentGeneration: Int) async throws -> PlaybackResult {
        let now = NowPlaying.shared
        guard now.queueSongs.indices.contains(now.queueIndex),
              now.playbackGeneration == intentGeneration,
              now.videoId == requestedID else { throw CancellationError() }
        let song = now.queueSongs[now.queueIndex]
        guard song.videoId == requestedID, song.catalogID == requestedID else {
            throw DeezerIndependentPreparationError.invalidSelection
        }
        let selection = DeezerAppAudioSelection()
        let context = try selection.begin(song)
        defer { selection.invalidate() }
        let asset = try await DeezerOwnedPlaybackAsset.downloaded(song:song,url:url,current:context,now:Date())
        guard !Task.isCancelled, now.playbackGeneration == intentGeneration,
              now.videoId == requestedID, selection.current() == context else { throw CancellationError() }
        try await PlayerController.shared.playCatalogueAsset(asset,current:context,intentGeneration:intentGeneration)
        guard !Task.isCancelled, now.playbackGeneration == intentGeneration,
              now.videoId == requestedID, let activeURL = now.currentStreamURL else { throw CancellationError() }
        now.currentSourceName = "Downloaded"
        now.updateVideoAvailability()
        let result = PlaybackResult(streamUrl:activeURL,itag:0,mimeType:asset.mimeType,bitrate:0,
            audioQuality:"local",videoId:song.videoId,title:song.title,author:song.artistNamesDisplay,
            duration:song.duration,expiresInSeconds:0,clientName:"local",musicVideoType:nil,
            hasVideoContent:false,muxedStreamUrl:nil,loudnessDb:nil)
        now.currentResult = result
        return result
    }

    /// Normal queue entry: a provider may be queried only after its exact
    /// source scope is explicitly approved. No raw carrier is inserted into
    /// the queue, cache or player. The owned asset is retained by the renderer.
    static func playSelected(requestedID: String, intentGeneration: Int,
        resolveIndependent: @MainActor (CatalogueCarrierID, SongItem) async throws -> PlaybackResult
    ) async throws -> PlaybackResult {
        let now = NowPlaying.shared
        guard now.queueSongs.indices.contains(now.queueIndex),
              now.playbackGeneration == intentGeneration else { throw CancellationError() }
        guard DeezerNativeTransportPolicy.permitsRecordingEvidence(DeezerNativeTransport.activeEndpoints),
              let catalogue = DeezerNativeTransport.sharedCatalogue else {
            Log.player.error("DEEZER_AUDIO unavailable reason=metadata_scope_not_enabled gen=\(intentGeneration)")
            throw DeezerPlaybackConfigurationError.metadataScopeUnavailable
        }
        let song = now.queueSongs[now.queueIndex]
        guard song.catalogID == requestedID,
              let intent = DeezerQueuePlaybackIntent(requestedID:requestedID,
                activeID:now.videoId,selectedID:song.videoId,selectedCatalogueID:song.catalogID,
                generation:intentGeneration,index:now.queueIndex) else {
            throw DeezerIndependentPreparationError.invalidSelection
        }
        @MainActor func owns() -> Bool {
            guard !Task.isCancelled, now.queueSongs.indices.contains(now.queueIndex) else { return false }
            let selected = now.queueSongs[now.queueIndex]
            return intent.owns(activeID:now.videoId,selectedID:selected.videoId,
                selectedCatalogueID:selected.catalogID,generation:now.playbackGeneration,index:now.queueIndex)
        }
        guard owns() else { throw CancellationError() }
        let selection = DeezerAppAudioSelection()
        let context = try selection.begin(song)
        defer { selection.invalidate() }
        let scope = DeezerSourceTransportScope.configuredProduction(enabledKeys:context.enabledKeys)
        let ordered = try DeezerIndependentAudioPreparation.orderedSources(context)
        guard ordered.contains(where:{ scope.approvedHostsBySource[$0]?.isEmpty == false }) else {
            Log.player.error("DEEZER_AUDIO unavailable reason=no_approved_source_for_quality gen=\(intentGeneration)")
            throw DeezerPlaybackConfigurationError.noSourceForSelectedQuality
        }
        let direct = DeezerSourceTransportScope.configuredDirectProduction(enabledKeys:context.enabledKeys)
        let selectionScope = (context.mode == .off || context.mode == .high) ? direct : scope
        guard ordered.contains(where:{ selectionScope.approvedHostsBySource[$0]?.isEmpty == false }) else {
            Log.player.error("DEEZER_AUDIO unavailable reason=no_direct_transport_contract gen=\(intentGeneration)")
            throw DeezerPlaybackConfigurationError.noSourceForSelectedQuality
        }
        @MainActor func activeContext() -> CatalogueAddonResolutionContext {
            if !owns() { selection.invalidate() }
            return selection.current()
        }
        let preparation = DeezerIndependentAudioPreparation(loader:.init(catalogue:catalogue))
        let prepared = try await selection.prepareLive(song: song, preparation: preparation,
            context: context, scope: selectionScope, owns: owns, resolveIndependent: resolveIndependent)
        guard owns(), selection.current() == context else { throw CancellationError() }
        if prepared.usesStandardStreaming {
            guard direct.approvedHostsBySource[prepared.selectedSource]?.isEmpty == false else {
                Log.player.error("DEEZER_AUDIO unavailable reason=no_direct_transport_contract gen=\(intentGeneration)")
                throw DeezerPlaybackConfigurationError.noSourceForSelectedQuality
            }
            let candidate = try await prepared.prepareStreamingCandidate(scope:direct,
                current:activeContext,now:{ Date() },resolveIndependent:{ try await resolveIndependent($0,song) })
            guard owns(), selection.current() == context else { throw CancellationError() }
            try await PlayerController.shared.playStreamingCatalogue(candidate,current:context,intentGeneration:intentGeneration)
            guard owns(), selection.current() == context,
                  let url = now.currentStreamURL else { throw CancellationError() }
            // Transient canonical receipt; provider declaration is not a verified quality label.
            return PlaybackResult(streamUrl:url,itag:0,mimeType:candidate.mimeType,bitrate:0,
                audioQuality:"standard",videoId:song.videoId,title:song.title,author:song.artistNamesDisplay,
                duration:song.duration,expiresInSeconds:0,clientName:"deezer-streaming",
                musicVideoType:nil,hasVideoContent:false,muxedStreamUrl:nil,loudnessDb:nil)
        }
        // Reuse the exact prepared recording/offer for the temporary strict
        // quality route; never repeat discovery or downgrade the chosen tier.
        let handoff = try await preparation.consumePreparedOwned(prepared,selected:song,
            expected:context,current:activeContext,now:{ Date() },
            resolveIndependent:{ try await resolveIndependent($0,song) },acquire:{ source,descriptor in
                try await scope.acquire(source:source,descriptor:descriptor)
            })
        guard owns(), selection.current() == context else { throw CancellationError() }
        let observed = handoff.admission.observed
        guard let mimeType = handoff.stagedMIMEType else { throw DeezerOwnedAudioError.alreadyConsumed }
        try await PlayerController.shared.playOwnedCatalogue(handoff,current:context,intentGeneration:intentGeneration)
        guard owns(), selection.current() == context,
              let url = now.currentStreamURL else { throw CancellationError() }
        let lossless = observed.codec == .flac
        // This result is a transient local-renderer receipt, not a carrier
        // URL or cache entry; canonical queue identity is never replaced.
        return PlaybackResult(streamUrl:url,itag:0,mimeType:mimeType,bitrate:0,
            audioQuality:lossless ? "lossless" : "standard",videoId:song.videoId,
            title:song.title,author:song.artistNamesDisplay,duration:song.duration,
            expiresInSeconds:0,clientName:"deezer-admitted",
            musicVideoType:nil,hasVideoContent:false,muxedStreamUrl:nil,loudnessDb:nil)
    }

    /// Actual app-side composition of the selected canonical row with one
    /// eligible addon track. Keep the existing authorization gate closed.
    /// No UI/player caller and no new provider search or transport.
    func prepareSelectedAddon(
        _ song: SongItem, track: AddonTrack, loader: DeezerRecordingEvidenceLoader,
        expected: CatalogueAddonResolutionContext
    ) async throws -> DeezerPreparedCarrierHandoff {
        try Task.checkCancellation()
        guard DeezerCataloguePolicy.allowsLiveAccess(to:.trackDetail) else {
            throw CatalogError.unsupported
        }
        guard current() == expected else { throw CatalogueAddonResolutionError.staleContext }
        let preparation = DeezerIndependentAudioPreparation(loader:loader)
        return try await preparation.prepareAddon(selected:song,track:track,
            expected:expected,current:{ self.current() },now:{ Date() },
            exchange:{ try await self.resolveSelectedAddon($0) })
    }

    /// Resolve only the exact already-selected installation and track. No
    /// addon discovery, fallback, credentials, stream decryption, playback
    /// or new network implementation. Existing client is not called while
    /// catalogue access is disabled; actual provider permission is separate.
    func resolveSelectedAddon(_ ticket: CatalogueAddonResolutionTicket) async throws -> CatalogueAddonResolutionReceipt {
        try Task.checkCancellation()
        guard DeezerNativeTransport.sharedCatalogue != nil,
              DeezerSourceTransportScope.configuredProduction(enabledKeys:ticket.context.enabledKeys)
                  .approvedHostsBySource[.addon(ticket.ref.k)]?.isEmpty == false else {
            throw CatalogError.unsupported
        }
        guard current() == ticket.context, ticket.context.mode != .off,
              ticket.context.enabledKeys.contains(ticket.ref.k),
              let installation = MusicAddonsStore.shared.installation(key:ticket.ref.k),
              installation.runtimeConfigurationRevision == ticket.context.configurationRevision,
              installation.manifest.protocolKind == .stremio,
              installation.manifest.capabilities.contains(.stream),
              !MusicAddonsStore.isSample(installation) else {
            throw CatalogueAddonResolutionError.staleContext
        }
        let client = try MusicAddonClient(installation:installation)
        let stream = try await client.resolveStream(type:ticket.ref.t,id:ticket.ref.i,
            preferAtmos:ticket.allowAtmos,quality:ticket.requestedQuality,
            allowHiRes:ticket.allowHiRes,requireLossless:ticket.requireLossless)
        try Task.checkCancellation()
        guard current() == ticket.context else {
            throw CatalogueAddonResolutionError.staleContext
        }
        return .init(attemptID:ticket.attemptID,ref:ticket.ref,stream:stream)
    }
}
#endif


/// D5.3C.3B.9: keep the exact provisional addon offer and accepted media
/// observation together. This is transient, not a persistent audio URL or
/// proof that two HTTP responses contain identical bytes. A trusted future
/// inspector must inspect the actual authorized media used by its consumer.
enum DeezerBoundStreamError: Error, Equatable {
    case invalidStream, alreadyConsumed
}

@MainActor
final class DeezerInspectedAddonOffer {
    let admission: DeezerAdmittedMedia
    private var stream: AddonStream?

    fileprivate init(admission: DeezerAdmittedMedia, stream: AddonStream) {
        self.admission = admission
        self.stream = stream
    }

    /// A single synchronous handoff after revalidating the current selection
    /// and short expiry. No engine call, prefetch, network request or cache
    /// write here. Future playback consumer must retain its own cancellation
    /// and byte/transport identity guarantees across asynchronous operations.
    func consume<T>(current: CatalogueAddonResolutionContext, now: Date,
                    _ body: @MainActor (SongItem, AddonStream, DeezerObservedAudio) throws -> T) throws -> T {
        guard let stream else { throw DeezerBoundStreamError.alreadyConsumed }
        // Even failed consumers may not retry a previously resolved offer.
        self.stream = nil
        try admission.revalidate(current:current,now:now)
        guard stream.isFresh(at:now), !stream.isEncrypted else {
            throw DeezerBoundStreamError.invalidStream
        }
        return try body(admission.catalogueSong,stream,admission.observed)
    }
}

extension DeezerMediaAdmission {
    /// Inspect the resolved stream from the same attempt rather than asking
    /// an independent resolver to pick a second URL. The injected inspector
    /// still owns authorization, safe transport and actual media evidence.
    static func inspectResolvedAddon(
        _ prepared: DeezerPreparedCarrierHandoff,
        current: @MainActor () -> CatalogueAddonResolutionContext,
        now: @MainActor () -> Date,
        probe: @MainActor (DeezerMediaProbeTicket, AddonStream) async throws -> DeezerMediaProbeReceipt
    ) async throws -> DeezerInspectedAddonOffer {
        let source = prepared.resolvedStream
        guard case .url = source.kind, !source.isEncrypted else {
            throw DeezerBoundStreamError.invalidStream
        }
        let admission = try await inspect(prepared,current:current,now:now) { ticket in
            try await probe(ticket,source)
        }
        try admission.revalidate(current:current(),now:now())
        return .init(admission:admission,stream:source)
    }
}


/// D5.3C.3B.10: bind one already-authorized ApolloTube playback result
/// to the exact matched audio carrier. The existing resolver is not called
/// here. URLs and MIME declarations are provisional, not decoded evidence.
enum DeezerApolloTubeOfferError: Error, Equatable {
    case wrongCarrier, invalidResult, inconsistentCodec
}

/// Validated provider declaration, not decoded media evidence.
fileprivate struct DeezerResolvedIndependentDescriptor {
    let result: PlaybackResult
    let expectedCodec: DeezerObservedCodec
    let expiresAt: Date?
}

@MainActor
final class DeezerInspectedIndependentOffer {
    let admission: DeezerAdmittedMedia
    private var result: PlaybackResult?

    fileprivate init(admission: DeezerAdmittedMedia, result: PlaybackResult) {
        self.admission = admission
        self.result = result
    }

    func consume<T>(current: CatalogueAddonResolutionContext, now: Date,
                    _ body: @MainActor (SongItem, PlaybackResult, DeezerObservedAudio) throws -> T) throws -> T {
        guard let result else { throw DeezerBoundStreamError.alreadyConsumed }
        self.result = nil
        try admission.revalidate(current:current,now:now)
        return try body(admission.catalogueSong,result,admission.observed)
    }
}

extension DeezerMediaAdmission {
    /// An injected, authorized resolver must return a fresh result for the
    /// matched carrier. Its lifetime is conservatively measured from before
    /// the resolver await. No cache publication or automatic fallback.
    fileprivate static func resolveApolloTubeDescriptor(
        _ prepared: DeezerIndependentCandidateHandoff,
        current: @MainActor () -> CatalogueAddonResolutionContext,
        now: @MainActor () -> Date,
        resolve: @MainActor (String) async throws -> PlaybackResult
    ) async throws -> DeezerResolvedIndependentDescriptor {
        try Task.checkCancellation()
        guard current() == prepared.context else { throw DeezerMediaAdmissionError.staleContext }
        guard case .youtube(let id) = prepared.carrier.carrierID,
              !prepared.context.mode.prefersLossless, !prepared.context.policy.allowAtmos else {
            throw DeezerApolloTubeOfferError.wrongCarrier
        }
        let started = now()
        guard started.timeIntervalSinceReferenceDate.isFinite else { throw DeezerMediaAdmissionError.expired }
        let result = try await resolve(id)
        try Task.checkCancellation()
        guard current() == prepared.context else { throw DeezerMediaAdmissionError.staleContext }
        guard result.videoId == id else { throw DeezerApolloTubeOfferError.wrongCarrier }
        guard result.musicVideoType == "MUSIC_VIDEO_TYPE_ATV", !result.hasRealVideo,
              result.addonConfigurationRevision == nil, result.itag > 0, result.bitrate > 0,
              (1...86400).contains(result.expiresInSeconds),
              let url = URLComponents(string:result.streamUrl),
              url.scheme == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.fragment == nil else {
            throw DeezerApolloTubeOfferError.invalidResult
        }
        if let duration = result.duration {
            guard duration > 0, prepared.catalogueSong.duration > 0,
                  abs(Double(duration) - Double(prepared.catalogueSong.duration)) <= Double(max(5,prepared.catalogueSong.duration / 30))
            else { throw DeezerApolloTubeOfferError.invalidResult }
        }
        let mime = result.mimeType.split(separator:";",maxSplits:1).first?
            .trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        let expectedCodec: DeezerObservedCodec
        switch mime {
        case "audio/mp4": expectedCodec = .aac
        case "audio/webm": expectedCodec = .opus
        default: throw DeezerApolloTubeOfferError.invalidResult
        }
        let expiry = started.addingTimeInterval(Double(result.expiresInSeconds))
        let end = now()
        guard end.timeIntervalSinceReferenceDate.isFinite, end >= started, end < expiry else {
            throw DeezerMediaAdmissionError.expired
        }
        return .init(result:result,expectedCodec:expectedCodec,expiresAt:expiry)
    }

    static func inspectResolvedApolloTube(
        _ prepared: DeezerIndependentCandidateHandoff,
        current: @MainActor () -> CatalogueAddonResolutionContext,
        now: @MainActor () -> Date,
        resolve: @MainActor (String) async throws -> PlaybackResult,
        probe: @MainActor (DeezerMediaProbeTicket, PlaybackResult) async throws -> DeezerMediaProbeReceipt
    ) async throws -> DeezerInspectedIndependentOffer {
        let resolved = try await resolveApolloTubeDescriptor(prepared,current:current,now:now,resolve:resolve)
        let result = resolved.result
        let expiry = resolved.expiresAt
        let expectedCodec = resolved.expectedCodec
        let admission = try await inspect(song:prepared.catalogueSong,carrier:prepared.carrier.carrierID,
            attempt:prepared.attemptID,expected:prepared.context,declaredRank:nil,
            sourceExpiry:expiry,current:current,now:now) { ticket in
                let receipt = try await probe(ticket,result)
                guard receipt.observed.codec == expectedCodec else {
                    throw DeezerApolloTubeOfferError.inconsistentCodec
                }
                return receipt
            }
        try admission.revalidate(current:current(),now:now())
        return .init(admission:admission,result:result)
    }
}


/// D5.3C.3B.11: consume an existing, authorized JioSaavn PlaybackResult.
/// No provider access, decryption, credential handling, stream acquisition
/// or fallback is implemented. Zero expiry means unknown, not infinite.
enum DeezerJioSaavnOfferError: Error, Equatable {
    case wrongCarrier, invalidResult
}

extension DeezerMediaAdmission {
    fileprivate static func resolveJioSaavnDescriptor(
        _ prepared: DeezerIndependentCandidateHandoff,
        current: @MainActor () -> CatalogueAddonResolutionContext,
        now: @MainActor () -> Date,
        permitsStreamingMP3: Bool = false,
        resolve: @MainActor (MusicCatalogID) async throws -> PlaybackResult
    ) async throws -> DeezerResolvedIndependentDescriptor {
        try Task.checkCancellation()
        guard current() == prepared.context else { throw DeezerMediaAdmissionError.staleContext }
        guard case .external(let id) = prepared.carrier.carrierID, id.source == .jiosaavn,
              prepared.context.mode == .auto || prepared.context.mode == .high,
              !prepared.context.policy.allowAtmos else {
            throw DeezerJioSaavnOfferError.wrongCarrier
        }
        let start = now()
        guard start.timeIntervalSinceReferenceDate.isFinite else { throw DeezerMediaAdmissionError.expired }
        let result = try await resolve(id)
        try Task.checkCancellation()
        guard current() == prepared.context else { throw DeezerMediaAdmissionError.staleContext }
        guard result.videoId == id.storageKey else { throw DeezerJioSaavnOfferError.wrongCarrier }
        let mime = result.mimeType.split(separator:";",maxSplits:1).first?
            .trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        guard result.clientName == "jiosaavn", result.addonConfigurationRevision == nil,
              result.musicVideoType == nil, !result.hasVideoContent, result.muxedStreamUrl == nil,
              result.itag == 0, result.bitrate > 0, (0...86400).contains(result.expiresInSeconds),
              mime == "audio/aac" || mime == "audio/mp4" ||
                  (permitsStreamingMP3 && mime == "audio/mpeg"),
              let url = URLComponents(string:result.streamUrl), url.scheme == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil, url.fragment == nil
        else { throw DeezerJioSaavnOfferError.invalidResult }
        if let duration = result.duration {
            guard duration > 0, prepared.catalogueSong.duration > 0,
                  abs(Double(duration) - Double(prepared.catalogueSong.duration)) <= Double(max(5,prepared.catalogueSong.duration / 30))
            else { throw DeezerJioSaavnOfferError.invalidResult }
        }
        let expiry: Date? = result.expiresInSeconds > 0
            ? start.addingTimeInterval(Double(result.expiresInSeconds)) : nil
        let end = now()
        guard end.timeIntervalSinceReferenceDate.isFinite, end >= start,
              expiry.map({ end < $0 }) ?? true else { throw DeezerMediaAdmissionError.expired }
        // Existing JioSaavn results declare 320 kbps, but neither the
        // declaration nor an AAC observation verifies actual bitrate.
        return .init(result:result,expectedCodec:mime == "audio/mpeg" ? .mp3 : .aac,expiresAt:expiry)
    }

    static func inspectResolvedJioSaavn(
        _ prepared: DeezerIndependentCandidateHandoff,
        current: @MainActor () -> CatalogueAddonResolutionContext,
        now: @MainActor () -> Date,
        resolve: @MainActor (MusicCatalogID) async throws -> PlaybackResult,
        probe: @MainActor (DeezerMediaProbeTicket, PlaybackResult) async throws -> DeezerMediaProbeReceipt
    ) async throws -> DeezerInspectedIndependentOffer {
        let resolved = try await resolveJioSaavnDescriptor(prepared,current:current,now:now,
            permitsStreamingMP3:true,resolve:resolve)
        let result = resolved.result
        let expiry = resolved.expiresAt
        let admission = try await inspect(song:prepared.catalogueSong,carrier:prepared.carrier.carrierID,
            attempt:prepared.attemptID,expected:prepared.context,declaredRank:nil,
            sourceExpiry:expiry,current:current,now:now) { ticket in
                let receipt = try await probe(ticket,result)
                guard receipt.observed.codec == resolved.expectedCodec else {
                    throw DeezerMediaAdmissionError.qualityMismatch
                }
                return receipt
            }
        try admission.revalidate(current:current(),now:now())
        return .init(admission:admission,result:result)
    }
}


/// Common transient consumer for the existing provider contracts. This does
/// not establish remote transport permission or that descriptors share bytes.
enum DeezerPlaybackDescriptor {
    case addon(AddonStream)
    case independent(PlaybackResult)
}

@MainActor
enum DeezerInspectedSource {
    case addon(DeezerInspectedAddonOffer)
    case independent(DeezerInspectedIndependentOffer)

    func consume<T>(current: CatalogueAddonResolutionContext, now: Date,
                    _ body: @MainActor (SongItem, DeezerPlaybackDescriptor, DeezerObservedAudio) throws -> T) throws -> T {
        switch self {
        case .addon(let offer):
            return try offer.consume(current:current,now:now) { song,stream,observed in
                try body(song,.addon(stream),observed)
            }
        case .independent(let offer):
            return try offer.consume(current:current,now:now) { song,result,observed in
                try body(song,.independent(result),observed)
            }
        }
    }
}

/// Local owned media only: caller supplies authorized bytes, not a URL.
/// Keep the inspected file alive for the eventual playback consumer.
enum DeezerOwnedAudioFormat: String, Sendable {
    case flac, m4a, aac, caf, mp3, webm, ogg

    var mimeType: String {
        switch self {
        case .flac: return "audio/flac"
        case .m4a: return "audio/mp4"
        case .aac: return "audio/aac"
        case .caf: return "audio/x-caf"
        case .mp3: return "audio/mpeg"
        case .webm: return "audio/webm"
        case .ogg: return "audio/ogg"
        }
    }
}

enum DeezerOwnedAudioError: Error, Equatable {
    case invalidSize, modifiedAsset, alreadyConsumed
    case confirmationRequired(bytes: Int64)
}

// All stored fields are immutable; the file is read-only after construction.
final class DeezerOwnedAudioLease: @unchecked Sendable {
    let url: URL
    private let directory: URL
    private let digest: SHA256.Digest
    private let size: Int
    fileprivate let format: DeezerOwnedAudioFormat

    fileprivate init(bytes: Data, format: DeezerOwnedAudioFormat) throws {
        guard (32...DeezerAuthorizedMediaTransport.maximumBytes(for:format)).contains(bytes.count) else { throw DeezerOwnedAudioError.invalidSize }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,
            attributes:[.posixPermissions:0o700])
        let file = dir.appendingPathComponent("owned").appendingPathExtension(format.rawValue)
        do {
            try bytes.write(to:file,options:.withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions:0o400],ofItemAtPath:file.path)
        } catch {
            try? FileManager.default.removeItem(at:dir)
            throw error
        }
        directory = dir
        url = file
        size = bytes.count
        digest = SHA256.hash(data:bytes)
        self.format = format
    }

    fileprivate init(directory: URL, url: URL, size: Int, digest: SHA256.Digest, format: DeezerOwnedAudioFormat) {
        self.directory = directory
        self.url = url
        self.size = size
        self.digest = digest
        self.format = format
    }

    deinit { try? FileManager.default.removeItem(at:directory) }

    fileprivate func verify() throws { try verifyFile(at:url) }

    private func verifyFile(at url: URL) throws {
        try Task.checkCancellation()
        let info = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, info.fileSize == size else {
            throw DeezerOwnedAudioError.modifiedAsset
        }
        let handle = try FileHandle(forReadingFrom:url)
        defer { try? handle.close() }
        var hash = SHA256()
        var count = 0
        while let chunk = try handle.read(upToCount:64 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            count += chunk.count
            guard count <= size else { throw DeezerOwnedAudioError.modifiedAsset }
            hash.update(data:chunk)
        }
        guard count == size, hash.finalize() == digest else {
            throw DeezerOwnedAudioError.modifiedAsset
        }
    }

    /// Copy the already-inspected bytes without transcoding or another HTTP
    /// request. Refuse overwriting another download; verify the exact digest.
    func persistOffline(to destination: URL, confirmedLarge: Bool = false) throws {
        guard destination.isFileURL, destination.pathExtension.lowercased() == format.rawValue,
              !FileManager.default.fileExists(atPath:destination.path) else {
            throw DeezerOwnedAudioError.modifiedAsset
        }
        try verify()
        guard size >= 8192 else { throw DeezerOwnedAudioError.invalidSize }
        try DeezerAuthorizedMediaTransport.requireConsent(bytes:Int64(size),
            unconfirmedLimit:confirmedLarge ? nil : 60 * 1024 * 1024)
        try FileManager.default.copyItem(at:url,to:destination)
        do {
            try verifyFile(at:destination)
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:destination.path)
        } catch {
            try? FileManager.default.removeItem(at:destination)
            throw error
        }
    }

    fileprivate func observe() throws -> DeezerObservedAudio {
        try verify()
        let result: DeezerObservedAudio
        switch format {
        case .flac: result = try DeezerLocalFLACInspector.observe(url)
        case .m4a, .aac, .mp3: result = try DeezerLocalAACInspector.observe(url,expectedFormat:format)
        case .caf: result = try DeezerLocalOpusInspector.observe(url)
        case .webm, .ogg: throw DeezerLocalMediaInspectionError.unsupportedContainer
        }
        try verify()
        return result
    }

    /// Reuse the app's existing local FFmpeg inspection path for containers
    /// not handled by AVAudioFile. Preserve the exact original bytes; never
    /// re-encode the saved file or open another remote URL.
    @MainActor
    fileprivate func observeForAdmission() async throws -> DeezerObservedAudio {
        guard format == .webm || format == .ogg else { return try observe() }
        #if canImport(ApoloEngine) && canImport(ffmpegkit)
        try verify()
        let evidence = try DeezerEngineLocalDemux.inspect(url)
        guard evidence.codec == .opus, evidence.sampleRateHz == 48_000,
              evidence.container == (format == .webm ? "matroska,webm" : "ogg") else {
            throw DeezerLocalMediaInspectionError.inconsistentFormat
        }
        let bytes = try await DownloadManager.shared.verifyLocalOpusPrefix(
            url:url,webm:format == .webm)
        try Task.checkCancellation()
        try verify()
        return try DeezerEngineDemuxPolicy.observedOpus(evidence,decodedPCMBytes:bytes)
        #else
        throw DeezerLocalMediaInspectionError.unsupportedContainer
        #endif
    }
}

@MainActor
final class DeezerOwnedAudioHandoff {
    let admission: DeezerAdmittedMedia
    private var lease: DeezerOwnedAudioLease?
    var stagedMIMEType: String? { lease?.format.mimeType }
    var stagedFileExtension: String? { lease?.format.rawValue }

    fileprivate init(admission: DeezerAdmittedMedia, lease: DeezerOwnedAudioLease) {
        self.admission = admission
        self.lease = lease
    }

    func consume<T>(current: CatalogueAddonResolutionContext, now: Date,
                    _ body: @MainActor (SongItem, DeezerOwnedAudioLease, DeezerObservedAudio) throws -> T) throws -> T {
        guard let lease else { throw DeezerOwnedAudioError.alreadyConsumed }
        self.lease = nil
        try admission.revalidate(current:current,now:now)
        try lease.verify()
        return try body(admission.catalogueSong,lease,admission.observed)
    }
}

/// A consumed local asset carries the same admitted bytes, canonical
/// metadata and observed format. Retain it for the renderer lifetime,
/// including any retired asynchronous renderer operation.
@MainActor
final class DeezerOwnedPlaybackAsset {
    let song: SongItem
    let observed: DeezerObservedAudio
    let mimeType: String
    private let context: CatalogueAddonResolutionContext
    private let expiresAt: Date
    private let lease: DeezerOwnedAudioLease
    private var claimedForRenderer = false

    var url: URL { lease.url }

    func claimForRenderer(current: CatalogueAddonResolutionContext, now: Date) throws {
        guard !claimedForRenderer else { throw DeezerOwnedAudioError.alreadyConsumed }
        claimedForRenderer = true
        try verifyForLoad(current:current,now:now)
    }

    fileprivate init(song: SongItem, lease: DeezerOwnedAudioLease,
                     observed: DeezerObservedAudio, admission: DeezerAdmittedMedia) {
        self.song = song
        self.lease = lease
        self.observed = observed
        self.context = admission.ticket.context
        self.expiresAt = admission.expiresAt
        mimeType = lease.format.mimeType
    }

    private init(song: SongItem, lease: DeezerOwnedAudioLease,
                 observed: DeezerObservedAudio, context: CatalogueAddonResolutionContext, expiresAt: Date) {
        self.song = song
        self.lease = lease
        self.observed = observed
        self.context = context
        self.expiresAt = expiresAt
        mimeType = lease.format.mimeType
    }

    /// Caller has independently checked the exact persisted download row
    /// and sandbox path. Snapshot it into the existing read-only renderer
    /// lease; do not fabricate an online carrier or admission receipt.
    static func downloaded(song: SongItem,url: URL,current: CatalogueAddonResolutionContext,
                           now: Date) async throws -> DeezerOwnedPlaybackAsset {
        try Task.checkCancellation()
        guard url.isFileURL, current.catalogueID == song.videoId, song.catalogID == song.videoId,
              DeezerPlaybackBoundary.trackID(song.videoId) != nil,
              let format = DeezerOwnedAudioFormat(rawValue:url.pathExtension.lowercased()) else {
            throw DeezerMediaAdmissionError.staleContext
        }
        let info = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true,
              let size = info.fileSize, (8192...DeezerAuthorizedMediaTransport.maximumBytes(for:format)).contains(size)
        else { throw DeezerOwnedAudioError.invalidSize }
        let writer = try DeezerFiniteAudioWriter(format:format)
        let file = try FileHandle(forReadingFrom:url)
        defer { try? file.close() }
        while let chunk = try file.read(upToCount:64 * 1024), !chunk.isEmpty { try writer.append(chunk) }
        let lease = try writer.finish(expected:Int64(size))
        let observed = try await lease.observeForAdmission()
        guard song.duration > 0,
              abs(observed.durationSeconds - Double(song.duration)) <= Double(max(5,song.duration / 30))
        else { throw DeezerMediaAdmissionError.durationMismatch }
        return .init(song:song,lease:lease,observed:observed,context:current,
                     expiresAt:Date().addingTimeInterval(15))
    }

    func verifyForLoad(current: CatalogueAddonResolutionContext, now: Date) throws {
        try Task.checkCancellation()
        guard current == context else { throw DeezerMediaAdmissionError.staleContext }
        guard now.timeIntervalSinceReferenceDate.isFinite, now < expiresAt else {
            throw DeezerMediaAdmissionError.expired
        }
        try lease.verify()
    }
}

extension DeezerOwnedAudioHandoff {
    func persistOffline(to url: URL,current: CatalogueAddonResolutionContext,now: Date,
                        confirmedLarge: Bool = false) throws {
        try consume(current:current,now:now) { _,lease,_ in
            try lease.persistOffline(to:url,confirmedLarge:confirmedLarge)
        }
    }

    func consumePlaybackAsset(current: CatalogueAddonResolutionContext, now: Date) throws -> DeezerOwnedPlaybackAsset {
        try consume(current:current,now:now) { song,lease,observed in
            .init(song:song,lease:lease,observed:observed,admission:admission)
        }
    }
}

/// An explicitly permitted source adapter supplies bytes from the exact
/// resolved descriptor passed to it. No fetcher, provider authorization,
/// URL rewriting, decryption, disk cache or fallback is installed here.
/// The source adapter must enforce its own transport/provenance and size
/// bounds before returning. Staging verifies the same bytes used by playback.
struct DeezerAuthorizedSourceBytes: Sendable {
    private let bytes: Data?
    private let staged: DeezerOwnedAudioLease?
    let format: DeezerOwnedAudioFormat

    init(bytes: Data, format: DeezerOwnedAudioFormat) {
        self.bytes = bytes
        self.staged = nil
        self.format = format
    }

    fileprivate init(staged: DeezerOwnedAudioLease) {
        self.bytes = nil
        self.staged = staged
        self.format = staged.format
    }

    fileprivate func makeLease() throws -> DeezerOwnedAudioLease {
        if let staged { return staged }
        guard let bytes else { throw DeezerOwnedAudioError.modifiedAsset }
        return try DeezerOwnedAudioLease(bytes:bytes,format:format)
    }
}

/// Single-owner temporary file writer. Only a successfully finished object
/// transfers directory ownership to the read-only lease. No persistent cache.
final class DeezerFiniteAudioWriter {
    private let directory: URL
    private let url: URL
    private let format: DeezerOwnedAudioFormat
    private let handle: FileHandle
    private var hash = SHA256()
    private var count = 0
    private var finished = false
    private var transferred = false

    init(format: DeezerOwnedAudioFormat) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false,
            attributes:[.posixPermissions:0o700])
        let url = directory.appendingPathComponent("owned").appendingPathExtension(format.rawValue)
        do {
            try Data().write(to:url,options:.withoutOverwriting)
            self.handle = try FileHandle(forWritingTo:url)
        } catch {
            try? FileManager.default.removeItem(at:directory)
            throw error
        }
        self.directory = directory
        self.url = url
        self.format = format
    }

    deinit {
        try? handle.close()
        if !transferred { try? FileManager.default.removeItem(at:directory) }
    }

    func append(_ chunk: Data) throws {
        try Task.checkCancellation()
        guard !finished else { throw DeezerOwnedAudioError.alreadyConsumed }
        guard chunk.count <= DeezerAuthorizedMediaTransport.maximumBytes(for:format) - count else {
            throw DeezerAuthorizedMediaTransportError.oversized
        }
        try handle.write(contentsOf:chunk)
        hash.update(data:chunk)
        count += chunk.count
    }

    func finish(expected: Int64) throws -> DeezerOwnedAudioLease {
        try Task.checkCancellation()
        guard !finished else { throw DeezerOwnedAudioError.alreadyConsumed }
        finished = true
        try DeezerAuthorizedMediaTransport.finish(count:count,expected:expected,format:format)
        try handle.close()
        try FileManager.default.setAttributes([.posixPermissions:0o400],ofItemAtPath:url.path)
        let lease = DeezerOwnedAudioLease(directory:directory,url:url,size:count,digest:hash.finalize(),format:format)
        transferred = true
        return lease
    }
}

/// Full-object acquisition for explicitly authorized finite audio only.
/// The caller must provide the documented, trusted provider host scope,
/// not derive it from an untrusted stream URL. No default approved hosts,
/// redirects, authentication, partial ranges, manifests or decryption.
enum DeezerAuthorizedMediaTransportError: Error, Equatable {
    case outsideScope, unsupportedFormat, invalidResponse, oversized, incomplete
}

struct DeezerAuthorizedMediaRequest {
    let request: URLRequest
    let format: DeezerOwnedAudioFormat
}

enum DeezerAuthorizedMediaTransport {
    static let maximumBytes = 32 * 1024 * 1024

    static func maximumBytes(for format: DeezerOwnedAudioFormat) -> Int {
        format == .flac ? 128 * 1024 * 1024 : maximumBytes
    }

    static func format(for mime: String) throws -> DeezerOwnedAudioFormat {
        switch mime.split(separator:";",maxSplits:1).first?
            .trimmingCharacters(in:.whitespacesAndNewlines).lowercased() {
        case "audio/flac", "audio/x-flac": return .flac
        case "audio/mp4", "audio/x-m4a": return .m4a
        case "audio/aac", "audio/aacp": return .aac
        case "audio/x-caf": return .caf
        case "audio/mpeg", "audio/mp3": return .mp3
        case "audio/webm": return .webm
        case "audio/ogg", "application/ogg": return .ogg
        default: throw DeezerAuthorizedMediaTransportError.unsupportedFormat
        }
    }

    /// Validate the initial URL independently of finite-file MIME support.
    /// This does not approve redirects or authorize the renderer to open it.
    fileprivate static func scopedURL(_ descriptor: DeezerPlaybackDescriptor,
                                      approvedHosts: Set<String>) throws -> (URL, String) {
        let url: URL
        let mime: String
        switch descriptor {
        case .independent(let result):
            guard let source = URL(string:result.streamUrl) else {
                throw DeezerAuthorizedMediaTransportError.outsideScope
            }
            url = source
            mime = result.mimeType
        case .addon(let stream):
            guard case .url(let source) = stream.kind, !stream.isEncrypted else {
                throw DeezerAuthorizedMediaTransportError.outsideScope
            }
            url = source
            mime = stream.mimeType
        }
        guard let parts = URLComponents(url:url,resolvingAgainstBaseURL:false),
              parts.scheme == "https", let host = parts.host?.lowercased(),
              approvedHosts.contains(host), parts.port == nil,
              parts.user == nil, parts.password == nil, parts.fragment == nil else {
            throw DeezerAuthorizedMediaTransportError.outsideScope
        }
        return (url,mime)
    }

    static func prepare(_ descriptor: DeezerPlaybackDescriptor,
                        approvedHosts: Set<String>) throws -> DeezerAuthorizedMediaRequest {
        let (url,mime) = try scopedURL(descriptor,approvedHosts:approvedHosts)
        let mediaFormat = try format(for:mime)
        var request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:15)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        return .init(request:request,format:mediaFormat)
    }

    static func validate(_ response: URLResponse, for media: DeezerAuthorizedMediaRequest) throws -> Int64 {
        guard let http = response as? HTTPURLResponse, http.url == media.request.url,
              http.statusCode == 200,
              http.value(forHTTPHeaderField:"Content-Range") == nil,
              http.value(forHTTPHeaderField:"Content-Encoding").map({ $0.lowercased() == "identity" }) ?? true,
              let mime = http.mimeType, try format(for:mime) == media.format else {
            throw DeezerAuthorizedMediaTransportError.invalidResponse
        }
        let length = http.expectedContentLength
        guard length <= Int64(maximumBytes(for:media.format)) else { throw DeezerAuthorizedMediaTransportError.oversized }
        return length
    }

    static func checkAppend(count: Int) throws {
        guard count >= 0, count < maximumBytes else { throw DeezerAuthorizedMediaTransportError.oversized }
    }

    static func finish(count: Int, expected: Int64, format: DeezerOwnedAudioFormat = .m4a) throws {
        guard count <= maximumBytes(for:format) else { throw DeezerAuthorizedMediaTransportError.oversized }
        guard count >= 32, expected < 0 || Int64(count) == expected else {
            throw DeezerAuthorizedMediaTransportError.incomplete
        }
    }

    /// Invoked only by an explicitly permitted adapter. No live caller or
    /// provider host approval is installed by this implementation.
    /// Apply explicit download consent without changing online transport bounds.
    static func requireConsent(bytes: Int64, unconfirmedLimit: Int64?) throws {
        if let limit = unconfirmedLimit, bytes > limit {
            throw DeezerOwnedAudioError.confirmationRequired(bytes:bytes)
        }
    }

    static func acquire(_ descriptor: DeezerPlaybackDescriptor,
                        approvedHosts: Set<String>, unconfirmedLimit: Int64? = nil) async throws -> DeezerAuthorizedSourceBytes {
        try Task.checkCancellation()
        let media = try prepare(descriptor,approvedHosts:approvedHosts)
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 60
        let session = URLSession(configuration:config,delegate:DeezerMediaNoRedirectDelegate(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        let (bytes,response) = try await session.bytes(for:media.request)
        let expected = try validate(response,for:media)
        // Known lengths are checked before copying the response body.
        try requireConsent(bytes:expected,unconfirmedLimit:unconfirmedLimit)
        let writer = try DeezerFiniteAudioWriter(format:media.format)
        var chunk = Data()
        var received: Int64 = 0
        chunk.reserveCapacity(64 * 1024)
        for try await byte in bytes {
            received += 1
            chunk.append(byte)
            if chunk.count == 64 * 1024 {
                try writer.append(chunk)
                chunk.removeAll(keepingCapacity:true)
            }
        }
        if !chunk.isEmpty { try writer.append(chunk) }
        try Task.checkCancellation()
        // Unknown-length bodies remain bounded by the writer. Prompt with
        // the actual length before persisting, rather than a guessed size.
        try requireConsent(bytes:received,unconfirmedLimit:unconfirmedLimit)
        return .init(staged:try writer.finish(expected:expected))
    }
}

/// Finite-object transport approval belongs to an exact source, including
/// an individual addon installation. Never infer approval from a result URL.
/// The app-bundle scope is empty unless explicit documented approval is
/// configured at build time. A manifest, returned URL, or installed addon
/// is not itself an approval.
struct DeezerSourceTransportScope: Sendable {
    let approvedHostsBySource: [DeezerAutomaticSource: Set<String>]
    static var production: Self { configuredProduction(enabledKeys:[]) }

    static func configuredProduction(enabledKeys: Set<String>) -> Self {
        configured(Bundle.main.object(forInfoDictionaryKey:"ApolloApprovedAudioHosts") as? [String:[String]],
                   enabledKeys:enabledKeys)
    }

    /// A finite acquisition grant alone does not authorize the renderer's
    /// own redirect behavior. Only an explicitly reviewed direct transport
    /// contract for the same source/host may be used by engine.load.
    static func configuredDirectProduction(enabledKeys: Set<String>) -> Self {
        let finite = configuredProduction(enabledKeys:enabledKeys)
        let direct = configured(Bundle.main.object(forInfoDictionaryKey:"ApolloApprovedDirectAudioHosts") as? [String:[String]],
                                enabledKeys:enabledKeys)
        return finite.intersecting(direct)
    }

    static func configuredOfflineProduction(enabledKeys: Set<String>) -> Self {
        let finite = configuredProduction(enabledKeys:enabledKeys)
        let offline = configured(Bundle.main.object(forInfoDictionaryKey:"ApolloApprovedOfflineAudioHosts") as? [String:[String]],
                                 enabledKeys:enabledKeys)
        return finite.intersecting(offline)
    }

    func intersecting(_ other: Self) -> Self {
        var result: [DeezerAutomaticSource:Set<String>] = [:]
        for (source,hosts) in approvedHostsBySource {
            let common = hosts.intersection(other.approvedHostsBySource[source] ?? [])
            if !common.isEmpty { result[source] = common }
        }
        return .init(approvedHostsBySource:result)
    }

    // Installation keys can contain private manifest parameters. Use a
    // fingerprint for the build configuration, never embed the raw key.
    static func addonFingerprint(_ key: String) -> String {
        SHA256.hash(data:Data(key.utf8)).map { String(format:"%02x",$0) }.joined()
    }

    static func configured(_ entries: [String:[String]]?, enabledKeys: Set<String>) -> Self {
        let closed = Self(approvedHostsBySource:[:])
        guard let entries, entries.count <= 10, enabledKeys.count <= 8 else { return closed }
        var approved: [DeezerAutomaticSource:Set<String>] = [:]
        for (name,hosts) in entries {
            guard (1...32).contains(hosts.count), Set(hosts).count == hosts.count,
                  hosts.allSatisfy(validConfiguredHost) else { return closed }
            let source: DeezerAutomaticSource
            switch name {
            case "apolloTube": source = .apolloTube
            case "jioSaavn": source = .jioSaavn
            default:
                guard name.hasPrefix("addon:"),
                      String(name.dropFirst(6)).range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil else { return closed }
                let matching = enabledKeys.filter { "addon:" + addonFingerprint($0) == name }
                guard matching.count <= 1 else { return closed }
                guard let key = matching.first else { continue }
                source = .addon(key)
            }
            approved[source] = Set(hosts)
        }
        return Self(approvedHostsBySource:approved)
    }

    private static func validConfiguredHost(_ host: String) -> Bool {
        // Exact lowercase DNS names only; no wildcard/suffix, port, path,
        // credentials, IP literals or local pseudo domains. Trust in a
        // configured DNS host must come from the reviewed provider contract.
        guard host.utf8.count <= 253, host == host.lowercased() else { return false }
        let parts = host.split(separator:".",omittingEmptySubsequences:false)
        guard parts.count >= 2, let last = parts.last,
              last.range(of:"^[a-z]{2,63}$",options:.regularExpression) != nil,
              !["localhost","local","internal","invalid","test","example","onion"].contains(String(last))
              else { return false }
        return parts.allSatisfy { label in
            label.range(of:"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$",options:.regularExpression) != nil
        }
    }

    func hosts(source: DeezerAutomaticSource, descriptor: DeezerPlaybackDescriptor) throws -> Set<String> {
        switch (source,descriptor) {
        case (.apolloTube,.independent(let result)):
            guard let id = CatalogueCarrierID(playbackID:result.videoId),
                  case .youtube = id else { throw DeezerAuthorizedMediaTransportError.outsideScope }
        case (.jioSaavn,.independent(let result)):
            guard let id = CatalogueCarrierID(playbackID:result.videoId),
                  case .external(let external) = id, external.source == .jiosaavn
            else { throw DeezerAuthorizedMediaTransportError.outsideScope }
        case (.addon(let key),.addon):
            guard !key.isEmpty else { throw DeezerAuthorizedMediaTransportError.outsideScope }
        default: throw DeezerAuthorizedMediaTransportError.outsideScope
        }
        guard let approved = approvedHostsBySource[source], !approved.isEmpty else {
            throw DeezerAuthorizedMediaTransportError.outsideScope
        }
        return approved
    }

    func prepare(source: DeezerAutomaticSource, descriptor: DeezerPlaybackDescriptor) throws -> DeezerAuthorizedMediaRequest {
        try DeezerAuthorizedMediaTransport.prepare(descriptor,approvedHosts:hosts(source:source,descriptor:descriptor))
    }

    func acquire(source: DeezerAutomaticSource, descriptor: DeezerPlaybackDescriptor,
                 unconfirmedLimit: Int64? = nil) async throws -> DeezerAuthorizedSourceBytes {
        try Task.checkCancellation()
        return try await DeezerAuthorizedMediaTransport.acquire(descriptor,
            approvedHosts:hosts(source:source,descriptor:descriptor),unconfirmedLimit:unconfirmedLimit)
    }
}

private final class DeezerMediaNoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
private final class DeezerOwnedSourceStaging {
    private var lease: DeezerOwnedAudioLease?

    func stage(_ ticket: DeezerMediaProbeTicket, descriptor: DeezerPlaybackDescriptor,
               acquire: @MainActor (DeezerPlaybackDescriptor) async throws -> DeezerAuthorizedSourceBytes,
               now: @MainActor () -> Date) async throws -> DeezerMediaProbeReceipt {
        guard lease == nil else { throw DeezerOwnedAudioError.alreadyConsumed }
        let payload = try await acquire(descriptor)
        try Task.checkCancellation()
        let asset = try payload.makeLease()
        let observed = try await asset.observeForAdmission()
        lease = asset
        return .init(probeID:ticket.probeID,attemptID:ticket.attemptID,carrierID:ticket.carrierID,
                     observed:observed,expiresAt:now().addingTimeInterval(15))
    }

    func finish(_ source: DeezerInspectedSource, admission: DeezerAdmittedMedia,
                current: CatalogueAddonResolutionContext, now: Date) throws -> DeezerOwnedAudioHandoff {
        guard let lease else { throw DeezerOwnedAudioError.modifiedAsset }
        self.lease = nil
        return try source.consume(current:current,now:now) { _,_,_ in
            try lease.verify()
            return .init(admission:admission,lease:lease)
        }
    }
}

extension DeezerMediaAdmission {
    /// Compose existing provider-result admission with a single authorized
    /// byte acquisition and local decoder inspection. The renderer receives
    /// that local lease, never a fresh network URL or a separately probed file.
    static func inspectOwnedResolvedIndependent(
        _ prepared: DeezerIndependentCandidateHandoff,
        current: @MainActor () -> CatalogueAddonResolutionContext,
        now: @MainActor () -> Date,
        resolve: @MainActor (CatalogueCarrierID) async throws -> PlaybackResult,
        acquire: @MainActor (DeezerPlaybackDescriptor) async throws -> DeezerAuthorizedSourceBytes
    ) async throws -> DeezerOwnedAudioHandoff {
        let staging = DeezerOwnedSourceStaging()
        let offer: DeezerInspectedIndependentOffer
        switch prepared.carrier.carrierID {
        case .youtube:
            offer = try await inspectResolvedApolloTube(prepared,current:current,now:now,
                resolve:{ id in try await resolve(.youtube(id)) },
                probe:{ ticket,result in
                    try await staging.stage(ticket,descriptor:.independent(result),acquire:acquire,now:now)
                })
        case .external(let id) where id.source == .jiosaavn:
            offer = try await inspectResolvedJioSaavn(prepared,current:current,now:now,
                resolve:{ id in try await resolve(.external(id)) },
                probe:{ ticket,result in
                    try await staging.stage(ticket,descriptor:.independent(result),acquire:acquire,now:now)
                })
        default: throw DeezerIndependentPreparationError.invalidSelection
        }
        return try staging.finish(.independent(offer),admission:offer.admission,current:current(),now:now())
    }

    static func inspectOwnedResolvedAddon(
        _ prepared: DeezerPreparedCarrierHandoff,
        current: @MainActor () -> CatalogueAddonResolutionContext,
        now: @MainActor () -> Date,
        acquire: @MainActor (DeezerPlaybackDescriptor) async throws -> DeezerAuthorizedSourceBytes
    ) async throws -> DeezerOwnedAudioHandoff {
        let staging = DeezerOwnedSourceStaging()
        let offer = try await inspectResolvedAddon(prepared,current:current,now:now,
            probe:{ ticket,stream in
                try await staging.stage(ticket,descriptor:.addon(stream),acquire:acquire,now:now)
            })
        return try staging.finish(.addon(offer),admission:offer.admission,current:current(),now:now())
    }
}

/// Automatic source ordering uses existing quality preferences. This is
/// not a provider permission or a reason to retry a denied request.
enum DeezerAutomaticSource: Hashable, Sendable {
    case addon(String), jioSaavn, apolloTube
}

enum DeezerAutomaticSourceError: Error, Equatable {
    case noEligibleSource, tooManyAddons, ambiguousAddon, unexpectedSource
}

/// Matching and provider preparation are separate from media acquisition.
/// A prepared selection is not permission to open a URL or a playable asset.
enum DeezerPreparedAudioSelection {
    case addon(DeezerAutomaticSource, DeezerPreparedCarrierHandoff)
    case independent(DeezerAutomaticSource, DeezerIndependentCandidateHandoff)

    var selectedSource: DeezerAutomaticSource {
        switch self {
        case .addon(let source,_), .independent(let source,_): return source
        }
    }

    /// Auto preserves the selected provider's tier: only a standard offer
    /// may use the standard direct path. Advanced offers are never silently
    /// converted to lossy to avoid the remaining strict-quality gate.
    @MainActor var usesStandardStreaming: Bool {
        switch self {
        case .addon(_,let p):
            return DeezerScopedStreamCandidate.permitsStandard(mode:p.context.mode,rank:p.qualityRank)
        case .independent(_,let p):
            return DeezerScopedStreamCandidate.permitsStandard(mode:p.context.mode,rank:nil)
        }
    }
}

/// Provisional streaming handoff. Deliberately not a media admission receipt:
/// declared MIME/rank and initial host cannot prove actual codec, strict
/// quality or the renderer's subsequent redirect/range targets.
@MainActor
final class DeezerScopedStreamCandidate {
    let song: SongItem
    let carrierID: CatalogueCarrierID
    let source: DeezerAutomaticSource
    let context: CatalogueAddonResolutionContext
    let attemptID: UUID
    let url: URL
    let mimeType: String
    let declaredRank: Int?
    let expectedCodec: DeezerObservedCodec?
    let expiresAt: Date
    private var claimedForRenderer = false

    fileprivate init(song: SongItem, carrierID: CatalogueCarrierID, source: DeezerAutomaticSource,
                     context: CatalogueAddonResolutionContext, attemptID: UUID,
                     url: URL, mimeType: String, declaredRank: Int?,
                     expectedCodec: DeezerObservedCodec?, expiresAt: Date) {
        self.song = song
        self.carrierID = carrierID
        self.source = source
        self.context = context
        self.attemptID = attemptID
        self.url = url
        self.mimeType = mimeType
        self.declaredRank = declaredRank
        self.expectedCodec = expectedCodec
        self.expiresAt = expiresAt
    }

    static func permitsStandard(mode: MusicQualityMode, rank: Int?) -> Bool {
        guard mode == .off || mode == .high || mode == .auto else { return false }
        return rank.map { (1...2).contains($0) } ?? true
    }

    /// Standard-mode direct handoff, including an Auto standard offer,
    /// with no claim of verified decoded format. Strict quality modes and
    /// advanced Auto offers keep their existing admission route.
    func claimStandardRenderer(scope: DeezerSourceTransportScope,
                               current: CatalogueAddonResolutionContext, now: Date) throws {
        guard !claimedForRenderer else { throw DeezerOwnedAudioError.alreadyConsumed }
        claimedForRenderer = true
        try revalidate(current:current,now:now)
        guard Self.permitsStandard(mode:current.mode,rank:declaredRank),
              let type = mimeType.split(separator:";",maxSplits:1).first?
                  .trimmingCharacters(in:.whitespacesAndNewlines).lowercased(),
              ["audio/mp4","audio/x-m4a","audio/aac","audio/aacp","audio/webm","audio/ogg","application/ogg","audio/opus","audio/mpeg","audio/x-caf"].contains(type)
        else { throw DeezerMediaAdmissionError.qualityMismatch }
        guard let host = url.host?.lowercased(), scope.approvedHostsBySource[source]?.contains(host) == true
        else { throw DeezerAuthorizedMediaTransportError.outsideScope }
    }

    func revalidate(current: CatalogueAddonResolutionContext, now: Date) throws {
        try Task.checkCancellation()
        guard current == context else { throw DeezerMediaAdmissionError.staleContext }
        guard now.timeIntervalSinceReferenceDate.isFinite, now < expiresAt else {
            throw DeezerMediaAdmissionError.expired
        }
    }
}

@MainActor
extension DeezerPreparedAudioSelection {
    /// Bind the existing resolver's result to a canonical selection and
    /// approved initial host, without acquiring bytes. No player invocation,
    /// permission expansion or guarantee of actual format/quality.
    func prepareStreamingCandidate(
        scope: DeezerSourceTransportScope,
        current: @MainActor () -> CatalogueAddonResolutionContext,
        now: @MainActor () -> Date,
        resolveIndependent: @MainActor (CatalogueCarrierID) async throws -> PlaybackResult
    ) async throws -> DeezerScopedStreamCandidate {
        try Task.checkCancellation()
        let song: SongItem
        let carrier: CatalogueCarrierID
        let source: DeezerAutomaticSource
        let context: CatalogueAddonResolutionContext
        let attempt: UUID
        let descriptor: DeezerPlaybackDescriptor
        let declaredRank: Int?
        let expectedCodec: DeezerObservedCodec?
        let providerExpiry: Date?
        switch self {
        case .addon(let selectedSource,let p):
            guard current() == p.context else { throw DeezerMediaAdmissionError.staleContext }
            guard case .addon(let key) = selectedSource,
                  let ref = AddonPlaybackID.decode(p.carrierID.playbackID), ref.k == key,
                  p.context.enabledKeys.contains(key), p.context.mode != .off,
                  p.context.policy.rank(p.resolvedStream) == p.qualityRank,
                  p.qualityRank > 0,
                  p.resolvedStream.isFresh(at:now()), !p.resolvedStream.isEncrypted else {
                throw DeezerBoundStreamError.invalidStream
            }
            song = p.catalogueSong; carrier = p.carrierID; source = selectedSource
            context = p.context; attempt = p.attemptID
            descriptor = .addon(p.resolvedStream); declaredRank = p.qualityRank
            expectedCodec = nil; providerExpiry = p.expiresAt
        case .independent(let selectedSource,let p):
            guard current() == p.context else { throw DeezerMediaAdmissionError.staleContext }
            guard scope.approvedHostsBySource[selectedSource]?.isEmpty == false else {
                throw DeezerAuthorizedMediaTransportError.outsideScope
            }
            let resolved: DeezerResolvedIndependentDescriptor
            switch (selectedSource,p.carrier.carrierID) {
            case (.apolloTube,.youtube):
                resolved = try await DeezerMediaAdmission.resolveApolloTubeDescriptor(p,current:current,now:now,
                    resolve:{ _ in try await resolveIndependent(p.carrier.carrierID) })
            case (.jioSaavn,.external(let id)) where id.source == .jiosaavn:
                resolved = try await DeezerMediaAdmission.resolveJioSaavnDescriptor(p,current:current,now:now,
                    permitsStreamingMP3:true,resolve:{ _ in try await resolveIndependent(p.carrier.carrierID) })
            default: throw DeezerAutomaticSourceError.unexpectedSource
            }
            song = p.catalogueSong; carrier = p.carrier.carrierID; source = selectedSource
            context = p.context; attempt = p.attemptID
            descriptor = .independent(resolved.result); declaredRank = nil
            expectedCodec = resolved.expectedCodec; providerExpiry = resolved.expiresAt
        }
        try Task.checkCancellation()
        guard current() == context, let id = DeezerPlaybackBoundary.trackID(context.catalogueID),
              DeezerPlaybackBoundary.route(playbackID:song.videoId,catalogueID:song.catalogID) == .catalogueTrack(id)
        else { throw DeezerMediaAdmissionError.staleContext }
        let (url,mime) = try DeezerAuthorizedMediaTransport.scopedURL(descriptor,
            approvedHosts:scope.hosts(source:source,descriptor:descriptor))
        let type = mime.split(separator:";",maxSplits:1).first?
            .trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        guard let type, ["audio/mp4","audio/x-m4a","audio/aac","audio/aacp",
            "audio/webm","audio/ogg","application/ogg","audio/opus","audio/x-caf",
            "audio/flac","audio/x-flac","audio/eac3","audio/e-ac-3","audio/mpeg"].contains(type)
        else { throw DeezerAuthorizedMediaTransportError.unsupportedFormat }
        let time = now()
        guard time.timeIntervalSinceReferenceDate.isFinite,
              providerExpiry.map({ $0.timeIntervalSinceReferenceDate.isFinite && time < $0 }) ?? true
        else { throw DeezerMediaAdmissionError.expired }
        return .init(song:song,carrierID:carrier,source:source,context:context,attemptID:attempt,
            url:url,mimeType:mime,declaredRank:declaredRank,expectedCodec:expectedCodec,
            expiresAt:min(providerExpiry ?? time.addingTimeInterval(15),time.addingTimeInterval(15)))
    }
}

@MainActor
extension DeezerIndependentAudioPreparation {
    static func orderedSources(_ context: CatalogueAddonResolutionContext) throws -> [DeezerAutomaticSource] {
        if context.mode == .off { return [.apolloTube] }
        guard context.enabledKeys.count <= 8 else { throw DeezerAutomaticSourceError.tooManyAddons }
        var sources = context.enabledKeys.sorted().map { DeezerAutomaticSource.addon($0) }
        if !context.mode.prefersLossless && !context.policy.allowAtmos {
            sources += [.jioSaavn,.apolloTube]
        }
        return sources
    }

    /// Compose typed provider search responses with the existing automatic
    /// selector. The caller supplies authorized search/resolve/byte adapters;
    /// this method does not install a live client or grant access.
    func selectOwnedFromProviders(
        selected: SongItem, expected: CatalogueAddonResolutionContext,
        current: @MainActor () -> CatalogueAddonResolutionContext,
        now: @MainActor () -> Date,
        allowedSources: Set<DeezerAutomaticSource>? = nil,
        searchApolloTube: @MainActor (String, Int) async throws -> [SearchSection],
        searchJioSaavn: @MainActor (String, Int) async throws -> [MusicCatalogTrack],
        searchAddon: @MainActor (String, String, Int) async throws -> [AddonTrack],
        resolveIndependent: @MainActor (CatalogueCarrierID) async throws -> PlaybackResult,
        resolveAddon: @MainActor (CatalogueAddonResolutionTicket) async throws -> CatalogueAddonResolutionReceipt,
        acquire: @MainActor (DeezerAutomaticSource, DeezerPlaybackDescriptor) async throws -> DeezerAuthorizedSourceBytes
    ) async throws -> DeezerOwnedAudioHandoff {
        let prepared = try await selectPreparedFromProviders(selected:selected,expected:expected,
            current:current,now:now,allowedSources:allowedSources,
            searchApolloTube:searchApolloTube,searchJioSaavn:searchJioSaavn,searchAddon:searchAddon,
            resolveAddon:resolveAddon)
        return try await consumePreparedOwned(prepared,selected:selected,expected:expected,current:current,now:now,
            resolveIndependent:resolveIndependent,acquire:acquire)
    }

    /// One typed provider adapter path for both streaming and finite acquisition.
    func selectPreparedFromProviders(
        selected: SongItem, expected: CatalogueAddonResolutionContext,
        current: @MainActor () -> CatalogueAddonResolutionContext,
        now: @MainActor () -> Date,
        allowedSources: Set<DeezerAutomaticSource>? = nil,
        searchApolloTube: @MainActor (String, Int) async throws -> [SearchSection],
        searchJioSaavn: @MainActor (String, Int) async throws -> [MusicCatalogTrack],
        searchAddon: @MainActor (String, String, Int) async throws -> [AddonTrack],
        resolveAddon: @MainActor (CatalogueAddonResolutionTicket) async throws -> CatalogueAddonResolutionReceipt
    ) async throws -> DeezerPreparedAudioSelection {
        try await selectPrepared(selected:selected,expected:expected,current:current,now:now,
            allowedSources:allowedSources,searchIndependent:{ source,request,limit in
                let query = try DeezerIndependentSourceAdapter.query(request)
                switch source {
                case .apolloTube:
                    let rows = try await searchApolloTube(query,limit)
                    try Task.checkCancellation()
                    return try DeezerIndependentSourceAdapter.apolloTube(rows,limit:limit)
                case .jioSaavn:
                    let rows = try await searchJioSaavn(query,limit)
                    try Task.checkCancellation()
                    return try DeezerIndependentSourceAdapter.jioSaavn(rows,limit:limit)
                }
            },searchAddon:{ key,request,limit in
                let rows = try await searchAddon(key,DeezerIndependentSourceAdapter.query(request),limit)
                try Task.checkCancellation()
                return rows
            },resolveAddon:resolveAddon)
    }

    /// Resolve a scoped candidate without downloading or decoding any media.
    func selectStreamingFromProviders(
        selected: SongItem, expected: CatalogueAddonResolutionContext,
        current: @MainActor () -> CatalogueAddonResolutionContext,
        now: @MainActor () -> Date,
        scope: DeezerSourceTransportScope,
        searchApolloTube: @MainActor (String, Int) async throws -> [SearchSection],
        searchJioSaavn: @MainActor (String, Int) async throws -> [MusicCatalogTrack],
        searchAddon: @MainActor (String, String, Int) async throws -> [AddonTrack],
        resolveIndependent: @MainActor (CatalogueCarrierID) async throws -> PlaybackResult,
        resolveAddon: @MainActor (CatalogueAddonResolutionTicket) async throws -> CatalogueAddonResolutionReceipt
    ) async throws -> DeezerScopedStreamCandidate {
        let allowed = Set(scope.approvedHostsBySource.filter { !$0.value.isEmpty }.keys)
        let prepared = try await selectPreparedFromProviders(selected:selected,expected:expected,
            current:current,now:now,allowedSources:allowed,
            searchApolloTube:searchApolloTube,searchJioSaavn:searchJioSaavn,searchAddon:searchAddon,
            resolveAddon:resolveAddon)
        _ = try validate(selected,expected:expected,current:current)
        return try await prepared.prepareStreamingCandidate(scope:scope,current:current,now:now,
            resolveIndependent:resolveIndependent)
    }

    /// Resolve metadata and actual bytes for one source at a time. An
    /// explicit no-match can advance to another allowed source. Transport,
    /// authorization, quality, ambiguity and cancellation errors propagate.
    /// The injected adapters must enforce permission independently.
    func selectOwned(
        selected: SongItem, expected: CatalogueAddonResolutionContext,
        current: @MainActor () -> CatalogueAddonResolutionContext,
        now: @MainActor () -> Date,
        allowedSources: Set<DeezerAutomaticSource>? = nil,
        searchIndependent: @MainActor (DeezerIndependentSource, CatalogueRecordingRequest, Int) async throws -> [CatalogueCarrierCandidate],
        searchAddon: @MainActor (String, CatalogueRecordingRequest, Int) async throws -> [AddonTrack],
        resolveIndependent: @MainActor (CatalogueCarrierID) async throws -> PlaybackResult,
        resolveAddon: @MainActor (CatalogueAddonResolutionTicket) async throws -> CatalogueAddonResolutionReceipt,
        acquire: @MainActor (DeezerAutomaticSource, DeezerPlaybackDescriptor) async throws -> DeezerAuthorizedSourceBytes
    ) async throws -> DeezerOwnedAudioHandoff {
        let prepared = try await selectPrepared(selected:selected,expected:expected,current:current,
            now:now,allowedSources:allowedSources,searchIndependent:searchIndependent,
            searchAddon:searchAddon,resolveAddon:resolveAddon)
        return try await consumePreparedOwned(prepared,selected:selected,expected:expected,current:current,now:now,
            resolveIndependent:resolveIndependent,acquire:acquire)
    }

    fileprivate func consumePreparedOwned(
        _ prepared: DeezerPreparedAudioSelection,
        selected: SongItem, expected: CatalogueAddonResolutionContext,
        current: @MainActor () -> CatalogueAddonResolutionContext,
        now: @MainActor () -> Date,
        resolveIndependent: @MainActor (CatalogueCarrierID) async throws -> PlaybackResult,
        acquire: @MainActor (DeezerAutomaticSource, DeezerPlaybackDescriptor) async throws -> DeezerAuthorizedSourceBytes
    ) async throws -> DeezerOwnedAudioHandoff {
        _ = try validate(selected,expected:expected,current:current)
        switch prepared {
        case .addon(let source, let p):
            return try await DeezerMediaAdmission.inspectOwnedResolvedAddon(p,current:current,now:now,
                acquire:{ descriptor in try await acquire(source,descriptor) })
        case .independent(let source, let p):
            return try await DeezerMediaAdmission.inspectOwnedResolvedIndependent(p,current:current,now:now,
                resolve:resolveIndependent,acquire:{ descriptor in try await acquire(source,descriptor) })
        }
    }

    /// Shared source selection for streaming and offline consumers. Resolves
    /// only the exact eligible addon offer or independent recording candidate.
    /// No media fetch, staging, decoding, player call, or permission change.
    func selectPrepared(
        selected: SongItem, expected: CatalogueAddonResolutionContext,
        current: @MainActor () -> CatalogueAddonResolutionContext,
        now: @MainActor () -> Date,
        allowedSources: Set<DeezerAutomaticSource>? = nil,
        searchIndependent: @MainActor (DeezerIndependentSource, CatalogueRecordingRequest, Int) async throws -> [CatalogueCarrierCandidate],
        searchAddon: @MainActor (String, CatalogueRecordingRequest, Int) async throws -> [AddonTrack],
        resolveAddon: @MainActor (CatalogueAddonResolutionTicket) async throws -> CatalogueAddonResolutionReceipt
    ) async throws -> DeezerPreparedAudioSelection {
        _ = try validate(selected,expected:expected,current:current)
        let sources = try Self.orderedSources(expected).filter { allowedSources?.contains($0) ?? true }
        guard !sources.isEmpty else { throw DeezerAutomaticSourceError.noEligibleSource }
        let recording = try await evidence(selected,expected:expected,current:current)
        for source in sources {
            _ = try validate(selected,expected:expected,current:current)
            switch source {
            case .addon(let key):
                let rows = try await searchAddon(key,recording.carrierRequest,Self.candidateLimit)
                _ = try validate(selected,expected:expected,current:current)
                guard rows.count <= Self.candidateLimit else { throw DeezerIndependentPreparationError.tooManyCandidates }
                guard rows.allSatisfy({ $0.installationKey == key }) else {
                    throw DeezerAutomaticSourceError.unexpectedSource
                }
                let eligible = rows.filter {
                    CatalogueAddonShortlist.metadataEvidence(for:recording.carrierRequest,track:$0) != nil
                }
                if eligible.isEmpty { continue }
                guard eligible.count == 1, let track = eligible.first else {
                    throw DeezerAutomaticSourceError.ambiguousAddon
                }
                let p = try await prepareAddonUsingEvidence(selected:selected,track:track,recording:recording,
                    expected:expected,current:current,now:now,exchange:resolveAddon)
                return .addon(source,p)
            case .jioSaavn, .apolloTube:
                let independent: DeezerIndependentSource = source == .jioSaavn ? .jioSaavn : .apolloTube
                let p: DeezerIndependentCandidateHandoff
                do {
                    p = try await prepareUsingEvidence(selected:selected,source:independent,recording:recording,
                        expected:expected,current:current,
                        search:{ request,limit in try await searchIndependent(independent,request,limit) })
                } catch DeezerIndependentPreparationError.noMatch {
                    continue
                }
                return .independent(source,p)
            }
        }
        throw DeezerAutomaticSourceError.noEligibleSource
    }
}

extension DeezerMediaAdmission {
    /// Explicit trusted offline caller only. These local bytes are not
    /// evidence that any provider served the recording.
    static func inspectOwnedIndependent(
        _ prepared: DeezerIndependentCandidateHandoff, bytes: Data, format: DeezerOwnedAudioFormat,
        current: @MainActor () -> CatalogueAddonResolutionContext, now: @MainActor () -> Date
    ) async throws -> DeezerOwnedAudioHandoff {
        try Task.checkCancellation()
        guard current() == prepared.context else { throw DeezerMediaAdmissionError.staleContext }
        let asset = try DeezerOwnedAudioLease(bytes:bytes,format:format)
        let admission = try await inspect(prepared,current:current,now:now) { ticket in
            let observed = try await asset.observeForAdmission()
            return .init(probeID:ticket.probeID,attemptID:ticket.attemptID,carrierID:ticket.carrierID,
                         observed:observed,expiresAt:now().addingTimeInterval(15))
        }
        return .init(admission:admission,lease:asset)
    }
}


#if canImport(ApoloEngine)
/// Explicit simulator-only runtime smoke path. The ordinary app/player is
/// not initialized in this launch mode. All catalogue data and audio are
/// synthetic; no provider, account, library, production queue or network.
@MainActor
enum DeezerOwnedEngineSmoke {
    static var isRequested: Bool {
        #if targetEnvironment(simulator)
        return ProcessInfo.processInfo.arguments.contains("--deezer-owned-audio-smoke")
        #else
        return false
        #endif
    }

    /// Both launch flags are needed. The ordinary app and physical device
    /// cannot obtain synthetic playback through the production queue.
    static var isQueueRequested: Bool {
        #if targetEnvironment(simulator)
        return isRequested && ProcessInfo.processInfo.arguments.contains("--deezer-main-queue-smoke")
        #else
        return false
        #endif
    }

    enum Failure: Error {
        case notEnabled, noPCMBuffer, identityChanged, clockDidNotAdvance, pauseFailed, resumeFailed
    }

    static func queueFixtureSong(id: Int64) throws -> SongItem {
        try DeezerCatalogueUIMapper.song(from:queueFixtureEvidence(id:id).catalogueTrack)
    }

    private static func queueFixtureJSON(id: Int64) throws -> Data {
        guard id == 9 || id == 10 else { throw Failure.identityChanged }
        let json = """
        {"id":\(id),"title":"Apollo Local Test Tone \(id)","duration":12,"explicit_lyrics":false,"artist":{"id":2,"name":"Apollo Lab"},"album":{"id":7,"title":"Synthetic Fixtures"}}
        """
        return Data(json.utf8)
    }

    private static func queueFixtureEvidence(id: Int64) throws -> DeezerRecordingEvidence {
        let detail = try DeezerDetailParser.parse(DeezerTrackDetail.self,data:queueFixtureJSON(id:id),expectedID:id)
        return try DeezerRecordingEvidence(detail:detail,expectedID:id)
    }

    /// Main queue -> PlaybackManager -> typed controller -> dedicated
    /// renderer. Synthetic data only. Not a provider or download fallback.
    static func playQueueFixture(requestedID: String, intentGeneration: Int) async throws -> PlaybackResult {
        guard isQueueRequested else { throw Failure.notEnabled }
        let now = NowPlaying.shared
        guard now.queueSongs.indices.contains(now.queueIndex),
              let rawID = DeezerPlaybackBoundary.trackID(requestedID),
              now.playbackGeneration == intentGeneration else { throw CancellationError() }
        let selected = now.queueSongs[now.queueIndex]
        guard let intent = DeezerQueuePlaybackIntent(requestedID:requestedID,
            activeID:now.videoId,selectedID:selected.videoId,selectedCatalogueID:selected.catalogID,
            generation:intentGeneration,index:now.queueIndex) else { throw Failure.identityChanged }
        @MainActor func owns() -> Bool {
            guard !Task.isCancelled, now.queueSongs.indices.contains(now.queueIndex) else { return false }
            let row = now.queueSongs[now.queueIndex]
            return intent.owns(activeID:now.videoId,selectedID:row.videoId,selectedCatalogueID:row.catalogID,
                               generation:now.playbackGeneration,index:now.queueIndex)
        }
        let evidence = try queueFixtureEvidence(id:rawID)
        let song = try DeezerCatalogueUIMapper.song(from:evidence.catalogueTrack)
        guard selected.title == song.title, selected.duration == song.duration, owns() else { throw Failure.identityChanged }
        // Each position drives a different source through the automatic
        // selector, exact provider result, staged decode and actual player.
        // All adapters are synthetic and never contact a provider.
        let source: DeezerAutomaticSource
        switch intent.index {
        case 0: source = .addon("fixture")
        case 1: source = .jioSaavn
        default: source = .apolloTube
        }
        let context = CatalogueAddonResolutionContext(catalogueID:song.videoId,selectionGeneration:UUID(),
            configurationRevision:0,enabledKeys:["fixture"],mode:.auto,preferHiRes:false,preferAtmos:false)
        let invalid = CatalogueAddonResolutionContext(catalogueID:song.videoId,selectionGeneration:UUID(),
            configurationRevision:0,enabledKeys:[],mode:.off,preferHiRes:false,preferAtmos:false)
        let data = try queueFixtureJSON(id:rawID)
        let path = "/track/\(rawID)"
        let catalogue = DeezerUnifiedCatalogue { request in
            guard request.url?.path == path else { throw Failure.identityChanged }
            return .init(status:200,mimeType:"application/json",body:data)
        }
        let preparation = DeezerIndependentAudioPreparation(loader:.init(catalogue:catalogue))
        let bytes = try makeOwnedTone()
        var acquired = false
        let scope = DeezerSourceTransportScope(approvedHostsBySource:[source:["example.invalid"]])
        var tubeRow = song
        tubeRow.videoId = "AAAAAAAAAAA"
        tubeRow.catalogID = nil
        tubeRow.musicVideoType = "MUSIC_VIDEO_TYPE_ATV"
        let typedTubeRow = tubeRow
        let handoff = try await preparation.selectOwnedFromProviders(selected:selected,expected:context,
            current:{ owns() ? context : invalid },now:{ Date() },
            searchApolloTube:{ query,limit in
                guard source == .apolloTube, query.contains("Apollo Lab"), limit == 50 else {
                    throw Failure.identityChanged
                }
                return [.init(title:"Songs",items:[.song(typedTubeRow)])]
            },searchJioSaavn:{ query,limit in
                guard query.contains("Apollo Lab"), limit == 50 else { throw Failure.identityChanged }
                guard source == .jioSaavn else { return [] }
                return [.init(id:.init(source:.jiosaavn,rawValue:"fixture\(rawID)"),title:song.title,
                    artist:"Apollo Lab",durationSeconds:12,artworkURL:nil,permalinkURL:nil,isStreamable:true)]
            },searchAddon:{ key,query,limit in
                guard query.contains("Apollo Lab"), limit == 50 else { throw Failure.identityChanged }
                guard source == .addon(key) else { return [] }
                return [.init(installationKey:key,type:"track",id:"fixture:\(rawID)",title:song.title,
                    poster:nil,detail:nil,artist:"Apollo Lab",album:"Synthetic Fixtures",durationSeconds:12,isrc:nil)]
            },resolveIndependent:{ carrier in
                let tube = source == .apolloTube
                guard carrier.playbackID == (tube ? "AAAAAAAAAAA" : "jiosaavn:fixture\(rawID)") else {
                    throw Failure.identityChanged
                }
                return PlaybackResult(streamUrl:"https://example.invalid/fixture.m4a",itag:tube ? 140 : 0,
                    mimeType:"audio/mp4",bitrate:64000,audioQuality:"fixture",videoId:carrier.playbackID,
                    title:song.title,author:"Apollo Lab",duration:12,expiresInSeconds:60,
                    clientName:tube ? "fixture" : "jiosaavn",musicVideoType:tube ? "MUSIC_VIDEO_TYPE_ATV" : nil,
                    hasVideoContent:false,muxedStreamUrl:nil,loudnessDb:nil)
            },resolveAddon:{ ticket in
                guard source == .addon(ticket.ref.k), ticket.ref.i == "fixture:\(rawID)" else {
                    throw Failure.identityChanged
                }
                let stream = AddonStream(kind:.url(URL(string:"https://example.invalid/fixture.m4a")!),
                    mimeType:"audio/mp4",bitrate:64000,qualityTier:"High")
                return .init(attemptID:ticket.attemptID,ref:ticket.ref,stream:stream)
            },acquire:{ actual,descriptor in
                guard actual == source, !acquired, owns() else { throw Failure.identityChanged }
                let request = try scope.prepare(source:actual,descriptor:descriptor)
                guard request.format == .m4a,
                      request.request.url?.absoluteString == "https://example.invalid/fixture.m4a" else {
                    throw Failure.identityChanged
                }
                // No network: stage the owned fixture using the same disk writer
                // that the bounded transport uses for an authorized response.
                let writer = try DeezerFiniteAudioWriter(format:request.format)
                for start in stride(from:0,to:bytes.count,by:4096) {
                    try writer.append(Data(bytes[start..<min(start+4096,bytes.count)]))
                }
                let lease = try writer.finish(expected:Int64(bytes.count))
                acquired = true
                return .init(staged:lease)
            })
        guard acquired else { throw Failure.identityChanged }
        guard owns() else { throw CancellationError() }
        try await PlayerController.shared.playOwnedCatalogue(handoff,current:context,intentGeneration:intentGeneration)
        guard owns(), let url = now.currentStreamURL else { throw CancellationError() }
        // Return a transient result only; no upgrade cache, remote token or
        // queue row replacement with the synthetic carrier.
        return PlaybackResult(streamUrl:url,itag:0,mimeType:"audio/mp4",bitrate:0,
            audioQuality:"local",videoId:song.videoId,title:song.title,author:song.artistNamesDisplay,
            duration:song.duration,expiresInSeconds:0,clientName:"deezer-simulator-fixture",
            musicVideoType:nil,hasVideoContent:false,muxedStreamUrl:nil,loudnessDb:nil)
    }

    /// Exercise the real queue, resolution task and controller. Use the
    /// renderer clock, not the UI timer or desired-playing flag as evidence.
    static func runMainQueue() async throws -> String {
        guard isQueueRequested else { throw Failure.notEnabled }
        let settings = SettingsStore.shared
        let oldVolume = settings.playerVolume
        let oldPersist = settings.persistQueue
        let oldAutoplay = settings.autoplaySimilar
        settings.playerVolume = 0
        settings.persistQueue = false
        settings.autoplaySimilar = false
        let now = NowPlaying.shared
        let player = PlayerController.shared
        defer {
            player.setPaused(true,forceBackendCommand:true)
            now.bumpPlaybackIntent()
            settings.playerVolume = oldVolume
            settings.persistQueue = oldPersist
            settings.autoplaySimilar = oldAutoplay
        }
        let rows = try [queueFixtureSong(id:9),queueFixtureSong(id:10),queueFixtureSong(id:9)]
        let keys = rows.map(\.videoId)
        @MainActor func waitForPlaying(index: Int, generation: Int, after: Double = 0) async throws -> Double {
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by:.seconds(8))
            while clock.now < deadline {
                try Task.checkCancellation()
                guard now.playbackGeneration == generation, now.queueIndex == index,
                      now.queueSongs.map(\.videoId) == keys, now.videoId == keys[index] else {
                    throw Failure.identityChanged
                }
                if !now.isResolvingNext, let sample = player.ownedQueueSmokeSample(),
                   sample.id == keys[index], sample.playing,
                   sample.position.isFinite, sample.position >= after + 0.25,
                   sample.duration.isFinite, abs(sample.duration - 12) < 1 {
                    return sample.position
                }
                try await Task.sleep(for:.milliseconds(100))
            }
            throw Failure.clockDidNotAdvance
        }

        now.setQueue(rows,startIndex:0,context:"Deezer synthetic queue smoke")
        now.playCurrentSong(logContext:"deezerQueueSmoke")
        let firstGeneration = now.playbackGeneration
        _ = try await waitForPlaying(index:0,generation:firstGeneration)
        player.setPaused(true,forceBackendCommand:true)
        let clock = ContinuousClock()
        let pauseDeadline = clock.now.advanced(by:.seconds(3))
        var pausedPosition: Double?
        while clock.now < pauseDeadline {
            try Task.checkCancellation()
            if let sample = player.ownedQueueSmokeSample(), sample.id == keys[0],
               sample.paused, sample.position.isFinite {
                pausedPosition = sample.position
                break
            }
            try await Task.sleep(for:.milliseconds(100))
        }
        guard let pausedPosition else { throw Failure.pauseFailed }
        try await Task.sleep(for:.milliseconds(500))
        guard let paused = player.ownedQueueSmokeSample(), paused.paused,
              paused.id == keys[0], abs(paused.position-pausedPosition) < 0.15,
              now.playbackGeneration == firstGeneration else { throw Failure.pauseFailed }
        player.setPaused(false,forceBackendCommand:true)
        _ = try await waitForPlaying(index:0,generation:firstGeneration,after:paused.position)

        now.playNext()
        let nextGeneration = now.playbackGeneration
        guard nextGeneration > firstGeneration else { throw Failure.identityChanged }
        _ = try await waitForPlaying(index:1,generation:nextGeneration)
        now.playNext()
        let repeatedGeneration = now.playbackGeneration
        guard repeatedGeneration > nextGeneration else { throw Failure.identityChanged }
        _ = try await waitForPlaying(index:2,generation:repeatedGeneration)
        now.playPrevious()
        let previousGeneration = now.playbackGeneration
        guard previousGeneration > repeatedGeneration else { throw Failure.identityChanged }
        _ = try await waitForPlaying(index:1,generation:previousGeneration)
        return "DEEZER_MAIN_QUEUE_SMOKE_PASS canonical_identity=1 clock_advanced=1 pause_resume=1 next_previous=1 repeated_position=1 synthetic_sources=3 typed_sources=3 disk_staging=1"
    }

    // Dedicated simulator-only proof of the pinned engine's public playback
    // path. These are original local fixtures, not admitted provider media.
    static var isOpusRequested: Bool {
        #if targetEnvironment(simulator)
        return isRequested && ProcessInfo.processInfo.arguments.contains("--deezer-local-opus-smoke")
        #else
        return false
        #endif
    }

    private static func runLocalOpus() async throws -> String {
        guard isOpusRequested, !isQueueRequested else { throw Failure.notEnabled }
        for (ext,mime,container) in [("webm","audio/webm","matroska,webm"),("ogg","audio/ogg","ogg")] {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("deezer-original-opus-fixture").appendingPathExtension(ext)
            let evidence = try DeezerEngineLocalDemux.inspect(url)
            guard evidence.container == container, evidence.codec == .opus,
                  evidence.sampleRateHz == 48000, evidence.channels == 1,
                  abs(evidence.durationSeconds-3) < 0.15 else { throw Failure.identityChanged }
            let engine = ApoloEngine(managesSystemMediaControls:false,managesAudioSession:true)
            defer { engine.stop() }
            engine.volume = 0
            let id = "deezer:track:9"
            try await engine.load(url:url,sourceMIMEType:mime,externalID:id)
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by:.seconds(8))
            var passed = false
            while clock.now < deadline {
                try Task.checkCancellation()
                guard engine.currentExternalID == id else { throw Failure.identityChanged }
                let facts = engine.diagnostics
                if case .playing = engine.state, facts.route == .libavcodec,
                   facts.codec == "opus", facts.sampleRate == 48000, facts.channels == 1,
                   engine.currentTime.isFinite, engine.currentTime >= 0.25,
                   engine.duration.isFinite, abs(engine.duration-3) < 0.15 {
                    passed = true
                    break
                }
                try await Task.sleep(for:.milliseconds(50))
            }
            guard passed else { throw Failure.clockDidNotAdvance }
            print("DEEZER_LOCAL_OPUS_CASE_PASS container=\(ext) route=libavcodec")
        }
        return "DEEZER_LOCAL_OPUS_SMOKE_PASS webm=1 ogg=1 libavcodec=1 clock_advanced=1 duration_verified=1"
    }

    static func run() async throws -> String {
        guard isRequested else { throw Failure.notEnabled }
        if isQueueRequested { return try await runMainQueue() }
        if isOpusRequested { return try await runLocalOpus() }
        let json = #"{"id":9,"title":"Apollo Local Test Tone","duration":12,"explicit_lyrics":false,"artist":{"id":2,"name":"Apollo Lab"},"album":{"id":7,"title":"Synthetic Fixtures"}}"#
        let detail = try DeezerDetailParser.parse(DeezerTrackDetail.self,data:Data(json.utf8),expectedID:9)
        let evidence = try DeezerRecordingEvidence(detail:detail,expectedID:9)
        let song = try DeezerCatalogueUIMapper.song(from:evidence.catalogueTrack)
        let context = CatalogueAddonResolutionContext(catalogueID:song.videoId,selectionGeneration:UUID(),
            configurationRevision:0,enabledKeys:[],mode:.auto,preferHiRes:false,preferAtmos:false)
        let candidate = CatalogueCarrierCandidate(playbackID:"AAAAAAAAAAA",title:song.title,
            performers:["Apollo Lab"],album:"Synthetic Fixtures",durationSeconds:12,
            isrc:nil,explicit:false,kind:.studioAudio)
        let match = try CatalogueCarrierMatching.evaluate(evidence.carrierRequest,candidate).get()
        let prepared = DeezerIndependentCandidateHandoff(catalogueSong:song,carrier:match,
            context:context,attemptID:UUID())
        let bytes = try makeOwnedTone()
        let handoff = try await DeezerMediaAdmission.inspectOwnedIndependent(prepared,bytes:bytes,format:.m4a,
            current:{context},now:{Date()})
        let lease = try handoff.consume(current:context,now:Date()) { selected,lease,observed in
            guard selected.videoId == context.catalogueID, observed.codec == .aac,
                  abs(observed.durationSeconds - 12) < 1 else { throw Failure.identityChanged }
            return lease
        }
        // Separate real engine, not the application's active player. This
        // launch path does not register the usual system media controls.
        let engine = ApoloEngine(managesSystemMediaControls:false,managesAudioSession:true)
        defer {
            engine.stop()
            withExtendedLifetime(lease) {}
        }
        engine.volume = 0
        try await engine.load(url:lease.url,metadata:NowPlayingMetadata(title:song.title,
            artist:"Apollo Lab",album:song.album,artworkData:nil),sourceMIMEType:"audio/mp4",
            externalID:song.videoId)
        try Task.checkCancellation()
        guard engine.currentExternalID == context.catalogueID else { throw Failure.identityChanged }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by:.seconds(8))
        var passed = false
        while clock.now < deadline {
            try Task.checkCancellation()
            guard engine.currentExternalID == context.catalogueID else { throw Failure.identityChanged }
            if case .playing = engine.state,
               engine.currentTime.isFinite, engine.currentTime >= 0.25,
               engine.duration.isFinite, abs(engine.duration - 12) < 1 {
                passed = true
                break
            }
            try await Task.sleep(for:.milliseconds(100))
        }
        guard passed else { throw Failure.clockDidNotAdvance }
        try lease.verify()
        return "DEEZER_OWNED_ENGINE_SMOKE_PASS canonical_identity=1 clock_advanced=1 duration_verified=1"
    }

    private static func makeOwnedTone() throws -> Data {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:dir) }
        let url = dir.appendingPathComponent("synthetic.m4a")
        do {
            let file = try AVAudioFile(forWriting:url,settings:[
                AVFormatIDKey:kAudioFormatMPEG4AAC,AVSampleRateKey:44100,
                AVNumberOfChannelsKey:1,AVEncoderBitRateKey:64000
            ],commonFormat:.pcmFormatFloat32,interleaved:false)
            guard let buffer = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:4096),
                  let channel = buffer.floatChannelData?[0] else { throw Failure.noPCMBuffer }
            var offset = 0
            let count = 44100 * 12
            while offset < count {
                let frames = min(4096,count-offset)
                for i in 0..<frames {
                    channel[i] = Float(0.02 * sin(2 * Double.pi * 440 * Double(offset+i) / 44100))
                }
                buffer.frameLength = AVAudioFrameCount(frames)
                try file.write(from:buffer)
                offset += frames
            }
        }
        return try Data(contentsOf:url)
    }
}

@MainActor
struct DeezerOwnedEngineSmokeView: View {
    @State private var started = false
    @State private var status = "DEEZER_OWNED_ENGINE_SMOKE_PENDING"

    var body: some View {
        Text(status)
            .font(.system(.body,design:.monospaced))
            .padding()
            .accessibilityIdentifier("deezer-owned-engine-smoke-status")
            .task {
                guard !started else { return }
                started = true
                do {
                    status = try await DeezerOwnedEngineSmoke.run()
                    Log.player.info("\(status)")
                    print(status)
                } catch {
                    status = DeezerOwnedEngineSmoke.isQueueRequested
                        ? "DEEZER_MAIN_QUEUE_SMOKE_FAIL"
                        : "DEEZER_OWNED_ENGINE_SMOKE_FAIL"
                    Log.player.error("DEEZEER_SMOKE_FAILURE \(String(describing:error))")
                    Log.player.error("\(status)")
                    print(status)
                }
                // The simulator harness reads a fresh process-local result
                // from the installed app sandbox, not buffered stdout.
                if DeezerOwnedEngineSmoke.isRequested {
                    let result = FileManager.default.temporaryDirectory
                        .appendingPathComponent("deezer-owned-engine-smoke.txt")
                    do {
                        try Data(status.utf8).write(to:result,options:.atomic)
                    } catch {
                        Log.player.error("DEEZER_OWNED_ENGINE_SMOKE_RESULT_WRITE_FAILED")
                    }
                }
            }
    }
}
#endif
