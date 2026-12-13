import Foundation

@main
struct BudgetWaitChecks {
    actor Gate {
        private var continuation: CheckedContinuation<Int?, Never>?
        private var opened = false
        func wait() async -> Int? {
            if opened { return 42 }
            return await withCheckedContinuation { continuation = $0 }
        }
        func open() {
            opened = true
            let pending = continuation
            continuation = nil
            pending?.resume(returning: 42)
        }
    }

    static func main() async {
        var checks = 0
        let ready = Task<Int?, Never> { 42 }
        for budget in [-1.0, 0, Double.nan, Double.infinity, -Double.infinity] {
            let actual = await PlaybackBudgetWait.value(of: ready, seconds: budget)
            precondition(actual == nil)
            checks += 1
        }
        for _ in 0..<20 {
            let actual = await PlaybackBudgetWait.value(of: ready, seconds: 2)
            precondition(actual == 42)
            checks += 1
        }
        let empty = Task<Int?, Never> { nil }
        let emptyResult = await PlaybackBudgetWait.value(of: empty, seconds: 2)
        precondition(emptyResult == nil)
        checks += 1

        for _ in 0..<10 {
            let gate = Gate()
            let producer = Task { await gate.wait() }
            let timedOut = await PlaybackBudgetWait.value(of: producer, seconds: 0.01)
            precondition(timedOut == nil)
            precondition(!producer.isCancelled)
            await gate.open()
            let later = await PlaybackBudgetWait.value(of: producer, seconds: 2)
            precondition(later == 42)
            checks += 3
        }

        for _ in 0..<20 {
            let gate = Gate()
            let producer = Task { await gate.wait() }
            let consumer = Task { await PlaybackBudgetWait.value(of: producer, seconds: 5) }
            consumer.cancel()
            let cancelled = await consumer.value
            precondition(cancelled == nil)
            precondition(!producer.isCancelled)
            await gate.open()
            let later = await PlaybackBudgetWait.value(of: producer, seconds: 2)
            precondition(later == 42)
            checks += 3
        }

        let gate = Gate()
        let producer = Task { await gate.wait() }
        let short = Task { await PlaybackBudgetWait.value(of: producer, seconds: 0.01) }
        let long = Task { await PlaybackBudgetWait.value(of: producer, seconds: 5) }
        let shortResult = await short.value
        precondition(shortResult == nil)
        precondition(!producer.isCancelled)
        await gate.open()
        let longResult = await long.value
        precondition(longResult == 42)
        checks += 3
        print("BUDGET_WAIT_PASS checks=\(checks)")
    }
}
