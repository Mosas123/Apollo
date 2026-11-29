import Foundation

@main
struct RadioRefillPolicyChecks {
    static func main() {
        precondition(RadioRefillPolicy.remaining(queueCount: 10, queueIndex: 8) == 1)
        precondition(RadioRefillPolicy.remaining(queueCount: 10, queueIndex: 9) == 0)
        precondition(RadioRefillPolicy.remaining(queueCount: 0, queueIndex: 0) == 0)

        let now = Date()
        precondition(RadioRefillPolicy.batchSize(
            startedAt: now.addingTimeInterval(-60),
            lastInteractionAt: now.addingTimeInterval(-60),
            now: now
        ) == 6)
        precondition(RadioRefillPolicy.batchSize(
            startedAt: now.addingTimeInterval(-60 * 60),
            lastInteractionAt: now.addingTimeInterval(-30 * 60),
            now: now
        ) == 10)
        precondition(RadioRefillPolicy.batchSize(
            startedAt: now.addingTimeInterval(-3 * 60 * 60),
            lastInteractionAt: now.addingTimeInterval(-3 * 60 * 60),
            now: now
        ) == 18)
        print("RadioRefillPolicyChecks passed")
    }
}
