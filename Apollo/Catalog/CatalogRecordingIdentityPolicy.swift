import Foundation

/// M3: recording identity across exact native selections, not audio eligibility,
/// album equivalence, or replacement of a Deezer track ID.
enum CatalogRecordingIdentityPolicy {
    struct NativeRecording: Codable, Sendable {
        let trackID: Int64
        let albumID: Int64
        let artistIDs: [Int64] // primary first; full atomic performer credits
        let title: String
        let isrc: String?
        let durationMS: Int?
        let explicit: Bool?
    }

    typealias ArtistEvidence = CatalogReleaseIdentityPolicy.ArtistEvidence

    /// Exact provider response, NOT a name-search or cached best-match result.
    /// Raw ISRCs must be supplied by the response, never synthesized from query.
    typealias Witness = MusicBrainzIdentityRecording

    struct Assessment: Sendable {
        let decision: Decision
        let witness: Witness?
        init(_ decision: Decision, witness: Witness? = nil) {
            self.decision = decision; self.witness = witness
        }
    }

    enum Decision: Equatable, Sendable {
        case verified(UUID)
        case conflict
        case unknown
    }

    private static func verifiedCredits(_ native: NativeRecording, _ evidence: [ArtistEvidence]) -> [UUID]? {
        var ids: [UUID] = []
        for artist in native.artistIDs {
            let scoped = evidence.filter { $0.nativeArtistID == artist }
            guard scoped.count == 1, case .verified(let id) = scoped[0].decision else { return nil }
            ids.append(id)
        }
        guard !ids.isEmpty, Set(ids).count == ids.count else { return nil }
        return ids
    }

    enum Preparation: Sendable {
        case ready(code: String, credits: [UUID])
        case stop(Decision)
    }

    enum NativePreparation: Sendable {
        case ready(code: String)
        case stop(Decision)
    }

    /// Native eligibility before any external artist or recording lookup.
    static func nativePreparation(_ left: NativeRecording, _ right: NativeRecording) -> NativePreparation {
        guard left.trackID > 0, right.trackID > 0,
              left.albumID > 0, right.albumID > 0,
              !left.artistIDs.isEmpty, !right.artistIDs.isEmpty,
              left.artistIDs.allSatisfy({ $0 > 0 }), right.artistIDs.allSatisfy({ $0 > 0 }),
              Set(left.artistIDs).count == left.artistIDs.count,
              Set(right.artistIDs).count == right.artistIDs.count else { return .stop(.unknown) }
        guard let a = TextMatch.cataloguePlaybackISRC(left.isrc),
              let b = TextMatch.cataloguePlaybackISRC(right.isrc) else { return .stop(.unknown) }
        guard a == b else { return .stop(.unknown) } // conflicting codes not reconciled here
        guard let le = left.explicit, let re = right.explicit,
              let ld = left.durationMS, ld > 0, let rd = right.durationMS, rd > 0
        else { return .stop(.unknown) }
        guard !TextMatch.normalize(left.title).isEmpty, !TextMatch.normalize(right.title).isEmpty else { return .stop(.unknown) }
        guard le == re, MusicVersionPolicy.isCompatible(candidateTitle: left.title, requestedExplicit: le),
              MusicVersionPolicy.isCompatible(candidateTitle: right.title, requestedExplicit: re),
              TextMatch.versionsCompatible(left.title, right.title),
              TextMatch.recordingsMatch(left.title, right.title),
              TextMatch.normalize(left.title) == TextMatch.normalize(right.title),
              abs(ld - rd) <= 3000 else { return .stop(.conflict) }
        return .ready(code: a)
    }

    /// Evaluate native conflict/unknown before spending a provider request.
    static func prepare(_ left: NativeRecording, _ right: NativeRecording,
                        artists: [ArtistEvidence]) -> Preparation {
        let a: String
        switch nativePreparation(left, right) {
        case .ready(let code): a = code
        case .stop(let decision): return .stop(decision)
        }
        // Missing credits cannot be made complete from a joined display name.
        guard let lc = verifiedCredits(left, artists), let rc = verifiedCredits(right, artists) else { return .stop(.unknown) }
        // A missing collaborator is unknown, not a verified subset match.
        guard lc.count == rc.count else { return .stop(.unknown) }
        guard lc.first == rc.first, Set(lc) == Set(rc) else { return .stop(.conflict) }
        return .ready(code: a, credits: lc)
    }

