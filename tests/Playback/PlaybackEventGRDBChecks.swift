import Foundation
import GRDB

// S9.3.1: real GRDB negative control and transactional retry contract.
// Isolated in-memory database; never opens the user's library.
@main
struct PlaybackEventGRDBChecks {
    enum Injected: Error { case rollback }
    static func main() async throws {
        let db = try DatabaseQueue()
        try await db.write { db in
            try db.execute(sql: "CREATE TABLE playback_event (id TEXT PRIMARY KEY NOT NULL, kind TEXT NOT NULL)")
        }
        for round in 0..<32 {
            let id = "event-\(round)"
            let cancelled = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                try await db.write { db in
                    try db.execute(sql: "INSERT INTO playback_event VALUES (?, 'play')", arguments: [id])
                }
            }
            do {
                try await cancelled.value
                fatalError("Cancelled write unexpectedly succeeded")
            } catch is CancellationError {}
            let before = try await db.read { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM playback_event WHERE id = ?", arguments: [id])
            }
            precondition(before == 0)
            do {
                try await db.write { db in
                    try db.execute(sql: "INSERT INTO playback_event VALUES (?, 'play')", arguments: [id])
                    throw Injected.rollback
                }
                fatalError("Expected rollback")
            } catch Injected.rollback {}
            let rolledBack = try await db.read { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM playback_event WHERE id = ?", arguments: [id])
            }
            precondition(rolledBack == 0)
            for _ in 0..<2 {
                try await db.write { db in
                    try db.execute(sql: "INSERT INTO playback_event VALUES (?, 'play') ON CONFLICT(id) DO NOTHING", arguments: [id])
                }
            }
            let count = try await db.read { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM playback_event WHERE id = ?", arguments: [id])
            }
            precondition(count == 1)
        }
        print("PLAYBACK_EVENT_GRDB_PASS rounds=32 cancellation=32 rollback=32 idempotence=32")
    }
}
