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

    func restoreDeezerMetadata(_ data: Data, now: Date = Date()) async throws -> DeezerLibraryRestoreResult {
        try Task.checkCancellation()
        let snapshot = try DeezerLibrarySnapshotPolicy.decode(data)
        try Task.checkCancellation()
        return try await dbPool.write { db in
            try DeezerLibraryTransactions.restore(snapshot,in:db,now:now)
        }
    }
}
