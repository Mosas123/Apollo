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


/// Explicit local user intent. Unlike and remove-from-library do not
/// delete the recording, history, playlist memberships, or downloaded bytes.
enum DeezerLibraryAction: Sendable, Equatable {
    case favorite(Bool), library(Bool)

    var requiresEvidence: Bool {
        switch self {
        case .favorite(let value), .library(let value): return value
        }
    }
}

extension DeezerLibraryTransactions {
    /// Positive actions require exact canonical detail evidence. Negative
    /// actions are local-only and never insert a missing song.
    static func apply(_ action: DeezerLibraryAction, key: String,
                      evidence: DeezerRecordingEvidence?, in db: Database,
                      now: Date) throws -> SongEntity? {
        guard db.isInsideTransaction else { throw DeezerLibraryTransactionError.transactionRequired }
        guard now.timeIntervalSinceReferenceDate.isFinite else { throw DeezerLibraryTransactionError.invalidTimestamp }
        guard DeezerPlaybackBoundary.trackID(key) != nil else { throw DeezerLibraryIdentityError.invalidIdentity }
        if let evidence, try DeezerLibraryIdentity.trackKey(evidence) != key {
            throw DeezerLibraryIdentityError.invalidIdentity
        }
        var row: SongEntity
        if action.requiresEvidence {
            guard let evidence else { throw DeezerLibraryIdentityError.invalidIdentity }
            row = try saveRecording(evidence,in:db,now:now)
        } else {
            guard let existing = try SongEntity.fetchOne(db,key:key) else { return nil }
            _ = try DeezerLibraryIdentity.seed(from:existing)
            row = existing
        }
        switch action {
        case .favorite(let value): row.liked = value
        case .library(let value): row.inLibrary = value ? (row.inLibrary ?? now) : nil
        }
        row.modifyDate = now
        try row.update(db)
        return row
    }
}


enum DeezerLocalPlaylistError: Error, Equatable {
    case invalidPlaylist, invalidName, invalidMembership, tooManyPlaylists, positionOverflow
}

struct DeezerLocalPlaylistChoice: Identifiable, Sendable, Equatable {
    let id: String
    let name: String
    let containsTrack: Bool
}

enum DeezerLocalPlaylistAction: Sendable, Equatable {
    case add(String), remove(String), create(String)
}

extension DeezerLibraryTransactions {
    private static func localPlaylist(_ key: String, in db: Database) throws -> PlaylistEntity {
        guard !key.isEmpty, key.utf8.count <= 512, !key.contains(":"),
              !key.unicodeScalars.contains(where:{ CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0) }),
              let p = try PlaylistEntity.fetchOne(db,key:key), p.isEditable,
              p.browseId == nil, !p.isAutoSync else {
            throw DeezerLocalPlaylistError.invalidPlaylist
        }
        return p
    }

    static func localPlaylistChoices(for key: String, in db: Database) throws -> [DeezerLocalPlaylistChoice] {
        guard DeezerPlaybackBoundary.trackID(key) != nil else { throw DeezerLibraryIdentityError.invalidIdentity }
        let playlists = try PlaylistEntity.fetchAll(db,sql:
            "SELECT * FROM playlist WHERE browse_id IS NULL AND is_editable = 1 AND is_auto_sync = 0 ORDER BY name COLLATE NOCASE, id LIMIT 251")
        guard playlists.count <= 250 else { throw DeezerLocalPlaylistError.tooManyPlaylists }
        return try playlists.map { p in
            _ = try localPlaylist(p.id,in:db)
            let m = try PlaylistSongMap.fetchOne(db,sql:
                "SELECT * FROM playlist_song_map WHERE playlist_id = ? AND song_id = ?",arguments:[p.id,key])
            guard m?.setVideoId == nil else { throw DeezerLocalPlaylistError.invalidMembership }
            return .init(id:p.id,name:p.name,containsTrack:m != nil)
        }
    }

    /// Append once, or remove exactly the specified canonical membership.
    /// The existing schema has UNIQUE(playlist_id,song_id); imported remote
    /// duplicate positions are intentionally not reproduced in local lists.
    /// Creation and first append are one transaction. Mixed local lists are
    /// preserved; no remote sync, history changes, renumbering or deletion.
    static func applyPlaylist(_ action: DeezerLocalPlaylistAction, key: String,
                              evidence: DeezerRecordingEvidence?, in db: Database,
                              now: Date) throws {
        guard db.isInsideTransaction else { throw DeezerLibraryTransactionError.transactionRequired }
        guard now.timeIntervalSinceReferenceDate.isFinite else { throw DeezerLibraryTransactionError.invalidTimestamp }
        guard DeezerPlaybackBoundary.trackID(key) != nil else { throw DeezerLibraryIdentityError.invalidIdentity }
        if let evidence, try DeezerLibraryIdentity.trackKey(evidence) != key {
            throw DeezerLibraryIdentityError.invalidIdentity
        }
        let playlistID: String
        switch action {
        case .create(let rawName):
            let name = rawName.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !name.isEmpty, name.utf8.count <= 256,
                  !name.unicodeScalars.contains(where:{ CharacterSet.controlCharacters.contains($0) }) else {
                throw DeezerLocalPlaylistError.invalidName
            }
            guard evidence != nil else { throw DeezerLibraryIdentityError.invalidIdentity }
            playlistID = UUID().uuidString
            try PlaylistEntity(id:playlistID,browseId:nil,name:name,thumbnailUrl:nil,
                isEditable:true,bookmarkedAt:now,remoteSongCount:nil,isAutoSync:false).insert(db)
        case .add(let id), .remove(let id):
            _ = try localPlaylist(id,in:db)
            playlistID = id
        }
        let existing = try PlaylistSongMap.fetchOne(db,sql:
            "SELECT * FROM playlist_song_map WHERE playlist_id = ? AND song_id = ?",arguments:[playlistID,key])
        guard existing?.setVideoId == nil else { throw DeezerLocalPlaylistError.invalidMembership }
        if case .remove = action {
            if let existing {
                _ = try existing.delete(db)
            }
            return
        }
        guard let evidence else { throw DeezerLibraryIdentityError.invalidIdentity }
        _ = try saveRecording(evidence,in:db,now:now)
        guard existing == nil else { return }
        let last = try Int.fetchOne(db,sql:"SELECT MAX(position) FROM playlist_song_map WHERE playlist_id = ?",
                                    arguments:[playlistID]) ?? -1
        guard last >= -1, last < Int.max else { throw DeezerLocalPlaylistError.positionOverflow }
        try PlaylistSongMap(id:nil,playlistId:playlistID,songId:key,position:last+1,setVideoId:nil).insert(db)
    }
}
