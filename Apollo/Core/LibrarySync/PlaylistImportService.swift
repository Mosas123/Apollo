import Foundation
import GRDB

struct PlaylistImportSummary: Sendable, Equatable {
    let playlistID: String
    let playlistName: String
    let imported: Int
    let skipped: Int
}

enum PlaylistImportError: Error, LocalizedError {
    case unreadableFile
    case noMatches

    var errorDescription: String? {
        switch self {
        case .unreadableFile: return "The selected file could not be read."
        case .noMatches: return "No songs from the file could be matched in the catalogue."
        }
    }
}

/// Imports a CSV exported by Exportify/Soundiiz into a local Apollo playlist.
/// It never downloads audio and never trusts a CSV URL as a stream source.
struct PlaylistImportService: Sendable {
    private static let maximumNetworkLookups = 80

    func importFile(at url: URL) async throws -> PlaylistImportSummary {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        guard let data = Self.readData(at: url) else {
            throw PlaylistImportError.unreadableFile
        }
        let file = try PlaylistCSVImporter().parse(
            data: data,
            fileName: url.lastPathComponent
        )

        guard let catalogue = DeezerNativeTransport.sharedCatalogue else { throw CatalogError.unsupported }
        var songs: [DeezerRecordingEvidence] = []
        var seen = Set<String>()
        var skipped = 0
        var lookups = 0

        for row in file.rows {
            try Task.checkCancellation()
            let song: DeezerRecordingEvidence?
            if lookups < Self.maximumNetworkLookups {
                lookups += 1
                song = try await Self.lookup(row,catalogue:catalogue)
            } else {
                song = nil
            }

            guard let song else {
                skipped += 1
                continue
            }
            guard seen.insert(song.catalogueID).inserted else {
                skipped += 1
                continue
            }
            songs.append(song)
        }

        guard !songs.isEmpty else { throw PlaylistImportError.noMatches }
        let importedSongs = songs

        let playlistID = UUID().uuidString
        let playlist = PlaylistEntity(
            id: playlistID,
            browseId: nil,
            name: file.name,
            thumbnailUrl: songs.first?.album?.artworkURL?.absoluteString,
            isEditable: true,
            bookmarkedAt: Date(),
            remoteSongCount: importedSongs.count
        )

        try Task.checkCancellation()
        do {
            try await DatabaseService.shared.write { db in
                try playlist.save(db)
                for (position, song) in importedSongs.enumerated() {
                    _ = try DeezerLibraryTransactions.saveRecording(song,in:db,now:Date())
                    try PlaylistSongMap(
                        id: nil,
                        playlistId: playlistID,
                        songId: song.catalogueID,
                        position: position,
                        setVideoId: nil
                    ).insert(db)
                }
            }
        } catch {
            Log.sync.error("Playlist CSV import failed: \(error)")
            throw error
        }

        return PlaylistImportSummary(
            playlistID: playlistID,
            playlistName: file.name,
            imported: importedSongs.count,
            skipped: skipped
        )
    }

    private static func readData(at url: URL) -> Data? {
        if let data = try? Data(contentsOf: url) {
            return data
        }
        var coordinatedData: Data?
        var coordinatorError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinatorError) { coordinatedURL in
            coordinatedData = try? Data(contentsOf: coordinatedURL)
        }
        return coordinatedData
    }

    private static func matches(_ track: CatalogTrack, row: PlaylistCSVRow) -> Bool {
        guard !row.artist.isEmpty,
              TextMatch.normalize(track.title) == TextMatch.normalize(row.title),
              track.artists.contains(where: { TextMatch.normalizeArtist($0.name) == TextMatch.normalizeArtist(row.artist) }),
              MusicVersionPolicy.isCompatible(candidateTitle:track.title,requestedExplicit:row.isExplicit)
        else { return false }
        if let album = row.album, TextMatch.normalize(album) != TextMatch.normalize(track.album?.title ?? "") { return false }
        if row.durationSeconds > 0 {
            guard track.durationMS > 0,
                  abs(Double(track.durationMS) / 1000 - Double(row.durationSeconds)) <= 3 else { return false }
        }
        if row.isExplicit && !track.isExplicit { return false }
        return true
    }

    private static func lookup(_ row: PlaylistCSVRow, catalogue: DeezerUnifiedCatalogue) async throws -> DeezerRecordingEvidence? {
        guard !row.artist.isEmpty else { return nil }
        if let code = DeezerApolloMapper.normalizedISRC(row.isrc) {
            guard case .track(let detail) = try await catalogue.exact(.isrc(code)) else {
                throw CatalogError.invalidResponse
            }
            let evidence = try DeezerRecordingEvidence(detail:detail,expectedID:detail.id)
            guard evidence.isrc == code, matches(evidence.catalogueTrack,row:row) else { return nil }
            return evidence
        }
        let query = [row.title,row.artist].joined(separator:" ")
        let window = try DeezerPageWindow(limit:8)
        guard case .tracks(let page) = try await catalogue.search(.track,query:query,window:window) else {
            throw CatalogError.invalidResponse
        }
        let candidates = page.items.map(DeezerApolloMapper.track).filter { matches($0,row:row) }
        guard candidates.count == 1, let candidate = candidates.first,
              let id = DeezerPlaybackBoundary.trackID(candidate.id) else { return nil }
        let evidence = try await DeezerRecordingEvidenceLoader(catalogue:catalogue).load(trackID:id)
        return matches(evidence.catalogueTrack,row:row) ? evidence : nil
    }
}
