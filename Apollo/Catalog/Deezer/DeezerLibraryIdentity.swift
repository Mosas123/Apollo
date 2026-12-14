import Foundation

enum DeezerLibraryIdentityError: Error, Equatable {
    case invalidIdentity, conflictingStoredRow
}

/// The old song table can retain a display summary, but does not preserve
/// atomic contributor IDs, album ID, ISRC or unknown explicit/duration state.
/// A seed is not recording evidence and must never be used as such.
struct DeezerLibraryTrackSeed: Equatable, Sendable {
    let trackID: Int64
    let catalogueID: String
    let title: String
    let artistLabel: String?
    let albumLabel: String?
    let duration: Int
    let artworkURL: String?
}

enum DeezerLibraryIdentity {
    /// No carrier aliases or ISRC-based library merging. Distinct Deezer
    /// editions keep their own canonical IDs, even when recordings coincide.
    static func trackKey(_ evidence: DeezerRecordingEvidence) throws -> String {
        guard DeezerPlaybackBoundary.trackID(evidence.catalogueID) != nil else {
            throw DeezerLibraryIdentityError.invalidIdentity
        }
        return evidence.catalogueID
    }

    /// Build a row for the existing song schema without DB writes. Preserve
    /// user-owned state for the same canonical key only; no legacy migration.
    static func songRow(from evidence: DeezerRecordingEvidence,
                        existing: SongEntity? = nil, now: Date) throws -> SongEntity {
        let key = try trackKey(evidence)
        if let existing {
            guard existing.id == key, !existing.isEpisode, !existing.isUploaded, !existing.isVideo else {
                throw DeezerLibraryIdentityError.conflictingStoredRow
            }
        }
        let track = evidence.catalogueTrack
        var row = SongEntity.merging(existing: existing, id: key, title: track.title,
            artistName: track.artists.map(\.name).joined(separator: ", "),
            albumName: track.album?.title, duration: track.durationMS / 1000,
            thumbnailUrl: track.artworkURL?.absoluteString, isExplicit: track.isExplicit)
        // Existing generic merge favors stored labels and makes explicit sticky.
        // Deezer details are canonical; update known fields, preserve unknowns.
        if !track.artists.isEmpty { row.artistName = track.artists.map(\.name).joined(separator: ", ") }
        if let album = track.album { row.albumName = album.title }
        // The UI projection defaults an unknown explicit flag to true.
        // Do not let that conservative display default overwrite saved state.
        row.isExplicit = evidence.explicit ?? existing?.isExplicit ?? track.isExplicit
        row.createDate = existing?.createDate ?? now
        row.modifyDate = now
        return row
    }

    /// Restoring a stored label does not recover structured credits. The
    /// future composition must lazily fetch the exact canonical track detail.
    static func seed(from row: SongEntity) throws -> DeezerLibraryTrackSeed {
        guard let id = DeezerPlaybackBoundary.trackID(row.id),
              !row.isEpisode, !row.isUploaded, !row.isVideo, row.duration >= 0 else {
            throw DeezerLibraryIdentityError.invalidIdentity
        }
        return .init(trackID: id, catalogueID: row.id, title: row.title,
                     artistLabel: row.artistName, albumLabel: row.albumName,
                     duration: row.duration, artworkURL: row.thumbnailUrl)
    }
}
