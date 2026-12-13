import Foundation

// S9.3.1 B0: reduced reproduction of the timer/flush structure in
// PlaybackEventStore.swift at c57a41681e7bdcbac73dab62a6c21114a227cddf.
// This is a negative control, NOT a GRDB integration test.
// The production 5-second timer is shortened to 5 ms; the database
// write is represented by a cancellation-aware in-memory sink.
private actor Probe {
    private var buffer: [Int] = []
    private var flushTask: Task<Void, Never>?
    private var failures = 0
    private var committed: [Int] = []

    func enqueue(_ event: Int) {
        buffer.append(event)
        if buffer.count >= 20 {
            Task { await self.flush() }
        } else if flushTask == nil {
            flushTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(5))
                await self?.flush()
            }
        }
    }

    func flush() async {
        flushTask?.cancel()
        flushTask = nil
        guard !buffer.isEmpty else { return }
        let batch = buffer
        buffer.removeAll(keepingCapacity: true)
        do {
            try Task.checkCancellation()
            committed += batch
        } catch {
            failures += batch.count
        }
    }

    func snapshot() -> (Int, Int, Int) {
        (buffer.count, committed.count, failures)
    }
}

@main
struct PlaybackEventCancellationBaseline {
    static func main() async throws {
        for event in 0..<100 {
            let probe = Probe()
            await probe.enqueue(event)
            let deadline = ContinuousClock.now + .seconds(2)
            while await probe.snapshot().2 == 0 && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(1))
            }
            let (pending, committed, failed) = await probe.snapshot()
            precondition(pending == 0 && committed == 0 && failed == 1)
        }
        print("BASELINE_SELF_CANCELLATION_REPRODUCED rounds=100 lost=100")
    }
}
