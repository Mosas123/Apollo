import Foundation

/// Exact deterministic scope for a derived alias. This is not a playable ID.
struct CatalogIdentityFingerprint: Equatable, Sendable {
    static let policyVersion = 1
    let key: String
    let data: Data

    private struct ArtistInput: Encodable {
        let id: Int64
        let native: CatalogArtistIdentityPolicy.NativeRecording?
    }
    private struct ArtistBinding: Encodable {
        let id: Int64
        let mbid: UUID
        let fingerprint: Data
    }
    private struct ReleaseInput: Encodable {
        let native: CatalogReleaseIdentityPolicy.NativeRelease
        let artist: ArtistBinding
    }
    private struct RecordingInput: Encodable {
        let native: [CatalogRecordingIdentityPolicy.NativeRecording]
        let artists: [ArtistBinding]
    }
    private static func encode<T: Encodable>(_ key: String, _ input: T) throws -> Self {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return .init(key: key, data: try encoder.encode(input))
    }
    static func artist(id: Int64, native: CatalogArtistIdentityPolicy.NativeRecording? = nil) throws -> Self {
        try encode("artist:\(id)", ArtistInput(id: id, native: native))
    }
    private static func binding(_ proof: CatalogVerifiedIdentity, id: Int64, now: Date) -> ArtistBinding? {
        guard proof.fingerprint.key == "artist:\(id)", proof.valid(at: now) else { return nil }
        return .init(id: id, mbid: proof.mbid, fingerprint: proof.fingerprint.data)
    }
    static func release(_ native: CatalogReleaseIdentityPolicy.NativeRelease,
                        artist: CatalogVerifiedIdentity, now: Date) throws -> Self? {
        guard let artist = binding(artist, id: native.artistID, now: now) else { return nil }
        return try encode("release:\(native.id)", ReleaseInput(native: native, artist: artist))
    }
    static func recording(_ left: CatalogRecordingIdentityPolicy.NativeRecording,
                          _ right: CatalogRecordingIdentityPolicy.NativeRecording,
                          artists: [CatalogVerifiedIdentity], now: Date) throws -> Self? {
        guard left.trackID != right.trackID else { return nil }
        let ids = Set(left.artistIDs + right.artistIDs).sorted()
        var bindings: [ArtistBinding] = []
        for id in ids {
            let matching = artists.compactMap { binding($0, id: id, now: now) }
            guard matching.count == 1 else { return nil }
            bindings.append(matching[0])
        }
        let native = [left, right].sorted { $0.trackID < $1.trackID }
        return try encode("recording:\(native[0].trackID):\(native[1].trackID)",
                          RecordingInput(native: native, artists: bindings))
    }
}

/// Only strict policy evidence can construct a persisted positive. A bare
/// Decision.verified, legacy MBID, or Apple result is insufficient.
struct CatalogVerifiedIdentity: Sendable {
    enum Path: String, Sendable {
        case artistURL, artistReleaseRecording, releaseURL, releaseBarcodeInventory, recordingISRC
    }
    let fingerprint: CatalogIdentityFingerprint
    let mbid: UUID
    let path: Path
    let providerIDs: [UUID]
    let observedAt: Date
    let expiresAt: Date

    private init(fingerprint: CatalogIdentityFingerprint, mbid: UUID, path: Path,
                 providerIDs: [UUID], now: Date, dependencies: [Self] = []) {
        self.fingerprint = fingerprint; self.mbid = mbid; self.path = path
        self.providerIDs = Array(Set(providerIDs)).sorted { $0.uuidString < $1.uuidString }
        observedAt = now
        expiresAt = ([now.addingTimeInterval(24 * 60 * 60)] + dependencies.map(\.expiresAt)).min()!
    }
    func valid(at now: Date) -> Bool { now >= observedAt && now < expiresAt }

