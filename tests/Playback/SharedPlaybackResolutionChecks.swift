import Foundation

private actor HeldWorker {
    private(set) var calls = 0
    private(set) var cancelled: Bool?
    private var gate: CheckedContinuation<Void, Never>?
    func run(_ value: Int) async -> Int {
        calls += 1
        await withCheckedContinuation { gate = $0 }
        cancelled = Task.isCancelled
        return value
    }
    func release() { gate?.resume(); gate = nil }
}

@main
struct SharedPlaybackResolutionChecks {
    enum Failure: Error { case timeout, provider }
    static func wait(_ predicate: @Sendable () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await predicate()) {
            guard ContinuousClock.now < deadline else { throw Failure.timeout }
            try await Task.sleep(for: .milliseconds(1))
        }
    }
    static func expectCancellation(_ task: Task<Int, Error>) async throws {
        do {
            _ = try await task.value
            preconditionFailure("Cancelled consumer returned a value")
        } catch is CancellationError {}
    }
    static func main() async throws {
        // An independent watchdog bounds even a stuck continuation.
        // A task-group timeout would still wait for an uncooperative child.
        let watchdog = Task.detached {
            do {
                try await Task.sleep(for: .seconds(120))
                fatalError("SHARED_PLAYBACK_RESOLUTION_TIMEOUT")
            } catch is CancellationError {
                return
            } catch {
                fatalError("Unexpected watchdog failure")
            }
        }
        defer { watchdog.cancel() }
        for _ in 0..<32 {
            let registry = SharedPlaybackResolution<Int>()
            let hold = HeldWorker()
            let a = Task { try await registry.resolve(key: "shared") { await hold.run(42) } }
            try await wait { await hold.calls == 1 }
            let b = Task { try await registry.resolve(key: "shared") { await hold.run(99) } }
            try await wait { await registry.consumerCount(for: "shared") == 2 }
            a.cancel()
            try await wait { await registry.consumerCount(for: "shared") == 1 }
            try await expectCancellation(a)
            await hold.release()
            let value = try await b.value
            let calls = await hold.calls
            let cancelled = await hold.cancelled
            precondition(value == 42 && calls == 1 && cancelled == false)

            let old = HeldWorker()
            let obsolete = Task { try await registry.resolve(key: "same") { await old.run(1) } }
            try await wait { await old.calls == 1 }
            guard let oldWorker = await registry.currentWorker(for: "same") else { throw Failure.timeout }
            obsolete.cancel()
            try await wait { await registry.consumerCount(for: "same") == 0 }
            try await expectCancellation(obsolete)
            let fresh = HeldWorker()
            let replacement = Task { try await registry.resolve(key: "same") { await fresh.run(2) } }
            try await wait { await fresh.calls == 1 }
            await old.release()
            await oldWorker.value
            let oldCancelled = await old.cancelled
            let replacementConsumers = await registry.consumerCount(for: "same")
            precondition(oldCancelled == true && replacementConsumers == 1,
                         "Late completion must not remove or resume the replacement")
            await fresh.release()
            let accepted = try await replacement.value
            precondition(accepted == 2)
            let remaining = await registry.consumerCount(for: "same")
            precondition(remaining == 0)

            let left = HeldWorker()
            let right = HeldWorker()
            let x = Task { try await registry.resolve(key: "scope-A") { await left.run(3) } }
            let y = Task { try await registry.resolve(key: "scope-B") { await right.run(4) } }
            try await wait { await left.calls == 1 }
            try await wait { await right.calls == 1 }
            await left.release()
            await right.release()
            let xv = try await x.value
            let yv = try await y.value
            precondition(xv == 3 && yv == 4)
            do {
                _ = try await registry.resolve(key: "error") { throw Failure.provider }
                preconditionFailure("Provider error lost")
            } catch Failure.provider {}
            let retry = try await registry.resolve(key: "error") { 5 }
            precondition(retry == 5)
        }
        print("SHARED_PLAYBACK_RESOLUTION_PASS rounds=32")
    }
}
