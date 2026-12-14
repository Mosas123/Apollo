import Foundation

enum DeezerLibrarySnapshotError: Error, Equatable {
    case unsupportedVersion, oversized, invalidRow, duplicateKey, missingReference
}

/// Experimental metadata-only snapshot. No audio files, remote tokens,
/// carrier identities, signed stream URLs or provider migration maps.
struct DeezerLibrarySnapshot: Codable, Equatable {
    let version: Int
    let songs: [Song]
    let playlists: [Playlist]
    let memberships: [Membership]

    struct Song: Codable, Equatable {
        let id: String
        let title: String
        let artistLabel: String?
        let albumLabel: String?
        let duration: Int
        let liked: Bool
        let inLibrary: Date?
        let totalPlayTime: Int64
        let explicitDisplayFlag: Bool
    }
    struct Playlist: Codable, Equatable {
        let id: String
        let name: String
    }
    struct Membership: Codable, Equatable {
        let playlistID: String
        let songID: String
        let position: Int
    }
}

/// Preview only. The future GRDB transaction must re-read current rows and
/// revalidate this plan; this does not authorize a write or audio restore.
struct DeezerLibraryRestorePreview {
    let songsToInsert: [DeezerLibrarySnapshot.Song]
    let playlistsToInsert: [DeezerLibrarySnapshot.Playlist]
    let membershipsToInsert: [DeezerLibrarySnapshot.Membership]
    let existingSongIDs: [String]
    let existingPlaylistIDs: [String]
}

enum DeezerLibrarySnapshotPolicy {
    static let maxRows = 25_000
    static let maxBytes = 8 * 1024 * 1024

    private static func validText(_ value: String, max: Int = 2048) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        value.utf8.count <= max &&
        !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    private static func localID(_ id: String) -> Bool {
        validText(id,max:512) && !id.contains(":") &&
        !id.unicodeScalars.contains { CharacterSet.whitespacesAndNewlines.contains($0) }
    }

    private struct MembershipKey: Hashable {
        let playlist: String
        let song: String
    }
    private struct PositionKey: Hashable {
        let playlist: String
        let position: Int
    }

    /// Caller passes only the explicitly selected canonical songs and local
    /// playlists. An incomplete/mixed selection fails, never purges anything.
    static func make(songs: [SongEntity], playlists: [PlaylistEntity],
                     memberships: [PlaylistSongMap]) throws -> DeezerLibrarySnapshot {
        guard songs.count <= maxRows, playlists.count <= maxRows, memberships.count <= maxRows else {
            throw DeezerLibrarySnapshotError.oversized
        }
        let s = try songs.map { row -> DeezerLibrarySnapshot.Song in
            let seed = try DeezerLibraryIdentity.seed(from:row)
            return .init(id:seed.catalogueID,title:seed.title,artistLabel:seed.artistLabel,
                         albumLabel:seed.albumLabel,duration:seed.duration,liked:row.liked,
                         inLibrary:row.inLibrary,totalPlayTime:row.totalPlayTime,
                         explicitDisplayFlag:row.isExplicit)
        }
        let p = try playlists.map { row -> DeezerLibrarySnapshot.Playlist in
            guard row.isEditable, !row.isAutoSync, row.browseId == nil else {
                throw DeezerLibrarySnapshotError.invalidRow
            }
            return .init(id:row.id,name:row.name)
        }
        let m = try memberships.map { row -> DeezerLibrarySnapshot.Membership in
            guard row.setVideoId == nil else { throw DeezerLibrarySnapshotError.invalidRow }
            return .init(playlistID:row.playlistId,songID:row.songId,position:row.position)
        }
        let snapshot = DeezerLibrarySnapshot(version:1,songs:s.sorted { $0.id < $1.id },
            playlists:p.sorted { $0.id < $1.id },memberships:m.sorted {
                if $0.playlistID != $1.playlistID { return $0.playlistID < $1.playlistID }
                if $0.position != $1.position { return $0.position < $1.position }
                return $0.songID < $1.songID
            })
        try validate(snapshot)
        return snapshot
    }

