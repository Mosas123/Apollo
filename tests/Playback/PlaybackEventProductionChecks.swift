import Foundation
import GRDB

// Test adapter: same async transaction boundary, isolated temporary pool.
// Production actor, event, entity and migration are compiled unmodified.
enum Log {
    static let db = Logger()
    struct Logger: Sendable {
        func error(_ message: String) { print(message) }
        func debug(_ message: String) {}
    }
}
actor DatabaseService {
    static let shared = DatabaseService()
    let pool: DatabasePool
    private var failures = 0
    init() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        pool = try! DatabasePool(path: url.path)
        try! pool.write { db in try DatabaseMigrations.v11(db) }
    }
    func failNext() { failures += 1 }
    func write(_ block: @escaping @Sendable (Database) throws -> Void) async throws {
        let fail = failures > 0
        if fail { failures -= 1 }
        try await pool.write { db in
            try block(db)
            if fail { throw CancellationError() }
        }
    }
    func fetchAll<T: FetchableRecord & TableRecord & Sendable>(_ type: T.Type, sql: String, arguments: StatementArguments = []) async throws -> [T] {
        try await pool.read { db in try type.fetchAll(db, sql: sql, arguments: arguments) }
    }
    func count() async throws -> Int {
        try await pool.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM playback_event") ?? 0 }
    }
}

@main
struct PlaybackEventProductionChecks {
    static func event(_ kind: PlaybackEventKind = .complete, date: Date = Date()) -> PlaybackEvent {
        .init(id: UUID(), kind: kind, selectionID: "selection", sessionID: "session", videoID: "video", catalogID: nil, title: "Track", artist: "Artist", album: "Album", source: nil, candidateSource: nil, position: 100, duration: 100, createdAt: date)
    }
    static func main() async throws {
        let store = PlaybackEventStore()
        let db = DatabaseService.shared
        let timerEvent = event()
        await store.enqueue(timerEvent)
        let deadline = ContinuousClock.now + .seconds(12)
        while try await db.count() == 0 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let timerCount = try await db.count()
        precondition(timerCount == 1, "timer must commit without explicit flush")
        let failed = event(.skip)
        await db.failNext()
        await store.enqueue(failed)
        await store.flush()
        let afterFailure = try await db.count()
        precondition(afterFailure == 1)
        await store.flush()
        let afterRetry = try await db.count()
        precondition(afterRetry == 2)
        let events = (0..<256).map { _ in event() }
        await withTaskGroup(of: Void.self) { group in
            for e in events {
                group.addTask {
                    await store.enqueue(e)
                    if e.id.uuid.0 % 4 == 0 { await store.flush() }
                }
            }
        }
        let caller = Task { await store.flush() }
        caller.cancel()
        await caller.value
        await store.enqueue(events[0])
        await store.enqueue(event(date: Date().addingTimeInterval(-91 * 86400)))
        await store.flush()
        let rows = await store.recent(limit: 1000)
        let expected = Set(([timerEvent, failed] + events).map { $0.id.uuidString })
        precondition(rows.count == 258 && Set(rows.map(\.id)) == expected)
        let signals = await store.artistSignals(since: Date().addingTimeInterval(-3600))
        precondition(signals["Artist"]?.completed == 257 && signals["Artist"]?.skipped == 1)
        print("PLAYBACK_EVENT_PRODUCTION_PASS unique=258 timer=1 rollback=1 retry=1 retention=1 aggregate=1")
    }
}
