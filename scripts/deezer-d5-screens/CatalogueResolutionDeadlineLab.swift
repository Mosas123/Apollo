import Foundation

private actor HeldProvider {
    private var gate: CheckedContinuation<Void, Never>?
    private(set) var started = false
    private(set) var cancelled: Bool?
    func run(_ value: Int) async -> Int {
        started = true
        await withCheckedContinuation { gate = $0 }
        cancelled = Task.isCancelled
        return value
    }
    func release() { gate?.resume(); gate = nil }
}

@main
struct CatalogueResolutionDeadlineLab {
    enum Failure: Error { case timeout }
    static func wait(_ predicate: @Sendable () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await predicate()) {
            guard ContinuousClock.now < deadline else { throw Failure.timeout }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    static func expectExpiry(_ task: Task<Int, Error>) async throws {
        do {
            _ = try await task.value
            fatalError("Expected deadline expiration")
        } catch is SharedPlaybackResolution<Int>.DeadlineError {}
    }

    static func main() async throws {
        let watchdog = Task.detached {
            do { try await Task.sleep(for: .seconds(30)) }
            catch { return }
            fatalError("CATALOGUE_DEADLINE_WATCHDOG")
        }
        defer { watchdog.cancel() }

        let registry = SharedPlaybackResolution<Int>()
        let shared = HeldProvider()
        let short = Task { try await registry.resolve(key: "shared", timeout: .seconds(10)) { await shared.run(42) } }
        try await wait { await shared.started }
        let long = Task { try await registry.resolve(key: "shared", timeout: .seconds(200)) { 99 } }
        try await wait { await registry.consumerCount(for: "shared") == 2 }
        await registry.expireDue(now: .now + .seconds(20))
        try await expectExpiry(short)
        let remaining = await registry.consumerCount(for: "shared")
        precondition(remaining == 1)
        await shared.release()
        let longValue = try await long.value
        let sharedCancelled = await shared.cancelled
        precondition(longValue == 42 && sharedCancelled == false)
        print("PASS foreground expiry isolates consumer")

        let blocked = HeldProvider()
        let old = Task { try await registry.resolve(key: "same", timeout: .milliseconds(500)) { await blocked.run(1) } }
        try await wait { await blocked.started }
        guard let worker = await registry.currentWorker(for: "same") else { throw Failure.timeout }
        try await expectExpiry(old)
        let oldCount = await registry.consumerCount(for: "same")
        precondition(oldCount == 0)
        let fresh = HeldProvider()
        let next = Task { try await registry.resolve(key: "same", timeout: .seconds(10)) { await fresh.run(2) } }
        try await wait { await fresh.started }
        await blocked.release()
        await worker.value
        let blockedCancelled = await blocked.cancelled
        let freshCount = await registry.consumerCount(for: "same")
        precondition(blockedCancelled == true && freshCount == 1)
        await fresh.release()
        let freshValue = try await next.value
        precondition(freshValue == 2)
        print("PASS actual timer, last consumer cancellation, late worker fenced")

        let loser = HeldProvider()
        let first = await FirstAvailablePlaybackRace.value(timeout: .seconds(10), operations: [
            { @Sendable () async -> Int? in await loser.run(1) },
            { @Sendable () async -> Int? in try? await wait { await loser.started }; return 2 }
        ])
        precondition(first == 2)
        await loser.release()
        try await wait { await loser.cancelled == true }
        print("PASS first valid result does not await stalled loser")

        let miss = await FirstAvailablePlaybackRace.value(timeout: .seconds(10), operations: [
            { @Sendable () async -> Int? in nil }, { @Sendable () async -> Int? in nil }
        ])
        precondition(miss == nil)
        print("PASS all misses")

        let hung = HeldProvider()
        let expired = await FirstAvailablePlaybackRace.value(timeout: .milliseconds(500), operations: [
            { @Sendable () async -> Int? in await hung.run(1) }
        ])
        precondition(expired == nil)
        await hung.release()
        try await wait { await hung.cancelled == true }
        print("PASS provider timeout")

        let cancelled = HeldProvider()
        let request = Task<Int?, Never> {
            await FirstAvailablePlaybackRace.value(timeout: .seconds(10), operations: [
                { @Sendable () async -> Int? in await cancelled.run(1) }
            ])
        }
        try await wait { await cancelled.started }
        request.cancel()
        let cancelledResult = await request.value
        precondition(cancelledResult == nil)
        await cancelled.release()
        try await wait { await cancelled.cancelled == true }
        print("PASS caller cancellation")

        print("CATALOGUE_RESOLUTION_DEADLINE_PASS")
    }
}
