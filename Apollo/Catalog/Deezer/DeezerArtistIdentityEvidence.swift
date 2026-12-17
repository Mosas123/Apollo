import Foundation

extension DeezerRecordingEvidence {
    /// Strict sole credit from exact detail. Missing or ambiguous contributor
    /// data is not a sole credit; this intentionally does not use UI names.
    var artistIdentityRecording: CatalogArtistIdentityPolicy.NativeRecording? {
        guard performers.count == 1, let primary = performers.first,
              let contributors, !contributors.isEmpty,
              let artistID = Self.identityID(primary.id, kind: "artist"),
              let album, let albumID = Self.identityID(album.id, kind: "album"),
              let code = isrc, let seconds = durationSeconds, seconds > 0,
              seconds <= Int.max / 1000,
              contributors.allSatisfy({ $0.id == artistID && $0.valid }),
              contributors.contains(where: {
                  ["main", "primary"].contains($0.role?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "")
              })
        else { return nil }
        return .init(albumID: albumID, artistID: artistID, isrc: code, title: matchingTitle,
                     durationMS: seconds * 1000)
    }

    private static func identityID(_ key: String, kind: String) -> Int64? {
        let prefix = "deezer:\(kind):"
        guard key.hasPrefix(prefix) else { return nil }
        let raw = String(key.dropFirst(prefix.count))
        guard let id = Int64(raw), id > 0, String(id) == raw else { return nil }
        return id
    }
}

extension DeezerRecordingEvidenceLoader {
    /// Explicitly scoped to an artist and optionally one selected track.
    /// Reuses the existing catalogue transport/cache. No screen invokes this yet.
    func artistIdentity(artistID: Int64, selectedTrackID: Int64? = nil,
                        musicBrainz: MusicBrainzClient = .init()) async throws
        -> CatalogArtistIdentityPolicy.Decision {
        try Task.checkCancellation()
        guard artistID > 0 else { return .unknown }
        var native: CatalogArtistIdentityPolicy.NativeRecording?
        if let trackID = selectedTrackID {
            guard trackID > 0 else { return .unknown }
            let selected = try await load(trackID: trackID)
            native = selected.artistIdentityRecording
        }
        return try await musicBrainz.artistIdentity(deezerArtistID: artistID, nativeRecording: native)
    }
}
