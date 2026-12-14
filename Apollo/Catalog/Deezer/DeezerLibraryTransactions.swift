import Foundation
import GRDB

enum DeezerLibraryTransactionError: Error, Equatable {
    case transactionRequired, orphanMembership, invalidTimestamp
}

struct DeezerLibraryRestoreResult: Equatable, Sendable {
    let insertedSongs: Int
    let insertedPlaylists: Int
    let insertedMemberships: Int
    let existingSongs: Int
    let existingPlaylists: Int
}

/// Real GRDB operations. Call only inside a writer transaction. No network,
/// migration, deletes, carrier aliases or automatic sync.
enum DeezerLibraryTransactions {
    static func saveRecording(_ evidence: DeezerRecordingEvidence, in db: Database,
                              now: Date) throws -> SongEntity {
        guard db.isInsideTransaction else { throw DeezerLibraryTransactionError.transactionRequired }
        guard now.timeIntervalSinceReferenceDate.isFinite else { throw DeezerLibraryTransactionError.invalidTimestamp }
        let key = try DeezerLibraryIdentity.trackKey(evidence)
        let old = try SongEntity.fetchOne(db,key:key)
        let row = try DeezerLibraryIdentity.songRow(from:evidence,existing:old,now:now)
        if old == nil {
            try rejectOrphanMembership(db, column:"song_id", key:key)
            try row.insert(db)
        } else {
            try row.update(db)
        }
        return row
    }

    /// Restore only missing rows. Existing same-ID songs are validated, never
    /// overwritten; existing playlists and their memberships are never merged.
    /// Snapshot validation and all conflict checks occur in the same writer.
    static func restore(_ snapshot: DeezerLibrarySnapshot, in db: Database,
                        now: Date) throws -> DeezerLibraryRestoreResult {
        guard db.isInsideTransaction else { throw DeezerLibraryTransactionError.transactionRequired }
        guard now.timeIntervalSinceReferenceDate.isFinite else { throw DeezerLibraryTransactionError.invalidTimestamp }
        try DeezerLibrarySnapshotPolicy.validate(snapshot)
        var existingSongs = Set<String>()
        var existingPlaylists = Set<String>()
        for s in snapshot.songs {
            if let old = try SongEntity.fetchOne(db,key:s.id) {
                _ = try DeezerLibraryIdentity.seed(from:old)
                existingSongs.insert(s.id)
            } else {
                try rejectOrphanMembership(db,column:"song_id",key:s.id)
            }
        }
        for p in snapshot.playlists {
            if try PlaylistEntity.fetchOne(db,key:p.id) != nil {
                existingPlaylists.insert(p.id)
            } else {
                try rejectOrphanMembership(db,column:"playlist_id",key:p.id)
            }
        }
        let plan = try DeezerLibrarySnapshotPolicy.preview(snapshot,
            existingCanonicalSongIDs:existingSongs,existingPlaylistIDs:existingPlaylists)
        for s in plan.songsToInsert {
            let row = SongEntity(id:s.id,title:s.title,artistName:s.artistLabel,albumName:s.albumLabel,
                duration:s.duration,thumbnailUrl:nil,liked:s.liked,totalPlayTime:s.totalPlayTime,
                inLibrary:s.inLibrary,libraryAddToken:"",libraryRemoveToken:"",
                isEpisode:false,isUploaded:false,isVideo:false,createDate:now,modifyDate:now,
                isExplicit:s.explicitDisplayFlag)
            try row.insert(db)
        }
        for p in plan.playlistsToInsert {
            let row = PlaylistEntity(id:p.id,browseId:nil,name:p.name,thumbnailUrl:nil,
                isEditable:true,bookmarkedAt:now,remoteSongCount:nil,isAutoSync:false)
            try row.insert(db)
        }
        for m in plan.membershipsToInsert {
            let row = PlaylistSongMap(id:nil,playlistId:m.playlistID,songId:m.songID,
                position:m.position,setVideoId:nil)
            try row.insert(db)
        }
        return .init(insertedSongs:plan.songsToInsert.count,insertedPlaylists:plan.playlistsToInsert.count,
            insertedMemberships:plan.membershipsToInsert.count,existingSongs:plan.existingSongIDs.count,
            existingPlaylists:plan.existingPlaylistIDs.count)
    }

    private static func rejectOrphanMembership(_ db: Database, column: String, key: String) throws {
        // Only the two fixed column names supplied by this type are legal.
        precondition(column == "song_id" || column == "playlist_id")
        if try Int.fetchOne(db,sql:"SELECT 1 FROM playlist_song_map WHERE \(column) = ? LIMIT 1",
                            arguments:[key]) != nil {
            throw DeezerLibraryTransactionError.orphanMembership
        }
    }
}
