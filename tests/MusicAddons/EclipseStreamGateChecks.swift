import Foundation

actor Meter {
    var active = 0
    var peak = 0
    var entered = 0
    func enter() { active += 1; entered += 1; peak = max(peak, active) }
    func leave() { active -= 1 }
    func snapshot() -> (Int, Int, Int) { (active, peak, entered) }
}

@main
struct Checks {
    static func waitFor(_ gate: EclipseStreamGate, active: Int, queued: Int) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while clock.now < deadline {
            let state = await gate.snapshot()
            if state.active == active && state.queued == queued { return }
            try await Task.sleep(for: .milliseconds(1))
        }
        throw CheckFailure.timeout
    }

    enum CheckFailure: Error { case timeout }

    static func deterministicCancellation() async throws {
        for _ in 0..<32 {
            let gate = EclipseStreamGate(limit: 1)
            let latch = Latch()
            let holder = Task {
                try await gate.run {
                    await latch.wait()
                    return 1
                }
            }
            try await waitFor(gate, active: 1, queued: 0)
            let cancelled = Task {
                try await gate.run { () -> Int in fatalError("Queued cancellation executed") }
            }
            try await waitFor(gate, active: 1, queued: 1)
            let next = Task {
                try await gate.run { await latch.markNext(); return 2 }
            }
            try await waitFor(gate, active: 1, queued: 2)
            let last = Task {
                try await gate.run {
                    await latch.markLast()
                    return 3
                }
            }
            try await waitFor(gate, active: 1, queued: 3)
            cancelled.cancel()
            do {
                _ = try await cancelled.value
                fatalError("Expected queued cancellation")
            } catch is CancellationError {}
            try await waitFor(gate, active: 1, queued: 2)
            holder.cancel()
            // The holder ignores cancellation until the explicit latch opens.
            // Its slot must stay occupied throughout this interval.
            try await waitFor(gate, active: 1, queued: 2)
            await latch.open()
            do {
                _ = try await holder.value
                fatalError("Cancelled active result escaped")
            } catch is CancellationError {}
            let second = try await next.value
            let third = try await last.value
            precondition(second == 2 && third == 3)
            let order = await latch.order
            precondition(order == [2, 3])
            try await waitFor(gate, active: 0, queued: 0)
        }
    }

    static func priorityAdmission() async throws {
        for _ in 0..<32 {
            let gate = EclipseStreamGate(limit: 1, maxQueued: 7, urgentReserve: 1)
            let latch = Latch()
            let holder = Task { try await gate.run { await latch.wait(); return 0 } }
            try await waitFor(gate, active: 1, queued: 0)
            var tasks: [Task<Int, Error>] = []
            let priorities: [EclipseStreamGate.Priority] = [.background, .urgent, .urgent, .urgent, .urgent, .urgent, .urgent]
            for (index, priority) in priorities.enumerated() {
                let value = index + 1
                let task = Task {
                    try await gate.run(priority: priority) {
                        await latch.mark(value)
                        return value
                    }
                }
                tasks.append(task)
                try await waitFor(gate, active: 1, queued: value)
                if value == 6 {
                    do {
                        _ = try await gate.run(priority: .normal) { () -> Int in fatalError("Reserve violated") }
                        fatalError("Expected reserved admission rejection")
                    } catch EclipseStreamGate.AdmissionError.queueFull {}
                }
            }
            do {
                _ = try await gate.run(priority: .urgent) { () -> Int in fatalError("Queue overflow executed") }
                fatalError("Expected queueFull")
            } catch EclipseStreamGate.AdmissionError.queueFull {}
            await latch.open()
            _ = try await holder.value
            for task in tasks { _ = try await task.value }
            let order = await latch.order
            precondition(order == [2, 3, 4, 5, 1, 6, 7])
            try await waitFor(gate, active: 0, queued: 0)
        }
    }

    static func dynamicPromotionChecks() async throws {
        for cancelPromoted in [false, true] {
            for _ in 0..<32 {
                let gate = EclipseStreamGate(limit: 1)
                let latch = Latch()
                let context = EclipseStreamGate.LookupPriority()
                let holder = Task { try await gate.run { await latch.wait(); return 0 } }
                try await waitFor(gate, active: 1, queued: 0)
                let normal = Task {
                    try await gate.run(priority: .normal) { await latch.mark(1); return 1 }
                }
                try await waitFor(gate, active: 1, queued: 1)
                let promoted = Task {
                    try await EclipseStreamGate.$lookupPriority.withValue(context) {
                        try await gate.run(priority: .background) { await latch.mark(2); return 2 }
                    }
                }
                try await waitFor(gate, active: 1, queued: 2)
                let unrelated = Task {
                    try await gate.run(priority: .background) { await latch.mark(3); return 3 }
                }
                try await waitFor(gate, active: 1, queued: 3)
                context.promote()
                context.promote() // idempotent; must not enqueue a second operation
                if cancelPromoted {
                    promoted.cancel()
                    do {
                        _ = try await promoted.value
                        fatalError("Cancelled promoted lookup executed")
                    } catch is CancellationError {}
                    try await waitFor(gate, active: 1, queued: 2)
                } else {
                    try await waitFor(gate, active: 1, queued: 3)
                }
                await latch.open()
                _ = try await holder.value
                _ = try await normal.value
                _ = try await unrelated.value
                if !cancelPromoted { _ = try await promoted.value }
                let order = await latch.order
                precondition(order == (cancelPromoted ? [1, 3] : [2, 1, 3]))
                try await waitFor(gate, active: 0, queued: 0)
            }
        }
        print("ECLIPSE_DYNAMIC_PROMOTION_PASS promoted=32 cancelled=32 drained=64")
    }

    static func preparationChecks() async throws {
        for status in [400, 401, 403, 404, 429, 500, 502, 504] {
            let script = PreparationScript(statuses: [status, 200], headers: ["1", nil])
            do {
                _ = try await EclipsePreparationPolicy.resolve(request: { try await script.next() }, sleep: { await script.recordWait($0) })
                fatalError("Unexpected retry")
            } catch EclipsePreparationPolicy.Failure.http(let actual) {
                precondition(actual == status)
            }
            let result = await script.snapshot()
            precondition(result.0 == 1 && result.1.isEmpty)
        }
        let ready = PreparationScript(statuses: [503, 503, 200], headers: ["2", "3", nil])
        let data = try await EclipsePreparationPolicy.resolve(request: { try await ready.next() }, sleep: { await ready.recordWait($0) })
        precondition(data == Data([200]))
        let readyState = await ready.snapshot()
        precondition(readyState.0 == 3 && readyState.1 == [2, 3])
        for headers: [String?] in [[nil], ["invalid"], ["-1"], ["30", "1"], ["1", "1", "1"]] {
            let script = PreparationScript(statuses: Array(repeating: 503, count: headers.count), headers: headers)
            do {
                _ = try await EclipsePreparationPolicy.resolve(request: { try await script.next() }, sleep: { await script.recordWait($0) })
                fatalError("Expected exhausted")
            } catch EclipsePreparationPolicy.Failure.preparationExhausted {}
            let state = await script.snapshot()
            precondition(state.0 == headers.count && state.1.reduce(0, +) <= 30)
        }
        precondition(EclipsePreparationPolicy.delay(status: 503, header: "99", remaining: 30) == 30)
        precondition(EclipsePreparationPolicy.delay(status: 503, header: "0", remaining: 30) == 1)
        print("ECLIPSE_PREPARATION_PASS cases=16")
    }

    static func preparationCancellationChecks() async throws {
        for cancel in [false, true] {
            for _ in 0..<16 {
                let gate = EclipseStreamGate(limit: 1)
                let script = PreparationScript(statuses: [503, 200], headers: ["1", nil])
                let latch = Latch()
                let task = Task {
                    try await EclipsePreparationPolicy.resolve(
                        request: { try await gate.run { try await script.next() } },
                        sleep: { seconds in
                            await script.recordWait(seconds)
                            await latch.wait()
                            try Task.checkCancellation()
                        }
                    )
                }
                let clock = ContinuousClock()
                let deadline = clock.now.advanced(by: .seconds(5))
                while true {
                    let state = await script.snapshot()
                    if state.1 == [1] { break }
                    if clock.now >= deadline { throw CheckFailure.timeout }
                    try await Task.sleep(for: .milliseconds(1))
                }
                try await waitFor(gate, active: 0, queued: 0)
                let unrelated = try await gate.run { 42 }
                precondition(unrelated == 42)
                if cancel { task.cancel() }
                await latch.open()
                if cancel {
                    do {
                        _ = try await task.value
                        fatalError("Cancelled preparation returned audio")
                    } catch is CancellationError {}
                } else {
                    let data = try await task.value
                    precondition(data == Data([200]))
                }
                let state = await script.snapshot()
                precondition(state.0 == (cancel ? 1 : 2))
                try await waitFor(gate, active: 0, queued: 0)
            }
        }
        print("ECLIPSE_PREPARATION_LIFECYCLE_PASS resumed=16 cancelled=16 slotReleased=32 unrelatedProgress=32 drained=32")
    }

    static func diagnosticChecks() {
        struct SensitiveError: Error, CustomStringConvertible {
            var description: String { "https://example.invalid/private?token=SECRET_SENTINEL" }
        }
        let cases: [(Error, String)] = [
            (CancellationError(), "cancelled"),
            (URLError(.cancelled), "cancelled"),
            (URLError(.timedOut), "transport"),
            (EclipseStreamGate.AdmissionError.queueFull, "queue_full"),
            (EclipseStreamGate.AdmissionError.rateLimited, "rate_limit_deferred"),
            (EclipsePreparationPolicy.Failure.preparationExhausted, "preparation_exhausted"),
            (MusicAddonClientError.expiredStream, "expired"),
            (MusicAddonClientError.invalidExpiry, "invalid_expiry"),
            (MusicAddonClientError.invalidURL, "invalid_url"),
            (MusicAddonClientError.noStream, "invalid_response"),
            (MusicAddonClientError.noResults, "invalid_response"),
            (MusicAddonClientError.unsupportedProtocol, "invalid_response"),
            (EclipsePreparationPolicy.Failure.http(400), "http status=400"),
            (EclipsePreparationPolicy.Failure.http(429), "http status=429"),
            (EclipsePreparationPolicy.Failure.http(503), "http status=503"),
            (EclipsePreparationPolicy.Failure.http(999), "http status=unknown"),
            (SensitiveError(), "other")
        ]
        for (error, expected) in cases {
            let message = EclipseResolutionDiagnostic.classify(error).message
            precondition(message == "ECLIPSE_RESOLVE outcome=" + expected)
            precondition(!message.contains("SECRET_SENTINEL"))
            precondition(!message.contains("https://"))
        }
        print("ECLIPSE_DIAGNOSTIC_PASS cases=17 privacy=17")
    }

    static func main() async throws {
        let gate = EclipseStreamGate(limit: 3)
        let meter = Meter()
        try await withThrowingTaskGroup(of: Int.self) { group in
            for i in 0..<120 {
                group.addTask {
                    try await gate.run {
                        await meter.enter()
                        try? await Task.sleep(for: .milliseconds(5))
                        await meter.leave()
                        return i
                    }
                }
            }
            var values = Set<Int>()
            for try await value in group { values.insert(value) }
            precondition(values.count == 120)
        }
        let result = await meter.snapshot()
        precondition(result.0 == 0 && result.1 <= 3 && result.2 == 120)
        let single = EclipseStreamGate(limit: 1)
        let holder = Task {
            try await single.run {
                await meter.enter()
                try? await Task.sleep(for: .milliseconds(150))
                await meter.leave()
                return 1
            }
        }
        while await meter.snapshot().0 == 0 { await Task.yield() }
        let cancelled = Task {
            try await single.run { () -> Int in fatalError("Cancelled waiter executed") }
        }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            fatalError("Expected cancellation")
        } catch is CancellationError {}
        _ = try await holder.value
        enum Expected: Error { case failure }
        do {
            _ = try await single.run { () -> Int in throw Expected.failure }
            fatalError("Expected failure")
        } catch Expected.failure {}
        let next = try await single.run { 42 }
        precondition(next == 42)
        print("ECLIPSE_GATE_PASS operations=120 peak=\(result.1) cancellation=pass errorRelease=pass")
        diagnosticChecks()
        try await preparationChecks()
        try await preparationCancellationChecks()
        try await dynamicPromotionChecks()
        try await priorityAdmission()
        print("ECLIPSE_GATE_PRIORITY_PASS rounds=32 reserve=32 overflow=32 fairness=32 drained=32")
        try await deterministicCancellation()
        print("ECLIPSE_GATE_DETERMINISTIC_PASS rounds=32 queuedCancellation=32 activeCancellation=32 fifo=32 drained=32")

    }
}

actor Latch {
    private var opened = false
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var order: [Int] = []
    func wait() async {
        if opened { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func open() {
        opened = true
        continuation?.resume()
        continuation = nil
    }
    func mark(_ value: Int) { order.append(value) }
    func markNext() { order.append(2) }
    func markLast() { order.append(3) }
}

actor PreparationScript {
    let statuses: [Int]
    let headers: [String?]
    var calls = 0
    var waits: [Int] = []
    init(statuses: [Int], headers: [String?]) {
        self.statuses = statuses
        self.headers = headers
    }
    func next() throws -> EclipsePreparationPolicy.Reply {
        precondition(calls < statuses.count)
        let status = statuses[calls]
        let header = headers[calls]
        calls += 1
        return .init(status: status, retryAfter: header, data: Data([status == 200 ? 200 : 0]))
    }
    func recordWait(_ seconds: Int) { waits.append(seconds) }
    func snapshot() -> (Int, [Int]) { (calls, waits) }
}
