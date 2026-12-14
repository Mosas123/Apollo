import Foundation
import GRDB

enum DeezerLibraryExportError: Error, Equatable {
    case invalidSelection, missingSong, missingPlaylist
}

/// Read-only export of an explicitly selected set of canonical songs and local
/// playlists. GRDB's reader supplies a consistent view of all tables. Include
/// all members of selected playlists or fail; never silently drop foreign rows.
enum DeezerLibraryExport {
    static func data(songIDs: Set<String>, playlistIDs: Set<String>,
                     in db: Database) throws -> Data {
        let max = DeezerLibrarySnapshotPolicy.maxRows
        guard songIDs.count <= max, playlistIDs.count <= max else {
            throw DeezerLibrarySnapshotError.oversized
        }
        guard songIDs.allSatisfy({ DeezerPlaybackBoundary.trackID($0) != nil }),
              playlistIDs.allSatisfy({ key in
                  !key.isEmpty && key.utf8.count <= 512 && !key.contains(":") &&
                  !key.unicodeScalars.contains(where: {
                      CharacterSet.whitespacesAndNewlines.contains($0) ||
                      CharacterSet.controlCharacters.contains($0)
                  })
              }) else { throw DeezerLibraryExportError.invalidSelection }
        var allSongIDs = songIDs
        var playlists: [PlaylistEntity] = []
        var maps: [PlaylistSongMap] = []
        for key in playlistIDs.sorted() {
            try Task.checkCancellation()
            guard let row = try PlaylistEntity.fetchOne(db,key:key) else {
                throw DeezerLibraryExportError.missingPlaylist
            }
            guard row.isEditable, !row.isAutoSync, row.browseId == nil else {
                throw DeezerLibrarySnapshotError.invalidRow
            }
            playlists.append(row)
            // Limit before materializing; one excess row establishes overflow.
            let remaining = max - maps.count
            let members = try PlaylistSongMap.fetchAll(db,
                sql:"SELECT * FROM playlist_song_map WHERE playlist_id = ? ORDER BY position, song_id LIMIT ?",
                arguments:[key,remaining+1])
            guard members.count <= remaining else { throw DeezerLibrarySnapshotError.oversized }
            for member in members {
                guard DeezerPlaybackBoundary.trackID(member.songId) != nil,
                      member.setVideoId == nil else { throw DeezerLibrarySnapshotError.invalidRow }
                allSongIDs.insert(member.songId)
                guard allSongIDs.count <= max else { throw DeezerLibrarySnapshotError.oversized }
            }
            maps.append(contentsOf:members)
        }
        var songs: [SongEntity] = []
        for key in allSongIDs.sorted() {
            try Task.checkCancellation()
            guard let row = try SongEntity.fetchOne(db,key:key) else {
                throw DeezerLibraryExportError.missingSong
            }
            _ = try DeezerLibraryIdentity.seed(from:row)
            songs.append(row)
        }
        try Task.checkCancellation()
        let snapshot = try DeezerLibrarySnapshotPolicy.make(songs:songs,playlists:playlists,memberships:maps)
        let data = try DeezerLibrarySnapshotPolicy.encode(snapshot)
        try Task.checkCancellation()
        return data
    }
}
