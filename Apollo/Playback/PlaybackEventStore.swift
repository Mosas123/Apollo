import Foundation
import GRDB

/// Buffered writer for the append-only playback_event table. It never blocks
/// the player: inserts happen on a small actor with a 5 s / 20 event flush.
actor PlaybackEventStore {
    static let shared = PlaybackEventStore()

    private var buffer: [PlaybackEvent] = []
    private var flushTask: Task<Void, Never>?
    private var writerTask: Task<Void, Never>?
    private var timerGeneration: UInt64 = 0
    private let retentionDays = 90
    private let batchSize = 20

    func enqueue(_ event: PlaybackEvent) {
        buffer.append(event)
        if buffer.count >= batchSize {
            startWriter()
        } else if flushTask == nil && writerTask == nil {
            timerGeneration &+= 1
            let generation = timerGeneration
            flushTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(5)) }
                catch { return }
                await self?.timerFired(generation)
            }
        }
    }

    private func timerFired(_ generation: UInt64) {
        guard generation == timerGeneration else { return }
        flushTask = nil
        startWriter()
    }

    private func startWriter() {
        guard writerTask == nil, !buffer.isEmpty else { return }
        timerGeneration &+= 1
        flushTask?.cancel()
        flushTask = nil
        writerTask = Task { await self.drain() }
    }

    func flush() async {
        startWriter()
        // Awaiting an unstructured worker does not propagate cancellation
        // from individual readers to the shared database writer.
        await writerTask?.value
    }

    private func drain() async {
        defer { writerTask = nil }
        while !buffer.isEmpty {
            let batch = Array(buffer.prefix(batchSize))
            let cutoff = Date().addingTimeInterval(-Double(retentionDays) * 24 * 60 * 60)
            do {
                try await DatabaseService.shared.write { db in
                    for event in batch {
                        let entity = PlaybackEventEntity(event: event)
                        // The transaction is serialized by GRDB; an existing
                        // UUID is an already committed append-only event.
                        if try !PlaybackEventEntity.exists(db, key: entity.id) {
                            try entity.insert(db)
                        }
                    }
                    try db.execute(
                        sql: "DELETE FROM playback_event WHERE created_at < ?",
                        arguments: [cutoff]
                    )
                }
                buffer.removeFirst(batch.count)
            } catch {
                // Keep uncommitted events in FIFO order. Retry on a future
                // enqueue or explicit flush, never a tight failure loop.
                Log.db.error("Could not persist \(batch.count) playback events; retained for retry: \(error)")
                return
            }
        }
    }

    struct ArtistSignal: Sendable {
        var completed = 0
        var skipped = 0
        var saved = 0
        var lastPlayed: Date?
    }

    /// Aggregated artist outcomes for the local affinity model. Raw events stay
    /// append-only; this is a read-only rollup with no network dependency.
    func artistSignals(since: Date) async -> [String: ArtistSignal] {
        await flush()
        let rows = (try? await DatabaseService.shared.fetchAll(
            ArtistSignalRow.self,
            sql: """
                SELECT artist, kind, COUNT(*) AS count, MAX(created_at) AS last_at
                FROM playback_event
                WHERE created_at >= ?
                GROUP BY artist, kind
                """,
            arguments: [since]
        )) ?? []

        var result: [String: ArtistSignal] = [:]
        for row in rows {
            var signal = result[row.artist] ?? ArtistSignal()
            switch PlaybackEventKind(rawValue: row.kind) {
            case .complete: signal.completed += row.count
            case .skip: signal.skipped += row.count
            case .save: signal.saved += row.count
            default: break
            }
            if let last = row.lastAt, signal.lastPlayed.map({ last > $0 }) ?? true {
                signal.lastPlayed = last
            }
            result[row.artist] = signal
        }
        return result
    }

    private struct ArtistSignalRow: FetchableRecord, TableRecord, Decodable, Sendable {
        static let databaseTableName = "playback_event"
        let artist: String
        let kind: String
        let count: Int
        let lastAt: Date?

        enum CodingKeys: String, CodingKey {
            case artist, kind, count
            case lastAt = "last_at"
        }
    }

    func recent(limit: Int = 100) async -> [PlaybackEventEntity] {
        await flush()
        return (try? await DatabaseService.shared.fetchAll(
            PlaybackEventEntity.self,
            sql: "SELECT * FROM playback_event ORDER BY created_at DESC LIMIT ?",
            arguments: [max(1, limit)]
        )) ?? []
    }
}

@MainActor
final class PlaybackEventRecorder {
    static let shared = PlaybackEventRecorder()

    private var policy = PlaybackEventPolicy()
    private var sessionID = UUID().uuidString
    private(set) var current: SongItem?
    private var currentPosition: TimeInterval = 0

    func startSession() {
        sessionID = UUID().uuidString
        policy.reset()
        current = nil
        currentPosition = 0
    }

    func begin(_ song: SongItem, position: TimeInterval = 0) {
        let id = selectionID(for: song)
        guard policy.begin(id) else {
            current = song
            currentPosition = position
            return
        }
        current = song
        currentPosition = position
        emit(.play, song: song, position: position)
    }

    func skipCurrent(position: TimeInterval? = nil) {
        guard let song = current else { return }
        let offset = position ?? currentPosition
        currentPosition = offset
        guard policy.finish(selectionID(for: song), kind: .skip) else { return }
        emit(.skip, song: song, position: offset)
    }

    func completeCurrent(duration: TimeInterval) {
        guard let song = current else { return }
        currentPosition = duration
        guard policy.finish(selectionID(for: song), kind: .complete) else { return }
        emit(.complete, song: song, position: duration)
    }

    func recordPause(_ paused: Bool, position: TimeInterval? = nil) {
        guard let song = current else { return }
        if let position { currentPosition = position }
        let id = selectionID(for: song)
        if paused {
            guard policy.pause(id) else { return }
            emit(.pause, song: song, position: currentPosition)
        } else {
            guard policy.resume(id) else { return }
            emit(.resume, song: song, position: currentPosition)
        }
    }

    func recordSave(_ song: SongItem, saved: Bool) {
        guard saved, policy.save(selectionID(for: song)) else { return }
        emit(.save, song: song, position: currentPosition)
    }

    private func emit(_ kind: PlaybackEventKind, song: SongItem, position: TimeInterval) {
        let event = PlaybackEvent(
            id: UUID(),
            kind: kind,
            selectionID: selectionID(for: song),
            sessionID: sessionID,
            videoID: song.videoId,
            catalogID: song.catalogID,
            title: song.title,
            artist: song.artists.map(\.name).joined(separator: ", "),
            album: song.album,
            source: source(of: song),
            candidateSource: song.stationReason,
            position: max(0, position),
            duration: max(0, TimeInterval(song.duration)),
            createdAt: Date()
        )
        Task { await PlaybackEventStore.shared.enqueue(event) }
    }

    private func selectionID(for song: SongItem) -> String {
        song.catalogID ?? song.videoId
    }

    private func source(of song: SongItem) -> String? {
        if let catalogID = song.catalogID {
            return catalogID.split(separator: ":").first.map(String.init)
        }
        if song.videoId.hasPrefix("podcast:") { return "podcast" }
        return nil
    }
}
