import Foundation

// S9.3.1 A1: experimental writer, not yet production or GRDB.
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

private actor SinkProbe {
    enum Failure: Error { case injected }
    private var failures: Int
    private let commitBeforeFailure: Bool
    private var committed: Set<Int> = []
    private var active = 0
    private var peak = 0
    private var attempts = 0
    init(failures: Int = 0, commitBeforeFailure: Bool = false) {
        self.failures = failures
        self.commitBeforeFailure = commitBeforeFailure
    }
    func write(_ batch: [Int]) async throws {
        active += 1
        peak = max(peak, active)
        attempts += 1
        defer { active -= 1 }
        try Task.checkCancellation()
        try await Task.sleep(for: .milliseconds(1))
        if failures > 0 {
            failures -= 1
            if commitBeforeFailure { committed.formUnion(batch) }
            throw Failure.injected
        }
        committed.formUnion(batch)
    }
    func snapshot() -> (Set<Int>, Int, Int) { (committed, peak, attempts) }
}

@main
struct PlaybackEventPersistenceA1 {
    static func main() async throws {
        for _ in 0..<32 {
            let sink = SinkProbe()
            let writer = Writer { try await sink.write($0) }
            await writer.enqueue(0)
            let deadline = ContinuousClock.now + .seconds(2)
            while await sink.snapshot().0.isEmpty && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(1))
            }
            let ok = await writer.flush()
            let result = await sink.snapshot()
            precondition(ok && result.0 == [0] && result.1 == 1)
        }
        for ambiguous in [false, true] {
            for _ in 0..<32 {
                let sink = SinkProbe(failures: 1, commitBeforeFailure: ambiguous)
                let writer = Writer { try await sink.write($0) }
                await writer.enqueue(0)
                let failed = await writer.flush()
                let pending = await writer.pendingCount()
                precondition(!failed && pending == 1)
                await writer.enqueue(1)
                let ok = await writer.flush()
                let result = await sink.snapshot()
                precondition(ok && result.0 == [0, 1] && result.1 == 1 && result.2 == 2)
            }
        }
        for _ in 0..<32 {
            let sink = SinkProbe()
            let writer = Writer { try await sink.write($0) }
            await withTaskGroup(of: Void.self) { group in
                for id in 0..<100 {
                    group.addTask {
                        await writer.enqueue(id)
                        if id % 5 == 0 { _ = await writer.flush() }
                    }
                }
            }
            let ok = await writer.flush()
            let result = await sink.snapshot()
            precondition(ok && result.0 == Set(0..<100) && result.1 == 1)
        }
        for _ in 0..<32 {
            let sink = SinkProbe(failures: 100)
            let writer = Writer { try await sink.write($0) }
            await writer.enqueue(0)
            let first = await writer.flush()
            let second = await writer.flush()
            let pending = await writer.pendingCount()
            let result = await sink.snapshot()
            precondition(!first && !second && pending == 1 && result.2 == 2)
        }
        // A cancelled consumer must not cancel the shared writer.
        for _ in 0..<32 {
            let sink = SinkProbe()
            let writer = Writer { try await sink.write($0) }
            await writer.enqueue(0)
            let caller = Task { await writer.flush() }
            caller.cancel()
            _ = await caller.value
            let ok = await writer.flush()
            let result = await sink.snapshot()
            precondition(ok && result.0 == [0] && result.1 == 1 && result.2 == 1)
        }
        print("PLAYBACK_EVENT_A1_PASS rounds=192 simulatedSink=true")
    }
}
