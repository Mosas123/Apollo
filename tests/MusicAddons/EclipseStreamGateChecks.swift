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
