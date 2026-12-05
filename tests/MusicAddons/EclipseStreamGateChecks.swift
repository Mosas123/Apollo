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
    }
}
