import Foundation
import GRDB

// Exact A1 writer copied from the validated model for this integration.
private actor Writer {
    typealias Sink = @Sendable ([Int]) async throws -> Void
    private let sink: Sink
    private var pending: [Int] = []
    private var timer: Task<Void, Never>?
    private var worker: Task<Bool, Never>?
    private var token: UInt64 = 0
    init(sink: @escaping Sink) { self.sink = sink }

    func enqueue(_ id: Int) {
        pending.append(id)
        if pending.count >= 20 {
            start()
        } else if timer == nil && worker == nil {
            token &+= 1
            let generation = token
            timer = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(5)) }
                catch { return }
                await self?.timerFired(generation)
            }
        }
    }

    private func timerFired(_ generation: UInt64) {
        guard token == generation else { return }
        timer = nil
        start()
    }

    private func start() {
        guard worker == nil, !pending.isEmpty else { return }
        token &+= 1
        timer?.cancel()
        timer = nil
        worker = Task { await self.drain() }
    }

    private func drain() async -> Bool {
        defer { worker = nil }
        while !pending.isEmpty {
            let batch = Array(pending.prefix(20))
            do {
                try await sink(batch)
                pending.removeFirst(batch.count)
            } catch {
                // Keep the entire batch for an explicit later retry.
                return false
            }
        }
        return true
    }

    func flush() async -> Bool {
        start()
        return await worker?.value ?? pending.isEmpty
    }

    func pendingCount() -> Int { pending.count }
}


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
        for round in 0..<32 {
            let base = 1000 + round * 100
            let fault = IntegrationFault()
            let writer = Writer { batch in
                let fail = await fault.take()
                try await db.write { db in
                    for id in batch {
                        try db.execute(sql: "INSERT INTO playback_event VALUES (?, 'play') ON CONFLICT(id) DO NOTHING", arguments: [String(id)])
                    }
                    if fail { throw Injected.rollback }
                }
            }
            await writer.enqueue(base)
            let failed = await writer.flush()
            let pending = await writer.pendingCount()
            precondition(!failed && pending == 1)
            let before = try await db.read { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM playback_event WHERE id = ?", arguments: [String(base)])
            }
            precondition(before == 0)
            await withTaskGroup(of: Void.self) { group in
                for id in (base + 1)..<(base + 64) {
                    group.addTask {
                        await writer.enqueue(id)
                        if id % 4 == 0 { _ = await writer.flush() }
                    }
                }
            }
            let cancelled = Task { await writer.flush() }
            cancelled.cancel()
            _ = await cancelled.value
            let ok = await writer.flush()
            let remaining = await writer.pendingCount()
            let ids = try await db.read { db in
                try String.fetchAll(db, sql: "SELECT id FROM playback_event WHERE CAST(id AS INTEGER) >= ? AND CAST(id AS INTEGER) < ?", arguments: [base, base + 64])
            }
            precondition(ok && remaining == 0 && Set(ids) == Set((base..<(base + 64)).map(String.init)) && ids.count == 64)
        }
        print("PLAYBACK_EVENT_A1_GRDB_PASS rounds=32 events=2048")
        print("PLAYBACK_EVENT_GRDB_PASS rounds=32 cancellation=32 rollback=32 idempotence=32")
    }
}

private actor IntegrationFault {
    private var first = true
    func take() -> Bool {
        defer { first = false }
        return first
    }
}
