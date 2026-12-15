import Foundation
import GRDB

/// Explicit database entry points for the future local Deezer library UI.
/// No callers yet. Actual app writes must go through the existing DB pool,
/// not a new database or a simulated repository.
extension DatabaseService {
    func saveDeezerRecording(_ evidence: DeezerRecordingEvidence, now: Date = Date()) async throws -> SongEntity {
        try Task.checkCancellation()
        return try await dbPool.write { db in
            try DeezerLibraryTransactions.saveRecording(evidence,in:db,now:now)
        }
    }

    /// The caller supplies explicit selections, not a global database dump.
    func exportDeezerMetadata(songIDs: Set<String>, playlistIDs: Set<String>) async throws -> Data {
        try Task.checkCancellation()
        return try await dbPool.read { db in
            try DeezerLibraryExport.data(songIDs:songIDs,playlistIDs:playlistIDs,in:db)
        }
    }

    func restoreDeezerMetadata(_ data: Data, now: Date = Date()) async throws -> DeezerLibraryRestoreResult {
        try Task.checkCancellation()
        let snapshot = try DeezerLibrarySnapshotPolicy.decode(data)
        try Task.checkCancellation()
        return try await dbPool.write { db in
            try DeezerLibraryTransactions.restore(snapshot,in:db,now:now)
        }
    }
}


extension DatabaseService {
    /// Explicit local-only actions from the injected catalogue screen.
    func applyDeezerLibraryAction(_ action: DeezerLibraryAction, key: String,
                                  evidence: DeezerRecordingEvidence?, now: Date = Date()) async throws -> SongEntity? {
        try Task.checkCancellation()
        return try await dbPool.write { db in
            try DeezerLibraryTransactions.apply(action,key:key,evidence:evidence,in:db,now:now)
        }
    }
}


extension DatabaseService {
    func deezerLocalPlaylistChoices(for key: String) async throws -> [DeezerLocalPlaylistChoice] {
        try Task.checkCancellation()
        return try await dbPool.read { db in
            try DeezerLibraryTransactions.localPlaylistChoices(for:key,in:db)
        }
    }

    func applyDeezerLocalPlaylist(_ action: DeezerLocalPlaylistAction, key: String,
                                  evidence: DeezerRecordingEvidence?, now: Date = Date()) async throws {
        try Task.checkCancellation()
        try await dbPool.write { db in
            try DeezerLibraryTransactions.applyPlaylist(action,key:key,evidence:evidence,in:db,now:now)
        }
    }
}
