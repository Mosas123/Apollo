import Foundation

/// D3.1: a catalogue selection is evidence for recording identity, not a carrier.
/// Retain unknowns and full credit rows before projecting into the old UI model.
struct DeezerRecordingEvidence: Sendable {
    let catalogueID: String
    let rawTitle: String
    let titleVersion: String?
    let matchingTitle: String
    let performers: [CatalogArtist]
    let contributors: [DeezerDetailContributor]?
    let album: CatalogAlbumRef?
    let durationSeconds: Int?
    let isrc: String?
    let explicit: Bool?
    let readable: Bool?

    init(detail: DeezerTrackDetail, expectedID: Int64) throws {
        guard detail.valid else { throw DeezerDetailError.invalidEntity }
        guard expectedID > 0, detail.id == expectedID else { throw DeezerDetailError.identityMismatch }
        catalogueID = DeezerApolloMapper.id(.track, detail.id)
        rawTitle = detail.title
        titleVersion = detail.titleVersion
        matchingTitle = Self.versionedTitle(detail.title, version: detail.titleVersion)
        contributors = detail.contributors
        // Primary artist always leads. Only positively identified performer
        // roles are promoted; preserve unknown/writer/producer rows separately.
        // Atomic credit names are not split on commas or ampersands.
        var credits = [DeezerApolloMapper.artist(detail.artist)]
        var seen: Set<Int64> = [detail.artist.id]
        for credit in detail.contributors ?? [] {
            let role = credit.role?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            guard ["main", "featured", "featuring", "primary", "performer"].contains(role),
                  seen.insert(credit.id).inserted else { continue }
            credits.append(CatalogArtist(id: DeezerApolloMapper.id(.artist, credit.id),
                                         name: credit.name, artworkURL: nil))
        }
        performers = credits
        album = detail.album.map {
            CatalogAlbumRef(id: DeezerApolloMapper.id(.album, $0.id), title: $0.title,
                            artworkURL: DeezerApolloMapper.artwork($0.coverXL) ?? DeezerApolloMapper.artwork($0.coverBig))
        }
        durationSeconds = detail.duration
        isrc = DeezerApolloMapper.normalizedISRC(detail.isrc)
        explicit = detail.explicitLyrics
        readable = detail.readable
    }

    private static func versionedTitle(_ title: String, version: String?) -> String {
        guard let version else { return title }
        let clean = version.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = TextMatch.normalize(clean)
        guard !key.isEmpty else { return title }
        let titleKey = TextMatch.normalize(title)
        // Avoid appending a duplicate qualifier. Unknown version labels are
        // retained, not guessed to mean studio, clean or another recording.
        if titleKey == key || titleKey.hasSuffix(" " + key) { return title }
        return "\(title) (\(clean))"
    }

    /// Existing UI fields are nonoptional. Keep the richer evidence alongside
    /// the projection so unknown duration/explicit are not treated as facts.
    var catalogueTrack: CatalogTrack {
        CatalogTrack(id: catalogueID, source: .deezer, title: matchingTitle,
                     artists: performers, album: album,
                     durationMS: (durationSeconds ?? 0) * 1000, isrc: isrc,
                     artworkURL: album?.artworkURL, externalURL: nil,
                     isExplicit: explicit ?? true, explicitClassification: explicit)
    }
}

/// Lazy enrichment of a selected catalogue row; no automatic audio requests.
/// Playback uses this injected client without coupling detail requests to UI composition.
struct DeezerRecordingEvidenceLoader: Sendable {
    let catalogue: DeezerUnifiedCatalogue

    func load(trackID: Int64) async throws -> DeezerRecordingEvidence {
        try Task.checkCancellation()
        guard case .track(let detail) = try await catalogue.detail(.track, id: trackID) else {
            throw DeezerHTTPError.invalidResponse
        }
        try Task.checkCancellation()
        return try DeezerRecordingEvidence(detail: detail, expectedID: trackID)
    }
}


extension DeezerRecordingEvidence {
    var carrierRequest: CatalogueRecordingRequest {
        CatalogueRecordingRequest(catalogueID: catalogueID, title: matchingTitle,
                                  performers: performers.map(\.name), album: album?.title,
                                  durationSeconds: durationSeconds, isrc: isrc, explicit: explicit)
    }
}
