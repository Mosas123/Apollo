import Foundation

/// M1: conservative metadata-only artist evidence. Native IDs are never rewritten.
/// Callers must supply exact provider responses, not name-search guesses.
/// This policy has no networking, caching, playback or UI side effects.
enum CatalogArtistIdentityPolicy {
    /// Scoped input from an exact native track detail, never from display rows.
    struct NativeRecording: Codable, Sendable {
        let albumID: Int64
        let artistID: Int64
        let isrc: String
        let title: String
        let durationMS: Int
    }

    struct ArtistRelation: Sendable {
        let musicBrainzID: UUID
        let deezerURL: URL
    }

    /// An exact Deezer recording on an independently linked MusicBrainz release.
    /// Single artist credits on both sides avoid assigning a guest to the group.
    struct RecordingWitness: Sendable {
        let deezerAlbumID: Int64
        let deezerArtistIDs: [Int64]
        let deezerISRC: String
        let deezerTitle: String
        let deezerDurationMS: Int
        let musicBrainzReleaseDeezerURL: URL
        let musicBrainzReleaseArtistIDs: [UUID]
        let musicBrainzReleaseRecordingIDs: [UUID]
        let musicBrainzRecordingArtistIDs: [UUID]
        let musicBrainzRecordingID: UUID
        let musicBrainzISRCs: [String]
        let musicBrainzRecordingTitle: String
        let musicBrainzDurationMS: Int
        /// True only for a unique compatible exact-ISRC result, not a first search hit.
        let uniqueRecording: Bool
    }

    struct Assessment: Sendable {
        let decision: Decision
        let relations: [ArtistRelation]
        let native: NativeRecording?
        let recordings: [RecordingWitness]
        let releaseIDs: [UUID]
        init(_ decision: Decision, relations: [ArtistRelation] = [], native: NativeRecording? = nil,
             recordings: [RecordingWitness] = [], releaseIDs: [UUID] = []) {
            self.decision = decision; self.relations = relations; self.native = native
            self.recordings = recordings; self.releaseIDs = releaseIDs
        }
    }

    enum Decision: Equatable, Sendable {
        case verified(UUID)
        case conflict
        case unknown
    }

    private static func deezerID(_ url: URL, kind: String) -> Int64? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https",
              let host = parts.host?.lowercased(), ["deezer.com", "www.deezer.com"].contains(host),
              parts.user == nil, parts.password == nil, parts.port == nil else { return nil }
        let path = parts.path.split(separator: "/")
        guard path.count == 2, path[0] == kind,
              path[1].utf8.allSatisfy({ (48...57).contains($0) }),
              let id = Int64(path[1]), id > 0 else { return nil }
        return id
    }

    private static func titleKey(_ value: String) -> String {
        // Deliberately retain punctuation/version distinctions. No fuzzy matching.
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func recordingClaim(_ witness: RecordingWitness, artistID: Int64) -> UUID? {
        let isrc = witness.deezerISRC.uppercased()
        guard witness.uniqueRecording,
              witness.deezerArtistIDs == [artistID],
              let mbid = witness.musicBrainzRecordingArtistIDs.first,
              witness.musicBrainzRecordingArtistIDs == [mbid],
              witness.musicBrainzReleaseArtistIDs.contains(mbid),
              witness.musicBrainzReleaseRecordingIDs.contains(witness.musicBrainzRecordingID),
              deezerID(witness.musicBrainzReleaseDeezerURL, kind: "album") == witness.deezerAlbumID,
              isrc.range(of: #"^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$"#, options: .regularExpression) != nil,
              witness.musicBrainzISRCs.contains(where: { $0.uppercased() == isrc }),
              !titleKey(witness.deezerTitle).isEmpty,
              titleKey(witness.deezerTitle) == titleKey(witness.musicBrainzRecordingTitle),
              witness.deezerDurationMS > 0, witness.musicBrainzDurationMS > 0,
              abs(Double(witness.deezerDurationMS) - Double(witness.musicBrainzDurationMS)) <= 3000
        else { return nil }
        return mbid
    }

    /// A failed/incomplete evidence retrieval is not a definitive negative or a verified link.
    static func identify(deezerArtistID: Int64, relations: [ArtistRelation],
                         recordings: [RecordingWitness], complete: Bool) -> Decision {
        guard deezerArtistID > 0, complete else { return .unknown }
        var candidates = Set(relations.compactMap { relation in
            deezerID(relation.deezerURL, kind: "artist") == deezerArtistID ? relation.musicBrainzID : nil
        })
        candidates.formUnion(recordings.compactMap { recordingClaim($0, artistID: deezerArtistID) })
        guard candidates.count <= 1 else { return .unknown }
        return candidates.first.map(Decision.verified) ?? .unknown
    }

    /// Only separately verified native identities can be associated. An album
    /// title, guest credit, Apple search result or shared name alone cannot link them.
    static func compare(_ lhs: Decision, _ rhs: Decision) -> Decision {
        guard case .verified(let left) = lhs, case .verified(let right) = rhs else { return .unknown }
        return left == right ? .verified(left) : .conflict
    }
}
