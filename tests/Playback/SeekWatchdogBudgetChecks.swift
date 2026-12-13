import Foundation

@main
struct SeekWatchdogBudgetChecks {
    static func main() {
        var budget = SeekWatchdogBudget(limit: .seconds(30))
        precondition(!budget.canRecover(interrupted: false))
        budget.observe(elapsed: .seconds(10), interruptedBefore: false, interruptedAfter: false, revisionBefore: 0, revisionAfter: 0)
        precondition(budget.remaining == .seconds(20))
        for (before, after, revision) in [(true, true, UInt64(0)), (false, true, 1), (true, false, 1), (false, false, 2)] {
            budget.observe(elapsed: .seconds(60), interruptedBefore: before, interruptedAfter: after, revisionBefore: 0, revisionAfter: revision)
            precondition(budget.remaining == .seconds(20))
        }
        budget.observe(elapsed: .seconds(-1), interruptedBefore: false, interruptedAfter: false, revisionBefore: 2, revisionAfter: 2)
        precondition(budget.remaining == .seconds(20))
        budget.observe(elapsed: .seconds(19), interruptedBefore: false, interruptedAfter: false, revisionBefore: 2, revisionAfter: 2)
        precondition(budget.remaining == .seconds(1))
        precondition(!budget.canRecover(interrupted: false))
        budget.observe(elapsed: .seconds(2), interruptedBefore: false, interruptedAfter: false, revisionBefore: 2, revisionAfter: 2)
        precondition(budget.remaining == .zero)
        precondition(!budget.canRecover(interrupted: true))
        precondition(budget.canRecover(interrupted: false))
        precondition(SeekWatchdogBudget(limit: .seconds(-1)).remaining == .zero)
        print("SEEK_WATCHDOG_BUDGET_PASS")
    }
}
