import Foundation

/// M3: recording identity across exact native selections, not audio eligibility,
/// album equivalence, or replacement of a Deezer track ID.
enum CatalogRecordingIdentityPolicy {
    struct NativeRecording: Sendable {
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
    struct Witness: Sendable {
        let id: UUID
        let title: String
        let artistIDs: [UUID]
        let isrcs: [String]
        let durationMS: Int?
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

    static func identify(_ left: NativeRecording, _ right: NativeRecording,
                         artists: [ArtistEvidence], witnesses: [Witness], complete: Bool) -> Decision {
        guard complete, left.trackID > 0, right.trackID > 0,
              left.albumID > 0, right.albumID > 0,
              !left.artistIDs.isEmpty, !right.artistIDs.isEmpty,
              left.artistIDs.allSatisfy({ $0 > 0 }), right.artistIDs.allSatisfy({ $0 > 0 }),
              Set(left.artistIDs).count == left.artistIDs.count,
              Set(right.artistIDs).count == right.artistIDs.count else { return .unknown }
        guard let a = TextMatch.cataloguePlaybackISRC(left.isrc),
              let b = TextMatch.cataloguePlaybackISRC(right.isrc) else { return .unknown }
        guard a == b else { return .unknown } // conflicting codes not reconciled here
        guard let le = left.explicit, let re = right.explicit,
              let ld = left.durationMS, ld > 0, let rd = right.durationMS, rd > 0
        else { return .unknown }
        guard !TextMatch.normalize(left.title).isEmpty, !TextMatch.normalize(right.title).isEmpty else { return .unknown }
        guard le == re, MusicVersionPolicy.isCompatible(candidateTitle: left.title, requestedExplicit: le),
              MusicVersionPolicy.isCompatible(candidateTitle: right.title, requestedExplicit: re),
              TextMatch.versionsCompatible(left.title, right.title),
              TextMatch.recordingsMatch(left.title, right.title),
              TextMatch.normalize(left.title) == TextMatch.normalize(right.title),
              abs(ld - rd) <= 3000 else { return .conflict }
        // Missing credits cannot be made complete from a joined display name.
        guard let lc = verifiedCredits(left, artists), let rc = verifiedCredits(right, artists) else { return .unknown }
        // A missing collaborator is unknown, not a verified subset match.
        guard lc.count == rc.count else { return .unknown }
        guard lc.first == rc.first, Set(lc) == Set(rc) else { return .conflict }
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
