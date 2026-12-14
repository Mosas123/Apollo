import Foundation

/// D3.2: metadata acceptance is independent of the catalogue and quality.
/// Acceptance is not a stream URL, permission, media probe or playback success.
struct CatalogueRecordingRequest: Equatable, Sendable {
    let catalogueID: String
    let title: String
    let performers: [String]
    let album: String?
    let durationSeconds: Int?
    let isrc: String?
    let explicit: Bool?
}

enum CatalogueCarrierID: Hashable, Sendable {
    case youtube(String)
    case external(MusicCatalogID)

    init?(playbackID: String) {
        guard !playbackID.isEmpty, playbackID.utf8.count <= 2048,
              !playbackID.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0) })
        else { return nil }
        if let id = MusicCatalogID(storageKey: playbackID) {
            // Only currently routed music sources. Podcast, legacy Pencari
            // and unsupported sources do not enter the music matching path.
            guard [.audius, .qobuz, .jiosaavn, .addon].contains(id.source),
                  !id.rawValue.contains("://") else { return nil }
            self = .external(id)
        } else {
            guard playbackID.utf8.count == 11,
                  playbackID.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil
            else { return nil }
            self = .youtube(playbackID)
        }
    }

    var playbackID: String {
        switch self {
        case .youtube(let id): return id
        case .external(let id): return id.storageKey
        }
    }
}

enum CatalogueCarrierKind: Equatable, Sendable {
    case studioAudio, declaredAudio, unknown, video
}

struct CatalogueCarrierCandidate: Equatable, Sendable {
    let playbackID: String
    let title: String
    let performers: [String]
    let album: String?
    let durationSeconds: Int?
    let isrc: String?
    let explicit: Bool?
    let kind: CatalogueCarrierKind
}

enum CatalogueCarrierRejection: String, Error, Sendable {
    case invalidCarrier, invalidRequest, unverifiedAudio, isrcMismatch
    case versionMismatch, titleMismatch, performerMismatch, releaseMismatch
    case missingCorroboration, durationMismatch, explicitMismatch
}

struct CatalogueAcceptedCarrier: Sendable {
    let catalogueID: String
    let carrierID: CatalogueCarrierID
    let exactISRC: Bool
    let matchedPrimary: Bool
}

enum CatalogueCarrierMatching {
    // S5 accepts canonical and correctly hyphenated ISRC forms. Unknown
    // codes do not establish a match and cannot bypass independent checks.
    private static func isrc(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        let upper = code.uppercased()
        let canonical: String
        if upper.range(of: "^[A-Z]{2}-[A-Z0-9]{3}-[0-9]{2}-[0-9]{5}$", options: .regularExpression) != nil {
            canonical = upper.replacingOccurrences(of: "-", with: "")
        } else { canonical = upper }
        guard canonical.utf8.count == 12,
              canonical.range(of: "^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$", options: .regularExpression) != nil else { return nil }
        return canonical
    }

    // Preserve the atomic expected names. Split a joined carrier row only
    // when every fragment is an independently credited performer.
    private static func creditKey(_ name: String) -> String {
        TextMatch.normalize(name.replacingOccurrences(of: #"\s+-\s*topic\s*$"#, with: "", options: [.regularExpression, .caseInsensitive]))
    }

    static func evaluate(_ wanted: CatalogueRecordingRequest, _ candidate: CatalogueCarrierCandidate) -> Result<CatalogueAcceptedCarrier, CatalogueCarrierRejection> {
        guard let id = CatalogueCarrierID(playbackID: candidate.playbackID),
              id.playbackID != wanted.catalogueID else { return .failure(.invalidCarrier) }
        let expected = wanted.performers.map(creditKey).filter { !$0.isEmpty }
        guard !wanted.catalogueID.isEmpty, let primary = expected.first,
              !TextMatch.normalize(wanted.title).isEmpty,
              wanted.durationSeconds.map({ $0 >= 0 && $0 <= Int.max / 1000 }) ?? true
        else { return .failure(.invalidRequest) }
        switch (id, candidate.kind) {
        case (.youtube, .studioAudio), (.external, .declaredAudio), (.external, .studioAudio): break
        default: return .failure(.unverifiedAudio)
        }
        let wantedCode = isrc(wanted.isrc), carrierCode = isrc(candidate.isrc)
        if let wantedCode, let carrierCode, wantedCode != carrierCode { return .failure(.isrcMismatch) }
        let exactCode = wantedCode != nil && wantedCode == carrierCode

        // Check both raw label and structured explicit evidence.
        if let w = wanted.explicit, let c = candidate.explicit, w != c { return .failure(.explicitMismatch) }
        if let w = wanted.explicit, !MusicVersionPolicy.isCompatible(candidateTitle: candidate.title, requestedExplicit: w) {
            return .failure(.explicitMismatch)
        }
        if let c = candidate.explicit, !MusicVersionPolicy.isCompatible(candidateTitle: candidate.title, requestedExplicit: c) {
            return .failure(.explicitMismatch)
        }
        guard TextMatch.sameRecordingVersion(wanted.title, candidate.title) else { return .failure(.versionMismatch) }
        guard TextMatch.recordingsMatch(wanted.title, candidate.title) else { return .failure(.titleMismatch) }

        let expectedSet = Set(expected)
        var observed = Set<String>()
        for row in candidate.performers {
            let whole = creditKey(row)
            if expectedSet.contains(whole) {
                observed.insert(whole)
                continue
            }
            let fragments = row.replacingOccurrences(of: #"(?i)\s+(?:featuring|feat\.?|ft\.?|&|x)\s+|,"#, with: "|", options: .regularExpression)
                .components(separatedBy: "|").map(creditKey)
            guard fragments.count > 1, fragments.allSatisfy({ !$0.isEmpty && expectedSet.contains($0) }) else {
                return .failure(.performerMismatch)
            }
            observed.formUnion(fragments)
        }
        guard !observed.isEmpty else { return .failure(.performerMismatch) }
        let primaryMatched = observed.contains(primary)
        let wAlbum = TextMatch.normalize(wanted.album ?? ""), cAlbum = TextMatch.normalize(candidate.album ?? "")
        let sameAlbum = !wAlbum.isEmpty && wAlbum == cAlbum
        if !wAlbum.isEmpty, !cAlbum.isEmpty, !sameAlbum { return .failure(.releaseMismatch) }
        if let duration = candidate.durationSeconds, duration < 0 || duration > Int.max / 1000 {
            return .failure(.durationMismatch)
        }
        if let w = wanted.durationSeconds, w > 0, let c = candidate.durationSeconds, c > 0 {
            let limit = primaryMatched ? max(8, w / 30) : 5
            guard abs(w - c) <= limit else { return .failure(.durationMismatch) }
            if !primaryMatched && !sameAlbum { return .failure(.missingCorroboration) }
        } else {
            // Secondary-only matches need both exact release and timing.
            guard primaryMatched && sameAlbum else { return .failure(.missingCorroboration) }
        }
        return .success(CatalogueAcceptedCarrier(catalogueID: wanted.catalogueID, carrierID: id,
                                                 exactISRC: exactCode, matchedPrimary: primaryMatched))
    }
}