    static func artist(id: Int64, assessment: CatalogArtistIdentityPolicy.Assessment,
                       now: Date = Date()) throws -> Self? {
        typealias P = CatalogArtistIdentityPolicy
        guard case .verified(let mbid) = assessment.decision, id > 0 else { return nil }
        if !assessment.relations.isEmpty {
            guard P.identify(deezerArtistID: id, relations: assessment.relations, recordings: [],
                             complete: true) == .verified(mbid) else { return nil }
            return try Self(fingerprint: .artist(id: id), mbid: mbid, path: .artistURL,
                             providerIDs: [mbid], now: now)
        }
        guard let native = assessment.native, native.artistID == id,
              (1...2).contains(assessment.releaseIDs.count),
              Set(assessment.releaseIDs).count == assessment.releaseIDs.count,
              assessment.recordings.count == assessment.releaseIDs.count,
              assessment.recordings.allSatisfy({ row in
                  row.deezerAlbumID == native.albumID && row.deezerArtistIDs == [id] &&
                  row.deezerISRC.uppercased() == native.isrc.uppercased() &&
                  row.deezerTitle == native.title && row.deezerDurationMS == native.durationMS &&
                  P.identify(deezerArtistID: id, relations: [], recordings: [row],
                             complete: true) == .verified(mbid)
              }) else { return nil }
        return try Self(fingerprint: .artist(id: id, native: native), mbid: mbid,
                         path: .artistReleaseRecording,
                         providerIDs: assessment.releaseIDs + assessment.recordings.map(\.musicBrainzRecordingID),
                         now: now)
    }

    static func release(_ native: CatalogReleaseIdentityPolicy.NativeRelease,
                        artist: Self, assessment: CatalogReleaseIdentityPolicy.Assessment,
                        now: Date = Date()) throws -> CatalogIdentityEvaluation {
        typealias P = CatalogReleaseIdentityPolicy
        guard let fingerprint = try CatalogIdentityFingerprint.release(native, artist: artist, now: now),
              !assessment.candidates.isEmpty else { return .unknown }
        let decision = P.identify(native: native,
            artist: .init(nativeArtistID: native.artistID, decision: .verified(artist.mbid)),
            candidates: assessment.candidates, complete: true)
        guard decision == assessment.decision else { return .unknown }
        switch decision {
        case .unknown: return .unknown
        case .conflict: return .conflict(.init(fingerprint: fingerprint))
        case .verified(let mbid):
            let direct = assessment.candidates.contains {
                $0.deezerURLs.contains { $0.absoluteString == "https://www.deezer.com/album/\(native.id)" }
            }
            return .verified(.init(fingerprint: fingerprint, mbid: mbid,
                path: direct ? .releaseURL : .releaseBarcodeInventory,
                providerIDs: assessment.candidates.map(\.releaseID), now: now, dependencies: [artist]))
        }
    }

    static func recording(_ left: CatalogRecordingIdentityPolicy.NativeRecording,
                          _ right: CatalogRecordingIdentityPolicy.NativeRecording,
                          artists: [Self], assessment: CatalogRecordingIdentityPolicy.Assessment,
                          now: Date = Date()) throws -> CatalogIdentityEvaluation {
        typealias P = CatalogRecordingIdentityPolicy
        guard let fingerprint = try CatalogIdentityFingerprint.recording(left, right, artists: artists, now: now)
        else { return .unknown }
        let ids = Set(left.artistIDs + right.artistIDs)
        let evidence: [P.ArtistEvidence] = ids.compactMap { id in
            artists.first { $0.fingerprint.key == "artist:\(id)" && $0.valid(at: now) }.map {
                .init(nativeArtistID: id, decision: .verified($0.mbid))
            }
        }
        let decision: P.Decision
        if let witness = assessment.witness {
            decision = P.identify(left, right, artists: evidence, witnesses: [witness], complete: true)
        } else {
            guard case .stop(let stopped) = P.prepare(left, right, artists: evidence) else { return .unknown }
            decision = stopped
        }
        guard decision == assessment.decision else { return .unknown }
        switch decision {
        case .unknown: return .unknown
        case .conflict: return .conflict(.init(fingerprint: fingerprint))
        case .verified(let mbid):
            return .verified(.init(fingerprint: fingerprint, mbid: mbid,
                path: .recordingISRC, providerIDs: [mbid], now: now,
                dependencies: artists.filter { proof in ids.contains { proof.fingerprint.key == "artist:\($0)" } && proof.valid(at: now) }))
        }
    }
}

struct CatalogIdentityConflict: Sendable {
    let fingerprint: CatalogIdentityFingerprint
    fileprivate init(fingerprint: CatalogIdentityFingerprint) { self.fingerprint = fingerprint }
}

enum CatalogIdentityEvaluation: Sendable {
    case verified(CatalogVerifiedIdentity)
    case conflict(CatalogIdentityConflict)
    case unknown
}
