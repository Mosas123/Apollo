import Foundation
import GRDB

/// Identity used to collapse the same recording across providers. ISRC is the
/// strongest key; MBID is next; the fallback is deliberately conservative.
struct CatalogIdentity: Hashable, Sendable {
    let key: String
    let isrc: String?
    let mbid: String?

    static func resolve(track: CatalogTrack, enrichment: CatalogEnrichment = CatalogEnrichment()) -> CatalogIdentity {
        if let isrc = (enrichment.isrc ?? track.isrc)?.uppercased(), !isrc.isEmpty {
            return CatalogIdentity(key: "isrc:\(isrc)", isrc: isrc, mbid: nil)
        }
        if let mbid = enrichment.mbid, !mbid.isEmpty {
            return CatalogIdentity(key: "mbid:\(mbid)", isrc: nil, mbid: mbid)
        }

        let title = TextMatch.normalizeTitle(track.title)
        let artist = track.artists.first.map { TextMatch.normalizeArtist($0.name) } ?? ""
        let durationBucket = track.durationMS > 0 ? track.durationMS / 2000 : 0
        let edition = editionToken(track.title)
        return CatalogIdentity(
            key: "fallback:\(title)|\(artist)|\(durationBucket)|\(edition)",
            isrc: nil,
            mbid: nil
        )
    }

    /// Live/remix/remaster versions must not collapse into the studio cut when
    /// there is no ISRC/MBID to prove they are the same recording.
    private static func editionToken(_ title: String) -> String {
        let lower = title.lowercased()
        let markers = [
            "live", "remix", "remaster", "acoustic", "instrumental",
            "sped up", "slowed", "demo", "session", "edit", "version"
        ]
        return markers.filter { lower.contains($0) }.sorted().joined(separator: ",")
    }
}

struct CanonicalTrack: Identifiable, Sendable {
    let id: String
    var track: CatalogTrack
    var enrichment: CatalogEnrichment
    var sources: Set<CatalogSource>
}

/// In-memory canonical store. UI/DB persistence will land in a later phase.
actor CatalogMerger {
    static let shared = CatalogMerger()

    private var records: [String: CanonicalTrack] = [:]
    private let maxEntries = 2048

    func merge(_ track: CatalogTrack, enrichment: CatalogEnrichment = CatalogEnrichment()) async -> CanonicalTrack {
        let identity = CatalogIdentity.resolve(track: track, enrichment: enrichment)

        var effectiveEnrichment = enrichment
        var storedSources: Set<CatalogSource> = []
        if let stored = try? await DatabaseService.shared.fetchOne(
            CatalogIdentityEntity.self,
            key: identity.key
        ) {
            effectiveEnrichment = stored.enrichment.merged(with: enrichment)
            if let source = CatalogSource(rawValue: stored.source) {
                storedSources.insert(source)
            }
        }

        let record: CanonicalTrack
        if var existing = records[identity.key] {
            existing.sources.formUnion(storedSources)
            existing.sources.insert(track.source)
            existing.enrichment = existing.enrichment.merged(with: effectiveEnrichment)
            existing.track = existing.track.applying(existing.enrichment)
            record = existing
            records[identity.key] = existing
        } else {
            if records.count >= maxEntries { records.removeAll(keepingCapacity: true) }
            record = CanonicalTrack(
                id: identity.key,
                track: track.applying(effectiveEnrichment),
                enrichment: effectiveEnrichment,
                sources: storedSources.union([track.source])
            )
            records[identity.key] = record
        }

        try? await DatabaseService.shared.save(entity(from: record))
        return record
    }

    private func entity(from record: CanonicalTrack) -> CatalogIdentityEntity {
        CatalogIdentityEntity(
            id: record.id,
            source: record.track.source.rawValue,
            title: record.track.title,
            artistNames: record.track.artists.map(\.name).joined(separator: "\n"),
            albumTitle: record.track.album?.title,
            durationMS: record.track.durationMS,
            isrc: record.track.isrc,
            mbid: record.enrichment.mbid,
            artworkURL: record.track.artworkURL?.absoluteString,
            genre: record.enrichment.genre,
            releaseDate: record.enrichment.releaseDate,
            spotifyID: record.track.source == .spotify ? record.track.id : nil,
            youtubeID: record.track.source == .youtube ? record.track.id : nil,
            updatedAt: Date()
        )
    }

    func record(for identity: CatalogIdentity) -> CanonicalTrack? {
        records[identity.key]
    }

    func reset() {
        records.removeAll(keepingCapacity: true)
    }
}

enum CatalogIdentityStore {
    /// Cache supplemental metadata by the exact canonical Deezer ID, not a
    /// cross-provider ISRC/fuzzy key. Never inherit an old Spotify record.
    static func deezerEnrichment(for track: CatalogTrack, now: Date = Date()) async -> CatalogEnrichment? {
        guard track.source == .deezer,
              DeezerPlaybackBoundary.trackID(track.id) != nil,
              let row = try? await DatabaseService.shared.fetchOne(CatalogIdentityEntity.self,key:track.id),
              row.source == CatalogSource.deezer.rawValue,
              row.spotifyID == nil, row.youtubeID == nil,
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
            genre:genre,releaseDate:date,spotifyID:nil,youtubeID:nil,updatedAt:now))
    }

    /// ISRC previously persisted for a Spotify track, used to strengthen audio
    /// matching without another network request.
    static func isrc(forSpotifyTrackID id: String) async -> String? {
        let rows = try? await DatabaseService.shared.fetchAll(
            CatalogIdentityEntity.self,
            sql: "SELECT * FROM catalog_identity WHERE spotify_id = ? LIMIT 1",
            arguments: [id]
        )
        return rows?.first?.isrc
    }

    /// Enriched genre for a Spotify track, used by radio only when MusicBrainz
    /// has no artist tags. Never triggers a new network request.
    static func genre(forSpotifyTrackID id: String) async -> String? {
        let rows = try? await DatabaseService.shared.fetchAll(
            CatalogIdentityEntity.self,
            sql: "SELECT * FROM catalog_identity WHERE spotify_id = ? AND genre IS NOT NULL LIMIT 1",
            arguments: [id]
        )
        return rows?.first?.genre
    }
}
