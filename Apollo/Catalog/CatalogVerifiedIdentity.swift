import Foundation

/// Exact deterministic scope for a derived alias. This is not a playable ID.
struct CatalogIdentityFingerprint: Equatable, Sendable {
    static let policyVersion = 1
    let key: String
    let data: Data

    private struct ArtistInput: Codable {
        let id: Int64
        let native: CatalogArtistIdentityPolicy.NativeRecording?
    }
    private struct ArtistBinding: Codable {
        let id: Int64
        let mbid: UUID
        let fingerprint: Data
    }
    private struct ReleaseInput: Codable {
        let native: CatalogReleaseIdentityPolicy.NativeRelease
        let artist: ArtistBinding
    }
    private struct RecordingInput: Codable {
        let native: [CatalogRecordingIdentityPolicy.NativeRecording]
        let artists: [ArtistBinding]
    }
    struct RequiredArtist: Sendable {
        let fingerprint: CatalogIdentityFingerprint
        let mbid: UUID
    }

    /// Derive dependencies from the exact fingerprint, never a caller's
    /// possibly incomplete list of artist tokens.
    func requiredArtists() -> [RequiredArtist]? {
        let decoder = JSONDecoder()
        let bindings: [ArtistBinding]
        if key.hasPrefix("artist:") {
            guard let input = try? decoder.decode(ArtistInput.self, from: data),
                  input.id > 0, key == "artist:\(input.id)",
                  input.native.map({ $0.artistID == input.id }) ?? true,
                  (try? Self.artist(id: input.id, native: input.native)) == self else { return nil }
            return []
        } else if key.hasPrefix("release:") {
            guard let input = try? decoder.decode(ReleaseInput.self, from: data),
                  input.native.id > 0, key == "release:\(input.native.id)",
                  input.artist.id == input.native.artistID else { return nil }
            bindings = [input.artist]
        } else if key.hasPrefix("recording:") {
            guard let input = try? decoder.decode(RecordingInput.self, from: data),
                  input.native.count == 2, input.native[0].trackID > 0,
                  input.native[0].trackID < input.native[1].trackID,
                  key == "recording:\(input.native[0].trackID):\(input.native[1].trackID)",
                  Set(input.artists.map(\.id)) == Set(input.native.flatMap(\.artistIDs)),
                  Set(input.artists.map(\.id)).count == input.artists.count,
                  !input.artists.isEmpty else { return nil }
            bindings = input.artists
        } else { return nil }
        var result: [RequiredArtist] = []
        for binding in bindings {
            let fingerprint = Self(key: "artist:\(binding.id)", data: binding.fingerprint)
            guard fingerprint.requiredArtists()?.isEmpty == true else { return nil }
            result.append(.init(fingerprint: fingerprint, mbid: binding.mbid))
        }
        return result
    }

    func accepts(_ path: CatalogVerifiedIdentity.Path) -> Bool {
        switch path {
        case .artistURL, .artistReleaseRecording:
            guard key.hasPrefix("artist:"),
                  let input = try? JSONDecoder().decode(ArtistInput.self, from: data),
                  requiredArtists()?.isEmpty == true else { return false }
            return path == .artistURL ? input.native == nil : input.native != nil
        case .releaseURL, .releaseBarcodeInventory: return key.hasPrefix("release:") && requiredArtists()?.count == 1
        case .recordingISRC: return key.hasPrefix("recording:") && requiredArtists()?.isEmpty == false
        }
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
        // Canonicalize dates to the persisted epoch representation.
        let epoch = now.timeIntervalSince1970
        observedAt = Date(timeIntervalSince1970: epoch)
        let expiry = ([epoch + 24 * 60 * 60] + dependencies.map { $0.expiresAt.timeIntervalSince1970 }).min()!
        expiresAt = Date(timeIntervalSince1970: expiry)
    }
    #if canImport(GRDB)
    /// Only a database snapshot can supply a persisted proof; its original
    /// observation and expiry are preserved. Callers must obtain snapshots
    /// through the dependency-aware read transaction, never extend their TTL.
    init?(persisted validated: CatalogVerifiedIdentityPersistence.ValidatedSnapshot, now: Date) {
        let snapshot = validated.snapshot
        guard let value = snapshot.value, snapshot.fingerprint.accepts(value.path),
              value.observedAt.timeIntervalSince1970 <= now.timeIntervalSince1970,
              now.timeIntervalSince1970 < value.expiresAt.timeIntervalSince1970 else { return nil }
        fingerprint = snapshot.fingerprint
        mbid = value.mbid; path = value.path; providerIDs = value.providerIDs
        observedAt = value.observedAt; expiresAt = value.expiresAt
    }
    #endif

    // Date's reference-date and Unix-epoch Double representations can round
    // differently. Compare in the same representation as SQLite, without a
    // grace period or extending expiry.
    func valid(at now: Date) -> Bool {
        let epoch = now.timeIntervalSince1970
        return epoch >= observedAt.timeIntervalSince1970 && epoch < expiresAt.timeIntervalSince1970
    }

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