    static func identify(_ left: NativeRecording, _ right: NativeRecording,
                         artists: [ArtistEvidence], witnesses: [Witness], complete: Bool) -> Decision {
        guard complete else { return .unknown }
        let preparation = prepare(left, right, artists: artists)
        let a: String, lc: [UUID]
        switch preparation {
        case .stop(let decision): return decision
        case .ready(let code, let credits): a = code; lc = credits
        }
        guard let le = left.explicit, let ld = left.durationMS, let rd = right.durationMS else { return .unknown }
        // Do not filter multiple responses into a synthetic singleton.
        guard witnesses.count == 1, let row = witnesses.first,
              row.isrcs.contains(where: { TextMatch.cataloguePlaybackISRC($0) == a }),
              let md = row.durationMS, md > 0,
              !row.artistIDs.isEmpty, Set(row.artistIDs).count == row.artistIDs.count
        else { return .unknown }
        guard row.artistIDs.count == lc.count else { return .unknown }
        guard row.artistIDs.first == lc.first, Set(row.artistIDs) == Set(lc),
              TextMatch.versionsCompatible(left.title, row.title),
              TextMatch.recordingsMatch(left.title, row.title),
              MusicVersionPolicy.isCompatible(candidateTitle: row.title, requestedExplicit: le),
              abs(md - ld) <= 3000, abs(md - rd) <= 3000 else { return .conflict }
        return .verified(row.id)
    }
}

extension DeezerRecordingEvidence {
    /// Keep the native track and album IDs plus confirmed atomic contributors.
    /// Missing/unknown roles, missing explicitness and duration never get UI defaults.
    var recordingIdentitySelection: CatalogRecordingIdentityPolicy.NativeRecording? {
        func nativeID(_ key: String, kind: String) -> Int64? {
            let prefix = "deezer:\(kind):"
            guard key.hasPrefix(prefix) else { return nil }
            let raw = String(key.dropFirst(prefix.count))
            guard let id = Int64(raw), id > 0, String(id) == raw else { return nil }
            return id
        }
        guard let trackID = nativeID(catalogueID, kind: "track"),
              let album, let albumID = nativeID(album.id, kind: "album"),
              let contributors, !contributors.isEmpty,
              !performers.isEmpty else { return nil }
        let ids = performers.compactMap { nativeID($0.id, kind: "artist") }
        guard ids.count == performers.count, Set(ids).count == ids.count,
              let primary = ids.first else { return nil }
        var performerCredits = Set<Int64>()
        var primaryConfirmed = false
        for credit in contributors {
            guard credit.valid, let raw = credit.role else { return nil }
            let role = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch role {
            case "main", "primary", "featured", "featuring", "performer":
                performerCredits.insert(credit.id)
                if credit.id == primary && ["main", "primary"].contains(role) { primaryConfirmed = true }
            case "composer", "writer", "author", "lyricist", "producer": break
            default: return nil
            }
        }
        guard primaryConfirmed, performerCredits == Set(ids) else { return nil }
        let duration: Int? = durationSeconds.flatMap { $0 > 0 && $0 <= Int.max / 1000 ? $0 * 1000 : nil }
        return .init(trackID: trackID, albumID: albumID, artistIDs: ids, title: matchingTitle,
                     isrc: isrc, durationMS: duration, explicit: explicit)
    }
}

extension MusicBrainzClient {
    /// M3 orchestration over already loaded exact native selections.
    /// Artist evidence must already be scoped/verified; no additional calls
    /// to Deezer, artist search, release search, audio or playback.
    func recordingIdentity(_ left: CatalogRecordingIdentityPolicy.NativeRecording,
                           _ right: CatalogRecordingIdentityPolicy.NativeRecording,
                           artists: [CatalogRecordingIdentityPolicy.ArtistEvidence]) async throws
        -> CatalogRecordingIdentityPolicy.Decision {
        try await recordingAssessment(left, right, artists: artists).decision
    }

    func recordingAssessment(_ left: CatalogRecordingIdentityPolicy.NativeRecording,
                             _ right: CatalogRecordingIdentityPolicy.NativeRecording,
                             artists: [CatalogRecordingIdentityPolicy.ArtistEvidence]) async throws
        -> CatalogRecordingIdentityPolicy.Assessment {
        typealias P = CatalogRecordingIdentityPolicy
        try Task.checkCancellation()
        switch P.prepare(left, right, artists: artists) {
        case .stop(let decision): return .init(decision)
        case .ready(let code, _):
            guard let witness = try await exactIdentityRecording(isrc: code) else { return .init(.unknown) }
            try Task.checkCancellation()
            return .init(P.identify(left, right, artists: artists, witnesses: [witness], complete: true), witness: witness)
        }
    }
}