    static func validate(_ snapshot: DeezerLibrarySnapshot) throws {
        guard snapshot.version == 1 else { throw DeezerLibrarySnapshotError.unsupportedVersion }
        guard snapshot.songs.count <= maxRows, snapshot.playlists.count <= maxRows,
              snapshot.memberships.count <= maxRows else { throw DeezerLibrarySnapshotError.oversized }
        var songIDs = Set<String>(), playlistIDs = Set<String>()
        for s in snapshot.songs {
            guard DeezerPlaybackBoundary.trackID(s.id) != nil, validText(s.title),
                  s.artistLabel.map({ validText($0) }) ?? true,
                  s.albumLabel.map({ validText($0) }) ?? true,
                  s.duration >= 0, s.totalPlayTime >= 0,
                  s.inLibrary.map({ $0.timeIntervalSinceReferenceDate.isFinite }) ?? true else {
                throw DeezerLibrarySnapshotError.invalidRow
            }
            guard songIDs.insert(s.id).inserted else { throw DeezerLibrarySnapshotError.duplicateKey }
        }
        for p in snapshot.playlists {
            guard localID(p.id), validText(p.name) else { throw DeezerLibrarySnapshotError.invalidRow }
            guard playlistIDs.insert(p.id).inserted else { throw DeezerLibrarySnapshotError.duplicateKey }
        }
        var pairs = Set<MembershipKey>(), positions = Set<PositionKey>()
        for m in snapshot.memberships {
            guard m.position >= 0 else { throw DeezerLibrarySnapshotError.invalidRow }
            guard songIDs.contains(m.songID), playlistIDs.contains(m.playlistID) else {
                throw DeezerLibrarySnapshotError.missingReference
            }
            guard pairs.insert(.init(playlist:m.playlistID,song:m.songID)).inserted,
                  positions.insert(.init(playlist:m.playlistID,position:m.position)).inserted else {
                throw DeezerLibrarySnapshotError.duplicateKey
            }
        }
    }

    static func encode(_ snapshot: DeezerLibrarySnapshot) throws -> Data {
        try validate(snapshot)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(snapshot)
        guard data.count <= maxBytes else { throw DeezerLibrarySnapshotError.oversized }
        return data
    }

    static func decode(_ data: Data) throws -> DeezerLibrarySnapshot {
        guard data.count <= maxBytes else { throw DeezerLibrarySnapshotError.oversized }
        let snapshot = try JSONDecoder().decode(DeezerLibrarySnapshot.self,from:data)
        try validate(snapshot)
        return snapshot
    }

    /// Existing songs are not overwritten. Existing playlists and all their
    /// memberships are skipped (even when names match); no implied ownership
    /// or destructive reconciliation. New playlists may reference existing
    /// same-key canonical songs only if the caller has validated those rows.
    static func preview(_ snapshot: DeezerLibrarySnapshot,
                        existingCanonicalSongIDs: Set<String>,
                        existingPlaylistIDs: Set<String>) throws -> DeezerLibraryRestorePreview {
        try validate(snapshot)
        guard existingCanonicalSongIDs.allSatisfy({ DeezerPlaybackBoundary.trackID($0) != nil })
        else { throw DeezerLibrarySnapshotError.invalidRow }
        let newPlaylists = snapshot.playlists.filter { !existingPlaylistIDs.contains($0.id) }
        let newIDs = Set(newPlaylists.map(\.id))
        return .init(songsToInsert:snapshot.songs.filter { !existingCanonicalSongIDs.contains($0.id) },
                     playlistsToInsert:newPlaylists,
                     membershipsToInsert:snapshot.memberships.filter { newIDs.contains($0.playlistID) },
                     existingSongIDs:snapshot.songs.map(\.id).filter { existingCanonicalSongIDs.contains($0) },
                     existingPlaylistIDs:snapshot.playlists.map(\.id).filter { existingPlaylistIDs.contains($0) })
    }
}
