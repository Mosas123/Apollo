import Foundation
import GRDB

enum CatalogIdentityStore {
    /// Cache supplemental metadata by the exact canonical Deezer ID, not a
    /// cross-provider ISRC/fuzzy key. Never inherit an unrelated record.
    static func deezerEnrichment(for track: CatalogTrack, now: Date = Date()) async -> CatalogEnrichment? {
        guard track.source == .deezer,
              DeezerPlaybackBoundary.trackID(track.id) != nil,
              let row = try? await DatabaseService.shared.fetchOne(CatalogIdentityEntity.self,key:track.id),
              row.source == CatalogSource.deezer.rawValue,
              row.youtubeID == nil,
              row.title == track.title,
              row.artistNames == track.artists.map(\.name).joined(separator:"\n"),
              row.albumTitle == track.album?.title,
              row.durationMS == track.durationMS, row.isrc == track.isrc,
              now.timeIntervalSince(row.updatedAt) >= 0,
              now.timeIntervalSince(row.updatedAt) < 24 * 60 * 60 else { return nil }
        // This dedicated row stores only Apple supplemental artwork/genre/date
        // and the exact-ISRC MusicBrainz recording ID, never primary artwork.
        var extra = row.enrichment
        extra.isrc = nil
        if track.isrc == nil || extra.mbid.flatMap({ UUID(uuidString:$0) }) == nil { extra.mbid = nil }
        return extra
    }

    static func saveDeezerEnrichment(_ extra: CatalogEnrichment, for track: CatalogTrack,
                                     now: Date = Date()) async throws {
        guard track.source == .deezer, DeezerPlaybackBoundary.trackID(track.id) != nil else {
            throw CatalogError.invalidResponse
        }
        let mbid = track.isrc == nil ? nil : extra.mbid.flatMap { UUID(uuidString:$0) == nil ? nil : $0 }
        let artwork = extra.artworkSource == .apple ? extra.artworkURL?.absoluteString : nil
        let genre = extra.genreSource == .apple ? extra.genre : nil
        let date = extra.releaseDateSource == .apple ? extra.releaseDate : nil
        // Do not persist a completely empty result (network failure is not
        // negative identity evidence).
        guard mbid != nil || artwork != nil || genre != nil || date != nil else { return }
        try Task.checkCancellation()
        try await DatabaseService.shared.save(CatalogIdentityEntity(
            id:track.id,source:CatalogSource.deezer.rawValue,title:track.title,
            artistNames:track.artists.map(\.name).joined(separator:"\n"),albumTitle:track.album?.title,
            durationMS:track.durationMS,isrc:track.isrc,mbid:mbid,artworkURL:artwork,
            genre:genre,releaseDate:date,youtubeID:nil,updatedAt:now))
    }
}
